import AVFAudio
import Foundation
import MediaPlayer
import Observation

/// beatsnav's music in Drive mode. iOS gives no app a hold on another app's player, so Redline plays from the
/// library beatsnav shares, and tells beatsnav what was heard.
@MainActor @Observable
final class DriveMusic {
    enum Status { case loading, empty, ready }

    private(set) var status = Status.loading
    private(set) var lists: [MusicShare.List] = []
    private(set) var queue = DriveQueue()
    private(set) var isPlaying = false
    private(set) var isLoading = false
    private(set) var time: TimeInterval = 0
    private(set) var liked: Set<UUID> = []
    /// Why nothing plays, in a few words.
    private(set) var problem: String?
    /// Apple Music was refused for Redline, which only iPhone Settings can change.
    private(set) var isRefused = false

    var current: MusicShare.Song? { queue.current }

    /// Pauses the music for spoken directions instead of lowering it.
    static let pausesForVoiceKey = "drive.music.pausesForVoice"

    @ObservationIgnored private var shelf = MusicShare.Shelf()
    @ObservationIgnored private let engine: any DriveMusicEngine
    @ObservationIgnored private let store: MusicShareStore?
    @ObservationIgnored private let fixture: Bool
    /// Keychain work, in order and off the main thread.
    @ObservationIgnored private let disk = DispatchQueue(label: "redline.music", qos: .utility)
    /// The player holds our queue. Until then the queue only shows what beatsnav was playing.
    @ObservationIgnored private var started = false
    /// What beatsnav was playing, to carry on from the right second.
    @ObservationIgnored private var handoff: MusicShare.Session?
    /// Songs handed to the player so far, as a place in the queue.
    @ObservationIgnored private var fed = 0
    /// Where in the queue the player's own list starts. Songs before it can't be reached by its back key.
    @ObservationIgnored private var firstFed = 0
    /// The song the player was told to move to. Until it gets there it still reports the old one.
    @ObservationIgnored private var expected: (appleID: String, until: Date)?
    @ObservationIgnored private var ticker: Timer?
    @ObservationIgnored private var startTask: Task<Void, Never>?
    @ObservationIgnored private var savedAt = Date.distantPast
    @ObservationIgnored private var resumesAfterVoice = false
    @ObservationIgnored private var asked = false

    private static let batch = 40

    init(fixture: Bool = false) {
        self.fixture = fixture
        engine = fixture ? FixtureMusicEngine() : AppleMusicEngine()
        store = fixture ? nil : MusicShareStore()
        engine.onChange = { [weak self] in self?.sync() }
    }

    // MARK: What beatsnav shares

    /// Reads beatsnav's library again, and what it was playing if that is newer than what Redline played.
    func refresh(playing: Bool = false) {
        if fixture {
            take(Self.sampleShelf, session: nil, notes: [])
            if queue.current == nil, let mix = lists.first { queue = DriveQueue(shelf.songs(in: mix), name: mix.name) }
            return
        }
        guard let store else { status = .empty; return }
        disk.async { [weak self] in
            let shelf = store.readShelf(), session = store.readSession(), notes = store.readNotes()
            Task { @MainActor in
                guard let self else { return }
                self.take(shelf, session: session, notes: notes)
                if playing, !self.isPlaying { self.toggle() }
            }
        }
    }

    private func take(_ new: MusicShare.Shelf?, session: MusicShare.Session?, notes: [MusicShare.Note]) {
        if let new { shelf = new; lists = new.lists }
        // Likes beatsnav has not picked up yet still show.
        liked = notes.reduce(into: shelf.liked) { liked, note in
            if note.liked == true { liked.insert(note.song) } else if note.liked == false { liked.remove(note.song) }
        }
        status = lists.isEmpty && session == nil ? .empty : .ready
        guard !isPlaying, !isLoading, let session, let place = session.place(at: Date()),
              session.side == .beatsnav || queue.current == nil else { return }
        if session.side == .beatsnav, started, session.savedAt < savedAt { return }
        started = false
        handoff = session
        queue = DriveQueue(session.songs, startingAt: place.index)
        time = place.position
    }

    // MARK: Controls

    func play(_ list: MusicShare.List, shuffled: Bool? = nil) {
        var songs = shelf.songs(in: list)
        // Liked songs are a pile, not a story. A playlist keeps its order unless asked otherwise.
        if shuffled ?? (list.kind == .liked) { songs.shuffle() }
        guard !songs.isEmpty else { return }
        leave(skipped: true)
        queue = DriveQueue(songs, name: list.name)
        start(at: 0)
    }

    func toggle() {
        resumesAfterVoice = false
        guard !isLoading else { return }
        if !started {
            if queue.current == nil {
                if let first = lists.first { play(first) }
                return
            }
            // The music may have gone on in beatsnav since the screen was opened.
            if let place = handoff?.place(at: Date()), let handoff { queue = DriveQueue(handoff.songs, startingAt: place.index); time = place.position }
            start(at: time)
        } else if isPlaying {
            engine.pause()
            isPlaying = false
            save()
        } else {
            engine.play()
            isPlaying = true
            save()
        }
    }

    func next() {
        leave(skipped: true)
        topUp()
        guard queue.next() else { return }
        if started, queue.index < fed { move(forward: true) } else { start(at: 0) }
    }

    func previous() {
        if time > 4 || queue.index == 0 {
            time = 0
            if started { engine.seek(to: 0) } else { handoff = nil }
            return
        }
        leave(skipped: true)
        queue.back()
        if started, queue.index >= firstFed { move(forward: false) } else { start(at: 0) }
    }

    func toggleLike() {
        guard let song = current else { return }
        let like = !liked.contains(song.id)
        if like { liked.insert(song.id) } else { liked.remove(song.id) }
        post(MusicShare.Note(song: song.id, liked: like))
    }

    /// Spoken directions start or end. The voice lowers other audio by itself. When it stopped the music, or the
    /// driver prefers a pause, the music comes back after the line.
    func voice(speaking: Bool) {
        if speaking {
            resumesAfterVoice = isPlaying
            if isPlaying, UserDefaults.standard.bool(forKey: Self.pausesForVoiceKey) { engine.pause() }
        } else if resumesAfterVoice {
            Task {
                // The audio system needs a moment to hand the speaker back.
                try? await Task.sleep(for: .milliseconds(350))
                guard resumesAfterVoice else { return }
                resumesAfterVoice = false
                if !engine.isPlaying { engine.play() }
                sync()
            }
        }
    }

    // MARK: Playing

    private func start(at position: TimeInterval) {
        startTask?.cancel()
        problem = nil
        handoff = nil
        isLoading = true
        time = position
        startTask = Task {
            guard await engine.isAllowed() else {
                guard !Task.isCancelled else { return }
                isLoading = false
                isRefused = true
                problem = "Allow Apple Music for Redline"
                return
            }
            isRefused = false
            // A song Apple Music no longer has is passed over, a few times at most.
            for attempt in 0..<4 {
                guard !Task.isCancelled, let song = current else { return }
                let end = min(queue.songs.count, queue.index + Self.batch)
                do {
                    try await engine.start(queue.songs[queue.index..<end].map(\.appleID), at: attempt == 0 ? position : 0)
                    guard !Task.isCancelled else { return }
                    started = true
                    firstFed = queue.index
                    fed = end
                    expected = (song.appleID, Date(timeIntervalSinceNow: 4))
                    isLoading = false
                    isPlaying = true
                    tickOn()
                    save()
                    return
                } catch {
                    guard !Task.isCancelled else { return }
                    guard attempt < 3, queue.next() else { break }
                    time = 0
                }
            }
            isLoading = false
            isPlaying = false
            started = false
            problem = "Apple Music didn't answer"
        }
    }

    private func move(forward: Bool) {
        guard let song = current else { return }
        time = 0
        isPlaying = true
        expected = (song.appleID, Date(timeIntervalSinceNow: 4))
        forward ? engine.next() : engine.previous()
        feed()
        save()
    }

    private func topUp() {
        guard let mix = lists.first(where: { $0.kind == .mix }) ?? lists.first else { return }
        queue.topUp(from: shelf.songs(in: mix))
    }

    /// Hands the player more songs before it runs out.
    private func feed() {
        topUp()
        guard started, fed - queue.index < 10, fed < queue.songs.count else { return }
        let end = min(queue.songs.count, fed + Self.batch)
        engine.append(queue.songs[fed..<end].map(\.appleID))
        fed = end
    }

    private func tickOn() {
        guard ticker == nil else { return }
        ticker = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sync() }
        }
    }

    /// Takes up what the player did by itself: the next song, or a pause from the wheel, a call or beatsnav.
    private func sync() {
        guard started, !isLoading else { return }
        let playing = engine.nowPlaying
        if let goal = expected {
            guard playing?.appleID == goal.appleID || Date() > goal.until else { return }
            expected = nil
        }
        if let playing, playing.appleID != current?.appleID {
            let before = queue
            if queue.follow(to: playing.appleID, title: playing.title), queue.index != before.index {
                let after = queue
                queue = before
                // Near its end the song ran out by itself. Anything else was a skip from the wheel or lock screen.
                leave(skipped: !nearEnd)
                queue = after
                time = 0
                save()
            }
        }
        let on = engine.isPlaying || resumesAfterVoice
        if isPlaying != on { isPlaying = on; save() }
        let now = engine.time
        if now.isFinite, abs(now - time) >= 0.5 { time = max(0, now) }
        if isPlaying {
            feed()
            if Date().timeIntervalSince(savedAt) > 15 { save() }
        } else if !engine.isPlaying {
            ticker?.invalidate()
            ticker = nil
        }
    }

    private var nearEnd: Bool { current.map { $0.duration > 0 && time > $0.duration - 4 } ?? false }

    /// The current song is over or skipped: beatsnav learns how much of it was heard.
    private func leave(skipped: Bool) {
        guard started, let song = current, song.duration > 0, time > 1 else { return }
        let heard = skipped ? min(1, time / song.duration) : 1
        post(MusicShare.Note(song: song.id, heard: heard, skipped: skipped && heard < 0.85))
    }

    private func post(_ note: MusicShare.Note) {
        guard let store else { return }
        disk.async { store.post(note) }
    }

    /// Leaves word of what is playing, so beatsnav can carry on from here.
    private func save() {
        savedAt = Date()
        if isPlaying { tickOn() }
        guard let store, started, queue.current != nil else { return }
        let session = MusicShare.Session(side: .redline, savedAt: savedAt, isPlaying: isPlaying, position: time,
                                         songs: Array(queue.songs[queue.index...].prefix(100)))
        disk.async { store.write(session) }
    }

    // MARK: Test data

    private static let sampleShelf: MusicShare.Shelf = {
        let rows = [("Night Drive", "The Lanterns"), ("Paper Boats", "Mira Vale"), ("Gold Teeth", "Kaito Reyes"),
                    ("Slow Orbit", "Mira Vale"), ("Afterglow", "Juniper Lane"), ("Static Bloom", "The Lanterns"),
                    ("Corner Store", "Kaito Reyes"), ("Blue Hour", "Odette Finch")]
        let songs = rows.enumerated().map { index, row in
            MusicShare.Song(id: UUID(), title: row.0, artist: row.1, duration: 214, appleID: "sample\(index)", artwork: nil)
        }
        var shelf = MusicShare.Shelf(liked: [songs[0].id])
        shelf.add(id: "mix", name: "Your mix", kind: .mix, songs: songs)
        shelf.add(id: "liked", name: "Liked Songs", kind: .liked, songs: Array(songs.prefix(3)))
        shelf.add(id: "drives", name: "Late Drives", kind: .playlist, songs: Array(songs.suffix(5)))
        shelf.add(id: "gym", name: "Gym", kind: .playlist, songs: Array(songs.prefix(6)))
        return shelf
    }()
}

/// The player underneath. Tests use one that makes no sound.
@MainActor
protocol DriveMusicEngine: AnyObject {
    var onChange: (() -> Void)? { get set }
    var isPlaying: Bool { get }
    var time: TimeInterval { get }
    var nowPlaying: (appleID: String, title: String?)? { get }
    func isAllowed() async -> Bool
    func start(_ appleIDs: [String], at position: TimeInterval) async throws
    func append(_ appleIDs: [String])
    func play()
    func pause()
    func next()
    func previous()
    func seek(to position: TimeInterval)
}

/// Apple Music by catalog number. This older player needs only the driver's permission on the phone, no
/// Apple Music service on Redline's app ID.
@MainActor
final class AppleMusicEngine: DriveMusicEngine {
    var onChange: (() -> Void)?
    /// Made on first use, so a drive without music never touches it.
    private lazy var player: MPMusicPlayerApplicationController = {
        let player = MPMusicPlayerController.applicationQueuePlayer
        player.repeatMode = .none
        player.shuffleMode = .off
        player.beginGeneratingPlaybackNotifications()
        for name in [Notification.Name.MPMusicPlayerControllerNowPlayingItemDidChange, .MPMusicPlayerControllerPlaybackStateDidChange] {
            NotificationCenter.default.addObserver(forName: name, object: player, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.onChange?() }
            }
        }
        return player
    }()

    var isPlaying: Bool { player.playbackState == .playing }
    var time: TimeInterval { player.currentPlaybackTime }
    var nowPlaying: (appleID: String, title: String?)? {
        player.nowPlayingItem.map { ($0.playbackStoreID, $0.title) }
    }

    func isAllowed() async -> Bool {
        if MPMediaLibrary.authorizationStatus() == .notDetermined {
            return await withCheckedContinuation { done in
                MPMediaLibrary.requestAuthorization { done.resume(returning: $0 == .authorized) }
            }
        }
        return MPMediaLibrary.authorizationStatus() == .authorized
    }

    func start(_ appleIDs: [String], at position: TimeInterval) async throws {
        let songs = MPMusicPlayerStoreQueueDescriptor(storeIDs: appleIDs)
        if position > 2, let first = appleIDs.first { songs.setStartTime(position, forItemWithStoreID: first) }
        player.setQueue(with: songs)
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
            player.prepareToPlay { error in
                if let error { done.resume(throwing: error) } else { done.resume() }
            }
        }
        try Task.checkCancellation()
        player.play()
    }

    func append(_ appleIDs: [String]) { player.append(MPMusicPlayerStoreQueueDescriptor(storeIDs: appleIDs)) }
    func play() { player.play() }
    func pause() { player.pause() }
    func next() { player.skipToNextItem(); player.play() }
    func previous() { player.skipToPreviousItem(); player.play() }
    func seek(to position: TimeInterval) { player.currentPlaybackTime = position }
}

/// Keeps time like a player, silently.
@MainActor
final class FixtureMusicEngine: DriveMusicEngine {
    var onChange: (() -> Void)?
    private(set) var isPlaying = false
    private var ids: [String] = []
    private var index = 0
    private var base: TimeInterval = 0
    private var since = Date()

    var time: TimeInterval { base + (isPlaying ? Date().timeIntervalSince(since) : 0) }
    var nowPlaying: (appleID: String, title: String?)? { ids.indices.contains(index) ? (ids[index], nil) : nil }
    func isAllowed() async -> Bool { true }
    func start(_ appleIDs: [String], at position: TimeInterval) async throws {
        ids = appleIDs
        index = 0
        base = position
        since = Date()
        isPlaying = true
    }
    func append(_ appleIDs: [String]) { ids += appleIDs }
    func play() { since = Date(); isPlaying = true }
    func pause() { base = time; isPlaying = false }
    func next() { move(1) }
    func previous() { move(-1) }
    func seek(to position: TimeInterval) { base = position; since = Date() }
    private func move(_ step: Int) {
        index = min(max(0, index + step), max(0, ids.count - 1))
        base = 0
        since = Date()
        isPlaying = true
    }
}
