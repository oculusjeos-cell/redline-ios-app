import CoreLocation
import Foundation

/// A new response is not proof that the car joined its route. Keep the normal retry backoff until
/// precise matched fixes confirm the replacement generation; even then, requests stay at least 8 s apart.
struct NavigationRerouteGate {
    /// Shortest wait between two reroute requests that have not rejoined. Short enough that a second wrong
    /// turn gets a fresh route quickly, long enough that a bad stretch of GPS cannot loop requests.
    static let hold: TimeInterval = 12
    private(set) var nextRequestAt = Date.distantPast
    private var requestedAt: Date?
    private var awaitingRejoin: UUID?

    func permitsRequest(at now: Date) -> Bool { now >= nextRequestAt }

    mutating func requested(at now: Date) {
        requestedAt = now
        nextRequestAt = now.addingTimeInterval(Self.hold)
        awaitingRejoin = nil
    }

    mutating func replaced(with generation: UUID) { awaitingRejoin = generation }

    mutating func matched(generation: UUID, confident: Bool, at now: Date) {
        guard confident, awaitingRejoin == generation, let requestedAt else { return }
        nextRequestAt = min(nextRequestAt, max(now, requestedAt.addingTimeInterval(8)))
        awaitingRejoin = nil
    }

    /// Resume or a deliberate preference edit can retry a cancelled request, without evading the floor.
    mutating func invalidated(at now: Date) {
        awaitingRejoin = nil
        nextRequestAt = requestedAt.map { max(now, $0.addingTimeInterval(8)) } ?? .distantPast
    }

    mutating func reset() { self = Self() }
}

/// Progress along the active route from accepted GPS fixes.
///
/// Progress is a confirmed distance along the route. It only moves forward, and only as far as the time
/// since the last accepted fix and the speed allow. A fix that matches far ahead, after a gap, a weak fix
/// or a pause, is held as a candidate until a second fix agrees, so one false fix can skip neither a
/// maneuver nor any road the car has not driven. The search window never reaches back more than a short
/// jitter margin, so a loop that passes an earlier part of the route cannot pull progress backwards.
struct RouteProgressTracker {
    struct Snapshot {
        /// Confirmed meters along the route.
        let progress: Double
        let next: NavigationManeuver
        let distanceToNext: Double
        let arrived: Bool
        let match: NavigationLine.Match
        /// The fix lies on the route closely enough to draw the car on it.
        let confident: Bool
    }

    enum Result {
        case waiting
        case matched(Snapshot)
        case reroute
        /// Close to the drivable arrival point but off the line, as when turning into a car park.
        case arrivedNearby
    }

    private(set) var progress = 0.0
    private(set) var isOnRoute = false
    private(set) var paused = false
    private var nextIndex = 0
    private var lastFix: Date?
    private var lastAccepted: Date?
    private var offRouteSince: Date?
    private var offRouteFixes = 0
    private var onRouteStreak = 0
    /// Needs a second agreeing fix before progress can jump: first fix, after a gap, after a pause.
    private var rejoining = true
    private var candidate: (meters: Double, time: Date)?
    private var nearEndSince: Date?
    private var nearEndFixes = 0
    private var parkedSince: Date?
    private var besideEndSince: Date?
    /// A car held still close to the end, but short of the drivable point, as at a house the map places
    /// a little off. It arrives after a longer wait than parking at the end itself.
    private var stoppedNearEndSince: Date?
    /// Weak fixes that all put the car far from the route, as on a wrong road with poor reception.
    private var weakFarSince: Date?
    private var weakFarFixes = 0
    private var departure: (anchor: NavigationPosition, offset: Double, last: Date, fixes: Int)?
    var departureStartedAt: Date? { departure?.anchor.timestamp ?? offRouteSince }

    /// Freezes progress. Fixes are ignored until `resume()`.
    mutating func pause() {
        paused = true
        resetTransient()
    }

    /// Picks up where the route was paused. The next fixes re-match over a wider stretch ahead.
    mutating func resume() {
        paused = false
        resetTransient()
        rejoining = true
        lastAccepted = nil
    }

    private mutating func resetTransient() {
        departure = nil
        isOnRoute = false
        offRouteSince = nil
        offRouteFixes = 0
        onRouteStreak = 0
        candidate = nil
        nearEndSince = nil
        nearEndFixes = 0
        parkedSince = nil
        besideEndSince = nil
        stoppedNearEndSince = nil
        weakFarSince = nil
        weakFarFixes = 0
    }

    mutating func process(_ position: NavigationPosition, on route: DrivingRoute) -> Result {
        guard !paused, route.geometry.length > 0 else { return .waiting }
        guard lastFix.map({ $0 < position.timestamp }) ?? true else { return .waiting }
        lastFix = position.timestamp
        // A weak fix says nothing about the route. It neither moves progress nor counts as leaving it.
        guard (0...35).contains(position.horizontalAccuracy) else {
            departure = nil
            return weakFix(position, on: route)
        }
        weakFarSince = nil
        weakFarFixes = 0

        let line = route.geometry
        let elapsed = lastAccepted.map { max(0, position.timestamp.timeIntervalSince($0)) } ?? 0
        if elapsed > 25 { rejoining = true }
        let speed = max(position.speedMPS, 0)
        // Distance the car could plausibly have covered since the last accepted fix.
        let reach = max(60, max(speed, 8) * min(elapsed, 25) * 1.6 + 30 + position.horizontalAccuracy)
        let back = max(0, progress - 40)
        let ahead = min(line.length, progress + (rejoining ? max(reach, 2_000) : reach))
        let threshold = max(42, position.horizontalAccuracy * 1.7)
        var match = line.match(position.coordinate, meters: min(back, ahead)...ahead, heading: position.heading)
        if rejoining, ahead < line.length, match.map({ $0.offsetFromLine > threshold }) ?? true {
            // After a pause or a long gap the car can be anywhere further on. The rest of the route is searched,
            // and a find still needs a second agreeing fix below before progress moves.
            match = relocation(position, on: line, from: ahead, threshold: threshold) ?? match
        }
        let headingAgrees = match.flatMap { m in position.heading.map { NavigationLine.angle($0, m.heading) <= 100 } } ?? true

        // A missed turn can still match the incoming edge clamped at the corner. Its course agrees and it
        // stays inside the 42 m uncertainty corridor for several seconds. Three precise fixes moving away
        // from the actual route and against its upcoming direction confirm that different branch sooner.
        if let match, let evidence = branchDeparture(position, match: match, line: line,
                                                     window: min(back, ahead)...ahead) {
            isOnRoute = false
            onRouteStreak = 0
            candidate = nil
            if case .reroute = evidence { return evidence }
            // Strong evidence can confirm sooner, but never suspend the original sustained-departure
            // fallback when the ordinary route matcher already rejects this fix.
            if match.offsetFromLine <= threshold, headingAgrees || speed < 5 { return .waiting }
        }

        guard let match, match.offsetFromLine <= threshold, headingAgrees || speed < 5 else {
            return offRoute(position, route: route)
        }

        let advance = match.distanceAlong - progress
        if advance > reach {
            // Too far ahead to accept from one fix. A second fix that agrees confirms it.
            if let held = candidate {
                let gap = max(0, position.timestamp.timeIntervalSince(held.time))
                let since = match.distanceAlong - held.meters
                let plausible = max(40, max(speed, 8) * gap * 1.6 + 30 + position.horizontalAccuracy)
                if since >= -25 && since <= plausible {
                    candidate = nil
                    return accept(match, position: position, route: route, confirmedJump: true)
                }
            }
            candidate = (match.distanceAlong, position.timestamp)
            isOnRoute = false
            onRouteStreak = 0
            return .waiting
        }
        candidate = nil
        return accept(match, position: position, route: route, confirmedJump: false)
    }

    private mutating func branchDeparture(_ position: NavigationPosition, match: NavigationLine.Match,
                                         line: NavigationLine, window: ClosedRange<Double>) -> Result? {
        let minimum = max(12, position.horizontalAccuracy * 1.5)
        guard line.length - progress > 150, (0...12).contains(position.horizontalAccuracy),
              position.speedMPS >= 2, let heading = position.heading, (0..<360).contains(heading),
              match.offsetFromLine >= minimum,
              let nearest = line.match(position.coordinate, meters: window), nearest.offsetFromLine >= minimum,
              let aheadHeading = line.heading(at: min(line.length, nearest.distanceAlong + 18)),
              NavigationLine.angle(heading, aheadHeading) >= 55 else {
            departure = nil
            return nil
        }
        if let held = departure, (0...3).contains(position.timestamp.timeIntervalSince(held.last)) {
            departure = (held.anchor, held.offset, position.timestamp, held.fixes + 1)
        } else {
            departure = (position, nearest.offsetFromLine, position.timestamp, 1)
        }
        guard let held = departure, held.fixes >= 3,
              position.timestamp.timeIntervalSince(held.anchor.timestamp) >= 2,
              NavigationLine.distance(held.anchor.coordinate, position.coordinate) >= max(12, max(held.anchor.horizontalAccuracy, position.horizontalAccuracy) * 2),
              nearest.offsetFromLine - held.offset >= max(8, position.horizontalAccuracy),
              let course = NavigationLine.heading(from: held.anchor.coordinate, to: position.coordinate),
              NavigationLine.angle(course, heading) <= 30 else { return .waiting }
        return .reroute
    }

    /// The car's place on the route beyond the normal window. Only a precise fix with a course that agrees
    /// with the road counts. Where the route passes the same road more than once, as on a loop, the earliest
    /// pass is taken, so a relocation never skips a stretch the car has not driven.
    private func relocation(_ position: NavigationPosition, on line: NavigationLine, from start: Double,
                            threshold: Double) -> NavigationLine.Match? {
        guard position.horizontalAccuracy <= 20, let heading = position.heading,
              var found = line.match(position.coordinate, meters: start...line.length, heading: heading),
              found.offsetFromLine <= threshold, NavigationLine.angle(heading, found.heading) <= 45 else { return nil }
        while found.distanceAlong - 150 > start + 1,
              let earlier = line.match(position.coordinate, meters: start...(found.distanceAlong - 150), heading: heading),
              earlier.offsetFromLine <= threshold, NavigationLine.angle(heading, earlier.heading) <= 45 {
            found = earlier
        }
        return found
    }

    private mutating func accept(_ match: NavigationLine.Match, position: NavigationPosition, route: DrivingRoute,
                                 confirmedJump: Bool) -> Result {
        let line = route.geometry
        offRouteSince = nil
        offRouteFixes = 0
        isOnRoute = true
        rejoining = false
        lastAccepted = position.timestamp
        onRouteStreak += 1
        // Measurement jitter can match slightly behind. Progress and issued steps stay monotonic.
        progress = max(progress, match.distanceAlong)

        let remaining = max(0, line.length - progress)
        let endDistance = route.arrivalCoordinate.map { NavigationLine.distance($0, position.coordinate) } ?? .infinity
        let accuracy = position.horizontalAccuracy
        let arrived = arrivalHeld(remaining: remaining, endDistance: endDistance, position: position,
                                  offset: match.offsetFromLine)

        while let maneuver = route.maneuvers[safe: nextIndex], maneuver.meters < progress - 12 || maneuver.meters < 8 {
            nextIndex += 1
        }
        let next = route.maneuvers[safe: nextIndex]
            ?? NavigationManeuver(instruction: "Arrive at your destination", meters: line.length, symbol: "flag.checkered", isArrival: true)
        let headingClose = position.heading.map { NavigationLine.angle($0, match.heading) <= 35 } ?? (position.speedMPS < 3)
        let confident = !confirmedJump && onRouteStreak >= 2 && accuracy <= 20 && headingClose
            && match.offsetFromLine <= max(12, min(20, accuracy * 1.5))
        return .matched(Snapshot(progress: progress, next: next, distanceToNext: max(0, next.meters - progress),
                                 arrived: arrived, match: match, confident: confident))
    }

    /// Arrival needs the car at the drivable arrival point by route progress and by distance, held over
    /// more than one fix. A car that stops just short of the end, as at a kerb, arrives after a short wait.
    private mutating func arrivalHeld(remaining: Double, endDistance: Double, position: NavigationPosition,
                                      offset: Double) -> Bool {
        let accuracy = position.horizontalAccuracy
        let reached = accuracy <= 25 && remaining <= max(25, accuracy + 10) && endDistance <= max(30, accuracy * 1.5 + 10)
        if reached {
            if nearEndSince == nil { nearEndSince = position.timestamp }
            nearEndFixes += 1
        } else {
            nearEndSince = nil
            nearEndFixes = 0
        }
        let parked = accuracy <= 25 && position.speedMPS < 1.5 && remaining <= 80 && endDistance <= 90
        if parked {
            if parkedSince == nil { parkedSince = position.timestamp }
        } else {
            parkedSince = nil
        }
        // Stopped short of the end for a while, as at a house the map pins a little down the road.
        let nearbyStop = accuracy <= 30 && position.speedMPS < 1.5 && remaining <= 250 && endDistance <= 250
        if nearbyStop {
            if stoppedNearEndSince == nil { stoppedNearEndSince = position.timestamp }
        } else {
            stoppedNearEndSince = nil
        }
        // Pulled to the side, as into a driveway, it settles after 15 s. Still on the road itself it could be a
        // red light, so it takes a full minute.
        let settleAfter = offset >= 12 ? Self.nearbyStopSeconds : 60
        let settled = stoppedNearEndSince.map { position.timestamp.timeIntervalSince($0) >= settleAfter } ?? false
        let drove = nearEndSince.map { nearEndFixes >= 2 && position.timestamp.timeIntervalSince($0) >= 1 } ?? false
        let stopped = parkedSince.map { position.timestamp.timeIntervalSince($0) >= 6 } ?? false
        return drove || stopped || settled
    }

    /// How long a car stays stopped near, but not at, the end before guidance counts it as arrived.
    static let nearbyStopSeconds: TimeInterval = 15

    private mutating func offRoute(_ position: NavigationPosition, route: DrivingRoute) -> Result {
        candidate = nil
        onRouteStreak = 0
        nearEndSince = nil
        nearEndFixes = 0
        parkedSince = nil
        isOnRoute = false
        if offRouteSince == nil { offRouteSince = position.timestamp }
        offRouteFixes += 1
        if offRouteFixes >= 2 { rejoining = true }

        // Leaving the line beside the arrival point, as into a car park, is arriving rather than a detour.
        // It takes a slow or stopped car held there: a car driving past on a parallel road has not arrived.
        let remaining = route.geometry.length - progress
        let endDistance = route.arrivalCoordinate.map { NavigationLine.distance($0, position.coordinate) } ?? .infinity
        if remaining <= 250, endDistance <= 250, position.horizontalAccuracy <= 30, position.speedMPS < 1.5 {
            if stoppedNearEndSince == nil { stoppedNearEndSince = position.timestamp }
            if let since = stoppedNearEndSince, position.timestamp.timeIntervalSince(since) >= Self.nearbyStopSeconds {
                return .arrivedNearby
            }
        } else {
            stoppedNearEndSince = nil
        }
        if remaining <= 150, endDistance <= 150 {
            if endDistance <= 60, position.horizontalAccuracy <= 25, position.speedMPS < 4 {
                if besideEndSince == nil { besideEndSince = position.timestamp }
                if let since = besideEndSince, position.timestamp.timeIntervalSince(since) >= 3 { return .arrivedNearby }
            } else {
                besideEndSince = nil
            }
            return .waiting
        }
        besideEndSince = nil
        if let since = offRouteSince, offRouteFixes >= 3, position.timestamp.timeIntervalSince(since) >= 5 { return .reroute }
        return .waiting
    }
}

extension RouteProgressTracker {
    /// A weak fix moves nothing. Only a long run of them, all far from the route, says the car is on another
    /// road: under a deck or between towers the fixes scatter, but rarely all 250 m away for 15 s.
    fileprivate mutating func weakFix(_ position: NavigationPosition, on route: DrivingRoute) -> Result {
        let line = route.geometry
        guard (35...65).contains(position.horizontalAccuracy),
              let nearest = line.match(position.coordinate, meters: 0...line.length),
              nearest.offsetFromLine > max(250, position.horizontalAccuracy * 4),
              line.length - progress > 250 else {
            weakFarSince = nil
            weakFarFixes = 0
            return .waiting
        }
        if weakFarSince == nil { weakFarSince = position.timestamp }
        weakFarFixes += 1
        if let since = weakFarSince, weakFarFixes >= 6, position.timestamp.timeIntervalSince(since) >= 15 {
            isOnRoute = false
            rejoining = true
            return .reroute
        }
        return .waiting
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
