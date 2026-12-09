import CoreLocation
import Foundation

/// A way around heavy traffic that is the driver's own: not the detour Apple hands every driver (which fills up
/// once everyone takes it), but a side road that still saves real time on live traffic right now.
/// Pure decisions; DriveNavigation asks Apple Maps for the candidates.
enum TrafficDetour {
    /// How often, at most, the road around a jam is searched while guiding.
    static let checkSeconds: TimeInterval = 240
    /// Only a heavy jam that starts within this distance ahead is worth a detour search.
    static let lookAheadMeters: Double = 40_000
    /// How far to each side of the jam the side road search reaches.
    static let sideOffsets: [Double] = [2_500, 5_000]
    /// An offer not taken in this long goes away by itself.
    static let offerSeconds: TimeInterval = 30
    /// Two lines run together where they are this close.
    static let togetherMeters: Double = 150

    struct Candidate {
        let coordinates: [CLLocationCoordinate2D]
        let seconds: TimeInterval
    }

    /// Saves enough to be worth a turn off the planned road: four minutes and 7% of the time left.
    static func worthTaking(current: TimeInterval, detour: TimeInterval) -> Bool {
        current.isFinite && detour.isFinite && current - detour >= max(240, current * 0.07)
    }

    /// Of the part of `candidate` that leaves the current route, the share that runs along the crowd's detour.
    /// 1 when the candidate never leaves the current route.
    static func sharedFraction(_ candidate: [CLLocationCoordinate2D], with crowd: [CLLocationCoordinate2D],
                               off current: [CLLocationCoordinate2D], samples: Int = 40) -> Double {
        let line = NavigationLine(candidate)
        let currentLine = NavigationLine(current)
        let crowdLine = NavigationLine(crowd)
        guard line.length > 0, currentLine.length > 0 else { return 1 }
        var off = 0
        var shared = 0
        for step in 0...samples {
            guard let point = line.coordinate(at: line.length * Double(step) / Double(samples)),
                  let onCurrent = currentLine.match(point), onCurrent.offsetFromLine > togetherMeters else { continue }
            off += 1
            if crowdLine.length > 0, let onCrowd = crowdLine.match(point), onCrowd.offsetFromLine <= togetherMeters { shared += 1 }
        }
        return off == 0 ? 1 : Double(shared) / Double(off)
    }

    /// Points to each side of a jam's middle, square to the road, for Apple to route through.
    static func sidePoints(around middle: CLLocationCoordinate2D, heading: Double) -> [CLLocationCoordinate2D] {
        sideOffsets.flatMap { meters in
            [-90.0, 90.0].map { offset(middle, bearing: heading + $0, meters: meters) }
        }
    }

    /// The best of the driver's own detours: it leaves the current route, mostly avoids the crowd's detour,
    /// and saves enough against the time left now. Nil when none does.
    static func choose(currentSeconds: TimeInterval, current: [CLLocationCoordinate2D], crowd: [CLLocationCoordinate2D]?,
                       candidates: [Candidate]) -> Int? {
        let kept = candidates.indices.filter { index in
            let candidate = candidates[index]
            guard worthTaking(current: currentSeconds, detour: candidate.seconds) else { return false }
            if sharedFraction(candidate.coordinates, with: [], off: current) >= 1 { return false }
            if let crowd, sharedFraction(candidate.coordinates, with: crowd, off: current) >= 0.5 { return false }
            return true
        }
        return kept.min { candidates[$0].seconds < candidates[$1].seconds }
    }

    static func offset(_ start: CLLocationCoordinate2D, bearing: Double, meters: Double) -> CLLocationCoordinate2D {
        let radius = 6_371_000.0
        let angular = meters / radius
        let theta = bearing * .pi / 180
        let lat1 = start.latitude * .pi / 180
        let lon1 = start.longitude * .pi / 180
        let lat2 = asin(sin(lat1) * cos(angular) + cos(lat1) * sin(angular) * cos(theta))
        let lon2 = lon1 + atan2(sin(theta) * sin(angular) * cos(lat1), cos(angular) - sin(lat1) * sin(lat2))
        return CLLocationCoordinate2D(latitude: lat2 * 180 / .pi, longitude: lon2 * 180 / .pi)
    }
}

/// A detour offered to the driver during guidance.
struct DetourOffer: Identifiable {
    var id: UUID { route.id }
    let route: DrivingRoute
    let saves: TimeInterval
    let offeredAt: Date
}
