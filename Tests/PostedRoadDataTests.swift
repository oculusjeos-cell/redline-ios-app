import CoreLocation
import Foundation
import XCTest
@testable import Redline

final class PostedRoadDataTests: XCTestCase {
    private let fix = CLLocationCoordinate2D(latitude: 30.001, longitude: -84)

    func testSuccessfulSparseOSMTileCanUseAlignedInventoryWithoutInventingPostedValue() {
        let data = PostedRoadData(roads: [road(1), road(-1, tags: ["maxspeed": "30 mph"], source: .floridaDOT)], cameras: [])
        let match = data.match(fix, accuracy: 4, heading: 0)
        XCTAssertEqual(match?.limit?.mph, 30)
        XCTAssertEqual(match?.limit?.source, "Florida DOT")
        XCTAssertEqual(match?.limit?.isInventoryReference, true)
        XCTAssertEqual(match?.id, 1)
        XCTAssertTrue(data.hasFloridaInventory)
        XCTAssertFalse(data.isFloridaInventory)
    }

    func testKnownOSMLimitRemainsPrimaryAndConditionalLimitIsNeverFilledByInventory() {
        let state = road(-1, tags: ["maxspeed": "30 mph"], source: .floridaDOT)
        let mapped = PostedRoadData(roads: [road(1, tags: ["maxspeed": "25 mph"]), state], cameras: [])
        XCTAssertEqual(mapped.match(fix, accuracy: 4, heading: 0)?.limit?.mph, 25)
        let conditional = PostedRoadData(roads: [road(1, tags: ["maxspeed:conditional": "20 @ (school_hours)"]), state], cameras: [])
        XCTAssertNil(conditional.match(fix, accuracy: 4, heading: 0)?.limit)
    }

    func testParallelRoadAndConflictingInventoryDoNotSupplyReference() {
        let state = road(-1, tags: ["maxspeed": "30 mph"], source: .floridaDOT)
        let parallel = PostedRoadData(roads: [road(1), road(2, longitude: -84.00004), state], cameras: [])
        XCTAssertNil(parallel.match(fix, accuracy: 4, heading: 0)?.limit)
        let conflicting = PostedRoadData(roads: [road(1), state, road(-2, tags: ["maxspeed": "40 mph"], source: .floridaDOT)], cameras: [])
        XCTAssertNil(conflicting.match(fix, accuracy: 4, heading: 0)?.limit)
        let offset = PostedRoadData(roads: [road(1), road(-1, tags: ["maxspeed": "30 mph"], source: .floridaDOT, longitude: -84.0002)], cameras: [])
        XCTAssertNil(offset.match(fix, accuracy: 4, heading: 0)?.limit)
    }

    func testStandaloneInventoryRequiresPreciseMovingFixAndDoesNotSnapMapRoadIdentity() {
        let data = PostedRoadData(roads: [road(-1, tags: ["maxspeed": "35 mph"], source: .floridaDOT)], cameras: [])
        XCTAssertEqual(data.match(fix, accuracy: 4, heading: 0)?.limit?.mph, 35)
        XCTAssertNil(data.match(fix, accuracy: 4, heading: 0)?.id)
        XCTAssertNil(data.match(fix, accuracy: 10, heading: 0))
        XCTAssertNil(data.match(fix, accuracy: 4, heading: nil))
    }

    func testInventoryDoesNotBypassMappedOneWayDirectionOrJunctionGuard() {
        let state = road(-1, tags: ["maxspeed": "30 mph"], source: .floridaDOT)
        let wrongDirection = PostedRoadData(roads: [road(1, tags: ["oneway": "-1"]), state], cameras: [])
        XCTAssertNil(wrongDirection.match(fix, accuracy: 4, heading: 0))
        let junction = CLLocationCoordinate2D(latitude: 30.00005, longitude: -84)
        let data = PostedRoadData(roads: [road(1), state], cameras: [])
        XCTAssertNil(data.match(junction, accuracy: 4, heading: 0)?.limit)
    }

    func testFloridaNoCoverageIsValidEmptyDataAndTruncatedDataIsUnavailable() throws {
        let empty = try PostedRoadData.parseFlorida(Data(#"{"features":[],"exceededTransferLimit":false}"#.utf8))
        XCTAssertTrue(empty.roads.isEmpty)
        XCTAssertNil(empty.match(fix, accuracy: 4, heading: 0))
        XCTAssertThrowsError(try PostedRoadData.parseFlorida(Data(#"{"features":[],"exceededTransferLimit":true}"#.utf8)))
    }

    func testImplicitMotorwayDirectionAndIneligibleInventoryRoadClasses() {
        let state = road(-1, tags: ["maxspeed": "30 mph"], source: .floridaDOT)
        for kind in ["service", "living_street"] {
            let data = PostedRoadData(roads: [road(1, tags: ["highway": kind]), state], cameras: [])
            XCTAssertNil(data.match(fix, accuracy: 4, heading: 0)?.limit)
            XCTAssertFalse(data.hasPotentialInventorySupplement)
        }
        let motorway = PostedRoadData(roads: [road(1, tags: ["highway": "motorway"]), state], cameras: [])
        XCTAssertNil(motorway.match(fix, accuracy: 4, heading: 180))
        let bidirectional = PostedRoadData(roads: [road(1, tags: ["highway": "motorway", "oneway": "no"]), state], cameras: [])
        XCTAssertEqual(bidirectional.match(fix, accuracy: 4, heading: 180)?.limit?.mph, 30)
    }

    func testProviderLookupSupplementsSuccessfulUntaggedOSMResponse() async throws {
        let session = URLSession(configuration: configuration())
        defer { session.invalidateAndCancel() }
        let base = try await PostedRoadData.lookupOSM(near: fix, session: session)
        let inventory = try await PostedRoadData.lookupFlorida(near: fix, session: session)
        var cache = NavigationRoadCache()
        let now = Date()
        cache.insertBase(base, near: fix, now: now)
        cache.insertInventory(inventory, near: fix, now: now, fallback: false)
        let data = try XCTUnwrap(cache.tile(near: fix, now: now, includeInventory: true)?.data)
        XCTAssertEqual(data.roads.count, 2)
        XCTAssertEqual(data.match(fix, accuracy: 4, heading: 0)?.limit?.mph, 30)
    }

    func testDisablingInventoryDoesNotIssueFDOTRequest() async throws {
        let session = URLSession(configuration: configuration())
        defer { session.invalidateAndCancel() }
        let data = try await PostedRoadData.lookupOSM(near: fix, session: session)
        XCTAssertEqual(data.roads.count, 1)
        XCTAssertFalse(data.hasFloridaInventory)
        XCTAssertNil(data.match(fix, accuracy: 4, heading: 0)?.limit)
    }

    func testBothOSMTransportFailuresStillReturnConservativeStandaloneInventory() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [UnavailableOSMProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        do {
            _ = try await PostedRoadData.lookupOSM(near: fix, session: session)
            XCTFail("Both synthetic OSM hosts should be unavailable")
        } catch { }
        let data = try await PostedRoadData.lookupFlorida(near: fix, session: session)
        XCTAssertTrue(data.isFloridaInventory)
        XCTAssertEqual(data.match(fix, accuracy: 4, heading: 0)?.limit?.mph, 30)
        XCTAssertNil(data.match(fix, accuracy: 12, heading: 0))
    }

    private func configuration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RoadProviderProtocol.self]
        return config
    }

    private func road(_ id: Int64, tags: [String: String] = [:], source: PostedRoadData.Road.Source = .openStreetMap,
                      longitude: Double = -84) -> PostedRoadData.Road {
        PostedRoadData.Road(id: id, tags: ["highway": "primary"].merging(tags) { _, value in value }, geometry: NavigationLine([
            .init(latitude: 30, longitude: longitude), .init(latitude: 30.002, longitude: longitude)
        ]), source: source)
    }
}

private class RoadProviderProtocol: URLProtocol {
    class var failOSM: Bool { false }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let osm = #"{"elements":[{"type":"way","id":1,"tags":{"highway":"primary"},"geometry":[{"lat":30,"lon":-84},{"lat":30.002,"lon":-84}]}]}"#
        let fdot = #"{"features":[{"attributes":{"FID":1,"SPEED":30,"ROAD_SIDE":"C"},"geometry":{"paths":[[[-84,30],[-84,30.002]]]}}],"exceededTransferLimit":false}"#
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: type(of: self).failOSM && url.host != "services1.arcgis.com" ? 503 : 200,
                                             httpVersion: nil, headerFields: nil) else { return }
        let body = url.host == "services1.arcgis.com" ? fdot : osm
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

private final class UnavailableOSMProtocol: RoadProviderProtocol {
    override class var failOSM: Bool { true }
}
