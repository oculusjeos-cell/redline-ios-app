import Foundation

/// Redline's folder in the driver's iCloud Drive app container, private to the app and tied to the Apple ID the
/// iPhone uses for iCloud. Every read and write is coordinated with iCloud. All calls block, so they run off the
/// main thread.
///
///     Redline/trips/<uuid>.trip       one saved trip, whole (summary, route points, stops, events)
///     Redline/trips/<uuid>.deleted    a trip deleted on some iPhone
///     Redline/profile/<section>.data  saved places, the Garage, settings
///     Redline/profile/account.data    the Sign in with Apple account the folder belongs to
///     Redline/profile/photos/<uuid>.jpg  Garage photos
final class CloudFolder: @unchecked Sendable {
    struct Listing: Sendable {
        /// Trip files by id. A nil stamp is a file whose details have not reached this iPhone yet.
        var trips: [UUID: String?] = [:]
        var tombstones: Set<UUID> = []
        /// Profile files by name, with their stamps.
        var profile: [String: String?] = [:]
    }

    let root: URL
    private let files = FileManager.default

    /// The iCloud folder, or nil when this iPhone is not signed in to iCloud or iCloud Drive is off for Redline.
    static func open() -> CloudFolder? {
        guard FileManager.default.ubiquityIdentityToken != nil,
              let container = FileManager.default.url(forUbiquityContainerIdentifier: nil) else { return nil }
        return try? CloudFolder(root: container.appendingPathComponent("Redline", isDirectory: true))
    }

    /// Also used by tests with a plain local folder.
    init(root: URL) throws {
        self.root = root
        for folder in [tripsFolder, profileFolder, photosFolder] {
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
        }
    }

    var tripsFolder: URL { root.appendingPathComponent("trips", isDirectory: true) }
    var profileFolder: URL { root.appendingPathComponent("profile", isDirectory: true) }
    var photosFolder: URL { profileFolder.appendingPathComponent("photos", isDirectory: true) }

    func tripURL(_ id: UUID) -> URL { tripsFolder.appendingPathComponent("\(id.uuidString).trip") }
    func tombstoneURL(_ id: UUID) -> URL { tripsFolder.appendingPathComponent("\(id.uuidString).deleted") }
    func profileURL(_ name: String) -> URL { profileFolder.appendingPathComponent("\(name).data") }
    func photoURL(_ id: UUID) -> URL { photosFolder.appendingPathComponent("\(id.uuidString).jpg") }

    /// What iCloud holds. `known` carries change dates iCloud reported for files not downloaded yet, keyed by
    /// "<folder>/<name>".
    func list(known: [String: String] = [:]) throws -> Listing {
        var listing = Listing()
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        for url in try files.contentsOfDirectory(at: tripsFolder, includingPropertiesForKeys: keys, options: []) {
            let name = url.lastPathComponent
            guard let parsed = SyncCodec.parse(name) else { continue }
            if parsed.deleted { listing.tombstones.insert(parsed.id); continue }
            let placeholder = name.hasPrefix(".") && name.hasSuffix(".icloud")
            let stamp = placeholder ? known["trips/\(parsed.id.uuidString).trip"] : Self.stamp(of: url)
            // A downloaded copy wins over a placeholder entry for the same trip.
            if case .some(.some) = listing.trips[parsed.id], placeholder { continue }
            listing.trips[parsed.id] = stamp
        }
        for (path, stamp) in known where path.hasPrefix("trips/") {
            guard let parsed = SyncCodec.parse(String(path.dropFirst(6))) else { continue }
            if parsed.deleted { listing.tombstones.insert(parsed.id) }
            else if listing.trips[parsed.id] == nil { listing.trips[parsed.id] = .some(stamp) }
        }
        for url in try files.contentsOfDirectory(at: profileFolder, includingPropertiesForKeys: keys, options: []) {
            var name = url.lastPathComponent
            let placeholder = name.hasPrefix(".") && name.hasSuffix(".icloud")
            if placeholder { name = String(name.dropFirst().dropLast(7)) }
            guard name.hasSuffix(".data") else { continue }
            let section = String(name.dropLast(5))
            listing.profile[section] = placeholder ? known["profile/\(name)"] : Self.stamp(of: url)
        }
        for (path, stamp) in known where path.hasPrefix("profile/") && path.hasSuffix(".data") {
            let section = String(path.dropFirst(8).dropLast(5))
            if !section.contains("/"), listing.profile[section] == nil { listing.profile[section] = .some(stamp) }
        }
        return listing
    }

    private static func stamp(of url: URL) -> String? {
        var url = url
        url.removeAllCachedResourceValues()
        return SyncCodec.stamp(try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
    }

    func exists(_ url: URL) -> Bool {
        if files.fileExists(atPath: url.path) { return true }
        let placeholder = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).icloud")
        return files.fileExists(atPath: placeholder.path)
    }

    /// Reads a file, downloading it from iCloud first when only its placeholder is here.
    func read(_ url: URL) throws -> Data {
        try? files.startDownloadingUbiquitousItem(at: url)
        var coordination: NSError?
        var result: Result<Data, Error> = .failure(CocoaError(.fileReadNoSuchFile))
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordination) { url in
            result = Result { try Data(contentsOf: url) }
        }
        if let coordination { throw coordination }
        return try result.get()
    }

    /// Writes a file whole and returns its new stamp.
    @discardableResult
    func write(_ data: Data, to url: URL) throws -> String? {
        var coordination: NSError?
        var failure: Error?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &coordination) { url in
            do { try data.write(to: url, options: .atomic) } catch { failure = error }
        }
        if let error = coordination ?? failure { throw error }
        return Self.stamp(of: url)
    }

    func remove(_ url: URL) throws {
        guard exists(url) else { return }
        var coordination: NSError?
        var failure: Error?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forDeleting, error: &coordination) { url in
            do { try FileManager.default.removeItem(at: url) } catch CocoaError.fileNoSuchFile {} catch { failure = error }
        }
        if let error = coordination ?? failure { throw error }
    }
}
