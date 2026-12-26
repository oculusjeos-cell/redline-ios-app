import AuthenticationServices
import AVFoundation
import CoreLocation
import CoreMotion
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    private static let backupType = UTType(exportedAs: "com.redline.telemetry.backup", conformingTo: .data)

    @Environment(DriveController.self) private var drive
    @Environment(TripStore.self) private var store
    @Environment(DriveNavigation.self) private var navigation
    @Environment(CloudSync.self) private var sync
    @Environment(\.colorScheme) private var colorScheme
    @State private var confirmingSignOut = false
    @Environment(\.openURL) private var openURL
    @Environment(\.cockpit) private var palette
    @Environment(\.dynamicTypeSize) private var typeSize
    @AppStorage("map.style") private var style: RouteMapStyle = .standard
    @AppStorage("map.pitch") private var pitched = false
    /// The Map tab's own 3D switch, the one in its More menu.
    @AppStorage("navigation.map.pitch") private var mapRaised = true
    /// The route preferences every new destination starts from.
    @AppStorage(RouteDefaults.highwaysKey) private var avoidHighways = false
    @AppStorage(RouteDefaults.tollsKey) private var avoidTolls = false
    @AppStorage(NearbyRadius.key) private var nearbyMiles = NearbyRadius.defaultMiles
    @AppStorage(VoiceChoice.key) private var voiceIdentifier = ""
    @State private var export: ShareFile?
    @State private var exportingBackup = false
    @State private var pickingBackup = false
    @State private var restoreURL: URL?
    @State private var notice: Notice?
    /// What is being typed, and nothing else: a saved token is never read back into this field.
    @State private var mapboxToken = ""
    @State private var tokenNote: String?
    @State private var hereKey = ""
    @State private var hereSaved = HEREKey.read() != nil
    @State private var hereNote: String?
    @State private var googleKey = ""
    @State private var googleSaved = GoogleKey.read() != nil
    @State private var googleNote: String?

    var body: some View {
        Form {
            Section {
                readiness
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            }

            syncSection

            Section {
                LabeledContent("Car", value: drive.vehicle.name ?? "Learns automatically")
                    .accessibilityIdentifier("settings.vehicle")
                if drive.vehicle.name != nil {
                    Button { drive.vehicle.forget() } label: { rowLabel("Forget this car", symbol: "car") }
                        .accessibilityIdentifier("settings.vehicle.forget")
                }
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
            }
            .listRowBackground(palette.surface)

            mapAndRoutes

            DriveModeSettings()
                .listRowBackground(palette.surface)

            Section {
                NavigationLink { VoiceSettingsView() } label: {
                    LabeledContent {
                        Text(voiceName).foregroundStyle(palette.inkSoft)
                    } label: {
                        rowLabel("Voice", symbol: "waveform")
                    }
                }
                .accessibilityIdentifier("settings.voice")
            } header: {
                Text("Guidance")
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
                Text("Backup")
            }
            .listRowBackground(palette.surface)

            Section {
                NavigationLink { PrivacyView() } label: { rowLabel("Privacy", symbol: "hand.raised") }
                    .accessibilityIdentifier("settings.privacy")
                NavigationLink { CreditsView() } label: { rowLabel("Credits", symbol: "text.book.closed") }
                    .accessibilityIdentifier("settings.credits")
            } header: {
                Text("About")
            }
            .listRowBackground(palette.surface)

            Section {
                Toggle("Developer options", isOn: Binding(
                    get: { navigation.isDeveloperOptionsEnabled },
                    set: { navigation.isDeveloperOptionsEnabled = $0 }))
                    .accessibilityIdentifier("settings.developerOptions")
            }
            .listRowBackground(palette.surface)

            if navigation.isDeveloperOptionsEnabled {
                developer
                hereSection
                googleSection
            }
        }
        // The first time, the route preferences take over what was last chosen on a route.
        .onAppear { RouteDefaults.seed() }
        // A token that was typed and not saved does not wait in the field.
        .onDisappear(perform: clearTokenEntry)
        .onChange(of: navigation.isDeveloperOptionsEnabled) { _, enabled in if !enabled { clearTokenEntry(); hereKey = ""; hereNote = nil } }
        .scrollContentBackground(.hidden)
        // The last section ends clear of the floating tab bar, with room to spare.
        .contentMargins(.bottom, 16, for: .scrollContent)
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

    // MARK: iCloud sync

    /// Optional Sign in with Apple. Signed in, everything Redline keeps follows the driver to their other iPhones
    /// through their own iCloud. Signed out, nothing changes.
    private var syncSection: some View {
        Section {
            if let account = sync.account {
                LabeledContent("Signed in", value: account.name ?? "Apple ID")
                    .accessibilityIdentifier("settings.sync.account")
                syncStatus
                Button { sync.syncNow() } label: { rowLabel("Sync now", symbol: "arrow.triangle.2.circlepath") }
                    .disabled(isSyncWorking)
                    .accessibilityIdentifier("settings.sync.now")
                Button { confirmingSignOut = true } label: { rowLabel("Sign out", symbol: "rectangle.portrait.and.arrow.right") }
                    .accessibilityIdentifier("settings.sync.signOut")
            } else {
                SignInWithAppleButton(.signIn) { request in
                    request.requestedScopes = [.fullName]
                } onCompletion: { result in
                    sync.signedIn(result)
                }
                .signInWithAppleButtonStyle(colorScheme == .dark ? .white : .black)
                .frame(height: 48)
                .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))
                .accessibilityIdentifier("settings.sync.signIn")
                if case .problem(let message) = sync.phase {
                    Text(message).font(.footnote).foregroundStyle(palette.inkSoft)
                }
            }
        } header: {
            Text("iCloud sync")
        }
        .listRowBackground(palette.surface)
        .confirmationDialog("Sign out of iCloud sync?", isPresented: $confirmingSignOut, titleVisibility: .visible) {
            Button("Sign out", role: .destructive) { sync.signOut() }
        } message: {
            Text("Your trips and settings stay on this iPhone and in iCloud. Sign in again any time to resume.")
        }
    }

    private var isSyncWorking: Bool {
        if case .working = sync.phase { return true }
        return false
    }

    @ViewBuilder private var syncStatus: some View {
        switch sync.phase {
        case .working(let step):
            HStack(spacing: 10) {
                ProgressView()
                Text(step).foregroundStyle(palette.inkSoft)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("settings.sync.status")
        case .problem(let message):
            Label {
                Text(message).font(.footnote).foregroundStyle(palette.ink)
            } icon: {
                Image(systemName: "exclamationmark.icloud").foregroundStyle(palette.inkSoft)
            }
            .accessibilityIdentifier("settings.sync.status")
        case .idle, .signedOut:
            Label {
                Text(syncedText).foregroundStyle(palette.ink)
            } icon: {
                Image(systemName: "checkmark.icloud").foregroundStyle(palette.inkSoft)
            }
            .accessibilityIdentifier("settings.sync.status")
        }
    }

    private var syncedText: String {
        guard let last = sync.lastSync else { return "Waiting for iCloud" }
        let count = sync.cloudTripCount.map { " · \($0) trips" } ?? ""
        return "Up to date, \(last.formatted(.relative(presentation: .named)))\(count)"
    }

    private var voiceName: String {
        guard !voiceIdentifier.isEmpty, let voice = AVSpeechSynthesisVoice(identifier: voiceIdentifier) else { return "Best available" }
        return voice.name
    }

    // MARK: Map and routes

    /// The Map tab's 3D switch, and the route preferences a new destination starts from. Route options in
    /// the route panel change the two preferences for one route.
    private var mapAndRoutes: some View {
        Section {
            Toggle("3D map", isOn: $mapRaised)
                .accessibilityIdentifier("settings.map.3D")
            Toggle("Avoid highways", isOn: $avoidHighways)
                .accessibilityIdentifier("settings.route.avoidHighways")
            Toggle("Avoid tolls", isOn: $avoidTolls)
                .accessibilityIdentifier("settings.route.avoidTolls")
            Picker("Quick search distance", selection: $nearbyMiles) {
                ForEach(NearbyRadius.choices, id: \.self) { Text("\($0) miles").tag($0) }
            }
            .accessibilityIdentifier("settings.nearby.radius")
            Picker("Trip map style", selection: $style) {
                ForEach(RouteMapStyle.allCases) { Text($0.rawValue).tag($0) }
            }
            Toggle("3D trip maps", isOn: $pitched)
        } header: {
            Text("Map and routes")
        }
        .listRowBackground(palette.surface)
    }

    // MARK: HERE

    /// The driver's own HERE key: exact legal speed limits along routes, kept on the phone for later drives,
    /// and parking lot entrances. Write-only, like the Mapbox token: the saved key is never shown.
    private var hereSection: some View {
        Section {
            LabeledContent("HERE key", value: hereSaved ? (sync.isSignedIn ? "Synced" : "Saved") : "Not set")
                .accessibilityIdentifier("settings.here.state")
            SecureField("HERE API key", text: $hereKey)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .onSubmit(saveHEREKey)
                .accessibilityIdentifier("settings.here.key")
            Button(action: saveHEREKey) { rowLabel("Save key", symbol: "key") }
                .disabled(hereKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityIdentifier("settings.here.save")
            if hereSaved {
                Button {
                    HEREKey.save(nil)
                    hereSaved = false
                    hereNote = "Key removed."
                } label: { rowLabel("Remove key", symbol: "trash") }
                .accessibilityIdentifier("settings.here.remove")
            }
            if let hereNote {
                Text(hereNote).font(.footnote).foregroundStyle(palette.inkSoft)
                    .accessibilityIdentifier("settings.here.note")
            }
        } header: {
            Text("HERE speed limits and parking")
        }
        .listRowBackground(palette.surface)
    }

    // MARK: Google

    /// The driver's own Google Maps Platform key: gas prices for stations along a route. Write-only.
    private var googleSection: some View {
        Section {
            LabeledContent("Google key", value: googleSaved ? (sync.isSignedIn ? "Synced" : "Saved") : "Not set")
                .accessibilityIdentifier("settings.google.state")
            SecureField("Google Maps API key", text: $googleKey)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .onSubmit(saveGoogleKey)
                .accessibilityIdentifier("settings.google.key")
            Button(action: saveGoogleKey) { rowLabel("Save key", symbol: "key") }
                .disabled(googleKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityIdentifier("settings.google.save")
            if googleSaved {
                Button {
                    GoogleKey.save(nil)
                    googleSaved = false
                    googleNote = "Key removed."
                } label: { rowLabel("Remove key", symbol: "trash") }
                .accessibilityIdentifier("settings.google.remove")
            }
            if let googleNote {
                Text(googleNote).font(.footnote).foregroundStyle(palette.inkSoft)
                    .accessibilityIdentifier("settings.google.note")
            }
        } header: {
            Text("Google gas prices")
        }
        .listRowBackground(palette.surface)
    }

    private func saveGoogleKey() {
        defer { googleKey = "" }
        guard let key = GoogleKey.normalized(googleKey) else {
            googleNote = "That doesn't look like a Google API key."
            return
        }
        if GoogleKey.save(key) {
            googleSaved = true
            googleNote = "Key saved."
        } else {
            googleNote = "The key couldn't be saved."
        }
    }

    private func saveHEREKey() {
        defer { hereKey = "" }
        guard let key = HEREKey.normalized(hereKey) else {
            hereNote = "That doesn't look like a HERE API key."
            return
        }
        if HEREKey.save(key) {
            hereSaved = true
            hereNote = "Key saved."
        } else {
            hereNote = "The key couldn't be saved."
        }
    }

    // MARK: Developer

    /// Traffic incidents need a Mapbox token, and only this section can set one. The field is secure
    /// and write-only: the saved token stays in the Keychain and only "Saved" or "Not set" is shown.
    private var developer: some View {
        Section {
            LabeledContent("Mapbox token", value: navigation.isMapboxTokenSet ? (sync.isSignedIn ? "Synced" : "Saved") : "Not set")
                .accessibilityIdentifier("settings.developer.tokenState")
            SecureField("Public token (starts with pk.)", text: $mapboxToken)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .onSubmit { if hasTokenEntry { saveMapboxToken() } }
                .accessibilityIdentifier("settings.developer.token")
            Button(action: saveMapboxToken) { rowLabel("Save token", symbol: "key") }
                .disabled(!hasTokenEntry)
                .accessibilityIdentifier("settings.developer.saveToken")
            if navigation.isMapboxTokenSet {
                Button {
                    report(navigation.clearMapboxToken())
                } label: {
                    rowLabel("Remove token", symbol: "trash")
                }
                .accessibilityIdentifier("settings.developer.removeToken")
            }
            if let tokenNote {
                Text(tokenNote)
                    .font(.footnote)
                    .foregroundStyle(palette.inkSoft)
                    .accessibilityIdentifier("settings.developer.tokenNote")
            }
        } header: {
            Text("Mapbox traffic incidents")
        }
        .listRowBackground(palette.surface)
    }

    private var hasTokenEntry: Bool {
        !mapboxToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func saveMapboxToken() {
        report(navigation.setMapboxToken(mapboxToken))
    }

    /// Says what happened and empties the field, whatever the outcome: a refused value, which may be a
    /// secret token, is not left on screen.
    private func report(_ update: MapboxToken.Update) {
        mapboxToken = ""
        switch update {
        case .saved: tokenNote = "Token saved."
        case .removed: tokenNote = "Token removed."
        case .rejected(let message): tokenNote = message
        case .notSaved: tokenNote = "The token couldn't be saved."
        }
    }

    private func clearTokenEntry() {
        mapboxToken = ""
        tokenNote = nil
    }

    // MARK: Readiness

    /// The three permissions Redline depends on, in one glance.
    private var readiness: some View {
        let heading = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 8))
        return InstrumentSurface(.face) {
            VStack(alignment: .leading, spacing: 12) {
                heading {
                    Text("Access")
                        .font(CockpitType.status)
                        .foregroundStyle(palette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    if !typeSize.isAccessibilitySize { Spacer(minLength: 8) }
                    InstrumentTag(accessReady ? "All set" : "Needs attention")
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

    /// Nothing is missing. Motion & Fitness does not count against a device that has none.
    private var accessReady: Bool {
        let motionReady = motionState == .ready || !CMMotionActivityManager.isActivityAvailable()
        return locationState == .ready && accuracyState == .ready && motionReady
    }

    /// Trips start with the phone locked, so only Always is ready.
    private var locationState: CheckState {
        switch drive.authorization {
        case .authorizedAlways: return .ready
        case .authorizedWhenInUse: return .attention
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

    /// Row label for an action: ink title, quiet symbol.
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

/// What stays on the iPhone and what leaves it, in plain words.
private struct PrivacyView: View {
    @Environment(\.cockpit) private var palette

    var body: some View {
        Form {
            item("Your data", "Trips are stored on this iPhone, and in your own iCloud only if you sign in to sync. Redline has no servers, ads or analytics.")
            item("Music", "Drive mode plays the library beatsnav shares on this iPhone, through Apple Music. What you play, skip and like goes back to beatsnav and nowhere else.")
            item("Maps", "Maps, place search and directions use Apple services.")
            item("Developer keys", "A Google key goes only to Google, with the road ahead and your position when you look for gas along a route. A HERE key goes only to HERE, with a route's start and end. A Mapbox token goes only to Mapbox, with your position on the route and your destination while guidance runs. Neither is shown again once saved. Signed in to sync, both are kept in your iCloud Keychain.")
            item("Backups", "Exports and backups contain your full trip history and go only where you send them. Keep them somewhere private.")
        }
        .scrollContentBackground(.hidden)
        .contentMargins(.bottom, 16, for: .scrollContent)
        .background(palette.backdrop)
        .navigationTitle("Privacy")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func item(_ title: String, _ text: String) -> some View {
        Section(title) {
            Text(text).foregroundStyle(palette.ink)
        }
        .listRowBackground(palette.surface)
    }
}

/// Who provides the map and the road data. Credits live here and nowhere on the map, and the page
/// is plain text: nothing on it leaves the app.
private struct CreditsView: View {
    @Environment(\.cockpit) private var palette

    var body: some View {
        Form {
            credit("OpenStreetMap",
                   "Posted speed limits, stop signs, traffic signals and mapped speed cameras. © OpenStreetMap contributors. The data is available under the Open Database License (ODbL).",
                   note: "openstreetmap.org/copyright")
            credit("Mapbox",
                   "Traffic incidents on your route: crashes, closures and road work. © Mapbox.",
                   note: nil)
            credit("Apple Maps",
                   "The map, traffic colors, place search and driving directions, through MapKit. Apple's own mark and Legal notice stay on the map.",
                   note: nil)
        }
        .scrollContentBackground(.hidden)
        // The last credit ends clear of the floating tab bar.
        .contentMargins(.bottom, 16, for: .scrollContent)
        .background(palette.backdrop)
        .navigationTitle("Credits")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func credit(_ name: String, _ text: String, note: String?) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: text)
                    .foregroundStyle(palette.ink)
                if let note {
                    Text(verbatim: note)
                        .font(.footnote)
                        .foregroundStyle(palette.inkSoft)
                }
            }
            .padding(.vertical, 2)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("settings.credits.\(name)")
        } header: {
            Text(verbatim: name)
        }
        .listRowBackground(palette.surface)
    }
}
