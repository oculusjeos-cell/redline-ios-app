import XCTest
@testable import Redline

final class EndpointNameTests: XCTestCase {
    func testOnlySinglePreciselyAssociatedPrimaryPlaceNameIsAccepted() {
        let point = sample()
        XCTAssertEqual(EndpointName.associated(areas: ["Test Museum"], street: "Main Street", address: "100 Main Street, City", point: point, latitude: 0, longitude: 0), "Test Museum")
        XCTAssertNil(EndpointName.associated(areas: ["Test Museum", "Other attraction"], street: "Main Street", address: "100 Main Street", point: point, latitude: 0, longitude: 0))
        XCTAssertNil(EndpointName.associated(areas: ["Test Museum"], street: "Main Street", address: "100 Main Street", point: point, latitude: 0.001, longitude: 0))
        XCTAssertNil(EndpointName.associated(areas: ["Main Street"], street: "Main Street", address: "100 Main Street", point: point, latitude: 0, longitude: 0))
        XCTAssertNil(EndpointName.associated(areas: ["100 Main Street"], street: "Main Street", address: "100 Main Street, City", point: point, latitude: 0, longitude: 0))
        XCTAssertNil(EndpointName.associated(areas: [], street: "Main Street", address: "100 Main Street", point: point, latitude: 0, longitude: 0))
        XCTAssertNil(EndpointName.associated(areas: ["Test Museum"], street: "Main Street", address: "100 Main Street", point: sample(accuracy: 40), latitude: 0, longitude: 0))
    }

    @MainActor
    func testNamesCacheBackupJSONAndLegacyRestorePreserveIdentityAndPoints() async throws {
        let store = TripStore(inMemory: true)
        let (id, points) = try seed(store)
        let named = try store.cacheAddresses(id, start: "100 Main Street, City", end: "200 End Street, City", startName: "Test Museum", endName: "Test Library")
        XCTAssertEqual(named.startPlaceName, "Test Museum")
        XCTAssertEqual(try store.cacheAddresses(id, start: nil, end: nil).endPlaceName, "Test Library")
        let backup = try await store.makeBackup()
        defer { try? FileManager.default.removeItem(at: backup); try? FileManager.default.removeItem(at: backup.deletingLastPathComponent()) }
        let restored = TripStore(inMemory: true)
        XCTAssertEqual(try restored.restoreBackup(from: backup), 1)
        let detail = try restored.loadTrip(id)
        XCTAssertEqual(detail.summary.startPlaceName, "Test Museum")
        XCTAssertEqual(detail.summary.endPlaceName, "Test Library")
        XCTAssertEqual(detail.points.map(\.id), points.map(\.id))
        let exported = try restored.exportTrip(id, format: .json)
        defer { try? FileManager.default.removeItem(at: exported); try? FileManager.default.removeItem(at: exported.deletingLastPathComponent()) }
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: exported)) as? [String: Any])
        XCTAssertEqual((json["summary"] as? [String: Any])?["startPlaceName"] as? String, "Test Museum")

        var lines = try String(contentsOf: backup, encoding: .utf8).split(separator: "\n").map(String.init)
        var record = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(lines[2].utf8)) as? [String: Any])
        var summary = try XCTUnwrap(record["summary"] as? [String: Any])
        summary.removeValue(forKey: "startPlaceName"); summary.removeValue(forKey: "endPlaceName")
        record["summary"] = summary
        lines[2] = String(decoding: try JSONSerialization.data(withJSONObject: record), as: UTF8.self)
        let legacy = try TripFiles.outputURL(filename: "legacy-names.redlinebackup")
        defer { try? FileManager.default.removeItem(at: legacy); try? FileManager.default.removeItem(at: legacy.deletingLastPathComponent()) }
        try (lines.joined(separator: "\n") + "\n").write(to: legacy, atomically: true, encoding: .utf8)
        let legacyStore = TripStore(inMemory: true)
        XCTAssertEqual(try legacyStore.restoreBackup(from: legacy), 1)
        let old = try legacyStore.loadTrip(id)
        XCTAssertNil(old.summary.startPlaceName)
        XCTAssertNil(old.summary.endPlaceName)
        XCTAssertEqual(old.points.map(\.id), points.map(\.id))
        XCTAssertNil(try store.cacheAddresses(id, start: "A different address", end: nil).startPlaceName,
                     "Changing an address retained a stale business name")
    }

    @MainActor
    func testOverlongImportedNameIsRejectedWithoutImportingTrip() async throws {
        let store = TripStore(inMemory: true)
        _ = try seed(store)
        let backup = try await store.makeBackup()
        defer { try? FileManager.default.removeItem(at: backup); try? FileManager.default.removeItem(at: backup.deletingLastPathComponent()) }
        var lines = try String(contentsOf: backup, encoding: .utf8).split(separator: "\n").map(String.init)
        var record = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(lines[2].utf8)) as? [String: Any])
        var summary = try XCTUnwrap(record["summary"] as? [String: Any])
        summary["startPlaceName"] = String(repeating: "x", count: 201)
        record["summary"] = summary
        lines[2] = String(decoding: try JSONSerialization.data(withJSONObject: record), as: UTF8.self)
        try (lines.joined(separator: "\n") + "\n").write(to: backup, atomically: true, encoding: .utf8)
        let target = TripStore(inMemory: true)
        XCTAssertThrowsError(try target.restoreBackup(from: backup))
        XCTAssertTrue(target.trips.isEmpty)
    }

    private func sample(accuracy: Double = 5, time: Double = 0, latitude: Double = 0) -> TripPoint {
        TripPoint(timestamp: Date(timeIntervalSinceReferenceDate: 1000 + time), latitude: latitude, longitude: 0,
                  speedMPS: 5, altitude: 0, horizontalAccuracy: accuracy, heading: 0,
                  verticalAccuracy: nil, accelerationMPS2: nil, isSegmentStart: time == 0)
    }
    @MainActor private func seed(_ store: TripStore) throws -> (UUID, [TripPoint]) {
        let points = [sample(), sample(time: 30, latitude: 0.001)]
        var trip = TripAccumulator(startedAt: points[0].timestamp)
        for point in points { trip.append(point) }
        trip.finish(at: points[1].timestamp, interrupted: false)
        try store.saveRecording(trip, newPoints: points, automatic: false, finished: true)
        return (trip.summary.id, points)
    }
}
