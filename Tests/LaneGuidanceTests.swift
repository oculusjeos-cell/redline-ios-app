import CoreLocation
import XCTest
@testable import Redline

final class LaneGuidanceTests: XCTestCase {
    func testRightTurnPicksTheRightTwoOfFourLanes() throws {
        let lanes = try XCTUnwrap(LaneGuidance.lanes(from: "left|through|through;right|right", toward: "right"))
        XCTAssertEqual(lanes.map(\.recommended), [false, false, true, true])
        XCTAssertEqual(lanes[2].symbol, "arrow.turn.up.right", "A shared lane shows the turn it is used for")
        XCTAssertEqual(lanes[0].symbol, "arrow.turn.up.left")
        XCTAssertEqual(NavigationScreen.laneSpoken(lanes), "Use the right 2 lanes")
    }

    func testThroughAndEmptyLanes() throws {
        let lanes = try XCTUnwrap(LaneGuidance.lanes(from: "left||none|right", toward: "through"))
        XCTAssertEqual(lanes.map(\.recommended), [false, true, true, false])
        XCTAssertEqual(NavigationScreen.laneSpoken(lanes), "Use lanes 2 and 3 of 4")
    }

    func testSlightTurnAcceptsATurnLaneAndLeftLaneIsSpoken() throws {
        let lanes = try XCTUnwrap(LaneGuidance.lanes(from: "left|through|through", toward: "slight_left"))
        XCTAssertEqual(lanes.map(\.recommended), [true, false, false])
        XCTAssertEqual(NavigationScreen.laneSpoken(lanes), "Use the left lane")
    }

    func testNoLanesWhenTheyTellNothing() {
        XCTAssertNil(LaneGuidance.lanes(from: "through|through", toward: "through"), "Every lane goes")
        XCTAssertNil(LaneGuidance.lanes(from: "left|through", toward: "right"), "No lane goes")
        XCTAssertNil(LaneGuidance.lanes(from: "right", toward: "right"), "One lane")
    }

    func testFixtureRouteGetsLanesOnlyInItsDirection() throws {
        let origin = CLLocationCoordinate2D(latitude: 30, longitude: -84)
        let route = NavigationFixture.guidanceRoute(from: origin)
        let turn = try XCTUnwrap(route.maneuvers.first { $0.symbol == "arrow.turn.up.right" })
        let roads = NavigationFixture.laneRoads(for: route)
        let lanes = try XCTUnwrap(LaneGuidance.lanes(on: route, maneuver: turn, roads: roads))
        XCTAssertEqual(lanes.map(\.recommended), [false, false, true, true])

        // The same road mapped the other way round is one way against the car: no lanes.
        var reversed = roads[0]
        let points = Array(reversed.points.reversed())
        reversed = PostedRoadData.Road(id: reversed.id, tags: reversed.tags, geometry: NavigationLine(points),
                                       nodeIDs: reversed.nodeIDs.reversed(), points: points)
        XCTAssertNil(LaneGuidance.lanes(on: route, maneuver: turn, roads: [reversed]))
        XCTAssertNil(LaneGuidance.lanes(on: route, maneuver: route.maneuvers.last!, roads: roads), "No lanes for the arrival")
    }
}
