import Foundation
import XCTest
@testable import Redline

final class NavigationActivityPacingTests: XCTestCase {
    private let origin = Date(timeIntervalSinceReferenceDate: 600_000)

    func testUpdatesAreThrottledButManeuversAndAStoppedCarStillGetThrough() {
        var pacing = NavigationActivityPacing()
        let first = state(meters: 12_000, next: 2_000, arrival: 900)
        XCTAssertTrue(pacing.shouldSend(first, at: origin))
        XCTAssertFalse(pacing.shouldSend(state(meters: 11_700, next: 1_700, arrival: 900), at: origin + 10), "Inside the 15 s gap")
        XCTAssertTrue(pacing.shouldSend(state(meters: 11_700, next: 1_700, arrival: 900), at: origin + 15))
        XCTAssertFalse(pacing.shouldSend(state(meters: 11_650, next: 1_650, arrival: 900), at: origin + 40), "Under 160 m of change")
        XCTAssertTrue(pacing.shouldSend(state(meters: 11_650, next: 1_650, arrival: 900, instruction: "Turn left"), at: origin + 40),
                      "A new maneuver goes out at once")
        XCTAssertTrue(pacing.shouldSend(state(meters: 11_570, next: 700, arrival: 900, instruction: "Turn left"), at: origin + 45),
                      "Approaching the maneuver, its countdown goes out sooner")
        // Stopped in traffic: nothing changes, and the heartbeat keeps the state fresh before it goes stale.
        let stopped = state(meters: 11_570, next: 700, arrival: 900, instruction: "Turn left")
        XCTAssertFalse(pacing.shouldSend(stopped, at: origin + 100))
        XCTAssertTrue(pacing.shouldSend(stopped, at: origin + 105))
        XCTAssertLessThan(NavigationActivityPacing.heartbeat, NavigationActivityPacing.staleAfter)
        XCTAssertEqual(pacing.sent, stopped)
        XCTAssertEqual(NavigationActivityAttributes.ContentState.arrived(at: origin).metersRemaining, 0)
    }

    private func state(meters: Double, next: Double, arrival: TimeInterval, instruction: String = "Continue on I-90") -> NavigationActivityAttributes.ContentState {
        .init(arrival: origin + arrival, metersRemaining: meters, maneuverMeters: next, instruction: instruction, symbol: "arrow.up")
    }
}
