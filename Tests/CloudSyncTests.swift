import Foundation
import XCTest
@testable import Redline

/// iCloud sync: the merge rules, the file format, and whole passes between two simulated iPhones that share one
/// iCloud folder (a plain temporary folder here).
final class CloudSyncTests: XCTestCase {
    private var scratch: URL!

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory.appendingPathComponent("sync-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: scratch)
    }

    // MARK: Helpers

    private struct Recorded {
        let state: TripAccumulator
        let points: [TripPoint]
        var summary: TripSummary { state.summary }
        var stops: [TripStop] { state.stops }
        var events: [DrivingEvent] { state.events }
    }

    private static func trip(at offset: Double, points count: Int = 3) -> Recorded {
        let start = Date(timeIntervalSinceReferenceDate: 700_000_000 + offset * 3_600)
        var trip = TripAccumulator(startedAt: start)
        var points: [TripPoint] = []
        for index in 0..<count {
            let point = TripPoint(timestamp: start.addingTimeInterval(Double(index) * 2.5), latitude: 41.88 + Double(index) * 0.0003,
                                  longitude: -87.62, speedMPS: 12.3456789, altitude: 181.25, horizontalAccuracy: 4.5,
                                  heading: 90.125, verticalAccuracy: 3, accelerationMPS2: 0.4, isSegmentStart: index == 0)
            trip.append(point)
            points.append(point)
        }
        trip.finish(at: start.addingTimeInterval(Double(count) * 2.5), interrupted: false)
        return Recorded(state: trip, points: points)
    }

    @MainActor
    private func save(_ trip: Recorded, in store: TripStore) throws {
        try store.saveRecording(trip.state, newPoints: trip.points, automatic: true, finished: true)
    }

    /// One simulated iPhone: its own library, preferences, Garage folder and sync ledger, sharing `cloud`.
    @MainActor
    private struct Phone {
        let store: TripStore
        let defaults: UserDefaults
        let garage: Garage
        let sync: CloudSync
    }

    @MainActor
    private func phone(_ name: String, cloud: URL) -> Phone {
        let folder = scratch.appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let suite = "redline.sync.tests.\(name).\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let store = TripStore(url: folder.appendingPathComponent("Trips.store"))
        let garage = Garage(defaults: defaults, folder: folder.appendingPathComponent("Garage", isDirectory: true))
        let sync = CloudSync(store: store, garage: garage, defaults: defaults, enabled: true,
                             ledgerURL: folder.appendingPathComponent("sync-ledger.json"),
                             folder: { try? CloudFolder(root: cloud) })
        return Phone(store: store, defaults: defaults, garage: garage, sync: sync)
    }

    private let account = SyncAccount(userID: "001234.abcdef.0001", name: "Test Driver")

    // MARK: Whole passes

    /// The case the feature exists for: an iPhone full of history signs in, a new iPhone signs in and gets all of
    /// it, and later changes follow both ways.
    @MainActor
    func testOldPhoneUploadsEverythingAndNewPhoneGetsItAll() async throws {
        let cloud = scratch.appendingPathComponent("iCloud", isDirectory: true)
        let old = phone("old", cloud: cloud)
        let trips = (0..<14).map { Self.trip(at: Double($0), points: 3 + $0) }
        for trip in trips { try save(trip, in: old.store) }
        try old.store.rename(trips[2].summary.id, to: "Lake Shore run")
        let saved = SavedPlaces(defaults: old.defaults)
        try saved.save(SavedPlace(kind: .home, name: "Home", address: "1 Main St", latitude: 41.9, longitude: -87.6))
        try saved.save(SavedPlace(name: "Gym", address: "2 Oak Ave", latitude: 41.95, longitude: -87.65))
        old.defaults.set(true, forKey: "navigation.default.avoidTolls")
        old.defaults.set(25, forKey: "nearby.radiusMiles")
        old.defaults.set("Satellite", forKey: "map.style")
        var car = GarageCar(name: "Mazda", make: "Mazda", model: "CX-5", year: 2021)
        car.adapterID = UUID()
        car.adapterName = "OBDLink CX"
        old.garage.add(car)
        let photo = Data((0..<4096).map { UInt8($0 % 251) })
        old.garage.setPhotoData(photo, for: car.id)
        var withPhoto = car
        withPhoto.hasPhoto = true
        old.garage.update(withPhoto)

        let before = old.store.syncHashes()
        await old.sync.runPass(as: account)
        XCTAssertEqual(old.sync.phase, .idle, "\(old.sync.phase)")
        XCTAssertEqual(old.store.syncHashes(), before, "Signing in must not change anything already on the phone")
        let files = try FileManager.default.contentsOfDirectory(atPath: cloud.appendingPathComponent("trips").path)
        XCTAssertEqual(files.filter { $0.hasSuffix(".trip") }.count, 14)

        let new = phone("new", cloud: cloud)
        XCTAssertTrue(new.store.trips.isEmpty)
        await new.sync.runPass(as: account)
        XCTAssertEqual(new.sync.phase, .idle, "\(new.sync.phase)")
        XCTAssertEqual(new.store.syncHashes(), before, "Every trip arrives exactly as it was")
        for trip in trips {
            let a = try old.store.loadTrip(trip.summary.id)
            let b = try new.store.loadTrip(trip.summary.id)
            XCTAssertEqual(SyncHash.of(a.points), SyncHash.of(b.points))
            XCTAssertEqual(SyncHash.of(a.stops), SyncHash.of(b.stops))
            XCTAssertEqual(SyncHash.of(a.events), SyncHash.of(b.events))
        }
        XCTAssertEqual(new.store.trips.first { $0.id == trips[2].summary.id }?.name, "Lake Shore run")
        let places = SavedPlaces(defaults: new.defaults)
        XCTAssertEqual(Set(places.places.map(\.name)), ["Home", "Gym"])
        XCTAssertEqual(places.places.first { $0.kind == .home }?.address, "1 Main St")
        XCTAssertTrue(new.defaults.bool(forKey: "navigation.default.avoidTolls"))
        XCTAssertEqual(new.defaults.integer(forKey: "nearby.radiusMiles"), 25)
        XCTAssertEqual(new.defaults.string(forKey: "map.style"), "Satellite")
        let newCar = try XCTUnwrap(new.garage.cars.first)
        XCTAssertEqual(newCar.id, car.id)
        XCTAssertEqual(newCar.model, "CX-5")
        XCTAssertNil(newCar.adapterID, "An adapter link belongs to the iPhone it was made on")
        XCTAssertTrue(newCar.hasPhoto)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(new.garage.photoURL(for: car.id))), photo)
        XCTAssertEqual(old.garage.cars.first?.adapterID, car.adapterID, "The old iPhone keeps its adapter link")

        // A rename on the new iPhone reaches the old one.
        try new.store.rename(trips[5].summary.id, to: "Airport")
        await new.sync.runPass(as: account)
        await old.sync.runPass(as: account)
        XCTAssertEqual(old.store.trips.first { $0.id == trips[5].summary.id }?.name, "Airport")

        // A drive on the old iPhone reaches the new one.
        let fresh = Self.trip(at: 100, points: 6)
        try save(fresh, in: old.store)
        await old.sync.runPass(as: account)
        await new.sync.runPass(as: account)
        XCTAssertNotNil(new.store.trips.first { $0.id == fresh.summary.id })

        // A delete on one iPhone removes the trip on the other.
        try old.store.delete(trips[0].summary.id)
        await old.sync.runPass(as: account)
        await new.sync.runPass(as: account)
        XCTAssertNil(new.store.trips.first { $0.id == trips[0].summary.id })
        XCTAssertEqual(new.store.trips.count, 14)

        // A settings change on the new iPhone reaches the old one; nothing ping-pongs afterwards.
        new.defaults.set(false, forKey: "navigation.default.avoidTolls")
        await new.sync.runPass(as: account)
        await old.sync.runPass(as: account)
        XCTAssertFalse(old.defaults.bool(forKey: "navigation.default.avoidTolls"))
        let settled = old.store.syncHashes()
        await old.sync.runPass(as: account)
        await new.sync.runPass(as: account)
        XCTAssertEqual(old.store.syncHashes(), settled)
        XCTAssertEqual(new.store.syncHashes(), settled)
    }

    /// Two iPhones that both have history before either signs in end up with the union. Nothing is deleted.
    @MainActor
    func testFirstSyncOnBothPhonesMergesWithoutLoss() async throws {
        let cloud = scratch.appendingPathComponent("iCloud", isDirectory: true)
        let a = phone("a", cloud: cloud)
        let b = phone("b", cloud: cloud)
        let mine = (0..<3).map { Self.trip(at: Double($0)) }
        let theirs = (10..<13).map { Self.trip(at: Double($0)) }
        for trip in mine { try save(trip, in: a.store) }
        for trip in theirs { try save(trip, in: b.store) }
        try SavedPlaces(defaults: a.defaults).save(SavedPlace(kind: .home, name: "Home A", address: "A", latitude: 41, longitude: -87))
        try SavedPlaces(defaults: b.defaults).save(SavedPlace(kind: .home, name: "Home B", address: "B", latitude: 42, longitude: -88))

        await a.sync.runPass(as: account)
        await b.sync.runPass(as: account)
        await a.sync.runPass(as: account)
        XCTAssertEqual(a.store.trips.count, 6)
        XCTAssertEqual(b.store.trips.count, 6)
        let placesA = SavedPlaces(defaults: a.defaults).places
        let placesB = SavedPlaces(defaults: b.defaults).places
        XCTAssertEqual(Set(placesA.map(\.name)), ["Home A", "Home B"])
        XCTAssertEqual(Set(placesB.map(\.name)), ["Home A", "Home B"])
        XCTAssertEqual(placesB.filter { $0.kind == .home }.count, 1, "One Home; the other is kept as a favorite")
    }

    /// Signing out and back in never deletes: the next pass merges as if for the first time.
    @MainActor
    func testSignOutKeepsEverythingAndSignInAgainMerges() async throws {
        let cloud = scratch.appendingPathComponent("iCloud", isDirectory: true)
        let a = phone("a", cloud: cloud)
        let trip = Self.trip(at: 1)
        try save(trip, in: a.store)
        await a.sync.runPass(as: account)
        a.sync.signOut()
        XCTAssertFalse(a.sync.isSignedIn)
        XCTAssertEqual(a.store.trips.count, 1)
        // While signed out, the trip is deleted in iCloud by another iPhone: on signing in again it is not
        // deleted here (no agreement survives sign out), it goes back up.
        try FileManager.default.removeItem(at: cloud.appendingPathComponent("trips/\(trip.summary.id.uuidString).trip"))
        await a.sync.runPass(as: account)
        XCTAssertEqual(a.store.trips.count, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: cloud.appendingPathComponent("trips/\(trip.summary.id.uuidString).trip").path))
    }

    /// iCloud holding another account's Redline data is never mixed in.
    @MainActor
    func testAnotherAccountsFolderIsRefused() async throws {
        let cloud = scratch.appendingPathComponent("iCloud", isDirectory: true)
        let a = phone("a", cloud: cloud)
        await a.sync.runPass(as: SyncAccount(userID: "someone.else", name: nil))
        let b = phone("b", cloud: cloud)
        let trip = Self.trip(at: 1)
        try save(trip, in: b.store)
        await b.sync.runPass(as: account)
        guard case .problem = b.sync.phase else { return XCTFail("Expected a problem, got \(b.sync.phase)") }
        let files = try FileManager.default.contentsOfDirectory(atPath: cloud.appendingPathComponent("trips").path)
        XCTAssertTrue(files.isEmpty)
    }

    // MARK: Trip plan

    func testTripPlanFirstSyncOnlyAdds() {
        let a = UUID(), b = UUID(), c = UUID()
        let plan = TripSyncPlan.make(local: [a: "h1", b: "h2"], cloud: [b: "s2", c: "s3"], tombstones: [], ledger: [:])
        XCTAssertEqual(Set(plan.actions), [.upload(a), .reconcile(b), .download(c)])
        XCTAssertEqual(plan.localDeletes + plan.cloudDeletes, 0)
    }

    func testTripPlanFollowsChangesAfterAgreement() {
        let renamed = UUID(), changedThere = UUID(), deletedHere = UUID(), deletedThere = UUID(), keptChanged = UUID(), pending = UUID()
        let ledger: [UUID: SyncLedgerEntry] = [
            renamed: .init(localHash: "old", cloudStamp: "1"),
            changedThere: .init(localHash: "same", cloudStamp: "1"),
            deletedHere: .init(localHash: "x", cloudStamp: "1"),
            deletedThere: .init(localHash: "y", cloudStamp: "1"),
            keptChanged: .init(localHash: "z", cloudStamp: "1"),
            pending: .init(localHash: "p", cloudStamp: "1"),
        ]
        let plan = TripSyncPlan.make(
            local: [renamed: "new", changedThere: "same", deletedThere: "y", keptChanged: "z2", pending: "p"],
            cloud: [renamed: "1", changedThere: "2", deletedHere: "1", pending: nil],
            tombstones: [deletedThere, keptChanged], ledger: ledger)
        XCTAssertEqual(Set(plan.actions), [.upload(renamed), .refresh(changedThere), .deleteCloud(deletedHere),
                                           .deleteLocal(deletedThere), .upload(keptChanged)])
    }

    func testTripPlanHoldsBackMassDeletes() {
        var ledger: [UUID: SyncLedgerEntry] = [:]
        var cloud: [UUID: String?] = [:]
        for _ in 0..<20 {
            let id = UUID()
            ledger[id] = .init(localHash: "h", cloudStamp: "1")
            cloud[id] = "1"
        }
        // The local library reads empty, as a store that failed to open would.
        let plan = TripSyncPlan.make(local: [:], cloud: cloud, tombstones: [], ledger: ledger)
        XCTAssertEqual(plan.cloudDeletes, 20)
        XCTAssertFalse(plan.isSafe(localCount: 0, cloudCount: 20))
        XCTAssertTrue(TripSyncPlan().isSafe(localCount: 0, cloudCount: 0))
    }

    func testSectionPlan() {
        let entry = SyncLedgerEntry(localHash: "a", cloudStamp: "1")
        XCTAssertEqual(SectionSyncPlan.action(localHash: "a", localEmpty: false, cloudStamp: nil, entry: nil), .upload)
        XCTAssertEqual(SectionSyncPlan.action(localHash: "a", localEmpty: true, cloudStamp: nil, entry: nil), .none)
        XCTAssertEqual(SectionSyncPlan.action(localHash: "a", localEmpty: true, cloudStamp: .some("1"), entry: nil), .apply)
        XCTAssertEqual(SectionSyncPlan.action(localHash: "a", localEmpty: false, cloudStamp: .some("1"), entry: nil), .merge)
        XCTAssertEqual(SectionSyncPlan.action(localHash: "a", localEmpty: false, cloudStamp: .some("1"), entry: entry), .none)
        XCTAssertEqual(SectionSyncPlan.action(localHash: "b", localEmpty: false, cloudStamp: .some("1"), entry: entry), .upload)
        XCTAssertEqual(SectionSyncPlan.action(localHash: "a", localEmpty: false, cloudStamp: .some("2"), entry: entry), .apply)
        XCTAssertEqual(SectionSyncPlan.action(localHash: "b", localEmpty: false, cloudStamp: .some("2"), entry: entry), .merge)
        XCTAssertEqual(SectionSyncPlan.action(localHash: "a", localEmpty: false, cloudStamp: .some(nil), entry: entry), .none)
    }

    // MARK: Format

    func testCodecRoundTripIsExact() throws {
        let trip = Self.trip(at: 3, points: 40)
        let detail = TripDetail(summary: trip.summary, points: trip.points, stops: trip.stops, events: trip.events)
        let sealed = try SyncCodec.seal(detail, device: "iPhone")
        let opened = try SyncCodec.open(sealed, as: TripDetail.self)
        XCTAssertEqual(opened.device, "iPhone")
        XCTAssertEqual(SyncHash.of(opened.payload.summary), SyncHash.of(detail.summary))
        XCTAssertEqual(SyncHash.of(opened.payload.points), SyncHash.of(detail.points))
        XCTAssertTrue(SyncCodec.usable(opened.payload, id: detail.summary.id))
        XCTAssertFalse(SyncCodec.usable(opened.payload, id: UUID()))
        XCTAssertThrowsError(try SyncCodec.open(Data("nope".utf8), as: TripDetail.self))
    }

    func testFileNames() {
        let id = UUID()
        XCTAssertEqual(SyncCodec.parse("\(id.uuidString).trip")?.id, id)
        XCTAssertEqual(SyncCodec.parse("\(id.uuidString).deleted")?.deleted, true)
        XCTAssertEqual(SyncCodec.parse(".\(id.uuidString).trip.icloud")?.id, id)
        XCTAssertNil(SyncCodec.parse("notes.txt"))
        XCTAssertNil(SyncCodec.parse("\(id.uuidString).jpg"))
    }

    func testFolderListsTripsTombstonesAndProfile() throws {
        let folder = try CloudFolder(root: scratch.appendingPathComponent("folder"))
        let a = UUID(), b = UUID(), c = UUID()
        let stamp = try folder.write(Data([1]), to: folder.tripURL(a))
        try folder.write(Data(), to: folder.tombstoneURL(b))
        try folder.write(Data([2]), to: folder.profileURL("places"))
        let listing = try folder.list(known: ["trips/\(c.uuidString).trip": "99"])
        XCTAssertEqual(listing.trips[a], .some(stamp))
        XCTAssertEqual(listing.trips[c], .some("99"), "A file iCloud reported but has not downloaded counts")
        XCTAssertEqual(listing.tombstones, [b])
        XCTAssertNotNil(listing.profile["places"])
        try folder.remove(folder.tripURL(a))
        XCTAssertNil(try folder.list().trips[a])
    }

    // MARK: Profile

    func testSettingsCaptureAndApply() throws {
        let suite = "redline.sync.settings.\(UUID().uuidString)"
        let source = try XCTUnwrap(UserDefaults(suiteName: suite))
        let target = try XCTUnwrap(UserDefaults(suiteName: suite + ".target"))
        source.set(true, forKey: "map.pitch")
        source.set(10, forKey: "nearby.radiusMiles")
        source.set("Hybrid", forKey: "navigation.map.style")
        source.set(Data([1, 2, 3]), forKey: "atlas.places.v1")
        source.set("secret", forKey: "not.synced")
        let values = SyncedSettings.capture(source)
        XCTAssertEqual(values["map.pitch"], .bool(true))
        XCTAssertEqual(values["nearby.radiusMiles"], .int(10))
        XCTAssertNil(values["not.synced"])
        let sealed = try SyncCodec.seal(values, device: "iPhone")
        SyncedSettings.apply(try SyncCodec.open(sealed, as: [String: SyncedSettingValue].self).payload, to: target)
        XCTAssertTrue(target.bool(forKey: "map.pitch"))
        XCTAssertEqual(target.integer(forKey: "nearby.radiusMiles"), 10)
        XCTAssertEqual(target.string(forKey: "navigation.map.style"), "Hybrid")
        XCTAssertEqual(target.data(forKey: "atlas.places.v1"), Data([1, 2, 3]))
        XCTAssertNil(target.object(forKey: "not.synced"))
        XCTAssertEqual(SyncHash.of(SyncedSettings.capture(target)), SyncHash.of(values))
    }

    /// The synced keys are written out as text; they must stay the keys the app actually uses.
    @MainActor
    func testSyncedKeysMatchTheApp() {
        let keys = Set(SyncedSettings.keys)
        for key in [RouteDefaults.highwaysKey, RouteDefaults.tollsKey, DriveNavigation.avoidHighwaysKey, DriveNavigation.avoidTollsKey,
                    NearbyRadius.key, NavigationRoadProvider.preferenceKey, AtlasPreferences.key, CarConnection.nameKey] {
            XCTAssertTrue(keys.contains(key), key)
        }
    }

    func testGarageMergeKeepsAdaptersOnTheirPhone() {
        var mine = GarageCar(name: "Mine")
        mine.adapterID = UUID()
        mine.adapterName = "OBDLink CX"
        let theirs = GarageCar(name: "Theirs")
        let portable = SyncedGarage.portable(mine)
        XCTAssertNil(portable.adapterID)
        let merged = SyncedGarage.merge(preferred: SyncedGarage(cars: [portable], photos: [:]),
                                        other: SyncedGarage(cars: [theirs, portable], photos: [theirs.id.uuidString: "h"]))
        XCTAssertEqual(merged.cars.map(\.name), ["Mine", "Theirs"])
        XCTAssertEqual(merged.photos[theirs.id.uuidString], "h")
        let applied = merged.applying(adaptersFrom: [mine])
        XCTAssertEqual(applied.first?.adapterID, mine.adapterID)
        XCTAssertNil(applied.last?.adapterID)
    }
}
