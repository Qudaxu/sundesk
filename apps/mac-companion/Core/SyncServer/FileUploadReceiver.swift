import CryptoKit
import Darwin
import Foundation

public enum FileUploadSanitizer {
    public static func sanitizeFilename(percentEncodedHeader: String?) -> Result<String, IPCErrorResponse> {
        guard let rawHeader = percentEncodedHeader?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawHeader.isEmpty else {
            return .failure(IPCErrorResponse(
                code: .fileMissingHeader,
                message: "Missing required X-File-Name header."
            ))
        }

        guard let decoded = rawHeader.removingPercentEncoding else {
            return .failure(IPCErrorResponse(
                code: .fileInvalidFilename,
                message: "X-File-Name contains invalid percent-encoding."
            ))
        }

        return sanitizePlainFilename(decoded)
    }

    public static func sanitizePlainFilename(_ rawName: String) -> Result<String, IPCErrorResponse> {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed != ".",
              trimmed != "..",
              !trimmed.contains("/"),
              !trimmed.contains("\\"),
              !trimmed.contains("..") else {
            return .failure(IPCErrorResponse(
                code: .fileInvalidFilename,
                message: "Filename contains disallowed path traversal or separator characters."
            ))
        }

        for scalar in trimmed.unicodeScalars {
            if scalar.value == 0 || scalar.value < 0x20 || scalar.value == 0x7F {
                return .failure(IPCErrorResponse(
                    code: .fileInvalidFilename,
                    message: "Filename contains disallowed control characters."
                ))
            }
        }

        guard trimmed.utf8.count <= 255 else {
            return .failure(IPCErrorResponse(
                code: .fileInvalidFilename,
                message: "Filename exceeds 255 UTF-8 bytes."
            ))
        }

        return .success(trimmed)
    }

    public static func resolveUniqueDestinationURL(in directory: URL, filename: String) -> URL {
        let fm = FileManager.default
        let candidate = directory.appendingPathComponent(filename, isDirectory: false)
        if !fm.fileExists(atPath: candidate.path) {
            return candidate
        }

        let (stem, ext) = splitStemAndExtension(filename)
        var index = 1
        while true {
            let numbered = ext.isEmpty ? "\(stem) (\(index))" : "\(stem) (\(index)).\(ext)"
            let nextURL = directory.appendingPathComponent(numbered, isDirectory: false)
            if !fm.fileExists(atPath: nextURL.path) {
                return nextURL
            }
            index += 1
        }
    }

    static func splitStemAndExtension(_ filename: String) -> (stem: String, ext: String) {
        let ns = filename as NSString
        let ext = ns.pathExtension
        if ext.isEmpty {
            return (filename, "")
        }
        let stem = ns.deletingPathExtension
        if stem.isEmpty {
            return (filename, "")
        }
        return (stem, ext)
    }
}

public final class StreamingMultipartUploadSession {
    private enum ParseState {
        case seekingFirstBoundary
        case readingPartHeaders
        case streamingFilePayload
        case finished
    }

    public let fileId = UUID().uuidString.lowercased()
    public let destinationDirectory: URL
    public let sanitizedFilename: String
    public let expectedSHA256: String
    public let maxUploadBytes: UInt64

    private let boundary: String
    private let firstBoundaryBytes: Data
    private let partDelimiterBytes: Data
    private let tempFileURL: URL
    private var fileHandle: FileHandle?
    private var hasher = SHA256()
    private var bytesWritten: UInt64 = 0
    private var buffer = Data()
    private var state: ParseState = .seekingFirstBoundary
    private var isFilePart = false
    private var committed = false
    private var failedError: IPCErrorResponse?

    public init(
        destinationDirectory: URL,
        filename: String,
        expectedSHA256: String,
        boundary: String,
        declaredSize: UInt64? = nil,
        maxUploadBytes: UInt64 = SyncProtocolConstants.maxUploadFileBytes
    ) throws {
        self.destinationDirectory = destinationDirectory
        self.sanitizedFilename = filename
        self.expectedSHA256 = expectedSHA256.lowercased()
        self.boundary = boundary
        self.maxUploadBytes = maxUploadBytes
        self.firstBoundaryBytes = Data("--\(boundary)".utf8)
        self.partDelimiterBytes = Data("\r\n--\(boundary)".utf8)

        if let declaredSize, declaredSize > maxUploadBytes {
            throw SyncProtocolError(
                code: .fileTooLarge,
                message: "Declared file size \(declaredSize) exceeds limit of \(maxUploadBytes) bytes."
            )
        }

        let fm = FileManager.default
        try fm.createDirectory(
            at: destinationDirectory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o755]
        )

        if let declaredSize,
           let attrs = try? fm.attributesOfFileSystem(forPath: destinationDirectory.path),
           let freeSpace = (attrs[.systemFreeSize] as? NSNumber)?.uint64Value,
           declaredSize > freeSpace {
            throw SyncProtocolError(
                code: .fileInsufficientSpace,
                message: "Insufficient free disk space in destination volume."
            )
        }

        self.tempFileURL = destinationDirectory.appendingPathComponent(
            ".sundeck-upload-\(fileId).tmp",
            isDirectory: false
        )
        let created = fm.createFile(
            atPath: tempFileURL.path,
            contents: nil,
            attributes: [.posixPermissions: 0o644]
        )
        guard created else {
            throw SyncProtocolError(
                code: .fileIOError,
                message: "Failed to create temporary upload file.",
                retryable: true
            )
        }
        self.fileHandle = try FileHandle(forWritingTo: tempFileURL)
    }

    deinit {
        if !committed {
            cleanupTempFile()
        }
    }

    public func appendChunk(_ chunk: Data) -> IPCErrorResponse? {
        if let failedError {
            return failedError
        }
        guard state != .finished else {
            return nil
        }

        buffer.append(chunk)

        while true {
            switch state {
            case .seekingFirstBoundary:
                guard let range = buffer.range(of: firstBoundaryBytes) else {
                    if buffer.count > firstBoundaryBytes.count + 4 {
                        buffer.removeFirst(buffer.count - (firstBoundaryBytes.count + 4))
                    }
                    return nil
                }
                let afterBoundary = range.upperBound
                guard buffer.count >= afterBoundary + 2 else {
                    return nil
                }
                if buffer[afterBoundary] == 0x2D && buffer[afterBoundary + 1] == 0x2D {
                    // Immediate closing "--"
                    state = .finished
                    buffer.removeAll()
                    return nil
                }
                if buffer[afterBoundary] == 0x0D && buffer[afterBoundary + 1] == 0x0A {
                    buffer.removeSubrange(..<(afterBoundary + 2))
                    state = .readingPartHeaders
                    continue
                }
                return fail(.protoBadRequest, "Malformed multipart boundary.")

            case .readingPartHeaders:
                let headerEnd = Data([0x0D, 0x0A, 0x0D, 0x0A])
                guard let endRange = buffer.range(of: headerEnd) else {
                    if buffer.count > SyncProtocolConstants.maxHTTPHeaderBytes {
                        return fail(.protoBadRequest, "Multipart part headers exceed maximum length.")
                    }
                    return nil
                }
                let headerData = buffer.subdata(in: buffer.startIndex..<endRange.lowerBound)
                let headerString = String(data: headerData, encoding: .utf8) ?? ""
                buffer.removeSubrange(..<endRange.upperBound)

                isFilePart = Self.headersContainFileField(headerString)
                state = .streamingFilePayload
                continue

            case .streamingFilePayload:
                if let delimRange = buffer.range(of: partDelimiterBytes) {
                    let payloadSlice = buffer.subdata(in: buffer.startIndex..<delimRange.lowerBound)
                    if isFilePart, let err = writePayloadBytes(payloadSlice) {
                        return err
                    }
                    let afterDelim = delimRange.upperBound
                    // Wait until we see "--" or "\r\n" right after the boundary.
                    guard buffer.count >= afterDelim + 2 else {
                        buffer.removeSubrange(..<delimRange.lowerBound)
                        return nil
                    }
                    if buffer[afterDelim] == 0x2D && buffer[afterDelim + 1] == 0x2D {
                        state = .finished
                        buffer.removeAll()
                        return nil
                    } else if buffer[afterDelim] == 0x0D && buffer[afterDelim + 1] == 0x0A {
                        buffer.removeSubrange(..<(afterDelim + 2))
                        state = .readingPartHeaders
                        continue
                    } else {
                        return fail(.protoBadRequest, "Malformed multipart closing delimiter.")
                    }
                }

                // Flush all bytes guaranteed not to contain a split delimiter.
                let holdback = partDelimiterBytes.count + 4
                if buffer.count > holdback {
                    let flushCount = buffer.count - holdback
                    let slice = buffer.subdata(in: buffer.startIndex..<(buffer.startIndex + flushCount))
                    buffer.removeSubrange(buffer.startIndex..<(buffer.startIndex + flushCount))
                    if isFilePart, let err = writePayloadBytes(slice) {
                        return err
                    }
                }
                return nil

            case .finished:
                return nil
            }
        }
    }

    public func finish() -> Result<FileUploadResponse, IPCErrorResponse> {
        if let failedError {
            cleanupTempFile()
            return .failure(failedError)
        }

        guard state == .finished else {
            cleanupTempFile()
            return .failure(IPCErrorResponse(
                code: .protoBadRequest,
                message: "Incomplete multipart upload payload (missing closing boundary)."
            ))
        }

        do {
            try fileHandle?.synchronize()
            try fileHandle?.close()
            fileHandle = nil
        } catch {
            cleanupTempFile()
            return .failure(IPCErrorResponse(
                code: .fileIOError,
                message: "Failed to flush uploaded file: \(error.localizedDescription)",
                retryable: true
            ))
        }

        let digest = hasher.finalize()
        let actualSHA256 = digest.map { String(format: "%02x", $0) }.joined()

        guard actualSHA256 == expectedSHA256 else {
            cleanupTempFile()
            return .failure(IPCErrorResponse(
                code: .fileHashMismatch,
                message: "Uploaded file SHA-256 mismatch.",
                retryable: true,
                details: [
                    "expected_sha256": .string(expectedSHA256),
                    "actual_sha256": .string(actualSHA256)
                ]
            ))
        }

        // Atomic commit with duplicate-name protection (retry link(2) on EEXIST).
        var finalURL: URL
        var attempt = 0
        let (stem, ext) = FileUploadSanitizer.splitStemAndExtension(sanitizedFilename)

        while true {
            let candidateName: String
            if attempt == 0 {
                candidateName = sanitizedFilename
            } else {
                candidateName = ext.isEmpty ? "\(stem) (\(attempt))" : "\(stem) (\(attempt)).\(ext)"
            }
            let candidateURL = destinationDirectory.appendingPathComponent(candidateName, isDirectory: false)
            if Darwin.link(tempFileURL.path, candidateURL.path) == 0 {
                _ = Darwin.unlink(tempFileURL.path)
                finalURL = candidateURL
                break
            }
            if errno == EEXIST {
                attempt += 1
                continue
            }
            // Fallback to rename when hardlinks are unsupported on filesystem.
            let uniqueURL = FileUploadSanitizer.resolveUniqueDestinationURL(
                in: destinationDirectory,
                filename: sanitizedFilename
            )
            if Darwin.rename(tempFileURL.path, uniqueURL.path) == 0 {
                finalURL = uniqueURL
                break
            }
            cleanupTempFile()
            return .failure(IPCErrorResponse(
                code: .fileIOError,
                message: "Failed to commit uploaded file (errno=\(errno)).",
                retryable: true
            ))
        }

        committed = true
        return .success(FileUploadResponse(
            fileId: fileId,
            savedName: finalURL.lastPathComponent,
            savedPath: finalURL.path,
            sizeBytes: bytesWritten,
            sha256: actualSHA256
        ))
    }

    public func cancel() {
        cleanupTempFile()
    }

    private func writePayloadBytes(_ data: Data) -> IPCErrorResponse? {
        guard !data.isEmpty else { return nil }
        let nextTotal = bytesWritten + UInt64(data.count)
        if nextTotal > maxUploadBytes {
            return fail(.fileTooLarge, "Uploaded file exceeds maximum size of \(maxUploadBytes) bytes.")
        }
        do {
            try fileHandle?.write(contentsOf: data)
        } catch {
            return fail(.fileIOError, "Disk write failed: \(error.localizedDescription)", retryable: true)
        }
        hasher.update(data: data)
        bytesWritten = nextTotal
        return nil
    }

    private func fail(_ code: IPCErrorCode, _ message: String, retryable: Bool = false) -> IPCErrorResponse {
        let err = IPCErrorResponse(code: code, message: message, retryable: retryable)
        failedError = err
        cleanupTempFile()
        return err
    }

    private func cleanupTempFile() {
        try? fileHandle?.close()
        fileHandle = nil
        _ = Darwin.unlink(tempFileURL.path)
    }

    private static func headersContainFileField(_ headers: String) -> Bool {
        for line in headers.components(separatedBy: "\r\n") {
            let lower = line.lowercased()
            if lower.hasPrefix("content-disposition:") &&
               (lower.contains("name=\"file\"") || lower.contains("name=file")) {
                return true
            }
        }
        return false
    }
}

public final class FileUploadReceiver: @unchecked Sendable {
    public let inboxDirectory: URL
    public let maxUploadBytes: UInt64

    public init(
        inboxDirectory: URL = SyncServerConfig.defaultInboxURL(),
        maxUploadBytes: UInt64 = SyncProtocolConstants.maxUploadFileBytes
    ) {
        self.inboxDirectory = inboxDirectory
        self.maxUploadBytes = maxUploadBytes
    }

    public func beginStreamingUpload(
        headers: [String: String],
        contentTypeHeader: String?
    ) -> Result<StreamingMultipartUploadSession, IPCErrorResponse> {
        let sanitizedName: String
        switch FileUploadSanitizer.sanitizeFilename(percentEncodedHeader: headers["x-file-name"]) {
        case .success(let name):
            sanitizedName = name
        case .failure(let err):
            return .failure(err)
        }

        guard let shaHeader = headers["x-file-sha256"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !shaHeader.isEmpty else {
            return .failure(IPCErrorResponse(
                code: .fileMissingHeader,
                message: "Missing required X-File-SHA256 header."
            ))
        }
        guard SyncValidation.isValidLowercaseSHA256(shaHeader) else {
            return .failure(IPCErrorResponse(
                code: .protoBadRequest,
                message: "X-File-SHA256 must be a 64-character lowercase hexadecimal string."
            ))
        }

        var declaredSize: UInt64?
        if let rawSize = headers["x-file-size"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawSize.isEmpty {
            guard let parsed = UInt64(rawSize) else {
                return .failure(IPCErrorResponse(
                    code: .protoBadRequest,
                    message: "X-File-Size must be a non-negative integer."
                ))
            }
            declaredSize = parsed
        }

        guard let boundary = Self.extractMultipartBoundary(from: contentTypeHeader) else {
            return .failure(IPCErrorResponse(
                code: .protoBadRequest,
                message: "Content-Type must be multipart/form-data with a valid boundary."
            ))
        }

        do {
            let session = try StreamingMultipartUploadSession(
                destinationDirectory: inboxDirectory,
                filename: sanitizedName,
                expectedSHA256: shaHeader,
                boundary: boundary,
                declaredSize: declaredSize,
                maxUploadBytes: maxUploadBytes
            )
            return .success(session)
        } catch let err as SyncProtocolError {
            return .failure(err.response)
        } catch {
            return .failure(IPCErrorResponse(
                code: .fileIOError,
                message: "Failed to initialize upload session: \(error.localizedDescription)",
                retryable: true
            ))
        }
    }

    public static func extractMultipartBoundary(from contentType: String?) -> String? {
        guard let contentType else { return nil }
        let parts = contentType.split(separator: ";").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard let first = parts.first, first.lowercased() == "multipart/form-data" else {
            return nil
        }
        for param in parts.dropFirst() {
            if param.lowercased().hasPrefix("boundary=") {
                var val = String(param.dropFirst("boundary=".count))
                if val.hasPrefix("\"") && val.hasSuffix("\"") && val.count >= 2 {
                    val = String(val.dropFirst().dropLast())
                }
                if !val.isEmpty {
                    return val
                }
            }
        }
        return nil
    }
}
