import Foundation
import CoreGraphics
import ColorSync

public enum DisplayHealthState: Equatable, Sendable {
    case healthy
    case onlineModeUnavailable
    case offline
}

public struct DisplaySnapshotEntry: Equatable, Sendable {
    public let displayID: CGDirectDisplayID
    public let uuidString: String
    public let vendorNumber: UInt32
    public let modelNumber: UInt32
    public let serialNumber: UInt32
    public let origin: CGPoint
    public let isMain: Bool
}

public struct DisplaySnapshot: Equatable, Sendable {
    public let mainDisplayUUID: String?
    public let mainDisplayID: CGDirectDisplayID
    public let displays: [DisplaySnapshotEntry]
}

public struct AppliedDisplayMode: Equatable, Sendable {
    public let logicalWidth: Int
    public let logicalHeight: Int
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let hiDPI: Bool
    public let refreshRate: Int
}

public enum DisplayTopologyError: Error, LocalizedError, Sendable {
    case displayNotOnline(CGDirectDisplayID)
    case noMatchingDisplayMode(CGDirectDisplayID)
    case configurationFailed(CGError, String)

    public var errorDescription: String? {
        switch self {
        case .displayNotOnline(let id):
            return "Virtual display \(id) did not become online in WindowServer within timeout."
        case .noMatchingDisplayMode(let id):
            return "No matching display mode found for virtual display \(id)."
        case .configurationFailed(let err, let context):
            return "\(context) failed with CGError \(err.rawValue)."
        }
    }
}

public final class DisplayTopologyManager: Sendable {
    private let logger: StructuredLogger?

    public init(logger: StructuredLogger? = nil) {
        self.logger = logger
    }

    public func displayHealthState(_ displayID: CGDirectDisplayID) -> DisplayHealthState {
        guard CGDisplayIsOnline(displayID) != 0 else {
            return .offline
        }
        guard CGDisplayCopyDisplayMode(displayID) != nil else {
            return .onlineModeUnavailable
        }
        return .healthy
    }

    public func isDisplayHealthy(_ displayID: CGDirectDisplayID) -> Bool {
        displayHealthState(displayID) == .healthy
    }

    public func captureSnapshot(excluding excludedDisplayID: CGDirectDisplayID? = nil) -> DisplaySnapshot? {
        let onlineIDs = onlineDisplayIDs().filter { $0 != excludedDisplayID }
        guard !onlineIDs.isEmpty else {
            return nil
        }

        let currentMainID = CGMainDisplayID()
        var entries: [DisplaySnapshotEntry] = []
        entries.reserveCapacity(onlineIDs.count)

        var mainUUID: String?
        for displayID in onlineIDs {
            guard isDisplayHealthy(displayID) else {
                logger?.warn(
                    "topology.skipped_unhealthy_display",
                    "Skipping unhealthy display without active mode during topology snapshot.",
                    fields: [
                        "display_id": .int(Int(displayID)),
                        "vendor": .int(Int(CGDisplayVendorNumber(displayID))),
                        "model": .int(Int(CGDisplayModelNumber(displayID)))
                    ]
                )
                continue
            }
            guard let uuid = uuidString(for: displayID) else { continue }
            let bounds = CGDisplayBounds(displayID)
            let isMain = (displayID == currentMainID)
            if isMain {
                mainUUID = uuid
            }
            entries.append(
                DisplaySnapshotEntry(
                    displayID: displayID,
                    uuidString: uuid,
                    vendorNumber: CGDisplayVendorNumber(displayID),
                    modelNumber: CGDisplayModelNumber(displayID),
                    serialNumber: CGDisplaySerialNumber(displayID),
                    origin: bounds.origin,
                    isMain: isMain
                )
            )
        }

        guard !entries.isEmpty else {
            return nil
        }

        if mainUUID == nil {
            mainUUID = entries.first?.uuidString
        }

        logger?.info(
            "topology.snapshot_captured",
            "Captured display topology snapshot.",
            fields: [
                "healthy_display_count": .int(entries.count),
                "main_display_id": .int(Int(currentMainID))
            ]
        )

        return DisplaySnapshot(
            mainDisplayUUID: mainUUID,
            mainDisplayID: currentMainID,
            displays: entries
        )
    }

    public func waitForDisplayOnline(_ displayID: CGDirectDisplayID, timeout: TimeInterval = 2.0) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let online = onlineDisplayIDs()
            if online.contains(displayID), !allDisplayModes(for: displayID).isEmpty {
                return true
            }
            Thread.sleep(forTimeInterval: 0.025)
        }
        return onlineDisplayIDs().contains(displayID) && !allDisplayModes(for: displayID).isEmpty
    }

    public func waitForMatchingMode(
        displayID: CGDirectDisplayID,
        plan: VirtualDisplayPlan,
        timeout: TimeInterval = 1.5
    ) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let modes = allDisplayModes(for: displayID)
            if hasExactMatchingMode(in: modes, plan: plan) {
                return true
            }
            Thread.sleep(forTimeInterval: 0.025)
        }
        return hasExactMatchingMode(in: allDisplayModes(for: displayID), plan: plan)
    }

    public func activateVirtualDisplayAsMain(
        displayID: CGDirectDisplayID,
        plan: VirtualDisplayPlan
    ) throws -> AppliedDisplayMode {
        guard waitForDisplayOnline(displayID, timeout: 2.0) else {
            throw DisplayTopologyError.displayNotOnline(displayID)
        }
        let exactModeAvailable = waitForMatchingMode(displayID: displayID, plan: plan, timeout: 1.5)
        if !exactModeAvailable {
            logger?.warn(
                "topology.exact_mode_not_advertised",
                "Target virtual display mode was not advertised within timeout; falling back to closest mode.",
                fields: [
                    "display_id": .int(Int(displayID)),
                    "target_logical_width": .int(plan.targetLogicalWidth),
                    "target_logical_height": .int(plan.targetLogicalHeight),
                    "hidpi": .bool(plan.hiDPI),
                    "refresh_rate": .int(plan.refreshRate)
                ]
            )
        }

        let modes = allDisplayModes(for: displayID)
        guard let selectedMode = selectBestMode(from: modes, plan: plan) else {
            throw DisplayTopologyError.noMatchingDisplayMode(displayID)
        }

        var configRef: CGDisplayConfigRef?
        let beginErr = CGBeginDisplayConfiguration(&configRef)
        guard beginErr == .success, let config = configRef else {
            throw DisplayTopologyError.configurationFailed(beginErr, "CGBeginDisplayConfiguration")
        }

        let modeErr = CGConfigureDisplayWithDisplayMode(config, displayID, selectedMode, nil)
        if modeErr != .success {
            CGCancelDisplayConfiguration(config)
            throw DisplayTopologyError.configurationFailed(modeErr, "CGConfigureDisplayWithDisplayMode")
        }

        // Shift other displays currently positioned at (0, 0) so WindowServer cleanly promotes virtual display as main.
        let otherOnline = onlineDisplayIDs().filter { $0 != displayID }
        var offsetX = Int32(selectedMode.width)
        for otherID in otherOnline {
            guard isDisplayHealthy(otherID) else {
                logger?.warn(
                    "topology.skip_shift_unhealthy",
                    "Skipping unhealthy display without active mode while shifting origin.",
                    fields: ["display_id": .int(Int(otherID))]
                )
                continue
            }
            let origin = CGDisplayBounds(otherID).origin
            if Int32(origin.x) == 0 && Int32(origin.y) == 0 {
                let shiftErr = CGConfigureDisplayOrigin(config, otherID, offsetX, 0)
                if shiftErr != .success {
                    logger?.warn(
                        "topology.shift_warning",
                        "Failed to shift prior main display before setting virtual display origin.",
                        fields: ["display_id": .int(Int(otherID)), "cg_error": .int(Int(shiftErr.rawValue))]
                    )
                }
                offsetX += Int32(max(1, CGDisplayPixelsWide(otherID)))
            }
        }

        let originErr = CGConfigureDisplayOrigin(config, displayID, 0, 0)
        if originErr != .success {
            CGCancelDisplayConfiguration(config)
            throw DisplayTopologyError.configurationFailed(originErr, "CGConfigureDisplayOrigin")
        }

        let completeErr = CGCompleteDisplayConfiguration(config, .forSession)
        if completeErr != .success {
            CGCancelDisplayConfiguration(config)
            throw DisplayTopologyError.configurationFailed(completeErr, "CGCompleteDisplayConfiguration")
        }

        // Wait briefly for WindowServer to settle the new main display and active mode before returning to Sunshine.
        let selectedDescriptor = ModeDescriptor(
            width: selectedMode.width,
            height: selectedMode.height,
            pixelWidth: selectedMode.pixelWidth,
            pixelHeight: selectedMode.pixelHeight,
            refreshRate: selectedMode.refreshRate
        )
        let settleDeadline = Date().addingTimeInterval(0.5)
        var settled = false
        while Date() < settleDeadline {
            if CGMainDisplayID() == displayID,
               let current = CGDisplayCopyDisplayMode(displayID) {
                let currentDesc = ModeDescriptor(
                    width: current.width,
                    height: current.height,
                    pixelWidth: current.pixelWidth,
                    pixelHeight: current.pixelHeight,
                    refreshRate: current.refreshRate
                )
                if Self.modeMatchesDescriptor(currentDesc, target: selectedDescriptor) {
                    settled = true
                    break
                }
            }
            Thread.sleep(forTimeInterval: 0.025)
        }
        if !settled || !Self.modeMatchesPlan(selectedDescriptor, plan: plan) {
            logger?.warn(
                "topology.mode_settle_warning",
                "Virtual display main activation completed without exact mode settle match.",
                fields: [
                    "display_id": .int(Int(displayID)),
                    "settled": .bool(settled),
                    "target_matches_plan": .bool(Self.modeMatchesPlan(selectedDescriptor, plan: plan)),
                    "logical_width": .int(selectedMode.width),
                    "logical_height": .int(selectedMode.height),
                    "pixel_width": .int(selectedMode.pixelWidth),
                    "pixel_height": .int(selectedMode.pixelHeight),
                    "refresh_rate": .double(selectedMode.refreshRate)
                ]
            )
        }

        // Center the cursor on the new virtual display so remote mouse input immediately targets it.
        let centerPoint = CGPoint(x: Double(selectedMode.width) / 2.0, y: Double(selectedMode.height) / 2.0)
        CGWarpMouseCursorPosition(centerPoint)

        let appliedHiDPI = selectedMode.pixelWidth > selectedMode.width
        let refresh = selectedMode.refreshRate > 0 ? Int(selectedMode.refreshRate.rounded()) : plan.refreshRate
        return AppliedDisplayMode(
            logicalWidth: selectedMode.width,
            logicalHeight: selectedMode.height,
            pixelWidth: selectedMode.pixelWidth,
            pixelHeight: selectedMode.pixelHeight,
            hiDPI: appliedHiDPI,
            refreshRate: refresh
        )
    }

    public func applyDisplayModeOnly(
        displayID: CGDirectDisplayID,
        plan: VirtualDisplayPlan
    ) throws -> AppliedDisplayMode {
        guard waitForDisplayOnline(displayID, timeout: 2.0) else {
            throw DisplayTopologyError.displayNotOnline(displayID)
        }
        let exactModeAvailable = waitForMatchingMode(displayID: displayID, plan: plan, timeout: 1.5)
        if !exactModeAvailable {
            logger?.warn(
                "topology.exact_mode_not_advertised",
                "Target virtual display mode was not advertised within timeout; falling back to closest mode.",
                fields: [
                    "display_id": .int(Int(displayID)),
                    "target_logical_width": .int(plan.targetLogicalWidth),
                    "target_logical_height": .int(plan.targetLogicalHeight),
                    "hidpi": .bool(plan.hiDPI),
                    "refresh_rate": .int(plan.refreshRate)
                ]
            )
        }

        let modes = allDisplayModes(for: displayID)
        guard let selectedMode = selectBestMode(from: modes, plan: plan) else {
            throw DisplayTopologyError.noMatchingDisplayMode(displayID)
        }

        var configRef: CGDisplayConfigRef?
        let beginErr = CGBeginDisplayConfiguration(&configRef)
        guard beginErr == .success, let config = configRef else {
            throw DisplayTopologyError.configurationFailed(beginErr, "CGBeginDisplayConfiguration")
        }

        let modeErr = CGConfigureDisplayWithDisplayMode(config, displayID, selectedMode, nil)
        if modeErr != .success {
            CGCancelDisplayConfiguration(config)
            throw DisplayTopologyError.configurationFailed(modeErr, "CGConfigureDisplayWithDisplayMode")
        }

        let completeErr = CGCompleteDisplayConfiguration(config, .forSession)
        if completeErr != .success {
            CGCancelDisplayConfiguration(config)
            throw DisplayTopologyError.configurationFailed(completeErr, "CGCompleteDisplayConfiguration")
        }

        let selectedDescriptor = ModeDescriptor(
            width: selectedMode.width,
            height: selectedMode.height,
            pixelWidth: selectedMode.pixelWidth,
            pixelHeight: selectedMode.pixelHeight,
            refreshRate: selectedMode.refreshRate
        )
        let settleDeadline = Date().addingTimeInterval(0.5)
        var settled = false
        while Date() < settleDeadline {
            if let current = CGDisplayCopyDisplayMode(displayID) {
                let currentDesc = ModeDescriptor(
                    width: current.width,
                    height: current.height,
                    pixelWidth: current.pixelWidth,
                    pixelHeight: current.pixelHeight,
                    refreshRate: current.refreshRate
                )
                if Self.modeMatchesDescriptor(currentDesc, target: selectedDescriptor) {
                    settled = true
                    break
                }
            }
            Thread.sleep(forTimeInterval: 0.025)
        }
        if !settled || !Self.modeMatchesPlan(selectedDescriptor, plan: plan) {
            logger?.warn(
                "topology.mode_apply_settle_warning",
                "Virtual display mode update completed without exact mode settle match.",
                fields: [
                    "display_id": .int(Int(displayID)),
                    "settled": .bool(settled),
                    "target_matches_plan": .bool(Self.modeMatchesPlan(selectedDescriptor, plan: plan)),
                    "logical_width": .int(selectedMode.width),
                    "logical_height": .int(selectedMode.height),
                    "pixel_width": .int(selectedMode.pixelWidth),
                    "pixel_height": .int(selectedMode.pixelHeight),
                    "refresh_rate": .double(selectedMode.refreshRate)
                ]
            )
        }

        let appliedHiDPI = selectedMode.pixelWidth > selectedMode.width
        let refresh = selectedMode.refreshRate > 0 ? Int(selectedMode.refreshRate.rounded()) : plan.refreshRate
        return AppliedDisplayMode(
            logicalWidth: selectedMode.width,
            logicalHeight: selectedMode.height,
            pixelWidth: selectedMode.pixelWidth,
            pixelHeight: selectedMode.pixelHeight,
            hiDPI: appliedHiDPI,
            refreshRate: refresh
        )
    }

    @discardableResult
    public func restoreSnapshot(
        _ snapshot: DisplaySnapshot?,
        excludingVirtualDisplayID: CGDirectDisplayID?,
        waitForVirtualDisplayOffline: Bool = true
    ) -> Bool {
        if waitForVirtualDisplayOffline, let virtualID = excludingVirtualDisplayID {
            let deadline = Date().addingTimeInterval(1.0)
            while Date() < deadline {
                if !onlineDisplayIDs().contains(virtualID) {
                    break
                }
                Thread.sleep(forTimeInterval: 0.025)
            }
        }

        guard let snapshot else {
            return false
        }

        let currentOnline = onlineDisplayIDs().filter { $0 != excludingVirtualDisplayID && isDisplayHealthy($0) }
        guard !currentOnline.isEmpty else {
            logger?.info(
                "topology.headless_no_healthy_displays",
                "No healthy displays remain after virtual display teardown; skipping topology restore."
            )
            return false
        }

        var uuidToCurrentID: [String: CGDirectDisplayID] = [:]
        for id in currentOnline {
            if let uuid = uuidString(for: id) {
                uuidToCurrentID[uuid] = id
            }
        }

        var configRef: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&configRef) == .success, let config = configRef else {
            logger?.warn("topology.restore_begin_failed", "CGBeginDisplayConfiguration failed during restore.")
            return false
        }

        var restoredMain = false
        var restoredAny = false
        let targetMainID: CGDirectDisplayID? = {
            if let mainUUID = snapshot.mainDisplayUUID, let byUUID = uuidToCurrentID[mainUUID] {
                return byUUID
            }
            if let mainEntry = snapshot.displays.first(where: { $0.isMain }) {
                return currentOnline.first {
                    CGDisplayVendorNumber($0) == mainEntry.vendorNumber &&
                    CGDisplayModelNumber($0) == mainEntry.modelNumber &&
                    CGDisplaySerialNumber($0) == mainEntry.serialNumber
                }
            }
            return nil
        }()

        if let mainID = targetMainID {
            // In persistent standby mode the virtual display remains online at (0, 0);
            // shift it away first so WindowServer cleanly promotes targetMainID back to (0, 0).
            if !waitForVirtualDisplayOffline,
               let virtualID = excludingVirtualDisplayID,
               isDisplayHealthy(virtualID) {
                let virtualOrigin = CGDisplayBounds(virtualID).origin
                if Int32(virtualOrigin.x) == 0 && Int32(virtualOrigin.y) == 0 {
                    let shiftX = Int32(max(1, CGDisplayPixelsWide(mainID)))
                    let shiftErr = CGConfigureDisplayOrigin(config, virtualID, shiftX, 0)
                    if shiftErr != .success {
                        logger?.warn(
                            "topology.restore_shift_virtual_warning",
                            "Failed to shift persistent virtual display away from origin during restore.",
                            fields: ["display_id": .int(Int(virtualID)), "cg_error": .int(Int(shiftErr.rawValue))]
                        )
                    }
                }
            }

            let err = CGConfigureDisplayOrigin(config, mainID, 0, 0)
            if err == .success {
                restoredMain = true
                restoredAny = true
            }
        }

        for entry in snapshot.displays {
            guard entry.uuidString != snapshot.mainDisplayUUID,
                  let liveID = uuidToCurrentID[entry.uuidString] else {
                continue
            }
            let x = Int32(entry.origin.x.rounded())
            let y = Int32(entry.origin.y.rounded())
            if x == 0 && y == 0 {
                continue
            }
            let err = CGConfigureDisplayOrigin(config, liveID, x, y)
            if err == .success {
                restoredAny = true
            }
        }

        guard restoredAny else {
            CGCancelDisplayConfiguration(config)
            return false
        }

        let completeErr = CGCompleteDisplayConfiguration(config, .forSession)
        if completeErr != .success {
            CGCancelDisplayConfiguration(config)
            logger?.warn(
                "topology.restore_complete_failed",
                "CGCompleteDisplayConfiguration failed during restore.",
                fields: ["cg_error": .int(Int(completeErr.rawValue))]
            )
            return false
        }

        return restoredMain
    }

    public func onlineDisplayIDs() -> [CGDirectDisplayID] {
        var displayCount: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &displayCount) == .success, displayCount > 0 else {
            return []
        }
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(displayCount))
        var actualCount: UInt32 = 0
        guard CGGetOnlineDisplayList(displayCount, &displays, &actualCount) == .success else {
            return []
        }
        return Array(displays.prefix(Int(actualCount)))
    }

    private func allDisplayModes(for displayID: CGDirectDisplayID) -> [CGDisplayMode] {
        let options: NSDictionary = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue as Any]
        guard let cfArray = CGDisplayCopyAllDisplayModes(displayID, options) else {
            return []
        }
        return cfArray as? [CGDisplayMode] ?? []
    }

    public struct ModeDescriptor: Equatable, Sendable {
        public let width: Int
        public let height: Int
        public let pixelWidth: Int
        public let pixelHeight: Int
        public let refreshRate: Double

        public init(width: Int, height: Int, pixelWidth: Int, pixelHeight: Int, refreshRate: Double) {
            self.width = width
            self.height = height
            self.pixelWidth = pixelWidth
            self.pixelHeight = pixelHeight
            self.refreshRate = refreshRate
        }
    }

    public static func modeMatchesPlan(_ mode: ModeDescriptor, plan: VirtualDisplayPlan) -> Bool {
        guard mode.width == plan.targetLogicalWidth && mode.height == plan.targetLogicalHeight else {
            return false
        }
        let expectedScale = plan.hiDPI ? 2 : 1
        guard mode.pixelWidth == plan.targetLogicalWidth * expectedScale &&
              mode.pixelHeight == plan.targetLogicalHeight * expectedScale else {
            return false
        }
        let targetRate = Double(plan.refreshRate)
        if targetRate > 0, mode.refreshRate > 0.5 {
            return abs(mode.refreshRate - targetRate) <= 1.5
        }
        return true
    }

    public static func modeMatchesDescriptor(_ current: ModeDescriptor, target: ModeDescriptor) -> Bool {
        guard current.width == target.width && current.height == target.height else {
            return false
        }
        guard current.pixelWidth == target.pixelWidth && current.pixelHeight == target.pixelHeight else {
            return false
        }
        if target.refreshRate > 0.5, current.refreshRate > 0.5 {
            return abs(current.refreshRate - target.refreshRate) <= 1.5
        }
        return true
    }

    public static func hasExactMatchingMode(descriptors: [ModeDescriptor], plan: VirtualDisplayPlan) -> Bool {
        descriptors.contains { modeMatchesPlan($0, plan: plan) }
    }

    public static func selectBestModeIndex(descriptors: [ModeDescriptor], plan: VirtualDisplayPlan) -> Int? {
        let exactLogicalIndices = descriptors.indices.filter { idx in
            let mode = descriptors[idx]
            return mode.width == plan.targetLogicalWidth && mode.height == plan.targetLogicalHeight
        }
        let candidateIndices = exactLogicalIndices.isEmpty ? Array(descriptors.indices) : exactLogicalIndices
        guard !candidateIndices.isEmpty else {
            return nil
        }

        let targetRate = Double(plan.refreshRate)
        return candidateIndices.sorted { lhsIdx, rhsIdx in
            let lhs = descriptors[lhsIdx]
            let rhs = descriptors[rhsIdx]
            let lhsIsHiDPI = lhs.pixelWidth > lhs.width
            let rhsIsHiDPI = rhs.pixelWidth > rhs.width

            if lhsIsHiDPI != rhsIsHiDPI {
                return plan.hiDPI ? lhsIsHiDPI : !lhsIsHiDPI
            }

            let lhsRateDiff = abs(lhs.refreshRate - targetRate)
            let rhsRateDiff = abs(rhs.refreshRate - targetRate)
            if abs(lhsRateDiff - rhsRateDiff) > 0.01 {
                return lhsRateDiff < rhsRateDiff
            }

            return lhs.pixelWidth > rhs.pixelWidth
        }.first
    }

    private func hasExactMatchingMode(in modes: [CGDisplayMode], plan: VirtualDisplayPlan) -> Bool {
        let descriptors = modes.map {
            ModeDescriptor(
                width: $0.width,
                height: $0.height,
                pixelWidth: $0.pixelWidth,
                pixelHeight: $0.pixelHeight,
                refreshRate: $0.refreshRate
            )
        }
        return Self.hasExactMatchingMode(descriptors: descriptors, plan: plan)
    }

    private func selectBestMode(from modes: [CGDisplayMode], plan: VirtualDisplayPlan) -> CGDisplayMode? {
        let descriptors = modes.map {
            ModeDescriptor(
                width: $0.width,
                height: $0.height,
                pixelWidth: $0.pixelWidth,
                pixelHeight: $0.pixelHeight,
                refreshRate: $0.refreshRate
            )
        }
        guard let idx = Self.selectBestModeIndex(descriptors: descriptors, plan: plan) else {
            return nil
        }
        return modes[idx]
    }

    private func uuidString(for displayID: CGDirectDisplayID) -> String? {
        guard let unmanagedUUID = CGDisplayCreateUUIDFromDisplayID(displayID) else {
            return nil
        }
        let cfUUID = unmanagedUUID.takeRetainedValue()
        return CFUUIDCreateString(nil, cfUUID) as String?
    }
}
