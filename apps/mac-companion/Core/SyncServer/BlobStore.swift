import CryptoKit
import Foundation

public final class BlobStore: @unchecked Sendable {
    private struct Entry {
        let data: Data
        let mime: String
        let sha256: String
        var expiresAt: Date
        var lastAccess: Date
    }

    private let lock = NSLock()
    private let maxBlobBytes: Int
    private let maxTotalBytes: Int
    private let ttlSeconds: TimeInterval
    private let now: () -> Date

    private var entries: [String: Entry] = [:]
    private var totalBytes = 0

    public init(
        maxBlobBytes: Int = SyncProtocolConstants.maxImageBlobBytes,
        maxTotalBytes: Int = SyncProtocolConstants.maxBlobStoreTotalBytes,
        ttlSeconds: TimeInterval = SyncProtocolConstants.blobTTLSeconds,
        now: @escaping () -> Date = { Date() }
    ) {
        self.maxBlobBytes = maxBlobBytes
        self.maxTotalBytes = maxTotalBytes
        self.ttlSeconds = ttlSeconds
        self.now = now
    }

    public func store(
        data: Data,
        mime: String,
        expectedSHA256: String? = nil
    ) -> Result<BlobUploadResponse, IPCErrorResponse> {
        let normalizedMime = mime
            .split(separator: ";", maxSplits: 1)
            .first?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() ?? ""

        guard normalizedMime == "image/png" || normalizedMime == "image/jpeg" else {
            return .failure(IPCErrorResponse(
                code: .clipboardUnsupportedMime,
                message: "Unsupported blob MIME '\(mime)'. Expected image/png or image/jpeg."
            ))
        }

        guard !data.isEmpty else {
            return .failure(IPCErrorResponse(
                code: .protoBadRequest,
                message: "Blob payload cannot be empty."
            ))
        }

        guard data.count <= maxBlobBytes else {
            return .failure(IPCErrorResponse(
                code: .clipboardPayloadTooLarge,
                message: "Blob exceeds maximum size of \(maxBlobBytes) bytes."
            ))
        }

        let computedHash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        if let expected = expectedSHA256?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !expected.isEmpty {
            guard SyncValidation.isValidLowercaseSHA256(expected), expected == computedHash else {
                return .failure(IPCErrorResponse(
                    code: .clipboardHashMismatch,
                    message: "Blob SHA-256 does not match X-Content-SHA256 header.",
                    retryable: true
                ))
            }
        }

        let current = now()
        let expiresAt = current.addingTimeInterval(ttlSeconds)

        lock.lock()
        defer { lock.unlock() }

        sweepExpiredLocked(current: current)

        if let existing = entries[computedHash] {
            totalBytes -= existing.data.count
        }

        while totalBytes + data.count > maxTotalBytes, !entries.isEmpty {
            if let oldestKey = entries.min(by: { $0.value.lastAccess < $1.value.lastAccess })?.key,
               let removed = entries.removeValue(forKey: oldestKey) {
                totalBytes -= removed.data.count
            }
        }

        entries[computedHash] = Entry(
            data: data,
            mime: normalizedMime,
            sha256: computedHash,
            expiresAt: expiresAt,
            lastAccess: current
        )
        totalBytes += data.count

        return .success(BlobUploadResponse(
            sha256: computedHash,
            fileURL: "/api/v1/blobs/\(computedHash)",
            mime: normalizedMime,
            sizeBytes: data.count,
            expiresAt: Int64(expiresAt.timeIntervalSince1970)
        ))
    }

    public func fetch(sha256: String) -> Result<(data: Data, mime: String), IPCErrorResponse> {
        let normalized = sha256.lowercased()
        guard SyncValidation.isValidLowercaseSHA256(normalized) else {
            return .failure(IPCErrorResponse(
                code: .clipboardBlobNotFound,
                message: "Invalid blob identifier."
            ))
        }

        let current = now()
        lock.lock()
        defer { lock.unlock() }

        sweepExpiredLocked(current: current)
        guard var entry = entries[normalized] else {
            return .failure(IPCErrorResponse(
                code: .clipboardBlobNotFound,
                message: "Clipboard blob not found or expired."
            ))
        }
        entry.lastAccess = current
        entries[normalized] = entry
        return .success((entry.data, entry.mime))
    }

    func removeAll() {
        lock.lock()
        defer { lock.unlock() }
        entries.removeAll()
        totalBytes = 0
    }

    public func count() -> Int {
        lock.lock()
        defer { lock.unlock() }
        sweepExpiredLocked(current: now())
        return entries.count
    }

    private func sweepExpiredLocked(current: Date) {
        let expiredKeys = entries.filter { current >= $0.value.expiresAt }.map(\.key)
        for key in expiredKeys {
            if let removed = entries.removeValue(forKey: key) {
                totalBytes -= removed.data.count
            }
        }
    }
}
