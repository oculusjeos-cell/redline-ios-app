import AuthenticationServices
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
            } footer: {
                Text("Redline learns your car from its Bluetooth or CarPlay connection. There is nothing to set up.")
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
                Text("Trips need Always location access and Precise Location. Both are changed in iPhone Settings.")
            }
            .listRowBackground(palette.surface)

            mapAndRoutes
            hereSection

            Section {
                Picker("Default map style", selection: $style) {
                    ForEach(RouteMapStyle.allCases) { Text($0.rawValue).tag($0) }
                }
                Toggle("3D maps", isOn: $pitched)
            } header: {
                Text("Trip and logbook maps")
            } footer: {
                Text("Used by route replays and the Trips logbook map. Choose the Map tab's style with its Layers button. Apple Maps traffic is always enabled.")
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
                Text("Trip history is stored on this device, and in your own iCloud only if you sign in to sync. Redline has no servers, ads or analytics. Maps and address lookups use Apple services. Exports and backups contain location data and go to the destinations you choose.")
                    .font(.footnote)
                    .foregroundStyle(palette.inkSoft)
            }
            .listRowBackground(palette.surface)

            Section {
                NavigationLink { CreditsView() } label: { rowLabel("Credits", symbol: "text.book.closed") }
                    .accessibilityIdentifier("settings.credits")
            }
            .listRowBackground(palette.surface)

            Section {
                Toggle("Developer options", isOn: Binding(
                    get: { navigation.isDeveloperOptionsEnabled },
                    set: { navigation.isDeveloperOptionsEnabled = $0 }))
                    .accessibilityIdentifier("settings.developerOptions")
            } footer: {
                Text(navigation.isMapboxTokenSet && !navigation.isDeveloperOptionsEnabled
                     ? "A saved Mapbox token is still in use. Turn this on to remove it."
                     : "For testing on your own iPhone. Shows the Mapbox token field for traffic incidents.")
            }
            .listRowBackground(palette.surface)

            if navigation.isDeveloperOptionsEnabled { developer }
        }
        // The first time, the route preferences take over what was last chosen on a route.
        .onAppear { RouteDefaults.seed() }
        // A token that was typed and not saved does not wait in the field.
        .onDisappear(perform: clearTokenEntry)
        .onChange(of: navigation.isDeveloperOptionsEnabled) { _, enabled in if !enabled { clearTokenEntry() } }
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
        } footer: {
            Text(sync.isSignedIn
                 ? "Trips, saved places, your Garage, settings and your HERE and Mapbox keys stay the same on every iPhone signed in with this Apple ID. Signing out keeps everything on this iPhone."
                 : "Optional. Sign in to keep your trips, saved places, Garage and settings on every iPhone you sign in on. Everything you have now goes up the first time. It is kept in your own iCloud, and Redline works fully without signing in.")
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
        } header: {
            Text("Map and routes")
        } footer: {
            Text("3D map is the same switch as in the Map tab's More menu. Every new route starts from the two route preferences, and Route options on a route changes them for that route only. Apple Maps can still use a highway or toll road when it finds no other way. Quick search looks for places within the distance you choose.")
        }
        .listRowBackground(palette.surface)
    }

    // MARK: HERE

    /// The driver's own HERE key: exact legal speed limits along routes, kept on the phone for later drives,
    /// and parking lot entrances. Write-only, like the Mapbox token: the saved key is never shown.
    private var hereSection: some View {
        Section {
            LabeledContent("HERE key", value: hereSaved ? (sync.isSignedIn ? "Saved, syncs with iCloud" : "Saved on this iPhone") : "Not set")
                .accessibilityIdentifier("settings.here.state")
            SecureField("Paste your HERE API key", text: $hereKey)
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
                    hereNote = "Key removed. Speed limits come from OpenStreetMap and the ones HERE already gave."
                } label: { rowLabel("Remove key", symbol: "trash") }
                .accessibilityIdentifier("settings.here.remove")
            }
            if let hereNote {
                Text(hereNote).font(.footnote).foregroundStyle(palette.inkSoft)
                    .accessibilityIdentifier("settings.here.note")
            }
        } header: {
            Text("Speed limits and parking")
        } footer: {
            Text("With your free HERE key (developer.here.com, Base plan), each route asks HERE once for the posted limits along the whole drive and the parking lot entrances at the end. Every limit is kept on this iPhone, so roads you've driven show the right limit later too. The key stays on this iPhone and goes only to HERE, with your route's start and end.")
        }
        .listRowBackground(palette.surface)
    }

    private func saveHEREKey() {
        defer { hereKey = "" }
        guard let key = HEREKey.normalized(hereKey) else {
            hereNote = "That doesn't look like a HERE API key. Copy the API key from your HERE project's credentials."
            return
        }
        if HEREKey.save(key) {
            hereSaved = true
            hereNote = "Key saved. Speed limits from HERE load when your next route starts."
        } else {
            hereNote = "The key could not be saved on this iPhone."
        }
    }

    // MARK: Developer

    /// Traffic incidents need a Mapbox token, and only this section can set one. The field is secure
    /// and write-only: the saved token stays in the Keychain and only "Saved" or "Not set" is shown.
    private var developer: some View {
        Section {
            LabeledContent("Mapbox token", value: navigation.isMapboxTokenSet ? "Saved on this iPhone" : "Not set")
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
            Text("Developer")
        } footer: {
            Text("Crashes, closures and road work stay off until a Mapbox public token is saved. The token is kept on this iPhone and is not shown again. While guidance runs, your position on the route and your destination are sent to Mapbox.")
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
        case .saved: tokenNote = "Token saved. Traffic incidents show while guidance runs."
        case .removed: tokenNote = "Token removed. Traffic incidents are off."
        case .rejected(let message): tokenNote = message
        case .notSaved: tokenNote = "The token could not be saved on this iPhone."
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
