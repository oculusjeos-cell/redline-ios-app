import Foundation

/// An Atlas visit is observed stationary time, not an endpoint or a trip counter.
/// Missing recording time never supplies dwell or evidence that someone left a place.
enum AtlasVisits {
    static let minimumDwell: TimeInterval = 180
    static let placeRadius = 35.0
    static let excursionDistance = 150.0

    struct Place: Identifiable, Sendable {
        let id: UUID
        let latitude: Double
        let longitude: Double
        var address: String?
        var visits: Int
        var lastSeen: Date
    }

    struct Snapshot: Sendable {
        let routes: [[TripPoint]]
        let places: [Place]
        let rejectedStops: Int
    }

    private struct Candidate {
        let stop: TripStop
        let address: String?
    }

    /// Immutable mapData values arrive from TripStore's read context. Run this once off main.
    static func build(_ trips: [TripDetail]) throws -> Snapshot {
        var candidates: [Candidate] = []
        var rejected = 0
        var routes: [[TripPoint]] = []
        var points: [TripPoint] = []
        for trip in trips {
            try Task.checkCancellation()
            if !trip.points.isEmpty { routes.append(trip.points) }
            points.append(contentsOf: trip.points.filter {
                Geo.valid(latitude: $0.latitude, longitude: $0.longitude) && $0.timestamp.timeIntervalSince1970.isFinite
            })
            for stop in trip.stops {
                try Task.checkCancellation()
                guard Geo.valid(latitude: stop.latitude, longitude: stop.longitude),
                      stop.duration.isFinite, stop.duration >= 0,
                      stop.startedAt >= trip.summary.startedAt,
                      stop.endedAt <= trip.summary.endedAt else { rejected += 1; continue }
                guard stop.duration >= minimumDwell else { continue }
                let endpoints = [(trip.points.first, trip.summary.startAddress),
                                 (trip.points.last, trip.summary.endAddress)]
                let address = endpoints.compactMap { point, name -> String? in
                    guard let point, let name = cleanName(name),
                          Geo.distance(stop.latitude, stop.longitude, point.latitude, point.longitude) <= placeRadius else { return nil }
                    return name
                }.first
                candidates.append(Candidate(stop: stop, address: address))
            }
        }
        points.sort { $0.timestamp < $1.timestamp }
        candidates.sort {
            if $0.stop.startedAt != $1.stop.startedAt { return $0.stop.startedAt < $1.stop.startedAt }
            return $0.stop.id.uuidString < $1.stop.id.uuidString
        }
        var places: [Place] = []
        var lastEnd: [Date] = []
        var cells: [Cell: [Int]] = [:]
        for candidate in candidates {
            try Task.checkCancellation()
            let stop = candidate.stop
            let cell = Cell(stop.latitude, stop.longitude)
            var closest = placeRadius
            var match: Int?
            for neighbor in cell.neighbors {
                for index in cells[neighbor, default: []] {
                    let place = places[index]
                    // Two saved, differently named nearby places stay separate.
                    if let a = place.address, let b = candidate.address,
                       a.localizedCaseInsensitiveCompare(b) != .orderedSame { continue }
                    let distance = Geo.distance(stop.latitude, stop.longitude, place.latitude, place.longitude)
                    if distance <= closest { closest = distance; match = index }
                }
            }
            if let index = match {
                if stop.startedAt > lastEnd[index],
                   hasExcursion(points, after: lastEnd[index], before: stop.startedAt, from: places[index]) {
                    places[index].visits += 1
                }
                // Fragmented/overlapping recordings at one place remain one visit. Do not sum dwell.
                lastEnd[index] = max(lastEnd[index], stop.endedAt)
                places[index].lastSeen = max(places[index].lastSeen, stop.endedAt)
                if places[index].address == nil { places[index].address = candidate.address }
            } else {
                let index = places.count
                places.append(Place(id: stop.id, latitude: stop.latitude, longitude: stop.longitude,
                                    address: candidate.address, visits: 1, lastSeen: stop.endedAt))
                lastEnd.append(stop.endedAt)
                cells[cell, default: []].append(index)
            }
        }
        places.sort {
            if $0.visits != $1.visits { return $0.visits > $1.visits }
            if $0.lastSeen != $1.lastSeen { return $0.lastSeen > $1.lastSeen }
            return $0.id.uuidString < $1.id.uuidString
        }
        return Snapshot(routes: routes, places: places, rejectedStops: rejected)
    }

    static func cleanName(_ name: String?) -> String? {
        guard let name else { return nil }
        let value = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : String(value.prefix(200))
    }

    private static func hasExcursion(_ points: [TripPoint], after start: Date, before end: Date, from place: Place) -> Bool {
        var lower = 0
        var upper = points.count
        while lower < upper {
            let middle = (lower + upper) / 2
            if points[middle].timestamp <= start { lower = middle + 1 } else { upper = middle }
        }
        for point in points[lower...] {
            if point.timestamp >= end { break }
            // An inaccurate fix is not proof of a distinct visit. An observed point may be
            // in another trip; its timestamp/location prove departure, not the recording gap.
            if point.horizontalAccuracy.isFinite, point.horizontalAccuracy >= 0, point.horizontalAccuracy <= 50,
               Geo.distance(place.latitude, place.longitude, point.latitude, point.longitude) - point.horizontalAccuracy >= excursionDistance {
                return true
            }
        }
        return false
    }

    /// Cartesian meter grid handles longitude wrap and polar latitudes without special cases.
    private struct Cell: Hashable {
        let x: Int
        let y: Int
        let z: Int
        init(_ latitude: Double, _ longitude: Double) {
            let lat = latitude * .pi / 180
            let lon = longitude * .pi / 180
            let scale = 6_371_000 / placeRadius
            x = Int(floor(cos(lat) * cos(lon) * scale))
            y = Int(floor(cos(lat) * sin(lon) * scale))
            z = Int(floor(sin(lat) * scale))
        }
        private init(x: Int, y: Int, z: Int) { self.x = x; self.y = y; self.z = z }
        var neighbors: [Cell] {
            (-1...1).flatMap { dx in (-1...1).flatMap { dy in (-1...1).map { dz in
                Cell(x: x + dx, y: y + dy, z: z + dz)
            } } }
        }
    }
}

/// Small local view preferences. These never mutate or delete a trip, and are not a trip schema migration.
struct AtlasPreferences: Codable {
    struct Entry: Codable {
        let latitude: Double
        let longitude: Double
        let sourceAddress: String?
        var name: String?
        var automaticName: Bool?
        var hidden: Bool

        func matches(_ place: AtlasVisits.Place) -> Bool {
            if let a = sourceAddress, let b = place.address,
               a.localizedCaseInsensitiveCompare(b) != .orderedSame { return false }
            return Geo.distance(latitude, longitude, place.latitude, place.longitude) <= AtlasVisits.placeRadius
        }
    }
    var entries: [Entry] = []
    static let key = "atlas.places.v1"

    init(data: Data?) {
        if let data, let saved = try? JSONDecoder().decode(Self.self, from: data) {
            entries = saved.entries.filter { Geo.valid(latitude: $0.latitude, longitude: $0.longitude) }
        }
    }
    var data: Data? { try? JSONEncoder().encode(self) }
    func entry(for place: AtlasVisits.Place) -> Entry? {
        entries.last { $0.matches(place) }
    }
    mutating func update(_ place: AtlasVisits.Place, name: String? = nil, hidden: Bool? = nil, automaticName: Bool = false) {
        if let index = entries.lastIndex(where: { $0.matches(place) }) {
            if let name = AtlasVisits.cleanName(name) {
                entries[index].name = name
                entries[index].automaticName = automaticName
            }
            if let hidden { entries[index].hidden = hidden }
        } else {
            entries.append(Entry(latitude: place.latitude, longitude: place.longitude, sourceAddress: place.address,
                                 name: AtlasVisits.cleanName(name), automaticName: automaticName, hidden: hidden ?? false))
        }
        // Bound the name cache. A user's explicit hide must not expire as other names are cached.
        while entries.filter({ $0.automaticName == true && !$0.hidden }).count > 256,
              let index = entries.firstIndex(where: { $0.automaticName == true && !$0.hidden }) { entries.remove(at: index) }
    }
    mutating func restoreHidden() {
        for index in entries.indices { entries[index].hidden = false }
    }
}
