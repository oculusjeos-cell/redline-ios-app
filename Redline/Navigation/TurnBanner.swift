import Foundation

/// What the turn banner says, for the map screen and Drive mode alike.
extension DriveNavigation {
    func bannerWords(hasFix: Bool) -> String {
        if hasArrived { return "You have arrived" }
        if isPaused { return "Guidance paused" }
        if isRerouting { return "Finding a new route" }
        if !hasFix { return "Waiting for GPS" }
        return nextInstruction ?? "Continue along the route"
    }

    func bannerSymbol(hasFix: Bool) -> String {
        if hasArrived { return "flag.checkered" }
        if isPaused { return "pause.fill" }
        if !hasFix { return "location.slash" }
        return nextManeuverSymbol ?? "arrow.up"
    }

    /// The step after the one the banner shows, when it is within about a mile of it.
    var stepAfterNext: NavigationManeuver? {
        guard let route = selectedRoute, let current = nextInstruction else { return nil }
        let progress = routeProgress ?? 0
        let steps = route.maneuvers
        guard let index = steps.indices.first(where: {
            steps[$0].meters >= max(8, progress - 12) && steps[$0].instruction == current
        }), index + 1 < steps.count else { return nil }
        let next = steps[index + 1]
        guard !next.instruction.isEmpty, next.meters - steps[index].meters <= 1_600 else { return nil }
        return next
    }
}
