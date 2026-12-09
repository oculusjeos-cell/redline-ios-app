import XCTest
@testable import Redline

/// The rules every draggable sheet shares: where a released drag lands, and how it stretches past an end.
final class SheetPhysicsTests: XCTestCase {
    private let stops: [CGFloat] = [190, 470, 740]

    func testALiftWithNoSpeedStaysOnTheNearestStop() {
        XCTAssertEqual(SheetPhysics.landing(height: 430, velocity: 0, stops: stops), 1)
        XCTAssertEqual(SheetPhysics.landing(height: 300, velocity: 0, stops: stops), 0)
        XCTAssertEqual(SheetPhysics.landing(height: 640, velocity: 0, stops: stops), 2)
    }

    func testAWobbleAsTheFingerLiftsDoesNotMoveTheSheet() {
        // 200 pt/s carries about 100 pt: not far enough, and too slow to count as a flick.
        XCTAssertEqual(SheetPhysics.landing(height: 465, velocity: -200, stops: stops), 1)
        XCTAssertEqual(SheetPhysics.landing(height: 475, velocity: 200, stops: stops), 1)
    }

    func testAShortFlickMovesOneStopTheWayItWasThrown() {
        XCTAssertEqual(SheetPhysics.landing(height: 480, velocity: 600, stops: stops), 2)
        XCTAssertEqual(SheetPhysics.landing(height: 460, velocity: -600, stops: stops), 0)
    }

    func testAHardThrowCanCrossTheMiddleStop() {
        XCTAssertEqual(SheetPhysics.landing(height: 700, velocity: -2500, stops: stops), 0)
        XCTAssertEqual(SheetPhysics.landing(height: 200, velocity: 2500, stops: stops), 2)
    }

    func testAFlickPastTheLastStopStaysThere() {
        XCTAssertEqual(SheetPhysics.landing(height: 740, velocity: 3000, stops: stops), 2)
        XCTAssertEqual(SheetPhysics.landing(height: 190, velocity: -3000, stops: stops), 0)
    }

    func testStopsNeedNotBeInOrder() {
        XCTAssertEqual(SheetPhysics.landing(height: 0, velocity: 200, stops: [300, 0, 150]), 2)
    }

    func testRubberBandFollowsInsideAndResistsOutside() {
        XCTAssertEqual(SheetPhysics.rubberBand(200, lower: 0, upper: 500), 200)
        let over = SheetPhysics.rubberBand(600, lower: 0, upper: 500)
        XCTAssertGreaterThan(over, 500)
        XCTAssertLessThan(over, 560, "Past the end the sheet moves well under the finger's travel")
        let under = SheetPhysics.rubberBand(-100, lower: 0, upper: 500)
        XCTAssertLessThan(under, 0)
        XCTAssertGreaterThan(under, -60)
        // Never moves back toward the end as the finger goes farther.
        XCTAssertLessThan(SheetPhysics.rubberBand(-200, lower: 0, upper: 500), under)
    }

    func testProjectionMatchesAThrownList() {
        XCTAssertEqual(SheetPhysics.projection(of: 1000), 499, accuracy: 0.5)
        XCTAssertEqual(SheetPhysics.projection(of: 0), 0)
    }
}

@MainActor
final class TripFigurePartsTests: XCTestCase {
    func testNumbersAndUnitsSplit() {
        XCTAssertEqual(NavigationScreen.figureParts("8:49 AM").number, "8:49")
        XCTAssertEqual(NavigationScreen.figureParts("8:49 AM").unit, "AM")
        XCTAssertEqual(NavigationScreen.figureParts("43.0 mi").unit, "mi")
        XCTAssertEqual(NavigationScreen.figureParts("50 min").number, "50")
        XCTAssertNil(NavigationScreen.figureParts("1 h 5 min").unit)
        XCTAssertNil(NavigationScreen.figureParts("Paused").unit)
    }
}
