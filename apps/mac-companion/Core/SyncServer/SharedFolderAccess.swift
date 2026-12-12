import CryptoKit
import Darwin
import Foundation

public struct SharedFolderStatus: Equatable, Sendable {
    public let name: String?
    public let allowedClientIds: Set<String>
}

struct SharedFileEntry: Codable, Equatable, Sendable {
    let path: String
    let kind: String
    let size_bytes: UInt64
    let modified_at: Int64
    let revision: String
}

struct SharedFolderAccessError: Error {
    let response: IPCErrorResponse

    init(_ code: IPCErrorCode, _ message: String) {
        response = IPCErrorResponse(code: code, message: message)
    }

    static let forbidden = Self(.fsPathForbidden, "Return to the folder shared by the Mac.")
    static let invalid = Self(.protoBadRequest, "Invalid shared folder request.")
    static func operationFailed(_ error: Int32) -> Self {
        switch error {
        case EACCES, EPERM: return Self(.fsTCCPermissionRequired, "Check folder permissions on the Mac.")
        case ENOENT, ENOTDIR, ELOOP: return forbidden
        case EEXIST: return Self(.fsConflict, "That name is already in use.")
        case ENOSPC, EDQUOT: return Self(.fileInsufficientSpace, "The Mac has insufficient storage.")
        default: return Self(.fileIOError, "The Mac could not access this shared folder.")
        }
    }
}

/// This service owns the sole configured root and holds the authorization lock
/// across each short filesystem operation, including directory creation.
final class SharedFolderAccess: @unchecked Sendable {
    private struct Root: Codable {
        let id: String
        let path: String
        let device: Int32
        let inode: UInt64
        let clients: [String: String]
    }

    struct Grant {
        let clientId: String
        let pairingRevision: String
    }

    struct Roots: Encodable {
        struct Entry: Encodable {
            let root_id: String
            let name: String
        }
        let roots: [Entry]
    }

    struct Entries: Encodable { let entries: [SharedFileEntry] }

    private let storage: URL
    private let lock = NSLock()
    private var root: Root?

    init(storage: URL) {
        self.storage = storage
        if let data = try? Data(contentsOf: storage), data.count <= 524_288 {
            root = try? JSONDecoder().decode(Root.self, from: data)
        }
    }

    func status(currentRevisions: [String: String]) -> SharedFolderStatus {
        lock.lock()
        defer { lock.unlock() }
        return SharedFolderStatus(name: root.map { URL(fileURLWithPath: $0.path).lastPathComponent },
                                  allowedClientIds: Set(root?.clients.compactMap { id, revision in
                                      currentRevisions[id] == revision ? id : nil
                                  } ?? []))
    }

    func configure(_ folder: URL?, grants: [String: String]) throws {
        lock.lock()
        defer { lock.unlock() }
        guard let folder else {
            if FileManager.default.fileExists(atPath: storage.path) {
                try FileManager.default.removeItem(at: storage)
            }
            root = nil
            return
        }
        guard folder.isFileURL else { throw SharedFolderAccessError.forbidden }
        let components = try Self.absoluteComponents(folder.path)
        let descriptor = try Self.absoluteDirectory(components)
        defer { Darwin.close(descriptor) }
        let identity = try Self.identity(descriptor)
        let existing = root.flatMap { record in
            record.path == folder.path && record.device == identity.st_dev && record.inode == identity.st_ino
                ? record.id : nil
        }
        let value = Root(id: existing ?? UUID().uuidString.lowercased(), path: folder.path,
                         device: identity.st_dev, inode: identity.st_ino,
                         clients: grants)
        try persist(value)
    }

    func updateGrants(_ grants: [String: String]) throws {
        lock.lock()
        defer { lock.unlock() }
        guard let root else { throw SharedFolderAccessError.forbidden }
        // Narrowing can always remove access, even if the folder has gone away.
        if grants.contains(where: { root.clients[$0.key] != $0.value }) {
            let descriptor = try Self.openRoot(root)
            Darwin.close(descriptor)
        }
        try persist(Root(id: root.id, path: root.path, device: root.device,
                         inode: root.inode, clients: grants))
    }

    private func persist(_ value: Root) throws {
        let encoded = try JSONEncoder().encode(value)
        try FileManager.default.createDirectory(at: storage.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try encoded.write(to: storage, options: .atomic)
        root = value
    }

    func roots(for grant: Grant) throws -> Roots {
        lock.lock()
        defer { lock.unlock() }
        guard let root, root.clients[grant.clientId.lowercased()] == grant.pairingRevision else { return Roots(roots: []) }
        let descriptor = try Self.openRoot(root)
        Darwin.close(descriptor)
        return Roots(roots: [.init(root_id: root.id, name: URL(fileURLWithPath: root.path).lastPathComponent)])
    }

    func list(rootId: String, grant: Grant, path: String, showHidden: Bool) throws -> Entries {
        let parts = try Self.relativeComponents(path, allowEmpty: true)
        return try withRoot(rootId: rootId, grant: grant) { rootFD, rootPath in
            let folder = try Self.walkDirectory(rootFD, parts, prefix: rootPath)
            defer { Darwin.close(folder) }
            let duplicate = dup(folder)
            guard duplicate >= 0 else { throw SharedFolderAccessError.operationFailed(errno) }
            guard let directory = fdopendir(duplicate) else {
                let error = errno
                Darwin.close(duplicate)
                throw SharedFolderAccessError.operationFailed(error)
            }
            defer { closedir(directory) }
            var entries: [SharedFileEntry] = []
            while entries.count < 4096, let item = readdir(directory) {
                let name = withUnsafePointer(to: &item.pointee.d_name) { pointer in
                    pointer.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) {
                        String(validatingUTF8: $0)
                    }
                }
                guard let name, showHidden || !name.hasPrefix("."),
                      (try? Self.relativeComponents(name)) == [name] else { continue }
                let fullPath = (parts + [name]).joined(separator: "/")
                guard fullPath.utf8.count <= 4096,
                      !Self.isRestricted(rootPath + parts + [name]),
                      let record = try? Self.entry(parent: folder, name: name, path: fullPath) else { continue }
                entries.append(record)
            }
            return Entries(entries: entries.sorted { $0.path < $1.path })
        }
    }

    func stat(rootId: String, grant: Grant, paths: [String]) throws -> Entries {
        guard (1...128).contains(paths.count), Set(paths).count == paths.count else {
            throw SharedFolderAccessError.invalid
        }
        return Entries(entries: try paths.map { path in
            try withParent(rootId: rootId, grant: grant, path: path) { parent, name in
                try Self.entry(parent: parent, name: name, path: path)
            }
        })
    }

    func mkdir(rootId: String, grant: Grant, path: String) throws -> SharedFileEntry {
        try withParent(rootId: rootId, grant: grant, path: path) { parent, name in
            guard mkdirat(parent, name, 0o700) == 0 else { throw SharedFolderAccessError.operationFailed(errno) }
            return try Self.entry(parent: parent, name: name, path: path)
        }
    }

    func withParent<T>(rootId: String, grant: Grant, path: String,
                       _ operation: (Int32, String) throws -> T) throws -> T {
        let parts = try Self.relativeComponents(path)
        guard let name = parts.last else { throw SharedFolderAccessError.forbidden }
        return try withRoot(rootId: rootId, grant: grant) { rootFD, rootPath in
            guard !Self.isRestricted(rootPath + parts) else { throw SharedFolderAccessError.forbidden }
            let parent = try Self.walkDirectory(rootFD, Array(parts.dropLast()), prefix: rootPath)
            defer { Darwin.close(parent) }
            return try operation(parent, name)
        }
    }

    private func withRoot<T>(rootId: String, grant: Grant, _ operation: (Int32, [String]) throws -> T) throws -> T {
        lock.lock()
        defer { lock.unlock() }
        guard let root, root.id == rootId.lowercased(), root.clients[grant.clientId.lowercased()] == grant.pairingRevision else {
            throw SharedFolderAccessError.forbidden
        }
        let descriptor = try Self.openRoot(root)
        defer { Darwin.close(descriptor) }
        return try operation(descriptor, Self.absoluteComponents(root.path))
    }

    private static func openRoot(_ root: Root) throws -> Int32 {
        let descriptor = try absoluteDirectory(absoluteComponents(root.path))
        do {
            let current = try identity(descriptor)
            guard current.st_dev == root.device, current.st_ino == root.inode else {
                throw SharedFolderAccessError.forbidden
            }
            return descriptor
        } catch {
            Darwin.close(descriptor)
            throw error
        }
    }

    private static func absoluteDirectory(_ parts: [String]) throws -> Int32 {
        let base = Darwin.open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard base >= 0 else { throw SharedFolderAccessError.operationFailed(errno) }
        defer { Darwin.close(base) }
        return try walkDirectory(base, parts, prefix: [])
    }

    private static func walkDirectory(_ base: Int32, _ parts: [String], prefix: [String]) throws -> Int32 {
        var descriptor = dup(base)
        guard descriptor >= 0 else { throw SharedFolderAccessError.operationFailed(errno) }
        var absolute = prefix
        for name in parts {
            absolute.append(name)
            guard !isRestricted(absolute) else {
                Darwin.close(descriptor)
                throw SharedFolderAccessError.forbidden
            }
            let child = openat(descriptor, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            let error = errno
            Darwin.close(descriptor)
            guard child >= 0 else { throw SharedFolderAccessError.operationFailed(error) }
            descriptor = child
        }
        return descriptor
    }

    static func identity(_ descriptor: Int32) throws -> Darwin.stat {
        var information = Darwin.stat()
        guard fstat(descriptor, &information) == 0 else { throw SharedFolderAccessError.operationFailed(errno) }
        return information
    }

    static func entry(parent: Int32, name: String, path: String) throws -> SharedFileEntry {
        var information = Darwin.stat()
        guard fstatat(parent, name, &information, AT_SYMLINK_NOFOLLOW) == 0 else {
            throw SharedFolderAccessError.operationFailed(errno)
        }
        return try entry(information: information, path: path)
    }

    static func entry(information: Darwin.stat, path: String) throws -> SharedFileEntry {
        let kind = information.st_mode & S_IFMT
        guard kind == S_IFDIR || (kind == S_IFREG && information.st_nlink == 1) else {
            throw SharedFolderAccessError.forbidden
        }
        let modified = information.st_mtimespec
        let changed = information.st_ctimespec
        let revisionInput = "\(information.st_dev):\(information.st_ino):\(information.st_size):\(modified.tv_sec):\(modified.tv_nsec):\(changed.tv_sec):\(changed.tv_nsec)"
        let revision = SHA256.hash(data: Data(revisionInput.utf8)).map { String(format: "%02x", $0) }.joined()
        return .init(path: path, kind: kind == S_IFDIR ? "directory" : "file",
                     size_bytes: kind == S_IFDIR ? 0 : UInt64(max(0, information.st_size)),
                     modified_at: max(0, Int64(modified.tv_sec)), revision: revision)
    }

    private static func absoluteComponents(_ path: String) throws -> [String] {
        guard path.hasPrefix("/") else { throw SharedFolderAccessError.forbidden }
        let parts = try relativeComponents(String(path.dropFirst()))
        let lower = parts.map { $0.lowercased() }
        let home = NSHomeDirectory().split(separator: "/").map { String($0).lowercased() }
        guard !home.starts(with: lower), lower != home + ["library"], !isRestricted(lower) else {
            throw SharedFolderAccessError.forbidden
        }
        return parts
    }

    static func relativeComponents(_ path: String, allowEmpty: Bool = false) throws -> [String] {
        if path.isEmpty && allowEmpty { return [] }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !parts.isEmpty, path.utf8.count <= 4096, parts.allSatisfy({ name in
            !name.isEmpty && name != "." && name != ".." && name.utf8.count <= Int(MAXNAMLEN) &&
            !name.contains("\\") && !name.lowercased().hasPrefix(".sundeck-") &&
            !name.unicodeScalars.contains(where: { $0.value < 32 })
        }) else { throw SharedFolderAccessError.forbidden }
        return parts
    }

    private static func isRestricted(_ absolute: [String]) -> Bool {
        let parts = absolute.map { $0.precomposedStringWithCanonicalMapping.lowercased() }
        if parts.contains(where: { [".ssh", ".gnupg", ".aws", "keychains"].contains($0) }) { return true }
        if parts.starts(with: ["system"]) || parts.starts(with: ["volumes"]) ||
           parts.starts(with: ["private", "var", "db"]) { return true }
        for pair in zip(parts, parts.dropFirst()) {
            if pair == ("application support", "sundeck") || pair == ("logs", "sundeck") ||
               pair == (".config", "sunshine") { return true }
        }
        return false
    }
}
