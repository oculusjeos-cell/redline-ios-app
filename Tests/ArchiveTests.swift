import Foundation
import XCTest
@testable import Redline

final class ArchiveTests: XCTestCase {
    @MainActor
    func testOnDiskCheckpointAndBackupRoundTrip() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("Trips.store")
        let start = Date(timeIntervalSinceReferenceDate: 100_000)
        var trip = TripAccumulator(startedAt: start)
        let point = TripPoint(timestamp: start, latitude: 0, longitude: 0, speedMPS: 0, altitude: 0,
                              horizontalAccuracy: 5, heading: 0, verticalAccuracy: 0, accelerationMPS2: nil, isSegmentStart: true)
        trip.append(point)
        do {
            let store = TripStore(url: url)
            try store.saveRecording(trip, newPoints: [point], automatic: true)
            XCTAssertEqual(store.trips.count, 0)
        }
        let reopened = TripStore(url: url)
        let pending = try XCTUnwrap(reopened.pendingRecordings().first)
        XCTAssertEqual(pending.state.last?.id, point.id)
        XCTAssertTrue(pending.automatic)
        trip.finish(at: start, interrupted: true)
        try reopened.saveRecording(trip, newPoints: [], automatic: true, finished: true)
        try reopened.rename(trip.summary.id, to: "Zero & <West>")
        let backup = try await reopened.makeBackup()
        let restored = TripStore(inMemory: true)
        XCTAssertEqual(try restored.restoreBackup(from: backup), 1)
        XCTAssertEqual(try restored.restoreBackup(from: backup), 0)
        let result = try restored.loadTrip(trip.summary.id)
        XCTAssertEqual(result.summary.name, "Zero & <West>")
        XCTAssertEqual(result.points.first?.verticalAccuracy, 0)
        XCTAssertEqual(result.points.first?.latitude, 0)
        XCTAssertTrue(result.summary.interrupted)
        let broken = folder.appendingPathComponent("bad.redlinebackup")
        var bytes = try Data(contentsOf: backup)
        bytes.removeLast()
        try bytes.write(to: broken)
        let empty = TripStore(inMemory: true)
        XCTAssertThrowsError(try empty.restoreBackup(from: broken))
        XCTAssertTrue(empty.trips.isEmpty)
        let gpx = try String(contentsOf: restored.exportTrip(trip.summary.id, format: .gpx), encoding: .utf8)
        XCTAssertTrue(gpx.contains("Zero &amp; &lt;West&gt;"))
        XCTAssertTrue(gpx.contains("<ele>0.00000000</ele>"))
        let csv = try String(contentsOf: restored.exportTrip(trip.summary.id, format: .csv), encoding: .utf8)
        XCTAssertTrue(csv.contains("speed_mph"))
        let json = try Data(contentsOf: restored.exportTrip(trip.summary.id, format: .json))
        XCTAssertNotNil(try JSONSerialization.jsonObject(with: json) as? [String: Any])
        try restored.delete(trip.summary.id)
        XCTAssertThrowsError(try restored.loadTrip(trip.summary.id))
        XCTAssertTrue(restored.trips.isEmpty)
    }

    @MainActor
    func testPartialBackupRollsBackAndAtlasKeepsEndpoints() async throws {
        let source = TripStore(inMemory: true)
        let start = Date(timeIntervalSinceReferenceDate: 100_000)
        for index in 0..<2 {
            let time = start.addingTimeInterval(Double(index) * 100)
            var trip = TripAccumulator(startedAt: time)
            let point = TripPoint(timestamp: time, latitude: Double(index), longitude: 0, speedMPS: 0, altitude: 0,
                                  horizontalAccuracy: 4, heading: nil, verticalAccuracy: nil, accelerationMPS2: nil, isSegmentStart: true)
            trip.append(point)
            trip.finish(at: time, interrupted: false)
            try source.saveRecording(trip, newPoints: [point], automatic: false, finished: true)
        }
        let atlas = try await source.mapData()
        XCTAssertEqual(atlas.count, 2)
        XCTAssertEqual(atlas.flatMap(\.points).map(\.latitude).sorted(), [0, 1])
        let backup = try await source.makeBackup()
        var bytes = try Data(contentsOf: backup)
        bytes.removeLast()
        let broken = try TripFiles.outputURL(filename: "truncated.redlinebackup")
        try bytes.write(to: broken)
        let target = TripStore(inMemory: true)
        XCTAssertThrowsError(try target.restoreBackup(from: broken))
        XCTAssertTrue(target.trips.isEmpty)
        XCTAssertEqual(try target.restoreBackup(from: backup), 2)
        XCTAssertEqual(try target.restoreBackup(from: backup), 0)
    }

    @MainActor
    func testTodayIncludesOnlyThePartAfterMidnight() throws {
        let store = TripStore(inMemory: true)
        let now = Date()
        let midnight = Calendar.current.startOfDay(for: now)
        let start = midnight.addingTimeInterval(-10)
        let locations = [start, midnight.addingTimeInterval(10)]
        let points = locations.enumerated().map { index, time in
            TripPoint(timestamp: time, latitude: 41 + Double(index) * 0.001, longitude: -87, speedMPS: 5,
                      altitude: 0, horizontalAccuracy: 4, heading: nil, verticalAccuracy: nil,
                      accelerationMPS2: nil, isSegmentStart: index == 0)
        }
        var trip = TripAccumulator(startedAt: start)
        for point in points { trip.append(point) }
        trip.finish(at: locations[1], interrupted: false)
        try store.saveRecording(trip, newPoints: points, automatic: false, finished: true)
        let today = store.today(at: now, active: nil)
        XCTAssertEqual(today.duration, 10, accuracy: 0.01)
        XCTAssertEqual(today.distanceMeters, trip.summary.distanceMeters / 2, accuracy: 0.01)
        XCTAssertEqual(store.today(at: now, active: nil).distanceMeters, today.distanceMeters)
    }
}
