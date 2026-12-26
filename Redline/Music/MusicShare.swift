import Foundation
#if canImport(Security)
import Security
#endif

// How beatsnav and Redline share music. This file is the same in both apps: change it in both.
//
// beatsnav leaves its shelf (the mix, liked songs and playlists) and what it is playing. Redline plays from the
// shelf in Drive mode and leaves notes about what was heard, skipped and liked, which beatsnav learns from.
// It all travels through a keychain group that only this developer's apps can open, and never leaves the phone.

public enum MusicShare {
    /// The keychain group without the team in front of it.
    public static let group = "com.playhead.shared"

    public struct Song: Codable, Hashable, Identifiable, Sendable {
        public var id: UUID
        public var title: String
        public var artist: String
        public var duration: TimeInterval
        /// Apple Music catalog id.
        public var appleID: String
        public var artwork: URL?

        public init(id: UUID, title: String, artist: String, duration: TimeInterval, appleID: String, artwork: URL?) {
            self.id = id
            self.title = title
            self.artist = artist
            self.duration = duration
            self.appleID = appleID
            self.artwork = artwork
        }

        // Short names, because a shelf holds thousands of songs.
        private enum CodingKeys: String, CodingKey { case id = "i", title = "t", artist = "a", duration = "d", appleID = "s", artwork = "w" }
    }

    public struct List: Codable, Hashable, Identifiable, Sendable {
        public enum Kind: String, Codable, Sendable { case mix, liked, playlist }
        public var id: String
        public var name: String
        public var kind: Kind
        /// Places in the shelf's songs.
        public var songs: [Int]

        public init(id: String, name: String, kind: Kind, songs: [Int]) {
            self.id = id
            self.name = name
            self.kind = kind
            self.songs = songs
        }
    }

    public struct Shelf: Codable, Equatable, Sendable {
        public var songs: [Song]
        public var lists: [List]
        public var liked: Set<UUID>

        public init(songs: [Song] = [], lists: [List] = [], liked: Set<UUID> = []) {
            self.songs = songs
            self.lists = lists
            self.liked = liked
        }

        public func songs(in list: List) -> [Song] { list.songs.compactMap { songs.indices.contains($0) ? songs[$0] : nil } }

        /// Adds a list, keeping each song once however many lists hold it.
        public mutating func add(id: String, name: String, kind: List.Kind, songs added: [Song]) {
            guard !added.isEmpty else { return }
            var places = Dictionary(uniqueKeysWithValues: songs.enumerated().map { ($1.id, $0) })
            let indexes = added.map { song -> Int in
                if let known = places[song.id] { return known }
                songs.append(song)
                places[song.id] = songs.count - 1
                return songs.count - 1
            }
            lists.append(List(id: id, name: name, kind: kind, songs: indexes))
        }
    }

    public enum Side: String, Codable, Sendable { case beatsnav, redline }

    /// What one of the apps was playing when it last looked.
    public struct Session: Codable, Equatable, Sendable {
        public var side: Side
        public var savedAt: Date
        public var isPlaying: Bool
        /// Seconds into the first song.
        public var position: TimeInterval
        /// The current song and the ones after it.
        public var songs: [Song]

        public init(side: Side, savedAt: Date = Date(), isPlaying: Bool, position: TimeInterval, songs: [Song]) {
            self.side = side
            self.savedAt = savedAt
            self.isPlaying = isPlaying
            self.position = position
            self.songs = songs
        }

        /// Which song is on by `date`, and how far in, if the music simply went on. Nil once all songs have ended.
        public func place(at date: Date) -> (index: Int, position: TimeInterval)? {
            guard !songs.isEmpty else { return nil }
            guard isPlaying else { return (0, position) }
            var elapsed = position + max(0, date.timeIntervalSince(savedAt))
            for (index, song) in songs.enumerated() {
                if song.duration <= 0 { return (index, 0) }
                if elapsed < song.duration { return (index, elapsed) }
                elapsed -= song.duration
            }
            return nil
        }
    }

    /// Something that happened in Redline that beatsnav should know.
    public struct Note: Codable, Equatable, Identifiable, Sendable {
        public var id: UUID
        public var song: UUID
        public var date: Date
        /// Share of the song that was heard, 0...1. Nil for a like.
        public var heard: Double?
        public var skipped: Bool?
        public var liked: Bool?

        public init(id: UUID = UUID(), song: UUID, date: Date = Date(), heard: Double? = nil, skipped: Bool? = nil, liked: Bool? = nil) {
            self.id = id
            self.song = song
            self.date = date
            self.heard = heard
            self.skipped = skipped
            self.liked = liked
        }
    }
}

#if canImport(Security)
/// Reads and writes what the two apps share. Safe to use off the main thread.
public struct MusicShareStore: Sendable {
    private let accessGroup: String
    private static let shelf = "beatsnav.shelf", session = "beatsnav.session", notes = "beatsnav.notes"
    /// Big values are kept in pieces, because the keychain is made for small ones.
    private static let piece = 120_000

    /// Nil when the app is signed without the shared group, as in the simulator.
    public init?() {
        guard let team = Self.team() else { return nil }
        accessGroup = "\(team).\(MusicShare.group)"
        let status = SecItemCopyMatching(query(Self.session, "0") as CFDictionary, nil)
        guard status == errSecSuccess || status == errSecItemNotFound else { return nil }
    }

    public func readShelf() -> MusicShare.Shelf? { read(Self.shelf) }
    public func write(_ shelf: MusicShare.Shelf) { write(shelf, to: Self.shelf) }
    public func readSession() -> MusicShare.Session? { read(Self.session) }
    public func write(_ session: MusicShare.Session) { write(session, to: Self.session) }

    public func post(_ note: MusicShare.Note) {
        guard let data = try? JSONEncoder().encode(note) else { return }
        set(data, Self.notes, note.id.uuidString)
    }

    /// The notes waiting, oldest first. They stay until `remove` is called, so none is lost if the app closes.
    public func readNotes() -> [MusicShare.Note] {
        var ask = query(Self.notes, nil)
        ask[kSecReturnData as String] = true
        ask[kSecMatchLimit as String] = kSecMatchLimitAll
        var found: CFTypeRef?
        guard SecItemCopyMatching(ask as CFDictionary, &found) == errSecSuccess, let items = found as? [Data] else { return [] }
        return items.compactMap { try? JSONDecoder().decode(MusicShare.Note.self, from: $0) }.sorted { $0.date < $1.date }
    }

    public func remove(_ note: MusicShare.Note) { SecItemDelete(query(Self.notes, note.id.uuidString) as CFDictionary) }

    // MARK: Keychain

    private func write<Value: Encodable>(_ value: Value, to service: String) {
        guard let plain = try? JSONEncoder().encode(value),
              let data = try? (plain as NSData).compressed(using: .zlib) as Data else { return }
        var pieces: [Data] = []
        for start in stride(from: 0, to: data.count, by: Self.piece) {
            pieces.append(data.subdata(in: start..<min(start + Self.piece, data.count)))
        }
        for (index, piece) in pieces.enumerated() { set(piece, service, String(index)) }
        // What is left of a longer value before it.
        var index = pieces.count
        while SecItemDelete(query(service, String(index)) as CFDictionary) == errSecSuccess { index += 1 }
    }

    /// Nil when there is nothing, or when the other app is in the middle of writing it.
    private func read<Value: Decodable>(_ service: String) -> Value? {
        var data = Data(), index = 0
        while let piece = get(service, String(index)) { data += piece; index += 1 }
        guard index > 0, let plain = try? (data as NSData).decompressed(using: .zlib) as Data else { return nil }
        return try? JSONDecoder().decode(Value.self, from: plain)
    }

    private func query(_ service: String, _ account: String?) -> [String: Any] {
        var query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccessGroup as String: accessGroup]
        if let account { query[kSecAttrAccount as String] = account }
        return query
    }

    private func get(_ service: String, _ account: String) -> Data? {
        var ask = query(service, account)
        ask[kSecReturnData as String] = true
        var found: CFTypeRef?
        guard SecItemCopyMatching(ask as CFDictionary, &found) == errSecSuccess else { return nil }
        return found as? Data
    }

    private func set(_ data: Data, _ service: String, _ account: String) {
        let item = query(service, account)
        let change: [String: Any] = [kSecValueData as String: data]
        guard SecItemUpdate(item as CFDictionary, change as CFDictionary) == errSecItemNotFound else { return }
        // Readable while the phone is locked in the car, but only on this phone.
        let new = item.merging([kSecValueData as String: data,
                                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]) { $1 }
        SecItemAdd(new as CFDictionary, nil)
    }

    /// The team in front of this app's own keychain group, read from an item of its own.
    private static func team() -> String? {
        var ask: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "beatsnav.team",
                                  kSecAttrAccount as String: "team", kSecReturnAttributes as String: true]
        var found: CFTypeRef?
        var status = SecItemCopyMatching(ask as CFDictionary, &found)
        if status == errSecItemNotFound {
            ask[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            status = SecItemAdd(ask as CFDictionary, &found)
        }
        guard status == errSecSuccess, let group = (found as? [String: Any])?[kSecAttrAccessGroup as String] as? String,
              let team = group.split(separator: ".").first else { return nil }
        return String(team)
    }
}
#endif
