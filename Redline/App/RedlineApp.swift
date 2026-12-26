import CoreLocation
import SwiftUI
import UIKit

@main @MainActor
struct RedlineApp: App {
    @UIApplicationDelegateAdaptor(RedlineDelegate.self) private var delegate
    @Environment(\.scenePhase) private var phase
    private let services = RedlineServices.shared

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(services.store)
                .environment(services.drive)
                .environment(services.navigation)
                .environment(services.garage)
                .environment(services.obd)
                .environment(services.sync)
                .environment(services.music)
                .onOpenURL { DriveMode.shared.open(url: $0) }
                .preferredColorScheme(simulatorColorScheme)
                .onChange(of: phase, initial: true) { _, phase in
                    services.drive.sceneChanged(active: phase == .active)
                    services.navigation.sceneChanged(active: phase == .active)
                    if phase == .active { services.sync.sceneActive() }
                }
        }
    }

    private var simulatorColorScheme: ColorScheme? {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-RedlineDark") { return .dark }
        #endif
        return nil
    }
}

@MainActor
final class RedlineDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        RedlineServices.shared.drive.startServices()
        RedlineServices.shared.sync.start()
        return true
    }

    /// Portrait everywhere but in Drive mode, which is made for a phone lying in a mount.
    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        DriveMode.shared.orientations
    }

    func applicationProtectedDataDidBecomeAvailable(_ application: UIApplication) {
        RedlineServices.shared.drive.protectedDataAvailable()
    }
}

@MainActor
final class RedlineServices {
    static let shared = RedlineServices()
    let store: TripStore
    let drive: DriveController
    let navigation: DriveNavigation
    let garage: Garage
    /// One OBD adapter link for the whole app: the Garage sets it up, trips and routes read it.
    let obd = OBDAdapter()
    /// Optional iCloud sync after Sign in with Apple. Off until the driver signs in.
    let sync: CloudSync
    /// beatsnav's music, played in Drive mode.
    let music: DriveMusic
    private var syncObserver: (any NSObjectProtocol)?

    private init() {
        let fixture: Bool
        let recordsTrips: Bool
        #if DEBUG && targetEnvironment(simulator)
        let arguments = ProcessInfo.processInfo.arguments
        fixture = arguments.contains("-RedlineFixture") || arguments.contains("-RedlineNavigationFixture")
        // Live-map tests that are not about recording keep their simulated drives out of the shared library.
        recordsTrips = !arguments.contains("-RedlineRecordingOff") && !arguments.contains("-RedlineGuidanceFixture")
        #else
        fixture = false
        recordsTrips = true
        #endif
        store = TripStore(inMemory: fixture)
        drive = DriveController(store: store, fixture: fixture, recordsTrips: recordsTrips)
        navigation = DriveNavigation(drive: drive, fixture: fixture)
        if fixture {
            let suite = "redline.fixture.garage"
            let defaults = UserDefaults(suiteName: suite) ?? .standard
            defaults.removePersistentDomain(forName: suite)
            garage = Garage(defaults: defaults, folder: FileManager.default.temporaryDirectory.appendingPathComponent("FixtureGarage"))
        } else {
            garage = Garage()
        }
        sync = CloudSync(store: store, garage: garage, enabled: !fixture)
        music = DriveMusic(fixture: fixture || ProcessInfo.processInfo.arguments.contains("-RedlineMusicFixture"))
        store.onLibraryChange = { [weak sync] in sync?.libraryChanged() }
        // The route preview learns the driver's usual way to a place from their own saved drives.
        navigation.usualTrips = { [weak store] origin, destination in
            let drives = (try? await store?.drives(from: origin, to: destination)) ?? []
            return drives.map { $0.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) } }
        }
        let drive = drive, navigation = navigation
        navigation.onSpeaking { [weak music] in music?.voice(speaking: $0) }
        // Preferences iCloud sync brought from another iPhone take effect at once.
        syncObserver = NotificationCenter.default.addObserver(forName: .redlineSyncApplied, object: nil, queue: .main) { [weak drive, weak navigation] _ in
            MainActor.assumeIsolated {
                navigation?.reloadSyncedPreferences()
                drive?.vehicle.reloadStoredName()
            }
        }
        AlongRouteSearch.fuelGrade = { [weak garage] in garage?.defaultCar?.pumpGrade ?? .regular }
        // Pause, Resume and End from the watch.
        WatchLink.shared.onCommand = { [weak navigation] command in
            guard let navigation else { return }
            switch command {
            case "pause": navigation.pauseGuidance()
            case "resume": navigation.resumeGuidance()
            case "end": navigation.endTrip()
            default: break
            }
        }
        let obd = obd, garage = garage
        drive.carData = { [weak obd] in obd?.liveSnapshot }
        obd.onSnapshot = { [weak drive, weak obd, weak garage] snapshot in
            drive?.carUpdated(snapshot)
            if let id = obd?.connectedID { garage?.record(vin: obd?.vin, odometerKm: snapshot.odometerKm, adapter: id) }
        }
        // A linked adapter reconnects on launch, quietly: Bluetooth access was given when it was linked.
        if !fixture, let id = garage.linkedCar?.adapterID { obd.scan(connectingTo: id) }
        #if DEBUG && targetEnvironment(simulator)
        if fixture {
            try? PreviewDrives.seed(store)
            drive.showPreviewSpeed()
        }
        #endif
    }
}
