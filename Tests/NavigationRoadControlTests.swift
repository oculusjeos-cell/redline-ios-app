import CoreLocation
import Foundation
import XCTest
@testable import Redline

final class NavigationRoadControlTests: XCTestCase {
    private let origin = CLLocationCoordinate2D(latitude: 30, longitude: -84)

    func testPresentationKeepsSmallNearestSetDuringGuidanceButNotOverviewOrDistantBrowse() {
        let eligible = (0..<20).map { control(Int64($0), point(40 + Double($0) * 20),
                                            kind: $0 % 2 == 0 ? .stop : .trafficSignal, headings: [0]) }
        let guiding = NavigationRoadControl.mapPresentation(eligible, guiding: true, overview: false, cameraDistance: 3_200)
        XCTAssertEqual(guiding.map(\.id), Array(0..<6).map(Int64.init))
        XCTAssertTrue(guiding.contains { $0.kind == .stop })
        XCTAssertTrue(guiding.contains { $0.kind == .trafficSignal })
        XCTAssertTrue(NavigationRoadControl.mapPresentation(eligible, guiding: true, overview: true, cameraDistance: 1_500).isEmpty)
        XCTAssertTrue(NavigationRoadControl.mapPresentation(eligible, guiding: true, overview: false, cameraDistance: 4_501).isEmpty)
        XCTAssertTrue(NavigationRoadControl.mapPresentation(eligible, guiding: false, overview: false, cameraDistance: 2_201).isEmpty)
        XCTAssertEqual(NavigationRoadControl.mapPresentation(eligible, guiding: false, overview: false, cameraDistance: 2_200).count, 12)
        XCTAssertTrue(NavigationRoadControl.mapPresentation([], guiding: true, overview: false, cameraDistance: 1_500).isEmpty)
        XCTAssertTrue(NavigationRoadControl.mapPresentation(eligible, guiding: true, overview: false, cameraDistance: .nan).isEmpty)
    }

    func testRelativeDirectionUsesOwningWayOrientationAndActualNodePosition() throws {
        let data = try PostedRoadData.parse(Data(#"{"elements":[{"type":"way","id":10,"nodes":[1,2,3],"tags":{"highway":"primary"},"geometry":[{"lat":30,"lon":-84},{"lat":30.001,"lon":-84},{"lat":30.002,"lon":-84}]},{"type":"node","id":2,"lat":30.001,"lon":-84,"tags":{"highway":"stop","stop:direction":"backward"}}]}"#.utf8))
        let sign = try XCTUnwrap(data.controls.first)
        XCTAssertEqual(sign.id, 2)
        XCTAssertEqual(sign.coordinate.latitude, 30.001)
        XCTAssertEqual(sign.coordinate.longitude, -84)
        XCTAssertEqual(sign.applicableHeadings.count, 1)
        XCTAssertEqual(sign.applicableHeadings[0], 180, accuracy: 0.1)
        XCTAssertTrue(sign.directionKnown)
        XCTAssertEqual(sign.roadIDs, [10])
        XCTAssertEqual(sign.title, "Mapped stop sign")
    }

    func testAmbiguousCrossingStopIsOmittedButAllWayStopAndSignalsKeepAxes() {
        let north = road(10, [1, 2, 3], [point(-100), origin, point(100)])
        let east = road(20, [4, 2, 5], [point(0, east: -100), origin, point(0, east: 100)])
        XCTAssertNil(PostedRoadData.roadControl(id: 2, tags: ["highway": "stop"], coordinate: origin, roads: [north, east]))
        XCTAssertNil(PostedRoadData.roadControl(id: 2, tags: ["highway": "stop", "direction": "forward"], coordinate: origin, roads: [north, east]))
        let allWay = PostedRoadData.roadControl(id: 2, tags: ["highway": "stop", "stop": "all"], coordinate: origin, roads: [north, east])
        XCTAssertEqual(allWay?.applicableHeadings.count, 4)
        let signal = PostedRoadData.roadControl(id: 2, tags: ["highway": "traffic_signals"], coordinate: origin, roads: [north, east])
        XCTAssertEqual(signal?.applicableHeadings.count, 4)
        XCTAssertEqual(signal?.title, "Mapped traffic signal")
        XCTAssertTrue(signal?.detail.contains("phase") == true)
    }

    func testCrossingStopOnTheNodeBelongsToTheSmallerRoad() throws {
        let side = road(10, [1, 2, 3], [point(-100), origin, point(100)], highway: "residential")
        let main = road(20, [4, 2, 5], [point(0, east: -100), origin, point(0, east: 100)], highway: "secondary")
        let sign = try XCTUnwrap(PostedRoadData.roadControl(id: 2, tags: ["highway": "stop"], coordinate: origin, roads: [side, main]))
        XCTAssertEqual(sign.roadIDs, [10])
        XCTAssertEqual(sign.applicableHeadings.count, 2)
        XCTAssertTrue(sign.applicableHeadings.contains { abs($0 - 0) < 1 || abs($0 - 360) < 1 })
        XCTAssertTrue(sign.applicableHeadings.contains { abs($0 - 180) < 1 })
        XCTAssertFalse(sign.directionKnown)
    }

    func testDetachedUnsupportedDirectionAndPedestrianOnlySignalsAreExcluded() {
        let north = road(10, [1, 2, 3], [point(-100), origin, point(100)])
        XCTAssertNil(PostedRoadData.roadControl(id: 7, tags: ["highway": "stop"], coordinate: origin, roads: [north]))
        XCTAssertNil(PostedRoadData.roadControl(id: 2, tags: ["highway": "stop", "direction": "270"], coordinate: origin, roads: [north]))
        let footway = road(20, [1, 2, 3], [point(-100), origin, point(100)], highway: "footway")
        XCTAssertNil(PostedRoadData.roadControl(id: 2, tags: ["highway": "traffic_signals"], coordinate: origin, roads: [footway]))
    }

    func testRouteAheadFilteringRejectsCrossingOppositeParallelAndPassedControls() {
        let route = NavigationFixture.make([point(-100), point(500)], name: "Synthetic control road", duration: 60, steps: [("Continue", nil, 0)])
        let controls = [control(1, point(200), headings: [0]), control(2, point(220), headings: [90]),
                        control(3, point(250, east: 24), headings: [0]), control(4, point(-40), headings: [0]),
                        control(5, point(280), headings: [180])]
        let visible = NavigationRoadControl.visible(controls, position: position(), route: route, progress: 100)
        XCTAssertEqual(visible.map(\.id), [1])
    }

    func testFreeDriveDeduplicatesOnlySameKindAndCapsNearbyControls() {
        var controls = [control(1, point(100), headings: [0]), control(2, point(103), headings: [0]),
                        control(3, point(100), kind: .trafficSignal, headings: [0]), control(4, point(150), headings: [180])]
        let nearby = NavigationRoadControl.visible(controls, position: position(), route: nil, progress: nil)
        XCTAssertEqual(Set(nearby.map(\.id)), [1, 3])
        controls = (0..<40).map { control(Int64($0), point(40 + Double($0) * 15), headings: [0]) }
        XCTAssertEqual(NavigationRoadControl.visible(controls, position: position(), route: nil, progress: nil).count, 24)
        XCTAssertTrue(NavigationRoadControl.visible(controls, position: position(accuracy: 80), route: nil, progress: nil).isEmpty)
    }

    func testOffsetStopAtCornerUsesEligibleInboundProjection() {
        let route = NavigationFixture.make([origin, point(200), point(200, east: 300)], name: "Offset L turn", duration: 60,
                                           steps: [("Continue", nil, 0)])
        // Nearest geometric edge is outbound, but the mapped stop controls the incoming northbound approach.
        let stop = control(1, point(202, east: 1), headings: [0])
        let visible = NavigationRoadControl.visible([stop], position: position(), route: route, progress: 0)
        XCTAssertEqual(visible.map(\.id), [1])
    }

    func testFreeDriveKeepsOnlyRoadAheadBeyondSmallLocalMapContext() {
        let otherRoad = NavigationRoadControl(id: 4, kind: .stop, coordinate: point(100, east: 8), applicableHeadings: [0],
                                             directionKnown: true, roadIDs: [20])
        let controls = [control(1, point(100), headings: [0]), control(2, point(-100), headings: [0]),
                        control(3, point(20, east: 8), headings: [90]), otherRoad]
        let context = NavigationRoadControlContext(heading: 0, roadID: 10)
        XCTAssertEqual(Set(NavigationRoadControl.visible(controls, position: position(), route: nil, progress: nil, context: context).map(\.id)), [1, 3])
        let stationary = NavigationPosition(coordinate: origin, speedMPS: 0, heading: nil, horizontalAccuracy: 4, timestamp: Date())
        XCTAssertEqual(NavigationRoadControl.visible(controls, position: stationary, route: nil, progress: nil).map(\.id), [3])
    }

    func testMeasuredApproachSurvivesStopButExpiresOrResetsOnAnotherRoad() {
        let now = Date(timeIntervalSince1970: 1_000)
        var continuity = NavigationRoadControlContinuity()
        let moving = NavigationPosition(coordinate: origin, speedMPS: 8, heading: 0, horizontalAccuracy: 4, timestamp: now)
        let road = RoadMatch(id: 10, limit: nil, heading: 0, coordinate: origin)
        _ = continuity.update(moving, road: road, now: now)
        let stopped = NavigationPosition(coordinate: origin, speedMPS: 0, heading: nil, horizontalAccuracy: 4, timestamp: now.addingTimeInterval(5))
        let held = continuity.update(stopped, road: road, now: stopped.timestamp)
        XCTAssertEqual(held.heading, 0)
        XCTAssertEqual(held.roadID, 10)
        let controls = [control(1, point(100), headings: [0]), control(2, point(100, east: 8), headings: [90])]
        XCTAssertEqual(NavigationRoadControl.visible(controls, position: stopped, route: nil, progress: nil, context: held).map(\.id), [1])
        let expired = NavigationPosition(coordinate: origin, speedMPS: 0, heading: nil, horizontalAccuracy: 4, timestamp: now.addingTimeInterval(31))
        XCTAssertNil(continuity.update(expired, road: road, now: expired.timestamp).heading)
        _ = continuity.update(moving, road: road, now: now)
        let anotherRoad = RoadMatch(id: 20, limit: nil, heading: 90, coordinate: origin)
        XCTAssertNil(continuity.update(stopped, road: anotherRoad, now: stopped.timestamp).heading)
    }

    func testControlApproachSkipsSubTwoMeterMicrolinks() throws {
        let points = [point(-10), point(0, east: -0.3), origin, point(0, east: 0.3), point(10)]
        let way = road(10, [1, 2, 3, 4, 5], points)
        let control = try XCTUnwrap(PostedRoadData.roadControl(id: 3, tags: ["highway": "stop", "direction": "forward"], coordinate: origin, roads: [way]))
        XCTAssertEqual(control.applicableHeadings.count, 1)
        XCTAssertEqual(control.applicableHeadings[0], 0, accuracy: 0.1)
    }

    func testControlAheadAfterTurnUsesLocalRouteHeadingAndOneWaySignalsKeepAllowedApproach() throws {
        let corner = point(200)
        let end = point(200, east: 300)
        let route = NavigationFixture.make([origin, corner, end], name: "Synthetic turning road", duration: 60, steps: [("Continue", nil, 0)])
        let signal = control(1, point(200, east: 100), kind: .trafficSignal, headings: [90])
        XCTAssertEqual(NavigationRoadControl.visible([signal], position: position(), route: route, progress: 0).map(\.id), [1])
        var oneWay = road(10, [1, 2, 3], [point(-100), origin, point(100)])
        oneWay = PostedRoadData.Road(id: oneWay.id, tags: ["highway": "primary", "oneway": "yes"], geometry: oneWay.geometry,
                                    nodeIDs: oneWay.nodeIDs, points: oneWay.points)
        let mapped = try XCTUnwrap(PostedRoadData.roadControl(id: 2, tags: ["highway": "traffic_signals"], coordinate: origin, roads: [oneWay]))
        XCTAssertEqual(mapped.applicableHeadings.count, 1)
        XCTAssertEqual(mapped.applicableHeadings[0], 0, accuracy: 0.1)
        XCTAssertNil(PostedRoadData.roadControl(id: 2, tags: ["highway": "stop", "direction": "backward"], coordinate: origin, roads: [oneWay]))
    }

    func testSpeedLookupOffKeepsMappedControlsAndCameraData() {
        var cache = NavigationRoadCache()
        let now = Date()
        let sign = control(1, point(100), headings: [0])
        let camera = PostedRoadData.Camera(nodeID: 7, coordinate: point(150), heading: 0)
        cache.insertBase(PostedRoadData(roads: [], cameras: [camera], controls: [sign]), near: origin, now: now)
        let data = cache.tile(near: origin, now: now, includeInventory: false)?.data
        XCTAssertEqual(data?.controls.map(\.id), [1])
        XCTAssertEqual(data?.cameras.map(\.nodeID), [7])
    }

    private func control(_ id: Int64, _ coordinate: CLLocationCoordinate2D, kind: NavigationRoadControl.Kind = .stop,
                         headings: [Double]) -> NavigationRoadControl {
        NavigationRoadControl(id: id, kind: kind, coordinate: coordinate, applicableHeadings: headings, directionKnown: true, roadIDs: [10])
    }

    private func position(accuracy: Double = 4) -> NavigationPosition {
        .init(coordinate: origin, speedMPS: 10, heading: 0, horizontalAccuracy: accuracy, timestamp: Date())
    }

    private func point(_ north: Double, east: Double = 0) -> CLLocationCoordinate2D { NavigationFixture.offset(origin, north: north, east: east) }

    private func road(_ id: Int64, _ nodes: [Int64], _ points: [CLLocationCoordinate2D], highway: String = "primary") -> PostedRoadData.Road {
        PostedRoadData.Road(id: id, tags: ["highway": highway], geometry: NavigationLine(points), nodeIDs: nodes, points: points)
    }
}
