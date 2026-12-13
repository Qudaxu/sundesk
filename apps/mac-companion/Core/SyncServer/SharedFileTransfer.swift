import CryptoKit
import Darwin
import Foundation

final class SharedTransferCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    func isActive() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return !cancelled
    }

    func whileActive<T>(_ operation: () throws -> T) throws -> T {
        try lock.withLock {
            guard !cancelled else { throw SharedFolderAccessError.forbidden }
            return try operation()
        }
    }
}

struct SharedTransferScope {
    let folder: SharedFolderAccess
    let rootId: String
    let grant: SharedFolderAccess.Grant
    let path: String
    let stillAuthorized: () -> Bool
    let authorizeCommit: (() throws -> SharedTransferReceipt) throws -> SharedTransferReceipt

    func commit(_ operation: (Int32, String) throws -> SharedTransferReceipt) throws -> SharedTransferReceipt {
        try authorizeCommit {
            try folder.withParent(rootId: rootId, grant: grant, path: path, operation)
        }
    }

    func withParent<T>(_ operation: (Int32, String) throws -> T) throws -> T {
        guard stillAuthorized() else { throw SharedFolderAccessError.forbidden }
        return try folder.withParent(rootId: rootId, grant: grant, path: path, operation)
    }
}

struct SharedUploadMetadata: Decodable {
    let root_id: String
    let path: String
    let transfer_id: String
    let size_bytes: UInt64
    let sha256: String
    let conflict: String
    let revision: String?

    static func parse(_ value: String?) throws -> Self {
        guard let value, value.utf8.count <= 16_384,
              let data = Base64URLCodec.decodeUnpadded(value),
              Base64URLCodec.encodeUnpadded(data) == value,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let fields = try? JSONDecoder().decode(Self.self, from: data),
              SyncValidation.isValidUUID(fields.root_id), SyncValidation.isValidUUID(fields.transfer_id),
              fields.sha256.count == 64, fields.sha256.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            throw SharedFolderAccessError.invalid
        }
        let required = Set(["root_id", "path", "transfer_id", "size_bytes", "sha256", "conflict"])
        switch fields.conflict {
        case "keep_both":
            guard Set(object.keys) == required else { throw SharedFolderAccessError.invalid }
        case "overwrite":
            guard Set(object.keys) == required.union(["revision"]),
                  let revision = fields.revision, (1...128).contains(revision.utf8.count) else {
                throw SharedFolderAccessError.invalid
            }
        default: throw SharedFolderAccessError.invalid
        }
        return fields
    }
}

struct SharedTransferReceipt: Encodable {
    let transfer_id: String
    let path: String
    let status = "completed"
}

/// Owned by one connection. Disk operations and cleanup run on that connection's file queue.
final class SharedUpload: @unchecked Sendable {
    private let scope: SharedTransferScope
    private let metadata: SharedUploadMetadata
    private let parentDescriptor: Int32
    private let temporaryName: String
    private let requireAbsent: Bool
    private let file: FileHandle
    private var remaining: UInt64
    private var digest = SHA256()
    private var completed = false
    private var discarded = false
    private var started = false

    init(scope: SharedTransferScope, metadata: SharedUploadMetadata, capacity: UInt64, requireAbsent: Bool) throws {
        guard metadata.size_bytes <= capacity else {
            throw SharedFolderAccessError(.fileTooLarge, "File exceeds the permitted limit.")
        }
        let opened = try scope.withParent { parent, _ in
            // A path-based swap cannot compare the destination revision at publication.
            // Check the grant before rejecting and before allocating a temporary file.
            guard metadata.conflict == "keep_both" else {
                throw SharedFolderAccessError(.fsConflict, "This location cannot safely overwrite a concurrently editable file. Keep both instead.")
            }
            var space = statvfs()
            guard fstatvfs(parent, &space) == 0 else { throw SharedFolderAccessError.operationFailed(errno) }
            let (available, overflow) = UInt64(space.f_frsize).multipliedReportingOverflow(by: UInt64(space.f_bavail))
            guard overflow || metadata.size_bytes <= available else {
                throw SharedFolderAccessError(.fileInsufficientSpace, "The Mac has insufficient storage.")
            }
            let duplicate = dup(parent)
            guard duplicate >= 0 else { throw SharedFolderAccessError.operationFailed(errno) }
            let temporary = ".sundeck-upload-" + UUID().uuidString.lowercased()
            let descriptor = openat(parent, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard descriptor >= 0 else {
                let error = errno
                Darwin.close(duplicate)
                throw SharedFolderAccessError.operationFailed(error)
            }
            return (duplicate, temporary, descriptor)
        }
        self.scope = scope
        self.metadata = metadata
        self.requireAbsent = requireAbsent
        parentDescriptor = opened.0
        temporaryName = opened.1
        file = FileHandle(fileDescriptor: opened.2, closeOnDealloc: true)
        remaining = metadata.size_bytes
    }

    deinit {
        discardTemporaryFile()
        Darwin.close(parentDescriptor)
    }

    func append(_ bytes: Data, allowStart: () -> Bool) throws -> SharedTransferReceipt? {
        if !started {
            guard allowStart() else {
                throw SharedFolderAccessError(.licenseProRequired, "Start a new file transfer after activating this Mac.")
            }
            started = !bytes.isEmpty || remaining == 0
        }
        guard UInt64(bytes.count) <= remaining else { throw SharedFolderAccessError.invalid }
        try scope.withParent { parent, _ in try verifyParent(parent) }
        try file.write(contentsOf: bytes)
        digest.update(data: bytes)
        remaining -= UInt64(bytes.count)
        guard remaining == 0 else { return nil }
        let actual = digest.finalize().map { String(format: "%02x", $0) }.joined()
        guard actual == metadata.sha256 else {
            throw SharedFolderAccessError(.fileHashMismatch, "The uploaded file failed integrity verification.")
        }
        try file.synchronize()
        return try scope.commit { parent, name in
            try verifyParent(parent)
            guard temporaryEntryMatchesSource() else {
                throw SharedFolderAccessError(.fsConflict, "The temporary upload changed before commit.")
            }
            for index in 0...(requireAbsent ? 0 : 4096) {
                let destination = index == 0 ? name : Self.numbered(name, index)
                if renameatx_np(parentDescriptor, temporaryName, parent, destination, UInt32(RENAME_EXCL)) == 0 {
                    completed = true
                    let path = (scope.path.split(separator: "/").dropLast().map(String.init) + [destination])
                        .joined(separator: "/")
                    return SharedTransferReceipt(transfer_id: metadata.transfer_id, path: path)
                }
                let error = errno
                guard error == EEXIST || error == ENOTEMPTY else {
                    throw SharedFolderAccessError.operationFailed(error)
                }
            }
            let message = requireAbsent ? "The destination name is now in use." : "No free destination name was found."
            throw SharedFolderAccessError(.fsConflict, message)
        }
    }

    func discardTemporaryFile() {
        guard !discarded else { return }
        discarded = true
        if !completed && temporaryEntryMatchesSource() { unlinkat(parentDescriptor, temporaryName, 0) }
        try? file.close()
    }

    private func temporaryEntryMatchesSource() -> Bool {
        guard let source = try? SharedFolderAccess.identity(file.fileDescriptor) else { return false }
        var entry = Darwin.stat()
        return fstatat(parentDescriptor, temporaryName, &entry, AT_SYMLINK_NOFOLLOW) == 0 &&
            source.st_dev == entry.st_dev && source.st_ino == entry.st_ino && entry.st_nlink == 1
    }

    private func verifyParent(_ parent: Int32) throws {
        let original = try SharedFolderAccess.identity(parentDescriptor)
        let current = try SharedFolderAccess.identity(parent)
        guard original.st_ino == current.st_ino, original.st_dev == current.st_dev else {
            throw SharedFolderAccessError(.fsConflict, "The destination folder changed. Refresh and retry.")
        }
    }

    private static func numbered(_ name: String, _ index: Int) -> String {
        let suffix = " (\(index))"
        let file = name as NSString
        let rawExt = file.pathExtension
        var ext = rawExt.utf8.count <= 30 && !rawExt.isEmpty ? "." + rawExt : ""
        var stem = ext.isEmpty ? name : file.deletingPathExtension
        if stem.isEmpty {
            stem = name
            ext = ""
        }
        while stem.utf8.count + suffix.utf8.count + ext.utf8.count > Int(MAXNAMLEN) {
            stem.removeLast()
        }
        return stem + suffix + ext
    }
}

/// The final bytes are withheld until both the open file and its current path
/// still match the revision accepted by the receiver.
final class SharedDownload: @unchecked Sendable {
    private let scope: SharedTransferScope
    private let revision: String
    private let file: FileHandle
    let size: UInt64
    private var remaining: UInt64

    init(scope: SharedTransferScope, revision: String, capacity: UInt64) throws {
        let opened = try scope.withParent { parent, name in
            let selected = try SharedFolderAccess.entry(parent: parent, name: name, path: scope.path)
            guard selected.kind == "file", selected.revision == revision else { throw Self.changed }
            guard selected.size_bytes <= capacity else {
                throw SharedFolderAccessError(.fileTooLarge, "File exceeds the permitted limit.")
            }
            let descriptor = openat(parent, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard descriptor >= 0 else { throw SharedFolderAccessError.operationFailed(errno) }
            let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            let opened = try SharedFolderAccess.entry(information: SharedFolderAccess.identity(descriptor), path: scope.path)
            guard opened == selected else { throw Self.changed }
            return (handle, opened.size_bytes)
        }
        self.scope = scope
        self.revision = revision
        self.file = opened.0
        self.size = opened.1
        self.remaining = opened.1
        try validate()
    }

    func nextChunk() throws -> (Data, complete: Bool) {
        try validate()
        guard remaining > 0 else { return (Data(), true) }
        let expected = Int(min(remaining, 128 * 1024))
        guard let bytes = try file.read(upToCount: expected), bytes.count == expected else { throw Self.changed }
        remaining -= UInt64(bytes.count)
        if remaining == 0 { try validate() }
        return (bytes, remaining == 0)
    }

    func validate() throws {
        try scope.withParent { parent, name in
            let current = try SharedFolderAccess.entry(parent: parent, name: name, path: scope.path)
            let opened = try SharedFolderAccess.entry(
                information: SharedFolderAccess.identity(file.fileDescriptor), path: scope.path)
            guard current.kind == "file", current.revision == revision, opened == current else { throw Self.changed }
        }
    }

    private static let changed = SharedFolderAccessError(.fsSourceChanged, "The source changed. Refresh and select it again.")
}
