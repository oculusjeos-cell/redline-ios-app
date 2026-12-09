import CryptoKit
import Foundation

// The pure half of iCloud sync: what each side holds, what this iPhone last agreed with iCloud, and what a pass
// does about the difference. Nothing here touches files, so every rule is covered by unit tests.

/// What this iPhone and iCloud last agreed on for one trip or one profile section.
struct SyncLedgerEntry: Codable, Equatable, Sendable {
    /// The local content hash at the last agreement.
    var localHash: String
    /// The iCloud file's stamp (its change date) at the last agreement.
    var cloudStamp: String?
}

/// This iPhone's memory of the last agreement with iCloud, kept per Apple account. A missing ledger means a
/// first sync: nothing is deleted on either side, everything is merged.
struct SyncLedger: Codable, Equatable, Sendable {
    var account: String
    var trips: [UUID: SyncLedgerEntry] = [:]
    var sections: [String: SyncLedgerEntry] = [:]
    var lastSync: Date?
}

enum SyncHash {
    static func of(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Stable bytes for hashing and comparing: sorted keys. Dates keep the default form, which carries a date's
    /// exact value, so a trip reads back from iCloud bit for bit the same.
    static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    static func decoder() -> JSONDecoder { JSONDecoder() }

    static func of<Value: Encodable>(_ value: Value) -> String {
        (try? encoder().encode(value)).map(of) ?? ""
    }
}

// MARK: - Trips

enum TripSyncAction: Equatable, Sendable {
    /// Write this iPhone's trip to iCloud.
    case upload(UUID)
    /// A trip only iCloud has: bring it here.
    case download(UUID)
    /// iCloud's copy changed (a rename, an address): replace the local summary with it.
    case refresh(UUID)
    /// Both sides hold the trip but this iPhone has no agreement for it yet: compare, keep this iPhone's copy if
    /// they differ.
    case reconcile(UUID)
    /// Another iPhone deleted this trip after it synced here.
    case deleteLocal(UUID)
    /// This iPhone deleted the trip after it synced: delete it in iCloud too.
    case deleteCloud(UUID)
}

struct TripSyncPlan: Equatable, Sendable {
    var actions: [TripSyncAction] = []
    /// Ledger entries for trips gone from both sides.
    var forget: Set<UUID> = []

    var uploads: Int { actions.filter { if case .upload = $0 { true } else { false } }.count }
    var downloads: Int { actions.filter { if case .download = $0 { true } else { false } }.count }
    var localDeletes: Int { actions.filter { if case .deleteLocal = $0 { true } else { false } }.count }
    var cloudDeletes: Int { actions.filter { if case .deleteCloud = $0 { true } else { false } }.count }

    /// - Parameters:
    ///   - local: this iPhone's finished trips, by id, with each summary's hash.
    ///   - cloud: iCloud's trip files, by id, with each file's stamp. A nil stamp is a file whose details have not
    ///     reached this iPhone yet: it counts as present and unchanged.
    ///   - tombstones: trips another iPhone deleted.
    ///   - ledger: the last agreement, per trip.
    static func make(local: [UUID: String], cloud: [UUID: String?], tombstones: Set<UUID>,
                     ledger: [UUID: SyncLedgerEntry]) -> TripSyncPlan {
        var plan = TripSyncPlan()
        for id in local.keys.sorted(by: { $0.uuidString < $1.uuidString }) {
            let hash = local[id]!
            let entry = ledger[id]
            if tombstones.contains(id) {
                // Deleted elsewhere. Respect it only when this iPhone's copy is the one that was agreed; a copy
                // changed here since then is kept and sent back up, so nothing is lost.
                if let entry, entry.localHash == hash { plan.actions.append(.deleteLocal(id)) }
                else { plan.actions.append(.upload(id)) }
                continue
            }
            guard let stamp = cloud[id] else {
                // iCloud has no file: first sync, a new trip, or a file removed outside Redline. Send it up.
                plan.actions.append(.upload(id))
                continue
            }
            guard let entry else {
                plan.actions.append(.reconcile(id))
                continue
            }
            let localChanged = entry.localHash != hash
            let cloudChanged = stamp != nil && entry.cloudStamp != stamp
            switch (localChanged, cloudChanged) {
            case (true, true): plan.actions.append(.reconcile(id))
            case (true, false): plan.actions.append(.upload(id))
            case (false, true): plan.actions.append(.refresh(id))
            case (false, false): break
            }
        }
        for id in cloud.keys.sorted(by: { $0.uuidString < $1.uuidString }) where local[id] == nil {
            if ledger[id] != nil, !tombstones.contains(id) { plan.actions.append(.deleteCloud(id)) }
            else if !tombstones.contains(id) { plan.actions.append(.download(id)) }
        }
        for id in ledger.keys where local[id] == nil && cloud[id] == nil { plan.forget.insert(id) }
        for id in tombstones where local[id] == nil { plan.forget.insert(id) }
        return plan
    }

    /// A pass that would delete most of a library on either side is held back: that pattern means a store that
    /// failed to open or a damaged iCloud folder, not a driver deleting trips.
    func isSafe(localCount: Int, cloudCount: Int) -> Bool {
        func safe(_ deletes: Int, of count: Int) -> Bool { deletes <= 5 || Double(deletes) <= Double(count) * 0.5 }
        return safe(localDeletes, of: localCount) && safe(cloudDeletes, of: cloudCount)
    }
}

// MARK: - Profile sections

/// Saved places, the Garage and settings each sync as one small file.
enum SyncSection: String, CaseIterable, Codable, Sendable {
    case places, garage, settings
}

enum SectionSyncAction: Equatable, Sendable {
    case none
    /// Send this iPhone's copy up.
    case upload
    /// Take iCloud's copy.
    case apply
    /// Both changed, or a first sync with data on both sides: merge them, keep the result here, send it up.
    case merge
}

enum SectionSyncPlan {
    /// - Parameters:
    ///   - localHash: the hash of this iPhone's section.
    ///   - localEmpty: this iPhone has nothing in the section.
    ///   - cloudStamp: iCloud's file stamp, nil when iCloud has no file; `.some(nil)` when the file exists but
    ///     its details have not arrived.
    static func action(localHash: String, localEmpty: Bool, cloudStamp: String??, entry: SyncLedgerEntry?) -> SectionSyncAction {
        guard let cloudStamp else { return localEmpty ? .none : .upload }
        guard let entry else { return localEmpty ? .apply : .merge }
        let localChanged = entry.localHash != localHash
        let cloudChanged = cloudStamp != nil && entry.cloudStamp != cloudStamp
        switch (localChanged, cloudChanged) {
        case (true, true): return .merge
        case (true, false): return .upload
        case (false, true): return .apply
        case (false, false): return .none
        }
    }
}

// MARK: - Settings

/// One stored preference, as UserDefaults keeps it.
enum SyncedSettingValue: Codable, Equatable, Sendable {
    case bool(Bool), int(Int), double(Double), string(String), data(Data)

    init?(_ object: Any) {
        switch object {
        case let value as Data: self = .data(value)
        case let value as String: self = .string(value)
        case let value as NSNumber:
            // NSNumber bridges Bool, Int and Double alike; its type code tells them apart.
            if CFGetTypeID(value) == CFBooleanGetTypeID() { self = .bool(value.boolValue) }
            else if CFNumberIsFloatType(value) { self = .double(value.doubleValue) }
            else { self = .int(value.intValue) }
        default: return nil
        }
    }

    var object: Any {
        switch self {
        case .bool(let value): return value
        case .int(let value): return value
        case .double(let value): return value
        case .string(let value): return value
        case .data(let value): return value
        }
    }
}

/// The preferences that follow the driver to a new iPhone. Bluetooth adapter links, keys and tokens, parking and
/// anything about this iPhone's own state stay on the iPhone.
enum SyncedSettings {
    static let keys: [String] = [
        "map.style", "map.pitch", "navigation.map.style", "navigation.map.pitch", "trips.placeOrder",
        "navigation.default.avoidHighways", "navigation.default.avoidTolls", "navigation.avoidHighways", "navigation.avoidTolls",
        "nearby.radiusMiles", "navigation.voiceMode", "navigation.liveAlerts", "navigation.postedLimits",
        "navigation.alternateRoadServer.v1", "atlas.places.v1", "car.name.v1", "navigation.voice.identifier",
    ]

    static func capture(_ defaults: UserDefaults) -> [String: SyncedSettingValue] {
        var values: [String: SyncedSettingValue] = [:]
        for key in keys {
            if let object = defaults.object(forKey: key), let value = SyncedSettingValue(object) { values[key] = value }
        }
        return values
    }

    /// Writes iCloud's values. A preference iCloud does not have keeps this iPhone's value.
    static func apply(_ values: [String: SyncedSettingValue], to defaults: UserDefaults) {
        for key in keys {
            guard let value = values[key] else { continue }
            if let current = defaults.object(forKey: key).flatMap(SyncedSettingValue.init), current == value { continue }
            defaults.set(value.object, forKey: key)
        }
    }

    /// Both iPhones changed settings: the newer copy wins, and anything only one side has is kept.
    static func merge(local: [String: SyncedSettingValue], cloud: [String: SyncedSettingValue], cloudNewer: Bool) -> [String: SyncedSettingValue] {
        cloudNewer ? local.merging(cloud) { _, cloud in cloud } : cloud.merging(local) { _, local in local }
    }
}

// MARK: - Places and Garage

struct SyncedPlaces: Codable, Equatable, Sendable {
    var places: [SavedPlace]
    var recents: [SavedPlace]

    var isEmpty: Bool { places.isEmpty && recents.isEmpty }

    /// A union by id, so neither iPhone loses a place. Where both have the same place, `preferred` wins; where both
    /// have a different Home (or Work), `preferred`'s stays and the other becomes a favorite, so it is not lost.
    static func merge(preferred: SyncedPlaces, other: SyncedPlaces) -> SyncedPlaces {
        var places = preferred.places
        for var place in other.places where !places.contains(where: { $0.id == place.id }) {
            if (place.kind == .home || place.kind == .work), places.contains(where: { $0.kind == place.kind }) { place.kind = .favorite }
            places.append(place)
        }
        return SyncedPlaces(places: Array(places.prefix(200)), recents: SavedPlace.distinct(preferred.recents + other.recents, limit: 40))
    }
}

struct SyncedGarage: Codable, Equatable, Sendable {
    /// Cars without their Bluetooth adapter link, which belongs to one iPhone.
    var cars: [GarageCar]
    /// The hash of each car's photo, by car id (as text, so the file's bytes are stable).
    var photos: [String: String]

    var isEmpty: Bool { cars.isEmpty }

    static func portable(_ car: GarageCar) -> GarageCar {
        var car = car
        car.adapterID = nil
        car.adapterName = nil
        return car
    }

    /// A union by id, in `preferred`'s order, then the other side's new cars.
    static func merge(preferred: SyncedGarage, other: SyncedGarage) -> SyncedGarage {
        var cars = preferred.cars
        var photos = preferred.photos
        for car in other.cars where !cars.contains(where: { $0.id == car.id }) {
            cars.append(car)
            if let photo = other.photos[car.id.uuidString] { photos[car.id.uuidString] = photo }
        }
        return SyncedGarage(cars: cars, photos: photos)
    }

    /// iCloud's cars, with this iPhone's own adapter links put back on the cars that had them.
    func applying(adaptersFrom local: [GarageCar]) -> [GarageCar] {
        cars.map { car in
            var car = car
            if let mine = local.first(where: { $0.id == car.id }) {
                car.adapterID = mine.adapterID
                car.adapterName = mine.adapterName
            }
            return car
        }
    }
}

// MARK: - Files

/// One file in the iCloud folder, sealed with when and where it was written.
struct SyncEnvelope<Payload: Codable>: Codable {
    var version = 1
    var writtenAt: Date
    var device: String
    var payload: Payload
}

enum SyncCodec {
    enum Failure: Error { case unreadable }

    static func seal<Payload: Codable>(_ payload: Payload, device: String, at date: Date = Date()) throws -> Data {
        let data = try SyncHash.encoder().encode(SyncEnvelope(writtenAt: date, device: device, payload: payload))
        return try (data as NSData).compressed(using: .lzfse) as Data
    }

    static func open<Payload: Codable>(_ data: Data, as type: Payload.Type) throws -> SyncEnvelope<Payload> {
        guard let raw = try? (data as NSData).decompressed(using: .lzfse) as Data else { throw Failure.unreadable }
        let envelope = try SyncHash.decoder().decode(SyncEnvelope<Payload>.self, from: raw)
        guard envelope.version == 1 else { throw Failure.unreadable }
        return envelope
    }

    /// iCloud names: `<uuid>.trip` for a trip, `<uuid>.deleted` for a deletion. A file whose content has not
    /// downloaded can show as `.<name>.icloud`.
    static func parse(_ filename: String) -> (id: UUID, deleted: Bool)? {
        var name = filename
        if name.hasPrefix("."), name.hasSuffix(".icloud") { name = String(name.dropFirst().dropLast(7)) }
        let parts = name.split(separator: ".")
        guard parts.count == 2, let id = UUID(uuidString: String(parts[0])) else { return nil }
        switch parts[1] {
        case "trip": return (id, false)
        case "deleted": return (id, true)
        default: return nil
        }
    }

    /// Change dates as whole milliseconds, so the same file reads the same from every listing.
    static func stamp(_ date: Date?) -> String? {
        date.map { String(Int64(($0.timeIntervalSince1970 * 1000).rounded())) }
    }

    /// The light checks a trip from iCloud must pass before it joins the library.
    static func usable(_ trip: TripDetail, id: UUID) -> Bool {
        let summary = trip.summary
        return summary.id == id && summary.pointCount == trip.points.count && summary.startedAt <= summary.endedAt
            && trip.points.allSatisfy { Geo.valid(latitude: $0.latitude, longitude: $0.longitude) }
    }
}
