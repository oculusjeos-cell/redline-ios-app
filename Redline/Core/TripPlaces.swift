import Foundation

/// Where a saved trip ended: its last recorded fix.
struct TripEnd: Sendable, Equatable {
    let latitude: Double
    let longitude: Double
}

/// Trips gathered by the place they ended at, for the Trips list.
struct TripPlaceGroup: Identifiable, Sendable {
    /// Stable across launches: "saved:<SavedPlace id>", "place:<oldest trip id>", "name:<folded name>" or "unnamed".
    let id: String
    let name: String
    let detail: String?
    let symbol: String
    /// Where the place is: the saved place, else the first trip end that founded it. Nil for trips with no end fix.
    let anchor: TripEnd?
    /// Newest first.
    let trips: [TripSummary]
    var count: Int { trips.count }
    var latest: Date { trips.first?.startedAt ?? .distantPast }

    /// A trip ending this close to a saved place belongs to it.
    static let savedRadius = 150.0
    /// Trips with no place name join a place whose first end lies this close, whatever their street address.
    static let clusterRadius = 120.0
    /// Trips with the same name join one place only this close, so two branches of one chain stay apart.
    static let sameNameRadius = 1_000.0

    /// Groups trips by destination: a saved place first, then the place name, then nearby ends.
    /// Trips are taken oldest first, so a place keeps the id of the trip that founded it.
    /// The result runs from the most recent place to the oldest, ties by id.
    static func groups(_ trips: [TripSummary], ends: [UUID: TripEnd] = [:], saved: [SavedPlace] = []) -> [TripPlaceGroup] {
        var drafts: [Draft] = []
        var index: [String: Int] = [:]
        let ordered = trips.sorted { $0.startedAt != $1.startedAt ? $0.startedAt < $1.startedAt : $0.id.uuidString < $1.id.uuidString }

        for trip in ordered {
            let end = ends[trip.id].flatMap { Geo.valid(latitude: $0.latitude, longitude: $0.longitude) ? $0 : nil }
            let label = Label(trip)
            let key: String
            if let end, let place = nearestSaved(to: end, in: saved) {
                key = "saved:\(place.id.uuidString)"
                if index[key] == nil { index[key] = drafts.count; drafts.append(Draft(id: key, saved: place, anchor: end, folded: nil)) }
            } else if let end {
                let match = drafts.firstIndex { draft in
                    guard draft.saved == nil, let anchor = draft.anchor else { return false }
                    let meters = Geo.distance(anchor.latitude, anchor.longitude, end.latitude, end.longitude)
                    if let folded = label.folded, folded == draft.folded { return meters <= sameNameRadius }
                    // Two different place names stay apart. An address line joins whatever ends beside it.
                    return !(label.isPlaceName && draft.namedByPlace) && meters <= clusterRadius
                }
                if let match { key = drafts[match].id } else {
                    key = "place:\(trip.id.uuidString)"
                    index[key] = drafts.count
                    drafts.append(Draft(id: key, saved: nil, anchor: end, folded: label.folded, namedByPlace: label.isPlaceName))
                }
            } else if let folded = label.folded {
                key = drafts.first { $0.saved == nil && $0.folded == folded }?.id ?? "name:\(folded)"
                if index[key] == nil { index[key] = drafts.count; drafts.append(Draft(id: key, saved: nil, anchor: nil, folded: folded, namedByPlace: label.isPlaceName)) }
            } else {
                key = "unnamed"
                if index[key] == nil { index[key] = drafts.count; drafts.append(Draft(id: key, saved: nil, anchor: nil, folded: nil)) }
            }
            if let position = index[key] { drafts[position].trips.append(trip) }
        }

        return drafts.map { draft in
            let newest = Array(draft.trips.reversed())
            let labels = newest.map(Label.init)
            let named = labels.first { $0.isPlaceName } ?? labels.first { $0.text != nil }
            let name: String
            let detail: String?
            let symbol: String
            var anchor = draft.anchor
            if let place = draft.saved {
                anchor = TripEnd(latitude: place.latitude, longitude: place.longitude)
                name = place.name
                detail = AtlasVisits.cleanName(place.address)
                symbol = place.kind.symbol
            } else {
                name = named?.text ?? "Unnamed destination"
                detail = named?.detail
                symbol = "mappin"
            }
            return TripPlaceGroup(id: draft.id, name: name, detail: detail, symbol: symbol, anchor: anchor, trips: newest)
        }
        .sorted { $0.latest != $1.latest ? $0.latest > $1.latest : $0.id < $1.id }
    }

    /// The place whose anchor lies nearest a coordinate, within `savedRadius`: "N trips" on a map place card.
    static func group(near latitude: Double, longitude: Double, in groups: [TripPlaceGroup]) -> TripPlaceGroup? {
        guard Geo.valid(latitude: latitude, longitude: longitude) else { return nil }
        var best: TripPlaceGroup?
        var bestMeters = Double.infinity
        for group in groups {
            guard let anchor = group.anchor else { continue }
            let meters: Double = Geo.distance(anchor.latitude, anchor.longitude, latitude, longitude)
            guard meters <= savedRadius else { continue }
            if meters < bestMeters || (meters == bestMeters && group.id < (best?.id ?? "")) {
                best = group
                bestMeters = meters
            }
        }
        return best
    }

    private struct Draft {
        let id: String
        let saved: SavedPlace?
        let anchor: TripEnd?
        let folded: String?
        var namedByPlace = false
        var trips: [TripSummary] = []
    }

    /// The words a trip's destination is known by: its place name, else the first line of its address.
    private struct Label {
        let text: String?
        let detail: String?
        let isPlaceName: Bool
        var folded: String? { text.map { $0.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil) } }

        init(_ trip: TripSummary) {
            let address = AtlasVisits.cleanName(trip.endAddress)
            let lines = address?.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } ?? []
            if let place = EndpointName.clean(trip.endPlaceName, address: address) {
                text = place
                detail = address
                isPlaceName = true
            } else if let first = lines.first {
                text = first
                detail = lines.count > 1 ? lines.dropFirst().joined(separator: ", ") : nil
                isPlaceName = false
            } else {
                text = nil
                detail = nil
                isPlaceName = false
            }
        }
    }

    private static func nearestSaved(to end: TripEnd, in saved: [SavedPlace]) -> SavedPlace? {
        saved.lazy
            .filter(\.isValid)
            .map { ($0, Geo.distance($0.latitude, $0.longitude, end.latitude, end.longitude)) }
            .filter { $0.1 <= savedRadius }
            .min { $0.1 < $1.1 }?.0
    }
}
