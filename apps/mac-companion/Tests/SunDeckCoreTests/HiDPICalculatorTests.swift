import XCTest
@testable import SunDeckCore

final class HiDPICalculatorTests: XCTestCase {
    func testAuto2560x1600Uses2xHiDPI() {
        let plan = HiDPICalculator.calculatePlan(clientWidth: 2560, clientHeight: 1600, clientFPS: 60)

        XCTAssertEqual(plan.targetLogicalWidth, 1280)
        XCTAssertEqual(plan.targetLogicalHeight, 800)
        XCTAssertTrue(plan.hiDPI)
        XCTAssertEqual(plan.maxPixelsWide, 2560)
        XCTAssertEqual(plan.maxPixelsHigh, 1600)
        XCTAssertGreaterThanOrEqual(plan.maxPixelsWide, plan.targetLogicalWidth * 2)
        XCTAssertGreaterThanOrEqual(plan.maxPixelsHigh, plan.targetLogicalHeight * 2)
        XCTAssertEqual(plan.modes.map { "\($0.width)x\($0.height)" }, ["1280x800", "2560x1600"])
    }

    func testAuto3840x2160Uses2xHiDPI() {
        let plan = HiDPICalculator.calculatePlan(clientWidth: 3840, clientHeight: 2160, clientFPS: 120)

        XCTAssertEqual(plan.targetLogicalWidth, 1920)
        XCTAssertEqual(plan.targetLogicalHeight, 1080)
        XCTAssertTrue(plan.hiDPI)
        XCTAssertEqual(plan.refreshRate, 120)
        XCTAssertEqual(plan.maxPixelsWide, 3840)
        XCTAssertEqual(plan.maxPixelsHigh, 2160)
        XCTAssertEqual(plan.modes.map { "\($0.width)x\($0.height)" }, ["1920x1080", "3840x2160"])
    }

    func testPortraitMobile1179x2556AutoAnd3x() {
        let autoPlan = HiDPICalculator.calculatePlan(clientWidth: 1179, clientHeight: 2556, clientFPS: 60)
        XCTAssertTrue(autoPlan.hiDPI)
        XCTAssertEqual(autoPlan.targetLogicalWidth % 2, 0)
        XCTAssertEqual(autoPlan.targetLogicalHeight % 2, 0)
        XCTAssertEqual(autoPlan.targetLogicalWidth, 590)
        XCTAssertEqual(autoPlan.targetLogicalHeight, 1278)
        XCTAssertGreaterThanOrEqual(autoPlan.maxPixelsWide, autoPlan.targetLogicalWidth * 2)
        XCTAssertGreaterThanOrEqual(autoPlan.maxPixelsHigh, autoPlan.targetLogicalHeight * 2)

        let plan3x = HiDPICalculator.calculatePlan(
            clientWidth: 1179,
            clientHeight: 2556,
            clientFPS: 60,
            scaleMode: .hidpi3x
        )
        XCTAssertTrue(plan3x.hiDPI)
        XCTAssertEqual(plan3x.targetLogicalWidth, 394)
        XCTAssertEqual(plan3x.targetLogicalHeight, 852)
        XCTAssertGreaterThanOrEqual(plan3x.maxPixelsWide, plan3x.targetLogicalWidth * 2)
        XCTAssertGreaterThanOrEqual(plan3x.maxPixelsHigh, plan3x.targetLogicalHeight * 2)
        XCTAssertEqual(plan3x.modes.first?.width, 394)
    }

    func test1080pIntermediateHiDPITiers() {
        let autoPlan = HiDPICalculator.calculatePlan(clientWidth: 1920, clientHeight: 1080, clientFPS: 60)
        XCTAssertTrue(autoPlan.hiDPI)
        XCTAssertEqual(autoPlan.targetLogicalWidth, 1280)
        XCTAssertEqual(autoPlan.targetLogicalHeight, 720)
        XCTAssertEqual(autoPlan.maxPixelsWide, 3840)
        XCTAssertEqual(autoPlan.maxPixelsHigh, 2160)
        XCTAssertEqual(autoPlan.modes.map { "\($0.width)x\($0.height)" }, ["1280x720", "1536x864", "1920x1080"])

        let plan125 = HiDPICalculator.calculatePlan(
            clientWidth: 1920,
            clientHeight: 1080,
            clientFPS: 60,
            scaleMode: .hidpi1_25x
        )
        XCTAssertTrue(plan125.hiDPI)
        XCTAssertEqual(plan125.targetLogicalWidth, 1536)
        XCTAssertEqual(plan125.targetLogicalHeight, 864)
        XCTAssertGreaterThanOrEqual(plan125.maxPixelsWide, plan125.targetLogicalWidth * 2)
        XCTAssertGreaterThanOrEqual(plan125.maxPixelsHigh, plan125.targetLogicalHeight * 2)

        let nativePlan = HiDPICalculator.calculatePlan(
            clientWidth: 1920,
            clientHeight: 1080,
            clientFPS: 60,
            scaleMode: .native1x
        )
        XCTAssertFalse(nativePlan.hiDPI)
        XCTAssertEqual(nativePlan.targetLogicalWidth, 1920)
        XCTAssertEqual(nativePlan.targetLogicalHeight, 1080)
        XCTAssertEqual(nativePlan.modes.count, 1)
    }

    func testSmallDisplay1280x800UsesNative1x() {
        let plan = HiDPICalculator.calculatePlan(clientWidth: 1280, clientHeight: 800, clientFPS: 60)

        XCTAssertFalse(plan.hiDPI)
        XCTAssertEqual(plan.targetLogicalWidth, 1280)
        XCTAssertEqual(plan.targetLogicalHeight, 800)
        XCTAssertEqual(plan.maxPixelsWide, 1280)
        XCTAssertEqual(plan.maxPixelsHigh, 800)
        XCTAssertEqual(plan.modes.map { "\($0.width)x\($0.height)" }, ["1280x800"])
    }

    func testEvenAlignmentAndAspectRatioPreservation() {
        let plan = HiDPICalculator.calculatePlan(clientWidth: 1366, clientHeight: 768, clientFPS: 60)
        XCTAssertEqual(plan.targetLogicalWidth % 2, 0)
        XCTAssertEqual(plan.targetLogicalHeight % 2, 0)
        XCTAssertEqual(plan.targetLogicalWidth, 1366)
        XCTAssertEqual(plan.targetLogicalHeight, 768)

        let oddPlan = HiDPICalculator.calculatePlan(clientWidth: 2561, clientHeight: 1601, clientFPS: 60)
        XCTAssertEqual(oddPlan.targetLogicalWidth % 2, 0)
        XCTAssertEqual(oddPlan.targetLogicalHeight % 2, 0)
    }
}
