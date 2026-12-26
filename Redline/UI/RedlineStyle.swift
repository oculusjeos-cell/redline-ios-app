import SwiftUI

extension Color {
    static let redline = Color("AccentColor")
    static let instrumentRed = Color(red: 1, green: 0.29, blue: 0.25)
}

enum TelemetryFormat {
    static func mph(_ metersPerSecond: Double) -> Double {
        metersPerSecond * 2.236_936_29
    }

    static func miles(_ meters: Double) -> Double {
        meters / 1_609.344
    }

    static func feet(_ meters: Double) -> String {
        (meters / 0.3048).formatted(.number.precision(.fractionLength(0)))
    }

    static func speed(_ metersPerSecond: Double, precision: Int = 0) -> String {
        mph(metersPerSecond).formatted(.number.precision(.fractionLength(precision)))
    }

    static func distance(_ meters: Double) -> String {
        miles(meters).formatted(.number.precision(.fractionLength(1)))
    }

    /// Whole hours, minutes past the hour and total whole seconds of a span, or nil when it cannot be shown.
    static func clock(_ seconds: TimeInterval) -> (hours: Int, minutes: Int, total: Int)? {
        guard seconds.isFinite, seconds < Double(Int.max) else { return nil }
        let total = Int(max(0, seconds))
        return (total / 3_600, total / 60 % 60, total)
    }

    static func duration(_ seconds: TimeInterval, includeSeconds: Bool = false) -> String {
        guard let (hours, minutes, time) = clock(seconds) else { return "Unavailable" }
        if includeSeconds {
            let tail = String(format: "%02d:%02d", minutes, time % 60)
            return hours == 0 ? tail : "\(hours):\(tail)"
        }
        return hours == 0 ? "\(minutes) min" : "\(hours) h \(minutes) min"
    }
}

// Surfaces, readouts and controls live in CockpitKit.swift.

struct RootView: View {
    @Environment(DriveController.self) private var drive
    @Environment(DriveNavigation.self) private var navigation
    @State private var selectedTab = Section.map
    @State private var showingDashboard = false
    @State private var mapHUDHidden = false
    /// Carries a place between the Map and Trips: Directions one way, a place's trips the other.
    @State private var places = PlaceRouter()
    @State private var tripsPath = NavigationPath()
    @Bindable private var driveMode = DriveMode.shared
    @Environment(\.scenePhase) private var phase

    private enum Section: Hashable { case map, trips, stats, garage, settings }

    private var drivingRoute: Bool { navigation.isNavigating && !navigation.hasArrived && !navigation.isPaused }

    var body: some View {
        TabView(selection: $selectedTab) {
            NavigationScreen(hudHidden: $mapHUDHidden) { showingDashboard = true }
                // While a route is driven the map has the whole screen. Paused or arrived, the tabs are back.
                .toolbar(mapHUDHidden || drivingRoute ? .hidden : .visible, for: .tabBar)
                .tabItem { Label("Map", systemImage: "location.north.line.fill") }
                .tag(Section.map)
            NavigationStack(path: $tripsPath) { TripHistoryView() }
                .tabItem { Label("Trips", systemImage: "point.topleft.down.to.point.bottomright.curvepath.fill") }
                .tag(Section.trips)
            NavigationStack { InsightsView() }
                .tabItem { Label("Stats", systemImage: "trophy.fill") }
                .tag(Section.stats)
            NavigationStack { GarageView() }
                .tabItem { Label("Garage", systemImage: "car.side.fill") }
                .tag(Section.garage)
            NavigationStack { SettingsView() }
                .tabItem { Label("Settings", systemImage: "gearshape.fill") }
                .tag(Section.settings)
        }
        .tint(.redline)
        .environment(places)
        // Directions on a place in Trips: the Map tab shows and lays the routes.
        .onChange(of: places.destination?.id) { _, id in
            if id != nil { selectedTab = .map }
        }
        // "N trips here" on a place card: Trips opens on that place alone.
        .onChange(of: places.trips) { _, _ in
            guard let route = places.takeTrips() else { return }
            tripsPath = NavigationPath([route])
            selectedTab = .trips
        }
        .onChange(of: driveMode.isOn || (selectedTab == .map && !showingDashboard), initial: true) { _, visible in
            navigation.setMapVisible(visible)
        }
        .onChange(of: showingDashboard, initial: true) { _, visible in
            drive.setDashboardVisible(visible)
        }
        .fullScreenCover(isPresented: $showingDashboard) {
            NavigationStack {
                DriveView()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { showingDashboard = false }
                                .accessibilityIdentifier("navigation.dashboardDone")
                        }
                    }
            }
            .tint(.redline)
            .modifier(DriveErrorAlert(drive: drive, active: true))
        }
        .modifier(DriveErrorAlert(drive: drive, active: !showingDashboard && !driveMode.isOn))
        .modifier(DriveModeCover(driveMode: driveMode, showingDashboard: $showingDashboard, inCar: inCar && phase == .active,
                                 navigating: navigation.isNavigating))
    }

    /// The learned car, and not just any headphones, is on the audio route.
    private var inCar: Bool {
        guard let name = drive.vehicle.name, let connected = drive.vehicle.connectedName else { return false }
        return name.caseInsensitiveCompare(connected) == .orderedSame
    }
}

private struct DriveErrorAlert: ViewModifier {
    let drive: DriveController
    let active: Bool

    func body(content: Content) -> some View {
        content
            .alert("Redline", isPresented: Binding(
                get: { active && drive.lastError != nil },
                set: { if !$0 { drive.clearError() } }
            )) {
                Button("OK") { drive.clearError() }
            } message: {
                Text(drive.lastError ?? "")
            }
    }
}
