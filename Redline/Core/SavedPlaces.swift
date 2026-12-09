import Foundation
import Observation

struct SavedPlace: Codable, Identifiable, Equatable, Sendable {
    enum Kind: String, Codable, CaseIterable, Identifiable, Sendable {
        case home = "Home", work = "Work", family = "Family", favorite = "Favorite"
        var id: Self { self }
        var symbol: String {
            switch self { case .home: "house.fill"; case .work: "briefcase.fill"; case .family: "figure.2.and.child.holdinghands"; case .favorite: "star.fill" }
        }
    }
    var id = UUID()
    var kind: Kind = .favorite
    var name: String
    var address: String
    let latitude: Double
    let longitude: Double
    var referenceAccuracyMeters: Double? = nil

    var isValid: Bool {
        Geo.valid(latitude: latitude, longitude: longitude) && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && name.count <= 200 && address.count <= 500
            && (referenceAccuracyMeters.map { $0.isFinite && (0...500).contains($0) } ?? true)
    }
    func matches(_ query: String) -> Bool {
        let words = query.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current).split(whereSeparator: \.isWhitespace)
        let haystack = "\(name) \(address)".folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
        return !words.isEmpty && words.allSatisfy { haystack.contains($0) }
    }
    static func distinct(_ values: [SavedPlace], limit: Int) -> [SavedPlace] {
        guard limit > 0 else { return [] }
        var result: [SavedPlace] = []
        for place in values where place.isValid {
            if !result.contains(where: { $0.name.localizedCaseInsensitiveCompare(place.name) == .orderedSame &&
                Geo.distance($0.latitude, $0.longitude, place.latitude, place.longitude) < 20 }) { result.append(place) }
            if result.count >= limit { break }
        }
        return result
    }
}

@MainActor @Observable
final class SavedPlaces {
    nonisolated static let key = "navigation.savedPlaces.v1"
    private(set) var places: [SavedPlace] = []
    private(set) var recents: [SavedPlace] = []
    private(set) var rejectedRecords = 0
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        reload()
    }

    /// Rereads the saved places, such as after iCloud sync brought another iPhone's.
    func reload() {
        let stored = Self.stored(in: defaults)
        places = stored.places
        recents = stored.recents
        rejectedRecords = stored.rejected
    }

    /// The places saved on this iPhone. Each record is checked on its own, so one bad record loses nothing else.
    nonisolated static func stored(in defaults: UserDefaults) -> (places: [SavedPlace], recents: [SavedPlace], rejected: Int) {
        guard let data = defaults.data(forKey: key) else { return ([], [], 0) }
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return ([], [], 1) }
        var rejected = 0
        func decode(_ key: String, limit: Int) -> [SavedPlace] {
            guard let rows = object[key] as? [Any] else { rejected += 1; return [] }
            var result: [SavedPlace] = []
            for row in rows {
                if let data = try? JSONSerialization.data(withJSONObject: row),
                   let place = try? JSONDecoder().decode(SavedPlace.self, from: data), place.isValid,
                   result.count < limit { result.append(place) } else { rejected += 1 }
            }
            return result
        }
        let places = decode("places", limit: 200)
        let recents = SavedPlace.distinct(decode("recents", limit: 40), limit: 40)
        return (places, recents, rejected)
    }

    enum SaveError: LocalizedError {
        case invalid, full
        var errorDescription: String? {
            switch self {
            case .invalid: "Choose a resolved place and a name first."
            case .full: "You can save up to 200 places. Remove one before adding another."
            }
        }
    }
    func save(_ place: SavedPlace) throws {
        guard place.isValid else { throw SaveError.invalid }
        var values = places.filter { $0.id != place.id && !((place.kind == .home || place.kind == .work) && $0.kind == place.kind) }
        guard values.count < 200 else { throw SaveError.full }
        values.append(place)
        places = values
        persist()
    }
    func remove(_ id: UUID) { places.removeAll { $0.id == id }; persist() }
    func remember(_ place: SavedPlace) {
        guard place.isValid else { return }
        recents = SavedPlace.distinct([place] + recents, limit: 40)
        persist()
    }
    private func persist() {
        struct Value: Encodable { let places: [SavedPlace]; let recents: [SavedPlace] }
        if let data = try? JSONEncoder().encode(Value(places: places, recents: recents)) { defaults.set(data, forKey: Self.key) }
    }
}

enum MapHUDPolicy {
    static func speedMPH(_ speedMPS: Double?) -> Double? {
        guard let speedMPS, speedMPS.isFinite, speedMPS >= 0 else { return nil }
        return speedMPS * 2.236_936_29
    }
    static func showsSpeed(activeGuidance: Bool, connected: Bool, hidden: Bool) -> Bool { !hidden && (activeGuidance || connected) }
    static func needleDegrees(mph: Double) -> Double { 180 + min(120, max(0, mph.isFinite ? mph : 0)) * 1.5 }
}
