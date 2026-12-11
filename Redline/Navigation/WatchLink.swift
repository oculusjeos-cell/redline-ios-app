import CoreLocation
import Foundation
import WatchConnectivity

/// Keeps Redline on Apple Watch in step with guidance on the iPhone. Live messages go while the watch app runs;
/// the latest state also rides in the application context, so the watch app opens on the current turn.
/// Guidance never depends on the watch: every failure is ignored.
@MainActor
final class WatchLink: NSObject {
    static let shared = WatchLink()

    private var session: WCSession?
    private var pacing = WatchNavPacing()
    private var contextSentAt = Date.distantPast
    private var latest = WatchNavState.idle

    /// Set by the app: what a tap on the watch asks the phone to do.
    var onCommand: ((String) -> Void)?

    override private init() {
        super.init()
        guard WCSession.isSupported() else { return }
        var underTest = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        #if DEBUG && targetEnvironment(simulator)
        underTest = underTest || ProcessInfo.processInfo.arguments.contains { $0.hasPrefix("-Redline") }
        #endif
        guard !underTest else { return }
        let session = WCSession.default
        session.delegate = self
        session.activate()
        self.session = session
    }

    /// Sends `state` when the pacing allows. The idle and arrived states always go out.
    func send(_ state: WatchNavState) {
        latest = state
        guard let session, session.activationState == .activated, session.isPaired, session.isWatchAppInstalled else { return }
        let now = Date()
        let always = state.phase == .idle || state.phase == .arrived
        guard always || pacing.shouldSend(state, at: now) else { return }
        if always { pacing = WatchNavPacing() }
        let message = state.message()
        if session.isReachable {
            session.sendMessage(message, replyHandler: nil, errorHandler: nil)
        }
        // The context keeps only the newest state; a few seconds apart is plenty for a watch app that opens later.
        if always || now.timeIntervalSince(contextSentAt) >= 5 {
            contextSentAt = now
            try? session.updateApplicationContext(message)
        }
    }

    /// The watch state for what guidance shows now.
    static func state(for navigation: DriveNavigation, at now: Date = Date()) -> WatchNavState {
        let destination = navigation.destination?.title ?? "Destination"
        if navigation.hasArrived && !navigation.isNavigating {
            return WatchNavState(phase: .arrived, destination: destination, instruction: "Arrived",
                                 symbol: "flag.checkered", arrival: now, metersRemaining: 0, turnID: "arrived", sentAt: now)
        }
        guard navigation.isNavigating, let route = navigation.selectedRoute else {
            return WatchNavState(phase: .idle, destination: "", instruction: "", symbol: "arrow.up", turnID: "", sentAt: now)
        }
        let phase: WatchNavState.Phase = navigation.isPaused ? .paused : (navigation.isRerouting ? .rerouting : .guiding)
        var state = WatchNavState(phase: phase, destination: destination,
                                  instruction: navigation.isPaused ? "Guidance paused" : navigation.nextInstruction ?? "Follow the route",
                                  symbol: navigation.isPaused ? "pause.circle" : navigation.nextManeuverSymbol ?? "arrow.up",
                                  maneuverMeters: navigation.isPaused ? nil : navigation.distanceToManeuver,
                                  arrival: navigation.estimatedArrival, metersRemaining: navigation.distanceRemaining,
                                  speedLimitMPH: navigation.speedLimit?.signMPH, turnID: "", sentAt: now)
        if phase == .guiding, let progress = navigation.routeProgress, let ahead = navigation.distanceToManeuver {
            // The maneuver's own place on the route, so the turn's id holds steady from fix to fix.
            let estimate = progress + ahead
            let along = route.maneuvers.min { abs($0.meters - estimate) < abs($1.meters - estimate) }
                .flatMap { abs($0.meters - estimate) < 60 ? $0.meters : nil } ?? estimate
            if let coordinate = route.geometry.coordinate(at: along) {
                state.maneuverLatitude = coordinate.latitude
                state.maneuverLongitude = coordinate.longitude
                // The same turn keeps its id through a reroute that leads to it, so the wrist taps once.
                state.turnID = WatchTurn.id(latitude: coordinate.latitude, longitude: coordinate.longitude, symbol: state.symbol)
                state.upcoming = [WatchTurn(id: state.turnID, instruction: state.instruction, symbol: state.symbol,
                                            latitude: coordinate.latitude, longitude: coordinate.longitude)]
            }
            let later = route.maneuvers.filter { $0.meters > along + 20 }
            if let then = later.first, then.meters - along < 400 { state.thenSymbol = then.symbol }
            for maneuver in later.prefix(12) {
                guard let point = route.geometry.coordinate(at: maneuver.meters) else { continue }
                state.upcoming.append(WatchTurn(id: WatchTurn.id(latitude: point.latitude, longitude: point.longitude, symbol: maneuver.symbol),
                                                instruction: maneuver.instruction, symbol: maneuver.symbol,
                                                latitude: point.latitude, longitude: point.longitude))
            }
        }
        return state
    }
}

extension WatchLink: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: (any Error)?) {
        Task { @MainActor in
            guard activationState == .activated else { return }
            self.pacing = WatchNavPacing()
            self.send(self.latest)
        }
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}

    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        // A new watch was paired: talk to it.
        session.activate()
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        guard session.isReachable else { return }
        Task { @MainActor in
            self.pacing = WatchNavPacing()
            self.send(self.latest)
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        guard let command = message["command"] as? String else { return }
        Task { @MainActor in
            if command == "sync" {
                self.pacing = WatchNavPacing()
                self.send(self.latest)
            } else {
                self.onCommand?(command)
            }
        }
    }
}
