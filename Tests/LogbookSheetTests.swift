import XCTest
@testable import Redline

@MainActor
final class LogbookSheetTests: XCTestCase {
    private let stops: [TripHistoryView.Detent: CGFloat] = [.collapsed: 190, .resting: 470, .open: 740]

    func testSlowDragLandsOnNearestStop() {
        // From rest, a slow drag down to just above the header lands collapsed.
        XCTAssertEqual(TripHistoryView.landing(from: .resting, translation: 250, predicted: 260, stops: stops), .collapsed)
        // A short slow drag snaps back.
        XCTAssertEqual(TripHistoryView.landing(from: .resting, translation: 40, predicted: 45, stops: stops), .resting)
    }

    func testFlickMovesOneStop() {
        XCTAssertEqual(TripHistoryView.landing(from: .resting, translation: -30, predicted: -150, stops: stops), .open)
        XCTAssertEqual(TripHistoryView.landing(from: .resting, translation: 30, predicted: 150, stops: stops), .collapsed)
    }

    func testHardFlickFromOpenStopsOneStopPastTheFinger() {
        // A big throw from open lands at rest, not all the way to the header, unless the finger got there.
        XCTAssertEqual(TripHistoryView.landing(from: .open, translation: 60, predicted: 700, stops: stops), .resting)
        XCTAssertEqual(TripHistoryView.landing(from: .open, translation: 300, predicted: 800, stops: stops), .collapsed)
    }

    func testRubberBand() {
        XCTAssertEqual(TripHistoryView.rubberBand(-30, lower: 0, upper: 500), -10)
        XCTAssertEqual(TripHistoryView.rubberBand(560, lower: 0, upper: 500), 520)
        XCTAssertEqual(TripHistoryView.rubberBand(200, lower: 0, upper: 500), 200)
    }
}
