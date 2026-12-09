import CoreLocation
import Foundation
import Observation
import SwiftData

@Model
final class DriveArchiveRow {
    @Attribute(.unique) var id: UUID
    var startedAt: Date
    var pending: Bool
    var automatic: Bool
    var encodedSummary: Data
    var encodedState: Data
    var encodedOverview: Data?

    init(id: UUID, startedAt: Date, pending: Bool, automatic: Bool, encodedSummary: Data, encodedState: Data) {
        self.id = id
        self.startedAt = startedAt
        self.pending = pending
        self.automatic = automatic
        self.encodedSummary = encodedSummary
        self.encodedState = encodedState
    }
}

@Model
final class DrivePointRow {
    #Index<DrivePointRow>([\.tripID, \.recordedAt])
    var tripID: UUID
    var recordedAt: Date
    var payload: Data
    var startsSegment = false

    init(tripID: UUID, recordedAt: Date, payload: Data, startsSegment: Bool) {
        self.tripID = tripID
        self.recordedAt = recordedAt
        self.payload = payload
        self.startsSegment = startsSegment
    }
}

enum DriveSchemaV1: VersionedSchema {
    static var versionIdentifier = Schema.Version(1, 0, 0)
    static var models: [any PersistentModel.Type] { [DriveArchiveRow.self, DrivePointRow.self] }
}

enum DriveMigrations: SchemaMigrationPlan {
    static var schemas: [any VersionedSchema.Type] { [DriveSchemaV1.self] }
    static var stages: [MigrationStage] { [] }
}

enum ArchiveError: LocalizedError {
    case missingTrip, storeUnavailable, invalidBackup, noAddress, recording, invalidName

    var errorDescription: String? {
        switch self {
        case .missingTrip: "This trip is no longer in your library."
        case .storeUnavailable: "Your trip library is unavailable. Unlock your iPhone and reopen Redline. Your existing store is preserved."
        case .invalidBackup: "This file is damaged or uses an unsupported Redline backup format."
        case .noAddress: "Apple could not resolve an address for this route. Try again when connected."
        case .recording: "Finish the current recording before exporting or restoring a backup."
        case .invalidName: "Trip names can contain up to 100 characters."
        }
    }
}

struct SavedTripState: Codable {
    let stops: [TripStop]
    let events: [DrivingEvent]
}

struct DayTotals {
    var distanceMeters = 0.0
    var duration: TimeInterval = 0
}

private struct DaySlice {
    var totals = DayTotals()
    var lastFix: Date?
    var pointCount = 0
    var latestEnd = Date.distantPast
}

@MainActor @Observable
final class TripStore {
    private(set) var trips: [TripSummary] = []
    private(set) var openError: String?
    @ObservationIgnored private var container: ModelContainer?
    @ObservationIgnored private let inMemory: Bool
    @ObservationIgnored private let customURL: URL?
    @ObservationIgnored private var dayStart: Date?
    @ObservationIgnored private var daySlices: [UUID: DaySlice] = [:]
    /// A saved trip's last fix never changes, so each is read once.
    @ObservationIgnored private var endCache: [UUID: TripEnd] = [:]
    /// Names trip ends by the business or point of interest there.
    @ObservationIgnored var placeNamer: PlaceNamer = .shared
    /// Called after the saved library changes (a finished trip, a rename, an address, a delete, a restore), so
    /// iCloud sync can follow.
    @ObservationIgnored var onLibraryChange: (() -> Void)?

    /// The library opened and is readable. Sync never runs against a store that failed to open.
    var isOpen: Bool { container != nil && openError == nil }

    init(inMemory: Bool = false, url: URL? = nil) {
        self.inMemory = inMemory
        customURL = url
        reopen()
    }

    func reopen() {
        do {
            let schema = Schema(versionedSchema: DriveSchemaV1.self)
            if container == nil {
                let configuration: ModelConfiguration
                if inMemory {
                    configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
                } else {
                    let url = try customURL ?? Self.libraryURL()
                    configuration = ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none)
                }
                container = try ModelContainer(for: schema, migrationPlan: DriveMigrations.self, configurations: [configuration])
                container?.mainContext.autosaveEnabled = false
            }
            try reloadTrips()
            openError = nil
        } catch {
            openError = ArchiveError.storeUnavailable.localizedDescription
        }
    }

    private static func libraryURL() throws -> URL {
        let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                               appropriateFor: nil, create: true)
        var folder = base.appendingPathComponent("Redline", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var resources = URLResourceValues()
        resources.isExcludedFromBackup = true
        try folder.setResourceValues(resources)
        return folder.appendingPathComponent("Trips.store")
    }

    private func context() throws -> ModelContext {
        guard let container else { throw ArchiveError.storeUnavailable }
        return container.mainContext
    }

    func reloadTrips() throws {
        let descriptor = FetchDescriptor<DriveArchiveRow>(predicate: #Predicate { !$0.pending }, sortBy: [SortDescriptor(\.startedAt, order: .reverse)])
        trips = try context().fetch(descriptor).map { try JSONDecoder().decode(TripSummary.self, from: $0.encodedSummary) }
    }

    private func updatePublished(_ summary: TripSummary) {
        defer { onLibraryChange?() }
        if let index = trips.firstIndex(where: { $0.id == summary.id }) {
            trips[index] = summary
        } else if let index = trips.firstIndex(where: { $0.startedAt < summary.startedAt }) {
            trips.insert(summary, at: index)
        } else {
            trips.append(summary)
        }
    }

    private func lookup(_ id: UUID) throws -> DriveArchiveRow? {
        var descriptor = FetchDescriptor<DriveArchiveRow>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        return try context().fetch(descriptor).first
    }

    private func pointRows(_ id: UUID) throws -> [DrivePointRow] {
        try Self.pointRows(id, in: context())
    }

    nonisolated private static func pointRows(_ id: UUID, in context: ModelContext) throws -> [DrivePointRow] {
        try context.fetch(FetchDescriptor<DrivePointRow>(predicate: #Predicate { $0.tripID == id }, sortBy: [SortDescriptor(\.recordedAt)]))
    }

    private func transact(_ work: (ModelContext) throws -> Void) throws {
        let context = try context()
        do {
            try work(context)
            try context.save()
        } catch {
            context.rollback()
            throw error
        }
    }

    func saveRecording(_ state: TripAccumulator, newPoints: [TripPoint], automatic: Bool, finished: Bool = false,
                       trimmingAfter cutoff: Date? = nil) throws {
        let summary = state.summary
        let encoder = JSONEncoder()
        let metadata = try encoder.encode(summary)
        let stateData = finished ? try encoder.encode(SavedTripState(stops: state.stops, events: state.events)) : try encoder.encode(state)
        let existing = try lookup(summary.id)
        try transact { context in
            if let cutoff {
                let id = summary.id
                let trailing = try context.fetch(FetchDescriptor<DrivePointRow>(predicate: #Predicate { $0.tripID == id && $0.recordedAt > cutoff }))
                for point in trailing { context.delete(point) }
            }
            let row: DriveArchiveRow
            if let existing {
                existing.pending = !finished
                existing.encodedSummary = metadata
                existing.encodedState = stateData
                row = existing
            } else {
                row = DriveArchiveRow(id: summary.id, startedAt: summary.startedAt, pending: !finished,
                                      automatic: automatic, encodedSummary: metadata, encodedState: stateData)
                context.insert(row)
            }
            for point in newPoints {
                context.insert(DrivePointRow(tripID: summary.id, recordedAt: point.timestamp,
                                             payload: try encoder.encode(point), startsSegment: point.isSegmentStart))
            }
            if finished {
                let points = try Self.sampleRows(Self.pointRows(summary.id, in: context), limit: 650)
                row.encodedOverview = try encoder.encode(points)
            }
        }
        if finished { updatePublished(summary) }
    }

    func reconstruct(_ summary: TripSummary, through cutoff: Date) throws -> TripAccumulator {
        var state = TripAccumulator(id: summary.id, startedAt: summary.startedAt)
        let decoder = JSONDecoder()
        for row in try pointRows(summary.id) where row.recordedAt <= cutoff {
            state.append(try decoder.decode(TripPoint.self, from: row.payload))
        }
        return state
    }

    func pendingRecordings() throws -> [(state: TripAccumulator, automatic: Bool)] {
        let fetch = FetchDescriptor<DriveArchiveRow>(predicate: #Predicate { $0.pending }, sortBy: [SortDescriptor(\.startedAt, order: .reverse)])
        return try context().fetch(fetch).map { (try JSONDecoder().decode(TripAccumulator.self, from: $0.encodedState), $0.automatic) }
    }

    func loadTrip(_ id: UUID) throws -> TripDetail {
        guard let row = try lookup(id), !row.pending else { throw ArchiveError.missingTrip }
        return try Self.detail(row, in: context())
    }

    func today(at now: Date, active: TripSummary?) -> DayTotals {
        guard let day = Calendar.current.dateInterval(of: .day, for: now) else { return DayTotals() }
        if day.start != dayStart {
            dayStart = day.start
            daySlices.removeAll()
        }
        var totals = DayTotals()
        let recent = trips.filter { $0.endedAt >= day.start && $0.startedAt < day.end }
        for summary in recent + (active.map { [$0] } ?? []) {
            let start = max(day.start, summary.startedAt)
            let end = min(day.end, summary.endedAt)
            guard end >= start else { continue }
            if start == summary.startedAt && end == summary.endedAt {
                totals.duration += summary.movingDuration
                totals.distanceMeters += summary.distanceMeters
                continue
            }
            let slice = daySlice(summary, start: start, end: end, active: summary.id == active?.id)
            totals.duration += slice.duration
            totals.distanceMeters += slice.distanceMeters
        }
        return totals
    }

    private func daySlice(_ summary: TripSummary, start: Date, end: Date, active: Bool) -> DayTotals {
        var slice = daySlices[summary.id] ?? DaySlice()
        if slice.pointCount == summary.pointCount && slice.latestEnd == end { return slice.totals }
        if slice.pointCount > summary.pointCount || slice.latestEnd > end { slice = DaySlice() }
        let id = summary.id
        let low = slice.lastFix ?? start.addingTimeInterval(-TelemetryFilter.segmentGap)
        let high = end.addingTimeInterval(active ? 0 : TelemetryFilter.segmentGap)
        let range = FetchDescriptor<DrivePointRow>(predicate: #Predicate { $0.tripID == id && $0.recordedAt >= low && $0.recordedAt <= high },
                                                   sortBy: [SortDescriptor(\.recordedAt)])
        guard let rows = try? context().fetch(range), let points = try? Self.sampleRows(rows, limit: max(1, rows.count)) else { return slice.totals }
        for (first, second) in zip(points, points.dropFirst()) where TripAccumulator.isMoving(from: first, to: second) {
            let overlap = min(end, second.timestamp).timeIntervalSince(max(start, first.timestamp))
            if overlap > 0 {
                slice.totals.duration += overlap
                slice.totals.distanceMeters += TripAccumulator.acceptedDistance(from: first, to: second) * overlap / second.timestamp.timeIntervalSince(first.timestamp)
            }
        }
        slice.lastFix = points.last?.timestamp ?? slice.lastFix
        // A failed checkpoint can leave the active summary ahead of SQLite. Keep retrying that suffix.
        if !active || slice.lastFix == end {
            slice.pointCount = summary.pointCount
            slice.latestEnd = end
        }
        daySlices[summary.id] = slice
        return slice.totals
    }

    nonisolated private static func detail(_ row: DriveArchiveRow, in context: ModelContext, pointLimit: Int? = nil) throws -> TripDetail {
        let decoder = JSONDecoder()
        let summary = try decoder.decode(TripSummary.self, from: row.encodedSummary)
        let state: SavedTripState
        if row.pending {
            state = try { () -> SavedTripState in
                var active = try decoder.decode(TripAccumulator.self, from: row.encodedState)
                active.finish(at: active.summary.endedAt, interrupted: true)
                return SavedTripState(stops: active.stops, events: active.events)
            }()
        } else {
            state = try decoder.decode(SavedTripState.self, from: row.encodedState)
        }
        let points: [TripPoint]
        if let pointLimit, let saved = row.encodedOverview {
            let route = try decoder.decode([TripPoint].self, from: saved)
            points = Self.selectSamples(route, limit: pointLimit, startsSegment: { $0.isSegmentStart })
        } else {
            let rows = try Self.pointRows(row.id, in: context)
            guard rows.count == summary.pointCount else { throw ArchiveError.invalidBackup }
            points = try Self.sampleRows(rows, limit: pointLimit ?? max(1, rows.count))
        }
        var exportSummary = summary
        if row.pending {
            exportSummary.interrupted = true
            exportSummary.stopCount = state.stops.count
        }
        return TripDetail(summary: exportSummary, points: points, stops: state.stops, events: state.events)
    }

    nonisolated private static func selectSamples<Element>(_ items: [Element], limit: Int, startsSegment: (Element) -> Bool) -> [Element] {
        guard items.count > limit else { return items }
        let stride = (items.count + limit - 1) / limit
        return items.indices.compactMap { index in
            if index % stride == 0 || index == items.count - 1 || startsSegment(items[index]) || startsSegment(items[index + 1]) {
                return items[index]
            }
            return nil
        }
    }

    nonisolated private static func sampleRows(_ rows: [DrivePointRow], limit: Int) throws -> [TripPoint] {
        let decoder = JSONDecoder()
        return try selectSamples(rows, limit: limit, startsSegment: { $0.startsSegment }).map {
            try decoder.decode(TripPoint.self, from: $0.payload)
        }
    }

    private func performRead<Result: Sendable>(_ body: @escaping @Sendable (ModelContext) throws -> Result) async throws -> Result {
        guard let container else { throw ArchiveError.storeUnavailable }
        let task = Task.detached(priority: .userInitiated) {
            let context = ModelContext(container)
            return try body(context)
        }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    func mapData() async throws -> [TripDetail] {
        try await performRead { context in
            let rows = try context.fetch(FetchDescriptor<DriveArchiveRow>(predicate: #Predicate { !$0.pending }))
            let perTrip = max(12, min(650, 16_000 / max(1, rows.count)))
            return try rows.map {
                try Task.checkCancellation()
                return try Self.detail($0, in: context, pointLimit: perTrip)
            }
        }
    }

    /// Local search uses cached labels and two indexed endpoint reads per newest saved trip.
    /// It does not resolve addresses, load stop/event history, or run on every keystroke.
    func recentMapEndpoints(limit: Int = 100) async throws -> [SavedPlace] {
        let bound = min(100, max(0, limit))
        guard bound > 0 else { return [] }
        return try await performRead { context in
            var descriptor = FetchDescriptor<DriveArchiveRow>(predicate: #Predicate { !$0.pending },
                sortBy: [SortDescriptor(\.startedAt, order: .reverse)])
            descriptor.fetchLimit = bound
            var values: [SavedPlace] = []
            let decoder = JSONDecoder()
            for row in try context.fetch(descriptor) {
                try Task.checkCancellation()
                let summary = try decoder.decode(TripSummary.self, from: row.encodedSummary)
                let id = row.id
                for (name, placeName, order) in [(summary.startAddress, summary.startPlaceName, SortOrder.forward), (summary.endAddress, summary.endPlaceName, SortOrder.reverse)] {
                    guard let address = AtlasVisits.cleanName(name) else { continue }
                    var points = FetchDescriptor<DrivePointRow>(predicate: #Predicate { $0.tripID == id },
                        sortBy: [SortDescriptor(\.recordedAt, order: order)])
                    points.fetchLimit = 1
                    if let row = try context.fetch(points).first {
                        let point = try decoder.decode(TripPoint.self, from: row.payload)
                        let place = SavedPlace(id: point.id, name: EndpointName.clean(placeName, address: address) ?? address.split(separator: ",").first.map(String.init) ?? address,
                            address: address, latitude: point.latitude, longitude: point.longitude, referenceAccuracyMeters: point.horizontalAccuracy)
                        guard place.isValid else { throw ArchiveError.invalidBackup }
                        values.append(place)
                    }
                }
            }
            return SavedPlace.distinct(values, limit: bound * 2)
        }
    }

    /// The shape of recent saved drives that started near `origin` and ended near `destination`, newest first,
    /// for learning the driver's usual way there. Reads two endpoint fixes per trip and the overview of a match.
    func drives(from origin: CLLocationCoordinate2D, to destination: CLLocationCoordinate2D,
                scanning limit: Int = 400) async throws -> [[TripPoint]] {
        let start = TripEnd(latitude: origin.latitude, longitude: origin.longitude)
        let end = TripEnd(latitude: destination.latitude, longitude: destination.longitude)
        return try await performRead { context in
            var descriptor = FetchDescriptor<DriveArchiveRow>(predicate: #Predicate { !$0.pending },
                sortBy: [SortDescriptor(\.startedAt, order: .reverse)])
            descriptor.fetchLimit = limit
            let decoder = JSONDecoder()
            var found: [[TripPoint]] = []
            for row in try context.fetch(descriptor) {
                try Task.checkCancellation()
                let id = row.id
                func endpoint(_ order: SortOrder) throws -> TripPoint? {
                    var points = FetchDescriptor<DrivePointRow>(predicate: #Predicate { $0.tripID == id },
                        sortBy: [SortDescriptor(\.recordedAt, order: order)])
                    points.fetchLimit = 1
                    return try context.fetch(points).first.map { try decoder.decode(TripPoint.self, from: $0.payload) }
                }
                guard let last = try endpoint(.reverse),
                      Geo.distance(last.latitude, last.longitude, end.latitude, end.longitude) <= UsualRoute.endRadius,
                      let first = try endpoint(.forward),
                      Geo.distance(first.latitude, first.longitude, start.latitude, start.longitude) <= UsualRoute.startRadius,
                      let detail = try? Self.detail(row, in: context, pointLimit: 160) else { continue }
                found.append(detail.points)
                if found.count >= 30 { break }
            }
            return found
        }
    }

    /// The last fix of every saved trip, for grouping trips by place: one indexed read per trip not read before.
    func tripEnds() async throws -> [UUID: TripEnd] {
        let ids = Set(trips.map(\.id))
        let missing = ids.subtracting(endCache.keys)
        if !missing.isEmpty {
            let found = try await performRead { context in
                var values: [UUID: TripEnd] = [:]
                let decoder = JSONDecoder()
                for id in missing {
                    try Task.checkCancellation()
                    var points = FetchDescriptor<DrivePointRow>(predicate: #Predicate { $0.tripID == id },
                        sortBy: [SortDescriptor(\.recordedAt, order: .reverse)])
                    points.fetchLimit = 1
                    guard let row = try context.fetch(points).first else { continue }
                    let point = try decoder.decode(TripPoint.self, from: row.payload)
                    values[id] = TripEnd(latitude: point.latitude, longitude: point.longitude)
                }
                return values
            }
            endCache.merge(found) { _, read in read }
        }
        let current = Set(trips.map(\.id))
        endCache = endCache.filter { current.contains($0.key) }
        return endCache
    }

    /// Resolves addresses for the newest saved trips that have none, so they group by place.
    /// A network failure stops the pass for this launch; a place with no address is skipped.
    func resolveMissingAddresses(limit: Int) async {
        let unresolved = trips.filter { $0.startAddress == nil || $0.endAddress == nil }.prefix(max(0, limit)).map(\.id)
        for id in unresolved {
            do { try await resolveAddresses(id) }
            catch is CancellationError { return }
            catch let error as CLError where error.code == .network { return }
            catch { continue }
        }
    }

    func rename(_ id: UUID, to name: String) throws {
        guard let row = try lookup(id), !row.pending else { throw ArchiveError.missingTrip }
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard name.count <= 100 else { throw ArchiveError.invalidName }
        var summary = try JSONDecoder().decode(TripSummary.self, from: row.encodedSummary)
        summary.name = name
        try transact { _ in row.encodedSummary = try JSONEncoder().encode(summary) }
        updatePublished(summary)
    }

    func delete(_ id: UUID) throws {
        guard let row = try lookup(id), !row.pending else { throw ArchiveError.missingTrip }
        try discardRecording(id)
        trips.removeAll { $0.id == id }
        daySlices[id] = nil
        endCache[id] = nil
        onLibraryChange?()
    }

    func discardRecording(_ id: UUID) throws {
        guard let row = try lookup(id) else { return }
        let points = try pointRows(id)
        try transact { context in
            for point in points { context.delete(point) }
            context.delete(row)
        }
    }

    func exportTrip(_ id: UUID, format: TripExportFormat) throws -> URL {
        try TripFiles.export(loadTrip(id), format: format)
    }

    func makeBackup() async throws -> URL {
        guard try pendingRecordings().isEmpty else { throw ArchiveError.recording }
        return try await performRead { context in
            let rows = try context.fetch(FetchDescriptor<DriveArchiveRow>(predicate: #Predicate { !$0.pending }, sortBy: [SortDescriptor(\.startedAt)]))
            let url = try TripFiles.outputURL(filename: "Redline-backup.redlinebackup")
            try TripFiles.writeBackup(to: url, count: rows.count) { index in
                try Task.checkCancellation()
                return try Self.detail(rows[index], in: context)
            }
            return url
        }
    }

    func restoreBackup(from url: URL) throws -> Int {
        guard try pendingRecordings().isEmpty else { throw ArchiveError.recording }
        var existing = Set(trips.map(\.id))
        var imports: [TripSummary] = []
        let encoder = JSONEncoder()
        try transact { context in
            try TripFiles.readBackup(from: url) { trip in
                let summary = trip.summary
                guard existing.insert(summary.id).inserted else { return }
                try Self.insert(trip, automatic: false, into: context, encoder: encoder)
                imports.append(summary)
            }
        }
        trips = (trips + imports).sorted { $0.startedAt > $1.startedAt }
        if !imports.isEmpty { onLibraryChange?() }
        return imports.count
    }

    private static func insert(_ trip: TripDetail, automatic: Bool, into context: ModelContext, encoder: JSONEncoder) throws {
        let summary = trip.summary
        let state = SavedTripState(stops: trip.stops, events: trip.events)
        let row = DriveArchiveRow(id: summary.id, startedAt: summary.startedAt, pending: false, automatic: automatic,
                                  encodedSummary: try encoder.encode(summary), encodedState: try encoder.encode(state))
        row.encodedOverview = try encoder.encode(Self.selectSamples(trip.points, limit: 650, startsSegment: { $0.isSegmentStart }))
        context.insert(row)
        for point in trip.points {
            context.insert(DrivePointRow(tripID: summary.id, recordedAt: point.timestamp,
                                         payload: try encoder.encode(point), startsSegment: point.isSegmentStart))
        }
    }

    // MARK: iCloud sync

    /// Each saved trip's summary hash. A rename or a new address changes it; nothing else about a saved trip does.
    func syncHashes() -> [UUID: String] {
        var hashes: [UUID: String] = [:]
        for summary in trips { hashes[summary.id] = SyncHash.of(summary) }
        return hashes
    }

    /// Whole saved trips, read off the main thread, for sending to iCloud. A trip deleted meanwhile is skipped.
    func syncDetails(_ ids: [UUID]) async throws -> [TripDetail] {
        try await performRead { context in
            var details: [TripDetail] = []
            for id in ids {
                try Task.checkCancellation()
                var descriptor = FetchDescriptor<DriveArchiveRow>(predicate: #Predicate { $0.id == id })
                descriptor.fetchLimit = 1
                guard let row = try context.fetch(descriptor).first, !row.pending else { continue }
                details.append(try Self.detail(row, in: context))
            }
            return details
        }
    }

    /// Adds trips from iCloud that this iPhone does not have, in one transaction. Returns how many were added.
    @discardableResult
    func importSynced(_ incoming: [TripDetail]) throws -> Int {
        var existing = Set(trips.map(\.id))
        if let pending = try? pendingRecordings() { existing.formUnion(pending.map { $0.state.summary.id }) }
        var imports: [TripSummary] = []
        let encoder = JSONEncoder()
        try transact { context in
            for trip in incoming where existing.insert(trip.summary.id).inserted {
                try Self.insert(trip, automatic: false, into: context, encoder: encoder)
                imports.append(trip.summary)
            }
        }
        guard !imports.isEmpty else { return 0 }
        trips = (trips + imports).sorted { $0.startedAt > $1.startedAt }
        onLibraryChange?()
        return imports.count
    }

    /// Takes iCloud's copy of a saved trip, such as a rename made on another iPhone. A trip being recorded is
    /// never touched.
    func replaceSynced(_ trip: TripDetail) throws {
        let id = trip.summary.id
        guard let row = try lookup(id), !row.pending else { return }
        let points = try pointRows(id)
        let encoder = JSONEncoder()
        try transact { context in
            // The row keeps its identity; its contents and route points are replaced.
            row.encodedSummary = try encoder.encode(trip.summary)
            row.encodedState = try encoder.encode(SavedTripState(stops: trip.stops, events: trip.events))
            row.encodedOverview = try encoder.encode(Self.selectSamples(trip.points, limit: 650, startsSegment: { $0.isSegmentStart }))
            for point in points { context.delete(point) }
            for point in trip.points {
                context.insert(DrivePointRow(tripID: id, recordedAt: point.timestamp,
                                             payload: try encoder.encode(point), startsSegment: point.isSegmentStart))
            }
        }
        endCache[id] = nil
        daySlices[id] = nil
        updatePublished(trip.summary)
    }

    /// Removes a trip another iPhone deleted.
    func deleteSynced(_ id: UUID) throws {
        guard let row = try lookup(id), !row.pending else { return }
        try delete(id)
    }

    func resolveAddresses(_ id: UUID) async throws {
        let trip = try loadTrip(id)
        guard let first = trip.points.first, let last = trip.points.last else { throw ArchiveError.noAddress }
        let geocoder = CLGeocoder()
        var startAddress = trip.summary.startAddress
        var endAddress = trip.summary.endAddress
        var startName = trip.summary.startPlaceName
        var endName = trip.summary.endPlaceName
        var startResult: EndpointAddress?
        var lookupError: Error?
        if startAddress == nil {
            do {
                let result = try await Self.address(near: first, using: geocoder)
                startResult = result; startAddress = result.address
                startName = await placeName(near: first, address: result.address, geocoded: result.name(near: first))
            }
            catch { try Task.checkCancellation(); lookupError = error }
        }
        try Task.checkCancellation()
        if endAddress == nil {
            if Geo.distance(first, last) < 25, let startAddress {
                endAddress = startAddress
                // Address reuse does not imply the same named business. Recheck the exact endpoint relation.
                endName = await placeName(near: last, address: startAddress, geocoded: startResult?.name(near: last)) ?? endName
            } else {
                do {
                    let result = try await Self.address(near: last, using: geocoder)
                    // With no end address yet, a name already held is the route's chosen destination, and it stays.
                    endAddress = result.address
                    if endName == nil { endName = await placeName(near: last, address: result.address, geocoded: result.name(near: last)) }
                }
                catch { try Task.checkCancellation(); lookupError = error }
            }
        }
        try Task.checkCancellation()
        let summary = try cacheAddresses(id, start: startAddress, end: endAddress, startName: startName, endName: endName)
        if summary.startAddress == nil || summary.endAddress == nil { throw lookupError ?? ArchiveError.noAddress }
    }

    /// Names a trip end by the business or point of interest there (the operator's rule: a place name whenever
    /// Apple has one). The geocoder's single area of interest is the fallback, then the street address alone.
    private func placeName(near point: TripPoint, address: String?, geocoded: String?) async -> String? {
        guard point.horizontalAccuracy.isFinite, (0...50).contains(point.horizontalAccuracy) else { return geocoded }
        let coordinate = CLLocationCoordinate2D(latitude: point.latitude, longitude: point.longitude)
        return await placeNamer.name(near: coordinate, address: address) ?? geocoded
    }

    @discardableResult
    func cacheAddresses(_ id: UUID, start: String?, end: String?, startName: String? = nil, endName: String? = nil) throws -> TripSummary {
        guard let row = try lookup(id), !row.pending else { throw ArchiveError.missingTrip }
        var summary = try JSONDecoder().decode(TripSummary.self, from: row.encodedSummary)
        if let start, start != summary.startAddress { summary.startPlaceName = nil }
        if let end, end != summary.endAddress { summary.endPlaceName = nil }
        summary.startAddress = start ?? summary.startAddress
        summary.endAddress = end ?? summary.endAddress
        summary.startPlaceName = EndpointName.clean(startName, address: summary.startAddress) ?? summary.startPlaceName
        summary.endPlaceName = EndpointName.clean(endName, address: summary.endAddress) ?? summary.endPlaceName
        try transact { _ in row.encodedSummary = try JSONEncoder().encode(summary) }
        updatePublished(summary)
        return summary
    }

    private struct EndpointAddress {
        let address: String?
        let street: String
        let areas: [String]
        let latitude: Double?
        let longitude: Double?
        func name(near point: TripPoint) -> String? {
            EndpointName.associated(areas: areas, street: street, address: address, point: point, latitude: latitude, longitude: longitude)
        }
    }

    private static func address(near point: TripPoint, using geocoder: CLGeocoder) async throws -> EndpointAddress {
        let location = CLLocation(latitude: point.latitude, longitude: point.longitude)
        let deadline = Task { [geocoder] in
            do { try await Task.sleep(for: .seconds(15)); geocoder.cancelGeocode() } catch { }
        }
        defer { deadline.cancel() }
        let marks = try await withTaskCancellationHandler {
            try await geocoder.reverseGeocodeLocation(location)
        } onCancel: { [geocoder] in Task { @MainActor in geocoder.cancelGeocode() } }
        try Task.checkCancellation()
        guard let place = marks.first else { throw ArchiveError.noAddress }
        let street = [place.subThoroughfare, place.thoroughfare].compactMap { $0 }.joined(separator: " ")
        let parts = [street.isEmpty ? nil : street, place.locality, place.administrativeArea, place.postalCode]
            .compactMap { $0 }.filter { !$0.isEmpty }
        return EndpointAddress(address: parts.isEmpty ? place.name : parts.joined(separator: ", "), street: street,
            areas: place.areasOfInterest ?? [], latitude: place.location?.coordinate.latitude, longitude: place.location?.coordinate.longitude)
    }
}
