import CoreLocation
import Foundation

/// One lane of the road before a turn, from OpenStreetMap's turn:lanes, left to right.
struct NavigationLane: Equatable, Identifiable {
    let id: Int
    /// What the lane's markings allow, as OpenStreetMap writes them: left, through, slight_right...
    let directions: [String]
    /// The lane can take the next maneuver.
    let recommended: Bool

    /// The lane's arrow: the direction the route takes when the lane allows it, else its main marking.
    var symbol: String {
        let shown = directions.first ?? "through"
        return LaneGuidance.symbol(for: shown)
    }
}

/// Lane guidance before a maneuver from the mapped road the route is on. Only roads with turn:lanes mapped
/// in the car's direction give lanes; any doubt gives none, so a wrong lane is never shown.
enum LaneGuidance {
    /// How far before the maneuver the lanes are read from, so the road matched is the approach.
    static let approachMeters: Double = 30
    /// Lanes show from this far before the maneuver.
    static let showMeters: Double = 900

    /// The lanes for the maneuver at `meters` on `route`, or nil when the map does not say.
    static func lanes(on route: DrivingRoute, maneuver: NavigationManeuver,
                      roads: [PostedRoadData.Road]) -> [NavigationLane]? {
        guard !maneuver.isArrival, let wanted = direction(of: maneuver.symbol) else { return nil }
        let at = max(0, maneuver.meters - approachMeters)
        guard let point = route.geometry.coordinate(at: at), let heading = route.geometry.heading(at: at) else { return nil }
        var best: (tag: String, offset: Double)?
        for road in roads where road.source == .openStreetMap {
            guard let match = road.geometry.match(point), match.offsetFromLine <= 15 else { continue }
            let angle = NavigationLine.angle(heading, match.heading)
            let forward: Bool
            if angle <= 35 { forward = true } else if angle >= 145 { forward = false } else { continue }
            let oneWay = ["yes", "1", "true"].contains(road.tags["oneway"] ?? "")
            let key = forward ? "turn:lanes:forward" : "turn:lanes:backward"
            guard let tag = road.tags[key] ?? (oneWay && forward ? road.tags["turn:lanes"] : nil) else { continue }
            if best == nil || match.offsetFromLine < best!.offset { best = (tag, match.offsetFromLine) }
        }
        guard let tag = best?.tag else { return nil }
        return lanes(from: tag, toward: wanted)
    }

    /// Lanes from a turn:lanes value for a maneuver direction. Nil when it has fewer than two lanes, or when
    /// no lane or every lane takes the maneuver, since then the lanes tell the driver nothing.
    static func lanes(from tag: String, toward wanted: String) -> [NavigationLane]? {
        let raw = tag.split(separator: "|", omittingEmptySubsequences: false)
        guard raw.count >= 2, raw.count <= 10 else { return nil }
        let parsed = raw.map { lane in
            lane.split(separator: ";").map { String($0).trimmingCharacters(in: .whitespaces) }
                .map { $0 == "none" || $0.isEmpty ? "through" : $0 }
        }.map { $0.isEmpty ? ["through"] : $0 }
        let accepted = acceptable(wanted)
        let lanes = parsed.enumerated().map { index, directions in
            let takes = directions.contains { accepted.contains($0) }
            // A lane that takes the turn shows the turn's arrow, the way the overhead signs read.
            let ordered = takes ? directions.sorted { accepted.contains($0) && !accepted.contains($1) } : directions
            return NavigationLane(id: index, directions: ordered, recommended: takes)
        }
        let count = lanes.filter(\.recommended).count
        guard count > 0, count < lanes.count else { return nil }
        return lanes
    }

    /// The turn:lanes direction a maneuver symbol asks for.
    static func direction(of symbol: String) -> String? {
        switch symbol {
        case "arrow.up": "through"
        case "arrow.turn.up.right": "right"
        case "arrow.turn.up.left": "left"
        case "arrow.up.right", "maneuver.fork.right", "maneuver.exit.right": "slight_right"
        case "arrow.up.left", "maneuver.fork.left", "maneuver.exit.left": "slight_left"
        case "maneuver.sharp.right": "sharp_right"
        case "maneuver.sharp.left": "sharp_left"
        case "arrow.uturn.up", "arrow.uturn.left": "reverse"
        default: nil
        }
    }

    /// Markings that serve a direction: a slight turn can be signed as a turn and the other way round.
    static func acceptable(_ direction: String) -> Set<String> {
        switch direction {
        case "right", "slight_right", "sharp_right": ["right", "slight_right", "sharp_right", "merge_to_right"]
        case "left", "slight_left", "sharp_left": ["left", "slight_left", "sharp_left", "merge_to_left"]
        case "reverse": ["reverse", "left"]
        default: ["through"]
        }
    }

    static func symbol(for direction: String) -> String {
        switch direction {
        case "left", "sharp_left": "arrow.turn.up.left"
        case "slight_left", "merge_to_left": "arrow.up.left"
        case "right", "sharp_right": "arrow.turn.up.right"
        case "slight_right", "merge_to_right": "arrow.up.right"
        case "reverse": "arrow.uturn.down"
        default: "arrow.up"
        }
    }

    /// "Use the right 2 lanes", "Use the left lane", "Use lanes 2 and 3 of 4".
    static func spoken(_ lanes: [NavigationLane]) -> String {
        let picked = lanes.filter(\.recommended).map(\.id)
        guard let first = picked.first, let last = picked.last else { return "" }
        let count = picked.count
        let noun = count == 1 ? "lane" : "\(count) lanes"
        if last == lanes.count - 1, last - first + 1 == count { return "Use the right \(count == 1 ? "lane" : noun)" }
        if first == 0, last - first + 1 == count { return "Use the left \(count == 1 ? "lane" : noun)" }
        return "Use lane\(count == 1 ? "" : "s") \(picked.map { String($0 + 1) }.joined(separator: " and ")) of \(lanes.count)"
    }
}
