import AuthenticationServices
import Foundation
import Observation
import UIKit

extension Notification.Name {
    /// iCloud sync wrote saved places, settings or the Garage on this iPhone. Open screens reload them.
    static let redlineSyncApplied = Notification.Name("redline.sync.applied")
}

/// The Apple account the driver signed in with. Redline keeps only the stable account id and a name.
struct SyncAccount: Codable, Equatable, Sendable {
    let userID: String
    var name: String?
}

/// Optional sync of everything Redline keeps (saved trips with their routes, saved places, the Garage with its
/// photos, and preferences) through the driver's own iCloud, after they sign in with Apple. Without signing in
/// nothing changes: Redline works fully on this iPhone alone.
///
/// The first sync on an iPhone only adds: its trips go up, iCloud's trips come down, places and cars are merged,
/// and nothing is deleted on either side. After that, a rename or delete on one iPhone follows to the others.
@MainActor @Observable
final class CloudSync {
    enum Phase: Equatable {
        case signedOut
        case idle
        case working(String)
        case problem(String)
    }

    private(set) var account: SyncAccount?
    private(set) var phase: Phase = .signedOut
    private(set) var lastSync: Date?
    private(set) var cloudTripCount: Int?

    @ObservationIgnored private let store: TripStore
    @ObservationIgnored private let garage: Garage
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let enabled: Bool
    @ObservationIgnored private let ledgerURL: URL?
    @ObservationIgnored private let folderSource: @Sendable () -> CloudFolder?
    @ObservationIgnored private var folder: CloudFolder?
    @ObservationIgnored private var query: NSMetadataQuery?
    @ObservationIgnored private var known: [String: String] = [:]
    @ObservationIgnored private var observers: [any NSObjectProtocol] = []
    @ObservationIgnored private var scheduled: Task<Void, Never>?
    @ObservationIgnored private var running = false
    @ObservationIgnored private var again = false
    @ObservationIgnored private var applying = false

    nonisolated static let accountKey = "sync.account.v1"
    private static let batch = 10

    var isSignedIn: Bool { account != nil }

    init(store: TripStore, garage: Garage, defaults: UserDefaults = .standard, enabled: Bool,
         ledgerURL: URL? = CloudSync.defaultLedgerURL, folder: @escaping @Sendable () -> CloudFolder? = { CloudFolder.open() }) {
        self.folderSource = folder
        self.store = store
        self.garage = garage
        self.defaults = defaults
        self.enabled = enabled
        self.ledgerURL = ledgerURL
        if enabled, let data = defaults.data(forKey: Self.accountKey), let saved = try? JSONDecoder().decode(SyncAccount.self, from: data) {
            account = saved
            phase = .idle
            lastSync = loadLedger()?.lastSync
        }
    }

    nonisolated static var defaultLedgerURL: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Redline", isDirectory: true).appendingPathComponent("sync-ledger.json")
    }

    // MARK: Lifecycle

    /// At launch: checks the Apple sign-in still stands, then syncs.
    func start() {
        guard enabled, let account else { return }
        ASAuthorizationAppleIDProvider().getCredentialState(forUserID: account.userID) { [weak self] state, _ in
            Task { @MainActor in
                guard let self, self.account?.userID == account.userID else { return }
                if state == .revoked {
                    self.signOut()
                    self.phase = .problem("Sign in with Apple was turned off for Redline. Your trips stay on this iPhone.")
                } else {
                    self.begin()
                }
            }
        }
    }

    private func begin() {
        guard observers.isEmpty else { requestPass(after: 1); return }
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.applying else { return }
                self.requestPass(after: 20)
            }
        })
        observers.append(center.addObserver(forName: NSNotification.Name.NSUbiquityIdentityDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.folder = nil
                self?.requestPass(after: 2)
            }
        })
        startQuery()
        requestPass(after: 1)
    }

    private func end() {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
        query?.stop()
        query = nil
        known.removeAll()
        scheduled?.cancel()
        scheduled = nil
        folder = nil
    }

    /// The app came to the front.
    func sceneActive() {
        guard isSignedIn else { return }
        requestPass(after: 2)
    }

    /// The trip library changed on this iPhone.
    func libraryChanged() {
        guard isSignedIn, !applying else { return }
        requestPass(after: 5)
    }

    func syncNow() {
        guard isSignedIn else { return }
        requestPass(after: 0)
    }

    // MARK: Sign in

    func signedIn(_ result: Result<ASAuthorization, Error>) {
        switch result {
        case .failure(let error):
            if let error = error as? ASAuthorizationError, error.code == .canceled { return }
            phase = account == nil ? .problem("Sign in with Apple didn’t finish. \(error.localizedDescription)") : phase
        case .success(let authorization):
            guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential else { return }
            let formatted = credential.fullName.map { PersonNameComponentsFormatter.localizedString(from: $0, style: .default) }
            // Apple shares the name only the first time; keep one already known for this account.
            let previous = account?.userID == credential.user ? account?.name : nil
            let name = formatted.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 } ?? previous
            let next = SyncAccount(userID: credential.user, name: name)
            if account?.userID != next.userID { removeLedger() }
            account = next
            if let data = try? JSONEncoder().encode(next) { defaults.set(data, forKey: Self.accountKey) }
            // The driver's HERE key and Mapbox token move to iCloud Keychain, so they follow too.
            if enabled {
                if let key = HEREKey.read() { HEREKey.save(key) }
                if let key = GoogleKey.read() { GoogleKey.save(key) }
                let mapbox = KeychainMapboxTokenStore()
                if let token = mapbox.read() { _ = mapbox.save(token) }
            }
            phase = .working("Getting ready")
            begin()
        }
    }

    /// Stops syncing. Everything stays on this iPhone and in iCloud; signing in again merges without deleting.
    func signOut() {
        end()
        account = nil
        lastSync = nil
        cloudTripCount = nil
        defaults.removeObject(forKey: Self.accountKey)
        removeLedger()
        phase = .signedOut
    }

    // MARK: Scheduling

    private func requestPass(after seconds: Double) {
        guard enabled, isSignedIn else { return }
        if running { again = true; return }
        scheduled?.cancel()
        scheduled = Task { [weak self] in
            if seconds > 0 { try? await Task.sleep(for: .seconds(seconds)) }
            guard !Task.isCancelled else { return }
            await self?.pass()
        }
    }

    private func pass() async {
        guard !running else { again = true; return }
        running = true
        defer {
            running = false
            if again { again = false; requestPass(after: 3) }
        }
        do {
            try await sync()
        } catch is CancellationError {
        } catch let error as SyncProblem {
            phase = .problem(error.message)
        } catch {
            phase = .problem("iCloud sync paused: \(error.localizedDescription) It will try again.")
        }
    }

    /// For tests: signs in without Apple's sheet and runs one whole pass.
    func runPass(as account: SyncAccount) async {
        self.account = account
        await pass()
    }

    struct SyncProblem: Error {
        let message: String
    }

    // MARK: The pass

    private func sync() async throws {
        guard let account else { return }
        guard store.isOpen else { throw SyncProblem(message: "Your trip library is unavailable, so sync is waiting. Unlock your iPhone and reopen Redline.") }
        let folder = try await openFolder()
        try await claim(folder, for: account)
        var ledger = loadLedger().flatMap { $0.account == account.userID ? $0 : nil } ?? SyncLedger(account: account.userID)

        let known = self.known
        let listing = try await Self.background { try folder.list(known: known) }
        let local = store.syncHashes()
        let plan = TripSyncPlan.make(local: local, cloud: listing.trips, tombstones: listing.tombstones, ledger: ledger.trips)
        guard plan.isSafe(localCount: local.count, cloudCount: listing.trips.count) else {
            throw SyncProblem(message: "Sync paused: it would delete many trips at once, which usually means something is wrong. Nothing was deleted.")
        }

        var uploads: [UUID] = []
        var downloads: [UUID] = []
        var refreshes: [UUID] = []
        var reconciles: [UUID] = []
        for action in plan.actions {
            switch action {
            case .upload(let id): uploads.append(id)
            case .download(let id): downloads.append(id)
            case .refresh(let id): refreshes.append(id)
            case .reconcile(let id): reconciles.append(id)
            case .deleteLocal(let id):
                try store.deleteSynced(id)
                ledger.trips[id] = nil
            case .deleteCloud(let id):
                try await Self.background {
                    try folder.write(Data(), to: folder.tombstoneURL(id))
                    try folder.remove(folder.tripURL(id))
                }
                ledger.trips[id] = nil
            }
        }
        for id in plan.forget { ledger.trips[id] = nil }
        saveLedger(ledger)

        // Trips from iCloud first, so a new iPhone fills up before anything is sent.
        let incoming = downloads + refreshes + reconciles
        var done = 0
        for chunk in incoming.chunked(Self.batch) {
            phase = .working("Downloading trips \(done + 1)–\(done + chunk.count) of \(incoming.count)")
            let read = try await Self.background {
                chunk.map { id -> (UUID, TripDetail?, String??) in
                    let trip = (try? folder.read(folder.tripURL(id))).flatMap { try? SyncCodec.open($0, as: TripDetail.self).payload }
                    return (id, trip.flatMap { SyncCodec.usable($0, id: id) ? $0 : nil }, listing.trips[id])
                }
            }
            var additions: [TripDetail] = []
            for (id, trip, stamp) in read {
                // A file still on its way is tried again on a later pass.
                guard let trip else { continue }
                let cloudStamp = stamp ?? nil
                let hash = SyncHash.of(trip.summary)
                if downloads.contains(id) {
                    additions.append(trip)
                    ledger.trips[id] = SyncLedgerEntry(localHash: hash, cloudStamp: cloudStamp)
                } else if refreshes.contains(id) {
                    applying = true
                    defer { applying = false }
                    try store.replaceSynced(trip)
                    ledger.trips[id] = SyncLedgerEntry(localHash: hash, cloudStamp: cloudStamp)
                } else if let mine = local[id] {
                    if mine == hash { ledger.trips[id] = SyncLedgerEntry(localHash: mine, cloudStamp: cloudStamp) }
                    else { uploads.append(id) }
                }
            }
            if !additions.isEmpty {
                applying = true
                defer { applying = false }
                try store.importSynced(additions)
            }
            saveLedger(ledger)
            done += chunk.count
        }

        done = 0
        let device = UIDevice.current.name
        for chunk in uploads.chunked(Self.batch) {
            phase = .working("Uploading trips \(done + 1)–\(done + chunk.count) of \(uploads.count)")
            let details = try await store.syncDetails(chunk)
            let written = try await Self.background {
                try details.map { trip -> (UUID, String, String?) in
                    let id = trip.summary.id
                    let stamp = try folder.write(try SyncCodec.seal(trip, device: device), to: folder.tripURL(id))
                    // A trip kept here after another iPhone deleted it is back for everyone.
                    try folder.remove(folder.tombstoneURL(id))
                    return (id, SyncHash.of(trip.summary), stamp)
                }
            }
            for (id, hash, stamp) in written { ledger.trips[id] = SyncLedgerEntry(localHash: hash, cloudStamp: stamp) }
            saveLedger(ledger)
            done += chunk.count
        }

        for section in SyncSection.allCases {
            try await sync(section, folder: folder, listing: listing, ledger: &ledger, device: device)
        }

        ledger.lastSync = Date()
        saveLedger(ledger)
        lastSync = ledger.lastSync
        cloudTripCount = store.trips.count
        phase = .idle
    }

    /// The iCloud folder belongs to one Sign in with Apple account. Another account's data is never mixed in.
    private func claim(_ folder: CloudFolder, for account: SyncAccount) async throws {
        let url = folder.profileURL("account")
        let owner = try await Self.background { () throws -> String? in
            guard folder.exists(url) else { return nil }
            return try SyncCodec.open(try folder.read(url), as: String.self).payload
        }
        if let owner, owner != account.userID {
            throw SyncProblem(message: "This iPhone’s iCloud already holds Redline data for a different Apple ID. Sign in with the Apple ID this iPhone uses for iCloud.")
        }
        if owner == nil {
            let device = UIDevice.current.name
            try await Self.background { try folder.write(try SyncCodec.seal(account.userID, device: device), to: url) }
        }
    }

    private func openFolder() async throws -> CloudFolder {
        if let folder { return folder }
        phase = .working("Connecting to iCloud")
        let source = folderSource
        guard let opened = await Self.backgroundValue({ source() }) else {
            throw SyncProblem(message: "Turn on iCloud Drive to sync: iPhone Settings, your name, iCloud, iCloud Drive, and make sure Redline is on.")
        }
        folder = opened
        return opened
    }

    // MARK: Profile sections

    private func sync(_ section: SyncSection, folder: CloudFolder, listing: CloudFolder.Listing,
                      ledger: inout SyncLedger, device: String) async throws {
        let url = folder.profileURL(section.rawValue)
        let cloudStamp: String?? = listing.profile[section.rawValue]
        let entry = ledger.sections[section.rawValue]
        let (localHash, localEmpty) = localState(section)
        let action = SectionSyncPlan.action(localHash: localHash, localEmpty: localEmpty, cloudStamp: cloudStamp, entry: entry)
        guard action != .none else { return }
        phase = .working("Syncing \(section.title)")

        switch section {
        case .places:
            let local = currentPlaces()
            var result = local
            if action == .apply || action == .merge {
                let cloud = try await Self.background { try SyncCodec.open(try folder.read(url), as: SyncedPlaces.self).payload }
                result = action == .apply ? cloud : SyncedPlaces.merge(preferred: local, other: cloud)
                if result != local { applyPlaces(result) }
                if action == .apply {
                    ledger.sections[section.rawValue] = SyncLedgerEntry(localHash: localState(section).hash, cloudStamp: cloudStamp ?? nil)
                    return
                }
                if result == cloud {
                    ledger.sections[section.rawValue] = SyncLedgerEntry(localHash: localState(section).hash, cloudStamp: cloudStamp ?? nil)
                    return
                }
            }
            let upload = result
            let stamp = try await Self.background { try folder.write(try SyncCodec.seal(upload, device: device), to: url) }
            ledger.sections[section.rawValue] = SyncLedgerEntry(localHash: localState(section).hash, cloudStamp: stamp)

        case .settings:
            let local = SyncedSettings.capture(defaults)
            var result = local
            if action == .apply || action == .merge {
                let cloud = try await Self.background { try SyncCodec.open(try folder.read(url), as: [String: SyncedSettingValue].self).payload }
                // On a first sync the iCloud copy wins: it is the driver's setup from their other iPhone.
                result = action == .apply ? cloud : SyncedSettings.merge(local: local, cloud: cloud, cloudNewer: entry == nil)
                if result != local { applySettings(result) }
                if action == .apply || result == cloud {
                    ledger.sections[section.rawValue] = SyncLedgerEntry(localHash: localState(section).hash, cloudStamp: cloudStamp ?? nil)
                    return
                }
            }
            let upload = result
            let stamp = try await Self.background { try folder.write(try SyncCodec.seal(upload, device: device), to: url) }
            ledger.sections[section.rawValue] = SyncLedgerEntry(localHash: localState(section).hash, cloudStamp: stamp)

        case .garage:
            let local = currentGarage()
            var result = local
            if action == .apply || action == .merge {
                let cloud = try await Self.background { try SyncCodec.open(try folder.read(url), as: SyncedGarage.self).payload }
                result = action == .apply ? cloud : SyncedGarage.merge(preferred: local, other: cloud)
                if result != local { try await applyGarage(result, from: folder) }
                if action == .apply || result == cloud {
                    ledger.sections[section.rawValue] = SyncLedgerEntry(localHash: localState(section).hash, cloudStamp: cloudStamp ?? nil)
                    return
                }
            }
            let upload = result
            let photos = garage.cars.filter { upload.photos[$0.id.uuidString] != nil }.compactMap { car in
                garage.photoURL(for: car.id).map { (car.id, $0) }
            }
            let stamp = try await Self.background { () throws -> String? in
                for (id, source) in photos {
                    guard let data = try? Data(contentsOf: source) else { continue }
                    let target = folder.photoURL(id)
                    let current = folder.exists(target) ? (try? folder.read(target)).map(SyncHash.of) : nil
                    if current != SyncHash.of(data) { try folder.write(data, to: target) }
                }
                return try folder.write(try SyncCodec.seal(upload, device: device), to: url)
            }
            ledger.sections[section.rawValue] = SyncLedgerEntry(localHash: localState(section).hash, cloudStamp: stamp)
        }
    }

    private func localState(_ section: SyncSection) -> (hash: String, empty: Bool) {
        switch section {
        case .places:
            let places = currentPlaces()
            return (SyncHash.of(places), places.isEmpty)
        case .settings:
            let settings = SyncedSettings.capture(defaults)
            return (SyncHash.of(settings), settings.isEmpty)
        case .garage:
            let value = currentGarage()
            return (SyncHash.of(value), value.isEmpty)
        }
    }

    private func currentPlaces() -> SyncedPlaces {
        let saved = SavedPlaces.stored(in: defaults)
        return SyncedPlaces(places: saved.places, recents: saved.recents)
    }

    private func applyPlaces(_ value: SyncedPlaces) {
        applying = true
        defer { applying = false }
        if let data = try? JSONEncoder().encode(value) { defaults.set(data, forKey: SavedPlaces.key) }
        NotificationCenter.default.post(name: .redlineSyncApplied, object: nil)
    }

    private func applySettings(_ values: [String: SyncedSettingValue]) {
        applying = true
        defer { applying = false }
        SyncedSettings.apply(values, to: defaults)
        NotificationCenter.default.post(name: .redlineSyncApplied, object: nil)
    }

    private func currentGarage() -> SyncedGarage {
        var photos: [String: String] = [:]
        for car in garage.cars where car.hasPhoto {
            if let url = garage.photoURL(for: car.id), let data = try? Data(contentsOf: url) { photos[car.id.uuidString] = SyncHash.of(data) }
        }
        return SyncedGarage(cars: garage.cars.map(SyncedGarage.portable), photos: photos)
    }

    private func applyGarage(_ value: SyncedGarage, from folder: CloudFolder) async throws {
        let mine = currentGarage().photos
        var wanted: [UUID: String] = [:]
        for (key, hash) in value.photos where mine[key] != hash {
            if let id = UUID(uuidString: key) { wanted[id] = hash }
        }
        let photos = try await Self.background { [wanted] () -> [UUID: Data] in
            var found: [UUID: Data] = [:]
            for (id, hash) in wanted {
                if let data = try? folder.read(folder.photoURL(id)), SyncHash.of(data) == hash { found[id] = data }
            }
            return found
        }
        applying = true
        defer { applying = false }
        for (id, data) in photos { garage.setPhotoData(data, for: id) }
        var cars = value.applying(adaptersFrom: garage.cars)
        // A photo that did not arrive yet is fetched on a later pass; the car shows without it meanwhile.
        for index in cars.indices where cars[index].hasPhoto && wanted[cars[index].id] != nil && photos[cars[index].id] == nil {
            cars[index].hasPhoto = garage.photoURL(for: cars[index].id).map { FileManager.default.fileExists(atPath: $0.path) } ?? false
        }
        garage.replaceAll(cars)
        NotificationCenter.default.post(name: .redlineSyncApplied, object: nil)
    }

    // MARK: Changes from other iPhones

    /// iCloud reports files arriving from other iPhones here, with their change dates.
    private func startQuery() {
        guard query == nil else { return }
        let query = NSMetadataQuery()
        query.searchScopes = [NSMetadataQueryUbiquitousDataScope]
        query.predicate = NSPredicate(format: "%K LIKE '*'", NSMetadataItemFSNameKey)
        let center = NotificationCenter.default
        for name in [Notification.Name.NSMetadataQueryDidFinishGathering, .NSMetadataQueryDidUpdate] {
            observers.append(center.addObserver(forName: name, object: query, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.readQuery() }
            })
        }
        self.query = query
        query.start()
    }

    private func readQuery() {
        guard let query else { return }
        query.disableUpdates()
        var found: [String: String] = [:]
        for case let item as NSMetadataItem in query.results {
            guard let url = item.value(forAttribute: NSMetadataItemURLKey) as? URL,
                  let date = item.value(forAttribute: NSMetadataItemFSContentChangeDateKey) as? Date,
                  let stamp = SyncCodec.stamp(date) else { continue }
            let folderName = url.deletingLastPathComponent().lastPathComponent
            guard folderName == "trips" || folderName == "profile" else { continue }
            found["\(folderName)/\(url.lastPathComponent)"] = stamp
        }
        query.enableUpdates()
        guard found != known else { return }
        known = found
        requestPass(after: 2)
    }

    // MARK: Ledger

    private func loadLedger() -> SyncLedger? {
        guard let ledgerURL, let data = try? Data(contentsOf: ledgerURL) else { return nil }
        return try? JSONDecoder().decode(SyncLedger.self, from: data)
    }

    private func saveLedger(_ ledger: SyncLedger) {
        guard let ledgerURL, let data = try? JSONEncoder().encode(ledger) else { return }
        try? FileManager.default.createDirectory(at: ledgerURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: ledgerURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    private func removeLedger() {
        if let ledgerURL { try? FileManager.default.removeItem(at: ledgerURL) }
    }

    // MARK: Helpers

    private nonisolated static func background<Value: Sendable>(_ work: @escaping @Sendable () throws -> Value) async throws -> Value {
        try await Task.detached(priority: .utility) { try work() }.value
    }

    private nonisolated static func backgroundValue<Value: Sendable>(_ work: @escaping @Sendable () -> Value) async -> Value {
        await Task.detached(priority: .utility) { work() }.value
    }
}

private extension SyncSection {
    var title: String {
        switch self {
        case .places: "saved places"
        case .garage: "Garage"
        case .settings: "settings"
        }
    }
}

private extension Array {
    func chunked(_ size: Int) -> [[Element]] {
        stride(from: 0, to: count, by: size).map { Array(self[$0..<Swift.min($0 + size, count)]) }
    }
}
