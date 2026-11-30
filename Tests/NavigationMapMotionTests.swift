import Foundation
import XCTest
@testable import Redline

final class NavigationMapMotionTests: XCTestCase {
    private let epoch = Date(timeIntervalSinceReferenceDate: 100_000)

    private func fix(_ seconds: TimeInterval, latitude: Double = 41.88, longitude: Double = -87.62,
                     speed: Double = 12, heading: Double? = 0, accuracy: Double = 5,
                     routeProgress: Double? = nil) -> NavigationPosition {
        NavigationPosition(coordinate: .init(latitude: latitude, longitude: longitude), speedMPS: speed, heading: heading,
                           horizontalAccuracy: accuracy, timestamp: epoch.addingTimeInterval(seconds),
                           routeProgress: routeProgress)
    }

    /// A stopped phone's fix `north` and `east` meters from a fixed place, with no course.
    private func parked(_ seconds: TimeInterval, north: Double = 0, east: Double = 0, speed: Double = 0,
                        heading: Double? = nil, accuracy: Double = 5, routeProgress: Double? = nil) -> NavigationPosition {
        fix(seconds, latitude: 41.88 + north / 111_195, longitude: -87.62 + east / (111_195 * cos(41.88 * .pi / 180)),
            speed: speed, heading: heading, accuracy: accuracy, routeProgress: routeProgress)
    }

    /// Ingests `position` at its own timestamp (the renderer clock is seconds since `epoch`) and returns
    /// the pose drawn once any glide has finished.
    @discardableResult
    private func drawn(_ position: NavigationPosition, by motion: inout NavigationMapMotion,
                       animated: Bool = true) -> NavigationMapPose? {
        let time = position.timestamp.timeIntervalSince(epoch)
        motion.ingest(position, at: time, animated: animated, now: position.timestamp)
        return motion.pose(at: time + 1.5)
    }

    private func assertSamePlace(_ pose: NavigationMapPose?, _ position: NavigationPosition, _ message: String,
                                 file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(pose?.coordinate.latitude, position.coordinate.latitude, message, file: file, line: line)
        XCTAssertEqual(pose?.coordinate.longitude, position.coordinate.longitude, message, file: file, line: line)
    }

    func testInBetweenFramesReachExactLatestFixAndStop() throws {
        var motion = NavigationMapMotion()
        let first = fix(0)
        let next = fix(1, latitude: 41.8802, speed: 16, heading: 20)
        motion.ingest(first, at: 100, now: first.timestamp)
        XCTAssertFalse(motion.isAnimating(at: 100))
        motion.ingest(next, at: 101, now: next.timestamp)

        XCTAssertTrue(motion.isAnimating(at: 101.5))
        let midpoint = try XCTUnwrap(motion.pose(at: 101.5))
        XCTAssertEqual(midpoint.coordinate.latitude, 41.8801, accuracy: 0.000_000_001)
        XCTAssertEqual(midpoint.speedMPS, 14, accuracy: 0.000_001)
        XCTAssertEqual(try XCTUnwrap(midpoint.heading), 10, accuracy: 0.000_001)

        XCTAssertFalse(motion.isAnimating(at: 102))
        let settled = try XCTUnwrap(motion.pose(at: 110))
        XCTAssertEqual(settled.coordinate.latitude, next.coordinate.latitude)
        XCTAssertEqual(settled.coordinate.longitude, next.coordinate.longitude)
        XCTAssertEqual(settled.speedMPS, next.speedMPS)
        XCTAssertEqual(settled.heading, next.heading)

        let slowerCadence = fix(3, latitude: 41.8804)
        motion.ingest(slowerCadence, at: 103, now: slowerCadence.timestamp)
        XCTAssertTrue(motion.isAnimating(at: 104))
        XCTAssertFalse(motion.isAnimating(at: 104.21))
        XCTAssertEqual(motion.pose(at: 104.21)?.coordinate.latitude, slowerCadence.coordinate.latitude)
    }

    func testAnInterruptedTransitionStartsAtTheLastDisplayedPose() throws {
        var motion = NavigationMapMotion()
        let first = fix(0)
        let second = fix(1, latitude: 41.8801)
        let latest = fix(1.5, latitude: 41.8802)
        motion.ingest(first, at: 0, now: first.timestamp)
        motion.ingest(second, at: 1, now: second.timestamp)
        let presented = try XCTUnwrap(motion.pose(at: 1.35))

        motion.ingest(latest, at: 1.5, from: presented, now: latest.timestamp)
        XCTAssertEqual(motion.pose(at: 1.5)?.coordinate.latitude, presented.coordinate.latitude)
        let halfway = try XCTUnwrap(motion.pose(at: 1.75))
        XCTAssertEqual(halfway.coordinate.latitude, (presented.coordinate.latitude + latest.coordinate.latitude) / 2,
                       accuracy: 0.000_000_001)
        XCTAssertEqual(motion.pose(at: 2)?.coordinate.latitude, latest.coordinate.latitude)
    }

    func testOldDuplicateAndInvalidFixesDoNotRetarget() {
        var motion = NavigationMapMotion()
        let first = fix(0)
        let target = fix(1, latitude: 41.8802)
        let invalid = fix(1.1, speed: .infinity)
        let stale = fix(1.2, latitude: 41.8803)
        motion.ingest(first, at: 0, now: first.timestamp)
        motion.ingest(target, at: 1, now: target.timestamp)
        motion.ingest(first, at: 1.1, now: target.timestamp)
        motion.ingest(target, at: 1.2, now: target.timestamp)
        motion.ingest(invalid, at: 1.3, now: invalid.timestamp)
        motion.ingest(stale, at: 1.4, now: epoch.addingTimeInterval(20))
        XCTAssertTrue(motion.isAnimating(at: 1.4))
        XCTAssertFalse(motion.isAnimating(at: 2))
        XCTAssertEqual(motion.pose(at: 2)?.coordinate.latitude, target.coordinate.latitude)

        motion.ingest(target, at: 1.5, animated: false, now: target.timestamp)
        XCTAssertFalse(motion.isAnimating(at: 1.5))
        XCTAssertEqual(motion.pose(at: 1.5)?.coordinate.latitude, target.coordinate.latitude)
        motion.ingest(nil, at: 1.6)
        XCTAssertNil(motion.pose(at: 1.6))
    }

    func testHeadingAndLongitudeTakeTheShortestWrappedPath() throws {
        var motion = NavigationMapMotion()
        let west = fix(0, latitude: 0, longitude: 179.9999, heading: 359)
        let east = fix(1, latitude: 0, longitude: -179.9999, heading: 1)
        motion.ingest(west, at: 0, now: west.timestamp)
        motion.ingest(east, at: 1, now: east.timestamp)

        let midpoint = try XCTUnwrap(motion.pose(at: 1.5))
        XCTAssertEqual(abs(midpoint.coordinate.longitude), 180, accuracy: 0.000_000_001)
        XCTAssertEqual(try XCTUnwrap(midpoint.heading), 0, accuracy: 0.000_001)
        XCTAssertEqual(motion.pose(at: 2)?.coordinate.longitude, east.coordinate.longitude)
        XCTAssertEqual(motion.pose(at: 2)?.heading, east.heading)
    }

    func testLongGapsAndImplausibleJumpsReanchorAndAParkedCarHolds() {
        var motion = NavigationMapMotion()
        let first = fix(0)
        let late = fix(1, latitude: 41.8801)
        let gap = fix(4, latitude: 41.8802)
        let jump = fix(5, latitude: 41.89, speed: 0)
        let stopped = fix(6, latitude: 41.89001, speed: 0, heading: nil)
        motion.ingest(first, at: 0, now: first.timestamp)
        for (time, position) in [(3.0, late), (4, gap), (5, jump)] {
            motion.ingest(position, at: time, now: position.timestamp)
            XCTAssertFalse(motion.isAnimating(at: time))
            XCTAssertEqual(motion.pose(at: time)?.coordinate.latitude, position.coordinate.latitude)
        }
        // 1.1 m from a stopped car, within a 5 m uncertainty: the car stays drawn where it stopped.
        // 1.3.0 moved it to every such fix, which is the indoor wander this hold removes.
        motion.ingest(stopped, at: 6, now: stopped.timestamp)
        XCTAssertFalse(motion.isAnimating(at: 6))
        XCTAssertEqual(motion.pose(at: 6)?.coordinate.latitude, jump.coordinate.latitude)
    }

    // MARK: Stationary hold

    func testAStoppedCarHoldsItsPlaceWhileFixesScatterWithinTheirUncertainty() {
        var motion = NavigationMapMotion()
        let stop = parked(0, accuracy: 10)
        assertSamePlace(drawn(stop, by: &motion), stop, "First stopped fix")
        let scatter: [(Double, Double)] = [(6, 0), (-4, 5), (0, -8), (3, 3), (-7, -2), (5, -6), (9.5, 0), (0, 2)]
        for (index, (north, east)) in scatter.enumerated() {
            let time = Double(index + 1)
            let jitter = parked(time, north: north, east: east, accuracy: 10)
            motion.ingest(jitter, at: time, now: jitter.timestamp)
            XCTAssertFalse(motion.isAnimating(at: time), "A held car does not glide")
            assertSamePlace(motion.pose(at: time), stop, "Scatter \(north) N \(east) E")
        }
        // The hold radius never drops below 6 m, even when the fix claims better.
        var precise = NavigationMapMotion()
        let still = parked(0, accuracy: 2)
        drawn(still, by: &precise)
        assertSamePlace(drawn(parked(1, north: 5.5, accuracy: 2), by: &precise), still, "5.5 m at a claimed 2 m")
        // Nor rises above 40 m, however poor the fix.
        var poor = NavigationMapMotion()
        drawn(parked(0, accuracy: 120), by: &poor)
        drawn(parked(1, north: 45, accuracy: 120), by: &poor)
        let moved = parked(2, north: 46, accuracy: 120)
        assertSamePlace(drawn(moved, by: &poor), moved, "Two fixes past 40 m release even at 120 m accuracy")
    }

    func testOneStrayFixHoldsAndTwoAgreeingFixesRelease() {
        var motion = NavigationMapMotion()
        let stop = parked(0)
        drawn(stop, by: &motion)
        assertSamePlace(drawn(parked(1, north: 30), by: &motion), stop, "One stray fix")
        assertSamePlace(drawn(parked(2, north: 2), by: &motion), stop, "Back inside")
        assertSamePlace(drawn(parked(3, north: 30), by: &motion), stop, "Outside after an inside fix")
        assertSamePlace(drawn(parked(4, east: 30), by: &motion), stop, "Outside, but not where the last one was")
        let arrived = parked(5, north: 2, east: 31)
        assertSamePlace(drawn(arrived, by: &motion), arrived, "Two fixes in a row agree on a new place")
        assertSamePlace(drawn(parked(6, north: 4, east: 31), by: &motion), arrived, "Held at the new place")
    }

    func testDrivingPaceWithACourseReleasesOnTheFirstFix() throws {
        var motion = NavigationMapMotion()
        let stop = parked(0)
        drawn(stop, by: &motion)
        // A still phone at a desk reported 5 mph with a course. That alone no longer moves the car.
        assertSamePlace(drawn(parked(1, north: 4, speed: 2.5, heading: 0), by: &motion), stop,
                        "5.6 mph with a course, inside the uncertainty")
        // Driving pace with a course moves the car at once, even inside the uncertainty.
        let pulling = parked(2, north: 4, speed: StationaryGate.drivingSpeed, heading: 0)
        motion.ingest(pulling, at: 2, now: pulling.timestamp)
        XCTAssertTrue(motion.isAnimating(at: 2.5), "The car glides off at driving pace")
        assertSamePlace(motion.pose(at: 3.1), pulling, "Released by speed with a course")

        // Speed with no course is not enough: speed can be worked out from scattered fixes.
        var noCourse = NavigationMapMotion()
        drawn(stop, by: &noCourse)
        assertSamePlace(drawn(parked(1, north: 4, speed: 3), by: &noCourse), stop, "Speed without a course")
        // A creep below driving pace stays held while it is inside the uncertainty.
        var creep = NavigationMapMotion()
        drawn(stop, by: &creep)
        assertSamePlace(drawn(parked(1, north: 1.5, speed: 1.5, heading: 0), by: &creep), stop, "Creeping")
        XCTAssertEqual(try XCTUnwrap(creep.pose(at: 3)).speedMPS, 0, "The held pose is the stopped one")
    }

    func testAMuchMorePreciseFixMovesTheHeldPlaceOnce() {
        var motion = NavigationMapMotion()
        let rough = parked(0, accuracy: 20)
        drawn(rough, by: &motion)
        let sharp = parked(1, north: 6, accuracy: 8)
        assertSamePlace(drawn(sharp, by: &motion), sharp, "A fix twice as precise refines the place")
        assertSamePlace(drawn(parked(2, north: 10, accuracy: 8), by: &motion), sharp, "Then holds there")
        assertSamePlace(drawn(parked(3, north: 21, accuracy: 20), by: &motion), sharp, "A rough fix does not move it")
        // Less than 3 m away, or better but not twice as good, keeps the place.
        var close = NavigationMapMotion()
        drawn(rough, by: &close)
        assertSamePlace(drawn(parked(1, north: 2, accuracy: 5), by: &close), rough, "Under 3 m away")
        assertSamePlace(drawn(parked(2, north: 8, accuracy: 15), by: &close), rough, "Not twice as precise")
    }

    func testRouteAlignedPosesAreNeverHeld() {
        var motion = NavigationMapMotion()
        drawn(parked(0, routeProgress: 100), by: &motion)
        let creep = parked(1, north: 2, routeProgress: 102)
        let pose = drawn(creep, by: &motion)
        assertSamePlace(pose, creep, "Confirmed route progress is drawn as it comes")
        XCTAssertEqual(pose?.routeProgress, 102)

        // Stopped off the route, then a fix aligned to the route: the hold gives way.
        var joined = NavigationMapMotion()
        drawn(parked(0), by: &joined)
        let aligned = parked(1, north: 3, routeProgress: 40)
        assertSamePlace(drawn(aligned, by: &joined), aligned, "A route pose replaces the hold")
    }

    func testAHoldLapsesAfterFifteenSecondsWithoutAFix() {
        var motion = NavigationMapMotion()
        let stop = parked(0)
        drawn(stop, by: &motion)
        assertSamePlace(drawn(parked(15, north: 3), by: &motion), stop, "Fifteen seconds later, still held")
        let back = parked(30.5, north: 4)
        assertSamePlace(drawn(back, by: &motion), back, "Over fifteen seconds without a fix: shown where it is")
        // Clearing the position drops the hold too.
        motion.ingest(nil, at: 31)
        let fresh = parked(32, north: 2)
        assertSamePlace(drawn(fresh, by: &motion), fresh, "After a reset")
    }

    func testTheSameFixHandedOverAgainKeepsTheHeldPose() {
        var motion = NavigationMapMotion()
        let stop = parked(0)
        drawn(stop, by: &motion)
        let wander = parked(1, north: 3)
        assertSamePlace(drawn(wander, by: &motion), stop, "Held")
        // The map settling hands the same fix over again, without animation.
        assertSamePlace(drawn(wander, by: &motion, animated: false), stop, "The same fix again keeps the hold")
        XCTAssertFalse(motion.isAnimating(at: 1))
        // The same fix redrawn on the route is drawn there.
        let onRoute = parked(1, north: 3, routeProgress: 12)
        assertSamePlace(drawn(onRoute, by: &motion), onRoute, "The same fix aligned to the route")
    }

    // MARK: Stationary gate (car, speed digits and needle)

    private static let mph = 0.447_04

    /// The speed the map readouts show for `fix` after the gate has taken it.
    private func shownSpeed(_ fix: NavigationPosition, by gate: inout StationaryGate) -> Double {
        gate.ingest(fix) ? DriveNavigation.atRest(fix).speedMPS : fix.speedMPS
    }

    /// The field case: a phone left on a desk showed 3, 4, 5, 3, then 0 mph while the car wandered. The
    /// reported speeds are the ones seen, and every fix stays within its 10 m reported uncertainty.
    private func deskFixes(from start: TimeInterval = 0) -> [NavigationPosition] {
        let seen: [(mph: Double, north: Double, east: Double, heading: Double?)] = [
            (0, 0, 0, nil), (3, 3, -2, nil), (4, -4, 3, nil), (5, 2, 6, 140), (3, 6, 1, nil), (0, -1, -2, nil),
        ]
        return seen.enumerated().map { index, fix in
            parked(start + Double(index), north: fix.north, east: fix.east, speed: fix.mph * Self.mph,
                   heading: fix.heading, accuracy: 10)
        }
    }

    func testADeskPhoneReportingAFewMilesPerHourReadsZeroAndHoldsTheCar() {
        var gate = StationaryGate()
        for fix in deskFixes() {
            XCTAssertEqual(shownSpeed(fix, by: &gate), 0, "Shown speed at \(fix.speedMPS / Self.mph) mph reported")
        }
        // Opening the app at the desk on a 3 mph fix shows 0 too: nothing has confirmed the movement.
        var opening = StationaryGate()
        XCTAssertEqual(shownSpeed(parked(0, north: 2, speed: 3 * Self.mph, accuracy: 10), by: &opening), 0)
        // A slow, steady outward drift that never leaves its own uncertainty stays a desk.
        var drift = StationaryGate()
        drift.ingest(parked(0, accuracy: 10))
        for (index, north) in [1.0, 3, 5, 7].enumerated() {
            let speed = [3.0, 4, 5, 5][index] * Self.mph
            let fix = parked(Double(index + 1), north: north, speed: speed, heading: speed >= 2 ? 0 : nil, accuracy: 10)
            XCTAssertEqual(shownSpeed(fix, by: &drift), 0, "Drift to \(north) m at a 10 m uncertainty")
        }
        // The car is drawn at the place it stopped for the whole desk sequence.
        var motion = NavigationMapMotion()
        let desk = deskFixes()
        for fix in desk {
            let time = fix.timestamp.timeIntervalSince(epoch)
            motion.ingest(fix, at: time, now: fix.timestamp)
            XCTAssertFalse(motion.isAnimating(at: time), "A held car does not glide")
            assertSamePlace(motion.pose(at: time), desk[0], "Car at \(fix.speedMPS / Self.mph) mph reported")
            XCTAssertEqual(motion.pose(at: time)?.speedMPS, 0)
        }
    }

    func testAnAccurateSlowDepartureShowsItsSpeedWithinThreeSeconds() {
        var gate = StationaryGate()
        for fix in deskFixes() { gate.ingest(fix) }
        // Then an accurate fix where the phone rests, and a pull-away at 3, 4, 5 and 5 mph, one fix a second.
        let start = 6.0
        XCTAssertEqual(shownSpeed(parked(start, accuracy: 4), by: &gate), 0)
        var north = 0.0
        var shown: [Double] = []
        for (index, mph) in [3.0, 4, 5, 5, 4].enumerated() {
            let speed = mph * Self.mph
            north += speed
            // Courses as the app receives them: only from 2 m/s.
            let fix = parked(start + Double(index + 1), north: north, speed: speed, heading: speed >= 2 ? 0 : nil, accuracy: 4)
            shown.append(shownSpeed(fix, by: &gate))
        }
        XCTAssertEqual(shown[0], 0, "One fix of speed is not yet a departure")
        XCTAssertEqual(shown[1], 0, "Two fixes, 3.1 m out, are inside the uncertainty")
        XCTAssertEqual(shown[2], 5 * Self.mph, accuracy: 0.000_001, "Third fix, 5.4 m out at a 4 m uncertainty")
        XCTAssertEqual(shown[3], 5 * Self.mph, accuracy: 0.000_001)
        XCTAssertEqual(shown[4], 4 * Self.mph, accuracy: 0.000_001, "Slow driving shows as it is reported")
        XCTAssertFalse(gate.isHeld)

        // The car leaves on the same fix as the digits.
        var motion = NavigationMapMotion()
        north = 0
        drawn(parked(0, accuracy: 4), by: &motion)
        var places: [NavigationMapPose?] = []
        for (index, mph) in [3.0, 4, 5].enumerated() {
            let speed = mph * Self.mph
            north += speed
            places.append(drawn(parked(Double(index + 1), north: north, speed: speed, heading: speed >= 2 ? 0 : nil,
                                       accuracy: 4), by: &motion))
        }
        XCTAssertEqual(places[1]?.coordinate.latitude, 41.88, "Held through the second fix")
        assertSamePlace(places[2], parked(3, north: north), "Released on the third fix")
    }

    func testAStopAtALightReadsZeroAndPullingAwayReleasesIt() {
        var gate = StationaryGate()
        XCTAssertEqual(shownSpeed(parked(0, speed: 12, heading: 0), by: &gate), 12, "Driving")
        XCTAssertEqual(shownSpeed(parked(1, north: 6, speed: 0), by: &gate), 0, "Stopped")
        XCTAssertEqual(shownSpeed(parked(2, north: 7, speed: 2.5, heading: 0), by: &gate), 0, "Creeping up")
        XCTAssertEqual(shownSpeed(parked(3, north: 10, speed: 4.6, heading: 0), by: &gate), 4.6, "Pulling away")
        // Moving below the stop speed is not a hold until a fix reports the stop.
        XCTAssertEqual(shownSpeed(parked(4, north: 12, speed: 2, heading: 0), by: &gate), 2)
        XCTAssertEqual(shownSpeed(parked(5, north: 14, speed: 1.5), by: &gate), 1.5)
        // A first fix at a walking-plus pace is shown as reported.
        var first = StationaryGate()
        XCTAssertEqual(shownSpeed(parked(0, speed: 3), by: &first), 3)
        // Repeated and older fixes change nothing; a route pose is never held.
        XCTAssertEqual(shownSpeed(parked(1, speed: 0), by: &first), 0)
        XCTAssertTrue(first.ingest(parked(1, speed: 3, heading: 0)))
        XCTAssertFalse(first.ingest(parked(2, north: 1, speed: 0, routeProgress: 20)))
    }

    func testReadoutsAtRestKeepThePlaceTimeAndAccuracy() {
        let fix = parked(4, north: 3, speed: 2.2, heading: 140, accuracy: 12, routeProgress: 30)
        let rest = DriveNavigation.atRest(fix)
        XCTAssertEqual(rest.speedMPS, 0)
        XCTAssertNil(rest.heading)
        XCTAssertEqual(rest.coordinate.latitude, fix.coordinate.latitude)
        XCTAssertEqual(rest.coordinate.longitude, fix.coordinate.longitude)
        XCTAssertEqual(rest.horizontalAccuracy, 12)
        XCTAssertEqual(rest.timestamp, fix.timestamp)
        XCTAssertEqual(rest.routeProgress, 30)
    }
}
