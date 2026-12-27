import AppKit
import Compression
import CoreGraphics
import CryptoKit
import Darwin
import Foundation

// MARK: - Data & Protocols

public struct CapturedMacCursor: Equatable, Sendable {
    public let seed: Int32
    public let width: Int
    public let height: Int
    public let hotspotX: Double
    public let hotspotY: Double
    public let backingScale: Double
    public let pixelFormat: CursorPixelFormat
    public let alphaPremultiplied: Bool
    /// Tightly packed 4-bytes-per-pixel bitmap (`width * height * 4`).
    public let pixels: Data
    public let sha256Hex: String

    public init(
        seed: Int32,
        width: Int,
        height: Int,
        hotspotX: Double,
        hotspotY: Double,
        backingScale: Double,
        pixelFormat: CursorPixelFormat = .rgba8Premul,
        alphaPremultiplied: Bool = true,
        pixels: Data
    ) {
        self.seed = seed
        self.width = width
        self.height = height
        self.hotspotX = hotspotX
        self.hotspotY = hotspotY
        self.backingScale = backingScale
        self.pixelFormat = pixelFormat
        self.alphaPremultiplied = alphaPremultiplied
        self.pixels = pixels
        self.sha256Hex = SHA256.hash(data: pixels).map { String(format: "%02x", $0) }.joined()
    }
}

public struct CursorObscureFlagRecord: Codable, Equatable, Sendable {
    public let sessionEpoch: Int
    public let leaseId: String
    public let obscured: Bool
    public let updatedAtUnix: Int64
}

public protocol MacCursorSystemControlling: Sendable {
    func enableBackgroundCursorControl() -> Bool
    func obscureCursor() -> Bool
    func revealCursor() -> Bool
    func isCursorVisible() -> Bool?
    func currentCursorSeed() -> Int32?
    func captureGlobalCursor(backingScaleHint: Double) -> CapturedMacCursor?
    func currentPointerLocation() -> CGPoint
    func dockRectCG() -> CGRect?
    func performDockBounceRecovery() -> Bool
}

public protocol CursorObscureFlagPersisting: Sendable {
    func write(_ record: CursorObscureFlagRecord) -> Bool
    func read() -> CursorObscureFlagRecord?
    func clear()
}

public protocol CursorCrashWatchdogControlling: Sendable {
    @discardableResult
    func arm(flagURL: URL) -> Bool
    func disarm()
}

// MARK: - Raw DEFLATE Compression (RFC 1951) & Premultiplied Downscale

public enum CursorBitmapEncoder {
    /// Compresses raw pixel bytes using Apple's `COMPRESSION_ZLIB`, which outputs
    /// RFC 1951 raw DEFLATE (matching `boost::beast::zlib::inflate_stream` without zlib header).
    public static func rawDeflate(_ input: Data) -> Data? {
        guard !input.isEmpty else { return nil }
        let dstCapacity = max(input.count + 128, 1024)
        var output = Data(count: dstCapacity)
        let compressedSize = output.withUnsafeMutableBytes { dstBuf in
            input.withUnsafeBytes { srcBuf in
                guard let dstBase = dstBuf.bindMemory(to: UInt8.self).baseAddress,
                      let srcBase = srcBuf.bindMemory(to: UInt8.self).baseAddress else {
                    return 0
                }
                return compression_encode_buffer(
                    dstBase,
                    dstCapacity,
                    srcBase,
                    input.count,
                    nil,
                    COMPRESSION_ZLIB
                )
            }
        }
        guard compressedSize > 0 else { return nil }
        output.removeSubrange(compressedSize..<output.count)
        return output
    }

    /// Bilinearly resizes tightly packed 4bpp premultiplied pixel data so the longest edge
    /// does not exceed `maxDim`.
    public static func downsampleIfNeeded(
        _ cursor: CapturedMacCursor,
        maxDim: Int
    ) -> CapturedMacCursor {
        let maxCurrent = max(cursor.width, cursor.height)
        guard maxCurrent > maxDim, maxDim >= 1 else { return cursor }
        let scale = Double(maxDim) / Double(maxCurrent)
        let newW = max(1, Int((Double(cursor.width) * scale).rounded()))
        let newH = max(1, Int((Double(cursor.height) * scale).rounded()))
        let srcW = cursor.width
        let srcH = cursor.height
        var dst = Data(count: newW * newH * 4)

        cursor.pixels.withUnsafeBytes { srcRaw in
            dst.withUnsafeMutableBytes { dstRaw in
                guard let src = srcRaw.bindMemory(to: UInt8.self).baseAddress,
                      let out = dstRaw.bindMemory(to: UInt8.self).baseAddress else { return }
                let xRatio = Double(srcW) / Double(newW)
                let yRatio = Double(srcH) / Double(newH)
                for y in 0..<newH {
                    let sy = min(Double(srcH - 1), (Double(y) + 0.5) * yRatio - 0.5)
                    let y0 = max(0, Int(floor(sy)))
                    let y1 = min(srcH - 1, y0 + 1)
                    let fy = max(0.0, sy - Double(y0))
                    for x in 0..<newW {
                        let sx = min(Double(srcW - 1), (Double(x) + 0.5) * xRatio - 0.5)
                        let x0 = max(0, Int(floor(sx)))
                        let x1 = min(srcW - 1, x0 + 1)
                        let fx = max(0.0, sx - Double(x0))

                        let p00 = (y0 * srcW + x0) * 4
                        let p10 = (y0 * srcW + x1) * 4
                        let p01 = (y1 * srcW + x0) * 4
                        let p11 = (y1 * srcW + x1) * 4
                        let o = (y * newW + x) * 4
                        for c in 0..<4 {
                            let top = Double(src[p00 + c]) * (1.0 - fx) + Double(src[p10 + c]) * fx
                            let bot = Double(src[p01 + c]) * (1.0 - fx) + Double(src[p11 + c]) * fx
                            let val = (top * (1.0 - fy) + bot * fy).rounded()
                            out[o + c] = UInt8(max(0.0, min(255.0, val)))
                        }
                    }
                }
            }
        }

        let newHotX = min(Double(newW - 1), max(0.0, cursor.hotspotX * (Double(newW) / Double(srcW))))
        let newHotY = min(Double(newH - 1), max(0.0, cursor.hotspotY * (Double(newH) / Double(srcH))))
        return CapturedMacCursor(
            seed: cursor.seed,
            width: newW,
            height: newH,
            hotspotX: newHotX,
            hotspotY: newHotY,
            backingScale: cursor.backingScale * (Double(newW) / Double(srcW)),
            pixelFormat: cursor.pixelFormat,
            alphaPremultiplied: cursor.alphaPremultiplied,
            pixels: dst
        )
    }

    public static func encodeShapeUpdate(
        cursor: CapturedMacCursor,
        seq: Int,
        leaseId: String,
        leaseEpoch: Int,
        maxBitmapDim: Int,
        includeBitmap: Bool
    ) -> (update: CursorShapeUpdate, effectiveCursor: CapturedMacCursor)? {
        var candidate = downsampleIfNeeded(cursor, maxDim: min(maxBitmapDim, CursorProtocolConstants.maxCursorBitmapDim))
        var encodedBase64: String?

        if includeBitmap {
            var attempts = [min(maxBitmapDim, CursorProtocolConstants.maxCursorBitmapDim), 96, 64, 48]
            attempts = attempts.filter { $0 <= max(candidate.width, candidate.height) || $0 == max(candidate.width, candidate.height) }
            if attempts.isEmpty { attempts = [max(candidate.width, candidate.height)] }

            for limit in attempts {
                let scaled = downsampleIfNeeded(cursor, maxDim: limit)
                guard scaled.pixels.count <= CursorProtocolConstants.maxCursorDecompressedBytes,
                      let deflated = rawDeflate(scaled.pixels) else { continue }
                let b64 = deflated.base64EncodedString()
                if b64.count <= CursorProtocolConstants.maxCursorDeflateBase64Chars {
                    candidate = scaled
                    encodedBase64 = b64
                    break
                }
            }
            guard encodedBase64 != nil else { return nil }
        }

        let update = CursorShapeUpdate(
            seq: seq,
            leaseId: leaseId,
            leaseEpoch: leaseEpoch,
            mode: .macBitmap,
            hostCursorVisibility: .unknown,
            hashSHA256: candidate.sha256Hex,
            width: candidate.width,
            height: candidate.height,
            hotspotX: candidate.hotspotX,
            hotspotY: candidate.hotspotY,
            macBackingScale: max(0.5, min(4.0, candidate.backingScale)),
            pixelFormat: candidate.pixelFormat,
            alphaPremultiplied: candidate.alphaPremultiplied,
            bitmapDeflateBase64: encodedBase64
        )
        return (update, candidate)
    }
}

// MARK: - Live System Implementations

public final class LiveMacCursorSystemController: MacCursorSystemControlling, @unchecked Sendable {
    private typealias CGCursorIsVisibleFn = @convention(c) () -> Int32
    private typealias CGSMainConnectionIDFn = @convention(c) () -> Int32
    private typealias CGSSetConnectionPropertyFn = @convention(c) (Int32, Int32, CFString, CFTypeRef) -> Int32
    private typealias SLSObscureCursorFn = @convention(c) (Int32) -> Int32
    private typealias SLSRevealCursorFn = @convention(c) (Int32) -> Int32
    private typealias CGSCurrentCursorSeedFn = @convention(c) () -> Int32
    private typealias CGSGetGlobalCursorDataSizeFn = @convention(c) (Int32, UnsafeMutablePointer<Int32>) -> Int32
    private typealias CGSGetGlobalCursorDataFn = @convention(c) (
        Int32,
        UnsafeMutableRawPointer,
        UnsafeMutablePointer<Int32>,
        UnsafeMutablePointer<Int32>,
        UnsafeMutablePointer<CGRect>,
        UnsafeMutablePointer<CGPoint>,
        UnsafeMutablePointer<Int32>,
        UnsafeMutablePointer<Int32>,
        UnsafeMutablePointer<Int32>
    ) -> Int32

    private let cursorIsVisibleFn: CGCursorIsVisibleFn?
    private let mainCIDFn: CGSMainConnectionIDFn?
    private let setConnPropFn: CGSSetConnectionPropertyFn?
    private let obscureFn: SLSObscureCursorFn?
    private let revealFn: SLSRevealCursorFn?
    private let seedFn: CGSCurrentCursorSeedFn?
    private let dataSizeFn: CGSGetGlobalCursorDataSizeFn?
    private let dataFn: CGSGetGlobalCursorDataFn?
    private let eventMagic: Int64
    private let dockCacheLock = NSLock()
    private var cachedDockDisplayID: CGDirectDisplayID?
    private var cachedDockRect: CGRect?
    private var cachedDockExpiresAt: TimeInterval = 0

    public init(eventMagic: Int64 = MacInputInterceptor.sunDeckEventMagic) {
        self.eventMagic = eventMagic
        let cg = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_LAZY)
        let sls = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
        self.cursorIsVisibleFn = dlsym(cg, "CGCursorIsVisible").map { unsafeBitCast($0, to: CGCursorIsVisibleFn.self) }
        self.mainCIDFn = dlsym(sls, "CGSMainConnectionID").map { unsafeBitCast($0, to: CGSMainConnectionIDFn.self) }
        self.setConnPropFn = dlsym(sls, "CGSSetConnectionProperty").map { unsafeBitCast($0, to: CGSSetConnectionPropertyFn.self) }
        self.obscureFn = dlsym(sls, "SLSObscureCursor").map { unsafeBitCast($0, to: SLSObscureCursorFn.self) }
        self.revealFn = dlsym(sls, "SLSRevealCursor").map { unsafeBitCast($0, to: SLSRevealCursorFn.self) }
        self.seedFn = dlsym(sls, "CGSCurrentCursorSeed").map { unsafeBitCast($0, to: CGSCurrentCursorSeedFn.self) }
        self.dataSizeFn = dlsym(sls, "CGSGetGlobalCursorDataSize").map { unsafeBitCast($0, to: CGSGetGlobalCursorDataSizeFn.self) }
        self.dataFn = dlsym(sls, "CGSGetGlobalCursorData").map { unsafeBitCast($0, to: CGSGetGlobalCursorDataFn.self) }
    }

    public func enableBackgroundCursorControl() -> Bool {
        guard let cid = mainCIDFn?(), let fn = setConnPropFn else { return false }
        return fn(cid, cid, "SetsCursorInBackground" as CFString, kCFBooleanTrue) == 0
    }

    public func obscureCursor() -> Bool {
        guard let cid = mainCIDFn?(), let fn = obscureFn else { return false }
        return fn(cid) == 0
    }

    public func revealCursor() -> Bool {
        guard let cid = mainCIDFn?(), let fn = revealFn else { return false }
        return fn(cid) == 0
    }

    public func isCursorVisible() -> Bool? {
        guard let fn = cursorIsVisibleFn else { return nil }
        return fn() != 0
    }

    public func currentCursorSeed() -> Int32? {
        seedFn?()
    }

    public func captureGlobalCursor(backingScaleHint: Double) -> CapturedMacCursor? {
        guard let cid = mainCIDFn?(),
              let seedFn,
              let dataSizeFn,
              let dataFn else {
            return nil
        }

        // Double-check seed before and after read to avoid torn cursor bitmaps.
        for _ in 0..<2 {
            let seedBefore = seedFn()
            var dataSize: Int32 = 0
            guard dataSizeFn(cid, &dataSize) == 0,
                  dataSize > 0,
                  dataSize <= 1_048_576 else {
                return nil
            }
            var raw = Data(count: Int(dataSize))
            var actualSize = dataSize
            var rowBytes: Int32 = 0
            var rect = CGRect.zero
            var hot = CGPoint.zero
            var depth: Int32 = 0
            var components: Int32 = 0
            var bpc: Int32 = 0
            let err = raw.withUnsafeMutableBytes { buf -> Int32 in
                guard let base = buf.baseAddress else { return -1 }
                return dataFn(cid, base, &actualSize, &rowBytes, &rect, &hot, &depth, &components, &bpc)
            }
            let seedAfter = seedFn()
            guard err == 0, seedBefore == seedAfter else {
                continue
            }
            let width = Int(rect.width.rounded())
            let height = Int(rect.height.rounded())
            let stride = Int(rowBytes)
            guard width > 0, height > 0, width <= 512, height <= 512,
                  depth == 32, components == 4, bpc == 8,
                  stride >= width * 4,
                  Int(actualSize) >= stride * height,
                  raw.count >= stride * height else {
                return nil
            }

            // Copy into tightly packed buffer (`width * height * 4`).
            var packed = Data(count: width * height * 4)
            raw.withUnsafeBytes { srcRaw in
                packed.withUnsafeMutableBytes { dstRaw in
                    guard let src = srcRaw.bindMemory(to: UInt8.self).baseAddress,
                          let dst = dstRaw.bindMemory(to: UInt8.self).baseAddress else { return }
                    for y in 0..<height {
                        memcpy(dst + y * width * 4, src + y * stride, width * 4)
                    }
                }
            }
            // CGSGetGlobalCursorData returns 1x logical-point pixel buffers even on Retina HiDPI displays
            // (measured on macOS 27.2.1: arrow rect=28x40, glyph=15x22, hotspot=5,5). Ignore backingScaleHint
            // so Windows DPI scaling produces the true visual cursor size instead of half-size.
            _ = backingScaleHint
            return CapturedMacCursor(
                seed: seedAfter,
                width: width,
                height: height,
                hotspotX: max(0, min(Double(width - 1), hot.x)),
                hotspotY: max(0, min(Double(height - 1), hot.y)),
                backingScale: 1.0,
                pixelFormat: .rgba8Premul,
                alphaPremultiplied: true,
                pixels: packed
            )
        }
        return nil
    }

    public func currentPointerLocation() -> CGPoint {
        CGEvent(source: nil)?.location ?? .zero
    }

    /// Pure geometry helper for filtering macOS `Dock` windows (`layer == 20`) and
    /// falling back to an orientation-aware edge band.
    ///
    /// On modern macOS, the `Dock` process owns a full-screen `layer == 20` window
    /// matching the entire display bounds (e.g. `(0, 0, 1560, 1040)`). Accepting that
    /// window without size/edge validation causes `inDock` to evaluate `true` across
    /// the entire screen and permanently disables post-Dock cursor re-obscure.
    public static func resolveDockRect(
        candidates: [CGRect],
        screenBounds: CGRect,
        orientation: String,
        autohide: Bool,
        tileSize: CGFloat? = nil
    ) -> CGRect {
        let normalizedOrientation = orientation.lowercased()
        let edgeTolerance: CGFloat = 48
        let maxThicknessRatio: CGFloat = 0.35
        let maxAbsoluteThickness: CGFloat = 260

        let validCandidates = candidates.filter { rect in
            guard rect.width > 40, rect.height > 40 else { return false }
            let clipped = rect.intersection(screenBounds)
            guard !clipped.isNull, clipped.width > 40, clipped.height > 40 else { return false }
            // Reject full-screen or near-full-screen transparent Dock backdrop windows.
            if clipped.width >= screenBounds.width * 0.9 && clipped.height >= screenBounds.height * 0.9 {
                return false
            }
            switch normalizedOrientation {
            case "left":
                let maxW = min(maxAbsoluteThickness, screenBounds.width * maxThicknessRatio)
                return clipped.width <= maxW && abs(clipped.minX - screenBounds.minX) <= edgeTolerance
            case "right":
                let maxW = min(maxAbsoluteThickness, screenBounds.width * maxThicknessRatio)
                return clipped.width <= maxW && abs(clipped.maxX - screenBounds.maxX) <= edgeTolerance
            default:
                let maxH = min(maxAbsoluteThickness, screenBounds.height * maxThicknessRatio)
                return clipped.height <= maxH && abs(clipped.maxY - screenBounds.maxY) <= edgeTolerance
            }
        }

        if let best = validCandidates.min(by: { ($0.width * $0.height) < ($1.width * $1.height) }) {
            let expanded = best.insetBy(dx: -8, dy: -8).intersection(screenBounds)
            if !expanded.isNull, expanded.width > 0, expanded.height > 0 {
                return expanded
            }
        }

        // Fallback: orientation-aware edge band. When autohide is enabled, use a narrow
        // edge strip so normal app UI near the bottom/side is not misclassified as Dock.
        let band: CGFloat
        if autohide {
            band = 24
        } else if let tileSize, tileSize > 0 {
            band = min(160, max(64, tileSize + 24))
        } else {
            band = 88
        }
        switch normalizedOrientation {
        case "left":
            return CGRect(x: screenBounds.minX, y: screenBounds.minY, width: min(band, screenBounds.width), height: screenBounds.height)
        case "right":
            let w = min(band, screenBounds.width)
            return CGRect(x: screenBounds.maxX - w, y: screenBounds.minY, width: w, height: screenBounds.height)
        default:
            let h = min(band, screenBounds.height)
            return CGRect(x: screenBounds.minX, y: screenBounds.maxY - h, width: screenBounds.width, height: h)
        }
    }

    private func displayID(containing point: CGPoint) -> CGDirectDisplayID {
        var displayID: CGDirectDisplayID = 0
        var count: UInt32 = 0
        if CGGetDisplaysWithPoint(point, 1, &displayID, &count) == .success, count > 0, displayID != 0 {
            return displayID
        }
        return CGMainDisplayID()
    }

    public func dockRectCG() -> CGRect? {
        let ptr = currentPointerLocation()
        let targetDisplay = displayID(containing: ptr)
        let now = ProcessInfo.processInfo.systemUptime

        dockCacheLock.lock()
        if cachedDockDisplayID == targetDisplay, now < cachedDockExpiresAt, let cached = cachedDockRect {
            dockCacheLock.unlock()
            return cached
        }
        dockCacheLock.unlock()

        let screenBounds = CGDisplayBounds(targetDisplay)
        guard screenBounds.width > 0, screenBounds.height > 0 else {
            return nil
        }

        var candidates: [CGRect] = []
        if let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] {
            for info in list {
                let owner = info[kCGWindowOwnerName as String] as? String
                let layer = info[kCGWindowLayer as String] as? Int ?? 0
                guard owner == "Dock", layer == 20,
                      let boundsDict = info[kCGWindowBounds as String] as? [String: Any],
                      let rect = CGRect(dictionaryRepresentation: boundsDict as CFDictionary) else {
                    continue
                }
                candidates.append(rect)
            }
        }

        let dockDefaults = UserDefaults(suiteName: "com.apple.dock")
        let orientation = dockDefaults?.string(forKey: "orientation") ?? "bottom"
        let autohide = dockDefaults?.bool(forKey: "autohide") ?? false
        let rawTileSize = dockDefaults?.object(forKey: "tilesize") as? NSNumber
        let tileSize = rawTileSize.map { CGFloat($0.doubleValue) }

        let resolved = Self.resolveDockRect(
            candidates: candidates,
            screenBounds: screenBounds,
            orientation: orientation,
            autohide: autohide,
            tileSize: tileSize
        )

        dockCacheLock.lock()
        cachedDockDisplayID = targetDisplay
        cachedDockRect = resolved
        cachedDockExpiresAt = now + 0.25
        dockCacheLock.unlock()
        return resolved
    }

    public func performDockBounceRecovery() -> Bool {
        guard SunshineProcessTracker.isAccessibilityTrusted() else { return false }
        let orig = currentPointerLocation()
        let dockPt = CursorVisibilityGuard.defaultDockBouncePoint()
        let bouncer = LiveDockBouncePerformer(eventMagic: eventMagic)
        for _ in 0..<3 {
            bouncer.moveCursor(to: dockPt)
            bouncer.moveCursor(to: CGPoint(x: dockPt.x + 2, y: dockPt.y))
            Thread.sleep(forTimeInterval: 0.035)
            bouncer.moveCursor(to: orig)
            Thread.sleep(forTimeInterval: 0.050)
            if isCursorVisible() == true {
                return true
            }
        }
        return isCursorVisible() == true
    }
}

public final class FileCursorObscureFlagStore: CursorObscureFlagPersisting, @unchecked Sendable {
    public let fileURL: URL

    public init(fileURL: URL = FileCursorObscureFlagStore.defaultFlagURL()) {
        self.fileURL = fileURL
    }

    public static func defaultFlagURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true).appendingPathComponent("Library/Application Support", isDirectory: true)
        return base.appendingPathComponent("SunDeck", isDirectory: true)
            .appendingPathComponent("local_cursor_obscured.flag", isDirectory: false)
    }

    public func write(_ record: CursorObscureFlagRecord) -> Bool {
        do {
            let dir = fileURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let data = try JSONEncoder().encode(record)
            try data.write(to: fileURL, options: [.atomic])
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
            return true
        } catch {
            return false
        }
    }

    public func read() -> CursorObscureFlagRecord? {
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        return try? JSONDecoder().decode(CursorObscureFlagRecord.self, from: data)
    }

    public func clear() {
        try? FileManager.default.removeItem(at: fileURL)
    }
}

/// Spawns a lightweight child copy of the signed app executable with
/// `--cursor-recovery-watchdog <parentPid> <flagPath>`. Using the same signed bundle
/// lets it inherit TCC Accessibility trust and monitor parent death via kqueue NOTE_EXIT.
public final class ProcessCursorCrashWatchdog: CursorCrashWatchdogControlling, @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?

    public init() {}

    @discardableResult
    public func arm(flagURL: URL) -> Bool {
        lock.lock()
        if let existing = process, existing.isRunning {
            lock.unlock()
            return true
        }
        let exeURL = Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])
        let readyPipe = Pipe()
        let proc = Process()
        proc.executableURL = exeURL
        proc.arguments = ["--cursor-recovery-watchdog", String(getpid()), flagURL.path]
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = readyPipe
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            process = proc
        } catch {
            process = nil
            lock.unlock()
            try? readyPipe.fileHandleForReading.close()
            try? readyPipe.fileHandleForWriting.close()
            return false
        }
        lock.unlock()

        try? readyPipe.fileHandleForWriting.close()
        let fd = readyPipe.fileHandleForReading.fileDescriptor
        var ready = false
        var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        if poll(&pfd, 1, 500) > 0, (pfd.revents & Int16(POLLIN)) != 0 {
            var buf = [UInt8](repeating: 0, count: 16)
            let n = read(fd, &buf, buf.count)
            if n > 0, let str = String(bytes: buf.prefix(n), encoding: .utf8), str.contains("READY") {
                ready = true
            }
        }
        try? readyPipe.fileHandleForReading.close()
        if !ready {
            disarm()
            return false
        }
        return true
    }

    public func disarm() {
        lock.lock()
        let proc = process
        process = nil
        lock.unlock()
        if let proc, proc.isRunning {
            proc.terminate()
        }
    }

    /// Blocking entry point executed by the `--cursor-recovery-watchdog` child process.
    public static func runWatchdogLoop(parentPid: pid_t, flagPath: String) -> Int32 {
        let kq = kqueue()
        guard kq >= 0 else { return 1 }
        defer { close(kq) }

        var reg = kevent(
            ident: UInt(parentPid),
            filter: Int16(EVFILT_PROC),
            flags: UInt16(EV_ADD | EV_ENABLE | EV_ONESHOT | EV_RECEIPT),
            fflags: UInt32(NOTE_EXIT),
            data: 0,
            udata: nil
        )
        var receipt = kevent()
        let regRc = kevent(kq, &reg, 1, &receipt, 1, nil)
        guard regRc == 1, (receipt.flags & UInt16(EV_ERROR)) == 0 || receipt.data == 0 else {
            return 2
        }
        let okBytes = Array("READY\n".utf8)
        _ = okBytes.withUnsafeBytes { ptr in
            Darwin.write(STDOUT_FILENO, ptr.baseAddress, ptr.count)
        }
        fflush(stdout)

        var event = kevent()
        let rc = kevent(kq, nil, 0, &event, 1, nil)
        guard rc > 0 else { return 0 }

        let store = FileCursorObscureFlagStore(fileURL: URL(fileURLWithPath: flagPath))
        guard let record = store.read(), record.obscured else {
            return 0
        }
        let system = LiveMacCursorSystemController()
        if system.performDockBounceRecovery() {
            store.clear()
        }
        return 0
    }
}

// MARK: - LocalCursorHostController

public final class LocalCursorHostController: @unchecked Sendable {
    public enum Phase: Equatable, Sendable {
        case inactive
        case preparing
        case active
    }

    public struct SessionContext: Equatable, Sendable {
        public let hasRealActiveVirtualDisplay: Bool
        public let isTestSession: Bool
        public let sessionEpoch: Int
        public let backingScale: Double
        public let controlBinding: SyncServer.ConfirmedControlBinding?
        public let inputEngineReady: Bool
        public let accessibilityGranted: Bool

        public init(
            hasRealActiveVirtualDisplay: Bool,
            isTestSession: Bool,
            sessionEpoch: Int,
            backingScale: Double,
            controlBinding: SyncServer.ConfirmedControlBinding?,
            inputEngineReady: Bool = true,
            accessibilityGranted: Bool = true
        ) {
            self.hasRealActiveVirtualDisplay = hasRealActiveVirtualDisplay
            self.isTestSession = isTestSession
            self.sessionEpoch = sessionEpoch
            self.backingScale = backingScale
            self.controlBinding = controlBinding
            self.inputEngineReady = inputEngineReady
            self.accessibilityGranted = accessibilityGranted
        }
    }

    public struct StateSnapshot: Equatable, Sendable {
        public let enabled: Bool
        public let phase: Phase
        public let activeClientId: String?
        public let activeSessionId: String?
        public let leaseId: String?
        public let lastRevokeReason: CursorRevokeReason?
        public let recoveryNeededOnLaunch: Bool
    }

    private struct Lease {
        let leaseId: String
        let leaseEpoch: Int
        let sessionEpoch: Int
        let clientId: String
        let sessionId: String
        let controlConnectionId: UUID
        let cursorConnectionId: UUID
        let maxBitmapDim: Int
        var expiresAt: TimeInterval
        var expectedInitialHash: String?
        var currentShapeHash: String
        var nextShapeSeq: Int = 1
        var ackedHashes: Set<String> = []
        var sentHashes: Set<String> = []
        var knownBitmaps: [String: CapturedMacCursor] = [:]
        var bitmapOrder: [String] = []
        var pendingShape: CapturedMacCursor?
        var lastShapeSentAt: TimeInterval = 0
        var consecutiveReobscureFailures: Int = 0
        var wasVisibleInDock: Bool = false
    }

    private let system: MacCursorSystemControlling
    private let flagStore: CursorObscureFlagPersisting
    private let watchdog: CursorCrashWatchdogControlling
    private let logger: StructuredLogger
    private let clock: @Sendable () -> TimeInterval
    private let leaseTTLSeconds: TimeInterval
    private let physicalCooldownSeconds: TimeInterval
    private let workerQueue = DispatchQueue(label: "com.sundeck.cursor.host", qos: .userInteractive)
    private static let workerQueueKey = DispatchSpecificKey<Bool>()

    public var contextProvider: (@Sendable (String, String) -> SessionContext)?
    public var sendMessage: (@Sendable (CursorWSOutboundMessage, UUID) -> Void)?
    public var setCursorGuardSuppressed: (@Sendable (Bool) -> Void)?
    public var onStateChange: (@Sendable (StateSnapshot) -> Void)?

    private let lock = NSLock()
    private var enabled: Bool
    private var phase: Phase = .inactive
    private var lease: Lease?
    private var nextLeaseEpoch: Int = 1
    private var physicalCooldownUntil: TimeInterval = -Double.greatestFiniteMagnitude
    private var lastObservedSeed: Int32?
    private var lastRevokeReason: CursorRevokeReason?
    private var recoveryNeededOnLaunch = false
    private var pollTimer: DispatchSourceTimer?
    private var isFlushingShape = false
    private var flagURL: URL
    private var boundDisplayEpochBySessionId: [String: Int] = [:]
    private var boundSessionOrder: [String] = []

    public init(
        enabled: Bool = false,
        system: MacCursorSystemControlling = LiveMacCursorSystemController(),
        flagStore: CursorObscureFlagPersisting = FileCursorObscureFlagStore(),
        watchdog: CursorCrashWatchdogControlling = ProcessCursorCrashWatchdog(),
        logger: StructuredLogger,
        flagURL: URL = FileCursorObscureFlagStore.defaultFlagURL(),
        leaseTTLSeconds: TimeInterval = 5.0,
        physicalCooldownSeconds: TimeInterval = 3.0,
        clock: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.enabled = enabled
        self.system = system
        self.flagStore = flagStore
        self.watchdog = watchdog
        self.logger = logger
        self.flagURL = flagURL
        self.leaseTTLSeconds = leaseTTLSeconds
        self.physicalCooldownSeconds = physicalCooldownSeconds
        self.clock = clock
        workerQueue.setSpecific(key: Self.workerQueueKey, value: true)
    }

    private func runOnWorkerQueue(sync: Bool = false, _ work: @escaping @Sendable () -> Void) {
        if DispatchQueue.getSpecific(key: Self.workerQueueKey) != nil {
            work()
        } else if sync {
            workerQueue.sync(execute: work)
        } else {
            workerQueue.async(execute: work)
        }
    }

    /// Runs ONLY on startup when a persisted `obscured.flag` proves a prior abnormal exit.
    /// Never moves the pointer merely because `CGCursorIsVisible() == false` (e.g. typing).
    @discardableResult
    public func recoverFromCrashFlagIfNeeded() -> Bool {
        guard let record = flagStore.read(), record.obscured else {
            return false
        }
        let recovered = system.performDockBounceRecovery()
        if recovered {
            flagStore.clear()
            logger.info("cursor.crash_recovered", "Recovered host cursor visibility from stale crash flag.", fields: [
                "session_epoch": .int(record.sessionEpoch)
            ])
            return true
        } else {
            lock.lock()
            recoveryNeededOnLaunch = true
            lock.unlock()
            logger.warn("cursor.crash_recovery_pending", "Stale crash flag found; manual recovery or Accessibility permission needed.")
            emitState()
            return false
        }
    }

    public func currentSnapshot() -> StateSnapshot {
        lock.lock()
        defer { lock.unlock() }
        return makeSnapshotLocked()
    }

    public func setEnabled(_ value: Bool) {
        lock.lock()
        enabled = value
        let hasActiveLease = lease != nil
        lock.unlock()

        if !value && hasActiveLease {
            revokeActiveLease(reason: .featureDisabled)
        }
        emitState()
    }

    public func handleInbound(
        _ message: CursorWSInboundMessage,
        cursorConnectionId: UUID,
        clientId: String
    ) {
        switch message {
        case .prepare(let req):
            handlePrepare(req, cursorConnectionId: cursorConnectionId, clientId: clientId)
        case .ready(let req):
            handleReady(req, cursorConnectionId: cursorConnectionId, clientId: clientId)
        case .renew(let req):
            handleRenew(req, cursorConnectionId: cursorConnectionId)
        case .release(let req):
            handleRelease(req, cursorConnectionId: cursorConnectionId)
        case .shapeAck(let ack):
            handleShapeAck(ack, cursorConnectionId: cursorConnectionId)
        case .bitmapRequest(let req):
            handleBitmapRequest(req, cursorConnectionId: cursorConnectionId)
        case .resync(let req):
            handleResync(req, cursorConnectionId: cursorConnectionId)
        }
    }

    public func handleCursorChannelDisconnected(connectionId: UUID, reason: CursorRevokeReason) {
        lock.lock()
        let matches = (lease?.cursorConnectionId == connectionId)
        lock.unlock()
        if matches {
            revokeActiveLease(reason: reason)
        }
    }

    public func handleControlConnectionClosed(connectionId: UUID, reason: CursorRevokeReason) {
        lock.lock()
        let matches = (lease?.controlConnectionId == connectionId)
        lock.unlock()
        if matches {
            revokeActiveLease(reason: reason)
        }
    }

    public func handleContextInvalidated(reason: CursorRevokeReason) {
        revokeActiveLease(reason: reason)
    }

    public func handlePhysicalInput() {
        let until = clock() + physicalCooldownSeconds
        lock.lock()
        physicalCooldownUntil = until
        let hadLease = lease
        let wasActive = (phase == .active)
        if hadLease != nil {
            lease = nil
            phase = .inactive
            lastObservedSeed = nil
            lastRevokeReason = .physicalInput
            isFlushingShape = false
        }
        lock.unlock()
        guard let hadLease else { return }
        stopPollTimer()
        workerQueue.async { [weak self] in
            self?.performTeardown(hadLease: hadLease, wasActive: wasActive, reason: .physicalInput, allowDockBounce: false)
        }
    }

    public func handleSunshineActivity() {
        lock.lock()
        let active = (phase == .active && lease != nil)
        lock.unlock()
        guard active else { return }
        workerQueue.async { [weak self] in
            self?.tickActiveLoop()
        }
    }

    public func shutdown() {
        revokeActiveLease(reason: .sessionEnded, synchronous: true)
    }

    // MARK: - Two-Phase Lease Handlers

    private func handlePrepare(_ req: CursorPrepare, cursorConnectionId: UUID, clientId: String) {
        let now = clock()
        lock.lock()
        let isEnabled = enabled
        let inCooldown = now < physicalCooldownUntil
        lock.unlock()

        guard isEnabled else {
            sendRevoked(leaseId: UUID().uuidString.lowercased(), epoch: 1, reason: .featureDisabled, to: cursorConnectionId)
            return
        }
        guard !inCooldown else {
            sendRevoked(leaseId: UUID().uuidString.lowercased(), epoch: 1, reason: .physicalInput, to: cursorConnectionId)
            return
        }
        guard let ctx = contextProvider?(clientId, req.sessionId),
              ctx.hasRealActiveVirtualDisplay,
              !ctx.isTestSession,
              ctx.inputEngineReady,
              ctx.accessibilityGranted,
              let binding = ctx.controlBinding,
              binding.clientId.caseInsensitiveCompare(clientId) == .orderedSame,
              binding.sessionId.caseInsensitiveCompare(req.sessionId) == .orderedSame else {
            sendRevoked(leaseId: UUID().uuidString.lowercased(), epoch: 1, reason: .notOwner, to: cursorConnectionId)
            return
        }

        // Capture & encode mandatory initial frame BEFORE issuing prepare_ack.
        let maxDim = min(req.maxBitmapDim, CursorProtocolConstants.maxCursorBitmapDim)
        let newLeaseId = UUID().uuidString.lowercased()
        lock.lock()
        let provisionalEpoch = nextLeaseEpoch
        lock.unlock()
        guard let captured = system.captureGlobalCursor(backingScaleHint: ctx.backingScale),
              let encoded = CursorBitmapEncoder.encodeShapeUpdate(
                cursor: captured,
                seq: 1,
                leaseId: newLeaseId,
                leaseEpoch: provisionalEpoch,
                maxBitmapDim: maxDim,
                includeBitmap: true
              ) else {
            sendRevoked(leaseId: newLeaseId, epoch: provisionalEpoch, reason: .systemError, to: cursorConnectionId)
            return
        }

        // Release any previous lease cleanly before preparing the new one.
        if currentSnapshot().leaseId != nil {
            revokeActiveLease(reason: .replaced, synchronous: true)
        }

        let sidKey = binding.sessionId.lowercased()
        lock.lock()
        if let prevEpoch = boundDisplayEpochBySessionId[sidKey], prevEpoch != ctx.sessionEpoch {
            lock.unlock()
            sendRevoked(leaseId: newLeaseId, epoch: provisionalEpoch, reason: .notOwner, to: cursorConnectionId)
            return
        }
        let epoch = nextLeaseEpoch
        nextLeaseEpoch += 1
        boundDisplayEpochBySessionId[sidKey] = ctx.sessionEpoch
        boundSessionOrder.removeAll { $0 == sidKey }
        boundSessionOrder.append(sidKey)
        while boundSessionOrder.count > 128 {
            let evicted = boundSessionOrder.removeFirst()
            boundDisplayEpochBySessionId.removeValue(forKey: evicted)
        }
        var newLease = Lease(
            leaseId: newLeaseId,
            leaseEpoch: epoch,
            sessionEpoch: ctx.sessionEpoch,
            clientId: binding.clientId,
            sessionId: binding.sessionId,
            controlConnectionId: binding.controlConnectionId,
            cursorConnectionId: cursorConnectionId,
            maxBitmapDim: maxDim,
            expiresAt: now + leaseTTLSeconds,
            expectedInitialHash: encoded.effectiveCursor.sha256Hex,
            currentShapeHash: encoded.effectiveCursor.sha256Hex
        )
        let finalShape = CursorShapeUpdate(
            seq: 1,
            leaseId: newLeaseId,
            leaseEpoch: epoch,
            mode: .macBitmap,
            hostCursorVisibility: .unknown,
            hashSHA256: encoded.update.hashSHA256,
            width: encoded.update.width,
            height: encoded.update.height,
            hotspotX: encoded.update.hotspotX,
            hotspotY: encoded.update.hotspotY,
            macBackingScale: encoded.update.macBackingScale,
            pixelFormat: encoded.update.pixelFormat,
            alphaPremultiplied: encoded.update.alphaPremultiplied,
            bitmapDeflateBase64: encoded.update.bitmapDeflateBase64
        )
        newLease.nextShapeSeq = 2
        newLease.sentHashes.insert(encoded.effectiveCursor.sha256Hex)
        storeBitmapLocked(encoded.effectiveCursor, in: &newLease)
        lastObservedSeed = captured.seed
        lease = newLease
        phase = .preparing
        lastRevokeReason = nil
        lock.unlock()

        // IMPORTANT: Do NOT obscure the host cursor yet during Prepare!
        let ack = CursorPrepareAck(
            reqSeq: req.reqSeq,
            leaseId: newLeaseId,
            leaseEpoch: epoch,
            sessionEpoch: ctx.sessionEpoch,
            ttlMs: Int(leaseTTLSeconds * 1000.0),
            dockEdgeWarning: true,
            initialShape: finalShape
        )
        lock.lock()
        let stillPreparing = (enabled && phase == .preparing && lease?.leaseId == newLeaseId && lease?.leaseEpoch == epoch)
        lock.unlock()
        guard stillPreparing else { return }
        sendMessage?(.prepareAck(ack), cursorConnectionId)
        startPollTimer()
        emitState()
    }

    private func isContextValid(_ ctx: SessionContext, for current: Lease) -> Bool {
        guard ctx.hasRealActiveVirtualDisplay,
              !ctx.isTestSession,
              ctx.inputEngineReady,
              ctx.accessibilityGranted,
              ctx.sessionEpoch == current.sessionEpoch,
              let binding = ctx.controlBinding,
              binding.controlConnectionId == current.controlConnectionId,
              binding.clientId.caseInsensitiveCompare(current.clientId) == .orderedSame,
              binding.sessionId.caseInsensitiveCompare(current.sessionId) == .orderedSame else {
            return false
        }
        return true
    }

    private func handleReady(_ req: CursorReady, cursorConnectionId: UUID, clientId: String) {
        let now = clock()
        lock.lock()
        guard enabled,
              phase == .preparing,
              let current = lease,
              current.cursorConnectionId == cursorConnectionId,
              current.leaseId == req.leaseId,
              current.leaseEpoch == req.leaseEpoch,
              current.clientId.caseInsensitiveCompare(clientId) == .orderedSame,
              now < current.expiresAt,
              now >= physicalCooldownUntil else {
            lock.unlock()
            // Reject ONLY the offending request; never revoke another client's active lease!
            sendRevoked(leaseId: req.leaseId, epoch: req.leaseEpoch, reason: .notOwner, to: cursorConnectionId)
            return
        }
        guard let expectedHash = current.expectedInitialHash,
              req.initialHashSHA256 == expectedHash else {
            lock.unlock()
            revokeLeaseIfMatches(leaseId: req.leaseId, leaseEpoch: req.leaseEpoch, reason: .systemError)
            return
        }
        lock.unlock()

        guard let ctx = contextProvider?(current.clientId, current.sessionId),
              isContextValid(ctx, for: current) else {
            revokeLeaseIfMatches(leaseId: req.leaseId, leaseEpoch: req.leaseEpoch, reason: .notOwner)
            return
        }

        // Perform all side effects serially on workerQueue and re-verify lease identity before obscuring.
        workerQueue.async { [weak self] in
            guard let self else { return }
            let activateNow = self.clock()
            self.lock.lock()
            guard self.enabled,
                  self.phase == .preparing,
                  var stillCurrent = self.lease,
                  stillCurrent.leaseId == req.leaseId,
                  stillCurrent.leaseEpoch == req.leaseEpoch,
                  activateNow < stillCurrent.expiresAt,
                  activateNow >= self.physicalCooldownUntil else {
                self.lock.unlock()
                return
            }
            stillCurrent.ackedHashes.insert(expectedHash)
            stillCurrent.expiresAt = activateNow + self.leaseTTLSeconds
            self.lease = stillCurrent
            let sessionEpoch = stillCurrent.sessionEpoch
            let leaseId = stillCurrent.leaseId
            let leaseEpoch = stillCurrent.leaseEpoch
            self.lock.unlock()

            let flagRecord = CursorObscureFlagRecord(
                sessionEpoch: sessionEpoch,
                leaseId: leaseId,
                obscured: true,
                updatedAtUnix: Int64(Date().timeIntervalSince1970)
            )
            guard self.flagStore.write(flagRecord) else {
                self.revokeLeaseIfMatches(leaseId: leaseId, leaseEpoch: leaseEpoch, reason: .systemError)
                return
            }
            guard self.watchdog.arm(flagURL: self.flagURL) else {
                self.flagStore.clear()
                self.revokeLeaseIfMatches(leaseId: leaseId, leaseEpoch: leaseEpoch, reason: .systemError)
                return
            }

            // Re-verify right before obscuring (closes physical-input race window).
            self.lock.lock()
            let canObscure = self.enabled &&
                self.phase == .preparing &&
                self.lease?.leaseId == leaseId &&
                self.lease?.leaseEpoch == leaseEpoch &&
                self.clock() >= self.physicalCooldownUntil
            if canObscure {
                self.phase = .active
            }
            self.lock.unlock()
            guard canObscure else {
                self.watchdog.disarm()
                self.flagStore.clear()
                return
            }

            self.setCursorGuardSuppressed?(true)
            _ = self.system.enableBackgroundCursorControl()
            guard self.system.obscureCursor() else {
                self.revokeLeaseIfMatches(leaseId: leaseId, leaseEpoch: leaseEpoch, reason: .systemError)
                return
            }
            // Re-verify after obscuring so a concurrent revoke queued right behind us
            // never sees `.activated` emitted after `.revoked`.
            self.lock.lock()
            let stillActive = (self.phase == .active &&
                               self.lease?.leaseId == leaseId &&
                               self.lease?.leaseEpoch == leaseEpoch)
            self.lock.unlock()
            guard stillActive else { return }
            self.sendMessage?(.activated(CursorActivated(
                leaseId: leaseId,
                leaseEpoch: leaseEpoch,
                ttlMs: Int(self.leaseTTLSeconds * 1000.0)
            )), cursorConnectionId)
            self.logger.info("cursor.lease_activated", "Local cursor lease activated.", fields: [
                "lease_epoch": .int(leaseEpoch),
                "session_epoch": .int(sessionEpoch)
            ])
            self.emitState()
        }
    }

    private func handleRenew(_ req: CursorLeaseRenew, cursorConnectionId: UUID) {
        let now = clock()
        lock.lock()
        guard let current = lease,
              current.cursorConnectionId == cursorConnectionId,
              current.leaseId == req.leaseId,
              current.leaseEpoch == req.leaseEpoch,
              now < current.expiresAt else {
            lock.unlock()
            return
        }
        lock.unlock()

        guard let ctx = contextProvider?(current.clientId, current.sessionId),
              isContextValid(ctx, for: current) else {
            revokeLeaseIfMatches(leaseId: req.leaseId, leaseEpoch: req.leaseEpoch, reason: .notOwner)
            return
        }

        lock.lock()
        guard var stillCurrent = lease,
              stillCurrent.leaseId == req.leaseId,
              stillCurrent.leaseEpoch == req.leaseEpoch else {
            lock.unlock()
            return
        }
        stillCurrent.expiresAt = clock() + leaseTTLSeconds
        lease = stillCurrent
        lock.unlock()

        sendMessage?(.renewAck(CursorLeaseRenewAck(
            reqSeq: req.reqSeq,
            leaseId: req.leaseId,
            leaseEpoch: req.leaseEpoch,
            ttlMs: Int(leaseTTLSeconds * 1000.0)
        )), cursorConnectionId)
    }

    private func handleRelease(_ req: CursorLeaseRelease, cursorConnectionId: UUID) {
        lock.lock()
        let matches = (lease?.cursorConnectionId == cursorConnectionId &&
                       lease?.leaseId == req.leaseId &&
                       lease?.leaseEpoch == req.leaseEpoch)
        lock.unlock()
        if matches {
            revokeActiveLease(reason: .clientReleased)
        }
    }

    private func handleShapeAck(_ ack: CursorShapeAck, cursorConnectionId: UUID) {
        lock.lock()
        guard var current = lease,
              current.cursorConnectionId == cursorConnectionId,
              current.leaseId == ack.leaseId,
              current.leaseEpoch == ack.leaseEpoch else {
            lock.unlock()
            return
        }
        current.ackedHashes.insert(ack.hashSHA256)
        lease = current
        lock.unlock()
    }

    private func handleBitmapRequest(_ req: CursorBitmapRequest, cursorConnectionId: UUID) {
        lock.lock()
        guard var current = lease,
              phase == .active,
              current.cursorConnectionId == cursorConnectionId,
              current.leaseId == req.leaseId,
              current.leaseEpoch == req.leaseEpoch else {
            lock.unlock()
            return
        }
        // Only replay the current shape hash (or converge to the latest shape) so a delayed
        // request for an obsolete bitmap can never overwrite a newer cursor shape with a higher seq.
        let targetHash = current.currentShapeHash
        guard let cached = (req.hashSHA256 == targetHash ? current.knownBitmaps[req.hashSHA256] : current.knownBitmaps[targetHash]) else {
            lock.unlock()
            return
        }
        let seq = current.nextShapeSeq
        current.nextShapeSeq += 1
        let leaseId = current.leaseId
        let leaseEpoch = current.leaseEpoch
        let maxDim = current.maxBitmapDim
        lease = current
        lock.unlock()

        if let encoded = CursorBitmapEncoder.encodeShapeUpdate(
            cursor: cached,
            seq: seq,
            leaseId: leaseId,
            leaseEpoch: leaseEpoch,
            maxBitmapDim: maxDim,
            includeBitmap: true
        ) {
            lock.lock()
            let stillValid = (phase == .active && lease?.leaseId == leaseId && lease?.leaseEpoch == leaseEpoch)
            lock.unlock()
            guard stillValid else { return }
            sendMessage?(.shapeUpdate(encoded.update), cursorConnectionId)
        }
    }

    private func handleResync(_ req: CursorResync, cursorConnectionId: UUID) {
        lock.lock()
        guard var current = lease,
              current.cursorConnectionId == cursorConnectionId,
              current.leaseId == req.leaseId,
              current.leaseEpoch == req.leaseEpoch else {
            lock.unlock()
            return
        }
        current.ackedHashes = Set(req.knownHashes)
        current.sentHashes = Set(req.knownHashes)
        let clientId = current.clientId
        let sessionId = current.sessionId
        lease = current
        lock.unlock()

        let scale = contextProvider?(clientId, sessionId).backingScale ?? 2.0
        if let captured = system.captureGlobalCursor(backingScaleHint: scale) {
            enqueueShape(captured, forceSendBitmap: !req.knownHashes.contains(captured.sha256Hex))
        }
    }

    // MARK: - Active Loop (120Hz Seed Poll + Dock-Aware Re-obscure + Lease Expiry)

    internal func tickActiveLoop() {
        let now = clock()
        lock.lock()
        guard let current = lease else {
            lock.unlock()
            stopPollTimer()
            return
        }
        let currentPhase = phase
        let expired = now >= current.expiresAt
        let clientId = current.clientId
        let sessionId = current.sessionId
        lock.unlock()

        if expired {
            revokeLeaseIfMatches(leaseId: current.leaseId, leaseEpoch: current.leaseEpoch, reason: .leaseTimeout)
            return
        }
        guard currentPhase == .active else { return }

        if let ctx = contextProvider?(clientId, sessionId), !isContextValid(ctx, for: current) {
            revokeLeaseIfMatches(leaseId: current.leaseId, leaseEpoch: current.leaseEpoch, reason: .notOwner)
            return
        }

        // Dock-aware re-obscure: skip futile calls inside Dock rect; re-obscure immediately outside.
        if let vis = system.isCursorVisible(), vis {
            let ptr = system.currentPointerLocation()
            let inDock = system.dockRectCG()?.contains(ptr) ?? false
            if inDock {
                lock.lock()
                if lease?.leaseId == current.leaseId && lease?.leaseEpoch == current.leaseEpoch {
                    lease?.wasVisibleInDock = true
                }
                lock.unlock()
            } else {
                lock.lock()
                let stillActive = (phase == .active &&
                                   lease?.leaseId == current.leaseId &&
                                   lease?.leaseEpoch == current.leaseEpoch)
                let returningFromDock = lease?.wasVisibleInDock ?? false
                lock.unlock()
                if stillActive {
                    let ok = system.obscureCursor()
                    var logFailureCount: Int?
                    lock.lock()
                    if lease?.leaseId == current.leaseId && lease?.leaseEpoch == current.leaseEpoch {
                        if ok {
                            lease?.consecutiveReobscureFailures = 0
                            lease?.wasVisibleInDock = false
                        } else {
                            let nextCount = (lease?.consecutiveReobscureFailures ?? 0) + 1
                            lease?.consecutiveReobscureFailures = nextCount
                            if nextCount == 1 || nextCount == 10 {
                                logFailureCount = nextCount
                            }
                        }
                    }
                    lock.unlock()
                    if ok && returningFromDock {
                        logger.info("cursor.reobscured_after_dock", "Re-obscured host cursor after leaving Dock region.", fields: [
                            "lease_epoch": .int(current.leaseEpoch)
                        ])
                    } else if let failureCount = logFailureCount {
                        logger.warn("cursor.reobscure_failed", "Failed to re-obscure host cursor outside Dock region.", fields: [
                            "consecutive_failures": .int(failureCount),
                            "lease_epoch": .int(current.leaseEpoch)
                        ])
                    }
                }
            }
        }

        // Drain rate-limited pending shape so the final shape after a <33ms burst is never dropped.
        lock.lock()
        let shouldDrainPending = !isFlushingShape &&
            lease?.pendingShape != nil &&
            (clock() - (lease?.lastShapeSentAt ?? 0)) >= (1.0 / 30.0)
        if shouldDrainPending {
            isFlushingShape = true
        }
        lock.unlock()
        if shouldDrainPending {
            flushPendingShape()
        }

        // Seed check (zero bitmap read when seed unchanged). Update lastObservedSeed ONLY on successful capture.
        if let seed = system.currentCursorSeed() {
            lock.lock()
            let changed = (seed != lastObservedSeed)
            lock.unlock()
            if changed {
                let scale = contextProvider?(clientId, sessionId).backingScale ?? 2.0
                if let captured = system.captureGlobalCursor(backingScaleHint: scale) {
                    lock.lock()
                    if lease?.leaseId == current.leaseId && lease?.leaseEpoch == current.leaseEpoch {
                        lastObservedSeed = seed
                    }
                    lock.unlock()
                    enqueueShape(captured, forceSendBitmap: false)
                }
            }
        }
    }

    private func enqueueShape(_ captured: CapturedMacCursor, forceSendBitmap: Bool) {
        let now = clock()
        lock.lock()
        guard phase == .active, var current = lease else {
            lock.unlock()
            return
        }
        storeBitmapLocked(captured, in: &current)
        if forceSendBitmap {
            current.ackedHashes.remove(captured.sha256Hex)
            current.sentHashes.remove(captured.sha256Hex)
        }
        // Single-slot latest-state-wins coalescing ONLY for cursor_shape_update.
        current.pendingShape = captured
        current.currentShapeHash = captured.sha256Hex
        let shouldFlush = !isFlushingShape && (now - current.lastShapeSentAt >= (1.0 / 30.0) || current.ackedHashes.contains(captured.sha256Hex) || forceSendBitmap)
        if shouldFlush {
            isFlushingShape = true
        }
        lease = current
        lock.unlock()

        if shouldFlush {
            flushPendingShape()
        }
    }

    private func flushPendingShape() {
        while true {
            let now = clock()
            lock.lock()
            guard phase == .active, var current = lease, let next = current.pendingShape else {
                isFlushingShape = false
                lock.unlock()
                return
            }
            current.pendingShape = nil
            let includeBitmap = !current.ackedHashes.contains(next.sha256Hex)
            let seq = current.nextShapeSeq
            current.nextShapeSeq += 1
            current.lastShapeSentAt = now
            let leaseId = current.leaseId
            let leaseEpoch = current.leaseEpoch
            let maxDim = current.maxBitmapDim
            let connId = current.cursorConnectionId
            lease = current
            lock.unlock()

            if let encoded = CursorBitmapEncoder.encodeShapeUpdate(
                cursor: next,
                seq: seq,
                leaseId: leaseId,
                leaseEpoch: leaseEpoch,
                maxBitmapDim: maxDim,
                includeBitmap: includeBitmap
            ) {
                lock.lock()
                var shouldSend = false
                if var active = lease, phase == .active, active.leaseId == leaseId, active.leaseEpoch == leaseEpoch {
                    if includeBitmap {
                        active.sentHashes.insert(encoded.effectiveCursor.sha256Hex)
                    }
                    if active.currentShapeHash == next.sha256Hex {
                        active.currentShapeHash = encoded.effectiveCursor.sha256Hex
                    }
                    storeBitmapLocked(encoded.effectiveCursor, in: &active)
                    lease = active
                    shouldSend = true
                }
                lock.unlock()
                if shouldSend {
                    sendMessage?(.shapeUpdate(encoded.update), connId)
                }
            }
        }
    }

    // MARK: - Revoke & Restore

    public func revokeActiveLease(reason: CursorRevokeReason, synchronous: Bool = false) {
        stopPollTimer()

        lock.lock()
        let hadLease = lease
        let wasActive = (phase == .active)
        lease = nil
        phase = .inactive
        lastObservedSeed = nil
        lastRevokeReason = reason
        isFlushingShape = false
        lock.unlock()

        guard let hadLease else { return }
        runOnWorkerQueue(sync: synchronous) { [weak self] in
            self?.performTeardown(hadLease: hadLease, wasActive: wasActive, reason: reason, allowDockBounce: reason != .physicalInput)
        }
    }

    private func revokeLeaseIfMatches(leaseId: String, leaseEpoch: Int, reason: CursorRevokeReason, synchronous: Bool = false) {
        lock.lock()
        guard let current = lease, current.leaseId == leaseId, current.leaseEpoch == leaseEpoch else {
            lock.unlock()
            return
        }
        let wasActive = (phase == .active)
        lease = nil
        phase = .inactive
        lastObservedSeed = nil
        lastRevokeReason = reason
        isFlushingShape = false
        lock.unlock()

        stopPollTimer()
        runOnWorkerQueue(sync: synchronous) { [weak self] in
            self?.performTeardown(hadLease: current, wasActive: wasActive, reason: reason, allowDockBounce: reason != .physicalInput)
        }
    }

    private func performTeardown(hadLease: Lease, wasActive: Bool, reason: CursorRevokeReason, allowDockBounce: Bool) {
        if wasActive {
            let revealed = system.revealCursor()
            // Never move the physical user's pointer back during physical takeover.
            if allowDockBounce, let vis = system.isCursorVisible(), !vis {
                _ = system.performDockBounceRecovery()
            }
            let visNow = system.isCursorVisible()
            if reason == .physicalInput || (revealed && visNow == true) {
                flagStore.clear()
            } else if visNow == true {
                let ptr = system.currentPointerLocation()
                let inDock = system.dockRectCG()?.contains(ptr) ?? false
                if !inDock {
                    flagStore.clear()
                }
            }
            watchdog.disarm()
            setCursorGuardSuppressed?(false)
        }

        sendRevoked(
            leaseId: hadLease.leaseId,
            epoch: hadLease.leaseEpoch,
            reason: reason,
            to: hadLease.cursorConnectionId
        )
        logger.info("cursor.lease_revoked", "Local cursor lease revoked.", fields: [
            "lease_epoch": .int(hadLease.leaseEpoch),
            "reason": .string(reason.rawValue),
            "was_active": .bool(wasActive)
        ])
        emitState()
    }

    private func sendRevoked(leaseId: String, epoch: Int, reason: CursorRevokeReason, to connectionId: UUID) {
        sendMessage?(.revoked(CursorLeaseRevoked(
            leaseId: leaseId,
            leaseEpoch: epoch,
            reason: reason
        )), connectionId)
    }

    private func storeBitmapLocked(_ cursor: CapturedMacCursor, in lease: inout Lease) {
        let key = cursor.sha256Hex
        lease.knownBitmaps[key] = cursor
        lease.bitmapOrder.removeAll { $0 == key }
        lease.bitmapOrder.append(key)
        while lease.bitmapOrder.count > CursorProtocolConstants.maxKnownHashes {
            let evicted = lease.bitmapOrder.removeFirst()
            lease.knownBitmaps.removeValue(forKey: evicted)
            lease.ackedHashes.remove(evicted)
            lease.sentHashes.remove(evicted)
        }
    }

    private func startPollTimer() {
        stopPollTimer()
        let timer = DispatchSource.makeTimerSource(queue: workerQueue)
        timer.schedule(deadline: .now() + .milliseconds(8), repeating: .milliseconds(8))
        timer.setEventHandler { [weak self] in
            self?.tickActiveLoop()
        }
        lock.lock()
        pollTimer = timer
        lock.unlock()
        timer.resume()
    }

    private func stopPollTimer() {
        lock.lock()
        let timer = pollTimer
        pollTimer = nil
        lock.unlock()
        timer?.cancel()
    }

    private func makeSnapshotLocked() -> StateSnapshot {
        StateSnapshot(
            enabled: enabled,
            phase: phase,
            activeClientId: lease?.clientId,
            activeSessionId: lease?.sessionId,
            leaseId: lease?.leaseId,
            lastRevokeReason: lastRevokeReason,
            recoveryNeededOnLaunch: recoveryNeededOnLaunch
        )
    }

    private func emitState() {
        let snap = currentSnapshot()
        onStateChange?(snap)
    }
}
