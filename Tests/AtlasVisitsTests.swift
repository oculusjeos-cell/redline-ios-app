import XCTest
@testable import Redline

final class AtlasVisitsTests: XCTestCase {
    private let epoch = Date(timeIntervalSince1970: 1_700_000_000)

    func testShoppingStopAcrossTripsAndSegmentsIsOneVisit() throws {
        let trips = [trip(stops: [stop(0, 240)]), trip(stops: [stop(300, 540), stop(600, 840)])]
        // The previous endpoint/unique-trip calculation calls this two trips to the same place.
        XCTAssertEqual(Set(trips.map(\.summary.id)).count, 2)
        let result = try AtlasVisits.build(trips)
        XCTAssertEqual(result.places.count, 1)
        XCTAssertEqual(result.places.first?.visits, 1)
    }

    func testIndependentReturnNeedsRecordedExcursion() throws {
        let atShop = [stop(0, 240), stop(900, 1140)]
        let drive = trip(stops: atShop, points: [point(240), point(500, north: 240), point(900)])
        XCTAssertEqual(try AtlasVisits.build([drive]).places.first?.visits, 2)
        let unknownGap = trip(stops: atShop, points: [point(240), point(900)])
        XCTAssertEqual(try AtlasVisits.build([unknownGap]).places.first?.visits, 1)
    }

    func testSlowIntersectionAndEndpointsNeverBecomeVisits() throws {
        let crossing = [trip(stops: [stop(0, 45)]), trip(stops: [stop(600, 680)]), trip(stops: [])]
        XCTAssertTrue(try AtlasVisits.build(crossing).places.isEmpty)
    }

    func testShortSegmentsDoNotAccumulateDwellAcrossGapsOrTrips() throws {
        let trips = [trip(stops: [stop(0, 100), stop(120, 220)]), trip(stops: [stop(240, 340)])]
        XCTAssertTrue(try AtlasVisits.build(trips).places.isEmpty)
    }

    func testNearbyDistinctPlacesAndSavedNamesStaySeparate() throws {
        let a = trip(stops: [stop(0, 240)], points: [point(0), point(240)], name: "North shop")
        let b = trip(stops: [stop(600, 840, north: 25)], points: [point(600, north: 25), point(840, north: 25)], name: "South shop")
        let result = try AtlasVisits.build([a, b])
        XCTAssertEqual(Set(result.places.compactMap(\.address)), ["North shop", "South shop"])
        XCTAssertEqual(result.places.count, 2)
        let unnamed = trip(stops: [stop(900, 1140, north: 60)])
        XCTAssertEqual(try AtlasVisits.build([a, unnamed]).places.count, 2)
    }

    func testInaccurateDriftDoesNotProveDeparture() throws {
        let stops = [stop(0, 240), stop(900, 1140)]
        let drift = point(500, north: 220, accuracy: 90)
        XCTAssertEqual(try AtlasVisits.build([trip(stops: stops, points: [drift])]).places.first?.visits, 1)
    }

    func testMalformedStopsAreCountedAndInputTripsUnchanged() throws {
        let invalid = TripStop(startedAt: epoch, endedAt: epoch.addingTimeInterval(300), latitude: .nan, longitude: 0)
        let valid = trip(stops: [stop(0, 240)])
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let before = try encoder.encode(valid)
        let bad = trip(stops: [invalid])
        let result = try AtlasVisits.build([valid, bad])
        XCTAssertEqual(result.rejectedStops, 1)
        XCTAssertEqual(result.places.count, 1)
        XCTAssertEqual(try encoder.encode(valid), before)
    }

    func testSuppressionAndLocalNameSurviveReloadWithoutChangingTrips() throws {
        let trips = [trip(stops: [stop(0, 240)])]
        let place = try XCTUnwrap(AtlasVisits.build(trips).places.first)
        var preferences = AtlasPreferences(data: nil)
        preferences.update(place, name: "My shop", hidden: true)
        var restored = AtlasPreferences(data: preferences.data)
        XCTAssertEqual(restored.entry(for: place)?.name, "My shop")
        XCTAssertEqual(restored.entry(for: place)?.hidden, true)
        // Preferences use a tight spatial anchor, not a freshly generated display UUID.
        let newID = AtlasVisits.Place(id: UUID(), latitude: place.latitude, longitude: place.longitude,
                                     address: nil, visits: 1, lastSeen: epoch)
        XCTAssertEqual(restored.entry(for: newID)?.hidden, true)
        let neighbor = AtlasVisits.Place(id: UUID(), latitude: place.latitude + 60 / 111_195,
                                        longitude: place.longitude, address: nil, visits: 1, lastSeen: epoch)
        XCTAssertNil(restored.entry(for: neighbor))
        restored.restoreHidden()
        XCTAssertEqual(restored.entry(for: place)?.hidden, false)
        XCTAssertEqual(restored.entry(for: place)?.name, "My shop")
        XCTAssertEqual(try AtlasVisits.build(trips).places.first?.visits, 1)
        XCTAssertTrue(AtlasPreferences(data: Data("old-invalid-data".utf8)).entries.isEmpty)
    }

    func testHidingOneNamedPlaceDoesNotHideItsNextDoorNeighbor() {
        let a = AtlasVisits.Place(id: UUID(), latitude: 41.88, longitude: -87.63, address: "Shop A", visits: 1, lastSeen: epoch)
        let b = AtlasVisits.Place(id: UUID(), latitude: 41.88 + 15 / 111_195, longitude: -87.63, address: "Shop B", visits: 1, lastSeen: epoch)
        var saved = AtlasPreferences(data: nil)
        saved.update(a, name: "My shop", hidden: true)
        XCTAssertEqual(saved.entry(for: a)?.hidden, true)
        XCTAssertNil(saved.entry(for: b))
    }

    func testEndpointOnlyLegacyTripRemainsAValidRouteWithoutInventedVisits() throws {
        let old = trip(stops: [], points: [point(0), point(120, north: 100)])
        let result = try AtlasVisits.build([old])
        XCTAssertEqual(result.routes.first?.count, 2)
        XCTAssertTrue(result.places.isEmpty)
        XCTAssertNil(AtlasVisits.cleanName("  \n"))
        XCTAssertEqual(AtlasVisits.cleanName("  Saved address  "), "Saved address")
    }

    func testCancelledAggregationDoesNotPublishAPartialSnapshot() async {
        let trips = [trip(stops: [stop(0, 240)])]
        let task = Task {
            while !Task.isCancelled { await Task.yield() }
            return try AtlasVisits.build(trips)
        }
        task.cancel()
        do { _ = try await task.value; XCTFail("Cancelled aggregation returned data") }
        catch { XCTAssertTrue(error is CancellationError) }
    }

    func testLargeSnapshotAggregationPerformance() throws {
        let trips = (0..<500).map { index in
            trip(stops: [stop(Double(index) * 1200, Double(index) * 1200 + 240, north: Double(index % 40) * 80)],
                 points: (0..<20).map { sample in point(Double(index) * 1200 + 500 + Double(sample), north: 4000) })
        }
        let snapshot = try AtlasVisits.build(trips)
        XCTAssertEqual(snapshot.places.count, 40)
        XCTAssertEqual(snapshot.places.reduce(0) { $0 + $1.visits }, 500)
        measure { XCTAssertEqual(try? AtlasVisits.build(trips).routes.count, 500) }
    }

    private func stop(_ start: Double, _ end: Double, north: Double = 0) -> TripStop {
        TripStop(startedAt: epoch.addingTimeInterval(start), endedAt: epoch.addingTimeInterval(end),
                 latitude: 41.88 + north / 111_195, longitude: -87.63)
    }
    private func point(_ time: Double, north: Double = 0, accuracy: Double = 5) -> TripPoint {
        TripPoint(timestamp: epoch.addingTimeInterval(time), latitude: 41.88 + north / 111_195,
                  longitude: -87.63, speedMPS: 0, altitude: 0, horizontalAccuracy: accuracy,
                  heading: nil, verticalAccuracy: nil, accelerationMPS2: nil, isSegmentStart: false)
    }
    private func trip(stops: [TripStop], points: [TripPoint]? = nil, name: String? = nil) -> TripDetail {
        let samples = points ?? [point(0), point(1200)]
        let start = min(stops.map(\.startedAt).min() ?? epoch, samples.map(\.timestamp).min() ?? epoch)
        let end = max(stops.map(\.endedAt).max() ?? epoch, samples.map(\.timestamp).max() ?? epoch)
        var summary = TripSummary(id: UUID(), startedAt: start, endedAt: end)
        summary.startAddress = name; summary.endAddress = name
        return TripDetail(summary: summary, points: samples, stops: stops, events: [])
    }
}
