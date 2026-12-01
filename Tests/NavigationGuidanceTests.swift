import CoreLocation
import Foundation
import MapKit
import XCTest
@testable import Redline

/// Synthetic routes only: offsets in meters from a fixed point, no recorded trip data.
final class NavigationGuidanceTests: XCTestCase {
    private let epoch = Date(timeIntervalSinceReferenceDate: 100_000)

    private func coordinate(_ north: Double, _ east: Double = 0) -> CLLocationCoordinate2D {
        .init(latitude: 41.8 + north / 111_195, longitude: -87.6 + east / 82_898)
    }

    private func fix(_ seconds: Double, _ north: Double, east: Double = 0,
                     heading: Double? = 0, accuracy: Double = 4) -> NavigationPosition {
        NavigationPosition(coordinate: coordinate(north, east), speedMPS: 13, heading: heading,
                           horizontalAccuracy: accuracy, timestamp: epoch.addingTimeInterval(seconds))
    }

    private func makeRoute() -> DrivingRoute {
        let points = [coordinate(0), coordinate(100), coordinate(200)]
        return DrivingRoute(polyline: MKPolyline(coordinates: points, count: points.count), distance: 200,
                            expectedTravelTime: 25, name: "Test route",
                            steps: [("", nil, points[0], 0), ("Continue straight", nil, points[0], 100),
                                    ("Arrive at Test Place", nil, points[1], 100)],
                            notices: [])
    }

    /// 100 m north, then a right turn and 100 m east.
    private func rightTurn(_ steps: [(String, String?, CLLocationCoordinate2D?, Double)],
                           anchor: DrivingRoute.StepAnchor? = nil) -> DrivingRoute {
        let points = [coordinate(0), coordinate(100), coordinate(100, 100)]
        return DrivingRoute(polyline: MKPolyline(coordinates: points, count: points.count), distance: 200,
                            expectedTravelTime: 25, name: "Test route", steps: steps, notices: [], anchor: anchor)
    }

    // MARK: Step anchoring

    func testMapKitShapedStepsPlaceEachInstructionAtTheEndOfItsStep() {
        // MapKit's shape: an empty zero length start, then each step runs along a road up to the maneuver it names.
        let route = rightTurn([("", nil, coordinate(0), 0), ("Turn right onto Main Street", nil, coordinate(0), 100),
                               ("Arrive at Test Place", nil, coordinate(100), 100)])
        XCTAssertEqual(route.stepAnchor, .end)
        XCTAssertEqual(route.maneuvers.map(\.instruction), ["Turn right onto Main Street", "Arrive at Test Place"])
        XCTAssertEqual(route.maneuvers[0].meters, 100, accuracy: 1)
        XCTAssertEqual(route.maneuvers[0].symbol, "arrow.turn.up.right")
        XCTAssertEqual(route.geometry.turnSymbol(at: route.maneuvers[0].meters), "arrow.turn.up.right")
        XCTAssertEqual(route.maneuvers[1].meters, route.geometry.length, accuracy: 1)
        XCTAssertEqual(route.maneuvers[1].symbol, "flag.checkered")
        XCTAssertTrue(route.maneuvers[1].isArrival)
    }

    func testStepsThatBeginAtTheirManeuverCalibrateToTheStart() {
        let route = rightTurn([("Head north", nil, coordinate(0), 100), ("Turn right onto Main Street", nil, coordinate(100), 100)])
        XCTAssertEqual(route.stepAnchor, .start)
        let turn = try? XCTUnwrap(route.maneuvers.first { $0.instruction.hasPrefix("Turn right") })
        XCTAssertEqual(turn?.meters ?? -1, 100, accuracy: 1)
        XCTAssertEqual(turn?.symbol, "arrow.turn.up.right")
    }

    func testForcedAnchorOverridesCalibration() {
        let steps: [(String, String?, CLLocationCoordinate2D?, Double)] =
            [("", nil, coordinate(0), 0), ("Turn right onto Main Street", nil, coordinate(0), 100),
             ("Arrive at Test Place", nil, coordinate(100), 100)]
        XCTAssertEqual(rightTurn(steps, anchor: .start).stepAnchor, .start)
        XCTAssertEqual(rightTurn(steps, anchor: .start).maneuvers.first?.meters ?? -1, 0, accuracy: 1)
        XCTAssertEqual(rightTurn(steps, anchor: .end).maneuvers.first?.meters ?? -1, 100, accuracy: 1)
    }

    func testTheSignNeverContradictsTheInstructionText() {
        // The text names a left turn on geometry that bends right. The sign follows the text, as the voice does.
        let route = rightTurn([("Head north", nil, coordinate(0), 100), ("Turn left at Main Street", nil, coordinate(100), 100)])
        XCTAssertEqual(route.geometry.turnSymbol(at: 100), "arrow.turn.up.right")
        XCTAssertEqual(route.maneuvers.last?.symbol, "arrow.turn.up.left")
    }

    func testTurnAngleIsSignedAndIgnoresShortJogs() throws {
        let route = rightTurn([("", nil, coordinate(0), 0), ("Arrive", nil, coordinate(0), 200)])
        XCTAssertEqual(try XCTUnwrap(route.geometry.turnAngle(at: 100)), 90, accuracy: 3)
        let left = NavigationLine([coordinate(0), coordinate(100), coordinate(100, -100)])
        XCTAssertEqual(try XCTUnwrap(left.turnAngle(at: 100)), -90, accuracy: 3)
        // A 2 m sideways jog in a straight road is not a turn.
        let jog = NavigationLine([coordinate(0), coordinate(50), coordinate(51, 2), coordinate(52), coordinate(120)])
        XCTAssertEqual(jog.turnSymbol(at: 51), "arrow.up")
        XCTAssertNil(route.geometry.turnAngle(at: 2))
    }

    func testExplicitSymbolsForEnglishProviderWording() {
        let cases: [(String, String?)] = [
            ("Turn right onto Main Street", "arrow.turn.up.right"),
            ("Turn sharp left", "maneuver.sharp.left"),
            ("Take a sharp right onto Oak Lane", "maneuver.sharp.right"),
            ("Make a left onto Pine Street", "arrow.turn.up.left"),
            ("Keep left onto Perry Ave SE", "arrow.up.left"),
            ("Bear right toward Downtown", "arrow.up.right"),
            ("Take the right fork", "maneuver.fork.right"),
            ("Keep left at the fork", "maneuver.fork.left"),
            ("Use the right lane to continue", "arrow.up.right"),
            ("Exit right toward Airport", "maneuver.exit.right"),
            ("Take exit 12 on the left", "maneuver.exit.left"),
            ("Take the ramp to the right toward Test Street", "maneuver.exit.right"),
            ("Merge left onto I-95 N", "maneuver.merge.left"),
            ("Merge onto I-95 N", "maneuver.merge"),
            ("Exit the roundabout onto Main Street", "arrow.triangle.turn.up.right.circle"),
            ("Make a U-turn", "arrow.uturn.up"),
            ("Enter the roundabout and take the 2nd exit", "arrow.triangle.turn.up.right.circle"),
            ("Arrive at Test Place", "flag.checkered"),
            ("Your destination is on the right", "flag.checkered"),
            ("Continue onto Left Street", nil),
            ("Take exit 5 toward Left Bank", nil),
        ]
        for (instruction, symbol) in cases {
            XCTAssertEqual(NavigationManeuver.explicitSymbol(for: instruction), symbol, instruction)
        }
        XCTAssertEqual(NavigationManeuver.side(of: "arrow.up.left"), -1)
        XCTAssertEqual(NavigationManeuver.side(of: "arrow.turn.up.right"), 1)
        XCTAssertEqual(NavigationManeuver.side(of: "maneuver.exit.left"), -1)
        XCTAssertEqual(NavigationManeuver.side(of: "maneuver.fork.right"), 1)
        XCTAssertNil(NavigationManeuver.side(of: "arrow.up"))
        XCTAssertNil(NavigationManeuver.side(of: "maneuver.merge"))
    }

    func testGeometryBandsGiveSlightTurnSharpAndUTurn() {
        // North 100 m, then off at the given bearing for 100 m: the turn angle is the bearing.
        func bend(_ degrees: Double) -> String {
            let radians = degrees * .pi / 180
            let line = NavigationLine([coordinate(0), coordinate(100),
                                       coordinate(100 + 100 * cos(radians), 100 * sin(radians))])
            return line.turnSymbol(at: 100)
        }
        XCTAssertEqual(bend(10), "arrow.up")
        XCTAssertEqual(bend(30), "arrow.up.right")
        XCTAssertEqual(bend(-30), "arrow.up.left")
        XCTAssertEqual(bend(90), "arrow.turn.up.right")
        XCTAssertEqual(bend(-90), "arrow.turn.up.left")
        XCTAssertEqual(bend(135), "maneuver.sharp.right")
        XCTAssertEqual(bend(-135), "maneuver.sharp.left")
        XCTAssertEqual(bend(170), "arrow.uturn.up")
    }

    func testEveryEmittedSymbolHasADrawingOrIsAStateSymbol() {
        let instructions = ["Turn right", "Turn left", "Sharp right", "Sharp left", "Keep right", "Keep left",
                            "Take the left fork", "Take the right fork", "Exit left", "Exit right", "Merge left",
                            "Merge right", "Merge onto I-10", "Make a U-turn", "Enter the roundabout", "Arrive at Home"]
        var emitted = Set(instructions.compactMap(NavigationManeuver.explicitSymbol(for:)))
        let line = NavigationLine([coordinate(0), coordinate(100), coordinate(100, 100)])
        emitted.insert(line.turnSymbol(at: 100))
        emitted.formUnion(["arrow.up", "arrow.up.left", "arrow.up.right", "arrow.uturn.up", "maneuver.sharp.left",
                           "maneuver.sharp.right", "pause.circle", "pause.fill", "flag.checkered"])
        for symbol in emitted {
            let drawn = ManeuverArt(symbol: symbol) != nil || ManeuverArt.stateSymbols.contains(symbol)
            XCTAssertTrue(drawn, "\(symbol) has no drawing and is not a state symbol")
            if ManeuverArt(symbol: symbol) == nil {
                XCTAssertEqual(ManeuverMark(symbol: symbol), .system(symbol))
            }
        }
        for art in ManeuverArt.allCases {
            XCTAssertEqual(ManeuverMark(symbol: art.symbol), .art(art), "\(art) does not round-trip")
        }
        XCTAssertEqual(ManeuverMark(symbol: "maneuver.merge"), .art(.mergeLeft))
        XCTAssertEqual(ManeuverMark(symbol: "car.side"), .art(.straight), "An unknown name draws the straight arrow")
        XCTAssertEqual(ManeuverMark(symbol: ""), .art(.straight))
    }

    // MARK: Progress

    func testCourseProgressAndArrivalRequireDistinctFixes() {
        let route = makeRoute()
        var guidance = GuidanceProgress()
        guard case let .matched(start) = guidance.process(fix(0, 0), on: route) else { return XCTFail("Expected route origin") }
        XCTAssertEqual(start.next.instruction, "Continue straight")
        XCTAssertEqual(start.distanceToNext, 100, accuracy: 2)
        guard case let .matched(moving) = guidance.process(fix(5, 70), on: route) else { return XCTFail("Expected progress") }
        XCTAssertEqual(moving.progress, 70, accuracy: 2)
        if case .waiting = guidance.process(fix(5, 190), on: route) {} else { XCTFail("Duplicate timestamp changed navigation") }
        guard case let .matched(nearEnd) = guidance.process(fix(12, 180), on: route) else { return XCTFail("Expected approach") }
        XCTAssertFalse(nearEnd.arrived)
        XCTAssertEqual(nearEnd.next.instruction, "Arrive at Test Place")
        guard case let .matched(finish) = guidance.process(fix(14, 200), on: route) else { return XCTFail("Expected arrival") }
        XCTAssertTrue(finish.arrived)
    }

    func testRerouteIgnoresWeakFixAndRequiresSustainedDeparture() {
        let route = makeRoute()
        var guidance = GuidanceProgress()
        _ = guidance.process(fix(0, 0), on: route)
        if case .waiting = guidance.process(fix(1, 20, east: 100, accuracy: 42), on: route) {} else { XCTFail("Weak fix must be ignored") }
        // A weak fix says nothing about the route, so the match it interrupted still stands.
        XCTAssertTrue(guidance.isOnRoute)
        XCTAssertEqual(guidance.progress, 0, accuracy: 1)
        for seconds in [2.0, 4.0] {
            if case .waiting = guidance.process(fix(seconds, 50, east: 110), on: route) {} else { XCTFail("Departure not yet confirmed") }
        }
        if case .reroute = guidance.process(fix(8, 80, east: 110), on: route) {} else { XCTFail("Expected confirmed departure") }
    }

    // MARK: Map alignment

    func testMapAlignmentNeedsNoRoadDataAndKeepsTheFixWhenARoadDisagrees() throws {
        let route = makeRoute()
        let original = fix(0, 20, east: 3)
        let moving = fix(1, 33, east: 3)
        var guidance = GuidanceProgress()
        guard case let .matched(first) = guidance.process(original, on: route) else { return XCTFail("Expected route match") }
        // One fix is not yet a confident match.
        XCTAssertNil(RouteMapAlignment.position(original, snapshot: first, on: route, independentlyMatchedRoad: nil, now: original.timestamp))
        guard case let .matched(snapshot) = guidance.process(moving, on: route) else { return XCTFail("Expected forward progress") }
        XCTAssertTrue(snapshot.confident)

        // Posted road data off: the car is still drawn on the route.
        let aligned = try XCTUnwrap(RouteMapAlignment.position(moving, snapshot: snapshot, on: route,
                                                               independentlyMatchedRoad: nil, now: moving.timestamp))
        XCTAssertEqual(aligned.coordinate.longitude, coordinate(33).longitude, accuracy: 0.000_000_01)
        XCTAssertEqual(try XCTUnwrap(aligned.routeProgress), 33, accuracy: 1)
        XCTAssertEqual(try XCTUnwrap(aligned.heading), 0, accuracy: 0.5)
        XCTAssertEqual(aligned.timestamp, moving.timestamp)
        XCTAssertEqual(aligned.speedMPS, moving.speedMPS)
        XCTAssertEqual(aligned.horizontalAccuracy, moving.horizontalAccuracy)
        // The measured fix itself is untouched.
        XCTAssertEqual(moving.coordinate.longitude, coordinate(33, 3).longitude, accuracy: 0.000_000_01)
        XCTAssertNil(moving.routeProgress)

        let agreeing = RoadMatch(id: 12, limit: nil, heading: 0, coordinate: aligned.coordinate)
        let ambiguous = RoadMatch(id: nil, limit: nil, heading: 0, coordinate: coordinate(33, 25))
        XCTAssertNotNil(RouteMapAlignment.position(moving, snapshot: snapshot, on: route, independentlyMatchedRoad: agreeing, now: moving.timestamp))
        XCTAssertNotNil(RouteMapAlignment.position(moving, snapshot: snapshot, on: route, independentlyMatchedRoad: ambiguous, now: moving.timestamp))
        let parallel = RoadMatch(id: 13, limit: nil, heading: 0, coordinate: coordinate(33, 25))
        XCTAssertNil(RouteMapAlignment.position(moving, snapshot: snapshot, on: route, independentlyMatchedRoad: parallel, now: moving.timestamp))
        XCTAssertNil(RouteMapAlignment.position(moving, snapshot: snapshot, on: route, independentlyMatchedRoad: nil,
                                                now: moving.timestamp.addingTimeInterval(20)))
    }

    func testMapAlignmentHoldsOffForAFixAwayFromTheLine() {
        let route = makeRoute()
        var guidance = GuidanceProgress()
        _ = guidance.process(fix(0, 20), on: route)
        guard case let .matched(snapshot) = guidance.process(fix(1, 33, east: 30, accuracy: 20), on: route) else {
            return XCTFail("Expected a loose route match")
        }
        XCTAssertFalse(snapshot.confident)
        XCTAssertNil(RouteMapAlignment.position(fix(1, 33, east: 30, accuracy: 20), snapshot: snapshot, on: route,
                                                independentlyMatchedRoad: nil, now: epoch.addingTimeInterval(1)))
    }

    func testPostedLimitsRequireDirectionAndSuppressCompetingRoads() throws {
        let northbound = NavigationLine([coordinate(0), coordinate(200)])
        let road = PostedRoadData.Road(id: 10, tags: ["maxspeed:forward": "45 mph", "maxspeed:backward": "50"], geometry: northbound)
        XCTAssertEqual(road.limit(forward: true)?.mph, 45)
        XCTAssertEqual(road.limit(forward: false)?.mph, 31)
        XCTAssertNil(road.limit(forward: nil))
        let conditional = PostedRoadData.Road(id: 11, tags: ["maxspeed": "30 mph", "maxspeed:conditional": "20 mph @ (school)"], geometry: northbound)
        XCTAssertNil(conditional.limit(forward: true))
        let divided = PostedRoadData.Road(id: 12, tags: ["maxspeed": "30 mph", "oneway": "yes"],
                                          geometry: NavigationLine([coordinate(0, 5), coordinate(200, 5)]))
        let roads = PostedRoadData(roads: [road, divided], cameras: [])
        let north = try XCTUnwrap(roads.match(coordinate(85), accuracy: 8, heading: 0))
        XCTAssertNil(north.id)
        XCTAssertNil(north.limit)
        let south = try XCTUnwrap(roads.match(coordinate(85), accuracy: 8, heading: 180))
        XCTAssertEqual(south.id, 10)
        XCTAssertEqual(south.limit?.mph, 31)
        XCTAssertNil(roads.match(coordinate(85), accuracy: 27, heading: 180))
    }

    func testReportsRequireTheRoadAheadAndCorrectDirection() {
        let route = makeRoute()
        let ahead = coordinate(80)
        XCTAssertNotNil(RelevantRoadAlert.route(ahead, direction: 0, route: route, progress: 20, limit: 100))
        XCTAssertNil(RelevantRoadAlert.route(ahead, direction: 180, route: route, progress: 20, limit: 100))
        XCTAssertNil(RelevantRoadAlert.route(ahead, direction: 0, route: route, progress: 100, limit: 100))
        XCTAssertNil(RelevantRoadAlert.route(coordinate(80, 30), direction: 0, route: route, progress: 20, limit: 100))
        XCTAssertNotNil(RelevantRoadAlert.ahead(ahead, direction: 0, from: fix(0, 0), limit: 100))
        XCTAssertNil(RelevantRoadAlert.ahead(ahead, direction: 0, from: fix(0, 0, heading: 180), limit: 100))
        XCTAssertNil(RelevantRoadAlert.ahead(coordinate(80, 30), direction: 0, from: fix(0, 0), limit: 100))
    }

    func testOverpassGeometryAndFixedCameraParseThroughSameDecoder() throws {
        let bytes = Data(#"""
        {"elements":[{"type":"way","id":4,"geometry":[{"lat":41.80,"lon":-87.6},{"lat":41.802,"lon":-87.6}],"tags":{"maxspeed":"35 mph","highway":"primary"}},{"type":"node","id":5,"lat":41.801,"lon":-87.6,"tags":{"highway":"speed_camera","direction":"north"}}]}
        """#.utf8)
        let result = try PostedRoadData.parse(bytes)
        XCTAssertEqual(result.match(coordinate(85), accuracy: 6, heading: 0)?.limit?.mph, 35)
        XCTAssertEqual(result.cameras.map(\.nodeID), [5])
        XCTAssertEqual(result.cameras.first?.heading, 0)
    }

    func testFloridaDOTRequiresTightMovingMatchAndAnUnambiguousCenterline() throws {
        let bytes = Data(#"""
        {"features":[{"attributes":{"FID":12,"SPEED":35,"ROAD_SIDE":"C"},"geometry":{"paths":[[[-87.6,41.8],[-87.6,41.802]]]}},
                     {"attributes":{"FID":13,"SPEED":30,"ROAD_SIDE":"R"},"geometry":{"paths":[[[-87.6,41.803],[-87.6,41.805]]]}}]}
        """#.utf8)
        let roads = try PostedRoadData.parseFlorida(bytes)
        let reference = try XCTUnwrap(roads.match(coordinate(80), accuracy: 5, heading: 0))
        XCTAssertEqual(reference.limit, PostedSpeedLimit(mph: 35, source: "Florida DOT", isInventoryReference: true))
        XCTAssertNil(reference.id)
        XCTAssertNil(roads.match(coordinate(80, 10), accuracy: 5, heading: 0))
        XCTAssertNil(roads.match(coordinate(80), accuracy: 11, heading: 0))
        XCTAssertNil(roads.match(coordinate(80), accuracy: 5, heading: nil))
        XCTAssertNil(roads.match(coordinate(430), accuracy: 5, heading: 0)?.limit)
    }

    func testWorkZoneFeedRequiresFreshActiveDrivingEvents() throws {
        let feed = WorkZoneFeed("Fixture DOT", 40...42, -89 ... -86, "https://example.org/wzdx")
        let time = ISO8601DateFormatter()
        func stamp(_ offset: Double) -> String { time.string(from: epoch.addingTimeInterval(offset)) }
        func feature(id: Int, status: String) -> [String: Any] {
            ["id": id, "properties": ["event_status": status, "start_date": stamp(-90), "end_date": stamp(90),
                "vehicle_impact": "all-lanes-closed", "core_details": ["event_type": "work-zone", "direction": "northbound", "road_names": ["Main Street"]]],
             "geometry": ["type": "LineString", "coordinates": [[-87.6, 41.8], [-87.6, 41.802]]]]
        }
        func body(updated: Double) throws -> Data {
            try JSONSerialization.data(withJSONObject: ["feed_info": ["update_date": stamp(updated)],
                "features": [feature(id: 10, status: "active"), feature(id: 11, status: "pending")]])
        }
        let data = try feed.parse(body(updated: -10), now: epoch)
        XCTAssertEqual(data.map(\.title), ["Road closure"])
        XCTAssertEqual(data.first?.source, "Fixture DOT")
        XCTAssertEqual(data.first?.heading, 0)
        XCTAssertThrowsError(try feed.parse(body(updated: -8_000), now: epoch))
    }

    // MARK: Map surface

    /// The configuration the live map applies while browsing. Traffic is on for both styles: there is no
    /// switch, and a switch saved off by an earlier version is not read.
    @MainActor
    func testTheLiveMapAlwaysShowsAppleTrafficOnBothStyles() throws {
        let standard = try XCTUnwrap(NavigationMapSurface.configuration(for: .standard) as? MKStandardMapConfiguration)
        XCTAssertTrue(standard.showsTraffic)
        XCTAssertEqual(standard.emphasisStyle, .default)
        let hybrid = try XCTUnwrap(NavigationMapSurface.configuration(for: .satellite) as? MKHybridMapConfiguration)
        XCTAssertTrue(hybrid.showsTraffic)
        XCTAssertEqual(NavigationMapSurface.defaultPitch, 54)
    }

    /// While guiding, the base map's traffic fill is off so it never shows around the route line.
    @MainActor
    func testGuidanceMapDropsTheTrafficFillUnderTheRoute() throws {
        let standard = try XCTUnwrap(NavigationMapSurface.configuration(for: .standard, traffic: false) as? MKStandardMapConfiguration)
        XCTAssertFalse(standard.showsTraffic)
        let hybrid = try XCTUnwrap(NavigationMapSurface.configuration(for: .satellite, traffic: false) as? MKHybridMapConfiguration)
        XCTAssertFalse(hybrid.showsTraffic)
    }

    func testDroppedAndParkedPinsKeepTheirExactCoordinateOrAreNotDrawn() {
        // Synthetic places only. The coordinate comes back bit for bit, never rounded or moved.
        for (latitude, longitude) in [(41.878_123_456_789, -87.629_987_654_321), (0, 0), (-33.8688, 151.2093),
                                      (85.051_128_78, 179.999_999), (-85.051_128_78, -180)] {
            let given = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
            let drawn = NavigationMapSurface.droppedCoordinate(given)
            XCTAssertEqual(drawn?.latitude, latitude, "\(latitude), \(longitude)")
            XCTAssertEqual(drawn?.longitude, longitude, "\(latitude), \(longitude)")
        }
        let unplaceable: [(Double, Double)] = [(.nan, 0), (0, .infinity), (91, 0), (0, 181), (85.06, 10), (-89, 10)]
        for (latitude, longitude) in unplaceable {
            XCTAssertNil(NavigationMapSurface.droppedCoordinate(.init(latitude: latitude, longitude: longitude)),
                         "\(latitude), \(longitude) has no place on the map")
        }
    }
}
