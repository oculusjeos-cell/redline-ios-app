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

    func testASymbolOnlyChangeGoesOutAfterTheManeuverGap() {
        var pacing = NavigationActivityPacing()
        XCTAssertTrue(pacing.shouldSend(state(meters: 5_000, next: 2_000, arrival: 600), at: origin))
        let slight = state(meters: 5_000, next: 2_000, arrival: 600, symbol: "arrow.up.right")
        XCTAssertFalse(pacing.shouldSend(slight, at: origin + 2), "Inside the 3 s maneuver gap")
        XCTAssertTrue(pacing.shouldSend(slight, at: origin + 3), "A new glyph with the same words still goes out")
    }

    func testTheCountdownStepsFinerInTheFeetRange() {
        var pacing = NavigationActivityPacing()
        XCTAssertTrue(pacing.shouldSend(state(meters: 3_000, next: 600, arrival: 300), at: origin))
        XCTAssertFalse(pacing.shouldSend(state(meters: 2_960, next: 560, arrival: 300), at: origin + 5), "Under 80 m beyond the feet range")
        XCTAssertTrue(pacing.shouldSend(state(meters: 2_920, next: 520, arrival: 300), at: origin + 5))
        XCTAssertTrue(pacing.shouldSend(state(meters: 2_640, next: 240, arrival: 300), at: origin + 10))
        XCTAssertFalse(pacing.shouldSend(state(meters: 2_600, next: 200, arrival: 300), at: origin + 11.5), "Inside the 2 s gap")
        XCTAssertFalse(pacing.shouldSend(state(meters: 2_620, next: 220, arrival: 300), at: origin + 12), "Under 30 m in the feet range")
        XCTAssertTrue(pacing.shouldSend(state(meters: 2_600, next: 200, arrival: 300), at: origin + 12), "30 m and 2 s close in")
        XCTAssertTrue(pacing.shouldSend(state(meters: 2_570, next: 170, arrival: 300), at: origin + 14))
    }

    func testPausedGuidanceDropsTheTurnDistanceAfterTheManeuverGap() {
        var pacing = NavigationActivityPacing()
        XCTAssertTrue(pacing.shouldSend(state(meters: 4_000, next: 300, arrival: 400), at: origin))
        let paused = state(meters: 4_000, next: nil, arrival: 400)
        XCTAssertFalse(pacing.shouldSend(paused, at: origin + 2))
        XCTAssertTrue(pacing.shouldSend(paused, at: origin + 3), "The stale turn distance left the island late")
        XCTAssertFalse(pacing.shouldSend(paused, at: origin + 30), "Paused and unchanged stays quiet until the heartbeat")
    }

    private func state(meters: Double, next: Double?, arrival: TimeInterval, instruction: String = "Continue on I-90",
                       symbol: String = "arrow.up") -> NavigationActivityAttributes.ContentState {
        .init(arrival: origin + arrival, metersRemaining: meters, maneuverMeters: next, instruction: instruction, symbol: symbol)
    }
}
