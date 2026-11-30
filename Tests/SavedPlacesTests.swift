import XCTest
@testable import Redline

final class SavedPlacesTests: XCTestCase {
    @MainActor
    func testPresetsFamilyEditingAndDeletionPersistWithoutTrips() throws {
        let suite = "RedlineSavedPlacesTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let saved = SavedPlaces(defaults: defaults)
        let home = value("Home", kind: .home)
        try saved.save(home)
        var newHome = value("New home", kind: .home, latitude: 0.01)
        try saved.save(newHome)
        try saved.save(value("Mum", kind: .family))
        try saved.save(value("Brother", kind: .family, latitude: 0.02))
        newHome.name = "My home"
        try saved.save(newHome)
        let restored = SavedPlaces(defaults: defaults)
        XCTAssertEqual(restored.places.filter { $0.kind == .home }.count, 1)
        XCTAssertEqual(restored.places.filter { $0.kind == .family }.count, 2)
        XCTAssertEqual(restored.places.first(where: { $0.id == newHome.id })?.name, "My home")
        XCTAssertEqual(restored.places.first(where: { $0.kind == .family })?.latitude, 0)
        restored.remove(newHome.id)
        XCTAssertFalse(SavedPlaces(defaults: defaults).places.contains { $0.id == newHome.id })
    }

    @MainActor
    func testMalformedRecordDoesNotDiscardValidSavedPlaces() throws {
        let suite = "RedlineSavedPlacesTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let valid = try JSONSerialization.jsonObject(with: JSONEncoder().encode(value("Zero coordinate")))
        defaults.set(try JSONSerialization.data(withJSONObject: ["places": [valid, ["name": "broken"]], "recents": []]), forKey: SavedPlaces.key)
        let saved = SavedPlaces(defaults: defaults)
        XCTAssertEqual(saved.places.count, 1)
        XCTAssertEqual(saved.places.first?.latitude, 0)
        XCTAssertEqual(saved.rejectedRecords, 1)
    }

    @MainActor
    func testRecentsAreBoundedDistinctResolvedChoicesAndLocalMatchingIsHonest() throws {
        let suite = "RedlineSavedPlacesTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let saved = SavedPlaces(defaults: defaults)
        for index in 0..<60 { saved.remember(value("Place \(index)", latitude: Double(index) / 1000)) }
        saved.remember(value("Place 59", latitude: 0.059))
        XCTAssertEqual(saved.recents.count, 40)
        XCTAssertEqual(saved.recents.first?.name, "Place 59")
        XCTAssertTrue(value("Café North", address: "120 Main Street").matches("cafe main"))
        XCTAssertFalse(value("Café North").matches("southern shop"))
        XCTAssertFalse(value("Café North").matches(""))
    }

    func testHUDMatrixAndNeedleUseRealInputIncludingStoppedAndDeceleration() {
        for hidden in [false, true] {
            for active in [false, true] {
                for connected in [false, true] {
                    XCTAssertEqual(MapHUDPolicy.showsSaved(activeGuidance: active, hidden: hidden), !active && !hidden)
                    XCTAssertEqual(MapHUDPolicy.showsSpeed(activeGuidance: active, connected: connected, hidden: hidden), !hidden && (active || connected))
                }
            }
        }
        // Paused active guidance uses active=true; preview and arrived use active=false.
        XCTAssertEqual(MapHUDPolicy.needleDegrees(mph: 0), 180)
        XCTAssertEqual(MapHUDPolicy.needleDegrees(mph: 30), 225)
        XCTAssertEqual(MapHUDPolicy.needleDegrees(mph: 60), 270)
        XCTAssertEqual(MapHUDPolicy.needleDegrees(mph: 15), 202.5)
        XCTAssertEqual(MapHUDPolicy.needleDegrees(mph: -2), 180)
        XCTAssertEqual(MapHUDPolicy.needleDegrees(mph: .nan), 180)
        XCTAssertEqual(MapHUDPolicy.needleDegrees(mph: 200), 360)
        XCTAssertEqual(MapHUDPolicy.speedMPH(0), 0)
        XCTAssertNil(MapHUDPolicy.speedMPH(nil))
        XCTAssertNil(MapHUDPolicy.speedMPH(-1))
        XCTAssertNil(MapHUDPolicy.speedMPH(.nan))
        XCTAssertEqual(MapHUDPolicy.speedMPH(10) ?? -1, 22.3693629, accuracy: 0.0001)
    }

    @MainActor
    func testVisitedEndpointReadIsNewestBoundedAndDoesNotRewriteTrips() async throws {
        let store = TripStore(inMemory: true)
        let epoch = Date(timeIntervalSinceReferenceDate: 1000)
        var identifiers: [UUID] = []
        for index in 0..<3 {
            let start = epoch.addingTimeInterval(Double(index) * 100)
            var state = TripAccumulator(startedAt: start)
            let points = [point(start, latitude: Double(index)), point(start.addingTimeInterval(30), latitude: Double(index) + 0.001)]
            for point in points { state.append(point) }
            state.finish(at: start.addingTimeInterval(30), interrupted: false)
            try store.saveRecording(state, newPoints: points, automatic: false, finished: true)
            try store.cacheAddresses(state.summary.id, start: "Start \(index)", end: "End \(index)")
            identifiers.append(state.summary.id)
        }
        let before = try store.loadTrip(identifiers[2]).points.map(\.id)
        let values = try await store.recentMapEndpoints(limit: 1)
        XCTAssertEqual(Set(values.map(\.name)), ["Start 2", "End 2"])
        XCTAssertEqual(values.count, 2)
        XCTAssertEqual(try store.loadTrip(identifiers[2]).points.map(\.id), before)
        XCTAssertEqual(store.trips.count, 3)
        let empty = try await store.recentMapEndpoints(limit: 0)
        XCTAssertTrue(empty.isEmpty)
    }

    private func value(_ name: String, kind: SavedPlace.Kind = .favorite, latitude: Double = 0, address: String = "") -> SavedPlace {
        SavedPlace(kind: kind, name: name, address: address, latitude: latitude, longitude: 0)
    }
    private func point(_ date: Date, latitude: Double) -> TripPoint {
        TripPoint(timestamp: date, latitude: latitude, longitude: 0, speedMPS: 5, altitude: 0,
                  horizontalAccuracy: 5, heading: 0, verticalAccuracy: nil, accelerationMPS2: nil, isSegmentStart: false)
    }
}
