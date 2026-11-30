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
                .preferredColorScheme(simulatorColorScheme)
                .onChange(of: phase, initial: true) { _, phase in
                    services.drive.sceneChanged(active: phase == .active)
                    services.navigation.sceneChanged(active: phase == .active)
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
        return true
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
        #if DEBUG && targetEnvironment(simulator)
        if fixture {
            try? PreviewDrives.seed(store)
            drive.showPreviewSpeed()
        }
        #endif
    }
}
