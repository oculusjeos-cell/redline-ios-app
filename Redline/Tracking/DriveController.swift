@preconcurrency import CoreLocation
import CoreMotion
import Foundation
import Observation
import UIKit

@MainActor @Observable
final class DriveController: NSObject, @preconcurrency CLLocationManagerDelegate {
    private(set) var authorization: CLAuthorizationStatus = .notDetermined
    private(set) var motionAuthorization: CMAuthorizationStatus = .notDetermined
    private(set) var isPrecise = true
    private(set) var liveSpeedMPS = 0.0
    private(set) var liveTrip: TripSummary?
    private(set) var latestPoint: TripPoint?
    private(set) var lastError: String?
    /// The trip in progress was started by a route.
    private(set) var isGuidedTrip = false
    let vehicle: CarConnection
    let parkedCar: ParkedCarStore

    @ObservationIgnored private let store: TripStore
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let location = CLLocationManager()
    @ObservationIgnored private let passive = CLLocationManager()
    @ObservationIgnored private let motion = CMMotionActivityManager()
    @ObservationIgnored private var state: TripAccumulator?
    @ObservationIgnored private var isAutomaticTrip = false
    /// Which car stayed on the audio route through the trip in progress.
    @ObservationIgnored private var sighting = CarSighting()
    /// When the trip's car disconnected, until the phone moves at driving speed again.
    @ObservationIgnored private var carLeftAt: Date?
    @ObservationIgnored private var unwritten: [TripPoint] = []
    @ObservationIgnored private var filter = TelemetryFilter()
    @ObservationIgnored private var detector = DriveStartDetector()
    @ObservationIgnored private var activity: CMMotionActivity?
    @ObservationIgnored private var motionRunning = false
    @ObservationIgnored private var motionRequested = false
    @ObservationIgnored private var standardRunning = false
    @ObservationIgnored private var passiveRunning = false
    @ObservationIgnored private var motionQueryAt = Date.distantPast
    @ObservationIgnored private var foreground = false
    @ObservationIgnored private var dashboardVisible = true
    @ObservationIgnored private var navigationPreview = false
    @ObservationIgnored private var navigationActive = false
    /// The route being followed, held or not. Its trip runs until arrival; parking does not end it.
    @ObservationIgnored private var route: GuidedRoute?
    @ObservationIgnored var navigationFix: ((TripPoint?) -> Void)?
    /// Every fix as Core Location gives it, before the recording filter, so the map can show a first rough
    /// place at once while GPS settles. Display only.
    @ObservationIgnored var roughFix: ((CLLocation) -> Void)?
    /// The car's own data from a linked OBD adapter while it is live. Its speed replaces GPS speed for the
    /// readouts, the route and the trip, braking comes from its speed changes, and idle time from its RPM.
    @ObservationIgnored var carData: (() -> OBDSnapshot?)?
    /// The car's speed and RPM are on, from the adapter.
    private(set) var usingCarData = false
    @ObservationIgnored private var lastCarFix: (at: Date, mps: Double)?
    /// The phone's last known place, cached by Core Location, for an instant map on launch.
    var lastKnownLocation: CLLocation? { fixture ? nil : location.location }
    @ObservationIgnored private var started = false
    @ObservationIgnored private var recovered = false
    @ObservationIgnored private var probeUntil: Date?
    @ObservationIgnored private var nextProbeAfter = Date.distantPast
    @ObservationIgnored private var holdAutomaticUntil = Date.distantPast
    @ObservationIgnored private var walkingSince: Date?
    @ObservationIgnored private var watchdog: Timer?
    @ObservationIgnored private var currentRegion: CLCircularRegion?
    @ObservationIgnored private var completedWriteFailed = false
    @ObservationIgnored private let fixture: Bool
    /// Off only in simulator tests that drive the live map but are not about recording.
    @ObservationIgnored private let recordsTrips: Bool

    private static let anchorIdentifier = "redline-parked-anchor"

    init(store: TripStore, defaults: UserDefaults = .standard, fixture: Bool = false, recordsTrips: Bool = true) {
        self.store = store
        self.defaults = defaults
        self.fixture = fixture
        self.recordsTrips = recordsTrips && !fixture
        vehicle = CarConnection(defaults: defaults, fixture: fixture)
        parkedCar = ParkedCarStore(defaults: defaults)
        super.init()
        vehicle.onConnected = { [weak self] in self?.carConnected() }
        vehicle.onDisconnected = { [weak self] name, date in self?.carDisconnected(name, at: date) }
        vehicle.onParkingObserved = { [weak self] transition in
            guard let self else { return }
            self.parkedCar.capture(transition, point: self.locationAllowed && self.isPrecise ? self.latestPoint : nil)
        }
        vehicle.onParkingCancelled = { [weak self] reconnected in self?.parkedCar.cancel(reconnected: reconnected) }
        vehicle.onParkingConfirmed = { [weak self] transition in
            guard let self else { return }
            let home = SavedPlaces(defaults: self.defaults).places.first { $0.kind == .home }
            self.parkedCar.confirm(transition, at: Date(), home: home)
        }
        vehicle.restoreParkingCandidate(parkedCar.pending?.transition)
        if !fixture {
            authorization = location.authorizationStatus
            isPrecise = location.accuracyAuthorization == .fullAccuracy
            motionAuthorization = CMMotionActivityManager.authorizationStatus()
            location.delegate = self
            passive.delegate = self
            location.activityType = .automotiveNavigation
            location.pausesLocationUpdatesAutomatically = false
        }
    }

    /// Only what keeps Redline from recording every drive. Nil when nothing does: recording itself is never shown.
    var statusText: String? {
        if let openError = store.openError { return openError }
        if authorization == .denied || authorization == .restricted { return "Location unavailable" }
        if !isPrecise { return "Precise Location required" }
        if authorization == .authorizedWhenInUse { return "Allow Always to record drives while locked" }
        if authorization != .authorizedAlways { return "Allow location to begin" }
        return nil
    }

    func startServices() {
        guard !fixture, !started else { return }
        started = true
        recover()
        vehicle.start()
        synchronize()
        // Trips saved without addresses cannot be grouped by place. A few per launch, newest first.
        Task { [store] in await store.resolveMissingAddresses(limit: 10) }
    }

    func sceneChanged(active: Bool) {
        guard !fixture else { return }
        foreground = active
        if active {
            if store.openError != nil { store.reopen() }
            refreshAuthorization()
            recover()
            // A trip held by a failed write retries saving on its own.
            if completedWriteFailed { finish(interrupted: true) }
            vehicle.refresh()
        } else {
            if let latestPoint, latestPoint.speedMPS < 2 { armRegion(near: latestPoint) }
            flush()
        }
        synchronize()
    }

    func protectedDataAvailable() {
        guard !fixture else { return }
        if store.openError != nil { store.reopen() }
        recover()
        vehicle.refresh()
        synchronize()
    }

    func requestLocationAccess() {
        guard !fixture else { return }
        location.requestWhenInUseAuthorization()
    }

    func requestAlwaysAccess() {
        guard !fixture else { return }
        if authorization == .notDetermined { requestLocationAccess() }
        else if authorization == .authorizedWhenInUse { location.requestAlwaysAuthorization() }
    }

    func requestMotionAccess() {
        guard !fixture else { return }
        // Without Motion, GPS alone detects drives.
        guard CMMotionActivityManager.isActivityAvailable() else { return }
        motionRequested = true
        synchronize()
        queryMotion()
    }

    func clearError() { lastError = nil }

    #if DEBUG && targetEnvironment(simulator)
    func showPreviewSpeed() {
        guard fixture else { return }
        authorization = .authorizedWhenInUse
        liveSpeedMPS = 29.05
        latestPoint = TripPoint(timestamp: Date(), latitude: 41.882, longitude: -87.628,
                                speedMPS: liveSpeedMPS, altitude: 183, horizontalAccuracy: 4,
                                heading: 0, verticalAccuracy: 4, accelerationMPS2: nil, isSegmentStart: true)
    }
    #endif

    func setDashboardVisible(_ visible: Bool) {
        dashboardVisible = visible
        synchronize()
    }

    /// `route` is the route being followed, held or not, and nil once it ends. Starting one records a trip at once.
    /// Ending one without arriving leaves the trip to end on its own.
    func setNavigationDemand(preview: Bool, active: Bool, route: GuidedRoute?) {
        guard preview != navigationPreview || active != navigationActive || route != self.route else { return }
        let starting = route != nil && self.route == nil
        navigationPreview = preview
        navigationActive = active
        self.route = route
        if starting { startGuidedTrip() }
        synchronize()
    }

    /// The route arrived: its trip ends here, named after the destination when it ended near it.
    /// `report` says how the trip went against its first arrival estimate, and is saved with the trip.
    func routeArrived(report: TripRouteReport? = nil) {
        guard let active = state else { return }
        holdAutomaticUntil = Date().addingTimeInterval(150)
        finish(interrupted: false, destination: AutoRecord.destinationName(of: route, for: active), report: report)
    }

    /// The driver ended the route. Stopped or nearly so, the drive is over and its trip ends now, so it is in
    /// the trip list at once. Still driving, the trip goes on and ends on its own.
    func routeEnded() {
        guard state != nil, route == nil, liveSpeedMPS < 3 else { return }
        holdAutomaticUntil = Date().addingTimeInterval(150)
        finish(interrupted: false)
    }

    private func startGuidedTrip() {
        guard recordsTrips, started, recovered, state == nil, store.openError == nil, locationAllowed, isPrecise else { return }
        begin(automatic: false, points: [], guided: true)
    }

    /// A car came onto the audio route: part of the trip in progress, else a hint that a drive may be starting.
    private func carConnected() {
        if state != nil {
            carLeftAt = nil
            sighting.observe(vehicle.connectedName, at: Date())
        } else {
            queryMotion()
            startProbe()
        }
    }

    /// The trip's car went away: the drive ends there unless the phone moves at driving speed again.
    private func carDisconnected(_ name: String, at date: Date) {
        guard state != nil else { return }
        if sighting.current?.caseInsensitiveCompare(name) == .orderedSame { carLeftAt = date }
        sighting.observe(nil, at: date)
    }

    private var locationAllowed: Bool { authorization == .authorizedAlways || authorization == .authorizedWhenInUse }

    private func refreshAuthorization() {
        authorization = location.authorizationStatus
        isPrecise = location.accuracyAuthorization == .fullAccuracy
        motionAuthorization = CMMotionActivityManager.authorizationStatus()
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        refreshAuthorization()
        if started, !locationAllowed || !isPrecise {
            finish(interrupted: true)
            navigationFix?(nil)
        }
        synchronize()
    }

    private func synchronize() {
        guard started, !fixture else { return }
        let canMonitor = recordsTrips && authorization == .authorizedAlways && isPrecise
        if canMonitor && !passiveRunning && CLLocationManager.significantLocationChangeMonitoringAvailable() {
            passive.startMonitoringSignificantLocationChanges()
            passiveRunning = true
        } else if !canMonitor && passiveRunning {
            passive.stopMonitoringSignificantLocationChanges()
            passiveRunning = false
        }
        if !canMonitor { disarmRegion() }
        let probing = probeUntil.map { $0 > Date() } ?? false
        let recording = state != nil && !completedWriteFailed
        let liveMap = navigationPreview && foreground
        let hasDemand = recording || navigationActive || liveMap || ((recordsTrips || dashboardVisible) && foreground) || (canMonitor && probing)
        let runStandard = locationAllowed && isPrecise && hasDemand
        if runStandard {
            // The live map asks for the best accuracy too, so GPS settles on the car as fast as it can.
            location.desiredAccuracy = recording || probing || navigationActive || liveMap ? kCLLocationAccuracyBest : kCLLocationAccuracyNearestTenMeters
            location.distanceFilter = recording || probing || navigationActive || liveMap ? kCLDistanceFilterNone : 6
            location.allowsBackgroundLocationUpdates = recording || navigationActive || (canMonitor && probing)
            // Silent: no indicator of Redline's own. iOS still shows the pill where it insists (While Using access).
            location.showsBackgroundLocationIndicator = false
            if !standardRunning {
                location.startUpdatingLocation()
                standardRunning = true
            }
        } else if standardRunning {
            location.stopUpdatingLocation()
            location.allowsBackgroundLocationUpdates = false
            standardRunning = false
            latestPoint = nil
            liveSpeedMPS = 0
            navigationFix?(nil)
            filter = TelemetryFilter(last: state?.last)
            detector.reset()
        }

        let motionAvailable = CMMotionActivityManager.isActivityAvailable()
        let motionAllowed = motionAuthorization == .authorized || (motionAuthorization == .notDetermined && motionRequested)
        if motionAvailable && motionAllowed && !motionRunning && (recordsTrips || motionRequested) {
            motionRunning = true
            motion.startActivityUpdates(to: .main) { [weak self] update in
                MainActor.assumeIsolated { self?.motionChanged(update) }
            }
        } else if motionRunning && (!motionAllowed || (!recordsTrips && !motionRequested)) {
            motion.stopActivityUpdates()
            motionRunning = false
            activity = nil
        }
        if runStandard && watchdog == nil {
            watchdog = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.checkTimers() }
            }
        } else if !runStandard {
            watchdog?.invalidate()
            watchdog = nil
        }
    }

    private func motionChanged(_ update: CMMotionActivity?) {
        motionAuthorization = CMMotionActivityManager.authorizationStatus()
        if motionAuthorization != .notDetermined { motionRequested = false }
        guard let update, update.confidence != .low else { return }
        if activity.map({ $0.startDate <= update.startDate }) ?? true { activity = update }
        if update.automotive && !update.stationary { startProbe() }
        if !recordsTrips { synchronize() }
    }

    private func queryMotion() {
        let now = Date()
        guard CMMotionActivityManager.isActivityAvailable(), motionRequested || motionAuthorization == .authorized,
              now.timeIntervalSince(motionQueryAt) >= 30 else { return }
        motionQueryAt = now
        motion.queryActivityStarting(from: now.addingTimeInterval(-180), to: now, to: .main) { [weak self] activities, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.motionAuthorization = CMMotionActivityManager.authorizationStatus()
                if self.motionAuthorization != .notDetermined { self.motionRequested = false }
                if let last = activities?.last { self.motionChanged(last) }
                self.synchronize()
            }
        }
    }

    private func startProbe() {
        let now = Date()
        guard recordsTrips, isPrecise, locationAllowed, foreground || authorization == .authorizedAlways,
              state == nil, now >= nextProbeAfter, now >= holdAutomaticUntil else { return }
        probeUntil = now.addingTimeInterval(40)
        nextProbeAfter = now.addingTimeInterval(50)
        synchronize()
    }

    private func armRegion(near point: TripPoint) {
        guard recordsTrips, authorization == .authorizedAlways, isPrecise,
              point.horizontalAccuracy <= 35, point.timestamp.timeIntervalSinceNow > -90,
              CLLocationManager.isMonitoringAvailable(for: CLCircularRegion.self) else { return }
        let region = currentRegion ?? passive.monitoredRegions.first(where: { $0.identifier == Self.anchorIdentifier }) as? CLCircularRegion
        if let region, Geo.distance(region.center.latitude, region.center.longitude, point.latitude, point.longitude) < 80 { return }
        let radius = min(150, passive.maximumRegionMonitoringDistance)
        guard radius >= 100 else { return }
        let anchor = CLCircularRegion(center: CLLocationCoordinate2D(latitude: point.latitude, longitude: point.longitude),
                                     radius: radius, identifier: Self.anchorIdentifier)
        anchor.notifyOnEntry = false
        anchor.notifyOnExit = true
        passive.startMonitoring(for: anchor)
        currentRegion = anchor
    }

    private func disarmRegion() {
        for region in passive.monitoredRegions where region.identifier == Self.anchorIdentifier { passive.stopMonitoring(for: region) }
        currentRegion = nil
    }

    func locationManager(_ manager: CLLocationManager, didExitRegion region: CLRegion) {
        guard region.identifier == Self.anchorIdentifier else { return }
        disarmRegion()
        vehicle.refresh()
        queryMotion()
        startProbe()
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard started, locationAllowed, isPrecise else { return }
        if manager === passive {
            vehicle.refresh()
            queryMotion()
            if locations.contains(where: { abs($0.timestamp.timeIntervalSinceNow) <= 100 }) { startProbe() }
            return
        }
        guard standardRunning, !completedWriteFailed || navigationActive || navigationPreview else { return }
        if let newest = locations.max(by: { $0.timestamp < $1.timestamp }) { roughFix?(newest) }
        let now = Date()
        let oldest = state == nil ? 60.0 : 900.0
        var newPoint: TripPoint?
        for location in locations.sorted(by: { $0.timestamp < $1.timestamp }) {
            guard now.timeIntervalSince(location.timestamp) <= oldest, location.timestamp.timeIntervalSince(now) <= 5 else { continue }
            let fix = GPSFix(timestamp: location.timestamp, latitude: location.coordinate.latitude, longitude: location.coordinate.longitude,
                             altitude: location.altitude, horizontalAccuracy: location.horizontalAccuracy, verticalAccuracy: location.verticalAccuracy,
                             speed: location.speed, speedAccuracy: location.speedAccuracy, heading: location.course)
            if let state, fix.timestamp < state.summary.startedAt { continue }
            guard let gpsPoint = filter.ingest(fix) else { continue }
            let point = withCarData(gpsPoint)
            latestPoint = point
            liveSpeedMPS = point.speedMPS
            newPoint = point
            if !completedWriteFailed { consume(point) }
        }
        if !completedWriteFailed { flush() }
        if let newPoint { navigationFix?(newPoint) }
    }

    /// Live car readings between fixes keep the speed readout as quick as the car reports it.
    func carUpdated(_ snapshot: OBDSnapshot) {
        guard let kph = snapshot.speedKph, let at = snapshot.updatedAt else { return }
        guard Date().timeIntervalSince(at) <= 3 else { return }
        if !usingCarData { usingCarData = true }
        let mps = kph / 3.6
        if started, standardRunning, abs(liveSpeedMPS - mps) >= 0.05 { liveSpeedMPS = mps }
    }

    /// The GPS fix with the car's own speed, and the acceleration between the car's readings, when the
    /// adapter is live. GPS keeps the place; the car knows its speed better.
    private func withCarData(_ point: TripPoint) -> TripPoint {
        guard let snapshot = carData?(), let kph = snapshot.speedKph, (0...400).contains(kph) else {
            if usingCarData { usingCarData = false }
            return point
        }
        let speed = kph / 3.6
        var acceleration: Double?
        if let previous = lastCarFix, !point.isSegmentStart {
            let elapsed = point.timestamp.timeIntervalSince(previous.at)
            if (0.4...5).contains(elapsed) {
                let rate = (speed - previous.mps) / elapsed
                if abs(rate) <= 12 { acceleration = rate }
            }
        }
        lastCarFix = (point.timestamp, speed)
        if !usingCarData { usingCarData = true }
        if var active = state {
            let elapsed = active.last.map { point.timestamp.timeIntervalSince($0.timestamp) } ?? 0
            active.recordCar(snapshot, over: elapsed)
            state = active
        }
        return TripPoint(id: point.id, timestamp: point.timestamp, latitude: point.latitude, longitude: point.longitude,
                         speedMPS: speed < 0.3 ? 0 : speed, altitude: point.altitude, horizontalAccuracy: point.horizontalAccuracy,
                         heading: point.heading, verticalAccuracy: point.verticalAccuracy,
                         accelerationMPS2: acceleration, isSegmentStart: point.isSegmentStart)
    }

    private func consume(_ point: TripPoint) {
        let recentActivity = activity.flatMap { (-30...360).contains(point.timestamp.timeIntervalSince($0.startDate)) ? $0 : nil }
        let pedestrian = recentActivity.map { ($0.walking || $0.running || $0.cycling) && !$0.automotive } ?? false
        let automotive = recentActivity?.automotive ?? false

        if var active = state {
            active.append(point)
            state = active
            unwritten.append(point)
            liveTrip = active.summary
            if pedestrian && point.speedMPS < 3.5 { walkingSince = walkingSince ?? point.timestamp }
            else { walkingSince = nil }
            sighting.observe(vehicle.connectedName, at: point.timestamp)
            if let left = carLeftAt, point.timestamp > left, point.speedMPS >= 3 { carLeftAt = nil }
            if let cutoff = AutoRecord.cutoff(for: active, at: point, walkingSince: walkingSince, carLeftAt: carLeftAt, routing: route != nil) {
                armRegion(near: point)
                finish(interrupted: false, trim: cutoff)
            }
            return
        }

        guard recordsTrips, (foreground || authorization == .authorizedAlways), point.timestamp >= holdAutomaticUntil else { return }
        if point.speedMPS < 2 { armRegion(near: point) }
        if let confirmed = detector.consider(point, automotive: automotive, pedestrian: pedestrian) {
            begin(automatic: true, points: confirmed)
        }
    }

    private func begin(automatic: Bool, points: [TripPoint], guided: Bool = false) {
        var trip = TripAccumulator(startedAt: points.first?.timestamp ?? Date())
        for point in points { trip.append(point) }
        do {
            try store.saveRecording(trip, newPoints: points, automatic: automatic)
            state = trip
            isAutomaticTrip = automatic
            isGuidedTrip = guided
            liveTrip = trip.summary
            probeUntil = nil
            walkingSince = nil
            carLeftAt = nil
            sighting = CarSighting()
            sighting.observe(vehicle.connectedName, at: trip.summary.startedAt)
            filter = TelemetryFilter(last: trip.last)
            detector.reset()
            disarmRegion()
            synchronize()
        } catch { reportWriteFailure() }
    }

    private func flush() {
        guard let state, !unwritten.isEmpty else { return }
        do {
            try store.saveRecording(state, newPoints: unwritten, automatic: isAutomaticTrip)
            unwritten.removeAll(keepingCapacity: true)
        } catch {
            reportWriteFailure()
            if unwritten.count >= 480 {
                completedWriteFailed = true
                synchronize()
            }
        }
    }

    private func reportWriteFailure() {
        lastError = "Redline could not save new data. Saved fixes are preserved. Check available storage and retry."
    }

    private func finish(interrupted: Bool, trim cutoff: Date? = nil, destination: String? = nil,
                        report: TripRouteReport? = nil) {
        guard var trip = state else { return }
        flush()
        guard unwritten.isEmpty else { completedWriteFailed = true; synchronize(); return }
        do {
            if let cutoff { trip = try store.reconstruct(trip.summary, through: cutoff) }
            if cutoff != nil || interrupted {
                trip.finish(at: trip.last?.timestamp ?? trip.summary.startedAt, interrupted: interrupted)
            } else {
                let ended = trip.last.map { min(Date(), $0.timestamp.addingTimeInterval(30)) } ?? Date()
                trip.finish(at: ended, interrupted: false)
            }
            trip.nameDestination(destination)
            trip.attachRouteReport(report)
            let car = sighting.car(from: trip.summary.startedAt, to: trip.summary.endedAt)
            trip.tagVehicle(car)
            if AutoRecord.keeps(trip) {
                try store.saveRecording(trip, newPoints: [], automatic: isAutomaticTrip, finished: true, trimmingAfter: cutoff)
                vehicle.learn(car)
                let id = trip.summary.id
                Task { [store] in try? await store.resolveAddresses(id) }
            } else {
                // A false start: still pending, so it never reached the trip list.
                try store.discardRecording(trip.summary.id)
            }
            if let point = trip.last, point.speedMPS < 2 { armRegion(near: point) }
            state = nil
            isAutomaticTrip = false
            isGuidedTrip = false
            liveTrip = nil
            completedWriteFailed = false
            walkingSince = nil
            carLeftAt = nil
            sighting = CarSighting()
            detector.reset()
            synchronize()
        } catch {
            completedWriteFailed = true
            reportWriteFailure()
            synchronize()
        }
    }

    private func recover() {
        guard !recovered, store.openError == nil else { return }
        do {
            let pending = try store.pendingRecordings()
            let now = Date()
            for (index, item) in pending.enumerated() {
                var trip = item.state
                let age = now.timeIntervalSince(trip.last?.timestamp ?? trip.summary.startedAt)
                let recoveryWindow: TimeInterval = item.automatic ? 240 : 1200
                // With recording off (simulator tests only) a trip left by a terminated app is finished, never resumed.
                let canResume = recordsTrips && index == 0 && locationAllowed && isPrecise && age >= -5 && age <= recoveryWindow
                if canResume {
                    state = trip
                    isAutomaticTrip = item.automatic
                    liveTrip = trip.summary
                    sighting = CarSighting()
                    sighting.observe(vehicle.connectedName, at: now)
                    filter = TelemetryFilter(last: trip.last, markNextSegment: true)
                } else {
                    trip.finish(at: trip.last?.timestamp ?? trip.summary.startedAt, interrupted: true)
                    if AutoRecord.keeps(trip) { try store.saveRecording(trip, newPoints: [], automatic: item.automatic, finished: true) }
                    else { try store.discardRecording(trip.summary.id) }
                }
            }
            recovered = true
        } catch { reportWriteFailure() }
    }

    private func checkTimers() {
        let now = Date()
        vehicle.processPending()
        if let point = latestPoint, now.timeIntervalSince(point.timestamp) > 20 {
            liveSpeedMPS = 0
            latestPoint = nil
            navigationFix?(nil)
        }
        if let probeUntil, now >= probeUntil {
            self.probeUntil = nil
            synchronize()
        }
        if let state, AutoRecord.isStale(state, at: now, routing: route != nil) {
            finish(interrupted: true)
        } else if let state, !completedWriteFailed,
                  let cutoff = AutoRecord.cutoff(for: state, asOf: now, walkingSince: walkingSince, carLeftAt: carLeftAt, routing: route != nil) {
            if let last = state.last { armRegion(near: last) }
            finish(interrupted: false, trim: cutoff)
        } else {
            flush()
        }
    }
}
