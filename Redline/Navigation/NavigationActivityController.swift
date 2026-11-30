import ActivityKit
import Foundation

/// The navigation Live Activity: it starts with guidance, follows it from the background and ends on arrival or cancel.
/// ActivityKit calls run in order on one task chain, so a late update never lands after the end. Failures are ignored:
/// guidance never depends on the activity.
@MainActor
final class NavigationActivityController {
    typealias State = NavigationActivityAttributes.ContentState

    private let enabled: Bool
    private var activity: Activity<NavigationActivityAttributes>?
    private var pacing = NavigationActivityPacing()
    private var chain: Task<Void, Never>?
    /// A request the system refused is not retried on every fix; the next route tries again.
    private var refused = false

    init(enabled: Bool) {
        self.enabled = enabled
        guard enabled else { return }
        // An activity left by an earlier run that ended mid-route.
        let leftovers = Activity<NavigationActivityAttributes>.activities
        if !leftovers.isEmpty { enqueue { for old in leftovers { await old.end(nil, dismissalPolicy: .immediate) } } }
    }

    /// The last state shown, so gaps in the route data keep the figures already on screen.
    var lastState: State? { activity == nil ? nil : pacing.sent }

    /// Starts the activity, or updates it when the pacing allows.
    func show(destination: String, state: State, at now: Date = Date()) {
        guard enabled else { return }
        let content = ActivityContent(state: state, staleDate: now.addingTimeInterval(NavigationActivityPacing.staleAfter))
        if let running = activity {
            guard pacing.shouldSend(state, at: now) else { return }
            enqueue { await running.update(content) }
            return
        }
        guard !refused, ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        pacing = NavigationActivityPacing()
        do {
            activity = try Activity<NavigationActivityAttributes>.request(
                attributes: NavigationActivityAttributes(destination: destination), content: content, pushType: nil)
            _ = pacing.shouldSend(state, at: now)
        } catch {
            refused = true
        }
    }

    /// Ends the activity: an arrival stays on the Lock Screen for `dismissAfter` seconds, as long as the app
    /// shows its arrived state, and a cancel leaves at once. The Dynamic Island drops an ended activity at once.
    func end(arrived: Bool, at now: Date = Date(), dismissAfter: TimeInterval = DriveNavigation.arrivalHoldSeconds) {
        refused = false
        guard let activity else { return }
        self.activity = nil
        pacing = NavigationActivityPacing()
        let content: ActivityContent<State>? = arrived ? ActivityContent(state: State.arrived(at: now), staleDate: nil) : nil
        let policy: ActivityUIDismissalPolicy = arrived ? .after(now.addingTimeInterval(max(0, dismissAfter))) : .immediate
        enqueue { await activity.end(content, dismissalPolicy: policy) }
    }

    private func enqueue(_ work: @escaping @Sendable () async -> Void) {
        let previous = chain
        chain = Task {
            await previous?.value
            await work()
        }
    }
}
