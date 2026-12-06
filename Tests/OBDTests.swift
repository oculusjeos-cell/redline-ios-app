import XCTest
@testable import Redline

final class OBDParserTests: XCTestCase {
    func testSpeedAndRPM() {
        XCTAssertEqual(OBDParser.parse("410D3C\r\r>", for: .speed), .speed(kph: 60))
        XCTAssertEqual(OBDParser.parse("41 0C 1A F8", for: .rpm), .rpm(1726))
        XCTAssertEqual(OBDParser.parse("SEARCHING...\r410D00", for: .speed), .speed(kph: 0))
    }

    func testOtherPIDs() {
        XCTAssertEqual(OBDParser.parse("41057B", for: .coolant), .coolant(celsius: 83))
        XCTAssertEqual(OBDParser.parse("412FFF", for: .fuel), .fuelLevel(percent: 100))
        XCTAssertEqual(OBDParser.parse("41A600001388", for: .odometer), .odometer(km: 500))
    }

    func testNoDataIsNil() {
        XCTAssertNil(OBDParser.parse("NO DATA", for: .speed))
        XCTAssertNil(OBDParser.parse("UNABLE TO CONNECT", for: .rpm))
        XCTAssertNil(OBDParser.parse("410C1A", for: .rpm))
        XCTAssertNil(OBDParser.parse("", for: .speed))
    }

    func testMultiFrameVIN() {
        let reply = "014\r0:490201574241\r1:33413543353546\r2:4B343531323334\r\r>"
        XCTAssertEqual(OBDParser.vin(from: reply), "WBA3A5C55FK451234")
        XCTAssertNil(OBDParser.vin(from: "NO DATA"))
    }

    func testSnapshotIdling() {
        var snapshot = OBDSnapshot()
        snapshot.apply(.rpm(750), at: Date())
        snapshot.apply(.speed(kph: 0), at: Date())
        XCTAssertTrue(snapshot.idling)
        snapshot.apply(.speed(kph: 20), at: Date())
        XCTAssertFalse(snapshot.idling)
    }

    func testTripCountsIdleFromCarData() {
        var trip = TripAccumulator(startedAt: Date())
        var idle = OBDSnapshot()
        idle.apply(.rpm(800), at: Date())
        idle.apply(.speed(kph: 0), at: Date())
        trip.recordCar(idle, over: 5)
        trip.recordCar(idle, over: 5)
        var moving = idle
        moving.apply(.rpm(2400), at: Date())
        moving.apply(.speed(kph: 50), at: Date())
        trip.recordCar(moving, over: 5)
        XCTAssertEqual(trip.summary.idleDuration, 10)
        XCTAssertEqual(trip.summary.maximumRPM, 2400)
        XCTAssertEqual(trip.summary.carData, true)
    }
}

@MainActor
final class GarageTests: XCTestCase {
    private func makeGarage() -> Garage {
        let suite = "GarageTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return Garage(defaults: defaults, folder: FileManager.default.temporaryDirectory.appendingPathComponent(suite))
    }

    private func trip(_ vehicle: String?) -> TripSummary {
        var summary = TripSummary(id: UUID(), startedAt: Date(), endedAt: Date())
        summary.vehicleName = vehicle
        return summary
    }

    func testOneCarTakesEveryTrip() {
        let garage = makeGarage()
        garage.adoptLearnedCar("BMW")
        let trips = [trip("BMW"), trip(nil), trip("Rental")]
        XCTAssertEqual(garage.trips(for: garage.cars[0], in: trips).count, 3)
    }

    func testDefaultCarTakesUnclaimedTrips() {
        let garage = makeGarage()
        garage.add(GarageCar(name: "328i", connection: "BMW"))
        garage.add(GarageCar(name: "Truck", connection: "Ford"))
        let trips = [trip("BMW"), trip(nil), trip("Ford"), trip("Rental")]
        XCTAssertEqual(garage.trips(for: garage.cars[0], in: trips).count, 3)
        XCTAssertEqual(garage.trips(for: garage.cars[1], in: trips).count, 1)
    }

    func testAdapterLinksToOneCarAndRecordsVIN() {
        let garage = makeGarage()
        garage.add(GarageCar(name: "328i"))
        garage.add(GarageCar(name: "Truck"))
        let adapter = UUID()
        garage.link(adapter: adapter, name: "OBDLink CX", to: garage.cars[1])
        garage.link(adapter: adapter, name: "OBDLink CX", to: garage.cars[0])
        XCTAssertEqual(garage.cars[0].adapterID, adapter)
        XCTAssertNil(garage.cars[1].adapterID)
        garage.record(vin: "WBA3A5C55FK451234", odometerKm: 120_500, adapter: adapter)
        XCTAssertEqual(garage.cars[0].vin, "WBA3A5C55FK451234")
        XCTAssertEqual(garage.cars[0].odometerKm, 120_500)
    }
}
