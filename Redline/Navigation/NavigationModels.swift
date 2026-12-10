import CoreLocation
import Foundation
import MapKit

struct NavigationPosition: Sendable {
    let coordinate: CLLocationCoordinate2D
    let speedMPS: Double
    let heading: Double?
    let horizontalAccuracy: Double
    let timestamp: Date
    /// Meters along the active route when the map shows this fix on the route. Display only.
    let routeProgress: Double?

    init(coordinate: CLLocationCoordinate2D, speedMPS: Double, heading: Double?, horizontalAccuracy: Double, timestamp: Date,
         routeProgress: Double? = nil) {
        self.coordinate = coordinate
        self.speedMPS = speedMPS
        self.heading = heading
        self.horizontalAccuracy = horizontalAccuracy
        self.timestamp = timestamp
        self.routeProgress = routeProgress
    }

    init(_ point: TripPoint) {
        self.init(coordinate: .init(latitude: point.latitude, longitude: point.longitude), speedMPS: point.speedMPS,
                  heading: point.speedMPS >= 2 ? point.heading : nil, horizontalAccuracy: point.horizontalAccuracy,
                  timestamp: point.timestamp)
    }
}

struct NavigationPlace: Identifiable {
    let id = UUID()
    let title: String
    let subtitle: String
    let mapItem: MKMapItem

    init(_ item: MKMapItem) {
        mapItem = item
        // The place's own name first; an unnamed spot (a house) reads as its street line.
        let street = [item.placemark.subThoroughfare, item.placemark.thoroughfare].compactMap { $0 }.joined(separator: " ")
        title = PlaceName.display(name: item.name, address: street, fallback: "Destination")
        subtitle = [item.placemark.locality, item.placemark.administrativeArea].compactMap { $0 }.joined(separator: ", ")
    }
}

enum NavigationVoiceMode: String, CaseIterable, Identifiable {
    case guidance, alertsOnly, mute
    var id: Self { self }

    var title: String {
        switch self {
        case .guidance: "Guidance"
        case .alertsOnly: "Alerts only"
        case .mute: "Mute"
        }
    }
}

struct PostedSpeedLimit: Equatable, Sendable {
    let mph: Int
    let source: String
    var isInventoryReference = false

    /// The number a US SPEED LIMIT sign may show, or nil for no sign. Only a posted limit qualifies: a Florida DOT
    /// inventory reference is not a posted limit, and US limits are whole multiples of 5 mph up to 85 (MUTCD
    /// 2B.13), so a value outside that, such as a unitless km/h tag converted to 31 mph, is not drawn as a sign.
    var signMPH: Int? {
        guard !isInventoryReference, (5...85).contains(mph), mph % 5 == 0 else { return nil }
        return mph
    }
}

struct NavigationAlert: Identifiable {
    enum Kind: String, CaseIterable, Identifiable, Codable, Sendable {
        case hazard, speedCheck, weather, roadwork, advisory
        var id: Self { self }

        var title: String {
            switch self {
            case .hazard: "Road hazard"
            case .speedCheck: "Speed check"
            case .weather: "Severe weather"
            case .roadwork: "Road work"
            case .advisory: "Route advisory"
            }
        }
    }

    let id: UUID
    let kind: Kind
    let title: String
    let detail: String
    let coordinate: CLLocationCoordinate2D?
    let source: String

    init(id: UUID = UUID(), kind: Kind, title: String, detail: String, coordinate: CLLocationCoordinate2D?, source: String) {
        self.id = id
        self.kind = kind
        self.title = title
        self.detail = detail
        self.coordinate = coordinate
        self.source = source
    }
}

struct NavigationManeuver {
    let instruction: String
    let meters: Double
    let symbol: String
    var notice: String? = nil
    /// The step ends at the route's drivable arrival point.
    var isArrival = false

    /// A symbol stated by the instruction itself. English provider wording only; other languages fall back to geometry.
    static func explicitSymbol(for instruction: String) -> String? {
        let words = instruction.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        guard let first = words.first else { return nil }
        if words.starts(with: ["make", "a", "u", "turn"]) || words.starts(with: ["u", "turn"]) || words.starts(with: ["uturn"]) {
            return "arrow.uturn.up"
        }
        // The names below are drawn by `ManeuverArt`: a sharp turn, a fork, an exit and a merge each have their own
        // shape, and a keep or bear is the curved slight arrow.
        for direction in ["left", "right"] {
            if words.starts(with: ["sharp", direction]) || words.starts(with: ["turn", "sharp", direction])
                || words.starts(with: ["take", "a", "sharp", direction]) || words.starts(with: ["make", "a", "sharp", direction]) {
                return "maneuver.sharp.\(direction)"
            }
            if words.starts(with: ["turn", direction]) || words.starts(with: ["make", "a", direction]) {
                return "arrow.turn.up.\(direction)"
            }
            if words.starts(with: ["take", "the", direction, "fork"])
                || (words.contains("fork") && (words.starts(with: ["keep", direction]) || words.starts(with: ["bear", direction]))) {
                return "maneuver.fork.\(direction)"
            }
            if words.starts(with: ["exit", direction]) {
                return "maneuver.exit.\(direction)"
            }
            if words.starts(with: ["merge", direction]) {
                return "maneuver.merge.\(direction)"
            }
            if words.starts(with: ["keep", direction]) || words.starts(with: ["bear", direction])
                || words.starts(with: ["slight", direction]) || words.starts(with: ["take", "a", "slight", direction])
                || words.starts(with: ["use", "the", direction, "lane"])
                || words.starts(with: ["stay", "in", "the", direction, "lane"]) {
                return "arrow.up.\(direction)"
            }
        }
        // Exits and ramps state their side later in the sentence: "Take exit 12 on the left". An exit with no
        // side stated gets no symbol here, so the route's own bend decides it.
        if first == "take" || first == "exit", words.contains("exit") || words.contains("ramp") {
            for direction in ["left", "right"]
            where words.containsSequence(["on", "the", direction]) || words.containsSequence(["to", "the", direction]) {
                return "maneuver.exit.\(direction)"
            }
        }
        // "Merge onto I-95 N": joining a road with no side stated.
        if first == "merge" {
            return "maneuver.merge"
        }
        if words.contains("roundabout") || words.contains("rotary") || (words.contains("traffic") && words.contains("circle")) {
            return "arrow.triangle.turn.up.right.circle"
        }
        if first == "arrive" || words.starts(with: ["your", "destination"]) || words.starts(with: ["the", "destination"])
            || words.starts(with: ["destination"]) {
            return "flag.checkered"
        }
        return nil
    }

    /// Side stated by a symbol: -1 left, 1 right, nil for none.
    static func side(of symbol: String) -> Int? {
        if symbol.hasSuffix(".left") { return -1 }
        if symbol.hasSuffix(".right") { return 1 }
        return nil
    }
}

private extension Array where Element == String {
    func containsSequence(_ sequence: [String]) -> Bool {
        guard !sequence.isEmpty, count >= sequence.count else { return false }
        return (0...(count - sequence.count)).contains { Array(self[$0..<($0 + sequence.count)]) == sequence }
    }
}

struct RouteAvoidance {
    var highways: Bool
    var tolls: Bool

    var isRequested: Bool { highways || tolls }

    func configure(_ request: MKDirections.Request, reroute: Bool) {
        request.highwayPreference = highways ? .avoid : .any
        request.tollPreference = tolls ? .avoid : .any
        request.requestsAlternateRoutes = !reroute || isRequested
    }

    /// The routes the driver may see. With Avoid tolls on, a route with tolls is never offered while one
    /// without exists; the same for highways. Only when every route breaks a preference are they kept (with
    /// the warning), so a place reachable only by a toll road still gets directions.
    /// The routes the driver may see. With Avoid tolls on, a route with tolls is never offered while one
    /// without exists; the same for highways (g, 2026-12-10: keep hiding them). Only when every route breaks
    /// a preference are they kept (with the warning). With `hidesAvoided` off they would be offered, marked.
    func allowed(_ routes: [DrivingRoute]) -> [DrivingRoute] {
        guard Self.hidesAvoided else { return routes }
        var kept = routes
        if tolls {
            let free = kept.filter { !$0.hasTolls }
            if !free.isEmpty { kept = free }
        }
        if highways {
            let free = kept.filter { !$0.hasHighways }
            if !free.isEmpty { kept = free }
        }
        return kept
    }

    /// Leave toll (or highway) routes out entirely when the driver avoids them, instead of marking them.
    static var hidesAvoided = true

    /// `routes` plus those from `extra` that are not the same way. Two routes are the same way when the
    /// second's line stays within 120 m of the first's all along; length and time alone can match on two
    /// different roads. Kept in the order Apple gave, first list first.
    static func merged(_ routes: [DrivingRoute], adding extra: [DrivingRoute]) -> [DrivingRoute] {
        var kept = routes
        for route in extra where !kept.contains(where: { sameWay($0, route) }) {
            kept.append(route)
        }
        return kept
    }

    static func sameWay(_ a: DrivingRoute, _ b: DrivingRoute) -> Bool {
        guard abs(a.distance - b.distance) <= max(400, a.distance * 0.08) else { return false }
        let line = b.geometry
        guard line.length > 0 else { return true }
        for step in 1..<20 {
            guard let point = line.coordinate(at: line.length * Double(step) / 20) else { continue }
            guard let offset = a.geometry.match(point)?.offsetFromLine, offset <= 120 else { return false }
        }
        return true
    }

    func preferredRoute(in routes: [DrivingRoute]) -> DrivingRoute? {
        routes.first { (!highways || !$0.hasHighways) && (!tolls || !$0.hasTolls) } ?? routes.first
    }

    /// Apple offers notices like "A faster route is available with tolls". When the driver avoids tolls (or
    /// highways) on purpose, a suggestion to use them is noise, so it is dropped before it can show or be spoken.
    func keeps(notice: String) -> Bool {
        let text = notice.lowercased()
        let suggests = text.contains("faster") || text.contains("quicker") || text.contains("save")
            || text.contains("available") || text.contains("better") || text.contains("shorter")
        if tolls && text.contains("toll") && suggests { return false }
        if highways && (text.contains("highway") || text.contains("freeway") || text.contains("motorway")) && suggests { return false }
        return true
    }

    func warning(for route: DrivingRoute) -> String? {
        switch (highways && route.hasHighways, tolls && route.hasTolls) {
        case (true, true): "This route includes highways and tolls."
        case (true, false): "This route includes highways."
        case (false, true): "This route includes tolls."
        case (false, false): nil
        }
    }
}

struct DrivingRoute: Identifiable {
    /// Where a provider step's instruction applies along its own geometry.
    enum StepAnchor: String {
        /// The step follows a road up to the maneuver its instruction names. The first step is a zero length start.
        case end
        /// The maneuver happens where the step begins.
        case start
    }

    let id = UUID()
    let polyline: MKPolyline
    let distance: CLLocationDistance
    let expectedTravelTime: TimeInterval
    let name: String
    let geometry: NavigationLine
    private(set) var maneuvers: [NavigationManeuver]
    let notices: [String]
    let hasHighways: Bool
    let hasTolls: Bool
    /// The way the driver usually takes to this place, learned from their saved trips.
    var isUsual = false
    let stepAnchor: StepAnchor
    /// Meters along the route where each added stop is reached, in order. Empty for a route with no stops.
    private(set) var stopEnds: [Double] = []

    /// The drivable arrival point: where the route geometry ends. A selected place can sit away from the road.
    var arrivalCoordinate: CLLocationCoordinate2D? { geometry.coordinate(at: geometry.length) }

    init(_ route: MKRoute) {
        self.init(polyline: route.polyline, distance: route.distance, expectedTravelTime: route.expectedTravelTime,
                  name: route.name.isEmpty ? "Driving route" : route.name,
                  steps: route.steps.map { ($0.instructions, $0.notice, NavigationLine.coordinates(of: $0.polyline).first, $0.distance) },
                  notices: route.advisoryNotices, hasHighways: route.hasHighways, hasTolls: route.hasTolls)
    }

    /// `steps` holds each provider step's instruction, notice, first coordinate and distance, in route order.
    /// `anchor` forces a convention; nil calibrates it from the route.
    init(polyline: MKPolyline, distance: CLLocationDistance, expectedTravelTime: TimeInterval, name: String,
         steps: [(String, String?, CLLocationCoordinate2D?, Double)], notices: [String],
         hasHighways: Bool = false, hasTolls: Bool = false, anchor: StepAnchor? = nil) {
        self.polyline = polyline
        self.distance = distance
        self.expectedTravelTime = expectedTravelTime
        self.name = name
        self.notices = notices
        self.hasHighways = hasHighways
        self.hasTolls = hasTolls
        let line = NavigationLine(NavigationLine.coordinates(of: polyline))
        geometry = line

        // Where each step begins along the route. Projection is limited around the expected offset,
        // so a loop cannot match an earlier visit.
        var starts: [Double] = []
        var lowerBound = 0.0
        var previousDistance = 0.0
        for step in steps {
            let expected = line.length * previousDistance / max(1, distance)
            previousDistance += max(0, step.3)
            let start = step.2.flatMap {
                line.match($0, meters: max(lowerBound, expected - 500)...max(lowerBound, expected + 500))
            }
            let projected = start.flatMap { $0.offsetFromLine <= 60 ? $0.distanceAlong : nil }
            let meters = min(line.length, projected ?? max(lowerBound, expected))
            starts.append(meters)
            lowerBound = meters
        }
        let ends = starts.indices.map { $0 + 1 < starts.count ? starts[$0 + 1] : line.length }
        let resolved = anchor ?? Self.calibratedAnchor(steps: steps, starts: starts, ends: ends, line: line)
        stepAnchor = resolved

        var items: [NavigationManeuver] = []
        for (index, step) in steps.enumerated() {
            let text = step.0.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let meters = min(line.length, resolved == .end ? ends[index] : starts[index])
            let arrival = index == steps.count - 1 && line.length - meters <= 15
            let symbol = NavigationManeuver.explicitSymbol(for: text) ?? (arrival ? "flag.checkered" : line.turnSymbol(at: meters))
            items.append(NavigationManeuver(instruction: text, meters: meters, symbol: symbol, notice: step.1, isArrival: arrival))
        }
        maneuvers = items
    }

    /// One leg of a route through stops: a provider route from one place to the next.
    struct Leg {
        var coordinates: [CLLocationCoordinate2D]
        var distance: CLLocationDistance
        var expectedTravelTime: TimeInterval
        var name: String
        var steps: [(String, String?, CLLocationCoordinate2D?, Double)]
        var notices: [String] = []
        var hasHighways = false
        var hasTolls = false

        init(coordinates: [CLLocationCoordinate2D], distance: CLLocationDistance, expectedTravelTime: TimeInterval,
             name: String, steps: [(String, String?, CLLocationCoordinate2D?, Double)], notices: [String] = [],
             hasHighways: Bool = false, hasTolls: Bool = false) {
            self.coordinates = coordinates
            self.distance = distance
            self.expectedTravelTime = expectedTravelTime
            self.name = name
            self.steps = steps
            self.notices = notices
            self.hasHighways = hasHighways
            self.hasTolls = hasTolls
        }

        init(_ route: MKRoute) {
            self.init(coordinates: NavigationLine.coordinates(of: route.polyline), distance: route.distance,
                      expectedTravelTime: route.expectedTravelTime, name: route.name,
                      steps: route.steps.map { ($0.instructions, $0.notice, NavigationLine.coordinates(of: $0.polyline).first, $0.distance) },
                      notices: route.advisoryNotices, hasHighways: route.hasHighways, hasTolls: route.hasTolls)
        }
    }

    /// One route that drives each leg in turn. The end of every leg but the last is a stop: its arrival step
    /// says the stop's name, so guidance never says "arrive" before the destination. Nil for no usable leg.
    /// With `through` set, the legs' ends are only points the route passes (as for the driver's usual way):
    /// no stop is announced there and the route is named after its longest leg.
    static func joined(_ legs: [Leg], stopTitles: [String], through: Bool = false) -> DrivingRoute? {
        guard !legs.isEmpty, legs.allSatisfy({ $0.coordinates.count > 1 }) else { return nil }
        var coordinates: [CLLocationCoordinate2D] = []
        var steps: [(String, String?, CLLocationCoordinate2D?, Double)] = []
        var legLengths: [Double] = []
        for (index, leg) in legs.enumerated() {
            var points = leg.coordinates
            if let last = coordinates.last, let first = points.first, NavigationLine.distance(last, first) < 1 {
                points.removeFirst()
            }
            coordinates += points
            legLengths.append(NavigationLine(leg.coordinates).length)
            var legSteps = leg.steps
            if through, index < legs.count - 1, !legSteps.isEmpty {
                legSteps.removeLast()
            } else if index < legs.count - 1, let last = legSteps.indices.last {
                let title = index < stopTitles.count ? stopTitles[index] : "your stop"
                legSteps[last].0 = "Stop at \(title)"
            }
            steps += legSteps
        }
        let named = legs.filter { !$0.name.isEmpty }
        let longest = named.max(by: { $0.distance < $1.distance })
        let name = (through ? longest?.name : named.first?.name) ?? "Driving route"
        var seen = Set<String>()
        let notices = legs.flatMap(\.notices).filter { seen.insert($0).inserted }
        var route = DrivingRoute(polyline: MKPolyline(coordinates: coordinates, count: coordinates.count),
                                 distance: legs.reduce(0) { $0 + $1.distance },
                                 expectedTravelTime: legs.reduce(0) { $0 + $1.expectedTravelTime },
                                 name: legs.count > 1 && !through ? "\(name), \(legs.count - 1) stop\(legs.count > 2 ? "s" : "")" : name,
                                 steps: steps, notices: notices,
                                 hasHighways: legs.contains { $0.hasHighways }, hasTolls: legs.contains { $0.hasTolls })
        // Each stop sits where its leg ends, measured on the joined line so the offsets match guidance.
        if through { return route }
        let total = route.geometry.length
        var along = 0.0
        var ends: [Double] = []
        for length in legLengths.dropLast() {
            along += length
            ends.append(min(along, total))
        }
        route.stopEnds = ends
        return route
    }

    /// Picks the anchor whose geometry agrees with the sides the instructions state. A zero length, empty
    /// first step is the provider's start marker and counts toward the end anchor. Ties keep the end anchor.
    static func calibratedAnchor(steps: [(String, String?, CLLocationCoordinate2D?, Double)], starts: [Double],
                                 ends: [Double], line: NavigationLine) -> StepAnchor {
        var endScore = 0
        var startScore = 0
        if steps.count > 1, let first = steps.first,
           first.0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, first.3 < 1 {
            endScore += 1
        }
        for (index, step) in steps.enumerated() {
            guard let symbol = NavigationManeuver.explicitSymbol(for: step.0),
                  let side = NavigationManeuver.side(of: symbol) else { continue }
            for (isEnd, meters) in [(true, ends[index]), (false, starts[index])] {
                guard let turn = line.turnAngle(at: meters), abs(turn) >= 20, abs(turn) <= 160 else { continue }
                let vote = (turn > 0 ? 1 : -1) == side ? 1 : -1
                if isEnd { endScore += vote } else { startScore += vote }
            }
        }
        return startScore > endScore ? .start : .end
    }
}

/// A projected route with a meter offset per segment. Moving GPS fixes search a bounded interval.
struct NavigationLine {
    private struct Edge {
        let start: MKMapPoint
        let dx: Double
        let dy: Double
        let scale: Double
        let offset: Double
        let meters: Double
        let heading: Double
        /// Indices of this edge's ends in the source coordinates, for MapKit unit distances.
        let first: Int
        let last: Int
    }

    struct Match {
        let coordinate: CLLocationCoordinate2D
        let distanceAlong: Double
        let offsetFromLine: Double
        let heading: Double
    }

    private static let world = MKMapRect.world.size.width
    private let edges: [Edge]
    let length: Double

    init(_ coordinates: [CLLocationCoordinate2D]) {
        var total = 0.0
        var kept: [Edge] = []
        var anchor: (index: Int, coordinate: CLLocationCoordinate2D)?
        for (index, b) in coordinates.enumerated() where CLLocationCoordinate2DIsValid(b) && abs(b.latitude) < 86 {
            guard let from = anchor else {
                anchor = (index, b)
                continue
            }
            let a = from.coordinate
            let start = MKMapPoint(a)
            let end = MKMapPoint(b)
            let dx = Self.wrap(end.x - start.x)
            let dy = end.y - start.y
            let scale = MKMapPointsPerMeterAtLatitude((a.latitude + b.latitude) / 2)
            let meters = hypot(dx, dy) / scale
            guard meters.isFinite, meters > 0.05 else { continue }
            kept.append(Edge(start: start, dx: dx, dy: dy, scale: scale, offset: total, meters: meters,
                             heading: Self.normalized(atan2(dx, -dy) * 180 / .pi), first: from.index, last: index))
            total += meters
            anchor = (index, b)
        }
        edges = kept
        length = total
    }

    static func coordinates(of polyline: MKPolyline) -> [CLLocationCoordinate2D] {
        guard polyline.pointCount > 0 else { return [] }
        var points = Array(repeating: CLLocationCoordinate2D(latitude: 0, longitude: 0), count: polyline.pointCount)
        polyline.getCoordinates(&points, range: NSRange(location: 0, length: points.count))
        return points
    }

    func match(_ coordinate: CLLocationCoordinate2D, meters: ClosedRange<Double>? = nil,
               heading: Double? = nil, undirected: Bool = false) -> Match? {
        guard CLLocationCoordinate2DIsValid(coordinate), abs(coordinate.latitude) < 86, !edges.isEmpty else { return nil }
        let target = MKMapPoint(coordinate)
        let start = meters.map { segmentIndex(for: $0.lowerBound) } ?? 0
        let end = meters.map { segmentIndex(for: $0.upperBound) } ?? edges.count - 1
        let rangeLow = meters?.lowerBound ?? 0
        let rangeHigh = meters?.upperBound ?? length
        var best: Match?
        var score = Double.infinity
        for edge in edges[start...end] where edge.offset <= rangeHigh && edge.offset + edge.meters >= rangeLow {
            let dx = Self.wrap(target.x - edge.start.x)
            let dy = target.y - edge.start.y
            let low = max(0, (rangeLow - edge.offset) / edge.meters)
            let high = min(1, (rangeHigh - edge.offset) / edge.meters)
            let dot = (dx * edge.dx + dy * edge.dy) / (edge.dx * edge.dx + edge.dy * edge.dy)
            let t = min(high, max(low, dot))
            let offset = hypot(dx - t * edge.dx, dy - t * edge.dy) / edge.scale
            let angle = heading.map { Self.angle($0, edge.heading) } ?? 0
            let deviation = undirected ? min(angle, abs(180 - angle)) : angle
            let candidateScore = offset + deviation * 0.3
            if candidateScore < score {
                score = candidateScore
                best = Match(coordinate: Self.coordinate(on: edge, fraction: t), distanceAlong: edge.offset + t * edge.meters,
                             offsetFromLine: offset, heading: edge.heading)
            }
        }
        return best
    }

    func coordinate(at meters: Double) -> CLLocationCoordinate2D? {
        guard !edges.isEmpty else { return nil }
        let edge = edges[segmentIndex(for: meters)]
        return Self.coordinate(on: edge, fraction: min(1, max(0, (meters - edge.offset) / edge.meters)))
    }

    /// The line's own shape between two distances: the exact ends plus every vertex between them, so a
    /// stretch drawn from it follows each curve of the route instead of cutting corners.
    func coordinates(from start: Double, to end: Double) -> [CLLocationCoordinate2D] {
        guard !edges.isEmpty, end > start, let first = coordinate(at: start) else { return [] }
        var points = [first]
        var index = segmentIndex(for: start)
        while index < edges.count, edges[index].offset + edges[index].meters < end {
            points.append(Self.coordinate(on: edges[index], fraction: 1))
            index += 1
        }
        if let last = coordinate(at: end) { points.append(last) }
        return points
    }

    /// Heading of the segment under a distance along the line.
    func heading(at meters: Double) -> Double? {
        edges.isEmpty ? nil : edges[segmentIndex(for: meters)].heading
    }

    /// Source coordinate indices around a distance, with the fraction between them. The map starts the
    /// drawn route at that distance and carries on from the `last` vertex.
    func pointIndices(at meters: Double) -> (first: Int, last: Int, fraction: Double)? {
        guard !edges.isEmpty else { return nil }
        let edge = edges[segmentIndex(for: meters)]
        return (edge.first, edge.last, min(1, max(0, (meters - edge.offset) / edge.meters)))
    }

    /// Signed change of direction at a distance, in degrees, positive to the right. It compares chords that
    /// reach `span` meters each side, so short jogs in the drawn line do not flip the sign.
    func turnAngle(at meters: Double, span: Double = 25) -> Double? {
        guard length > 0 else { return nil }
        let before = max(0, meters - span)
        let after = min(length, meters + span)
        guard meters - before >= 8, after - meters >= 8,
              let a = coordinate(at: before), let b = coordinate(at: meters), let c = coordinate(at: after),
              let inbound = Self.heading(from: a, to: b), let outbound = Self.heading(from: b, to: c) else { return nil }
        return Self.normalized(outbound - inbound + 180) - 180
    }

    func turnSymbol(at meters: Double) -> String {
        guard let turn = turnAngle(at: meters) else { return "arrow.up" }
        if abs(turn) > 150 { return "arrow.uturn.up" }
        if turn >= 120 { return "maneuver.sharp.right" }
        if turn <= -120 { return "maneuver.sharp.left" }
        if turn > 50 { return "arrow.turn.up.right" }
        if turn < -50 { return "arrow.turn.up.left" }
        if turn > 18 { return "arrow.up.right" }
        if turn < -18 { return "arrow.up.left" }
        return "arrow.up"
    }

    private func segmentIndex(for meters: Double) -> Int {
        var low = 0
        var high = edges.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if edges[mid].offset <= meters { low = mid } else { high = mid - 1 }
        }
        return low
    }

    private static func coordinate(on edge: Edge, fraction: Double) -> CLLocationCoordinate2D {
        let x = (edge.start.x + fraction * edge.dx + world).truncatingRemainder(dividingBy: world)
        return MKMapPoint(x: x, y: edge.start.y + fraction * edge.dy).coordinate
    }

    private static func wrap(_ delta: Double) -> Double {
        if delta > world / 2 { return delta - world }
        if delta < -world / 2 { return delta + world }
        return delta
    }

    static func normalized(_ heading: Double) -> Double {
        (heading.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
    }

    static func angle(_ first: Double, _ second: Double) -> Double {
        abs(normalized(first - second + 180) - 180)
    }

    static func heading(from first: CLLocationCoordinate2D, to second: CLLocationCoordinate2D) -> Double? {
        guard distance(first, second) >= 2 else { return nil }
        let a = MKMapPoint(first)
        let b = MKMapPoint(second)
        return normalized(atan2(wrap(b.x - a.x), a.y - b.y) * 180 / .pi)
    }

    static func distance(_ first: CLLocationCoordinate2D, _ second: CLLocationCoordinate2D) -> Double {
        Geo.distance(first.latitude, first.longitude, second.latitude, second.longitude)
    }
}

/// Keeps a reroute going the way the car is already driving. Apple's directions take no heading, so a route
/// asked from the car's spot can start with a U-turn; these pick the route that continues forward, or ask
/// from a point a little ahead on the car's heading when none does.
enum RerouteHeading {
    /// The car is moving steadily enough for its heading to mean something.
    static func usable(_ position: NavigationPosition?) -> (heading: Double, speed: Double)? {
        guard let position, let heading = position.heading, (0..<360).contains(heading), position.speedMPS >= 4 else { return nil }
        return (heading, position.speedMPS)
    }

    static func bearing(from a: CLLocationCoordinate2D, to b: CLLocationCoordinate2D) -> Double {
        let lat1 = a.latitude * .pi / 180, lat2 = b.latitude * .pi / 180
        let dLon = (b.longitude - a.longitude) * .pi / 180
        let y = sin(dLon) * cos(lat2)
        let x = cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(dLon)
        let degrees = atan2(y, x) * 180 / .pi
        return (degrees + 360).truncatingRemainder(dividingBy: 360)
    }

    /// The smaller angle between two headings, 0 to 180 degrees.
    static func difference(_ a: Double, _ b: Double) -> Double {
        let raw = abs(a - b).truncatingRemainder(dividingBy: 360)
        return raw > 180 ? 360 - raw : raw
    }

    /// The direction a route sets off in over its first stretch.
    static func departure(of line: NavigationLine) -> Double? {
        guard line.length >= 20, let start = line.coordinate(at: 0), let next = line.coordinate(at: min(line.length, 90)) else { return nil }
        return bearing(from: start, to: next)
    }

    /// True when the route sets off within a wide turn of the car's heading: no U-turn first.
    static func continuesForward(_ line: NavigationLine, heading: Double) -> Bool {
        guard let departure = departure(of: line) else { return true }
        return difference(departure, heading) <= 75
    }

    /// Where to ask a fallback route from: a few seconds ahead on the car's heading.
    static func pointAhead(of coordinate: CLLocationCoordinate2D, heading: Double, speed: Double) -> CLLocationCoordinate2D {
        let meters = min(200, max(60, speed * 7))
        let radians = heading * .pi / 180
        let dLat = meters * cos(radians) / 111_320
        let dLon = meters * sin(radians) / (111_320 * max(0.2, cos(coordinate.latitude * .pi / 180)))
        return CLLocationCoordinate2D(latitude: coordinate.latitude + dLat, longitude: coordinate.longitude + dLon)
    }
}

extension DrivingRoute {
    /// The same route with its last step reworded, such as "Turn into the parking for Target".
    func arriving(as instruction: String) -> DrivingRoute {
        var copy = self
        if let last = copy.maneuvers.indices.last, copy.maneuvers[last].isArrival {
            let old = copy.maneuvers[last]
            copy.maneuvers[last] = NavigationManeuver(instruction: instruction, meters: old.meters, symbol: old.symbol,
                                                      notice: old.notice, isArrival: true)
        }
        return copy
    }
}
