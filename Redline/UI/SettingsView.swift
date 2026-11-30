import CoreLocation
import CoreMotion
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    private static let backupType = UTType(exportedAs: "com.redline.telemetry.backup", conformingTo: .data)

    @Environment(DriveController.self) private var drive
    @Environment(TripStore.self) private var store
    @Environment(\.openURL) private var openURL
    @Environment(\.cockpit) private var palette
    @Environment(\.dynamicTypeSize) private var typeSize
    @AppStorage("map.style") private var style: RouteMapStyle = .standard
    @AppStorage("map.pitch") private var pitched = false
    @State private var export: ShareFile?
    @State private var exportingBackup = false
    @State private var pickingBackup = false
    @State private var restoreURL: URL?
    @State private var notice: Notice?

    var body: some View {
        Form {
            Section {
                readiness
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            }

            Section {
                Toggle("Automatic trip detection", isOn: Binding(
                    get: { drive.automaticEnabled },
                    set: { drive.setAutomaticEnabled($0) }
                ))
                .accessibilityIdentifier("settings.automatic")
                .disabled(drive.vehicle.enabled)
                NavigationLink {
                    VehicleRecordingSettings()
                } label: {
                    LabeledContent("Vehicle recording", value: drive.vehicle.mode.title)
                }
                .accessibilityIdentifier("settings.vehicle")
            } header: {
                Text("Recording")
            } footer: {
                Text(automaticStatus)
            }
            .listRowBackground(palette.surface)

            Section {
                if drive.authorization == .notDetermined {
                    Button(action: drive.requestLocationAccess) {
                        rowLabel("Allow location access", symbol: "location")
                    }
                }
                if drive.authorization == .authorizedWhenInUse {
                    Button(action: drive.requestAlwaysAccess) {
                        rowLabel("Allow background location", symbol: "location.fill")
                    }
                }
                if drive.motionAuthorization == .notDetermined && CMMotionActivityManager.isActivityAvailable() {
                    Button(action: drive.requestMotionAccess) {
                        rowLabel("Allow Motion & Fitness", symbol: "figure.walk.motion")
                    }
                }
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    Button {
                        openURL(url)
                    } label: {
                        rowLabel("Open iPhone Settings", symbol: "arrow.up.right.square")
                    }
                }
            } header: {
                Text("Permissions")
            } footer: {
                Text("Location choices and Precise Location are changed in iPhone Settings.")
            }
            .listRowBackground(palette.surface)

            Section {
                Picker("Default map style", selection: $style) {
                    ForEach(RouteMapStyle.allCases) { Text($0.rawValue).tag($0) }
                }
                Toggle("3D maps", isOn: $pitched)
            } header: {
                Text("Trip and Atlas maps")
            } footer: {
                Text("Used by route replays and the Atlas. Choose the Map tab's style with its Layers button. Apple Maps traffic is always enabled.")
            }
            .listRowBackground(palette.surface)

            Section {
                Button {
                    Task { await createBackup() }
                } label: {
                    if exportingBackup {
                        ProgressView("Preparing backup")
                    } else {
                        rowLabel("Export backup", symbol: "square.and.arrow.up")
                    }
                }
                .disabled(exportingBackup)
                .accessibilityIdentifier("settings.backup")
                Button { pickingBackup = true } label: { rowLabel("Restore backup", symbol: "square.and.arrow.down") }
                    .accessibilityIdentifier("settings.restore")
            } header: {
                Text("Backup and restore")
            } footer: {
                Text("A backup contains your complete trip history, including routes and any saved addresses. Keep it somewhere private.")
            }
            .listRowBackground(palette.surface)

            Section("Privacy") {
                Text("Trip history is stored on this device. Redline has no account, ads or analytics. Maps and address lookups use Apple services. Exports and backups contain location data and go to the destinations you choose.")
                    .font(.footnote)
                    .foregroundStyle(palette.inkSoft)
            }
            .listRowBackground(palette.surface)
        }
        .scrollContentBackground(.hidden)
        .background(palette.backdrop)
        .navigationTitle("Settings")
        .sheet(item: $export) { file in ShareSheet(url: file.url) }
        .fileImporter(isPresented: $pickingBackup, allowedContentTypes: [Self.backupType]) { result in
            switch result {
            case .success(let url): restoreURL = url
            case .failure(let error): notice = .init(title: "Couldn’t open backup", message: error.localizedDescription)
            }
        }
        .confirmationDialog("Restore trips from this backup?", isPresented: Binding(
            get: { restoreURL != nil }, set: { if !$0 { restoreURL = nil } }
        ), titleVisibility: .visible, presenting: restoreURL) { url in
            Button("Restore trips") { restore(url) }
        } message: { _ in
            Text("Existing trips stay on this device. Trips already imported will be skipped.")
        }
        .alert(notice?.title ?? "Backup", isPresented: Binding(
            get: { notice != nil }, set: { if !$0 { notice = nil } }
        ), presenting: notice) { _ in
            Button("OK") { notice = nil }
        } message: { notice in
            Text(notice.message)
        }
    }

    // MARK: Readiness

    /// How trips start, and the three permissions recording depends on, in one glance.
    private var readiness: some View {
        let heading = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 8))
        return InstrumentSurface(.face) {
            VStack(alignment: .leading, spacing: 12) {
                heading {
                    HStack(spacing: 8) {
                        StatusBeacon(active: drive.isRecording)
                        Text(drive.isRecording ? "Recording" : "Trips start")
                            .font(CockpitType.status)
                            .foregroundStyle(palette.ink)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if !typeSize.isAccessibilitySize { Spacer(minLength: 8) }
                    InstrumentTag(startMode)
                }
                .accessibilityElement(children: .combine)
                InstrumentRule()
                check("Location", value: locationLabel, state: locationState)
                check("Location accuracy", value: accuracyLabel, state: accuracyState)
                check("Motion & Fitness", value: motionLabel, state: motionState)
            }
        }
    }

    private enum CheckState { case ready, waiting, attention }

    private func check(_ title: String, value: String, state: CheckState) -> some View {
        let symbol: String
        switch state {
        case .ready: symbol = "checkmark.circle.fill"
        case .waiting: symbol = "circle.dashed"
        case .attention: symbol = "exclamationmark.circle"
        }
        let content = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 10))
        return HStack(alignment: typeSize.isAccessibilitySize ? .top : .firstTextBaseline, spacing: 10) {
            Image(systemName: symbol)
                .font(typeSize.isAccessibilitySize ? .system(size: 17, weight: .semibold) : .subheadline.weight(.semibold))
                .foregroundStyle(state == .ready ? palette.ink : palette.inkSoft)
                .frame(width: 22)
                .accessibilityHidden(true)
            content {
                Text(title)
                    .font(.subheadline)
                    .foregroundStyle(palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
                if !typeSize.isAccessibilitySize { Spacer(minLength: 8) }
                Text(value)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(state == .ready ? palette.ink : palette.inkSoft)
                    .multilineTextAlignment(typeSize.isAccessibilitySize ? .leading : .trailing)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(minHeight: 26)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(value)
        .accessibilityIdentifier("settings.readiness.\(title)")
    }

    /// What starts a trip with the current settings.
    private var startMode: String {
        if drive.vehicle.enabled { return "Vehicle signal" }
        return drive.automaticEnabled ? "Automatic" : "Manual"
    }

    /// Vehicle recording starts trips in the background, so only Always is ready for it.
    /// While Using is enough for ordinary tracking with Redline open.
    private var locationState: CheckState {
        switch drive.authorization {
        case .authorizedAlways: return .ready
        case .authorizedWhenInUse: return drive.vehicle.enabled ? .attention : .ready
        case .notDetermined: return .waiting
        default: return .attention
        }
    }

    private var accuracyState: CheckState {
        switch drive.authorization {
        case .authorizedAlways, .authorizedWhenInUse: return drive.isPrecise ? .ready : .attention
        default: return .waiting
        }
    }

    private var motionState: CheckState {
        guard CMMotionActivityManager.isActivityAvailable() else { return .waiting }
        switch drive.motionAuthorization {
        case .authorized: return .ready
        case .notDetermined: return .waiting
        default: return .attention
        }
    }

    /// Row label for an action: ink title, quiet symbol. Red stays with recording.
    private func rowLabel(_ title: String, symbol: String) -> some View {
        Label {
            Text(title).foregroundStyle(palette.ink)
        } icon: {
            Image(systemName: symbol).foregroundStyle(palette.inkSoft)
        }
    }

    // MARK: State

    private var locationLabel: String {
        switch drive.authorization {
        case .notDetermined: "Awaiting permission"
        case .restricted: "Restricted"
        case .denied: "Denied"
        case .authorizedAlways: "Always"
        case .authorizedWhenInUse: "While Using"
        @unknown default: "Unknown"
        }
    }

    private var automaticStatus: String {
        if drive.vehicle.enabled { return "Motion-based detection is paused while vehicle recording is configured. Manual recording is available." }
        guard drive.automaticEnabled else { return "Open the Dashboard from the Map tab and use Start trip to record manually." }
        guard drive.isPrecise else { return "Turn on Precise Location in iPhone Settings to detect driving." }
        switch drive.authorization {
        case .authorizedAlways:
            return "Redline can detect driving while your phone is locked. Motion & Fitness helps identify driving."
        case .authorizedWhenInUse:
            return "Redline detects driving while it is open. Allow background location for automatic starts while your phone is locked."
        default:
            return "Allow location access to detect driving. Always access is required for automatic starts while your phone is locked."
        }
    }

    private var accuracyLabel: String {
        switch drive.authorization {
        case .authorizedAlways, .authorizedWhenInUse: drive.isPrecise ? "Precise" : "Approximate"
        default: "Unavailable"
        }
    }

    private var motionLabel: String {
        guard CMMotionActivityManager.isActivityAvailable() else { return "Unavailable" }
        switch drive.motionAuthorization {
        case .notDetermined: return "Awaiting permission"
        case .restricted: return "Restricted"
        case .denied: return "Denied"
        case .authorized: return "Allowed"
        @unknown default: return "Unknown"
        }
    }

    private func createBackup() async {
        guard !exportingBackup else { return }
        exportingBackup = true
        defer { exportingBackup = false }
        do { export = ShareFile(url: try await store.makeBackup()) }
        catch { notice = .init(title: "Couldn’t create backup", message: error.localizedDescription) }
    }

    private func restore(_ url: URL) {
        do {
            let imported = try store.restoreBackup(from: url)
            let message: String
            switch imported {
            case 0: message = "This backup contained no new trips."
            case 1: message = "Restored 1 trip."
            default: message = "Restored \(imported) trips."
            }
            notice = .init(title: "Backup restored", message: message)
        } catch {
            notice = .init(title: "Couldn’t restore backup", message: error.localizedDescription)
        }
    }

    private struct Notice {
        let title: String
        let message: String
    }
}
