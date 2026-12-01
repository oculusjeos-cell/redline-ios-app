import CoreLocation
import Foundation

/// A mapped road control, never a live signal phase or a lane-level instruction.
struct NavigationRoadControl: Identifiable {
    enum Kind: String { case stop, trafficSignal }
    let id: Int64
    let kind: Kind
    let coordinate: CLLocationCoordinate2D
    let applicableHeadings: [Double]
    let directionKnown: Bool
    let roadIDs: Set<Int64>

    var title: String { kind == .stop ? "Mapped stop sign" : "Mapped traffic signal" }
    var source: String { "OpenStreetMap" }
    var detail: String {
        kind == .stop ? "Mapped stop control. Obey the signs and markings at the intersection."
            : "Mapped traffic signal. Current light phase and lane control are unavailable."
    }

    /// Presentation only: input has already passed direction, route, fix quality and consent checks.
    /// Keep a few upcoming controls visible through the normal guidance camera range, without filling
    /// an overview or a distant browsed map with small junction symbols. Input is nearest first.
    static func mapPresentation(_ eligible: [Self], guiding: Bool, overview: Bool,
                                cameraDistance: Double) -> [Self] {
        guard cameraDistance.isFinite, cameraDistance > 0, !overview else { return [] }
        let maximumDistance = guiding ? 4_500.0 : 2_200.0
        guard cameraDistance <= maximumDistance else { return [] }
        return Array(eligible.prefix(guiding ? 6 : 12))
    }

    static func visible(_ controls: [Self], position: NavigationPosition, route: DrivingRoute?, progress: Double?,
                        context: NavigationRoadControlContext? = nil) -> [Self] {
        guard position.horizontalAccuracy >= 0, position.horizontalAccuracy <= 40 else { return [] }
        var candidates: [(control: Self, distance: Double)] = []
        for control in controls {
            let distance = NavigationLine.distance(position.coordinate, control.coordinate)
            guard distance <= 1_000 else { continue }
            if let route, let progress {
                let low = max(0, progress - 6)
                let high = min(route.geometry.length, progress + 1_400)
                guard low <= high else { continue }
                let eligible = control.applicableHeadings.compactMap { heading -> NavigationLine.Match? in
                    guard let match = route.geometry.match(control.coordinate, meters: low...high, heading: heading),
                          match.offsetFromLine <= 18, NavigationLine.angle(heading, match.heading) <= 45 else { return nil }
                    return match
                }
                guard let match = eligible.min(by: { $0.offsetFromLine < $1.offsetFromLine }) else { continue }
                candidates.append((control, max(0, match.distanceAlong - progress)))
            } else {
                // A tiny local area remains map context, including cross-street controls. Farther
                // controls must belong to the measured road ahead, never a 1 km circle behind the car.
                if distance > 30 {
                    let heading = context == nil ? (position.speedMPS >= 2 ? position.heading : nil) : context?.heading
                    guard let heading, let bearing = NavigationLine.heading(from: position.coordinate, to: control.coordinate),
                          NavigationLine.angle(heading, bearing) <= 65,
                          control.applicableHeadings.contains(where: { NavigationLine.angle($0, heading) <= 55 }) else { continue }
                    if let roadID = context?.roadID {
                        guard control.roadIDs.contains(roadID) else { continue }
                    } else {
                        let crossTrack = sin(NavigationLine.angle(heading, bearing) * .pi / 180) * distance
                        guard crossTrack <= 12, distance <= 500 else { continue }
                    }
                }
                candidates.append((control, distance))
            }
        }
        candidates.sort { $0.distance == $1.distance ? $0.control.id < $1.control.id : $0.distance < $1.distance }
        var visible: [Self] = []
        for candidate in candidates {
            guard !visible.contains(where: { $0.kind == candidate.control.kind && NavigationLine.distance($0.coordinate, candidate.control.coordinate) <= 12 }) else { continue }
            visible.append(candidate.control)
            if visible.count == 24 { break }
        }
        return visible
    }
}

struct NavigationRoadControlContext {
    let heading: Double?
    let roadID: Int64?
}

/// Retains a measured approach while a car stops, without carrying it across another road or a long gap.
struct NavigationRoadControlContinuity {
    private var lastMoving: (position: NavigationPosition, roadID: Int64?)?

    mutating func update(_ position: NavigationPosition, road: RoadMatch?, now: Date) -> NavigationRoadControlContext {
        guard (-1...16).contains(now.timeIntervalSince(position.timestamp)), (0...24).contains(position.horizontalAccuracy) else {
            lastMoving = nil
            return .init(heading: nil, roadID: nil)
        }
        if position.speedMPS >= 2, let heading = position.heading, (0..<360).contains(heading) {
            lastMoving = (position, road?.id)
            return .init(heading: heading, roadID: road?.id)
        }
        if position.speedMPS < 2, let held = lastMoving,
           (0...30).contains(position.timestamp.timeIntervalSince(held.position.timestamp)),
           NavigationLine.distance(position.coordinate, held.position.coordinate) <= 25,
           road?.id == nil || held.roadID == nil || road?.id == held.roadID {
            return .init(heading: held.position.heading, roadID: road?.id ?? held.roadID)
        }
        lastMoving = nil
        return .init(heading: nil, roadID: road?.id)
    }

    mutating func reset() { lastMoving = nil }
}

extension PostedRoadData {
    static func roadControl(id: Int64, tags: [String: String], coordinate: CLLocationCoordinate2D, roads: [Road]) -> NavigationRoadControl? {
        let kind: NavigationRoadControl.Kind
        switch tags["highway"] {
        case "stop": kind = .stop
        case "traffic_signals": kind = .trafficSignal
        default: return nil
        }
        guard CLLocationCoordinate2DIsValid(coordinate) else { return nil }
        let motorRoads = ["motorway", "trunk", "primary", "secondary", "tertiary", "unclassified", "residential", "road", "service", "living_street",
                          "motorway_link", "trunk_link", "primary_link", "secondary_link", "tertiary_link"]
        var linked = roads.filter { $0.nodeIDs.contains(id) && motorRoads.contains($0.tags["highway"] ?? "") }
        guard !linked.isEmpty else { return nil } // Excludes standalone roadside devices and pedestrian-only signals.
        let raw = tags[kind == .stop ? "stop:direction" : "traffic_signals:direction"] ?? tags["direction"]
        if let raw, !["forward", "backward", "both"].contains(raw) { return nil }
        if ["forward", "backward"].contains(raw ?? ""), linked.count != 1 { return nil }
        if kind == .stop, raw == nil, linked.count > 1, tags["stop"] != "all" {
            // A stop mapped on the crossing node itself, the most common way it is mapped. When the roads
            // differ in class the stop is for the lesser road, as a two-way stop is signed. Equal roads stay
            // unknown, since nothing says which of them stops.
            let ranks = linked.map { Self.roadRank($0.tags["highway"] ?? "") }
            guard let lowest = ranks.min(), let highest = ranks.max(), lowest < highest else { return nil }
            linked = zip(linked, ranks).filter { $0.1 == lowest }.map(\.0)
        }
        var headings: [Double] = []
        for road in linked {
            guard road.nodeIDs.count == road.points.count,
                  road.nodeIDs.filter({ $0 == id }).count == 1,
                  let index = road.nodeIDs.firstIndex(of: id) else { continue }
            let here = road.points[index]
            let previousPoint = road.points[..<index].reversed().first { NavigationLine.distance($0, here) >= 2 }
            let nextPoint = road.points[(index + 1)...].first { NavigationLine.distance(here, $0) >= 2 }
            let previous = previousPoint.flatMap { NavigationLine.heading(from: $0, to: here) }
            let next = nextPoint.flatMap { NavigationLine.heading(from: here, to: $0) }
            let oneWay = road.tags["oneway"]
            let implied = oneWay == nil && (road.tags["highway"] == "motorway" || road.tags["junction"] == "roundabout")
            let forwardAllowed = oneWay != "-1"
            let backwardAllowed = !implied && !["yes", "1", "true"].contains(oneWay ?? "")
            if raw != "backward", forwardAllowed, let heading = previous ?? next { headings.append(heading) }
            if raw != "forward", backwardAllowed, let heading = next ?? previous { headings.append(NavigationLine.normalized(heading + 180)) }
        }
        guard !headings.isEmpty else { return nil }
        return NavigationRoadControl(id: id, kind: kind, coordinate: coordinate, applicableHeadings: headings,
                                     directionKnown: raw != nil || tags["stop"] == "all", roadIDs: Set(linked.map(\.id)))
    }

    /// How major a road is, larger for a bigger road. A crossing stop belongs to the smaller one.
    static func roadRank(_ highway: String) -> Int {
        switch highway.replacingOccurrences(of: "_link", with: "") {
        case "motorway": 7
        case "trunk": 6
        case "primary": 5
        case "secondary": 4
        case "tertiary": 3
        case "unclassified", "residential", "road", "living_street": 2
        default: 1
        }
    }
}
