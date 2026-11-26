import XCTest
import Darwin
@testable import SunDeckCLICore

final class SunDeckCLITests: XCTestCase {
    func testEnvParserSessionStartWithSunshineEnv() throws {
        let parsed = try EnvParser.parse(
            arguments: ["sundeck-cli", "session", "start", "--strict", "--scale", "hidpi_2x"],
            environment: [
                "SUNSHINE_CLIENT_WIDTH": "2560",
                "SUNSHINE_CLIENT_HEIGHT": "1600",
                "SUNSHINE_CLIENT_FPS": "120",
                "SUNSHINE_CLIENT_HDR": "1",
                "SUNSHINE_APP_NAME": "Xcode",
                "SUNDECK_SOCKET_PATH": "/tmp/custom-sundeck.sock"
            ]
        )

        XCTAssertTrue(parsed.strict)
        XCTAssertEqual(parsed.socketPath, "/tmp/custom-sundeck.sock")
        guard case .sessionStart(let payload) = parsed.command else {
            return XCTFail("Expected sessionStart command")
        }
        XCTAssertEqual(payload.action, "session_start")
        XCTAssertEqual(payload.clientWidth, 2560)
        XCTAssertEqual(payload.clientHeight, 1600)
        XCTAssertEqual(payload.clientFPS, 120)
        XCTAssertTrue(payload.hdr)
        XCTAssertEqual(payload.appName, "Xcode")
        XCTAssertEqual(payload.scaleMode, .hidpi2x)
        XCTAssertNotNil(UUID(uuidString: payload.requestId))
    }

    func testEnvParserDefaultsAndValidationErrors() throws {
        let parsed = try EnvParser.parse(
            arguments: ["sundeck-cli", "session", "start"],
            environment: [
                "SUNSHINE_CLIENT_WIDTH": "1920",
                "SUNSHINE_CLIENT_HEIGHT": "1080"
            ]
        )

        XCTAssertFalse(parsed.strict)
        guard case .sessionStart(let payload) = parsed.command else {
            return XCTFail("Expected sessionStart command")
        }
        XCTAssertEqual(payload.clientFPS, 60)
        XCTAssertFalse(payload.hdr)
        XCTAssertEqual(payload.appName, "Desktop")

        XCTAssertThrowsError(
            try EnvParser.parse(arguments: ["sundeck-cli", "session", "start"], environment: [:])
        ) { err in
            XCTAssertEqual((err as? CLIParseError)?.errorCode, "IPC_MISSING_ENV")
        }

        XCTAssertThrowsError(
            try EnvParser.parse(
                arguments: ["sundeck-cli", "session", "start"],
                environment: ["SUNSHINE_CLIENT_WIDTH": "100", "SUNSHINE_CLIENT_HEIGHT": "800"]
            )
        )
    }

    func testIPCClientRoundTripAndErrorCodes() throws {
        let socketPath = "/tmp/sd-cli-\(UUID().uuidString.prefix(8)).sock"
        defer { Darwin.unlink(socketPath) }

        // Unreachable socket -> strictExitCode 3
        do {
            _ = try IPCClient.send(command: .status(StatusPayload()), socketPath: socketPath, timeoutMs: 500)
            XCTFail("Expected connection error")
        } catch let err as IPCClientError {
            XCTAssertEqual(err.strictExitCode, 3)
        }

        // Start a minimal mock Unix socket server in background.
        let listenFD = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(listenFD, 0)
        defer { Darwin.close(listenFD) }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(socketPath.utf8)
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            buf.initializeMemory(as: UInt8.self, repeating: 0)
            for (i, b) in pathBytes.enumerated() { buf[i] = b }
        }
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(listenFD, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        XCTAssertEqual(bound, 0)
        XCTAssertEqual(Darwin.listen(listenFD, 4), 0)

        let serverDone = expectation(description: "mock server handled two requests")
        DispatchQueue.global().async {
            // 1. Valid response
            var c1Addr = sockaddr_un()
            var c1Len = socklen_t(MemoryLayout<sockaddr_un>.size)
            let c1 = withUnsafeMutablePointer(to: &c1Addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.accept(listenFD, $0, &c1Len)
                }
            }
            if c1 >= 0 {
                var buf = [UInt8](repeating: 0, count: 1024)
                _ = Darwin.read(c1, &buf, buf.count)
                let reply = #"{"ok":true,"active_display_id":null,"power_assertion_active":false,"companion_version":"0.1.0"}"# + "\n"
                _ = reply.withCString { Darwin.write(c1, $0, strlen($0)) }
                Darwin.close(c1)
            }

            // 2. Stalling response to verify client timeout
            var c2Addr = sockaddr_un()
            var c2Len = socklen_t(MemoryLayout<sockaddr_un>.size)
            let c2 = withUnsafeMutablePointer(to: &c2Addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.accept(listenFD, $0, &c2Len)
                }
            }
            if c2 >= 0 {
                Thread.sleep(forTimeInterval: 0.4)
                Darwin.close(c2)
            }
            serverDone.fulfill()
        }

        let res = try IPCClient.send(command: .status(StatusPayload()), socketPath: socketPath, timeoutMs: 1000)
        XCTAssertTrue(res.ok)

        do {
            _ = try IPCClient.send(command: .status(StatusPayload()), socketPath: socketPath, timeoutMs: 150)
            XCTFail("Expected timeout error")
        } catch let err as IPCClientError {
            XCTAssertEqual(err, .timeout(150))
            XCTAssertEqual(err.strictExitCode, 3)
        }

        wait(for: [serverDone], timeout: 2.0)
    }
}
