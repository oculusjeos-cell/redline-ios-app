import CoreLocation
import Foundation

struct NavigationMapPose {
    let coordinate: CLLocationCoordinate2D
    let heading: Double?
    let speedMPS: Double
    /// Meters along the active route when the car is drawn on it. The renderer places it on the line from this.
    var routeProgress: Double? = nil

    fileprivate var isValid: Bool {
        Geo.valid(latitude: coordinate.latitude, longitude: coordinate.longitude)
            && speedMPS.isFinite && speedMPS >= 0
            && (heading.map { (0..<360).contains($0) } ?? true)
            && (routeProgress.map { $0.isFinite && $0 >= 0 } ?? true)
    }

    fileprivate func matches(_ other: Self) -> Bool {
        coordinate.latitude == other.coordinate.latitude && coordinate.longitude == other.coordinate.longitude
            && heading == other.heading && speedMPS == other.speedMPS && routeProgress == other.routeProgress
    }

    fileprivate func interpolated(to target: Self, progress: Double) -> Self {
        let longitudeOffset = Self.wrap(target.coordinate.longitude - coordinate.longitude, startingAt: -180)
        let longitude = Self.wrap(coordinate.longitude + longitudeOffset * progress, startingAt: -180)
        let latitude = coordinate.latitude + (target.coordinate.latitude - coordinate.latitude) * progress
        let course: Double?
        if let heading, let targetHeading = target.heading {
            let shortestTurn = Self.wrap(targetHeading - heading, startingAt: -180)
            course = Self.wrap(heading + shortestTurn * progress, startingAt: 0)
        } else {
            course = heading ?? target.heading
        }
        // Along the route the distance is mixed too, so the car follows the line through a bend.
        let along = routeProgress.flatMap { start in target.routeProgress.map { start + ($0 - start) * progress } }
        return Self(coordinate: .init(latitude: latitude, longitude: longitude), heading: course,
                    speedMPS: speedMPS + (target.speedMPS - speedMPS) * progress, routeProgress: along)
    }

    private static func wrap(_ angle: Double, startingAt minimum: Double) -> Double {
        let wrapped = (angle - minimum).truncatingRemainder(dividingBy: 360)
        return minimum + (wrapped < 0 ? wrapped + 360 : wrapped)
    }
}

/// Decides, for display only, whether the car is standing still. Indoors or under cover a still phone's
/// fixes scatter within their reported uncertainty, and the speed it reports wanders through a few miles
/// per hour that are not there. While the gate holds, the map draws the car at one place and the speed
/// readout shows 0. The fixes themselves, and every recording, guidance and export use of them, are never
/// changed, and a hold says nothing about how accurate any fix is.
///
/// A hold starts when a fix reports a stop, or when the first fix (or the first after a long silence)
/// reports less than walking-pace-plus speed that nothing has yet confirmed. Movement releases it on
/// evidence the scatter does not give:
/// - driving pace with a reported course, at once;
/// - two fixes in a row beyond the uncertainty that agree on a new place;
/// - a slow departure: three fixes in a row that report speed and step steadily away from the held place
///   at a pace that fits that speed, the last beyond its own reported uncertainty, along the course when
///   one is reported.
struct StationaryGate {
    /// Below this speed a fix reports a stop.
    static let stoppedSpeed = 1.0
    /// At this speed with a reported course the car is moving, whatever the scatter (10 mph).
    static let drivingSpeed = 4.5
    /// A first fix below this speed (5.6 mph) is not yet proof of movement.
    static let unprovenSpeed = 2.5
    /// The hold radius in meters never goes below or above these, whatever the reported accuracy.
    static let holdRadius = 6.0...40.0
    /// A hold with no fix for this many seconds is dropped, as after a return from the background.
    static let lapse: TimeInterval = 15
    /// A slow departure counts fixes no further apart than this.
    static let departureGap: TimeInterval = 3
    /// A slow departure is only read from fixes at least this precise, in meters.
    static let departureAccuracy = 20.0

    private struct Anchor {
        let coordinate: CLLocationCoordinate2D
        let accuracy: Double
        /// The latest fix beyond the uncertainty, when the one before it was inside.
        var outside: CLLocationCoordinate2D?
        /// Distances from the held place of the latest fixes that reported speed and stepped away.
        var departure: [Double] = []
    }

    private var anchor: Anchor?
    private var last: Date?
    /// Changes whenever the held place is set, so a drawing can tell a new place from the same one.
    private(set) var revision = 0

    var isHeld: Bool { anchor != nil }
    var heldCoordinate: CLLocationCoordinate2D? { anchor?.coordinate }

    /// Takes the next fix and says whether the car is held. Repeated or older fixes change nothing.
    @discardableResult
    mutating func ingest(_ fix: NavigationPosition) -> Bool {
        let accuracy = fix.horizontalAccuracy
        guard accuracy.isFinite, accuracy >= 0, fix.speedMPS.isFinite,
              CLLocationCoordinate2DIsValid(fix.coordinate) else { return isHeld }
        if let last, fix.timestamp <= last { return isHeld }
        let interval = last.map { fix.timestamp.timeIntervalSince($0) }
        last = fix.timestamp
        let speed = max(0, fix.speedMPS)

        // A pose on the route is already placed at confirmed progress.
        guard fix.routeProgress == nil else { anchor = nil; return false }
        guard let interval, interval <= Self.lapse else {
            if speed < Self.unprovenSpeed { hold(at: fix) } else { anchor = nil }
            return isHeld
        }
        guard var current = anchor else {
            if speed < Self.stoppedSpeed { hold(at: fix) }
            return isHeld
        }
        if speed >= Self.drivingSpeed, fix.heading != nil { anchor = nil; return false }

        let distance = Self.meters(current.coordinate, fix.coordinate)
        var steps = current.departure
        if speed > 0, interval <= Self.departureGap, let previous = steps.last,
           distance - previous >= max(0.5, 0.4 * speed * interval),
           Self.alongCourse(fix.heading, from: current.coordinate, to: fix.coordinate) {
            steps.append(distance)
        } else {
            steps = speed > 0 ? [distance] : []
        }
        if steps.count >= 3, accuracy <= Self.departureAccuracy, distance >= max(4, accuracy) {
            anchor = nil
            return false
        }
        current.departure = Array(steps.suffix(3))

        let radius = min(Self.holdRadius.upperBound, max(Self.holdRadius.lowerBound, max(current.accuracy, accuracy)))
        if distance > radius {
            // Two fixes in a row that agree on a new place mean the car has moved. One stray fix does not.
            if let earlier = current.outside, Self.meters(earlier, fix.coordinate) <= radius {
                if speed < Self.stoppedSpeed { hold(at: fix) } else { anchor = nil }
                return isHeld
            }
            current.outside = fix.coordinate
            anchor = current
            return true
        }
        // A stopped fix at least twice as precise moves the held place to it once. A fix that reports
        // speed does not, so a slow departure keeps counting from where the car stood.
        if speed < Self.stoppedSpeed, accuracy <= current.accuracy / 2, distance >= 3 {
            hold(at: fix)
            return true
        }
        current.outside = nil
        anchor = current
        return true
    }

    /// The same fix drawn another way, as when it is aligned to the route or released from it.
    mutating func redraw(_ fix: NavigationPosition) {
        if fix.routeProgress != nil {
            anchor = nil
        } else if anchor == nil, fix.speedMPS < Self.stoppedSpeed {
            hold(at: fix)
        }
    }

    mutating func reset() {
        anchor = nil
        last = nil
    }

    private mutating func hold(at fix: NavigationPosition) {
        anchor = Anchor(coordinate: fix.coordinate, accuracy: fix.horizontalAccuracy)
        revision &+= 1
    }

    /// True with no course, or when the step away from the held place runs within 60 degrees of it.
    private static func alongCourse(_ heading: Double?, from origin: CLLocationCoordinate2D,
                                    to point: CLLocationCoordinate2D) -> Bool {
        guard let heading, heading.isFinite else { return true }
        let lat1 = origin.latitude * .pi / 180, lat2 = point.latitude * .pi / 180
        let dLon = (point.longitude - origin.longitude) * .pi / 180
        let bearing = atan2(sin(dLon) * cos(lat2), cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(dLon)) * 180 / .pi
        let difference = abs((bearing - heading).truncatingRemainder(dividingBy: 360))
        return min(difference, 360 - difference) <= 60
    }

    private static func meters(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        Geo.distance(a.latitude, a.longitude, b.latitude, b.longitude)
    }
}

/// Display-only motion over received fixes. The clock passed by the renderer is monotonic.
///
/// A stopped car off the route is drawn at one place while `StationaryGate` holds it, so fixes that
/// scatter within their reported uncertainty, as they do indoors or under cover, do not move it. The speed
/// readout reads the same gate, so the car and the number agree. This steadies the drawing only: the
/// position that guidance, recording and export use is never changed.
struct NavigationMapMotion {
    private struct Sample {
        /// The pose drawn for this fix.
        let pose: NavigationMapPose
        /// The pose the fix itself gives, before any stationary hold.
        let raw: NavigationMapPose
        let timestamp: Date
        let receivedAt: TimeInterval
        let accuracy: Double
    }

    /// The drawn place of a held car, for the gate revision that set it.
    private struct Hold {
        let pose: NavigationMapPose
        let revision: Int
    }

    private struct Transition {
        let start: NavigationMapPose
        let beganAt: TimeInterval
        let duration: TimeInterval
    }

    private var latest: Sample?
    private var transition: Transition?
    private var hold: Hold?
    private var gate = StationaryGate()

    mutating func ingest(_ position: NavigationPosition?, at time: TimeInterval, animated: Bool = true,
                         from displayedPose: NavigationMapPose? = nil, now: Date = .now) {
        guard let position else { reset(); return }
        guard time.isFinite, (-5...14).contains(now.timeIntervalSince(position.timestamp)),
              position.horizontalAccuracy.isFinite, position.horizontalAccuracy >= 0 else { return }

        let heading = position.heading.flatMap { (0..<360).contains($0) ? $0 : nil }
        let raw = NavigationMapPose(coordinate: position.coordinate, heading: heading, speedMPS: position.speedMPS,
                                    routeProgress: position.routeProgress)
        guard raw.isValid else { return }
        if let previous = latest {
            guard position.timestamp >= previous.timestamp, time >= previous.receivedAt else { return }
            if position.timestamp == previous.timestamp {
                // The same fix handed over again, as when the map settles, keeps what is drawn.
                if previous.raw.matches(raw) {
                    if !animated { transition = nil }
                    return
                }
                gate.redraw(position)
                if !gate.isHeld {
                    hold = nil
                } else if hold?.revision != gate.revision {
                    hold = Hold(pose: Self.stopped(raw), revision: gate.revision)
                }
                let target = hold?.pose ?? raw
                // The same fix drawn another way, as when it is aligned to the route or released from it.
                // The car eases to the new pose from where it is shown, without counting as a new fix.
                let start = (displayedPose?.isValid == true ? displayedPose : nil) ?? pose(at: time)
                latest = Sample(pose: target, raw: raw, timestamp: previous.timestamp, receivedAt: previous.receivedAt,
                                accuracy: position.horizontalAccuracy)
                transition = nil
                if animated, let start, !start.matches(target),
                   Geo.distance(start.coordinate.latitude, start.coordinate.longitude,
                                target.coordinate.latitude, target.coordinate.longitude) <= 40 {
                    transition = Transition(start: start, beganAt: time, duration: 0.25)
                }
                return
            }
        }

        let previous = latest
        let target = steadied(raw, position)
        let start = (displayedPose?.isValid == true ? displayedPose : nil) ?? pose(at: time)
        latest = Sample(pose: target, raw: raw, timestamp: position.timestamp, receivedAt: time,
                        accuracy: position.horizontalAccuracy)
        transition = nil

        guard animated, let previous, let start, !start.matches(target) else { return }
        let interval = position.timestamp.timeIntervalSince(previous.timestamp)
        guard interval <= 2.5, time - previous.receivedAt <= 2.5,
              previous.pose.speedMPS > 0 || target.speedMPS > 0 else { return }

        let before = previous.pose.coordinate
        let after = target.coordinate
        let distance = Geo.distance(before.latitude, before.longitude, after.latitude, after.longitude)
        let speed = max(previous.pose.speedMPS, target.speedMPS)
        let uncertainty = max(previous.accuracy, position.horizontalAccuracy)
        let plausibleDistance = max(40, (speed + 12) * interval + uncertainty)
        guard distance <= plausibleDistance else { return }

        transition = Transition(start: start, beganAt: time, duration: min(1.2, max(0.2, interval)))
    }

    func pose(at time: TimeInterval) -> NavigationMapPose? {
        guard time.isFinite, let target = latest?.pose else { return nil }
        guard let transition else { return target }
        let progress = (time - transition.beganAt) / transition.duration
        if progress <= 0 { return transition.start }
        if progress >= 1 { return target }
        return transition.start.interpolated(to: target, progress: progress)
    }

    func isAnimating(at time: TimeInterval) -> Bool {
        guard time.isFinite, let transition else { return false }
        return time - transition.beganAt < transition.duration
    }

    mutating func reset() {
        latest = nil
        transition = nil
        hold = nil
        gate.reset()
    }

    /// The pose to draw for a new fix: the held place while the gate holds the car, otherwise the fix.
    private mutating func steadied(_ fix: NavigationMapPose, _ position: NavigationPosition) -> NavigationMapPose {
        guard gate.ingest(position) else {
            hold = nil
            return fix
        }
        if let hold, hold.revision == gate.revision { return hold.pose }
        // A new held place is this fix, drawn at rest.
        let pose = Self.stopped(fix)
        hold = Hold(pose: pose, revision: gate.revision)
        return pose
    }

    /// A held car is drawn at rest: no speed, and the course it last reported.
    private static func stopped(_ pose: NavigationMapPose) -> NavigationMapPose {
        NavigationMapPose(coordinate: pose.coordinate, heading: pose.heading, speedMPS: 0, routeProgress: nil)
    }
}
