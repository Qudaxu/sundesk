import Foundation
import XCTest
@testable import SunDeckCore

final class NetworkProfileAnd120HzTests: XCTestCase {
    func testLanIntentSuppressesRemoteAccessEvenWithPublicIPv6() {
        let candidates = [
            CandidateNetworkAddress(address: "192.168.1.50", interfaceName: "en0", kind: .lanIPv4, isIPv6: false),
            CandidateNetworkAddress(address: "100.100.1.2", interfaceName: "utun4", kind: .tailscaleIPv4, isIPv6: false),
            CandidateNetworkAddress(address: "2409:8a00::1234", interfaceName: "en0", kind: .publicIPv6, isIPv6: true)
        ]

        let lanProfile = NetworkAddressDiscovery.buildNetworkProfile(from: candidates, remoteAccessIntent: false)
        XCTAssertFalse(lanProfile.remoteAccessEnabled)
        XCTAssertEqual(lanProfile.lanHosts, ["192.168.1.50"])
        XCTAssertNil(lanProfile.tailscaleHost)
        XCTAssertTrue(lanProfile.publicIPv6Hosts.isEmpty)

        let remoteProfile = NetworkAddressDiscovery.buildNetworkProfile(from: candidates, remoteAccessIntent: true)
        XCTAssertTrue(remoteProfile.remoteAccessEnabled)
        XCTAssertEqual(remoteProfile.tailscaleHost, "100.100.1.2")
        XCTAssertEqual(remoteProfile.lanHosts, ["192.168.1.50"])
        XCTAssertEqual(remoteProfile.publicIPv6Hosts, ["2409:8a00::1234"])
    }

    func test120HzModeSelectionDoesNotAccept60HzWhen120HzIsRequested() {
        let plan = HiDPICalculator.calculatePlan(
            clientWidth: 2560,
            clientHeight: 1440,
            clientFPS: 120,
            scaleMode: .hidpi2x
        )
        XCTAssertEqual(plan.refreshRate, 120)
        XCTAssertEqual(plan.modes.first?.refreshRate, 120.0)

        let old60Only = [
            DisplayTopologyManager.ModeDescriptor(width: 1280, height: 720, pixelWidth: 2560, pixelHeight: 1440, refreshRate: 60.0)
        ]
        XCTAssertFalse(DisplayTopologyManager.hasExactMatchingMode(descriptors: old60Only, plan: plan))

        let with120 = [
            DisplayTopologyManager.ModeDescriptor(width: 1280, height: 720, pixelWidth: 2560, pixelHeight: 1440, refreshRate: 60.0),
            DisplayTopologyManager.ModeDescriptor(width: 1280, height: 720, pixelWidth: 2560, pixelHeight: 1440, refreshRate: 120.0)
        ]
        XCTAssertTrue(DisplayTopologyManager.hasExactMatchingMode(descriptors: with120, plan: plan))
        XCTAssertEqual(DisplayTopologyManager.selectBestModeIndex(descriptors: with120, plan: plan), 1)
    }
}
