import Foundation
import XCTest
@testable import Redline

final class TripPlacesTests: XCTestCase {
    private let epoch = Date(timeIntervalSinceReferenceDate: 400_000)

    /// The simulator fixture: six trips to "Navy Pier, Chicago" whose ends spread over about 540 m.
    func testOneAddressAcrossALargeVenueIsOnePlaceKeyedByItsFirstTrip() {
        let trips = (0..<6).map { trip(daysAgo: Double($0), address: "Navy Pier, Chicago") }
        let ends = Dictionary(uniqueKeysWithValues: trips.enumerated().map { ($1.id, end(east: Double($0) * 108)) })
        let groups = TripPlaceGroup.groups(trips, ends: ends)
        XCTAssertEqual(groups.count, 1)
        let pier = groups[0]
        XCTAssertEqual(pier.id, "place:\(trips[5].id.uuidString)", "The oldest trip founds the place")
        XCTAssertEqual(pier.name, "Navy Pier")
        XCTAssertEqual(pier.detail, "Chicago")
        XCTAssertEqual(pier.symbol, "mappin")
        XCTAssertEqual(pier.trips.map(\.id), trips.map(\.id), "Newest first")
        XCTAssertEqual(pier.count, 6)
        XCTAssertEqual(pier.latest, trips[0].startedAt)
    }

    func testSavedPlacesNeighboursAndNamesDecideThePlace() {
        let home = SavedPlace(kind: .home, name: "Home", address: "1 Elm St, Springfield", latitude: 41.0 + 9_000 / 111_195, longitude: -87.7)
        let atHome = trip(daysAgo: 1, address: "3 Elm St, Springfield")
        let nextDoor = trip(daysAgo: 2, address: "120 Oak Ave, Springfield")
        let besideIt = trip(daysAgo: 3, address: "124 Oak Ave, Springfield")
        let cafe = trip(daysAgo: 4, address: "200 Main St, Springfield", place: "Corner Cafe")
        let bakery = trip(daysAgo: 5, address: "202 Main St, Springfield", place: "Bakery")
        let otherCafe = trip(daysAgo: 6, address: "9 Lake Rd, Shelbyville", place: "corner café")
        let lost = trip(daysAgo: 7, address: nil)
        let unmapped = trip(daysAgo: 8, address: "5 Pine St, Springfield")
        let ends: [UUID: TripEnd] = [
            atHome.id: end(north: 9_000 + 60), nextDoor.id: end(), besideIt.id: end(east: 40),
            cafe.id: end(north: 500), bakery.id: end(north: 520), otherCafe.id: end(north: 5_000)
        ]
        let groups = TripPlaceGroup.groups([atHome, nextDoor, besideIt, cafe, bakery, otherCafe, lost, unmapped], ends: ends, saved: [home])
        XCTAssertEqual(groups.map(\.name), ["Home", "120 Oak Ave", "Corner Cafe", "Bakery", "corner café", "Unnamed destination", "5 Pine St"])
        XCTAssertEqual(groups[0].id, "saved:\(home.id.uuidString)")
        XCTAssertEqual(groups[0].symbol, "house.fill")
        XCTAssertEqual(groups[0].detail, "1 Elm St, Springfield")
        XCTAssertEqual(groups[1].trips.map(\.id), [nextDoor.id, besideIt.id], "Neighbouring house numbers are one place")
        XCTAssertEqual(groups[2].detail, "200 Main St, Springfield")
        XCTAssertEqual(groups[5].id, "unnamed")
        XCTAssertEqual(groups[6].id, "name:5 pine st")
    }

    func testAPlaceKnowsWhereItIsAndIsFoundNearACoordinate() {
        let home = SavedPlace(kind: .home, name: "Home", address: "1 Elm St, Springfield", latitude: 41.0 + 3_000 / 111_195, longitude: -87.7)
        let atHome = trip(daysAgo: 1, address: "3 Elm St, Springfield")
        let cafe = trip(daysAgo: 2, address: "200 Main St, Springfield", place: "Corner Cafe")
        let lost = trip(daysAgo: 3, address: "5 Pine St, Springfield")
        let ends: [UUID: TripEnd] = [atHome.id: end(north: 3_040), cafe.id: end(north: 500)]
        let groups = TripPlaceGroup.groups([atHome, cafe, lost], ends: ends, saved: [home])
        let byName = Dictionary(uniqueKeysWithValues: groups.map { ($0.name, $0) })
        XCTAssertEqual(byName["Home"]?.anchor, TripEnd(latitude: home.latitude, longitude: home.longitude), "A saved place is where it was saved")
        XCTAssertEqual(byName["Corner Cafe"]?.anchor, end(north: 500), "Otherwise the founding trip's end")
        XCTAssertNil(byName["5 Pine St"]?.anchor, "No end fix, no anchor")
        let near = end(north: 560)
        XCTAssertEqual(TripPlaceGroup.group(near: near.latitude, longitude: near.longitude, in: groups)?.name, "Corner Cafe")
        let far = end(north: 1_500)
        XCTAssertNil(TripPlaceGroup.group(near: far.latitude, longitude: far.longitude, in: groups), "Farther than 150 m is no place")
        XCTAssertNil(TripPlaceGroup.group(near: 91, longitude: 0, in: groups))
    }

    @MainActor
    func testTripEndsReadsTheLastFixOfEachSavedTrip() async throws {
        let store = TripStore(inMemory: true)
        var trip = TripAccumulator(startedAt: epoch)
        let points = [0.0, 1, 2].map { step in
            TripPoint(timestamp: epoch.addingTimeInterval(step * 5), latitude: 41.88 + step / 1_000, longitude: -87.62,
                      speedMPS: 10, altitude: 0, horizontalAccuracy: 5, heading: 0, verticalAccuracy: 4,
                      accelerationMPS2: nil, isSegmentStart: step == 0)
        }
        for point in points { trip.append(point) }
        trip.finish(at: epoch.addingTimeInterval(10), interrupted: false)
        try store.saveRecording(trip, newPoints: points, automatic: true, finished: true)
        let ends = try await store.tripEnds()
        let last = try XCTUnwrap(ends[trip.summary.id])
        XCTAssertEqual(ends.count, 1)
        XCTAssertEqual(last.latitude, 41.882, accuracy: 1e-9)
        XCTAssertEqual(last.longitude, -87.62, accuracy: 1e-9)
        try store.delete(trip.summary.id)
        let afterDelete = try await store.tripEnds()
        XCTAssertTrue(afterDelete.isEmpty)
    }

    private func trip(daysAgo: Double, address: String?, place: String? = nil) -> TripSummary {
        let start = epoch.addingTimeInterval(-daysAgo * 86_400)
        var summary = TripSummary(id: UUID(), startedAt: start, endedAt: start.addingTimeInterval(600))
        summary.endAddress = address
        summary.endPlaceName = place
        return summary
    }

    private func end(north: Double = 0, east: Double = 0) -> TripEnd {
        TripEnd(latitude: 41.0 + north / 111_195, longitude: -87.7 + east / (111_195 * cos(41.0 * .pi / 180)))
    }
}
