import AppKit
import ApplicationServices
import Darwin
import Foundation

/// Thread-safe PID-to-process-name lookup used to isolate remote Sunshine
/// input events from local physical macOS keyboards and mice.
public final class SunshineProcessTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var cache: [Int64: Bool] = [:]
    private let maxCacheEntries: Int
    private let processNameResolver: @Sendable (Int64) -> String?

    public init(
        maxCacheEntries: Int = 256,
        processNameResolver: @escaping @Sendable (Int64) -> String? = { SunshineProcessTracker.defaultProcessName(for: $0) }
    ) {
        self.maxCacheEntries = max(16, maxCacheEntries)
        self.processNameResolver = processNameResolver
    }

    public func isSunshine(pid: Int64) -> Bool {
        guard pid > 0 else {
            return false
        }

        lock.lock()
        if let cached = cache[pid] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        let resolvedName = processNameResolver(pid)
        let matched = resolvedName?.caseInsensitiveCompare("sunshine") == .orderedSame

        lock.lock()
        if cache.count >= maxCacheEntries {
            cache.removeAll(keepingCapacity: true)
        }
        cache[pid] = matched
        lock.unlock()

        return matched
    }

    public func resetCache() {
        lock.lock()
        cache.removeAll(keepingCapacity: true)
        lock.unlock()
    }

    public static func defaultProcessName(for pid: Int64) -> String? {
        guard pid > 0, let int32PID = Int32(exactly: pid) else {
            return nil
        }
        var buffer = [CChar](repeating: 0, count: 256)
        let length = proc_name(int32PID, &buffer, UInt32(buffer.count))
        guard length > 0 else {
            return nil
        }
        return String(cString: buffer)
    }

    public static func isAccessibilityTrusted() -> Bool {
        AXIsProcessTrusted()
    }

    public static func openAccessibilitySettings() {
        guard let url = URL(
            string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        ) else {
            return
        }
        DispatchQueue.main.async {
            NSWorkspace.shared.open(url)
        }
    }
}
