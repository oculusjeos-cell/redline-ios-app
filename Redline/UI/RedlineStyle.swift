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

    private enum Section: Hashable { case map, trips, stats, atlas, settings }

    var body: some View {
        TabView(selection: $selectedTab) {
            NavigationScreen(hudHidden: $mapHUDHidden) { showingDashboard = true }
                .toolbar(mapHUDHidden ? .hidden : .visible, for: .tabBar)
                .tabItem { Label("Map", systemImage: "location.north.line") }
                .tag(Section.map)
            NavigationStack { TripHistoryView() }
                .tabItem { Label("Trips", systemImage: "list.bullet.rectangle") }
                .tag(Section.trips)
            NavigationStack { InsightsView() }
                .tabItem { Label("Stats", systemImage: "chart.bar.xaxis") }
                .tag(Section.stats)
            NavigationStack { AtlasView() }
                .tabItem { Label("Atlas", systemImage: "map") }
                .tag(Section.atlas)
            NavigationStack { SettingsView() }
                .tabItem { Label("Settings", systemImage: "gearshape") }
                .tag(Section.settings)
        }
        .tint(.redline)
        .onChange(of: selectedTab == .map && !showingDashboard, initial: true) { _, visible in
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
            .modifier(RecordingErrorAlert(drive: drive, active: true))
        }
        .modifier(RecordingErrorAlert(drive: drive, active: !showingDashboard))
    }
}

private struct RecordingErrorAlert: ViewModifier {
    let drive: DriveController
    let active: Bool

    func body(content: Content) -> some View {
        content
            .alert("Recording", isPresented: Binding(
                get: { active && drive.lastError != nil },
                set: { if !$0 { drive.clearError() } }
            )) {
                Button("OK") { drive.clearError() }
            } message: {
                Text(drive.lastError ?? "")
            }
    }
}
