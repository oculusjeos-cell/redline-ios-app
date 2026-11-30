import CoreLocation
import SwiftUI

struct VehicleRecordingSettings: View {
    @Environment(DriveController.self) private var drive
    @Environment(\.openURL) private var openURL
    @Environment(\.cockpit) private var palette
    @State private var name = ""
    @FocusState private var editingName: Bool

    private var vehicle: VehicleAutomation { drive.vehicle }
    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var locationReady: Bool { drive.isPrecise && drive.authorization == .authorizedAlways }

    var body: some View {
        Form {
            Section {
                statusCard
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            }

            Section {
                Picker("Signal source", selection: Binding(get: { vehicle.mode }, set: drive.setVehicleMode)) {
                    ForEach(VehicleAutomationMode.allCases) { mode in Text(mode.title).tag(mode) }
                }
                .accessibilityIdentifier("settings.vehicle.mode")
                .disabled(drive.isRecording)
            } footer: {
                Text("Redline waits 60 seconds after a connection signal or a disconnect signal. A signal in the other direction cancels the wait. A vehicle signal can only end a trip it started.")
            }
            .listRowBackground(palette.surface)

            if vehicle.mode != .off {
                Section {
                    TextField("Vehicle name", text: $name)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($editingName)
                        .submitLabel(.done)
                        .onSubmit(saveName)
                        .accessibilityIdentifier("settings.vehicle.name")
                    Button("Save vehicle name", action: saveName)
                        .disabled(trimmedName == vehicle.name)
                        .accessibilityIdentifier("settings.vehicle.saveName")
                    if vehicle.mode == .bluetoothAudio {
                        ForEach(vehicle.audioNames, id: \.self) { audioName in
                            Button("Use \(audioName)") { drive.setVehicleName(audioName) }
                        }
                    }
                } header: {
                    Text("Vehicle name")
                } footer: {
                    Text(vehicle.mode == .bluetoothAudio
                         ? "Use the name shown for the active Bluetooth audio route."
                         : "Enter the same name in both Redline actions in Shortcuts. The name is stored on this iPhone.")
                }
                .disabled(drive.isRecording)
                .listRowBackground(palette.surface)

                Section {
                    ForEach(Array(steps.enumerated()), id: \.offset) { item in
                        InstrumentStep(item.offset + 1, title: item.element.title, detail: item.element.detail)
                    }
                } header: {
                    Text(vehicle.mode == .bluetoothAudio ? "Set up" : "Set up in Shortcuts")
                }
                .listRowBackground(palette.surface)

                Section {
                    LabeledContent("Always and Precise", value: locationReady ? "On" : "Needed")
                    if drive.authorization == .notDetermined {
                        Button("Allow location access", action: drive.requestLocationAccess)
                    } else if drive.authorization == .authorizedWhenInUse {
                        Button("Allow background location", action: drive.requestAlwaysAccess)
                    }
                    if !locationReady, let url = URL(string: UIApplication.openSettingsURLString) {
                        Button("Open iPhone Settings") { openURL(url) }
                    }
                } header: {
                    Text("Location")
                } footer: {
                    Text("Vehicle recording needs Always and Precise Location.")
                }
                .listRowBackground(palette.surface)

                Section("Good to know") {
                    ForEach(notes, id: \.self) { note in
                        Text(note)
                            .font(.footnote)
                            .foregroundStyle(palette.inkSoft)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .listRowBackground(palette.surface)
            }
        }
        .scrollContentBackground(.hidden)
        .background(palette.backdrop)
        // Ink actions here. Red stays with recording.
        .tint(palette.ink)
        .navigationTitle("Vehicle recording")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: vehicle.name, initial: true) { _, updated in name = updated }
    }

    private var statusCard: some View {
        InstrumentSurface(.face) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    StatusBeacon(active: drive.isRecording && drive.isVehicleTrip)
                    Text("Status")
                        .font(CockpitType.label)
                        .foregroundStyle(palette.inkSoft)
                    Spacer(minLength: 8)
                    if vehicle.mode != .off { InstrumentTag(vehicle.mode.title) }
                }
                Text(status)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
                if vehicle.mode != .off, !vehicle.name.isEmpty {
                    Text(vehicle.name)
                        .font(.subheadline)
                        .foregroundStyle(palette.inkSoft)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine)
        }
    }

    private var status: String {
        if vehicle.mode == .off { return "Off" }
        if drive.isRecording && !drive.isVehicleTrip { return drive.isAutomaticTrip ? "Motion trip active" : "Manual trip active" }
        if vehicle.name.isEmpty { return "Enter a vehicle name" }
        if !drive.isPrecise || drive.authorization != .authorizedAlways { return "Needs Always and Precise Location" }
        if let pending = vehicle.pending { return pending.connected ? "Checking connection" : "Checking disconnect" }
        return drive.isRecording ? "Recording" : "Waiting for signal"
    }

    // MARK: Setup

    private struct Step {
        let title: String
        let detail: String
    }

    /// The setup for the chosen source, one action per step.
    private var steps: [Step] {
        switch vehicle.mode {
        case .off:
            return []
        case .bluetoothAudio:
            return [
                Step(title: "Pick the audio route",
                     detail: "Connect to your car, then use the name shown above for the active Bluetooth audio route."),
                Step(title: "Keep Redline open",
                     detail: "Keep Redline open for the first 60 seconds with your car as the active audio route.")
            ]
        case .bluetoothAndFocus:
            return [
                Step(title: "Turn on Driving Focus with the car",
                     detail: "Set Driving Focus to When Connected to Car Bluetooth."),
                Step(title: "Create two automations",
                     detail: "In Shortcuts, create a Bluetooth automation for your car and a Driving Focus automation for When Turning Off. Choose Run Immediately when offered."),
                recordStep("Bluetooth connected", "Driving Focus turned off"),
                recheckStep,
                Step(title: "Let a reconnect cancel the stop",
                     detail: "Add a Driving Focus automation for When Turning On with only Record Redline Vehicle Signal. Select Driving Focus turned on and the same name. This can cancel a pending stop."),
                firstRunStep
            ]
        case .carPlay:
            return [
                Step(title: "Create two automations",
                     detail: "In Shortcuts, create CarPlay automations for Connects and Disconnects. Set both to Run Immediately."),
                recordStep("CarPlay connected", "CarPlay disconnected"),
                recheckStep,
                firstRunStep
            ]
        }
    }

    private func recordStep(_ connect: String, _ disconnect: String) -> Step {
        Step(title: "Record the signal",
             detail: "In each automation, add Record Redline Vehicle Signal. Use \(connect) for the connection and \(disconnect) for the stop. Enter the vehicle name above.")
    }

    private var recheckStep: Step {
        Step(title: "Wait, then recheck",
             detail: "Add Wait for 60 seconds. Then add Recheck Redline Vehicle Signal and use the first action’s result as its signal token.")
    }

    private var firstRunStep: Step {
        Step(title: "Open Redline once",
             detail: "Open Redline once after setup. Keep manual recording available for the first test.")
    }

    /// Limits of the chosen source that setup cannot remove.
    private var notes: [String] {
        let delay = "iOS may delay an automation or location updates while the phone is locked."
        switch vehicle.mode {
        case .off:
            return []
        case .bluetoothAudio:
            return [
                "Redline can react to removal of that route while it is running.",
                "iOS does not expose the car’s full Bluetooth connection state or launch Redline for audio route changes."
            ]
        case .bluetoothAndFocus:
            return [
                "Driving Focus turning off is the stop signal. Changing Focus manually or using another car can affect it.",
                delay
            ]
        case .carPlay:
            return [
                "This mode requires a working CarPlay connection.",
                "These events apply to any CarPlay connection. The vehicle name matches the automation settings in Redline.",
                delay
            ]
        }
    }

    private func saveName() {
        drive.setVehicleName(trimmedName)
        editingName = false
    }
}
