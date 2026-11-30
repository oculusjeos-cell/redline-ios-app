import CoreLocation
import XCTest
@testable import Redline

final class MapPinTests: XCTestCase {
    func testAddressLabelsCannotMoveTheCoordinateUsedForSaveOrDirections() {
        let coordinate = CLLocationCoordinate2D(latitude: 41.881881234567, longitude: -87.627931234567)
        let pin = MapPinSelection(coordinate: coordinate)
        let place = pin.savedPlace(address: "Nearby Apple street label")
        XCTAssertEqual(place.latitude, coordinate.latitude)
        XCTAssertEqual(place.longitude, coordinate.longitude)
        let directions = place.navigationPlace.mapItem.placemark.coordinate
        XCTAssertEqual(directions.latitude, coordinate.latitude, accuracy: 0.0000000001)
        XCTAssertEqual(directions.longitude, coordinate.longitude, accuracy: 0.0000000001)
        XCTAssertEqual(SavedPlace.address(of: place.navigationPlace), place.address, "A known local label must survive Save and Directions without another lookup")
        XCTAssertEqual(pin.savedPlace(address: nil).name, "Dropped pin")
    }
    @MainActor
    func testPinLabelCacheIsBoundedAndDoesNotTrapOnInvalidCoordinates() {
        let names = MapPinNames()
        let first = MapPinSelection(coordinate: .init(latitude: 0, longitude: 0))
        names.remember("First", for: first)
        for index in 1...100 {
            let pin = MapPinSelection(coordinate: .init(latitude: Double(index) / 100_000, longitude: 0))
            names.remember("Label \(index)", for: pin)
        }
        XCTAssertNil(names.name(first))
        let invalid = MapPinSelection(coordinate: .init(latitude: .nan, longitude: 0))
        XCTAssertNil(names.name(invalid))
        names.remember("Invalid", for: invalid)
        XCTAssertNil(names.name(invalid))
    }
}
