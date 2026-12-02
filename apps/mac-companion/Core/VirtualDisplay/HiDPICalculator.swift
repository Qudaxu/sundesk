import Foundation
import CoreGraphics

public struct DisplayModeSpec: Equatable, Sendable {
    public let width: Int
    public let height: Int
    public let refreshRate: Double

    public init(width: Int, height: Int, refreshRate: Double) {
        self.width = width
        self.height = height
        self.refreshRate = refreshRate
    }
}

public struct VirtualDisplayPlan: Equatable, Sendable {
    public let clientWidth: Int
    public let clientHeight: Int
    public let targetLogicalWidth: Int
    public let targetLogicalHeight: Int
    public let hiDPI: Bool
    public let maxPixelsWide: Int
    public let maxPixelsHigh: Int
    public let refreshRate: Int
    public let sizeInMillimeters: CGSize
    public let modes: [DisplayModeSpec]

    public init(
        clientWidth: Int,
        clientHeight: Int,
        targetLogicalWidth: Int,
        targetLogicalHeight: Int,
        hiDPI: Bool,
        maxPixelsWide: Int,
        maxPixelsHigh: Int,
        refreshRate: Int,
        sizeInMillimeters: CGSize,
        modes: [DisplayModeSpec]
    ) {
        self.clientWidth = clientWidth
        self.clientHeight = clientHeight
        self.targetLogicalWidth = targetLogicalWidth
        self.targetLogicalHeight = targetLogicalHeight
        self.hiDPI = hiDPI
        self.maxPixelsWide = maxPixelsWide
        self.maxPixelsHigh = maxPixelsHigh
        self.refreshRate = refreshRate
        self.sizeInMillimeters = sizeInMillimeters
        self.modes = modes
    }
}

public enum HiDPICalculator {
    private static let minLogicalWidth = 320
    private static let minLogicalHeight = 240
    private static let defaultDiagonalMillimeters = 685.8  // ~27-inch reference diagonal

    public static func calculatePlan(
        clientWidth: Int,
        clientHeight: Int,
        clientFPS: Int,
        scaleMode: ScaleMode? = nil
    ) -> VirtualDisplayPlan {
        let clampedWidth = max(minLogicalWidth, clientWidth)
        let clampedHeight = max(minLogicalHeight, clientHeight)
        let clampedFPS = min(240, max(1, clientFPS))
        let fpsDouble = Double(clampedFPS)

        let effectiveMode = scaleMode ?? .auto
        let longSide = max(clampedWidth, clampedHeight)

        let target: (width: Int, height: Int)
        let hiDPI: Bool
        let maxPixels: (width: Int, height: Int)
        var rawModes: [(Int, Int)] = []

        switch effectiveMode {
        case .auto:
            if longSide >= 2556 {
                let scaled2x = scaledDimensions(width: clampedWidth, height: clampedHeight, divisor: 2.0)
                let native = scaledDimensions(width: clampedWidth, height: clampedHeight, divisor: 1.0)
                target = scaled2x
                hiDPI = true
                maxPixels = (max(clampedWidth, target.width * 2), max(clampedHeight, target.height * 2))
                rawModes = [scaled2x, native]
            } else if longSide >= 1920 {
                let scaled15 = scaledDimensions(width: clampedWidth, height: clampedHeight, divisor: 1.5)
                let scaled125 = scaledDimensions(width: clampedWidth, height: clampedHeight, divisor: 1.25)
                let native = scaledDimensions(width: clampedWidth, height: clampedHeight, divisor: 1.0)
                target = scaled15
                hiDPI = true
                maxPixels = (max(clampedWidth * 2, target.width * 2), max(clampedHeight * 2, target.height * 2))
                rawModes = [scaled15, scaled125, native]
            } else {
                let native = scaledDimensions(width: clampedWidth, height: clampedHeight, divisor: 1.0)
                target = native
                hiDPI = false
                maxPixels = (max(clampedWidth, target.width), max(clampedHeight, target.height))
                rawModes = [native]
            }

        case .hidpi3x:
            let scaled3x = scaledDimensions(width: clampedWidth, height: clampedHeight, divisor: 3.0)
            let scaled2x = scaledDimensions(width: clampedWidth, height: clampedHeight, divisor: 2.0)
            let native = scaledDimensions(width: clampedWidth, height: clampedHeight, divisor: 1.0)
            target = scaled3x
            hiDPI = true
            maxPixels = (max(clampedWidth, target.width * 2), max(clampedHeight, target.height * 2))
            rawModes = [scaled3x, scaled2x, native]

        case .hidpi2x:
            let scaled2x = scaledDimensions(width: clampedWidth, height: clampedHeight, divisor: 2.0)
            let native = scaledDimensions(width: clampedWidth, height: clampedHeight, divisor: 1.0)
            target = scaled2x
            hiDPI = true
            maxPixels = (max(clampedWidth, target.width * 2), max(clampedHeight, target.height * 2))
            rawModes = [scaled2x, native]

        case .hidpi1_5x:
            let scaled15 = scaledDimensions(width: clampedWidth, height: clampedHeight, divisor: 1.5)
            let scaled125 = scaledDimensions(width: clampedWidth, height: clampedHeight, divisor: 1.25)
            let native = scaledDimensions(width: clampedWidth, height: clampedHeight, divisor: 1.0)
            target = scaled15
            hiDPI = true
            maxPixels = (max(clampedWidth * 2, target.width * 2), max(clampedHeight * 2, target.height * 2))
            rawModes = [scaled15, scaled125, native]

        case .hidpi1_25x:
            let scaled125 = scaledDimensions(width: clampedWidth, height: clampedHeight, divisor: 1.25)
            let scaled15 = scaledDimensions(width: clampedWidth, height: clampedHeight, divisor: 1.5)
            let native = scaledDimensions(width: clampedWidth, height: clampedHeight, divisor: 1.0)
            target = scaled125
            hiDPI = true
            maxPixels = (max(clampedWidth * 2, target.width * 2), max(clampedHeight * 2, target.height * 2))
            rawModes = [scaled125, scaled15, native]

        case .native1x:
            let native = scaledDimensions(width: clampedWidth, height: clampedHeight, divisor: 1.0)
            target = native
            hiDPI = false
            maxPixels = (max(clampedWidth, target.width), max(clampedHeight, target.height))
            rawModes = [native]
        }

        let modes = deduplicateModes(rawModes, refreshRate: fpsDouble)
        let physicalSize = proportionalSizeInMillimeters(width: clampedWidth, height: clampedHeight)

        return VirtualDisplayPlan(
            clientWidth: clampedWidth,
            clientHeight: clampedHeight,
            targetLogicalWidth: target.width,
            targetLogicalHeight: target.height,
            hiDPI: hiDPI,
            maxPixelsWide: maxPixels.width,
            maxPixelsHigh: maxPixels.height,
            refreshRate: clampedFPS,
            sizeInMillimeters: physicalSize,
            modes: modes
        )
    }

    public static func alignEven(_ value: Double, min minValue: Int) -> Int {
        let roundedEven = Int((value / 2.0).rounded()) * 2
        return max(minValue, roundedEven)
    }

    public static func availableScaleModes(
        clientWidth: Int,
        clientHeight: Int,
        dynamicHiDPIAllowed: Bool = true
    ) -> [ScaleMode] {
        guard dynamicHiDPIAllowed else {
            return [.native1x]
        }
        let longSide = max(clientWidth, clientHeight)
        if longSide >= 3000 {
            return [.auto, .hidpi3x, .hidpi2x, .hidpi1_5x, .hidpi1_25x, .native1x]
        }
        if longSide >= 1920 {
            return [.auto, .hidpi2x, .hidpi1_5x, .hidpi1_25x, .native1x]
        }
        if longSide >= 1280 {
            return [.auto, .hidpi1_25x, .native1x]
        }
        return [.auto, .native1x]
    }

    private static func scaledDimensions(width: Int, height: Int, divisor: Double) -> (width: Int, height: Int) {
        (
            alignEven(Double(width) / divisor, min: minLogicalWidth),
            alignEven(Double(height) / divisor, min: minLogicalHeight)
        )
    }

    private static func deduplicateModes(_ pairs: [(Int, Int)], refreshRate: Double) -> [DisplayModeSpec] {
        var seen = Set<String>()
        var specs: [DisplayModeSpec] = []
        specs.reserveCapacity(pairs.count)
        for (w, h) in pairs {
            let key = "\(w)x\(h)"
            if seen.insert(key).inserted {
                specs.append(DisplayModeSpec(width: w, height: h, refreshRate: refreshRate))
            }
        }
        return specs
    }

    private static func proportionalSizeInMillimeters(width: Int, height: Int) -> CGSize {
        let w = Double(width)
        let h = Double(height)
        let diagonalPixels = (w * w + h * h).squareRoot()
        guard diagonalPixels > 0 else {
            return CGSize(width: 600.0, height: 375.0)
        }
        let scale = defaultDiagonalMillimeters / diagonalPixels
        return CGSize(width: (w * scale).rounded(), height: (h * scale).rounded())
    }
}
