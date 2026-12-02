import CoreLocation
import Foundation
import MapKit
import Observation

@MainActor @Observable
final class DriveNavigation {
    private static let avoidHighwaysKey = "navigation.avoidHighways"
    private static let avoidTollsKey = "navigation.avoidTolls"

    private(set) var position: NavigationPosition?
    /// Destination search, owned by `NavigationSearch`. Route selection stays here through `route(to:)`.
    let destinationSearch: NavigationSearch
    var results: [NavigationPlace] { destinationSearch.results }
    var isSearching: Bool { destinationSearch.isSearching }
    private(set) var routes: [DrivingRoute] = []
    private(set) var selectedRoute: DrivingRoute?
    private(set) var destination: NavigationPlace?
    /// Places to drive through, in order, before the destination. A stop leaves the list once it is passed.
    private(set) var stops: [NavigationPlace] = []
    private(set) var isRouting = false
    private(set) var isNavigating = false
    /// Guidance is held: the route stays, and there are no steps, voice, reroutes or arrival until resumed.
    private(set) var isPaused = false
    private(set) var isRerouting = false
    private(set) var hasArrived = false
    private(set) var error: String?
    private(set) var nextInstruction: String?
    private(set) var nextManeuverSymbol: String?
    private(set) var distanceToManeuver: Double?
    /// The lanes before the next maneuver, left to right, when the mapped road says which ones take it.
    private(set) var nextLanes: [NavigationLane]?
    private(set) var distanceRemaining: Double?
    private(set) var timeRemaining: TimeInterval?
    private(set) var estimatedArrival: Date?
    /// How much longer traffic makes the rest of the drive than clear roads would, when Apple's times show it.
    private(set) var trafficDelay: TimeInterval?
    /// Apple's time for the same trip at night, with clear roads, for the route it was measured for.
    private var clearRoads: (routeID: UUID, seconds: TimeInterval, meters: Double)?
    /// Apple's live time from the car to the destination, refreshed while guiding, and where along the route it was asked.
    @ObservationIgnored private var liveTime: (routeID: UUID, seconds: TimeInterval, remaining: Double)?
    @ObservationIgnored private var liveTimeAskedAt: Date?
    @ObservationIgnored private var trafficTask: Task<Void, Never>?
    /// The slow stretches of the selected route, from Apple's time for each stretch now against clear roads,
    /// so the map shows where the traffic is and the delay is never claimed without it.
    private(set) var trafficStretches: [TrafficStretch] = []
    @ObservationIgnored private var stretchTask: Task<Void, Never>?
    /// Confirmed meters along the active route. The map removes the line behind it.
    private(set) var routeProgress: Double?
    /// Where the selected place lies from the drivable arrival point, when they are apart.
    private(set) var arrivalNote: String?
    /// When the arrived state finishes on its own: guidance is over, the route clears and the map returns to normal.
    /// Nil when nothing has arrived or the arrival was already finished or replaced.
    private(set) var arrivalEndsAt: Date?
    /// When the arrived state last finished on its own, so the screen can return its camera and drawer to normal.
    private(set) var arrivalAutoEndedAt: Date?

    var voiceMode: NavigationVoiceMode {
        didSet {
            if oldValue != voiceMode { speech.stop() }
            if !fixture { defaults.set(voiceMode.rawValue, forKey: "navigation.voiceMode") }
        }
    }

    var avoidHighways: Bool {
        didSet {
            guard oldValue != avoidHighways else { return }
            if !fixture { defaults.set(avoidHighways, forKey: Self.avoidHighwaysKey) }
            routePreferencesChanged()
        }
    }

    var avoidTolls: Bool {
        didSet {
            guard oldValue != avoidTolls else { return }
            if !fixture { defaults.set(avoidTolls, forKey: Self.avoidTollsKey) }
            routePreferencesChanged()
        }
    }

    var isSpeedLimitLookupEnabled: Bool {
        get { live.isSpeedLimitLookupEnabled }
        set { live.setSpeedLimitLookupEnabled(newValue) }
    }

    var isLiveAlertsEnabled: Bool {
        get { live.isLiveAlertsEnabled }
        set { live.setLiveAlertsEnabled(newValue) }
    }

    var isAlternateRoadServerEnabled: Bool {
        get { live.isAlternateRoadServerEnabled }
        set { live.setAlternateRoadServerEnabled(newValue) }
    }

    var speedLimit: PostedSpeedLimit? { live.speedLimit }
    var alerts: [NavigationAlert] { live.alerts }

    /// Mapped stop signs and traffic signals near the car, or ahead on the route while guiding.
    /// Fixtures use synthetic controls through the same filter and the same Live alerts switch.
    var roadControls: [NavigationRoadControl] {
        guard fixture || guidanceFixture else { return live.roadControls }
        guard live.isLiveAlertsEnabled, let position, fixture || isFresh(position) else { return [] }
        let controls = fixture ? NavigationFixture.roadControls : fixtureControls
        return NavigationRoadControl.visible(controls, position: position, route: guiding ? selectedRoute : nil,
                                             progress: guiding ? routeProgress : nil)
    }
    var dataStatus: String { live.dataStatus }
    /// The nearest alert ahead with its distance, for the on-route banner.
    var nextRoadAlert: RoadAlertAhead? { live.nextRoadAlert }
    /// Why traffic incidents are not shown (for example no Mapbox token), or nil when they work.
    var trafficStatus: String? { live.trafficStatus }
    var isDeveloperOptionsEnabled: Bool {
        get { live.isDeveloperOptionsEnabled }
        set { live.setDeveloperOptionsEnabled(newValue) }
    }
    /// Developer-only, in the Developer section of Settings.
    var isMapboxTokenSet: Bool { live.isMapboxTokenSet }
    func setMapboxToken(_ raw: String) -> MapboxToken.Update { live.setMapboxToken(raw) }
    @discardableResult func clearMapboxToken() -> MapboxToken.Update { live.clearMapboxToken() }

    /// The business or point of interest at a coordinate, for the place card: name, category, phone and website.
    /// Nil when Apple has no named place within 60 m or cannot be reached. A given `name` wins over a nearer neighbour.
    func placeDetails(name: String?, address: String?, latitude: Double, longitude: Double) async -> NavigationPlace? {
        guard Geo.valid(latitude: latitude, longitude: longitude) else { return nil }
        if fixture { return NavigationFixture.details(name: name, latitude: latitude, longitude: longitude) }
        let coordinate = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
        return await PlaceNamer.shared.place(near: coordinate, address: address, preferred: name).map(NavigationPlace.init)
    }
    var locationAuthorization: CLAuthorizationStatus { drive.authorization }
    var isPreciseLocation: Bool { drive.isPrecise }

    /// The selected place as the person chose it. Routes end at the nearest drivable point instead.
    var destinationCoordinate: CLLocationCoordinate2D? { destination?.mapItem.placemark.coordinate }

    /// The route's drivable arrival point, shown apart from the destination pin when the two differ.
    var arrivalPoint: CLLocationCoordinate2D? {
        guard let arrival = selectedRoute?.arrivalCoordinate, let place = destinationCoordinate,
              NavigationLine.distance(arrival, place) >= Self.separatedArrival else { return nil }
        return arrival
    }

    /// The car as the map draws it. Guidance and recording keep using the measured fix.
    var mapPresentationPosition: NavigationPosition? {
        if fixture { return position }
        guard let position else { return nil }
        if isNavigating && !isPaused {
            // Navigation keeps GPS running in the background, so a fresh fix stays valid across a return.
            guard isFresh(position) else { return nil }
            if !isRerouting, let mapAlignedPosition, mapAlignedPosition.timestamp == position.timestamp { return mapAlignedPosition }
            return position
        }
        // Browsing stops GPS while away. Only a fix received since the return is current.
        guard let mapFreshSince, position.timestamp >= mapFreshSince else { return nil }
        return position
    }

    nonisolated private static let separatedArrival = 25.0
    private var mapFreshSince: Date?
    private var mapAlignedPosition: NavigationPosition?
    /// The timestamp of the received fix while `stillness` holds the car. Display only.
    private var stationaryFix: Date?
    @ObservationIgnored private var stillness = StationaryGate()
    /// The route pose where the current hold began, for the gate revision that set it.
    @ObservationIgnored private var heldAlignment: (revision: Int, position: NavigationPosition)?
    private var routeAvoidance: RouteAvoidance { .init(highways: avoidHighways, tolls: avoidTolls) }

    @ObservationIgnored private let drive: DriveController
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let fixture: Bool
    /// Simulator only: a synthetic route laid from the first simulated GPS fix, for rendered guidance checks.
    @ObservationIgnored private let guidanceFixture: Bool
    @ObservationIgnored private var guidanceFixtureSeeded = false
    private var fixtureControls: [NavigationRoadControl] = []
    @ObservationIgnored private let speech = NavigationVoice()
    @ObservationIgnored private let live: NavigationLiveData
    @ObservationIgnored private var mapVisible = false
    @ObservationIgnored private var foreground = false
    @ObservationIgnored private var routeTask: Task<Void, Never>?
    @ObservationIgnored private var directions: MKDirections?
    @ObservationIgnored private var routeToken = UUID()
    @ObservationIgnored private var awaitingRouteOrigin = false
    @ObservationIgnored private var guidance = GuidanceProgress()
    @ObservationIgnored private var rerouteGate = NavigationRerouteGate()
    @ObservationIgnored private var lastApproach: Double?
    @ObservationIgnored private var lastTurn: Double?
    @ObservationIgnored private var routeAdvisories: [NavigationAlert] = []
    @ObservationIgnored private var stepAdvisories: [String: NavigationAlert] = [:]
    @ObservationIgnored private let activities: NavigationActivityController
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let arrivalHold: TimeInterval
    @ObservationIgnored private var arrivalTask: Task<Void, Never>?

    /// How long "You have arrived" shows before guidance finishes on its own.
    static let arrivalHoldSeconds: TimeInterval = 8

    /// `now` is the clock for the arrival hold; tests pass their own.
    init(drive: DriveController, defaults: UserDefaults = .standard, fixture: Bool = false,
         now: @escaping () -> Date = Date.init) {
        self.drive = drive
        self.defaults = defaults
        self.fixture = fixture
        self.now = now
        var hold = Self.arrivalHoldSeconds
        #if DEBUG && targetEnvironment(simulator)
        // UI tests that inspect the arrived screen on a slow simulator hold it longer.
        let arguments = ProcessInfo.processInfo.arguments
        if let index = arguments.firstIndex(of: "-RedlineArrivalHold"), index + 1 < arguments.count,
           let seconds = TimeInterval(arguments[index + 1]), seconds > 0 {
            hold = seconds
        }
        #endif
        arrivalHold = hold
        #if targetEnvironment(simulator)
        guidanceFixture = !fixture && ProcessInfo.processInfo.arguments.contains("-RedlineGuidanceFixture")
        #else
        guidanceFixture = false
        #endif
        // No Live Activity for fixtures, simulator test launches or unit tests.
        var underTest = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        #if DEBUG && targetEnvironment(simulator)
        underTest = underTest || ProcessInfo.processInfo.arguments.contains { $0.hasPrefix("-Redline") }
        #endif
        activities = NavigationActivityController(enabled: !fixture && !underTest)
        live = NavigationLiveData(defaults: defaults, fixture: fixture)
        destinationSearch = NavigationSearch(fixture: fixture)
        voiceMode = fixture ? .guidance : NavigationVoiceMode(rawValue: defaults.string(forKey: "navigation.voiceMode") ?? "") ?? .guidance
        avoidHighways = !fixture && defaults.bool(forKey: Self.avoidHighwaysKey)
        avoidTolls = !fixture && defaults.bool(forKey: Self.avoidTollsKey)
        if fixture { position = NavigationFixture.position }
        drive.navigationFix = { [weak self] point in self?.receive(point) }
        live.speak = { [weak self] text in
            guard let self, !self.fixture, !self.isPaused, self.voiceMode != .mute,
                  self.isNavigating || (self.mapVisible && self.foreground) else { return false }
            return self.speech.speak(text)
        }
    }

    func setMapVisible(_ visible: Bool) {
        mapVisible = visible
        if fixture && visible { position = NavigationFixture.position }
        if visible { finishArrivalIfDue() }
        synchronizeLocationDemand()
        refreshMapReception()
    }

    func sceneChanged(active: Bool) {
        foreground = active
        // A suspended app may miss the hold's timer; coming back finishes an arrival that is due.
        if active { finishArrivalIfDue() }
        synchronizeLocationDemand()
        refreshMapReception()
    }

    func requestLocationAccess() { drive.requestLocationAccess() }

    func clearError() { error = nil }

    func search(_ query: String) {
        destinationSearch.update(query, near: searchOrigin)
    }

    /// A full-text search for the typed query, biased by the same fresh fix as suggestions.
    func submitSearch(_ query: String) {
        destinationSearch.submit(query, near: searchOrigin)
    }

    private var searchOrigin: CLLocationCoordinate2D? { position.flatMap { isFresh($0) ? $0.coordinate : nil } }

    /// Where a search for a stop is centred: the fresh fix, as for the destination search.
    var searchCoordinate: CLLocationCoordinate2D? { searchOrigin }

    /// A search of its own for picking a stop, so the destination search stays as it was.
    func makeStopSearch() -> NavigationSearch { NavigationSearch(fixture: fixture) }

    func clearSearch() { destinationSearch.clear() }

    func route(to place: NavigationPlace) {
        guard !isNavigating else { return }
        clearSearch()
        destination = place
        stops = []
        loadRoutePreview(to: place)
    }

    /// The most stops one route takes.
    static let maxStops = 3

    var canAddStop: Bool { destination != nil && !hasArrived && stops.count < Self.maxStops }

    /// Adds a place to drive through before the destination, after any stops already set. The route is laid
    /// again at once: in the preview its routes are replaced, and while guiding it reroutes from the car.
    func addStop(_ place: NavigationPlace) {
        guard canAddStop else { return }
        stops.append(place)
        stopsChanged()
    }

    func removeStop(_ place: NavigationPlace) {
        guard let index = stops.firstIndex(where: { $0.id == place.id }) else { return }
        stops.remove(at: index)
        stopsChanged()
    }

    private func stopsChanged() {
        guard let destination else { return }
        if isNavigating {
            guard let fix = position, isFresh(fix) else { return }
            rerouteGate.requested(at: Date())
            requestRoute(to: destination, from: fix.coordinate, reroute: true)
        } else {
            loadRoutePreview(to: destination)
        }
    }

    /// Drops the stops the car has driven through on the selected route.
    private func passStops(on route: DrivingRoute, progress: Double) {
        while !stops.isEmpty, route.stopEnds.count >= stops.count {
            let end = route.stopEnds[route.stopEnds.count - stops.count]
            guard progress >= end - Self.stopPassMeters else { break }
            stops.removeFirst()
        }
    }

    /// Reads the lanes for the next maneuver once per maneuver while it is near, and again if the road data
    /// arrives later. Lanes go as soon as the maneuver is passed or guidance stops matching.
    private func updateLanes(on route: DrivingRoute, maneuver: NavigationManeuver, distance: Double?) {
        guard let distance, distance <= LaneGuidance.showMeters else {
            if nextLanes != nil { nextLanes = nil }
            laneKey = nil
            return
        }
        let key = "\(route.id)-\(Int(maneuver.meters))"
        if laneKey == key, nextLanes != nil { return }
        let anchor = route.geometry.coordinate(at: max(0, maneuver.meters - LaneGuidance.approachMeters))
        let roads = (fixture || guidanceFixture) ? NavigationFixture.laneRoads(for: route)
            : anchor.map { live.mappedRoads(near: $0) } ?? []
        let lanes = LaneGuidance.lanes(on: route, maneuver: maneuver, roads: roads)
        laneKey = key
        if nextLanes != lanes { nextLanes = lanes }
    }

    @ObservationIgnored private var laneKey: String?

    /// How close along the route counts as having reached a stop.
    static let stopPassMeters: Double = 40

    func routeAvoidanceWarning(for route: DrivingRoute) -> String? { routeAvoidance.warning(for: route) }

    private func routePreferencesChanged() {
        if isNavigating {
            // Keep the chosen route during guidance. The next off-route fix can retry an invalidated request.
            if isRerouting {
                cancelRouteRequest()
                rerouteGate.invalidated(at: Date())
            }
        } else if !hasArrived, let destination {
            loadRoutePreview(to: destination)
        }
    }

    private func loadRoutePreview(to place: NavigationPlace) {
        resetRoutePreview()
        error = nil
        if fixture {
            position = NavigationFixture.position
            routes = stops.isEmpty ? NavigationFixture.routes
                : NavigationFixture.stopRoute(from: NavigationFixture.position.coordinate, through: stops, to: place).map { [$0] } ?? []
            selectedRoute = routeAvoidance.preferredRoute(in: routes)
            rebuildAdvisories()
            updateLive()
            return
        }
        guard let position, isFresh(position), position.horizontalAccuracy <= 35 else {
            awaitingRouteOrigin = true
            error = "Waiting for a precise GPS fix to start the route."
            return
        }
        requestRoute(to: place, from: position.coordinate, reroute: false)
    }

    func selectRoute(_ route: DrivingRoute) {
        guard !isNavigating, routes.contains(where: { $0.id == route.id }) else { return }
        selectedRoute = route
        measureStretches(on: route)
        rebuildAdvisories()
        updateLive()
    }

    func startNavigation() {
        guard !isNavigating, selectedRoute != nil else { return }
        if fixture { position = NavigationFixture.position }
        guard let position, isFresh(position), position.horizontalAccuracy <= 35 else {
            error = "Waiting for a precise GPS fix before starting guidance."
            return
        }
        hasArrived = false
        arrivalNote = nil
        cancelArrivalHold()
        isPaused = false
        error = nil
        resetGuidance()
        rerouteGate.reset()
        isNavigating = true
        synchronizeLocationDemand()
        applyPosition(position)
    }

    /// Holds guidance on the current route: no steps, voice, reroutes or arrival until `resumeGuidance()`.
    func pauseGuidance() {
        guard isNavigating, !isPaused else { return }
        isPaused = true
        nextLanes = nil
        cancelRouteRequest()
        speech.stop()
        guidance.pause()
        mapAlignedPosition = nil
        lastApproach = nil
        lastTurn = nil
        synchronizeLocationDemand()
        updateLive()
        refreshActivity()
    }

    /// Picks guidance up from where it was held. A sustained departure afterwards still reroutes.
    func resumeGuidance() {
        guard isNavigating, isPaused else { return }
        isPaused = false
        error = nil
        guidance.resume()
        rerouteGate.invalidated(at: Date())
        lastApproach = nil
        lastTurn = nil
        nextInstruction = "Checking your location"
        nextManeuverSymbol = "location.magnifyingglass"
        distanceToManeuver = nil
        synchronizeLocationDemand()
        if let position, isFresh(position) { applyPosition(position) } else { updateLive(); refreshActivity() }
    }

    func endNavigation() {
        activities.end(arrived: false)
        isNavigating = false
        isPaused = false
        hasArrived = false
        cancelArrivalHold()
        cancelRouteRequest()
        resetGuidance()
        speech.stop()
        synchronizeLocationDemand()
        updateLive()
    }

    /// The driver tapped End: guidance stops, and a trip that has come to a stop is saved now.
    func endTrip() {
        endNavigation()
        drive.routeEnded()
    }

    func clearRoute() {
        guard !isNavigating else { return }
        destination = nil
        stops = []
        resetRoutePreview()
    }

    private func resetRoutePreview() {
        cancelRouteRequest()
        awaitingRouteOrigin = false
        selectedRoute = nil
        trafficTask?.cancel()
        stretchTask?.cancel()
        trafficStretches = []
        trafficDelay = nil
        clearRoads = nil
        liveTime = nil
        routes = []
        hasArrived = false
        arrivalNote = nil
        cancelArrivalHold()
        resetGuidance()
        rebuildAdvisories()
        updateLive()
    }

    func addReport(_ kind: NavigationAlert.Kind) {
        guard kind == .hazard || kind == .speedCheck else { return }
        guard let position, isFresh(position), position.horizontalAccuracy <= 22 else {
            error = "A precise GPS fix is needed to save a road report."
            return
        }
        live.addReport(kind, at: position, route: selectedRoute, progress: guiding && guidance.isOnRoute ? guidance.progress : nil)
        updateLive()
    }

    /// Guidance is running and not held.
    private var guiding: Bool { isNavigating && !isPaused }

    /// The route for trip recording: present from start to arrival or end, held or not.
    private var guidedRoute: GuidedRoute? {
        guard isNavigating, let coordinate = destinationCoordinate else { return nil }
        return GuidedRoute(name: destination?.mapItem.name, latitude: coordinate.latitude, longitude: coordinate.longitude)
    }

    private func synchronizeLocationDemand() {
        drive.setNavigationDemand(preview: mapVisible, active: guiding, route: guidedRoute)
        if !guiding && (!mapVisible || !foreground) {
            live.suspend()
            speech.stop()
            if !fixture {
                position = nil
                stillness.reset()
                stationaryFix = nil
            }
        } else { updateLive() }
    }

    /// The fix the map's readouts show, while it is fresh. When `StationaryGate` holds the car, as for a
    /// still phone whose fixes scatter and whose reported speed wanders through a few miles per hour, the
    /// speed is 0 and there is no course. The map draws the car from the same gate, so the needle, the
    /// digits and the car agree. Guidance, recording and export keep the fix as received.
    func displayPosition(at date: Date) -> NavigationPosition? {
        if fixture { return NavigationFixture.position }
        guard let position, (-5...14).contains(date.timeIntervalSince(position.timestamp)) else { return nil }
        return position.timestamp == stationaryFix ? Self.atRest(position) : position
    }

    /// `position` as the readouts show a held car: the same place, time and accuracy, at rest.
    nonisolated static func atRest(_ position: NavigationPosition) -> NavigationPosition {
        NavigationPosition(coordinate: position.coordinate, speedMPS: 0, heading: nil,
                           horizontalAccuracy: position.horizontalAccuracy, timestamp: position.timestamp,
                           routeProgress: position.routeProgress)
    }

    private func isFresh(_ position: NavigationPosition) -> Bool {
        fixture || (-5...14).contains(Date().timeIntervalSince(position.timestamp))
    }

    private func refreshMapReception() {
        guard !fixture else { return }
        guard mapVisible, foreground else { mapFreshSince = nil; return }
        let cutoff = Date().addingTimeInterval(-3)
        mapFreshSince = cutoff
        guard let latest = drive.latestPoint, latest.timestamp >= cutoff,
              position.map({ latest.timestamp > $0.timestamp }) ?? true else { return }
        receive(latest)
    }

    private func receive(_ point: TripPoint?) {
        guard !fixture, guiding || (mapVisible && foreground) else { return }
        guard let point else {
            position = nil
            mapAlignedPosition = nil
            stillness.reset()
            stationaryFix = nil
            live.clearPosition(advisories: routeAdvisories)
            return
        }
        let fix = NavigationPosition(point)
        guard isFresh(fix) else { return }
        applyPosition(fix)
    }

    private func applyPosition(_ fix: NavigationPosition) {
        stationaryFix = stillness.ingest(fix) ? fix.timestamp : nil
        position = fix
        if guidanceFixture, !guidanceFixtureSeeded, destination == nil, !isNavigating, fix.horizontalAccuracy <= 35 {
            seedGuidanceFixture(from: fix)
        }
        if awaitingRouteOrigin, let destination, mapVisible, foreground, fix.horizontalAccuracy <= 35 {
            awaitingRouteOrigin = false
            error = nil
            requestRoute(to: destination, from: fix.coordinate, reroute: false)
        }
        var snapshot: GuidanceProgress.Snapshot?
        if guiding, let route = selectedRoute {
            snapshot = updateGuidance(on: route, with: fix)
        }
        let road = updateLive()
        if let snapshot, guiding, let route = selectedRoute {
            let aligned = RouteMapAlignment.position(fix, snapshot: snapshot, on: route, independentlyMatchedRoad: road)
            mapAlignedPosition = aligned.map { stationaryFix == nil ? $0 : heldOnRoute($0) }
            if aligned == nil { heldAlignment = nil }
        } else {
            mapAlignedPosition = nil
            heldAlignment = nil
        }
        refreshActivity()
    }

    /// Mirrors guidance into the Live Activity. While the route data has a gap (before the first match, held,
    /// rerouting) the figures already shown stay, so only the final arrival state shows 0 left.
    private func refreshActivity() {
        guard isNavigating, let route = selectedRoute else { return }
        let shown = activities.lastState
        let meters = distanceRemaining ?? shown?.metersRemaining ?? route.distance
        let arrival = estimatedArrival ?? shown?.arrival ?? Date().addingTimeInterval(route.expectedTravelTime)
        let state = NavigationActivityAttributes.ContentState(
            arrival: arrival, metersRemaining: max(1, meters), maneuverMeters: isPaused ? nil : distanceToManeuver,
            instruction: isPaused ? "Guidance paused" : nextInstruction ?? "Follow the route",
            symbol: isPaused ? "pause.circle" : nextManeuverSymbol ?? "arrow.up")
        activities.show(destination: destination?.title ?? "Destination", state: state)
    }

    /// While the gate holds the car, the route pose stays where the hold began, so scatter cannot slide
    /// the car along the line while the readouts show 0. Guidance progress itself is not changed.
    private func heldOnRoute(_ aligned: NavigationPosition) -> NavigationPosition {
        let start: NavigationPosition
        if let heldAlignment, heldAlignment.revision == stillness.revision {
            start = heldAlignment.position
        } else {
            start = aligned
            heldAlignment = (stillness.revision, aligned)
        }
        return NavigationPosition(coordinate: start.coordinate, speedMPS: 0, heading: start.heading,
                                  horizontalAccuracy: aligned.horizontalAccuracy, timestamp: aligned.timestamp,
                                  routeProgress: start.routeProgress)
    }

    private func updateGuidance(on route: DrivingRoute, with fix: NavigationPosition) -> GuidanceProgress.Snapshot? {
        switch guidance.process(fix, on: route) {
        case .waiting:
            if !guidance.isOnRoute {
                nextInstruction = "Checking your location"
                nextManeuverSymbol = "location.magnifyingglass"
                distanceToManeuver = nil
            }
        case .reroute:
            nextLanes = nil
            nextInstruction = "Recalculating route"
            nextManeuverSymbol = "arrow.triangle.2.circlepath"
            distanceToManeuver = nil
            if let destination, !fixture, !isRerouting, rerouteGate.permitsRequest(at: Date()) {
                #if DEBUG
                let evidenceSeconds = guidance.departureStartedAt.map { max(0, fix.timestamp.timeIntervalSince($0)) } ?? 0
                print("REROUTE_REQUEST_PROBE evidenceSeconds=\(evidenceSeconds)")
                #endif
                rerouteGate.requested(at: Date())
                requestRoute(to: destination, from: fix.coordinate, reroute: true)
            }
        case .arrivedNearby:
            arrive(on: route)
        case let .matched(snapshot):
            rerouteGate.matched(generation: route.id, confident: snapshot.confident, at: Date())
            let remaining = max(0, route.geometry.length - snapshot.progress)
            let remainingFraction = remaining / max(1, route.geometry.length)
            routeProgress = snapshot.progress
            passStops(on: route, progress: snapshot.progress)
            nextInstruction = snapshot.next.instruction
            nextManeuverSymbol = snapshot.next.symbol
            distanceToManeuver = snapshot.distanceToNext
            updateLanes(on: route, maneuver: snapshot.next, distance: snapshot.distanceToNext)
            distanceRemaining = route.distance * remainingFraction
            let seconds = liveSeconds(on: route, remaining: remaining) ?? route.expectedTravelTime * remainingFraction
            timeRemaining = seconds
            estimatedArrival = Date().addingTimeInterval(seconds)
            updateTrafficDelay(on: route, seconds: seconds, remainingFraction: remainingFraction)
            refreshLiveTime(on: route, from: fix.coordinate, remaining: remaining)
            if snapshot.arrived {
                arrive(on: route)
                return nil
            }
            speakGuidance(snapshot, speed: fix.speedMPS)
            return snapshot
        }
        return nil
    }

    /// Confirms arrival at the drivable point, and says where the selected place lies from it. The arrived
    /// state shows for `arrivalHoldSeconds`, then `finishArrivalIfDue()` ends it on its own.
    /// Internal so unit tests can arrive without simulated GPS.
    func arrive(on route: DrivingRoute) {
        let note = Self.describeArrival(on: route, destination: destinationCoordinate, name: destination?.title)
        let arrivedAt = now()
        drive.routeArrived()
        activities.end(arrived: true, at: arrivedAt, dismissAfter: arrivalHold)
        endNavigation()
        hasArrived = true
        arrivalNote = note?.text
        if !fixture && voiceMode == .guidance {
            speech.speak(note.map { "You have arrived. \($0.spoken)" } ?? "You have arrived.")
        }
        scheduleArrivalEnd(at: arrivedAt.addingTimeInterval(arrivalHold))
    }

    /// Ends a due arrival: the route and the destination clear and the map returns to browsing. Trip recording
    /// is not touched; its trip already ended at arrival. The arrival line is left to finish speaking.
    func finishArrivalIfDue() {
        guard let due = arrivalEndsAt, hasArrived, !isNavigating, now() >= due else { return }
        let finished = now()
        clearRoute()
        error = nil
        arrivalAutoEndedAt = finished
    }

    private func scheduleArrivalEnd(at due: Date) {
        arrivalTask?.cancel()
        arrivalEndsAt = due
        let delay = max(0, due.timeIntervalSince(now()))
        arrivalTask = Task { [weak self] in
            var wait = delay
            while true {
                try? await Task.sleep(for: .seconds(wait))
                guard !Task.isCancelled, let self, self.arrivalEndsAt == due else { return }
                // The sleep can wake a moment before the wall clock reaches `due`.
                wait = due.timeIntervalSince(self.now())
                if wait <= 0 { self.finishArrivalIfDue(); return }
            }
        }
    }

    private func cancelArrivalHold() {
        arrivalTask?.cancel()
        arrivalTask = nil
        arrivalEndsAt = nil
    }

    nonisolated static func describeArrival(on route: DrivingRoute, destination: CLLocationCoordinate2D?,
                            name: String?) -> (text: String, spoken: String)? {
        guard let destination, let arrival = route.arrivalCoordinate else { return nil }
        let meters = NavigationLine.distance(arrival, destination)
        guard meters >= separatedArrival, let bearing = NavigationLine.heading(from: arrival, to: destination) else { return nil }
        let place = name ?? "Your destination"
        let feet = Int((meters / 0.3048 / 10).rounded()) * 10
        let distance = meters < 300 ? "\(feet) ft" : "\((meters / 1609.344).formatted(.number.precision(.fractionLength(1)))) mi"
        let spokenDistance = meters < 300 ? "\(feet) feet" : "\((meters / 1609.344).formatted(.number.precision(.fractionLength(1)))) miles"
        let side: String
        if let final = route.geometry.heading(at: max(0, route.geometry.length - 1)) {
            let turn = NavigationLine.normalized(bearing - final + 180) - 180
            switch turn {
            case -35...35: side = "ahead"
            case 35...145: side = "to your right"
            case -145 ... -35: side = "to your left"
            default: side = "behind you"
            }
        } else {
            side = "away"
        }
        return ("\(place) is \(distance) \(side)", "\(place) is about \(spokenDistance) \(side).")
    }

    private func speakGuidance(_ snapshot: GuidanceProgress.Snapshot, speed: Double) {
        guard !fixture, !isPaused, voiceMode == .guidance else { return }
        let immediate = min(135, max(27, speed * 4.5))
        let early = min(520, max(125, speed * 15))
        let meters = snapshot.next.meters
        if snapshot.distanceToNext <= immediate, lastTurn != meters {
            if speech.speak(snapshot.next.instruction) { lastTurn = meters; lastApproach = meters }
        } else if snapshot.distanceToNext <= early, lastApproach != meters {
            let distance = spokenDistance(snapshot.distanceToNext)
            if speech.speak("In \(distance), \(snapshot.next.instruction)") { lastApproach = meters }
        }
    }

    private func spokenDistance(_ meters: Double) -> String {
        if meters >= 260 { return "\((meters / 1609.344).formatted(.number.precision(.fractionLength(1)))) miles" }
        return "\(max(50, Int((meters / 15.24).rounded()) * 50)) feet"
    }

    @discardableResult
    private func updateLive() -> RoadMatch? {
        var advisories = routeAdvisories
        if guiding, let route = selectedRoute, guidance.isOnRoute {
            for maneuver in route.maneuvers where maneuver.meters >= guidance.progress && maneuver.meters - guidance.progress <= 850 {
                guard let notice = maneuver.notice, !notice.isEmpty, !advisories.contains(where: { $0.title == notice }) else { continue }
                if stepAdvisories[notice] == nil {
                    stepAdvisories[notice] = NavigationAlert(kind: .advisory, title: notice, detail: "Along your route",
                        coordinate: route.geometry.coordinate(at: maneuver.meters), source: "Apple Maps")
                }
                if let alert = stepAdvisories[notice] { advisories.append(alert) }
            }
        }
        let active = isNavigating || (mapVisible && foreground)
        let fresh = position.flatMap { isFresh($0) ? $0 : nil }
        return live.update(position: active ? fresh : nil, route: guiding ? selectedRoute : nil,
                           progress: guiding && guidance.isOnRoute ? guidance.progress : nil, advisories: advisories)
    }

    private func rebuildAdvisories() {
        stepAdvisories = [:]
        routeAdvisories = (selectedRoute?.notices ?? []).prefix(10).map {
            NavigationAlert(kind: .advisory, title: $0, detail: "Apple Maps route notice", coordinate: nil, source: "Apple Maps")
        }
    }

    // MARK: Traffic

    /// The same trip with clear roads: Apple's time for it at 3 AM. The gap to the time Apple gives now is the
    /// traffic delay. A night route much longer or shorter than this one is a different road, so nothing is shown.
    private func measureClearRoads(for route: DrivingRoute, from coordinate: CLLocationCoordinate2D, to place: NavigationPlace) {
        trafficTask?.cancel()
        clearRoads = nil
        liveTime = nil
        liveTimeAskedAt = Date()
        trafficDelay = Self.delay(now: route.expectedTravelTime, clear: nil)
        guard !fixture else { return }
        let request = MKDirections.Request()
        request.source = MKMapItem(placemark: MKPlacemark(coordinate: coordinate))
        request.destination = place.mapItem
        request.transportType = .automobile
        request.departureDate = Calendar.current.nextDate(after: Date(), matching: DateComponents(hour: 3), matchingPolicy: .nextTime)
        let id = route.id
        trafficTask = Task { [weak self] in
            guard let response = try? await MKDirections(request: request).calculateETA(), !Task.isCancelled,
                  let self, self.selectedRoute?.id == id,
                  abs(response.distance - route.distance) <= route.distance * 0.15 else { return }
            self.clearRoads = (id, response.expectedTravelTime, response.distance)
            if self.timeRemaining == nil { self.trafficDelay = Self.delay(now: route.expectedTravelTime, clear: response.expectedTravelTime) }
        }
    }

    /// Traffic on the selected route, once the map shows where it is: its time now against clear roads.
    func trafficDelay(for route: DrivingRoute) -> TimeInterval? {
        guard let clearRoads, clearRoads.routeID == route.id, route.id == selectedRoute?.id,
              trafficStretches.contains(where: { $0.routeID == route.id }) else { return nil }
        return Self.delay(now: route.expectedTravelTime, clear: clearRoads.seconds)
    }

    /// Splits the route into stretches of a few kilometers and asks Apple how long each takes now and at
    /// 3 AM. A stretch that takes a quarter longer than clear roads is slow, more than 60% longer is heavy.
    /// Apple may drive a stretch another way: one whose length differs by more than a fifth is left out.
    private func measureStretches(on route: DrivingRoute) {
        stretchTask?.cancel()
        if !trafficStretches.isEmpty { trafficStretches = [] }
        guard !fixture, stops.isEmpty else { return }
        let line = route.geometry
        let count = min(8, max(2, Int(line.length / 4_000)))
        guard line.length > 1_500 else { return }
        let night = Calendar.current.nextDate(after: Date(), matching: DateComponents(hour: 3), matchingPolicy: .nextTime) ?? Date()
        let id = route.id
        stretchTask = Task { [weak self] in
            var found: [TrafficStretch] = []
            for index in 0..<count {
                let start = line.length * Double(index) / Double(count)
                let end = line.length * Double(index + 1) / Double(count)
                guard let from = line.coordinate(at: start), let to = line.coordinate(at: end) else { continue }
                async let now = Self.travel(from: from, to: to, at: Date())
                async let clear = Self.travel(from: from, to: to, at: night)
                let (current, free) = await (now, clear)
                guard !Task.isCancelled, let self, self.selectedRoute?.id == id else { return }
                guard let current, let free, free.seconds > 20,
                      abs(current.meters - (end - start)) <= (end - start) * 0.2,
                      let level = TrafficStretch.level(now: current.seconds, clear: free.seconds) else { continue }
                found.append(TrafficStretch(routeID: id, start: start, end: end, heavy: level))
                self.trafficStretches = found
            }
        }
    }

    private nonisolated static func travel(from: CLLocationCoordinate2D, to: CLLocationCoordinate2D,
                                           at date: Date) async -> (seconds: TimeInterval, meters: Double)? {
        let request = MKDirections.Request()
        request.source = MKMapItem(placemark: MKPlacemark(coordinate: from))
        request.destination = MKMapItem(placemark: MKPlacemark(coordinate: to))
        request.transportType = .automobile
        request.departureDate = date
        guard let response = try? await MKDirections(request: request).calculateETA() else { return nil }
        return (response.expectedTravelTime, response.distance)
    }

    /// Whole minutes of delay, or nil under a minute.
    static func delay(now: TimeInterval, clear: TimeInterval?) -> TimeInterval? {
        guard let clear, now.isFinite, clear.isFinite, clear > 0 else { return nil }
        let delay = now - clear
        return delay >= 60 ? (delay / 60).rounded() * 60 : nil
    }

    private func updateTrafficDelay(on route: DrivingRoute, seconds: TimeInterval, remainingFraction: Double) {
        // Shown only while a slow stretch lies ahead on the map, so the bar never claims traffic it cannot show.
        let ahead = routeProgress ?? 0
        guard let clearRoads, clearRoads.routeID == route.id,
              trafficStretches.contains(where: { $0.routeID == route.id && $0.end > ahead }) else {
            if trafficDelay != nil { trafficDelay = nil }
            return
        }
        let delay = Self.delay(now: seconds, clear: clearRoads.seconds * remainingFraction)
        if delay != trafficDelay { trafficDelay = delay }
    }

    /// Apple's live time from where the car is, scaled down as the car covers the road it was asked for.
    private func liveSeconds(on route: DrivingRoute, remaining: Double) -> TimeInterval? {
        guard let liveTime, liveTime.routeID == route.id, liveTime.remaining > 0 else { return nil }
        return liveTime.seconds * min(1, remaining / liveTime.remaining)
    }

    /// Every two minutes while guiding, Apple's current time to the destination, so the arrival follows traffic.
    private func refreshLiveTime(on route: DrivingRoute, from coordinate: CLLocationCoordinate2D, remaining: Double) {
        guard !fixture, let destination, stops.isEmpty, remaining > 500,
              Date().timeIntervalSince(liveTimeAskedAt ?? .distantPast) >= 120 else { return }
        liveTimeAskedAt = Date()
        let request = MKDirections.Request()
        request.source = MKMapItem(placemark: MKPlacemark(coordinate: coordinate))
        request.destination = destination.mapItem
        request.transportType = .automobile
        request.departureDate = Date()
        let id = route.id
        Task { [weak self] in
            guard let response = try? await MKDirections(request: request).calculateETA(),
                  let self, self.selectedRoute?.id == id,
                  abs(response.distance - remaining) <= remaining * 0.15 else { return }
            self.liveTime = (id, response.expectedTravelTime, remaining)
        }
    }

    private func resetGuidance() {
        guidance = GuidanceProgress()
        mapAlignedPosition = nil
        nextInstruction = nil
        nextManeuverSymbol = nil
        distanceToManeuver = nil
        distanceRemaining = nil
        timeRemaining = nil
        estimatedArrival = nil
        routeProgress = nil
        lastApproach = nil
        lastTurn = nil
        nextLanes = nil
        laneKey = nil
    }

    private func cancelRouteRequest() {
        routeToken = UUID()
        directions?.cancel()
        routeTask?.cancel()
        directions = nil
        routeTask = nil
        isRouting = false
        isRerouting = false
    }

    private func seedGuidanceFixture(from fix: NavigationPosition) {
        guidanceFixtureSeeded = true
        destination = NavigationFixture.guidancePlace(from: fix.coordinate)
        let route = NavigationFixture.guidanceRoute(from: fix.coordinate)
        fixtureControls = NavigationFixture.guidanceControls(from: fix.coordinate)
        routes = [route]
        selectedRoute = route
        rebuildAdvisories()
    }

    private func requestRoute(to place: NavigationPlace, from coordinate: CLLocationCoordinate2D, reroute: Bool) {
        cancelRouteRequest()
        if guidanceFixture {
            // The synthetic route is rebuilt locally, with no Apple Maps request.
            let route = reroute
                ? NavigationFixture.directRoute(from: coordinate, to: selectedRoute?.arrivalCoordinate ?? place.mapItem.placemark.coordinate)
                : NavigationFixture.guidanceRoute(from: coordinate)
            if !reroute { fixtureControls = NavigationFixture.guidanceControls(from: coordinate) }
            routes = [route]
            selectedRoute = route
            if reroute { rerouteGate.replaced(with: route.id) }
            resetGuidance()
            rebuildAdvisories()
            if reroute, let fix = position, isFresh(fix) { applyPosition(fix) } else { updateLive() }
            return
        }
        isRouting = !reroute
        isRerouting = reroute
        let token = routeToken
        let avoidance = routeAvoidance
        if !stops.isEmpty {
            requestStopRoute(to: place, from: coordinate, reroute: reroute, token: token, avoidance: avoidance)
            return
        }
        let request = MKDirections.Request()
        request.source = MKMapItem(placemark: MKPlacemark(coordinate: coordinate))
        request.destination = place.mapItem
        request.transportType = .automobile
        avoidance.configure(request, reroute: reroute)
        request.departureDate = Date()
        let directions = MKDirections(request: request)
        #if DEBUG
        let requestedAt = Date()
        #endif
        self.directions = directions
        routeTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.routeToken == token {
                    self.isRouting = false
                    self.isRerouting = false
                    self.directions = nil
                    self.routeTask = nil
                }
            }
            do {
                let response = try await directions.calculate()
                guard !Task.isCancelled, self.routeToken == token else { return }
                #if DEBUG
                if reroute { print("REROUTE_RESPONSE_PROBE outcome=response seconds=\(max(0, Date().timeIntervalSince(requestedAt)))") }
                #endif
                let candidates = response.routes.prefix(avoidance.isRequested ? response.routes.count : 3)
                let available = candidates.map(DrivingRoute.init).filter { $0.geometry.length > 0 }
                guard let best = avoidance.preferredRoute(in: available) else {
                    self.error = reroute ? "A new route is unavailable. Guidance will retry." : "Apple Maps found no driving route to this destination."
                    return
                }
                self.error = nil
                let preview = available.prefix(3)
                self.routes = preview.contains { $0.id == best.id } ? Array(preview) : Array(preview.prefix(2)) + [best]
                self.selectedRoute = best
                self.measureClearRoads(for: best, from: coordinate, to: place)
                self.measureStretches(on: best)
                if reroute { self.rerouteGate.replaced(with: best.id) }
                self.resetGuidance()
                self.rebuildAdvisories()
                if reroute, self.guiding, let fix = self.position, self.isFresh(fix) { self.applyPosition(fix) }
                else { self.updateLive() }
            } catch {
                guard !Task.isCancelled, self.routeToken == token else { return }
                #if DEBUG
                if reroute { print("REROUTE_RESPONSE_PROBE outcome=error seconds=\(max(0, Date().timeIntervalSince(requestedAt)))") }
                #endif
                self.error = reroute ? "Could not reroute. Guidance will retry when Apple Maps is available." : "Could not load directions from Apple Maps. Check your connection and retry."
                if reroute { self.rerouteGate.invalidated(at: Date()) }
            }
        }
        if reroute {
            // A reroute that hangs on a weak connection is dropped after a few seconds, so the next
            // off-route fix can ask again instead of waiting on a request that may never answer.
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(Self.rerouteTimeout))
                guard let self, self.routeToken == token, self.isRerouting else { return }
                self.cancelRouteRequest()
                self.rerouteGate.invalidated(at: Date())
            }
        }
    }

    /// A route through the stops: one Apple Maps request per leg, all at once, joined in order into one route.
    private func requestStopRoute(to place: NavigationPlace, from coordinate: CLLocationCoordinate2D, reroute: Bool,
                                  token: UUID, avoidance: RouteAvoidance) {
        let stops = self.stops
        let points = [MKMapItem(placemark: MKPlacemark(coordinate: coordinate))] + stops.map(\.mapItem) + [place.mapItem]
        routeTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.routeToken == token {
                    self.isRouting = false
                    self.isRerouting = false
                    self.routeTask = nil
                }
            }
            do {
                let legs = try await withThrowingTaskGroup(of: (Int, DrivingRoute.Leg?).self) { group in
                    for index in 0..<(points.count - 1) {
                        let request = MKDirections.Request()
                        request.source = points[index]
                        request.destination = points[index + 1]
                        request.transportType = .automobile
                        avoidance.configure(request, reroute: true)
                        request.departureDate = Date()
                        group.addTask {
                            let response = try await MKDirections(request: request).calculate()
                            let options = response.routes.map(DrivingRoute.init)
                            let best = avoidance.preferredRoute(in: options)
                            let choice = best.flatMap { pick in options.firstIndex { $0.id == pick.id } }
                            return (index, choice.map { DrivingRoute.Leg(response.routes[$0]) })
                        }
                    }
                    var found = [DrivingRoute.Leg?](repeating: nil, count: points.count - 1)
                    for try await (index, leg) in group { found[index] = leg }
                    return found
                }
                guard !Task.isCancelled, self.routeToken == token else { return }
                guard let route = DrivingRoute.joined(legs.compactMap { $0 }, stopTitles: stops.map(\.title)),
                      legs.allSatisfy({ $0 != nil }) else {
                    self.error = reroute ? "A new route is unavailable. Guidance will retry." : "Apple Maps found no driving route through these stops."
                    if reroute { self.rerouteGate.invalidated(at: Date()) }
                    return
                }
                self.error = nil
                self.routes = [route]
                self.selectedRoute = route
                if reroute { self.rerouteGate.replaced(with: route.id) }
                self.resetGuidance()
                self.rebuildAdvisories()
                if reroute, self.guiding, let fix = self.position, self.isFresh(fix) { self.applyPosition(fix) }
                else { self.updateLive() }
            } catch {
                guard !Task.isCancelled, self.routeToken == token else { return }
                self.error = reroute ? "Could not reroute. Guidance will retry when Apple Maps is available." : "Could not load directions from Apple Maps. Check your connection and retry."
                if reroute { self.rerouteGate.invalidated(at: Date()) }
            }
        }
        if reroute {
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(Self.rerouteTimeout * 1.5))
                guard let self, self.routeToken == token, self.isRerouting else { return }
                self.cancelRouteRequest()
                self.rerouteGate.invalidated(at: Date())
            }
        }
    }

    /// Seconds a reroute request may take before it is dropped and retried.
    static let rerouteTimeout: Double = 6
}


/// A slow stretch of a route, in meters along it.
struct TrafficStretch: Equatable, Sendable {
    let routeID: UUID
    let start: Double
    let end: Double
    /// Heavy traffic is drawn red, slow traffic amber.
    let heavy: Bool

    /// Nil for a stretch moving near clear road speed; true when it takes 60% longer or more.
    static func level(now: TimeInterval, clear: TimeInterval) -> Bool? {
        guard clear > 0, now.isFinite else { return nil }
        let ratio = now / clear
        guard ratio >= 1.25, now - clear >= 20 else { return nil }
        return ratio >= 1.6
    }
}
