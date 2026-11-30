import Foundation
import XCTest
@testable import Redline

final class CarRouteTests: XCTestCase {
    private let origin = Date(timeIntervalSinceReferenceDate: 500_000)
    private let car = AudioPort(kind: .bluetooth, name: "Road Test Car")
    private let airPods = AudioPort(kind: .bluetooth, name: "Sam's AirPods Pro")
    private let carPlay = AudioPort(kind: .carPlay, name: "CarPlay")
    private let speaker = AudioPort(kind: .other, name: "Speaker")

    /// A car's Bluetooth was already connected when Redline looked, with nothing set up.
    @MainActor
    func testACarAlreadyOnTheRouteCountsAtOnceAndOnlyItsDeviceLossDisconnects() {
        let vehicle = CarConnection(defaults: .standard, fixture: true)
        var connected = 0
        var lost: [String] = []
        vehicle.onConnected = { connected += 1 }
        vehicle.onDisconnected = { name, _ in lost.append(name) }
        vehicle.routeChanged(to: [car], from: nil, deviceUnavailable: false, at: origin)
        XCTAssertEqual(vehicle.connectedName, "Road Test Car")
        XCTAssertEqual(connected, 1)
        XCTAssertNil(vehicle.name, "Connected is not learned until a drive keeps it")
        // Headphones taking over the output hide the car without disconnecting it.
        vehicle.routeChanged(to: [airPods], from: [car], deviceUnavailable: false, at: origin + 5)
        XCTAssertNil(vehicle.connectedName)
        XCTAssertTrue(lost.isEmpty)
        vehicle.routeChanged(to: [car], from: [airPods], deviceUnavailable: false, at: origin + 10)
        vehicle.routeChanged(to: [speaker], from: [car], deviceUnavailable: true, at: origin + 20)
        XCTAssertEqual(lost, ["Road Test Car"])
        XCTAssertEqual(connected, 2)
    }

    func testRouteSnapshotsPickTheCarNotPersonalAudio() {
        XCTAssertNil(CarRoute.car(in: [airPods], known: nil))
        XCTAssertNil(CarRoute.car(in: [speaker], known: nil))
        XCTAssertNil(CarRoute.car(in: [AudioPort(kind: .bluetooth, name: "  ")], known: nil))
        XCTAssertEqual(CarRoute.car(in: [airPods, car], known: nil), "Road Test Car")
        XCTAssertEqual(CarRoute.car(in: [carPlay], known: nil), "CarPlay")
        XCTAssertEqual(CarRoute.car(in: [carPlay, car], known: nil), "Road Test Car", "The car's own name beats the generic CarPlay")
        XCTAssertEqual(CarRoute.car(in: [AudioPort(kind: .bluetooth, name: "JBL Flip"), car], known: "road test car"), "Road Test Car")
        XCTAssertEqual(CarRoute.names(in: [car, speaker, carPlay, car]), ["CarPlay", "Road Test Car"])
    }

    func testOnlyACarPresentForMostOfADriveIsLearned() {
        var sighting = CarSighting()
        sighting.observe("Road Test Car", at: origin)
        sighting.observe(nil, at: origin + 500)
        sighting.observe("Road Test Car", at: origin + 520)
        XCTAssertEqual(sighting.car(from: origin, to: origin + 900), "Road Test Car")

        var passing = CarSighting()
        passing.observe(nil, at: origin)
        passing.observe("JBL Flip", at: origin + 300)
        passing.observe(nil, at: origin + 400)
        XCTAssertNil(passing.car(from: origin, to: origin + 900), "A speaker passed at a stop")

        var short = CarSighting()
        short.observe("Road Test Car", at: origin)
        XCTAssertNil(short.car(from: origin, to: origin + 90), "Under two minutes")

        var ordered = CarSighting()
        ordered.observe("Road Test Car", at: origin + 100)
        ordered.observe(nil, at: origin + 50)
        XCTAssertEqual(ordered.current, "Road Test Car", "An older reading never replaces a newer one")
    }

    /// What older builds left on the phone: the typed vehicle name and mode, a parked-car record, a pending trip.
    @MainActor
    func testOlderSavedStateStillLoadsAndCannotPauseRecording() throws {
        let suite = "RedlineCarRouteTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(false, forKey: "automaticDriveDetection")
        defaults.set(Data(#"{"mode":"bluetoothAudio","name":" Road Test Car ","signal":{"connected":true}}"#.utf8), forKey: CarConnection.legacyKey)
        XCTAssertEqual(CarConnection.storedName(in: defaults), "Road Test Car")
        defaults.set("", forKey: CarConnection.nameKey)
        XCTAssertNil(CarConnection.storedName(in: defaults), "A forgotten car stays forgotten")

        let parked = #"{"pending":{"transition":{"id":"\#(UUID().uuidString)","connected":false,"observedAt":700000000}}}"#
        defaults.set(Data(parked.utf8), forKey: ParkedCarStore.key)
        let store = ParkedCarStore(defaults: defaults)
        XCTAssertNotNil(store.pending)
        XCTAssertNil(store.status)

        var trip = try JSONSerialization.jsonObject(with: JSONEncoder().encode(TripAccumulator(startedAt: origin))) as? [String: Any] ?? [:]
        trip["vehicleMode"] = "carPlay"
        let restored = try JSONDecoder().decode(TripAccumulator.self, from: JSONSerialization.data(withJSONObject: trip))
        XCTAssertEqual(restored.summary.startedAt, origin)
        XCTAssertNil(restored.summary.vehicleName)
    }
}
