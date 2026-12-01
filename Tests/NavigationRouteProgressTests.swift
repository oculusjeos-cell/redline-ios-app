import CoreLocation
import Foundation
import MapKit
import XCTest
@testable import Redline

/// Route progress, arrival and map motion on synthetic routes. Offsets are meters from a fixed point.
final class NavigationRouteProgressTests: XCTestCase {
    private let epoch = Date(timeIntervalSinceReferenceDate: 200_000)

    func testRerouteGateKeepsBackoffUntilTheReplacementReallyRejoins() {
        let generation = UUID()
        var gate = NavigationRerouteGate()
        XCTAssertTrue(gate.permitsRequest(at: epoch))
        gate.requested(at: epoch)
        gate.replaced(with: generation)
        gate.matched(generation: generation, confident: false, at: epoch.addingTimeInterval(3))
        gate.matched(generation: UUID(), confident: true, at: epoch.addingTimeInterval(4))
        XCTAssertFalse(gate.permitsRequest(at: epoch.addingTimeInterval(8)))
        XCTAssertFalse(gate.permitsRequest(at: epoch.addingTimeInterval(11.99)))
        XCTAssertTrue(gate.permitsRequest(at: epoch.addingTimeInterval(12)))
        // A real rejoin can shorten the old 12 s hold, but never permit a 3 s request loop.
        gate.matched(generation: generation, confident: true, at: epoch.addingTimeInterval(5))
        XCTAssertFalse(gate.permitsRequest(at: epoch.addingTimeInterval(7.99)))
        XCTAssertTrue(gate.permitsRequest(at: epoch.addingTimeInterval(8)))
        gate.requested(at: epoch.addingTimeInterval(8))
        gate.replaced(with: UUID())
        XCTAssertFalse(gate.permitsRequest(at: epoch.addingTimeInterval(11)))
        XCTAssertFalse(gate.permitsRequest(at: epoch.addingTimeInterval(19.99)))
        XCTAssertTrue(gate.permitsRequest(at: epoch.addingTimeInterval(20)))
    }

    func testRerouteGateFailureAndResumeCannotEvadeTheMinimumRequestSpacing() {
        var gate = NavigationRerouteGate()
        gate.requested(at: epoch)
        // No successful replacement: the old route's matches cannot relax a failed request's backoff.
        gate.matched(generation: UUID(), confident: true, at: epoch.addingTimeInterval(2))
        XCTAssertFalse(gate.permitsRequest(at: epoch.addingTimeInterval(11.99)))
        gate.invalidated(at: epoch.addingTimeInterval(2))
        XCTAssertFalse(gate.permitsRequest(at: epoch.addingTimeInterval(7.99)))
        XCTAssertTrue(gate.permitsRequest(at: epoch.addingTimeInterval(8)))
        gate.reset()
        XCTAssertTrue(gate.permitsRequest(at: epoch.addingTimeInterval(2)), "A separate explicitly started navigation session is independent")
    }

    private func coordinate(_ north: Double, _ east: Double = 0) -> CLLocationCoordinate2D {
        .init(latitude: 41.8 + north / 111_195, longitude: -87.6 + east / 82_898)
    }

    private func route(_ points: [(Double, Double)], steps: [(String, String?, CLLocationCoordinate2D?, Double)]? = nil) -> DrivingRoute {
        let coordinates = points.map { coordinate($0.0, $0.1) }
        let line = NavigationLine(coordinates)
        return DrivingRoute(polyline: MKPolyline(coordinates: coordinates, count: coordinates.count), distance: line.length,
                            expectedTravelTime: line.length / 13, name: "Test route",
                            steps: steps ?? [("", nil, coordinates[0], 0), ("Arrive at Test Place", nil, coordinates[0], line.length)],
                            notices: [])
    }

    private func fix(_ seconds: Double, _ north: Double, _ east: Double = 0, heading: Double? = 0,
                     speed: Double = 13, accuracy: Double = 4) -> NavigationPosition {
        NavigationPosition(coordinate: coordinate(north, east), speedMPS: speed, heading: heading,
                           horizontalAccuracy: accuracy, timestamp: epoch.addingTimeInterval(seconds))
    }

    /// A fix on the route itself, `meters` along it, with the route's own heading.
    private func along(_ route: DrivingRoute, _ seconds: Double, _ meters: Double, speed: Double = 13) -> NavigationPosition {
        NavigationPosition(coordinate: route.geometry.coordinate(at: meters)!, speedMPS: speed,
                           heading: route.geometry.heading(at: meters), horizontalAccuracy: 4,
                           timestamp: epoch.addingTimeInterval(seconds))
    }

    private func progress(of result: RouteProgressTracker.Result) -> Double? {
        if case let .matched(snapshot) = result { return snapshot.progress }
        return nil
    }

    // MARK: False fixes and loops

    func testOneFalseFixAheadCannotSkipTheRoute() {
        let line = route([(0, 0), (1_000, 0)])
        var tracker = RouteProgressTracker()
        _ = tracker.process(fix(0, 0), on: line)
        _ = tracker.process(fix(1, 13), on: line)
        // A multipath fix 700 m up the road, one second later.
        if case .matched = tracker.process(fix(2, 700), on: line) { XCTFail("A single far fix moved progress") }
        XCTAssertLessThan(tracker.progress, 30)
        XCTAssertEqual(progress(of: tracker.process(fix(3, 39), on: line)) ?? -1, 39, accuracy: 2)
    }

    func testALoopPastAnEarlierStretchDoesNotPullProgressBack() {
        // North 200, east 100, south 100, then west 200: the last leg crosses the first at 100 m north.
        let loop = route([(0, 0), (200, 0), (200, 100), (100, 100), (100, -100)])
        var tracker = RouteProgressTracker()
        var time = 0.0
        for meters in stride(from: 0.0, through: 500, by: 20) {
            _ = tracker.process(along(loop, time, meters), on: loop)
            time += 1.5
        }
        let before = tracker.progress
        XCTAssertEqual(before, 500, accuracy: 0.01)
        // At the crossing, heading west, with the course briefly lost.
        let crossing = NavigationPosition(coordinate: loop.geometry.coordinate(at: 500)!, speedMPS: 13, heading: nil,
                                          horizontalAccuracy: 4, timestamp: epoch.addingTimeInterval(time))
        _ = tracker.process(crossing, on: loop)
        XCTAssertGreaterThanOrEqual(tracker.progress, before)
    }

    // MARK: Pause, gaps and relocation

    func testPauseFreezesProgressAndNeverReroutes() {
        let line = route([(0, 0), (1_000, 0)])
        var tracker = RouteProgressTracker()
        _ = tracker.process(fix(0, 0), on: line)
        _ = tracker.process(fix(2, 26), on: line)
        _ = tracker.process(fix(4, 52), on: line)
        tracker.pause()
        // A deliberate detour well off the route for half a minute.
        for second in stride(from: 6.0, through: 36, by: 2) {
            guard case .waiting = tracker.process(fix(second, 60, 300, heading: 90), on: line) else {
                return XCTFail("Paused guidance answered a fix")
            }
        }
        XCTAssertEqual(tracker.progress, 52, accuracy: 2)
        XCTAssertFalse(tracker.isOnRoute)
        tracker.resume()
        XCTAssertEqual(progress(of: tracker.process(fix(38, 60), on: line)) ?? -1, 60, accuracy: 2)
    }

    func testResumeFarAheadRelocatesAfterTwoAgreeingFixes() {
        // Sol's case: a 10 km road, paused at 100 m, resumed 3.5 km on with no network needed.
        let line = route([(0, 0), (10_000, 0)])
        var tracker = RouteProgressTracker()
        // The first jump from the start needs two agreeing fixes, as in production.
        _ = tracker.process(along(line, 0, 90, speed: 10), on: line)
        _ = tracker.process(along(line, 1, 100, speed: 10), on: line)
        let paused = tracker.progress
        XCTAssertEqual(paused, 100, accuracy: 0.01)
        tracker.pause()
        tracker.resume()
        if case .matched = tracker.process(along(line, 400, 3_500, speed: 10), on: line) { XCTFail("One fix relocated progress") }
        XCTAssertEqual(tracker.progress, paused)
        XCTAssertEqual(progress(of: tracker.process(along(line, 401, 3_510, speed: 10), on: line)) ?? -1, 3_510, accuracy: 0.01)
        // The same after a long GPS gap with no pause.
        var gap = RouteProgressTracker()
        _ = gap.process(along(line, 0, 90, speed: 10), on: line)
        _ = gap.process(along(line, 1, 100, speed: 10), on: line)
        let held = gap.progress
        if case .matched = gap.process(along(line, 300, 3_500, speed: 10), on: line) { XCTFail("One fix after a gap relocated progress") }
        XCTAssertEqual(gap.progress, held)
        XCTAssertEqual(progress(of: gap.process(along(line, 301, 3_510, speed: 10), on: line)) ?? -1, 3_510, accuracy: 0.01)
    }

    func testRelocationTakesTheEarliestPassOfARepeatedRoad() {
        // North 3 km, round a block, then north over the same road again.
        let repeated = route([(0, 0), (3_000, 0), (3_000, 300), (0, 300), (0, 0), (3_000, 0)])
        var tracker = RouteProgressTracker()
        _ = tracker.process(along(repeated, 0, 90), on: repeated)
        _ = tracker.process(along(repeated, 1, 100), on: repeated)
        XCTAssertEqual(tracker.progress, 100, accuracy: 0.01)
        tracker.pause()
        tracker.resume()
        // The first pass at 2,513 m and the second at 9,113 m are the same place; the first is taken.
        _ = tracker.process(along(repeated, 300, 2_500), on: repeated)
        XCTAssertEqual(progress(of: tracker.process(along(repeated, 301, 2_513), on: repeated)) ?? -1, 2_513, accuracy: 0.01)
    }

    func testRelocationNeedsAPreciseFixWithACourse() {
        let line = route([(0, 0), (10_000, 0)])
        var tracker = RouteProgressTracker()
        // One fix 100 m on is only a candidate; production confirms the first jump with a second fix.
        _ = tracker.process(along(line, 0, 90), on: line)
        _ = tracker.process(along(line, 1, 100), on: line)
        let paused = tracker.progress
        XCTAssertEqual(paused, 100, accuracy: 0.01)
        tracker.pause()
        tracker.resume()
        _ = tracker.process(fix(300, 3_500, accuracy: 30), on: line)
        _ = tracker.process(fix(301, 3_513, accuracy: 30), on: line)
        _ = tracker.process(fix(302, 3_526, heading: nil), on: line)
        _ = tracker.process(fix(303, 3_539, heading: nil), on: line)
        XCTAssertEqual(tracker.progress, paused)
    }

    // MARK: Arrival

    func testParkingJustShortOfTheEndArrivesAfterAShortWait() {
        let line = route([(0, 0), (200, 0)])
        var tracker = RouteProgressTracker()
        for (index, meters) in stride(from: 0.0, through: 150, by: 25).enumerated() {
            _ = tracker.process(fix(Double(index) * 2, meters), on: line)
        }
        var arrivedAt: Double?
        for second in stride(from: 14.0, through: 24, by: 2) {
            if case let .matched(snapshot) = tracker.process(fix(second, 150, heading: nil, speed: 0.3), on: line),
               snapshot.arrived, arrivedAt == nil {
                arrivedAt = second
            }
        }
        XCTAssertEqual(arrivedAt, 20, "Arrival should follow six stopped seconds 50 m short of the end")
    }

    func testTurningIntoACarParkBesideTheEndIsArrivalNotADetour() {
        let line = route([(0, 0), (200, 0)])
        var tracker = RouteProgressTracker()
        for (index, meters) in stride(from: 0.0, through: 190, by: 19).enumerated() {
            _ = tracker.process(fix(Double(index), meters), on: line)
        }
        var results: [RouteProgressTracker.Result] = []
        for second in [11.0, 12, 14.5] {
            results.append(tracker.process(fix(second, 195, 55, heading: 90, speed: 2), on: line))
        }
        guard case .waiting = results[0], case .waiting = results[1], case .arrivedNearby = results[2] else {
            return XCTFail("Expected arrival beside the end after three seconds, got \(results)")
        }
    }

    func testStoppingInADrivewayShortOfAMisplacedPinArrives() {
        // The map puts the pin about 190 m past the house: the car pulls 20 m off the road and stops there.
        let line = route([(0, 0), (500, 0)])
        var tracker = RouteProgressTracker()
        for (index, meters) in stride(from: 0.0, through: 300, by: 25).enumerated() {
            _ = tracker.process(fix(Double(index) * 2, meters), on: line)
        }
        var arrivedAt: Double?
        for second in stride(from: 30.0, through: 50, by: 1) {
            let result = tracker.process(fix(second, 310, 20, heading: nil, speed: 0.2), on: line)
            if arrivedAt == nil {
                if case let .matched(snapshot) = result, snapshot.arrived { arrivedAt = second }
                if case .arrivedNearby = result { arrivedAt = second }
            }
        }
        XCTAssertEqual(arrivedAt ?? -1, 45, accuracy: 1, "Fifteen stopped seconds beside the road near the end should arrive")
    }

    func testARedLightNearTheEndIsNotArrival() {
        let line = route([(0, 0), (500, 0)])
        var tracker = RouteProgressTracker()
        for (index, meters) in stride(from: 0.0, through: 300, by: 25).enumerated() {
            _ = tracker.process(fix(Double(index) * 2, meters), on: line)
        }
        for second in stride(from: 30.0, through: 80, by: 1) {
            if case let .matched(snapshot) = tracker.process(fix(second, 310, heading: nil, speed: 0), on: line), snapshot.arrived {
                return XCTFail("Waiting 50 s at a light on the route 190 m short of the end counted as arrival")
            }
        }
    }

    func testAStretchOfWeakFixesFarOnAnotherRoadReroutes() {
        let line = route([(0, 0), (2_000, 0)])
        var tracker = RouteProgressTracker()
        for (index, meters) in stride(from: 0.0, through: 300, by: 15).enumerated() {
            _ = tracker.process(fix(Double(index), meters), on: line)
        }
        var reroutedAt: Double?
        for second in stride(from: 30.0, through: 50, by: 1) where reroutedAt == nil {
            if case .reroute = tracker.process(fix(second, 300, 400 + 10 * (second - 30), heading: 90, accuracy: 50), on: line) {
                reroutedAt = second
            }
        }
        XCTAssertEqual(reroutedAt ?? -1, 45, accuracy: 1, "Weak fixes held 400 m off the route for 15 s should reroute")
    }

    func testDrivingPastOnAParallelRoadIsNotArrival() {
        // Sol's case: a 1 km road, confirmed to 900 m, then a precise car 50 m east driving north past the end.
        let line = route([(0, 0), (1_000, 0)])
        var tracker = RouteProgressTracker()
        for (index, meters) in stride(from: 0.0, through: 900, by: 15).enumerated() {
            _ = tracker.process(fix(Double(index) * 1.5, meters, speed: 10), on: line)
        }
        XCTAssertEqual(tracker.progress, 900, accuracy: 3)
        for (offset, north) in [(0.0, 1_000.0), (1.5, 1_015), (3.0, 1_030)] {
            if case .arrivedNearby = tracker.process(fix(100 + offset, north, 50, speed: 10), on: line) {
                XCTFail("A moving car on a parallel road was told it had arrived")
            }
        }
    }

    func testArrivalNamesWhereTheSelectedPlaceLiesFromTheDrivablePoint() throws {
        let line = route([(0, 0), (200, 0)])
        let right = try XCTUnwrap(DriveNavigation.describeArrival(on: line, destination: coordinate(200, 45), name: "Test Place"))
        XCTAssertEqual(right.text, "Test Place is 150 ft to your right")
        XCTAssertTrue(right.spoken.hasPrefix("Test Place is about 150 feet to your right"))
        XCTAssertTrue(try XCTUnwrap(DriveNavigation.describeArrival(on: line, destination: coordinate(200, -45), name: nil))
            .text.hasSuffix("to your left"))
        XCTAssertTrue(try XCTUnwrap(DriveNavigation.describeArrival(on: line, destination: coordinate(260), name: nil))
            .text.hasSuffix("ahead"))
        // A place at the kerb needs no extra note.
        XCTAssertNil(DriveNavigation.describeArrival(on: line, destination: coordinate(205, 5), name: "Test Place"))
        XCTAssertNil(DriveNavigation.describeArrival(on: line, destination: nil, name: "Test Place"))
    }

    // MARK: Map motion

    func testTheSameFixRedrawnOnTheRouteMovesTheCarWithoutANewFix() throws {
        var motion = NavigationMapMotion()
        let stamp = Date()
        let raw = NavigationPosition(coordinate: coordinate(33, 4), speedMPS: 13, heading: 2, horizontalAccuracy: 4, timestamp: stamp)
        let snapped = NavigationPosition(coordinate: coordinate(33), speedMPS: 13, heading: 0, horizontalAccuracy: 4,
                                         timestamp: stamp, routeProgress: 33)
        motion.ingest(raw, at: 10, now: stamp)
        motion.ingest(snapped, at: 10.1, now: stamp)
        XCTAssertTrue(motion.isAnimating(at: 10.2))
        let settled = try XCTUnwrap(motion.pose(at: 11))
        XCTAssertEqual(settled.coordinate.longitude, coordinate(33).longitude, accuracy: 0.000_000_01)
        XCTAssertEqual(settled.routeProgress, 33)
        // Handing over the same pose again changes nothing.
        motion.ingest(snapped, at: 11.5, now: stamp)
        XCTAssertFalse(motion.isAnimating(at: 11.6))
    }

    func testAGlideBetweenRouteFixesMixesTheRouteDistance() throws {
        var motion = NavigationMapMotion()
        let stamp = Date()
        let first = NavigationPosition(coordinate: coordinate(10), speedMPS: 13, heading: 0, horizontalAccuracy: 4,
                                       timestamp: stamp, routeProgress: 10)
        let second = NavigationPosition(coordinate: coordinate(23), speedMPS: 13, heading: 0, horizontalAccuracy: 4,
                                        timestamp: stamp.addingTimeInterval(1), routeProgress: 23)
        motion.ingest(first, at: 20, now: stamp)
        motion.ingest(second, at: 21, now: stamp.addingTimeInterval(1))
        let middle = try XCTUnwrap(motion.pose(at: 21.5)?.routeProgress)
        XCTAssertGreaterThan(middle, 10)
        XCTAssertLessThan(middle, 23)
    }

    // MARK: Trim redraw

    func testATrimJumpAcrossALoopRedrawsEveryDroppedVertex() {
        // North 1 km, east 1 km, south 1 km, west 800 m: start and end lie 200 m apart.
        let origin = coordinate(0)
        func point(north: Double, east: Double) -> MKMapPoint {
            MKMapPoint(CLLocationCoordinate2D(latitude: origin.latitude + north / 111_320,
                                              longitude: origin.longitude + east / (111_320 * cos(origin.latitude * .pi / 180))))
        }
        let vertices = [point(north: 0, east: 0), point(north: 1_000, east: 0), point(north: 1_000, east: 1_000),
                        point(north: 0, east: 1_000), point(north: 0, east: 200)]
        let before = point(north: 100, east: 0), after = point(north: 0, east: 300)
        let pad = MKMapPointsPerMeterAtLatitude(origin.latitude) * 20
        vertices.withUnsafeBufferPointer { points in
            let forward = RouteTrimDamage.rect(points: points, from: before, resume: 1, to: after, resume: 4, pad: pad)
            for dropped in vertices[1...3] { XCTAssertTrue(forward.contains(dropped)) }
            XCTAssertTrue(forward.contains(before))
            XCTAssertTrue(forward.contains(after))
            // A trim that restores the loop covers the same stretch.
            let back = RouteTrimDamage.rect(points: points, from: after, resume: 4, to: before, resume: 1, pad: pad)
            XCTAssertEqual(back.origin.x, forward.origin.x, accuracy: 1e-6)
            XCTAssertEqual(back.size.height, forward.size.height, accuracy: 1e-6)
            // A short step on one leg stays a small redraw.
            let step = RouteTrimDamage.rect(points: points, from: before, resume: 1, to: point(north: 110, east: 0), resume: 1, pad: pad)
            XCTAssertLessThan(step.size.height, pad * 2 + MKMapPointsPerMeterAtLatitude(origin.latitude) * 11)
        }
    }

    // MARK: Fixture controls

    func testFixtureRoadControlsUseTheProviderFilter() {
        let origin = coordinate(0)
        let guided = NavigationFixture.guidanceRoute(from: origin)
        let start = NavigationPosition(coordinate: origin, speedMPS: 10, heading: 0, horizontalAccuracy: 5, timestamp: epoch)
        let ahead = NavigationRoadControl.visible(NavigationFixture.guidanceControls(from: origin), position: start,
                                                  route: guided, progress: 0)
        // The southbound stop sign is for the other direction and stays hidden.
        XCTAssertEqual(Set(ahead.map(\.id)), [-11, -12])
        XCTAssertEqual(Set(ahead.map(\.title)), ["Mapped traffic signal", "Mapped stop sign"])
        XCTAssertTrue(NavigationFixture.roadControls.allSatisfy { $0.id < 0 })
    }

    // MARK: Wrong turns

    /// 400 m north to a right turn onto Test Street, then 400 m east to the end, with MapKit-shaped steps.
    private func turnRoute() -> DrivingRoute {
        route([(0, 0), (400, 0), (400, 400)],
              steps: [("", nil, coordinate(0), 0), ("Turn right onto Test Street", nil, coordinate(0), 400),
                      ("Arrive at Test Place", nil, coordinate(400), 400)])
    }

    /// Precise fixes on the route, 13 m apart once a second, north from 5 m up to `north`. Returns the next second.
    private func driveNorth(_ tracker: inout RouteProgressTracker, on line: DrivingRoute, to north: Double) -> Double {
        var second = 0.0
        var meters = 5.0
        while meters <= north {
            _ = tracker.process(fix(second, meters), on: line)
            second += 1
            meters += 13
        }
        return second
    }

    func testMissingTheTurnReroutesWithoutSkippingIt() throws {
        let line = turnRoute()
        let turn = try XCTUnwrap(line.maneuvers.first)
        XCTAssertEqual(turn.instruction, "Turn right onto Test Street")
        XCTAssertEqual(turn.meters, 400, accuracy: 1)
        var tracker = RouteProgressTracker()
        var second = driveNorth(&tracker, on: line, to: 395)
        var north = 408.0
        var reroutedAt: Double?
        // Straight on through the junction.
        while reroutedAt == nil, north <= 600 {
            switch tracker.process(fix(second, north), on: line) {
            case .reroute:
                reroutedAt = north
            case let .matched(snapshot):
                XCTAssertEqual(snapshot.next.instruction, turn.instruction, "At \(north) m north")
                XCTAssertLessThanOrEqual(snapshot.progress, turn.meters + 0.5, "Progress ran down Test Street")
            default:
                break
            }
            second += 1
            north += 13
        }
        // Precise displacement continues against the road after the turn: three fixes over two seconds,
        // starting at 421 m, request at 447 m rather than waiting until the old 512 m threshold.
        XCTAssertEqual(reroutedAt, 447)
        XCTAssertLessThanOrEqual(tracker.progress, turn.meters + 0.5)
    }

    func testTurningOneBlockEarlyReroutesWithoutSkippingTheTurn() throws {
        let line = turnRoute()
        let turn = try XCTUnwrap(line.maneuvers.first)
        var tracker = RouteProgressTracker()
        var second = driveNorth(&tracker, on: line, to: 252)
        var east = 13.0
        var reroutedAt: Double?
        // Right at 252 m, onto a street that runs east parallel to Test Street.
        while reroutedAt == nil, east <= 300 {
            switch tracker.process(fix(second, 252, east, heading: 90), on: line) {
            case .reroute:
                reroutedAt = east
            case let .matched(snapshot):
                XCTAssertEqual(snapshot.next.instruction, turn.instruction, "At \(east) m east")
                XCTAssertLessThanOrEqual(snapshot.progress, 253, "Progress moved on along the route")
            default:
                break
            }
            second += 1
            east += 13
        }
        // Three coherent fixes leave the real route, even inside the old 42 m corridor.
        XCTAssertEqual(reroutedAt, 39)
    }

    func testAParallelRoadBesideTheRouteReroutesAndSkipsNothing() {
        let line = turnRoute()
        var tracker = RouteProgressTracker()
        var second = driveNorth(&tracker, on: line, to: 200)
        var north = 213.0
        var reroutedAt: Double?
        // A road 60 m east of the route, driven north past the turn's latitude.
        while reroutedAt == nil, north <= 600 {
            switch tracker.process(fix(second, north, 60), on: line) {
            case .reroute: reroutedAt = north
            case .matched: XCTFail("A road 60 m away matched at \(north) m north")
            default: break
            }
            second += 1
            north += 13
        }
        XCTAssertEqual(reroutedAt, 278)
        XCTAssertEqual(tracker.progress, 200, accuracy: 0.5)
    }

    func testOneWrongFixAndAStretchOfWeakFixesNeverReroute() {
        let line = turnRoute()
        var tracker = RouteProgressTracker()
        var second = driveNorth(&tracker, on: line, to: 200)
        // One precise fix 80 m off the road, as from a reflection, then back on the route.
        if case .reroute = tracker.process(fix(second, 213, 80), on: line) { XCTFail("One wrong fix rerouted") }
        XCTAssertFalse(tracker.isOnRoute)
        XCTAssertEqual(progress(of: tracker.process(fix(second + 1, 226), on: line)) ?? -1, 226, accuracy: 2)
        second += 2
        // Ten seconds of weak fixes far to the side, as under a deck.
        for _ in 0..<10 {
            guard case .waiting = tracker.process(fix(second, 300, 300, accuracy: 50), on: line) else {
                return XCTFail("A weak fix changed guidance")
            }
            second += 1
        }
        XCTAssertEqual(tracker.progress, 226, accuracy: 2)
        // The next precise fix on the route carries on from where the car can plausibly be.
        XCTAssertEqual(progress(of: tracker.process(fix(second, 369), on: line)) ?? -1, 369, accuracy: 2)
    }

    func testResumingOffTheRouteReroutesOnlyAfterTheUsualConfirmation() {
        let line = turnRoute()
        var tracker = RouteProgressTracker()
        let second = driveNorth(&tracker, on: line, to: 200)
        tracker.pause()
        for offset in 0..<20 {
            _ = tracker.process(fix(second + Double(offset), 200, 300, heading: 90), on: line)
        }
        tracker.resume()
        var answers: [Bool] = []
        for offset in 0...5 {
            let result = tracker.process(fix(second + 20 + Double(offset), 200, 300 + 13 * Double(offset), heading: 90),
                                         on: line)
            answers.append(rerouted(result))
        }
        // 200 m from the nearest road, heading the way that road runs: nothing points at a branch, so the
        // ordinary rule asks for three fixes held off the route for 5 s.
        XCTAssertEqual(answers, [false, false, false, false, false, true])
        XCTAssertEqual(tracker.progress, 200, accuracy: 0.5)
    }

    func testResumingBesideTheRouteOnADifferentHeadingStillConfirmsQuickly() {
        let line = route([(0, 0), (1_000, 0)])
        var tracker = RouteProgressTracker()
        let second = driveNorth(&tracker, on: line, to: 200)
        tracker.pause()
        for offset in 0..<5 { _ = tracker.process(fix(second + Double(offset), 200), on: line) }
        tracker.resume()
        var answers: [Bool] = []
        for step in 1...3 {
            answers.append(rerouted(tracker.process(fix(second + 5 + Double(step), 200, 13 * Double(step), heading: 90), on: line)))
        }
        // Resume is not a reason to wait longer for strong evidence: three precise fixes over 2 s.
        XCTAssertEqual(answers, [false, false, true])
        XCTAssertEqual(tracker.progress, 200, accuracy: 0.5)
    }

    func testLeftAndRightWrongBranchesConfirmWithCoherentDisplacement() {
        for side in [-1.0, 1.0] {
            let line = route([(0, 0), (1_000, 0)])
            var tracker = RouteProgressTracker()
            let second = driveNorth(&tracker, on: line, to: 200)
            var answers: [Bool] = []
            for step in 1...3 {
                let result = tracker.process(fix(second + Double(step), 200, side * Double(step) * 13,
                                                heading: side > 0 ? 90 : 270), on: line)
                if case .reroute = result { answers.append(true) } else { answers.append(false) }
            }
            XCTAssertEqual(answers, [false, false, true])
            XCTAssertLessThanOrEqual(tracker.progress, 201)
        }
    }

    func testCorrectTurnAndNearbyParallelLaneDoNotConfirmDeparture() {
        let turn = turnRoute()
        var turning = RouteProgressTracker()
        let second = driveNorth(&turning, on: turn, to: 395)
        for step in 1...8 {
            if case .reroute = turning.process(fix(second + Double(step), 400, Double(step) * 13, heading: 90), on: turn) {
                XCTFail("A correctly driven turn rerouted")
            }
        }
        let line = route([(0, 0), (1_000, 0)])
        var parallel = RouteProgressTracker()
        let start = driveNorth(&parallel, on: line, to: 200)
        for step in 1...12 {
            if case .reroute = parallel.process(fix(start + Double(step), 200 + Double(step) * 5, 20,
                                                   heading: 0, speed: 3), on: line) {
                XCTFail("An ambiguous nearby parallel lane rerouted")
            }
        }
    }

    func testSparseWeakOrStationaryBranchEvidenceDoesNotUseFastReroute() {
        let line = route([(0, 0), (1_000, 0)])
        for scenario in 0..<3 {
            var tracker = RouteProgressTracker()
            let second = driveNorth(&tracker, on: line, to: 200)
            for step in 0..<3 {
                let east = scenario == 2 ? [18.0, 13, 20][step] : Double(step + 1) * 13
                let time = second + Double(step) * (scenario == 0 ? 4 : 1)
                if case .reroute = tracker.process(fix(time, 200, east, heading: 90,
                                                       accuracy: scenario == 1 ? 16 : 4), on: line) {
                    XCTFail("Sparse, weak or nondisplacing fixes used the fast confirmation: \(scenario)")
                }
            }
        }
    }

    func testTwoWrongBranchFixesThenReturnDoNotReroute() {
        let line = route([(0, 0), (1_000, 0)])
        var tracker = RouteProgressTracker()
        let second = driveNorth(&tracker, on: line, to: 200)
        for step in 1...2 {
            if case .reroute = tracker.process(fix(second + Double(step), 200, Double(step) * 13, heading: 90), on: line) {
                XCTFail("A brief unconfirmed branch rerouted")
            }
        }
        XCTAssertNotNil(progress(of: tracker.process(fix(second + 3, 213), on: line)))
    }

    // MARK: Road shapes near the fast confirmation thresholds

    private func rerouted(_ result: RouteProgressTracker.Result) -> Bool {
        if case .reroute = result { return true }
        return false
    }

    /// Points on a circle around (`north`, `east`), from `start` to `end` degrees measured from east
    /// toward north, every `step` degrees.
    private func arc(_ north: Double, _ east: Double, radius: Double, from start: Double, to end: Double,
                     step: Double = 10) -> [(Double, Double)] {
        let count = Int(abs(end - start) / step)
        return (0...count).map { index in
            let angle = (start + (end - start) * Double(index) / Double(count)) * .pi / 180
            return (north + radius * sin(angle), east + radius * cos(angle))
        }
    }

    /// Places every `spacing` meters along a drawn path, each with the heading of its stretch.
    private func walk(_ path: [(Double, Double)], spacing: Double) -> [(north: Double, east: Double, heading: Double)] {
        let legs = zip(path, path.dropFirst()).map { a, b in (a, b, hypot(b.0 - a.0, b.1 - a.1)) }
        let total = legs.reduce(0) { $0 + $1.2 }
        var places: [(north: Double, east: Double, heading: Double)] = []
        var target = spacing
        while target <= total {
            var start = 0.0
            for (a, b, length) in legs {
                if start + length >= target {
                    let t = (target - start) / length
                    let heading = (atan2(b.1 - a.1, b.0 - a.0) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
                    places.append((a.0 + t * (b.0 - a.0), a.1 + t * (b.1 - a.1), heading))
                    break
                }
                start += length
            }
            target += spacing
        }
        return places
    }

    /// Precise fixes up the route's first leg to `north`, then one fix a second along `path`. Each answer
    /// says whether that fix asked for a new route.
    private func drive(_ line: DrivingRoute, north: Double, along path: [(Double, Double)], spacing: Double,
                       speed: Double, count: Int) -> (answers: [Bool], progress: Double) {
        var tracker = RouteProgressTracker()
        let second = driveNorth(&tracker, on: line, to: north)
        var answers: [Bool] = []
        for (index, place) in walk(path, spacing: spacing).prefix(count).enumerated() {
            answers.append(rerouted(tracker.process(fix(second + Double(index), place.north, place.east,
                                                        heading: place.heading, speed: speed), on: line)))
        }
        return (answers, tracker.progress)
    }

    func testTightCurveDrivenWideNeverUsesTheFastRule() {
        // On a 15 m bend the road 18 m ahead turns up to 70 degrees from the car's course. A car on the
        // outside of the bend, 10 m off the drawn line, stays under the 12 m offset floor and stays matched.
        for radius in [15.0, 25.0] {
            let bend: [(Double, Double)] = [(0, 0)] + arc(200, radius, radius: radius, from: 180, to: 90) + [(200 + radius, 400)]
            let line = route(bend)
            for offset in [0.0, 10.0] {
                let path: [(Double, Double)] = [(190, -offset)] + arc(200, radius, radius: radius + offset, from: 180, to: 90)
                    + [(200 + radius + offset, 300)]
                let run = drive(line, north: 180, along: path, spacing: 8, speed: 8, count: 40)
                XCTAssertFalse(run.answers.contains(true), "Bend \(radius) m, \(offset) m wide rerouted")
                XCTAssertGreaterThan(run.progress, 450, "Bend \(radius) m, \(offset) m wide lost the route")
            }
        }
    }

    func testRampsUseTheFastRuleOnlyBeyondFiftyFiveDegrees() {
        let main = route([(0, 0), (1_000, 0)])
        // The route stays on the main road. A 30 or 50 degree ramp waits until three fixes have been
        // off the 42 m corridor for 5 s; a 60 degree branch confirms 2 s after its evidence starts.
        for (degrees, expected) in [(30.0, 11), (50.0, 9), (60.0, 3)] {
            let angle = degrees * .pi / 180
            let run = drive(main, north: 200, along: [(200, 0), (200 + 600 * cos(angle), 600 * sin(angle))],
                            spacing: 13, speed: 13, count: 14)
            XCTAssertEqual(run.answers.firstIndex(of: true), expected, "\(degrees) degree ramp")
            // Progress follows the main road only while the ramp is still inside its corridor.
            XCTAssertLessThan(run.progress, 280, "\(degrees) degree ramp ran progress on along the main road")
        }
        // A route that takes the ramp itself never asks again.
        let angle = 30.0 * .pi / 180
        let ramp: [(Double, Double)] = [(0, 0), (200, 0), (200 + 600 * cos(angle), 600 * sin(angle))]
        let rampPath: [(Double, Double)] = [(195, 0)] + Array(ramp.dropFirst())
        let onRamp = drive(route(ramp), north: 190, along: rampPath, spacing: 13, speed: 13, count: 30)
        XCTAssertFalse(onRamp.answers.contains(true))
        XCTAssertGreaterThan(onRamp.progress, 500)
    }

    func testRoundaboutRequestsANewRouteOnlyAfterTheWrongExit() {
        // A 20 m roundabout driven counterclockwise. The route leaves by the second exit, straight on north.
        let ring = arc(300, 0, radius: 20, from: -90, to: 90)
        let drawn: [(Double, Double)] = [(0, 0), (280, 0)] + Array(ring.dropFirst()) + [(700, 0)]
        let line = route(drawn)
        let onRing: [(Double, Double)] = [(275, 0), (280, 0)] + Array(ring.dropFirst()) + [(700, 0)]
        let correct = drive(line, north: 270, along: onRing,
                            spacing: 8, speed: 8, count: 60)
        XCTAssertFalse(correct.answers.contains(true), "The route's own exit rerouted")
        XCTAssertGreaterThan(correct.progress, 700)
        // Out by the first exit, east. Fixes 0 to 3 are still on the ring; the fast rule confirms on fix 8,
        // where the ordinary rule would wait until fix 15.
        let first = arc(300, 0, radius: 20, from: -90, to: 0)
        let outFirst: [(Double, Double)] = [(273, 0), (280, 0)] + Array(first.dropFirst()) + [(300, 400)]
        let wrong = drive(line, north: 268, along: outFirst,
                          spacing: 8, speed: 8, count: 16)
        XCTAssertEqual(wrong.answers.firstIndex(of: true), 8)
        XCTAssertLessThan(wrong.progress, 320, "Progress ran on past the exit the car did not take")
    }

    func testUTurnDrivenAsDrawnKeepsTheRouteAndAMissedUTurnReroutes() {
        let drawn: [(Double, Double)] = [(0, 0), (300, 0), (306, 8), (300, 16), (0, 16)]
        let line = route(drawn)
        let asDrawn: [(Double, Double)] = [(285, 0)] + Array(drawn.dropFirst())
        let followed = drive(line, north: 280, along: asDrawn, spacing: 8, speed: 8, count: 40)
        XCTAssertFalse(followed.answers.contains(true), "The U-turn itself rerouted")
        XCTAssertGreaterThan(followed.progress, 550)
        // Back on the far side of a wide road, 6 m outside the drawn line.
        let wide = drive(line, north: 280, along: [(285, 0), (300, 0), (306, 8), (300, 16), (0, 22)],
                         spacing: 8, speed: 8, count: 40)
        XCTAssertFalse(wide.answers.contains(true), "A wide U-turn rerouted")
        // Straight on instead: the car heads away from the route's return leg and confirms after 2 s.
        let missed = drive(line, north: 280, along: [(285, 0), (700, 0)], spacing: 13, speed: 13, count: 8)
        XCTAssertEqual(missed.answers.firstIndex(of: true), 4)
        XCTAssertLessThanOrEqual(missed.progress, 306)
    }
}
