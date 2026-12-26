import XCTest
@testable import Redline

@MainActor
final class DriveMusicTests: XCTestCase {
    private func song(_ name: String, _ duration: TimeInterval = 200) -> MusicShare.Song {
        MusicShare.Song(id: UUID(), title: name, artist: "Artist", duration: duration, appleID: "id-\(name)", artwork: nil)
    }

    func testQueueFollowsThePlayerAheadBehindAndByTitle() {
        let songs = ["a", "b", "c", "a"].map { song($0) }
        var queue = DriveQueue(songs, startingAt: 1)
        XCTAssertTrue(queue.follow(to: "id-a"))
        XCTAssertEqual(queue.index, 3, "The nearest place ahead comes first")
        XCTAssertTrue(queue.follow(to: "id-b"))
        XCTAssertEqual(queue.index, 1)
        XCTAssertTrue(queue.follow(to: "another copy", title: "C"))
        XCTAssertEqual(queue.index, 2)
        XCTAssertFalse(queue.follow(to: "unknown", title: "Unknown"))
        XCTAssertEqual(queue.index, 2)
        var empty = DriveQueue()
        XCTAssertFalse(empty.follow(to: "id-a"))
        XCTAssertFalse(empty.next())
    }

    func testQueueTopsUpWithSongsNotPlayedLately() {
        let mix = (0..<10).map { song("m\($0)") }
        var queue = DriveQueue([mix[0], mix[1]])
        queue.topUp(from: mix)
        XCTAssertEqual(queue.songs.count, 10)
        XCTAssertEqual(Set(queue.songs.map(\.id)).count, 10)
        queue.topUp(from: mix)
        XCTAssertEqual(queue.songs.count, 10, "Nothing is added while enough is left")
    }

    func testSessionKeepsUpWithMusicThatWentOn() {
        let start = Date(timeIntervalSince1970: 1_000)
        var session = MusicShare.Session(side: .beatsnav, savedAt: start, isPlaying: true, position: 50,
                                         songs: [song("a", 100), song("b", 60), song("c", 60)])
        XCTAssertEqual(session.place(at: start.addingTimeInterval(20))?.index, 0)
        XCTAssertEqual(session.place(at: start.addingTimeInterval(20))?.position, 70)
        XCTAssertEqual(session.place(at: start.addingTimeInterval(65))?.index, 1)
        XCTAssertEqual(session.place(at: start.addingTimeInterval(65))?.position, 15)
        XCTAssertNil(session.place(at: start.addingTimeInterval(500)))
        session.isPlaying = false
        XCTAssertEqual(session.place(at: start.addingTimeInterval(500))?.position, 50)
    }

    func testShelfKeepsEachSongOnce() throws {
        let songs = ["a", "b", "c"].map { song($0) }
        var shelf = MusicShare.Shelf(liked: [songs[0].id])
        shelf.add(id: "1", name: "One", kind: .playlist, songs: [songs[0], songs[1]])
        shelf.add(id: "2", name: "Two", kind: .playlist, songs: [songs[1], songs[2]])
        shelf.add(id: "3", name: "Empty", kind: .playlist, songs: [])
        XCTAssertEqual(shelf.songs.count, 3)
        XCTAssertEqual(shelf.lists.count, 2)
        let back = try JSONDecoder().decode(MusicShare.Shelf.self, from: JSONEncoder().encode(shelf))
        XCTAssertEqual(back, shelf)
        XCTAssertEqual(back.songs(in: back.lists[1]).map(\.title), ["b", "c"])
    }

    func testPlaySkipLikeAndPause() async throws {
        let music = DriveMusic(fixture: true)
        music.refresh()
        XCTAssertEqual(music.status, .ready)
        XCTAssertFalse(music.isPlaying)
        let first = try XCTUnwrap(music.current)
        music.toggle()
        try await waits { music.isPlaying }
        XCTAssertEqual(music.current, first)
        music.next()
        let second = try XCTUnwrap(music.current)
        XCTAssertNotEqual(second, first)
        music.previous()
        XCTAssertEqual(music.current, first)
        XCTAssertTrue(music.liked.contains(first.id))
        music.toggleLike()
        XCTAssertFalse(music.liked.contains(first.id))
        music.toggle()
        XCTAssertFalse(music.isPlaying)
        let list = try XCTUnwrap(music.lists.last)
        music.play(list)
        try await waits { music.isPlaying }
        XCTAssertEqual(music.queue.name, list.name)
    }

    /// A pause for directions gives the music back, unless the driver paused it meanwhile.
    func testMusicComesBackAfterDirections() async throws {
        UserDefaults.standard.set(true, forKey: DriveMusic.pausesForVoiceKey)
        defer { UserDefaults.standard.removeObject(forKey: DriveMusic.pausesForVoiceKey) }
        let music = DriveMusic(fixture: true)
        music.refresh()
        music.toggle()
        try await waits { music.isPlaying }
        music.voice(speaking: true)
        XCTAssertTrue(music.isPlaying, "The key doesn't flicker for a spoken line")
        music.voice(speaking: false)
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertTrue(music.isPlaying)
        music.voice(speaking: true)
        music.toggle()
        music.voice(speaking: false)
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertFalse(music.isPlaying)
    }

    func testDriveModeTurnsTheScreen() {
        XCTAssertEqual(DriveMode.shared.orientations, .portrait)
    }

    private func waits(_ condition: () -> Bool) async throws {
        for _ in 0..<50 where !condition() { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(condition())
    }
}
