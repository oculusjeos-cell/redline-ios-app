import CoreLocation
import Foundation
import XCTest
@testable import Redline

final class NavigationRoadCacheTests: XCTestCase {
    private let center = CLLocationCoordinate2D(latitude: 30, longitude: -84)

    func testChangingServerClearsMappedDataWithoutEvictingIndependentInventory() {
        var cache = NavigationRoadCache()
        let now = Date(timeIntervalSince1970: 1_000)
        cache.insertBase(PostedRoadData(roads: [], cameras: []), near: center, now: now)
        cache.insertInventory(PostedRoadData(roads: [stateRoad()], cameras: []), near: center, now: now, fallback: false)
        cache.removeBase()
        XCTAssertNil(cache.base(near: center, now: now))
        XCTAssertNotNil(cache.inventory(near: center, now: now))
    }

    func testSpeedTogglePreservesMappedCamerasAndReenableCanSeeMissingSupplement() {
        var cache = NavigationRoadCache()
        let now = Date(timeIntervalSince1970: 1_000)
        let camera = PostedRoadData.Camera(nodeID: 7, coordinate: center, heading: 0)
        cache.insertBase(PostedRoadData(roads: [], cameras: [camera]), near: center, now: now)
        cache.insertInventory(PostedRoadData(roads: [stateRoad()], cameras: []), near: center, now: now, fallback: false)
        let off = cache.tile(near: center, now: now, includeInventory: false)
        XCTAssertEqual(off?.data.cameras.map(\.nodeID), [7])
        XCTAssertEqual(off?.data.roads.count, 0)
        let on = cache.tile(near: center, now: now, includeInventory: true)
        XCTAssertEqual(on?.data.cameras.map(\.nodeID), [7])
        XCTAssertEqual(on?.data.roads.count, 1)
        XCTAssertNotNil(cache.base(near: center, now: now.addingTimeInterval(150)))
    }

    func testShortFallbackExpiryDoesNotExpireOrRedownloadMappedData() {
        var cache = NavigationRoadCache()
        let now = Date(timeIntervalSince1970: 1_000)
        cache.insertInventory(PostedRoadData(roads: [stateRoad()], cameras: []), near: center, now: now, fallback: true)
        cache.insertBase(PostedRoadData(roads: [], cameras: []), near: center, now: now.addingTimeInterval(20))
        let later = now.addingTimeInterval(121)
        XCTAssertNil(cache.inventory(near: center, now: later))
        XCTAssertNotNil(cache.base(near: center, now: later), "Only the supplement needs to refresh")
        XCTAssertNotNil(cache.tile(near: center, now: later, includeInventory: false))
    }

    func testHealthyAndNoCoverageInventoryUseLongIndependentLifetime() {
        var cache = NavigationRoadCache()
        let now = Date(timeIntervalSince1970: 1_000)
        cache.insertBase(PostedRoadData(roads: [], cameras: []), near: center, now: now)
        cache.insertInventory(PostedRoadData(roads: [], cameras: []), near: center, now: now, fallback: false)
        XCTAssertNotNil(cache.inventory(near: center, now: now.addingTimeInterval(121)), "Known no coverage should not be retried every two minutes")
        XCTAssertNotNil(cache.base(near: center, now: now.addingTimeInterval(1_199)))
        XCTAssertNil(cache.inventory(near: center, now: now.addingTimeInterval(1_201)))
        XCTAssertNil(cache.base(near: center, now: now.addingTimeInterval(1_201)))
    }

    private func stateRoad() -> PostedRoadData.Road {
        PostedRoadData.Road(id: -1, tags: ["maxspeed": "30 mph"], geometry: NavigationLine([
            center, .init(latitude: 30.002, longitude: -84)
        ]), source: .floridaDOT)
    }
}
