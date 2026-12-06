import XCTest
@testable import Redline

final class VehicleLookupTests: XCTestCase {
    func testVINCleanupAndCheckDigit() {
        XCTAssertEqual(VIN.normalized(" 1m8gdm9a-xkp042788 "), "1M8GDM9AXKP042788")
        XCTAssertTrue(VIN.isWellFormed("1M8GDM9AXKP042788"))
        XCTAssertTrue(VIN.checkDigitMatches("1M8GDM9AXKP042788"))
        XCTAssertFalse(VIN.checkDigitMatches("1M8GDM9A1KP042788"))
        XCTAssertFalse(VIN.isWellFormed("1M8GDM9AXKP04278O"))
        XCTAssertFalse(VIN.isWellFormed("1M8GDM9AXKP0427"))
    }

    func testDecodesVPICReply() throws {
        let reply = """
        {"Count":1,"Results":[{"Make":"BMW","Model":"3-Series","ModelYear":"2015","Series":"328i","Trim":"",
        "BodyClass":"Sedan/Saloon","Doors":"4","DriveType":"RWD/Rear-Wheel Drive","EngineCylinders":"4",
        "DisplacementL":"2.0","EngineHP":"240","EngineConfiguration":"In-Line","Turbo":"Yes","EngineModel":"N20",
        "FuelTypePrimary":"Gasoline","TransmissionStyle":"Automatic","TransmissionSpeeds":"8",
        "Manufacturer":"BMW MANUFACTURER CORPORATION / BMW NORTH AMERICA","PlantCity":"MUNICH","PlantCountry":"GERMANY",
        "ErrorCode":"0","ErrorText":"0 - VIN decoded clean."}]}
        """
        let specs = try XCTUnwrap(VehicleSpecs.parse(vpic: Data(reply.utf8), vin: "WBA3A5C55FK451234"))
        XCTAssertEqual(specs.make, "BMW")
        XCTAssertEqual(specs.year, 2015)
        XCTAssertEqual(specs.series, "328i")
        XCTAssertNil(specs.trim)
        XCTAssertEqual(specs.horsepower, 240)
        XCTAssertEqual(specs.cylinders, 4)
        XCTAssertEqual(specs.transmission, "8-speed Automatic")
        XCTAssertEqual(specs.plant, "Munich, Germany")
        XCTAssertEqual(specs.garageFuel, .gas)
        XCTAssertNil(specs.note)
        var car = GarageCar(name: "Daily")
        car.fill(from: specs)
        XCTAssertEqual(car.model, "3-Series 328i")
        XCTAssertEqual(car.horsepower, 240)
        XCTAssertEqual(car.name, "Daily")
    }

    func testUnknownVINIsNil() {
        let reply = #"{"Results":[{"Make":"","ModelYear":"","ErrorCode":"1","ErrorText":"bad"}]}"#
        XCTAssertNil(VehicleSpecs.parse(vpic: Data(reply.utf8), vin: "11111111111111111"))
    }

    func testParsesRecallsOncePerCampaign() {
        let reply = #"{"results":[{"NHTSACampaignNumber":"18V123000","Component":"AIR BAGS","Summary":"S","Remedy":"R"},{"NHTSACampaignNumber":"18V123000","Component":"AIR BAGS","Summary":"S"}]}"#
        let recalls = VehicleRecall.parse(Data(reply.utf8))
        XCTAssertEqual(recalls.count, 1)
        XCTAssertEqual(recalls.first?.component, "Air Bags")
    }

    @MainActor
    func testCarVINWaitsForChoiceWhenAdapterDisagrees() {
        let suite = "VINTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let garage = Garage(defaults: defaults, folder: nil)
        var car = GarageCar(name: "328i")
        car.vin = "1M8GDM9AXKP042788"
        garage.add(car)
        let adapter = UUID()
        garage.link(adapter: adapter, name: "OBDLink CX", to: car)
        garage.record(vin: "WBA3A5C55FK451234", odometerKm: nil, adapter: adapter)
        XCTAssertEqual(garage.cars[0].vin, "1M8GDM9AXKP042788")
        XCTAssertTrue(garage.cars[0].vinMismatch)
        garage.useReportedVIN(for: garage.cars[0])
        XCTAssertEqual(garage.cars[0].vin, "WBA3A5C55FK451234")
        XCTAssertFalse(garage.cars[0].vinMismatch)
        defaults.removePersistentDomain(forName: suite)
    }
}
