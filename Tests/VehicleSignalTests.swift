import Foundation
import XCTest
@testable import Redline

final class VehicleSignalTests: XCTestCase {
    private let origin = Date(timeIntervalSinceReferenceDate: 100_000)

    func testConnectionNeedsSixtySecondsAndDuplicatesDoNotRestartWait() throws {
        var signal = VehicleSignal()
        let first = try XCTUnwrap(signal.receive(connected: true, at: origin))
        XCTAssertEqual(signal.receive(connected: true, at: origin + 29)?.id, first.id)
        XCTAssertNil(signal.takeReady(at: origin + 59, token: first.id))
        XCTAssertEqual(signal.takeReady(at: origin + 60, token: first.id), first)
        XCTAssertNil(signal.takeReady(at: origin + 61, token: first.id))
    }

    func testOppositeSignalsCancelBothPendingActions() throws {
        var signal = VehicleSignal()
        let start = try XCTUnwrap(signal.receive(connected: true, at: origin))
        let stop = try XCTUnwrap(signal.receive(connected: false, at: origin + 59))
        XCTAssertNil(signal.takeReady(at: origin + 60, token: start.id))
        let reconnect = try XCTUnwrap(signal.receive(connected: true, at: origin + 100))
        XCTAssertNil(signal.takeReady(at: origin + 119, token: stop.id))
        XCTAssertNil(signal.takeReady(at: origin + 159, token: reconnect.id))
        XCTAssertEqual(signal.takeReady(at: origin + 160, token: reconnect.id), reconnect)
        let finalStop = try XCTUnwrap(signal.receive(connected: false, at: origin + 170))
        XCTAssertNil(signal.takeReady(at: origin + 229, token: finalStop.id))
        XCTAssertEqual(signal.takeReady(at: origin + 230, token: finalStop.id), finalStop)
    }

    func testPendingSignalAndVehicleOwnershipSurviveEncoding() throws {
        var state = VehicleAutomationState(mode: .carPlay, name: "Road Test Car")
        let pending = try XCTUnwrap(state.signal.receive(connected: false, at: origin))
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        var restored = try decoder.decode(VehicleAutomationState.self, from: encoder.encode(state))
        XCTAssertTrue(restored.matches(name: " Road Test Car "))
        XCTAssertFalse(restored.matches(name: "Another car"))
        XCTAssertEqual(restored.signal.takeReady(at: origin + 600, token: pending.id), pending)

        let trip = TripAccumulator(startedAt: origin, vehicleMode: .carPlay)
        let tripData = try encoder.encode(trip)
        XCTAssertEqual(try decoder.decode(TripAccumulator.self, from: tripData).vehicleMode, .carPlay)
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: tripData) as? [String: Any])
        legacy.removeValue(forKey: "vehicleMode")
        let legacyData = try JSONSerialization.data(withJSONObject: legacy)
        XCTAssertNil(try decoder.decode(TripAccumulator.self, from: legacyData).vehicleMode)
    }

    func testStaleConnectDoesNotCreateAStartAndManualUseConsumesStart() throws {
        var signal = VehicleSignal()
        let first = try XCTUnwrap(signal.receive(connected: true, at: origin))
        XCTAssertNil(signal.takeReady(at: origin + 181, token: first.id))
        XCTAssertNil(signal.pending)
        signal.receive(connected: false, at: origin + 200)
        signal.receive(connected: true, at: origin + 210)
        signal.cancelStart()
        XCTAssertNil(signal.receive(connected: true, at: origin + 260))
        XCTAssertNil(signal.takeReady(at: origin + 270))
        XCTAssertNil(signal.receive(connected: false, at: origin + 209))
    }

    @MainActor
    func testWrongModeOrNameIsIgnoredAndLateReconnectFinishesAnElapsedStop() throws {
        let vehicle = VehicleAutomation(defaults: .standard, fixture: true)
        vehicle.setMode(.bluetoothAndFocus)
        vehicle.setName("Road Test Car")
        XCTAssertNil(vehicle.record(.carPlayConnected, name: "Road Test Car", at: origin))
        XCTAssertNil(vehicle.record(.bluetoothConnected, name: "Another car", at: origin))
        XCTAssertNil(vehicle.pending)

        var confirmed: [VehicleTransition] = []
        vehicle.onConfirmed = { confirmed.append($0) }
        let stop = try XCTUnwrap(vehicle.record(.drivingFocusOff, name: "Road Test Car", at: origin))
        let restart = try XCTUnwrap(vehicle.record(.bluetoothConnected, name: "Road Test Car", at: origin + 61))
        XCTAssertEqual(confirmed.map(\.id), [stop])
        XCTAssertEqual(vehicle.pending?.id, restart)
    }

    @MainActor
    func testElapsedStopSurvivesUnavailableArchiveAndReconnect() throws {
        let vehicle = VehicleAutomation(defaults: .standard, fixture: true)
        vehicle.setMode(.carPlay)
        vehicle.setName("Road Test Car")
        vehicle.archiveIsReady = { false }
        var confirmed: [VehicleTransition] = []
        vehicle.onConfirmed = { confirmed.append($0) }
        let stop = try XCTUnwrap(vehicle.record(.carPlayDisconnected, name: "Road Test Car", at: origin))
        let restart = try XCTUnwrap(vehicle.record(.carPlayConnected, name: "Road Test Car", at: origin + 61))
        XCTAssertTrue(confirmed.isEmpty)
        XCTAssertEqual(vehicle.state.signal.deferredStop?.id, stop)
        XCTAssertEqual(vehicle.pending?.id, restart)
        vehicle.archiveIsReady = { true }
        vehicle.recheck(token: stop)
        XCTAssertEqual(confirmed.map(\.id), [stop])
        XCTAssertNil(vehicle.state.signal.deferredStop)
    }

    @MainActor
    func testFocusOnCancelsStopWithoutAuthorizingAStart() throws {
        let vehicle = VehicleAutomation(defaults: .standard, fixture: true)
        vehicle.setMode(.bluetoothAndFocus)
        vehicle.setName("Road Test Car")
        let stop = try XCTUnwrap(vehicle.record(.drivingFocusOff, name: "Road Test Car", at: origin))
        XCTAssertNil(vehicle.record(.drivingFocusOn, name: "Road Test Car", at: origin + 59))
        XCTAssertNil(vehicle.pending)
        vehicle.onConfirmed = { _ in XCTFail("An invalidated Focus stop cannot be confirmed.") }
        vehicle.recheck(token: stop)
        XCTAssertNotNil(vehicle.record(.bluetoothConnected, name: "Road Test Car", at: origin + 61))
        XCTAssertEqual(vehicle.pending?.connected, true)
    }
}
