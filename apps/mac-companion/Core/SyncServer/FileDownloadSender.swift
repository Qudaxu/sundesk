import CryptoKit
import Foundation
import UniformTypeIdentifiers

public struct StreamingDownloadLease: Sendable {
    public let transferId: String
    public let fileName: String
    public let sizeBytes: UInt64
    public let sha256: String
    public let mime: String
    public let fileHandle: FileHandle

    public init(
        transferId: String,
        fileName: String,
        sizeBytes: UInt64,
        sha256: String,
        mime: String,
        fileHandle: FileHandle
    ) {
        self.transferId = transferId
        self.fileName = fileName
        self.sizeBytes = sizeBytes
        self.sha256 = sha256
        self.mime = mime
        self.fileHandle = fileHandle
    }

    public func responseHeaders() -> [String: String] {
        let encodedName = fileName.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? "download.bin"
        return [
            "Content-Disposition": "attachment; filename=\"download.bin\"; filename*=UTF-8''\(encodedName)",
            "X-Transfer-Id": transferId,
            "X-File-Name": encodedName,
            "X-File-SHA256": sha256,
            "X-File-Size": String(sizeBytes),
            "Cache-Control": "no-store",
            "X-Content-Type-Options": "nosniff"
        ]
    }
}

/// Manages Mac -> Win zero-copy streaming file offers and short-lived one-time tokens.
public final class FileDownloadSender: @unchecked Sendable {
    private enum TokenState {
        case offered
        case streaming
        case consumed
        case cancelled
    }

    private struct OfferEntry {
        let offer: FileOffer
        let sourceURL: URL
        let targetClientId: String?
        let expiresAtDate: Date
        var state: TokenState
        var retryCount: Int
    }

    private let lock = NSLock()
    private let now: @Sendable () -> Date
    private let ttlSeconds: TimeInterval
    private let maxFileBytes: UInt64
    private let maxRetries: Int
    private let logger: StructuredLogger?

    private var entries: [String: OfferEntry] = [:]
    private var records: [OutgoingFileTransferRecord] = []

    public init(
        ttlSeconds: TimeInterval = SyncProtocolConstants.fileOfferTTLSeconds,
        maxFileBytes: UInt64 = SyncProtocolConstants.maxDownloadFileBytes,
        maxRetries: Int = SyncProtocolConstants.maxDownloadRetries,
        now: @escaping @Sendable () -> Date = { Date() },
        logger: StructuredLogger? = nil
    ) {
        self.ttlSeconds = ttlSeconds
        self.maxFileBytes = maxFileBytes
        self.maxRetries = maxRetries
        self.now = now
        self.logger = logger
    }

    public func currentRecords() -> [OutgoingFileTransferRecord] {
        lock.lock()
        defer { lock.unlock() }
        return records
    }

    /// Validates a local Mac file, computes streaming 64 KiB SHA-256 without copying,
    /// and registers a short-lived transfer offer.
    public func prepareOffer(
        fileURL: URL,
        targetClientId: String? = nil,
        originDeviceId: String? = nil,
        autoAcceptHint: Bool = true
    ) -> Result<FileOffer, IPCErrorResponse> {
        let standardized = fileURL.standardizedFileURL
        var isDirectory: ObjCBool = false
        let fm = FileManager.default
        guard fm.fileExists(atPath: standardized.path, isDirectory: &isDirectory) else {
            return .failure(IPCErrorResponse(
                code: .fileSourceUnreadable,
                message: "Source file does not exist or cannot be accessed."
            ))
        }
        if isDirectory.boolValue {
            return .failure(IPCErrorResponse(
                code: .fileInvalidFilename,
                message: SunDeckL10n.t(
                    "Folders cannot be sent directly. Please zip the folder first.",
                    zh: "暂不支持直接发送文件夹，请先压缩为 ZIP 后发送。"
                )
            ))
        }

        let safeNameResult = FileUploadSanitizer.sanitizePlainFilename(standardized.lastPathComponent)
        let safeName: String
        switch safeNameResult {
        case .success(let name):
            safeName = name
        case .failure(let err):
            return .failure(err)
        }

        let resourceValues: URLResourceValues
        do {
            resourceValues = try standardized.resourceValues(forKeys: [.isRegularFileKey, .isReadableKey, .fileSizeKey])
        } catch {
            return .failure(IPCErrorResponse(
                code: .fileSourceUnreadable,
                message: "Unable to inspect source file: \(error.localizedDescription)"
            ))
        }

        guard resourceValues.isRegularFile == true else {
            return .failure(IPCErrorResponse(
                code: .fileSourceUnreadable,
                message: "Only regular files are supported for transfer."
            ))
        }

        let fileSize: UInt64
        if let sizeInt = resourceValues.fileSize, sizeInt >= 0 {
            fileSize = UInt64(sizeInt)
        } else if let attrs = try? fm.attributesOfItem(atPath: standardized.path),
                  let num = attrs[.size] as? NSNumber {
            fileSize = num.uint64Value
        } else {
            return .failure(IPCErrorResponse(
                code: .fileSourceUnreadable,
                message: "Unable to determine source file size."
            ))
        }

        guard fileSize <= maxFileBytes else {
            return .failure(IPCErrorResponse(
                code: .fileTooLarge,
                message: "File exceeds the 4 GiB transfer limit."
            ))
        }

        let sha256Hex: String
        do {
            sha256Hex = try computeStreamingSHA256(for: standardized)
        } catch {
            return .failure(IPCErrorResponse(
                code: .fileSourceUnreadable,
                message: "Unable to read source file for hashing: \(error.localizedDescription)"
            ))
        }

        let transferId = UUID().uuidString.lowercased()
        let current = now()
        let expiresDate = current.addingTimeInterval(ttlSeconds)
        let mime = UTType(filenameExtension: standardized.pathExtension)?.preferredMIMEType ?? "application/octet-stream"

        let offer = FileOffer(
            transferId: transferId,
            fileName: safeName,
            sizeBytes: fileSize,
            sha256: sha256Hex,
            mime: mime,
            downloadURL: "/api/v1/files/download/\(transferId)",
            expiresAt: Int64(expiresDate.timeIntervalSince1970),
            timestamp: Int64(current.timeIntervalSince1970),
            originDeviceId: originDeviceId,
            autoAcceptHint: autoAcceptHint
        )

        let entry = OfferEntry(
            offer: offer,
            sourceURL: standardized,
            targetClientId: targetClientId?.lowercased(),
            expiresAtDate: expiresDate,
            state: .offered,
            retryCount: 0
        )

        let record = OutgoingFileTransferRecord(
            id: transferId,
            fileName: safeName,
            sizeBytes: fileSize,
            transferredBytes: 0,
            phase: .offered,
            savedName: nil,
            errorMessage: nil,
            createdAt: current
        )

        lock.lock()
        entries[transferId] = entry
        records.insert(record, at: 0)
        if records.count > 20 {
            records.removeLast(records.count - 20)
        }
        lock.unlock()

        logger?.info("file_sender.offer_prepared", "Prepared zero-copy file offer for Windows client.", fields: [
            "transfer_id": .string(transferId),
            "size_bytes": .int(Int(min(fileSize, UInt64(Int.max)))),
            "sha256": .string(sha256Hex)
        ])
        return .success(offer)
    }

    public func beginDownload(transferId rawId: String, clientId: String?) -> Result<StreamingDownloadLease, IPCErrorResponse> {
        guard SyncValidation.isValidUUID(rawId) else {
            return .failure(IPCErrorResponse(
                code: .protoBadRequest,
                message: "Invalid transfer_id UUID."
            ))
        }
        let transferId = rawId.lowercased()
        let current = now()

        lock.lock()
        guard var entry = entries[transferId] else {
            lock.unlock()
            return .failure(IPCErrorResponse(
                code: .fileOfferNotFound,
                message: "File offer does not exist or has already been cleaned up."
            ))
        }

        if let boundClient = entry.targetClientId,
           let caller = clientId?.lowercased(),
           boundClient != caller {
            lock.unlock()
            return .failure(IPCErrorResponse(
                code: .fileOfferNotFound,
                message: "File offer is not authorized for this client."
            ))
        }

        if entry.state == .cancelled {
            lock.unlock()
            return .failure(IPCErrorResponse(
                code: .fileOfferCancelled,
                message: "File transfer was cancelled by sender."
            ))
        }

        if entry.state == .consumed {
            entries.removeValue(forKey: transferId)
            lock.unlock()
            return .failure(IPCErrorResponse(
                code: .fileOfferNotFound,
                message: "File offer has already been downloaded."
            ))
        }

        if entry.state == .streaming {
            lock.unlock()
            return .failure(IPCErrorResponse(
                code: .protoBadRequest,
                message: "File transfer is already streaming concurrently.",
                retryable: true
            ))
        }

        if current >= entry.expiresAtDate {
            entries.removeValue(forKey: transferId)
            updateRecordLocked(transferId: transferId) { record in
                record.phase = .expired
                record.errorMessage = SunDeckL10n.t("File transfer link expired", zh: "文件发送链接已过期")
            }
            lock.unlock()
            return .failure(IPCErrorResponse(
                code: .fileOfferExpired,
                message: "File offer has expired."
            ))
        }

        // Verify source file is still present, regular, readable, and unchanged in size before streaming.
        var isDir: ObjCBool = false
        let fm = FileManager.default
        guard fm.fileExists(atPath: entry.sourceURL.path, isDirectory: &isDir),
              !isDir.boolValue,
              let attrs = try? fm.attributesOfItem(atPath: entry.sourceURL.path),
              (attrs[.type] as? FileAttributeType) == .typeRegular,
              let sizeNum = attrs[.size] as? NSNumber,
              sizeNum.uint64Value <= maxFileBytes,
              sizeNum.uint64Value == entry.offer.sizeBytes,
              let handle = try? FileHandle(forReadingFrom: entry.sourceURL) else {
            entries.removeValue(forKey: transferId)
            updateRecordLocked(transferId: transferId) { record in
                record.phase = .failed
                record.errorMessage = SunDeckL10n.t("Source file on Mac is unreadable or modified", zh: "Mac 源文件不可读取或已修改")
            }
            lock.unlock()
            return .failure(IPCErrorResponse(
                code: .fileSourceUnreadable,
                message: "Source file is no longer readable or was modified."
            ))
        }

        entry.state = .streaming
        entries[transferId] = entry
        updateRecordLocked(transferId: transferId) { record in
            record.phase = .streaming
        }
        lock.unlock()

        return .success(StreamingDownloadLease(
            transferId: transferId,
            fileName: entry.offer.fileName,
            sizeBytes: entry.offer.sizeBytes,
            sha256: entry.offer.sha256,
            mime: entry.offer.mime ?? "application/octet-stream",
            fileHandle: handle
        ))
    }

    public func finishDownload(transferId rawId: String, succeeded: Bool) {
        let transferId = rawId.lowercased()
        let current = now()

        lock.lock()
        guard var entry = entries[transferId] else {
            lock.unlock()
            return
        }

        if succeeded {
            entry.state = .consumed
            entries.removeValue(forKey: transferId)
            updateRecordLocked(transferId: transferId) { record in
                record.transferredBytes = record.sizeBytes
                if record.phase != .completed {
                    record.phase = .completed
                }
            }
            lock.unlock()
            logger?.info("file_sender.stream_completed", "Completed streaming download and released one-time token.", fields: [
                "transfer_id": .string(transferId)
            ])
            return
        }

        if entry.state == .cancelled {
            entries.removeValue(forKey: transferId)
            lock.unlock()
            return
        }

        entry.retryCount += 1
        if entry.retryCount <= maxRetries && current < entry.expiresAtDate {
            entry.state = .offered
            entries[transferId] = entry
        } else {
            entries.removeValue(forKey: transferId)
            updateRecordLocked(transferId: transferId) { record in
                if record.phase == .streaming || record.phase == .offered {
                    record.phase = current >= entry.expiresAtDate ? .expired : .failed
                    record.errorMessage = SunDeckL10n.t("Download interrupted after maximum retries", zh: "下载中断且超过最大重试次数")
                }
            }
        }
        lock.unlock()
    }

    @discardableResult
    public func cancel(transferId rawId: String) -> Bool {
        let transferId = rawId.lowercased()
        lock.lock()
        defer { lock.unlock() }
        guard var entry = entries[transferId] else {
            return false
        }
        if entry.state == .streaming {
            // Keep cancelled marker briefly so in-flight HTTP/WS cleanup knows it was cancelled.
            entry.state = .cancelled
            entries[transferId] = entry
        } else {
            entries.removeValue(forKey: transferId)
        }
        updateRecordLocked(transferId: transferId) { record in
            record.phase = .cancelled
            record.errorMessage = SunDeckL10n.t("Transfer cancelled", zh: "已取消发送")
        }
        return true
    }

    func cancelAllActiveOffers() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        let active = entries.compactMap { transferId, entry in
            (entry.state == .offered || entry.state == .streaming) ? transferId : nil
        }
        for transferId in active {
            entries.removeValue(forKey: transferId)
            updateRecordLocked(transferId: transferId) { record in
                record.phase = .cancelled
                record.errorMessage = SunDeckL10n.t("Transfer cancelled", zh: "已取消发送")
            }
        }
        return active
    }

    public func handleClientAck(_ ack: FileTransferAck) {
        let transferId = ack.transferId.lowercased()
        lock.lock()
        switch ack.status {
        case .accepted:
            updateRecordLocked(transferId: transferId) { record in
                if record.phase == .offered || record.phase == .hashing {
                    record.phase = .offered
                }
            }
        case .downloading:
            updateRecordLocked(transferId: transferId) { record in
                record.phase = .streaming
                if let transferred = ack.transferredBytes {
                    record.transferredBytes = transferred
                }
            }
        case .completed:
            entries.removeValue(forKey: transferId)
            updateRecordLocked(transferId: transferId) { record in
                record.phase = .completed
                record.transferredBytes = record.sizeBytes
                record.savedName = ack.savedName
                record.errorMessage = nil
            }
        case .rejected, .failed:
            entries.removeValue(forKey: transferId)
            updateRecordLocked(transferId: transferId) { record in
                record.phase = .failed
                record.errorMessage = ack.error?.message ?? SunDeckL10n.t("Windows failed to receive file", zh: "Windows 接收失败")
            }
        case .cancelled:
            entries.removeValue(forKey: transferId)
            updateRecordLocked(transferId: transferId) { record in
                record.phase = .cancelled
                record.errorMessage = SunDeckL10n.t("Cancelled by receiver", zh: "接收端已取消")
            }
        }
        lock.unlock()
    }

    @discardableResult
    public func sweepExpired() -> Int {
        let current = now()
        lock.lock()
        var removed = 0
        for (id, entry) in entries {
            // Do not kill an active streaming transfer mid-flight if it started before expiry.
            if entry.state == .streaming {
                continue
            }
            if current >= entry.expiresAtDate || entry.state == .consumed || entry.state == .cancelled {
                entries.removeValue(forKey: id)
                removed += 1
                if current >= entry.expiresAtDate && entry.state == .offered {
                    updateRecordLocked(transferId: id) { record in
                        record.phase = .expired
                        record.errorMessage = SunDeckL10n.t("Expired", zh: "已过期")
                    }
                }
            }
        }
        lock.unlock()
        return removed
    }

    public func activeTokenCount() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return entries.count
    }

    private func updateRecordLocked(transferId: String, mutate: (inout OutgoingFileTransferRecord) -> Void) {
        if let idx = records.firstIndex(where: { $0.id == transferId }) {
            mutate(&records[idx])
        }
    }

    private func computeStreamingSHA256(for url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        let chunkSize = SyncProtocolConstants.fileDownloadChunkBytes
        while true {
            let data = try handle.read(upToCount: chunkSize) ?? Data()
            if data.isEmpty {
                break
            }
            hasher.update(data: data)
        }
        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
