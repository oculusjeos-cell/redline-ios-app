import CoreLocation
import Foundation
import Observation
import UserNotifications
import WatchConnectivity
import WatchKit

/// Redline on Apple Watch: follows guidance from the iPhone and taps the wrist before each turn.
/// While the phone's updates are fresh they are shown as they are. When they go quiet (the watch app is in the
/// background, or the phone is out of reach) the watch counts down to the phone's upcoming turns with its own GPS.
@MainActor @Observable
final class WatchModel: NSObject {
    private(set) var state = WatchNavState.idle
    /// The turn on screen and how far it is.
    private(set) var turn: WatchTurn?
    private(set) var meters: Double?
    /// The phone has not been heard from for a while during guidance.
    private(set) var phoneQuiet = false
    private(set) var isReachable = false

    @ObservationIgnored private var receivedAt = Date.distantPast
    @ObservationIgnored private var cues = WatchTurnCues()
    @ObservationIgnored private var tracker = WatchTurnTracker()
    @ObservationIgnored private var location: CLLocation?
    @ObservationIgnored private let locations = CLLocationManager()
    @ObservationIgnored private var locating = false
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var lastDestination = ""

    override init() {
        super.init()
        locations.delegate = self
        locations.desiredAccuracy = kCLLocationAccuracyBest
        locations.distanceFilter = 5
        locations.activityType = .automotiveNavigation
        UNUserNotificationCenter.current().delegate = self
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    var isGuiding: Bool { state.phase == .guiding || state.phase == .rerouting }

    func send(_ command: String) {
        let session = WCSession.default
        guard session.activationState == .activated, session.isReachable else { return }
        session.sendMessage(["command": command], replyHandler: nil, errorHandler: nil)
    }

    /// Asks the phone for its newest state, as when the app comes to the front.
    func refresh() {
        send("sync")
        evaluate(now: Date())
    }

    fileprivate func receive(_ new: WatchNavState) {
        let wasActive = state.isActive
        if new.destination != lastDestination || !new.isActive {
            tracker.reset()
            if !new.isActive { cues.reset() }
            lastDestination = new.destination
        }
        state = new
        receivedAt = Date()
        if new.phase == .guiding, !new.turnID.isEmpty { tracker.phoneIsAt(new.turnID, in: new.upcoming) }
        if new.isActive && new.phase != .arrived { startLocating() } else { stopLocating() }
        if new.isActive && !wasActive { startTicker() }
        if !new.isActive { stopTicker() }
        evaluate(now: Date())
    }

    /// Picks the turn and its distance from the phone when fresh, else from the watch's own GPS, and taps when due.
    private func evaluate(now: Date) {
        let fresh = now.timeIntervalSince(receivedAt) <= WatchTurnCues.freshSeconds
        phoneQuiet = state.isActive && state.phase != .arrived && !fresh
        if state.phase == .arrived {
            turn = nil
            meters = nil
            if let cue = cues.arrived(at: state.destination) { play(cue, title: "Arrived", body: state.destination) }
            return
        }
        guard state.phase == .guiding else {
            turn = nil
            meters = state.maneuverMeters
            return
        }
        let speed = max(0, location?.speed ?? 0)
        if fresh, let distance = state.maneuverMeters, let first = state.upcoming.first, first.id == state.turnID {
            turn = first
            meters = distance
        } else if let location, now.timeIntervalSince(location.timestamp) < 10,
                  let target = tracker.target(in: state.upcoming, latitude: location.coordinate.latitude,
                                              longitude: location.coordinate.longitude) {
            turn = target.turn
            meters = target.meters
        } else if fresh {
            turn = state.upcoming.first
            meters = state.maneuverMeters
        }
        guard let turn, let meters else { return }
        if let cue = cues.cue(turn: turn.id, symbol: turn.symbol, meters: meters, speed: speed) {
            play(cue, title: turn.instruction, body: WatchFormat.distance(meters))
        }
    }

    /// In front, the watch's own navigation taps: left and right feel different. In the background the system
    /// allows no taps from the app, so a short notification buzzes the wrist instead.
    private func play(_ cue: WatchTurnCues.Cue, title: String, body: String) {
        let device = WKInterfaceDevice.current()
        if WKApplication.shared().applicationState == .active {
            switch cue {
            case let .prepare(side), let .turn(side):
                let type: WKHapticType = side == -1 ? .navigationLeftTurn : side == 1 ? .navigationRightTurn : .navigationGenericManeuver
                device.play(type)
                if case .turn = cue {
                    // The turn itself repeats, so it is never mistaken for the heads-up.
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(700))
                        device.play(type)
                    }
                }
            case .arrived:
                device.play(.success)
            }
            return
        }
        let content = UNMutableNotificationContent()
        content.title = title
        if case .prepare = cue { content.body = body }
        content.sound = .default
        let request = UNNotificationRequest(identifier: "redline.turn", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    private func startTicker() {
        ticker?.cancel()
        ticker = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                self?.evaluate(now: Date())
            }
        }
    }

    private func stopTicker() {
        ticker?.cancel()
        ticker = nil
    }

    private func startLocating() {
        guard !locating else { return }
        switch locations.authorizationStatus {
        case .notDetermined:
            locations.requestWhenInUseAuthorization()
        case .authorizedWhenInUse, .authorizedAlways:
            locating = true
            locations.allowsBackgroundLocationUpdates = true
            locations.startUpdatingLocation()
        default:
            break
        }
    }

    private func stopLocating() {
        guard locating else { return }
        locating = false
        locations.stopUpdatingLocation()
        locations.allowsBackgroundLocationUpdates = false
        location = nil
    }
}

extension WatchModel: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: (any Error)?) {
        let context = session.receivedApplicationContext
        let reachable = session.isReachable
        Task { @MainActor in
            self.isReachable = reachable
            if let state = WatchNavState(message: context) { self.receive(state) }
            self.send("sync")
        }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        let reachable = session.isReachable
        Task { @MainActor in
            self.isReachable = reachable
            if reachable { self.send("sync") }
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        guard let state = WatchNavState(message: message) else { return }
        Task { @MainActor in self.receive(state) }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        guard let state = WatchNavState(message: applicationContext) else { return }
        Task { @MainActor in
            // A context can arrive after a newer live message: keep the newest.
            if state.sentAt >= self.state.sentAt { self.receive(state) }
        }
    }
}

extension WatchModel: CLLocationManagerDelegate {
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in
            if self.state.isActive && self.state.phase != .arrived { self.startLocating() }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let last = locations.last, last.horizontalAccuracy >= 0, last.horizontalAccuracy <= 65 else { return }
        Task { @MainActor in
            self.location = last
            self.evaluate(now: Date())
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: any Error) {}
}

extension WatchModel: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async
        -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}
