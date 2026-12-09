import CoreLocation
import Foundation

/// Learns the way the driver usually goes to a place from their own saved trips, so the route preview can
/// offer it as "Your route" next to Apple's options. Pure geometry: the trips come from the trip store and the
/// route itself from Apple Maps, asked through points picked on the usual path.
enum UsualRoute {
    /// A saved trip counts toward a destination when it ended this close to it.
    static let endRadius: Double = 1_000
    /// And when it started this close to where the driver is now.
    static let startRadius: Double = 5_000
    /// A way counts as usual once the driver has taken it at least this many times.
    static let minimumTrips = 2
    /// Two drives are the same way when, on average, one stays this close to the other.
    static let sameWayMeters: Double = 400
    /// And no part of one strays farther than this from the other.
    static let strayMeters: Double = 2_000

    static func trip(_ path: [CLLocationCoordinate2D], from origin: CLLocationCoordinate2D,
                     to destination: CLLocationCoordinate2D) -> Bool {
        guard let first = path.first, let last = path.last else { return false }
        return NavigationLine.distance(first, origin) <= startRadius
            && NavigationLine.distance(last, destination) <= endRadius
    }

    /// The way taken most often among the given drives, as the drive closest to all the others in its group.
    /// Nil when no way was taken at least `minimumTrips` times.
    static func usualPath(among paths: [[CLLocationCoordinate2D]]) -> [CLLocationCoordinate2D]? {
        let usable = paths.filter { NavigationLine($0).length > 500 }
        var groups: [[Int]] = []
        for index in usable.indices {
            if let group = groups.firstIndex(where: { sameWay(usable[$0[0]], usable[index]) }) {
                groups[group].append(index)
            } else {
                groups.append([index])
            }
        }
        // Ties go to the group holding the newest drive: paths come newest first.
        guard let largest = groups.max(by: { $0.count < $1.count || ($0.count == $1.count && $0[0] > $1[0]) }),
              largest.count >= minimumTrips else { return nil }
        let medoid = largest.min { a, b in
            spread(usable[a], among: largest.map { usable[$0] }) < spread(usable[b], among: largest.map { usable[$0] })
        }
        return medoid.map { usable[$0] }
    }

    /// Points on the usual path for Apple Maps to route through: a third and two thirds of the way, where a
    /// road choice shows and the ends' own streets do not matter.
    static func viaPoints(on path: [CLLocationCoordinate2D]) -> [CLLocationCoordinate2D] {
        let line = NavigationLine(path)
        guard line.length > 0 else { return [] }
        return [line.length / 3, line.length * 2 / 3].compactMap { line.coordinate(at: $0) }
    }

    /// Both lines keep to one another along their whole length.
    static func sameWay(_ a: [CLLocationCoordinate2D], _ b: [CLLocationCoordinate2D]) -> Bool {
        guard let ab = deviation(of: a, from: b), let ba = deviation(of: b, from: a) else { return false }
        return ab.mean <= sameWayMeters && ba.mean <= sameWayMeters && ab.worst <= strayMeters && ba.worst <= strayMeters
    }

    /// How far `a` strays from `b`, sampled at even steps along `a`.
    static func deviation(of a: [CLLocationCoordinate2D], from b: [CLLocationCoordinate2D],
                          samples: Int = 24) -> (mean: Double, worst: Double)? {
        let lineA = NavigationLine(a)
        let lineB = NavigationLine(b)
        guard lineA.length > 0, lineB.length > 0 else { return nil }
        var total = 0.0
        var worst = 0.0
        for step in 0...samples {
            guard let point = lineA.coordinate(at: lineA.length * Double(step) / Double(samples)),
                  let match = lineB.match(point) else { return nil }
            total += match.offsetFromLine
            worst = max(worst, match.offsetFromLine)
        }
        return (total / Double(samples + 1), worst)
    }

    private static func spread(_ path: [CLLocationCoordinate2D], among others: [[CLLocationCoordinate2D]]) -> Double {
        others.reduce(0) { $0 + (deviation(of: path, from: $1)?.mean ?? .infinity) }
    }

    /// A route built through the via points is kept only if it really drives the usual way: no detour loop
    /// from a via point snapped to the wrong side of a divided road, and not far longer than the drive itself.
    static func follows(_ route: [CLLocationCoordinate2D], usual path: [CLLocationCoordinate2D]) -> Bool {
        let routeLength = NavigationLine(route).length
        let pathLength = NavigationLine(path).length
        guard routeLength > 0, pathLength > 0, routeLength <= pathLength * 1.15 + 2_000 else { return false }
        return sameWay(route, path)
    }
}
