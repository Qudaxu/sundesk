import CryptoKit
import XCTest
@testable import SunDeckCore

private final class MockPasteboard: PasteboardAccessing {
    var changeCount: Int = 1
    var concealed = false
    var currentText: String?
    var currentImage: Data?
    var simulateImageReencodeDriftOnWrite = false

    func containsConcealedOrTransientMarkers() -> Bool {
        concealed
    }

    func readText() -> String? {
        currentText
    }

    func readImagePNG() -> Data? {
        currentImage
    }

    func writeText(_ text: String) -> Bool {
        currentImage = nil
        currentText = text
        changeCount += 1
        return true
    }

    func writeImage(_ data: Data, mime: String) -> Bool {
        currentText = nil
        if simulateImageReencodeDriftOnWrite {
            // Simulate macOS TIFF/PNG re-encoding producing slightly different bytes / hash.
            var modified = data
            modified.append(0x00)
            currentImage = modified
        } else {
            currentImage = data
        }
        changeCount += 1
        return true
    }
}

final class ClipboardAntiLoopTests: XCTestCase {
    func testTextNormalizationHashAndWritebackSuppressionPreventLoops() {
        let mock = MockPasteboard()
        let monitor = ClipboardMonitor(pasteboard: mock)
        var emitted: [ClipboardLocalPayload] = []
        monitor.onLocalClipboardChanged = { emitted.append($0) }

        // 1) Remote text applied -> Layer 2 changeCount suppresses immediate poll.
        let (_, sha) = ClipboardMonitor.normalizeTextAndHash("你好\r\n世界")
        XCTAssertEqual(monitor.applyRemoteText("你好\r\n世界", sha256: sha), .applied)
        XCTAssertEqual(mock.currentText, "你好\n世界")
        monitor.pollOnce()
        XCTAssertTrue(emitted.isEmpty)

        // 2) Even if another app bumps changeCount with the same logical CRLF text,
        // Layer 1 normalized hash suppresses re-broadcast.
        mock.currentText = "你好\r\n世界"
        mock.changeCount += 1
        monitor.pollOnce()
        XCTAssertTrue(emitted.isEmpty)

        // 3) Duplicate remote apply returns .ignoredDuplicate.
        XCTAssertEqual(monitor.applyRemoteText("你好\n世界", sha256: sha), .ignoredDuplicate)

        // 4) Concealed password manager item is skipped.
        mock.concealed = true
        mock.currentText = "SuperSecretPassword!"
        mock.changeCount += 1
        monitor.pollOnce()
        XCTAssertTrue(emitted.isEmpty)

        // 5) Genuine local user copy emits once.
        mock.concealed = false
        mock.currentText = "Local Mac Copy 中文"
        mock.changeCount += 1
        monitor.pollOnce()
        XCTAssertEqual(emitted.count, 1)
    }

    func testImageReencodeDriftIsSuppressedByChangeCountLayer() {
        let mock = MockPasteboard()
        mock.simulateImageReencodeDriftOnWrite = true
        let monitor = ClipboardMonitor(pasteboard: mock)
        var emitted: [ClipboardLocalPayload] = []
        monitor.onLocalClipboardChanged = { emitted.append($0) }

        let remotePNG = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x11, 0x22])
        let sha = ClipboardMonitor.sha256Hex(remotePNG)

        XCTAssertEqual(monitor.applyRemoteImage(remotePNG, mime: "image/png", sha256: sha), .applied)
        // Stored bytes differ (hash drifted), yet pollOnce must NOT re-emit because changeCount matches lastWrittenChangeCount.
        monitor.pollOnce()
        monitor.pollOnce()
        XCTAssertTrue(emitted.isEmpty)
    }
}
