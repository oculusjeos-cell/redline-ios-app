import Foundation

/// The songs Drive mode plays, in order, and the one that is on.
struct DriveQueue: Equatable {
    private(set) var songs: [MusicShare.Song] = []
    private(set) var index = 0
    /// What is playing, such as the name of a playlist.
    private(set) var name: String?

    var current: MusicShare.Song? { songs.indices.contains(index) ? songs[index] : nil }
    var left: Int { max(0, songs.count - index - 1) }

    init() {}
    init(_ songs: [MusicShare.Song], startingAt index: Int = 0, name: String? = nil) {
        self.songs = songs
        self.index = songs.indices.contains(index) ? index : 0
        self.name = name
    }

    @discardableResult
    mutating func next() -> Bool {
        guard left > 0 else { return false }
        index += 1
        return true
    }

    @discardableResult
    mutating func back() -> Bool {
        guard index > 0 else { return false }
        index -= 1
        return true
    }

    /// Follows the player to the song it is on by now. The nearest place ahead wins, then the nearest behind.
    /// Apple can answer with another copy of a song, whose number differs, so the title is the second way to tell.
    /// Returns false when the song isn't in the queue.
    mutating func follow(to appleID: String, title: String? = nil) -> Bool {
        if let place = nearest({ $0.appleID == appleID }) { index = place; return true }
        if let title, let place = nearest({ $0.title.caseInsensitiveCompare(title) == .orderedSame }) { index = place; return true }
        return false
    }

    private func nearest(_ matches: (MusicShare.Song) -> Bool) -> Int? {
        guard songs.indices.contains(index) else { return nil }
        return songs[index...].firstIndex(where: matches) ?? songs[..<index].lastIndex(where: matches)
    }

    /// Keeps the music going: adds songs from the mix that weren't played lately, once few are left.
    mutating func topUp(from mix: [MusicShare.Song], below few: Int = 5) {
        guard left < few, !mix.isEmpty else { return }
        let lately = Set(songs.suffix(60).map(\.id))
        let fresh = mix.filter { !lately.contains($0.id) }
        songs += fresh.isEmpty ? mix : fresh
    }
}
