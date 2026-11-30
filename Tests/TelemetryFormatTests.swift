import XCTest
@testable import Redline

final class TelemetryFormatTests: XCTestCase {
    func testHumanDurationUnitsAndReplayClockStayDistinct() {
        XCTAssertEqual(TelemetryFormat.duration(45 * 60), "45 min")
        XCTAssertEqual(TelemetryFormat.duration(72 * 60), "1 h 12 min")
        XCTAssertEqual(TelemetryFormat.duration(0), "0 min")
        XCTAssertEqual(TelemetryFormat.duration(-1), "0 min")
        XCTAssertEqual(TelemetryFormat.duration(.nan), "Unavailable")
        XCTAssertEqual(TelemetryFormat.duration(72 * 60, includeSeconds: true), "1:12:00")
    }
}
