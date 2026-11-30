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
    private(set) var automaticEnabled = false
    private(set) var liveSpeedMPS = 0.0
    private(set) var liveTrip: TripSummary?
    private(set) var latestPoint: TripPoint?
    private(set) var lastError: String?
    private(set) var isAutomaticTrip = false
    private(set) var isRecording = false
    let vehicle: VehicleAutomation
    let parkedCar: ParkedCarStore

    @ObservationIgnored private let store: TripStore
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let location = CLLocationManager()
    @ObservationIgnored private let passive = CLLocationManager()
    @ObservationIgnored private let motion = CMMotionActivityManager()
    @ObservationIgnored private var state: TripAccumulator?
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
    @ObservationIgnored var navigationFix: ((TripPoint?) -> Void)?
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

    private static let autoKey = "automaticDriveDetection"
    private static let anchorIdentifier = "redline-parked-anchor"

    init(store: TripStore, defaults: UserDefaults = .standard, fixture: Bool = false) {
        self.store = store
        self.defaults = defaults
        self.fixture = fixture
        vehicle = VehicleAutomation(defaults: defaults, fixture: fixture)
        parkedCar = ParkedCarStore(defaults: defaults)
        super.init()
        automaticEnabled = defaults.bool(forKey: Self.autoKey) && !fixture
        vehicle.onChange = { [weak self] in self?.synchronize() }
        vehicle.onConfirmed = { [weak self] transition in self?.applyVehicleTransition(transition) }
        vehicle.archiveIsReady = { [weak self] in self.map { $0.recovered && $0.store.openError == nil } ?? false }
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

    var statusText: String {
        if let openError = store.openError { return openError }
        if completedWriteFailed { return "Trip on hold. Tap finish to retry saving." }
        if isRecording {
            if state?.vehicleMode != nil { return "Vehicle recording" }
            return isAutomaticTrip ? "Automatic recording" : "Manual recording"
        }
        if authorization == .denied || authorization == .restricted { return "Location unavailable" }
        if !isPrecise { return "Precise Location required" }
        if vehicle.enabled {
            if authorization != .authorizedAlways { return "Allow Always to arm vehicle recording" }
            return vehicle.pending?.connected == true ? "Checking vehicle connection" : "Vehicle recording armed"
        }
        if !motionAutomaticEnabled { return "Manual recording ready" }
        if authorization == .authorizedAlways { return "Automatic detection armed" }
        if authorization == .authorizedWhenInUse { return "Automatic detection while open" }
        return "Allow location to begin"
    }

    func startServices() {
        guard !fixture, !started else { return }
        started = true
        recover()
        vehicle.start()
        synchronize()
    }

    func sceneChanged(active: Bool) {
        guard !fixture else { return }
        foreground = active
        if active {
            if store.openError != nil { store.reopen() }
            refreshAuthorization()
            recover()
            if completedWriteFailed { finish(interrupted: true) }
        } else {
            if let latestPoint, latestPoint.speedMPS < 2 { armRegion(near: latestPoint) }
            flush()
        }
        vehicle.sceneChanged(active: active)
        synchronize()
    }

    func protectedDataAvailable() {
        guard !fixture else { return }
        if store.openError != nil { store.reopen() }
        recover()
        vehicle.processPending()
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
        guard CMMotionActivityManager.isActivityAvailable() else {
            lastError = "Motion classification is unavailable on this device. Redline can use GPS for drive detection."
            return
        }
        motionRequested = true
        synchronize()
        queryMotion()
    }

    func setAutomaticEnabled(_ enabled: Bool) {
        guard !fixture else { return }
        automaticEnabled = enabled
        defaults.set(enabled, forKey: Self.autoKey)
        detector.reset()
        if !enabled { probeUntil = nil }
        synchronize()
    }

    var motionAutomaticEnabled: Bool { automaticEnabled && !vehicle.enabled }
    var isVehicleTrip: Bool { state?.vehicleMode != nil }

    func setVehicleMode(_ mode: VehicleAutomationMode) {
        guard !isRecording else { return }
        detector.reset()
        probeUntil = nil
        vehicle.setMode(mode)
    }

    func setVehicleName(_ name: String) {
        guard !isRecording else { return }
        detector.reset()
        probeUntil = nil
        vehicle.setName(name)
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

    func setNavigationDemand(preview: Bool, active: Bool) {
        guard preview != navigationPreview || active != navigationActive else { return }
        navigationPreview = preview
        navigationActive = active
        synchronize()
    }

    func startManualTrip() {
        guard state == nil && !fixture else { return }
        guard locationAllowed else {
            if authorization == .notDetermined { requestLocationAccess() }
            else { lastError = "Allow location access in Settings to record a drive." }
            return
        }
        guard isPrecise else {
            lastError = "Turn on Precise Location for Redline in Settings before recording."
            return
        }
        begin(automatic: false, points: [])
        if isRecording { vehicle.suppressPendingStart() }
    }

    func stopTrip() {
        holdAutomaticUntil = Date().addingTimeInterval(150)
        vehicle.suppressPendingStart()
        finish(interrupted: false)
    }

    private func applyVehicleTransition(_ transition: VehicleTransition) {
        if transition.connected {
            guard state == nil, recovered, store.openError == nil, authorization == .authorizedAlways, isPrecise else { return }
            begin(automatic: true, points: [], vehicleMode: vehicle.mode)
        } else if let active = state, active.vehicleMode == vehicle.mode {
            let cutoff = active.last.flatMap { $0.timestamp > transition.deadline ? transition.deadline : nil }
            finish(interrupted: false, trim: cutoff)
        }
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
        let canMonitor = motionAutomaticEnabled && authorization == .authorizedAlways && isPrecise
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
        let vehiclePreparing = state == nil && recovered && store.openError == nil
            && vehicle.pending?.connected == true && authorization == .authorizedAlways
        let liveMap = navigationPreview && foreground
        let hasDemand = recording || vehiclePreparing || navigationActive || liveMap || ((motionAutomaticEnabled || dashboardVisible) && foreground) || (canMonitor && probing)
        let runStandard = locationAllowed && isPrecise && hasDemand
        if runStandard {
            location.desiredAccuracy = recording || vehiclePreparing || probing || navigationActive ? kCLLocationAccuracyBest : kCLLocationAccuracyNearestTenMeters
            location.distanceFilter = recording || vehiclePreparing || probing || navigationActive || liveMap ? kCLDistanceFilterNone : 6
            location.allowsBackgroundLocationUpdates = recording || vehiclePreparing || navigationActive || (canMonitor && probing)
            location.showsBackgroundLocationIndicator = recording || vehiclePreparing || navigationActive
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
        if motionAvailable && motionAllowed && !motionRunning && (motionAutomaticEnabled || motionRequested) {
            motionRunning = true
            motion.startActivityUpdates(to: .main) { [weak self] update in
                MainActor.assumeIsolated { self?.motionChanged(update) }
            }
        } else if motionRunning && (!motionAllowed || (!motionAutomaticEnabled && !motionRequested)) {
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
        if !motionAutomaticEnabled { synchronize() }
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
        guard motionAutomaticEnabled, isPrecise, locationAllowed, foreground || authorization == .authorizedAlways,
              state == nil, now >= nextProbeAfter, now >= holdAutomaticUntil else { return }
        probeUntil = now.addingTimeInterval(40)
        nextProbeAfter = now.addingTimeInterval(50)
        synchronize()
    }

    private func armRegion(near point: TripPoint) {
        guard motionAutomaticEnabled, authorization == .authorizedAlways, isPrecise,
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
        queryMotion()
        startProbe()
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard started, locationAllowed, isPrecise else { return }
        if manager === passive {
            queryMotion()
            if locations.contains(where: { abs($0.timestamp.timeIntervalSinceNow) <= 100 }) { startProbe() }
            return
        }
        guard standardRunning, !completedWriteFailed || navigationActive || navigationPreview else { return }
        let now = Date()
        let oldest = state == nil ? 60.0 : 900.0
        var newPoint: TripPoint?
        for location in locations.sorted(by: { $0.timestamp < $1.timestamp }) {
            guard now.timeIntervalSince(location.timestamp) <= oldest, location.timestamp.timeIntervalSince(now) <= 5 else { continue }
            let fix = GPSFix(timestamp: location.timestamp, latitude: location.coordinate.latitude, longitude: location.coordinate.longitude,
                             altitude: location.altitude, horizontalAccuracy: location.horizontalAccuracy, verticalAccuracy: location.verticalAccuracy,
                             speed: location.speed, speedAccuracy: location.speedAccuracy, heading: location.course)
            if let state, fix.timestamp < state.summary.startedAt { continue }
            guard let point = filter.ingest(fix) else { continue }
            latestPoint = point
            liveSpeedMPS = point.speedMPS
            newPoint = point
            if !completedWriteFailed { consume(point) }
        }
        if !completedWriteFailed { flush() }
        if let newPoint { navigationFix?(newPoint) }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        if let locationError = error as? CLError, locationError.code == .locationUnknown { return }
        if manager === location && isRecording { lastError = "GPS interrupted. Redline will keep the fixes it already saved." }
    }

    private func consume(_ point: TripPoint) {
        let recentActivity = activity.flatMap { (-30...360).contains(point.timestamp.timeIntervalSince($0.startDate)) ? $0 : nil }
        let pedestrian = recentActivity.map { ($0.walking || $0.running || $0.cycling) && !$0.automotive } ?? false
        let vehicle = recentActivity?.automotive ?? false

        if var active = state {
            active.append(point)
            state = active
            unwritten.append(point)
            liveTrip = active.summary
            if pedestrian && point.speedMPS < 3.5 { walkingSince = walkingSince ?? point.timestamp }
            else { walkingSince = nil }
            if isAutomaticTrip && active.vehicleMode == nil {
                let walkingCutoff = walkingSince.flatMap { point.timestamp.timeIntervalSince($0) >= 30 ? $0 : nil }
                let parkedCutoff = active.stationarySince.flatMap { point.timestamp.timeIntervalSince($0.timestamp) >= 175 ? $0.timestamp : nil }
                if let cutoff = parkedCutoff ?? walkingCutoff {
                    armRegion(near: point)
                    finish(interrupted: false, trim: cutoff)
                }
            }
            return
        }

        guard motionAutomaticEnabled, (foreground || authorization == .authorizedAlways), point.timestamp >= holdAutomaticUntil else { return }
        if point.speedMPS < 2 { armRegion(near: point) }
        if let confirmed = detector.consider(point, automotive: vehicle, pedestrian: pedestrian) {
            begin(automatic: true, points: confirmed)
        }
    }

    private func begin(automatic: Bool, points: [TripPoint], vehicleMode: VehicleAutomationMode? = nil) {
        var trip = TripAccumulator(startedAt: points.first?.timestamp ?? Date(), vehicleMode: vehicleMode)
        for point in points { trip.append(point) }
        do {
            try store.saveRecording(trip, newPoints: points, automatic: automatic)
            state = trip
            isRecording = true
            isAutomaticTrip = automatic
            liveTrip = trip.summary
            probeUntil = nil
            walkingSince = nil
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

    private func finish(interrupted: Bool, trim cutoff: Date? = nil) {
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
            try store.saveRecording(trip, newPoints: [], automatic: isAutomaticTrip, finished: true, trimmingAfter: cutoff)
            if let point = trip.last, point.speedMPS < 2 { armRegion(near: point) }
            state = nil
            isRecording = false
            isAutomaticTrip = false
            liveTrip = nil
            completedWriteFailed = false
            walkingSince = nil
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
                let recoveryWindow: TimeInterval = item.automatic && trip.vehicleMode == nil ? 240 : 1200
                let canResume = index == 0 && locationAllowed && isPrecise && age >= -5 && age <= recoveryWindow
                if canResume {
                    state = trip
                    isRecording = true
                    isAutomaticTrip = item.automatic
                    liveTrip = trip.summary
                    filter = TelemetryFilter(last: trip.last, markNextSegment: true)
                } else {
                    trip.finish(at: trip.last?.timestamp ?? trip.summary.startedAt, interrupted: true)
                    try store.saveRecording(trip, newPoints: [], automatic: item.automatic, finished: true)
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
        if isAutomaticTrip, let state, state.vehicleMode == nil, let last = state.last, now.timeIntervalSince(last.timestamp) >= 420 {
            finish(interrupted: true)
        } else {
            flush()
        }
    }
}
