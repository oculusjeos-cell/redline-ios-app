import CoreLocation
import Foundation
import MapKit
import XCTest
@testable import Redline

/// Road alerts along the route: OpenStreetMap cameras and traffic incidents. Recorded or schema-built JSON only;
/// a stub URL protocol answers every request, so no test reaches the network.
final class RouteRoadAlertsTests: XCTestCase {
    /// Recorded 2026-11-30 13:25 CDT from overpass-api.de with the exact query shape `RouteCameraLookup.query` builds.
    private let recordedCameras = Data(#"""
    {"version":0.6,"generator":"Overpass API 0.7.62.11 87bfad18","osm3s":{"timestamp_osm_base":"2026-11-30T18:23:48Z","copyright":"The data included in this document is from www.openstreetmap.org. The data is made available under ODbL."},"elements":[
    {"type":"node","id":3992613695,"lat":41.9038821,"lon":-87.6870421,"tags":{"enforcement":"maxspeed","highway":"speed_camera","maxspeed":"20 mph"}},
    {"type":"node","id":5076522476,"lat":41.9369723,"lon":-87.7859752,"tags":{"description":"SB speed camera","direction":"165","highway":"speed_camera","man_made":"mast","mapillary":"1388870551506206","maxspeed":"20 mph"}},
    {"type":"node","id":8023991516,"lat":41.9369765,"lon":-87.7858073,"tags":{"description":"SB speed camera","direction":"345","highway":"speed_camera","man_made":"mast","mapillary":"1388870551506206","maxspeed":"20 mph"}}
    ]}
    """#.utf8)

    /// Built from the documented Mapbox Directions response schema (routes[].legs[].incidents[]), not recorded:
    /// no token is available to record one. The route runs north from 41.80000, -87.60000.
    private let mapboxAnswer = Data(#"""
    {"code":"Ok","routes":[{"distance":1200,"duration":120,
     "geometry":{"type":"LineString","coordinates":[[-87.6,41.8],[-87.6,41.8027],[-87.6,41.8054],[-87.6,41.8081],[-87.6,41.8108]]},
     "legs":[{"distance":1200,"incidents":[
       {"id":"101","type":"accident","description":"Crash in right lane","impact":"major","geometry_index_start":1,"geometry_index_end":2,
        "start_time":"2026-11-30T17:00:00Z","end_time":"2026-11-30T20:00:00Z","closed":false,"affected_road_names":["Test Ave"]},
       {"id":202,"type":"construction","sub_type_description":"Bridge work","geometry_index_start":2,"closed":true},
       {"id":"303","type":"congestion","geometry_index_start":1},
       {"id":"404","type":"alien_invasion","geometry_index_start":1},
       {"type":"road_hazard","geometry_index_start":1},
       {"id":"505","type":"road_hazard","geometry_index_start":3,"end_time":"2026-11-30T10:00:00Z"},
       {"id":"606","type":"road_hazard","geometry_index_start":3,"start_time":"2026-12-01T10:00:00Z"},
       {"id":"707","type":"lane_restriction","south":41.8050,"west":-87.6001,"north":41.8058,"east":-87.5999},
       {"id":"808","type":"disabled_vehicle","geometry_index_start":99},
       {"id":"101","type":"accident","geometry_index_start":1}
     ]}]}]}
    """#.utf8)

    private let now = ISO8601DateFormatter().date(from: "2026-11-30T18:00:00Z")!
    private let fakeToken = "pk.FAKE-TEST-TOKEN-not-a-real-one-0000"

    // MARK: Route cameras

    func testCameraBoxesLeaveOutTheRouteEndsAndSnapOutwardToTheGrid() {
        let line = NavigationLine((0...50).map { coordinate(Double($0) * 100) })
        let boxes = RouteCameraLookup.boxes(along: line)
        XCTAssertEqual(boxes.count, 2, "4,400 m after trimming is two 3 km chunks")
        let start = coordinate(0), end = coordinate(5_000)
        XCTAssertGreaterThan(boxes[0].south, start.latitude, "The exact trip start is never inside the query")
        XCTAssertLessThan(boxes[1].north, end.latitude, "The exact trip end is never inside the query")
        XCTAssertLessThanOrEqual(boxes[0].south, coordinate(300).latitude - 0.0009)
        XCTAssertGreaterThanOrEqual(boxes[1].north, coordinate(4_700).latitude + 0.0009)
        for box in boxes {
            for value in [box.south, box.west, box.north, box.east] {
                XCTAssertEqual(value * 1_000, (value * 1_000).rounded(), accuracy: 1e-6)
            }
            XCTAssertLessThan(box.west, -87.6)
            XCTAssertGreaterThan(box.east, -87.6)
        }
        XCTAssertTrue(RouteCameraLookup.boxes(along: NavigationLine([coordinate(0), coordinate(700)])).isEmpty,
                      "A route shorter than its trimmed ends sends nothing")
    }

    func testCameraQueryIsTheRecordedShapeAndPostsAsAForm() throws {
        let boxes = [RouteCameraLookup.Box(south: 41.919, west: -87.788, north: 41.951, east: -87.784),
                     RouteCameraLookup.Box(south: 41.902, west: -87.689, north: 41.906, east: -87.685)]
        let query = RouteCameraLookup.query(boxes, serverTimeout: 15)
        XCTAssertEqual(query, "[out:json][timeout:15];(node[highway=speed_camera](41.919,-87.788,41.951,-87.784);"
                       + "node[highway=speed_camera](41.902,-87.689,41.906,-87.685););out body;")
        let body = try XCTUnwrap(String(data: RouteCameraLookup.formBody(query), encoding: .utf8))
        XCTAssertTrue(body.hasPrefix("data="))
        XCTAssertFalse(body.dropFirst(5).contains(where: { "[]();=,: ".contains($0) }), "Every reserved character is encoded")
        XCTAssertEqual(String(body.dropFirst(5)).removingPercentEncoding, query)
        XCTAssertEqual(RouteCameraLookup.key(for: NavigationLine([coordinate(0), coordinate(1_000)])),
                       RouteCameraLookup.key(for: NavigationLine([coordinate(0), coordinate(400), coordinate(1_000)])),
                       "The same roads to the same place share one query")
    }

    func testRecordedOverpassAnswerGivesEachCameraWithItsDirection() throws {
        let cameras = try RouteCameraLookup.parse(recordedCameras)
        XCTAssertEqual(cameras.map(\.nodeID), [3992613695, 5076522476, 8023991516])
        XCTAssertNil(cameras[0].heading)
        XCTAssertEqual(cameras[1].heading, 165)
        XCTAssertEqual(cameras[2].heading, 345)
    }

    func testCameraLookupUsesOnlyTheUsualServersAndFallsBack() async throws {
        AlertStub.reset([.init(host: "overpass-api.de", status: 503), .init(host: "overpass.private.coffee", body: recordedCameras)])
        let session = AlertStub.session()
        defer { session.invalidateAndCancel() }
        let boxes = [RouteCameraLookup.Box(south: 41.919, west: -87.788, north: 41.951, east: -87.784)]
        let cameras = try await RouteCameraLookup.fetch(boxes, session: session)
        XCTAssertEqual(cameras.count, 3)
        let requests = AlertStub.requests
        XCTAssertEqual(requests.map(\.host), ["overpass-api.de", "overpass.private.coffee"])
        XCTAssertEqual(requests.map(\.method), ["POST", "POST"])
        XCTAssertTrue(requests.allSatisfy { $0.body.removingPercentEncoding?.contains("node[highway=speed_camera]") == true })
        XCTAssertFalse(requests.contains { $0.host.contains("mail.ru") })
    }

    // MARK: Placing alerts on the route

    func testProjectionKeepsOnlyPointsOnTheRouteInItsDirection() {
        let route = drivingRoute(north: 3_000)
        let along = RouteAlertProjection.along(coordinate(1_000, 5), direction: 0, axisOnly: false, route: route, maxOffset: 40)
        XCTAssertEqual(along ?? -1, 1_000, accuracy: 3)
        XCTAssertNil(RouteAlertProjection.along(coordinate(1_000, 5), direction: 180, axisOnly: false, route: route, maxOffset: 40),
                     "An incident on the opposite carriageway is not on this route")
        XCTAssertNil(RouteAlertProjection.along(coordinate(1_000, 100), direction: 0, axisOnly: false, route: route, maxOffset: 40))
        XCTAssertNotNil(RouteAlertProjection.along(coordinate(1_000, 5), direction: 180, axisOnly: true, route: route, maxOffset: 15),
                        "A camera direction is an axis: either way along the road counts")
        XCTAssertNil(RouteAlertProjection.along(coordinate(1_000, 5), direction: 90, axisOnly: true, route: route, maxOffset: 15))
    }

    // MARK: Traffic incidents

    func testMapboxIncidentsBecomeAlertsAndBadEntriesAreSkipped() throws {
        let incidents = try MapboxIncidentProvider.parse(mapboxAnswer, status: 200, now: now)
        XCTAssertEqual(incidents.map(\.id), ["101", "202", "707"])
        XCTAssertEqual(incidents.map(\.title), ["Crash", "Road closed", "Lane closed"])
        XCTAssertEqual(incidents.map(\.kind), [.hazard, .hazard, .roadwork])
        XCTAssertEqual(incidents[0].detail, "Crash in right lane")
        XCTAssertEqual(incidents[1].detail, "Bridge work")
        XCTAssertEqual(incidents[0].coordinate.latitude, 41.8027, accuracy: 1e-9)
        XCTAssertEqual(incidents[0].heading ?? -1, 0, accuracy: 1)
        XCTAssertEqual(incidents[2].coordinate.latitude, 41.8054, accuracy: 1e-9, "Without an index the box center is used")
        XCTAssertNil(incidents[2].heading)
    }

    func testMapboxFailuresMapToStatesAndNeverCarryTheToken() throws {
        let cases: [(Int, String, IncidentProviderFailure)] = [
            (401, #"{"message":"Not Authorized - Invalid Token"}"#, .unauthorized),
            (403, #"{"message":"Forbidden"}"#, .unauthorized),
            (422, #"{"code":"InvalidInput","message":"bad"}"#, .noRoute),
            (429, "", .rateLimited),
            (500, "", .unavailable),
            (200, #"{"code":"NoRoute","routes":[]}"#, .noRoute),
            (200, #"{"code":"ProfileNotFound"}"#, .unavailable),
            (200, "not json", .unavailable)
        ]
        for (status, body, expected) in cases {
            XCTAssertThrowsError(try MapboxIncidentProvider.parse(Data(body.utf8), status: status, now: now), "\(status) \(body)") { error in
                XCTAssertEqual(error as? IncidentProviderFailure, expected, "\(status) \(body)")
            }
        }
        XCTAssertEqual(try MapboxIncidentProvider.parse(Data(#"{"code":"Ok","routes":[{"legs":[{}]}]}"#.utf8), status: 200, now: now).count, 0)
    }

    func testMapboxRequestHasOneLegAndOnlyTheNeededParameters() throws {
        let request = try XCTUnwrap(MapboxIncidentProvider.request(from: .init(latitude: 41.8, longitude: -87.6),
                                                                   to: .init(latitude: 41.81, longitude: -87.59), token: fakeToken))
        let url = try XCTUnwrap(request.url)
        let parts = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        XCTAssertEqual(parts.host, "api.mapbox.com")
        XCTAssertEqual(parts.path, "/directions/v5/mapbox/driving-traffic/-87.60000,41.80000;-87.59000,41.81000")
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: (parts.queryItems ?? []).map { ($0.name, $0.value ?? "") }),
                       ["alternatives": "false", "geometries": "geojson", "overview": "full", "access_token": fakeToken])
    }

    func testProviderReportsARefusedTokenWithoutTheNetwork() async throws {
        AlertStub.reset([.init(host: "api.mapbox.com", status: 401, body: Data(#"{"message":"Not Authorized - Invalid Token"}"#.utf8))])
        let session = AlertStub.session()
        defer { session.invalidateAndCancel() }
        do {
            _ = try await MapboxIncidentProvider(token: fakeToken).incidents(from: coordinate(0), to: coordinate(2_000), session: session)
            XCTFail("A 401 must throw")
        } catch {
            XCTAssertEqual(error as? IncidentProviderFailure, .unauthorized)
        }
        XCTAssertEqual(AlertStub.requests.map(\.host), ["api.mapbox.com"])
    }

    // MARK: Developer token

    func testOnlyPublicTokensAreAccepted() {
        XCTAssertEqual(MapboxToken.normalized("  \(fakeToken)\n"), fakeToken)
        XCTAssertNil(MapboxToken.normalized("sk.FAKE-SECRET-TOKEN-0000000000000"))
        XCTAssertTrue(MapboxToken.rejection(for: "sk.anything").contains("secret"))
        XCTAssertNil(MapboxToken.normalized("pk.short"))
        XCTAssertNil(MapboxToken.normalized("pk.FAKE TOKEN WITH SPACES 000000"))
        XCTAssertNil(MapboxToken.normalized(""))
    }

    @MainActor
    func testTokenIsStoredOnDeviceAndTheHintFollowsIt() throws {
        let name = "RouteRoadAlertsTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let store = MemoryMapboxTokenStore()
        let live = NavigationLiveData(defaults: defaults, fixture: false, tokenStore: store)
        XCTAssertFalse(live.isMapboxTokenSet)
        XCTAssertNil(live.trafficStatus, "Drivers without Developer options get no token hint")
        live.setDeveloperOptionsEnabled(true)
        XCTAssertEqual(live.trafficStatus, "Add a Mapbox token in Settings to see crashes, closures and road work on your route.")
        XCTAssertEqual(live.setMapboxToken("sk.FAKE-SECRET-TOKEN-0000000000000"),
                       .rejected("Use a public token that starts with pk., not a secret token."))
        XCTAssertNil(store.read())
        XCTAssertEqual(live.setMapboxToken(" \(fakeToken) "), .saved)
        XCTAssertEqual(store.read(), fakeToken)
        XCTAssertTrue(live.isMapboxTokenSet)
        XCTAssertNil(live.trafficStatus)
        XCTAssertNil(live.nextRoadAlert)
        XCTAssertTrue(NavigationLiveData(defaults: defaults, fixture: false, tokenStore: store).isMapboxTokenSet, "Read back at launch")
        XCTAssertEqual(live.setMapboxToken("   "), .removed)
        XCTAssertNil(store.read())
        XCTAssertFalse(live.isMapboxTokenSet)
        XCTAssertNotNil(live.trafficStatus)
        live.setDeveloperOptionsEnabled(false)
        XCTAssertNil(live.trafficStatus)
        XCTAssertNil((defaults.persistentDomain(forName: name) ?? [:]).values.first { "\($0)".contains("pk.") },
                     "The token never lands in defaults")
    }

    @MainActor
    func testDeveloperOptionsStartOffAndPersist() throws {
        let name = "RouteRoadAlertsTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let live = NavigationLiveData(defaults: defaults, fixture: false, tokenStore: MemoryMapboxTokenStore())
        XCTAssertFalse(live.isDeveloperOptionsEnabled)
        live.setDeveloperOptionsEnabled(true)
        XCTAssertTrue(NavigationLiveData(defaults: defaults, fixture: false, tokenStore: MemoryMapboxTokenStore()).isDeveloperOptionsEnabled)
    }

    // MARK: Helpers

    private func coordinate(_ north: Double, _ east: Double = 0) -> CLLocationCoordinate2D {
        .init(latitude: 41.8 + north / 111_195, longitude: -87.6 + east / 82_898)
    }

    private func drivingRoute(north meters: Double) -> DrivingRoute {
        let coordinates = stride(from: 0.0, through: meters, by: 100).map { coordinate($0) }
        let line = NavigationLine(coordinates)
        return DrivingRoute(polyline: MKPolyline(coordinates: coordinates, count: coordinates.count), distance: line.length,
                            expectedTravelTime: line.length / 13, name: "Test route",
                            steps: [("", nil, coordinates[0], 0), ("Arrive", nil, coordinates[0], line.length)], notices: [])
    }
}

/// Answers each request with the next canned reply for its host. Never touches the network.
private final class AlertStub: URLProtocol, @unchecked Sendable {
    struct Reply {
        let host: String
        var status = 200
        var body = Data()
    }

    struct Seen {
        let host: String
        let method: String
        let body: String
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var replies: [Reply] = []
    nonisolated(unsafe) private static var seen: [Seen] = []

    static func reset(_ next: [Reply]) {
        lock.lock(); defer { lock.unlock() }
        replies = next
        seen = []
    }

    static var requests: [Seen] {
        lock.lock(); defer { lock.unlock() }
        return seen
    }

    static func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [AlertStub.self]
        return URLSession(configuration: config)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let host = request.url?.host ?? ""
        var body = request.httpBody ?? Data()
        if body.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 4_096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                body.append(buffer, count: count)
            }
            stream.close()
        }
        Self.lock.lock()
        Self.seen.append(Seen(host: host, method: request.httpMethod ?? "GET", body: String(decoding: body, as: UTF8.self)))
        let index = Self.replies.firstIndex { $0.host == host }
        let reply = index.map { Self.replies.remove(at: $0) }
        Self.lock.unlock()
        guard let reply, let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: nil) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
