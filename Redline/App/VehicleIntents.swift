import AppIntents
import Foundation

enum VehicleSignalEvent: String, AppEnum {
    case bluetoothConnected, drivingFocusOn, drivingFocusOff, carPlayConnected, carPlayDisconnected

    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Vehicle signal")
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .bluetoothConnected: "Bluetooth connected",
        .drivingFocusOn: "Driving Focus turned on",
        .drivingFocusOff: "Driving Focus turned off",
        .carPlayConnected: "CarPlay connected",
        .carPlayDisconnected: "CarPlay disconnected"
    ]

    var mode: VehicleAutomationMode {
        switch self {
        case .bluetoothConnected, .drivingFocusOn, .drivingFocusOff: .bluetoothAndFocus
        case .carPlayConnected, .carPlayDisconnected: .carPlay
        }
    }

    var isConnected: Bool { self == .bluetoothConnected || self == .carPlayConnected }
}

struct RecordVehicleSignalIntent: AppIntent {
    static let title: LocalizedStringResource = "Record Redline Vehicle Signal"
    static let description = IntentDescription("Queues a vehicle signal for Redline. Pass its result to Recheck Redline Vehicle Signal after a 60-second wait.")

    @Parameter(title: "Signal") var event: VehicleSignalEvent
    @Parameter(title: "Vehicle name") var vehicleName: String

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let drive = RedlineServices.shared.drive
        drive.startServices()
        let token = drive.vehicle.record(event, name: vehicleName)
        return .result(value: token?.uuidString ?? "")
    }
}

struct RecheckVehicleSignalIntent: AppIntent {
    static let title: LocalizedStringResource = "Recheck Redline Vehicle Signal"
    static let description = IntentDescription("Checks whether the vehicle signal stayed unchanged for at least 60 seconds.")

    @Parameter(title: "Signal token") var token: String

    @MainActor
    func perform() async throws -> some IntentResult {
        if let id = UUID(uuidString: token) {
            let drive = RedlineServices.shared.drive
            drive.startServices()
            drive.vehicle.recheck(token: id)
        }
        return .result()
    }
}
