import XCTest
@testable import Redline

@MainActor
final class TrafficDelayTests: XCTestCase {
    func testDelayIsWholeMinutesFromOneMinute() {
        XCTAssertNil(DriveNavigation.delay(now: 1_000, clear: nil))
        XCTAssertNil(DriveNavigation.delay(now: 1_000, clear: 950), "Under a minute is not traffic")
        XCTAssertNil(DriveNavigation.delay(now: 900, clear: 1_000))
        XCTAssertNil(DriveNavigation.delay(now: 1_000, clear: 0))
        XCTAssertEqual(DriveNavigation.delay(now: 1_980, clear: 1_440), 540)
        XCTAssertEqual(DriveNavigation.delay(now: 1_000, clear: 900), 120)
    }

    func testStretchLevelsMatchAppleTrafficColors() {
        XCTAssertNil(TrafficStretch.level(now: 300, clear: 280), "Near clear road speed is not traffic")
        XCTAssertNil(TrafficStretch.level(now: 60, clear: 45), "Fifteen seconds is not worth a color")
        XCTAssertEqual(TrafficStretch.level(now: 400, clear: 300), false, "A third slower is amber")
        XCTAssertEqual(TrafficStretch.level(now: 500, clear: 300), true, "Two thirds slower is red")
        XCTAssertNil(TrafficStretch.level(now: 500, clear: 0))
    }
}
