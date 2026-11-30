import Foundation

/// When the navigation Live Activity gets a new state. Fixes arrive every second; the activity needs far fewer.
/// A heartbeat keeps a stopped car's activity from going stale, and maneuver changes go out at once.
struct NavigationActivityPacing {
    typealias State = NavigationActivityAttributes.ContentState

    /// The system dims the activity once its state is this old.
    static let staleAfter: TimeInterval = 120
    static let heartbeat: TimeInterval = 60
    static let gap: TimeInterval = 15
    static let maneuverGap: TimeInterval = 3
    static let approachGap: TimeInterval = 5
    static let meters = 160.0
    static let arrivalShift: TimeInterval = 60
    /// Within this distance of the next maneuver, its countdown matters more than the totals.
    static let approach = 800.0
    /// Under this distance the island reads in feet (the banner's cutover), so the countdown steps finer and sooner.
    static let closeIn = 245.0
    static let closeInMeters = 30.0
    static let closeInGap: TimeInterval = 2

    private(set) var sent: State?
    private var sentAt: Date?

    /// Whether `state` should go out now. A state that goes out becomes the one compared against.
    mutating func shouldSend(_ state: State, at now: Date) -> Bool {
        var send = true
        if let sent, let sentAt {
            let elapsed = now.timeIntervalSince(sentAt)
            let maneuver = state.instruction != sent.instruction || state.symbol != sent.symbol
            let moved = abs(state.metersRemaining - sent.metersRemaining) >= Self.meters
                || abs(state.arrival.timeIntervalSince(sent.arrival)) >= Self.arrivalShift
            let closeIn = (state.maneuverMeters ?? .infinity) < Self.closeIn
            let approaching = state.maneuverMeters.map { next in
                next < Self.approach && abs(next - (sent.maneuverMeters ?? .infinity)) >= (closeIn ? Self.closeInMeters : Self.meters / 2)
            } ?? false
            // Paused, rerouting or arrived: the turn distance leaves the island as promptly as a new maneuver.
            let countdownGone = state.maneuverMeters == nil && sent.maneuverMeters != nil
            send = elapsed >= Self.heartbeat || ((maneuver || countdownGone) && elapsed >= Self.maneuverGap)
                || (approaching && elapsed >= (closeIn ? Self.closeInGap : Self.approachGap)) || (moved && elapsed >= Self.gap)
        }
        if send {
            sent = state
            sentAt = now
        }
        return send
    }
}
