import AppIntents
import Foundation

// Siri and Shortcuts for the drive: "Add a gas stop in Redline", "Share my ETA with Redline",
// "When do I get there in Redline". They act on the route being driven, hands free, and answer in a few words.

/// The kinds of stop Siri can add along the route.
enum StopKindOption: String, AppEnum {
    case gas, food, coffee, charger, restroom, groceries

    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Stop")
    static let caseDisplayRepresentations: [StopKindOption: DisplayRepresentation] = [
        .gas: DisplayRepresentation(title: "gas", synonyms: ["gas station", "fuel", "petrol"]),
        .food: DisplayRepresentation(title: "food", synonyms: ["restaurant", "lunch", "dinner"]),
        .coffee: DisplayRepresentation(title: "coffee", synonyms: ["coffee shop", "cafe"]),
        .charger: DisplayRepresentation(title: "charging", synonyms: ["EV charger", "charger"]),
        .restroom: DisplayRepresentation(title: "restroom", synonyms: ["bathroom", "rest stop"]),
        .groceries: DisplayRepresentation(title: "grocery", synonyms: ["groceries", "grocery store"]),
    ]

    /// The along-route search kind it means.
    var kindTitle: String {
        switch self {
        case .gas: "Gas Stations"
        case .food: "Restaurants"
        case .coffee: "Coffee"
        case .charger: "EV Chargers"
        case .restroom: "Restrooms"
        case .groceries: "Groceries"
        }
    }
}

/// Adds the best stop of a kind on the road ahead: the one that adds the least time, or for gas with prices,
/// the cheapest that adds at most a few minutes more than the quickest.
struct AddStopAlongRouteIntent: AppIntent {
    static let title: LocalizedStringResource = "Add a Stop Along the Route"
    static let description = IntentDescription("Adds a stop on the road ahead of your Redline route.")
    static let openAppWhenRun = false

    @Parameter(title: "Stop", default: .gas)
    var kind: StopKindOption

    static var parameterSummary: some ParameterSummary { Summary("Add a \(\.$kind) stop") }

    /// For gas, a cheaper station is worth this much more time than the quickest one.
    static let cheaperWorthSeconds: TimeInterval = 5 * 60

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let navigation = RedlineServices.shared.navigation
        guard navigation.isNavigating, let route = navigation.selectedRoute else {
            return .result(dialog: "Start a route in Redline first.")
        }
        guard navigation.canAddStop else { return .result(dialog: "This route already has its most stops.") }
        guard let nearby = NearbyKind.all.first(where: { $0.title == kind.kindTitle }) else {
            return .result(dialog: "Redline can't search for that.")
        }
        let along = AlongRouteSearch()
        along.search(nearby, on: route, from: navigation.routeProgress ?? 0, fixture: navigation.searchesFixture)
        let deadline = Date().addingTimeInterval(20)
        while along.isSearching, Date() < deadline { try await Task.sleep(for: .milliseconds(250)) }
        // Prices and timed detours land a moment after the list.
        if kind == .gas { try await Task.sleep(for: .seconds(2)) }
        guard let best = Self.best(along.results) else {
            return .result(dialog: "I couldn't find \(nearby.single.lowercased()) along your route.")
        }
        navigation.addStop(best.place)
        let minutes = max(1, Int((best.added / 60).rounded()))
        let price = best.price.map { ", \($0.text) a gallon" } ?? ""
        return .result(dialog: "Added \(best.place.title). It adds about \(minutes) min\(price).")
    }

    static func best(_ results: [AlongRouteSearch.Result]) -> AlongRouteSearch.Result? {
        guard let quickest = results.min(by: { $0.added < $1.added }) else { return nil }
        let priced = results.filter { $0.price != nil && $0.added <= quickest.added + cheaperWorthSeconds }
        return priced.min { ($0.price?.dollars ?? .infinity) < ($1.price?.dollars ?? .infinity) } ?? quickest
    }
}

/// Opens the share sheet with the arrival time and a map link.
struct ShareETAIntent: AppIntent {
    static let title: LocalizedStringResource = "Share ETA"
    static let description = IntentDescription("Shares your arrival time from your Redline route.")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let navigation = RedlineServices.shared.navigation
        guard navigation.isNavigating else { return .result(dialog: "Start a route in Redline first.") }
        ShareETA.shared.ask()
        return .result(dialog: "Choose who to send it to.")
    }
}

/// Says when the route arrives, how long and how far is left.
struct ArrivalTimeIntent: AppIntent {
    static let title: LocalizedStringResource = "Arrival Time"
    static let description = IntentDescription("Tells you when you'll arrive on your Redline route.")
    static let openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let navigation = RedlineServices.shared.navigation
        guard navigation.isNavigating, let arrival = navigation.estimatedArrival else {
            return .result(dialog: "There's no route right now.")
        }
        let time = arrival.formatted(date: .omitted, time: .shortened)
        let minutes = max(1, Int((arrival.timeIntervalSinceNow / 60).rounded()))
        let left = navigation.distanceRemaining.map { ", \(TelemetryFormat.distance($0)) miles to go" } ?? ""
        let place = navigation.destination?.title ?? "your destination"
        return .result(dialog: "You'll reach \(place) at \(time), in \(minutes) min\(left).")
    }
}

struct PauseGuidanceIntent: AppIntent {
    static let title: LocalizedStringResource = "Pause Guidance"
    static let openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let navigation = RedlineServices.shared.navigation
        guard navigation.isNavigating else { return .result(dialog: "There's no route right now.") }
        if navigation.isPaused {
            navigation.resumeGuidance()
            return .result(dialog: "Guidance resumed.")
        }
        navigation.pauseGuidance()
        return .result(dialog: "Guidance paused.")
    }
}

struct EndRouteIntent: AppIntent {
    static let title: LocalizedStringResource = "End Route"
    static let openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let navigation = RedlineServices.shared.navigation
        guard navigation.isNavigating else { return .result(dialog: "There's no route right now.") }
        navigation.endTrip()
        return .result(dialog: "Route ended.")
    }
}

/// Opens Drive mode. An automation on the car's Bluetooth runs it, because iOS lets no app open itself.
struct OpenDriveModeIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Drive Mode"
    static let description = IntentDescription("Opens the big driving screen with the map and your beatsnav music.")
    static let openAppWhenRun = true

    @Parameter(title: "Play Music", default: false)
    var playsMusic: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Open Drive Mode") { \.$playsMusic }
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        DriveMode.shared.open(playing: playsMusic)
        return .result()
    }
}

struct RedlineShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: OpenDriveModeIntent(), phrases: [
            "Open Drive Mode in \(.applicationName)",
            "\(.applicationName) Drive Mode",
            "Start driving with \(.applicationName)",
        ], shortTitle: "Drive Mode", systemImageName: "steeringwheel")
        AppShortcut(intent: AddStopAlongRouteIntent(), phrases: [
            "Add a \(\.$kind) stop in \(.applicationName)",
            "Add a \(\.$kind) stop with \(.applicationName)",
            "Find \(\.$kind) on my \(.applicationName) route",
            "\(.applicationName) add a \(\.$kind) stop",
            "Add a gas stop in \(.applicationName)",
        ], shortTitle: "Add Stop", systemImageName: "fuelpump.fill")
        AppShortcut(intent: ShareETAIntent(), phrases: [
            "Share my ETA with \(.applicationName)",
            "Share my ETA in \(.applicationName)",
            "\(.applicationName) share my ETA",
        ], shortTitle: "Share ETA", systemImageName: "square.and.arrow.up")
        AppShortcut(intent: ArrivalTimeIntent(), phrases: [
            "When do I get there in \(.applicationName)",
            "What's my ETA in \(.applicationName)",
            "\(.applicationName) when do I arrive",
        ], shortTitle: "Arrival Time", systemImageName: "clock")
        AppShortcut(intent: PauseGuidanceIntent(), phrases: [
            "Pause \(.applicationName)",
            "Pause guidance in \(.applicationName)",
            "Resume \(.applicationName)",
        ], shortTitle: "Pause Guidance", systemImageName: "pause.fill")
        AppShortcut(intent: EndRouteIntent(), phrases: [
            "End my route in \(.applicationName)",
            "\(.applicationName) end route",
        ], shortTitle: "End Route", systemImageName: "stop.fill")
    }
}
