import CoreLocation
import MapKit
import XCTest
@testable import Redline

/// Place names from fixture map items: no network.
final class PlaceNamingTests: XCTestCase {
    private let origin = CLLocationCoordinate2D(latitude: 41.8800, longitude: -87.6300)

    func testDisplayPrefersTheNameThenTheFirstAddressLine() {
        XCTAssertEqual(PlaceName.display(name: "Corner Cafe", address: "200 Main St, Springfield", fallback: "Place"), "Corner Cafe")
        XCTAssertEqual(PlaceName.display(name: "  ", address: " 12 Oak Ave , Springfield", fallback: "Place"), "12 Oak Ave")
        XCTAssertEqual(PlaceName.display(name: nil, address: nil, fallback: "Dropped pin"), "Dropped pin")
        XCTAssertEqual(PlaceName.display(name: nil, address: ", ,", fallback: "Dropped pin"), "Dropped pin")
    }

    func testCategoriesReadAsWords() {
        XCTAssertEqual(PlaceName.category(.gasStation), "Gas Station")
        XCTAssertEqual(PlaceName.category(.restaurant), "Restaurant")
        XCTAssertEqual(PlaceName.category(.evCharger), "EV Charger")
        XCTAssertEqual(PlaceName.category(.atm), "ATM")
        XCTAssertNil(PlaceName.category(nil))
        XCTAssertEqual(NavigationPlace(item("Gas Plus", north: 0, category: .gasStation)).categoryName, "Gas Station")
        XCTAssertNil(NavigationPlace(item("A house", north: 0)).categoryName)
    }

    func testTheNearestNamedPlaceWinsUnlessAPreferredNameIsThere() {
        let items = [item("Bank B", north: 45, category: .bank), item("Cafe A", north: 20, category: .cafe),
                     item("Far C", north: 90), item("", north: 5), item("200 Main St", north: 2)]
        XCTAssertEqual(PlaceNaming.choose(items, near: origin, address: "200 Main St, Springfield")?.name, "Cafe A",
                       "An unnamed item and one that repeats the street address are not place names")
        XCTAssertEqual(PlaceNaming.choose(items, near: origin, preferred: "bank b")?.name, "Bank B")
        XCTAssertEqual(PlaceNaming.choose(items, near: origin, address: "200 Main St", preferred: "Far C")?.name, "Cafe A",
                       "A preferred name beyond 60 m is a different place")
        XCTAssertNil(PlaceNaming.choose([item("Far C", north: 90)], near: origin), "A house has no named place beside it")
        XCTAssertNil(PlaceNaming.choose(items, near: CLLocationCoordinate2D(latitude: 91, longitude: 0)))
    }

    func testClustersShareAbout50Meters() {
        XCTAssertEqual(PlaceNaming.Cluster(origin), PlaceNaming.Cluster(offset(north: 8)))
        XCTAssertNotEqual(PlaceNaming.Cluster(origin), PlaceNaming.Cluster(offset(north: 120)))
    }

    @MainActor
    func testTheNamerCachesEachClusterAndRetriesFailures() async {
        let search = FixtureSearch()
        search.answer = [item("Cafe A", north: 20, category: .cafe)]
        let namer = PlaceNamer(search: search)
        let first = await namer.name(near: origin)
        let second = await namer.name(near: offset(north: 8))
        XCTAssertEqual(first, "Cafe A")
        XCTAssertEqual(second, "Cafe A")
        XCTAssertEqual(search.calls, 1, "One request per cluster")

        // An unregistered spot is remembered as one, so it is not asked again.
        search.answer = [item("Far away", north: 900)]
        let houseNow = await namer.name(near: offset(north: 2_000))
        let houseAgain = await namer.name(near: offset(north: 2_005))
        XCTAssertNil(houseNow)
        XCTAssertNil(houseAgain)
        XCTAssertEqual(search.calls, 2)

        // A failed request is not cached: the next screen may be online.
        search.failing = true
        let offline = await namer.name(near: offset(north: 4_000))
        XCTAssertNil(offline)
        search.failing = false
        search.answer = [item("Diner D", north: 4_010)]
        let online = await namer.place(near: offset(north: 4_000))
        XCTAssertEqual(online?.name, "Diner D")
        XCTAssertEqual(search.calls, 4)
        XCTAssertEqual(namer.requests, 4)
    }

    @MainActor
    func testTheCacheStaysBounded() async {
        let search = FixtureSearch()
        let namer = PlaceNamer(search: search)
        for step in 0...PlaceNamer.cacheLimit { _ = await namer.name(near: offset(north: Double(step) * 200)) }
        XCTAssertEqual(search.calls, PlaceNamer.cacheLimit + 1)
        _ = await namer.name(near: offset(north: Double(PlaceNamer.cacheLimit) * 200))
        XCTAssertEqual(search.calls, PlaceNamer.cacheLimit + 1, "The newest cluster is still cached")
        _ = await namer.name(near: origin)
        XCTAssertEqual(search.calls, PlaceNamer.cacheLimit + 2, "The oldest cluster was dropped")
    }

    @MainActor
    func testFixtureDetailsCarryPhoneAndWebsite() {
        let place = NavigationFixture.details(name: nil, latitude: 41.8829, longitude: -87.6236)
        XCTAssertEqual(place.title, "Millennium Park")
        XCTAssertEqual(place.categoryName, "Park")
        XCTAssertNotNil(place.mapItem.phoneNumber)
        XCTAssertNotNil(place.mapItem.url)
    }

    // MARK: Helpers

    private func offset(north: Double) -> CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: origin.latitude + north / 111_195, longitude: origin.longitude)
    }

    private func item(_ name: String, north: Double, category: MKPointOfInterestCategory? = nil) -> MKMapItem {
        let item = MKMapItem(placemark: MKPlacemark(coordinate: offset(north: north)))
        item.name = name
        item.pointOfInterestCategory = category
        return item
    }
}

@MainActor
private final class FixtureSearch: PlaceSearching {
    var answer: [MKMapItem] = []
    var failing = false
    private(set) var calls = 0

    func pointsOfInterest(near coordinate: CLLocationCoordinate2D, radius: CLLocationDistance) async throws -> [MKMapItem] {
        calls += 1
        if failing { throw URLError(.notConnectedToInternet) }
        return answer
    }
}
