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
}
