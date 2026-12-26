import CoreLocation
import Foundation
import MapKit
import Observation

@MainActor @Observable
final class DriveNavigation {
    static let avoidHighwaysKey = "navigation.avoidHighways"
    static let avoidTollsKey = "navigation.avoidTolls"

    private(set) var position: NavigationPosition?
    /// Destination search, owned by `NavigationSearch`. Route selection stays here through `route(to:)`.
    let destinationSearch: NavigationSearch
    var results: [NavigationPlace] { destinationSearch.results }
    var isSearching: Bool { destinationSearch.isSearching }
    private(set) var routes: [DrivingRoute] = []
    /// Drive time of the fastest route left out by Avoid tolls or Avoid highways, and which one it broke,
    /// so the panel can say "A faster route is available with tolls."
    private(set) var fasterAvoided: (seconds: TimeInterval, tolls: Bool)?
    /// Toll prices and toll points for the toll routes on screen, by route id, from HERE with the driver's key.
    private(set) var routeTolls: [UUID: RouteTolls] = [:]
    @ObservationIgnored private var tollsAsked: Set<UUID> = []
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
    /// Where the driver is paused, and what they are likely doing there once Apple names the spot.
    private(set) var pausePlace: TripPause?
    /// The driver's own way around heavy traffic ahead, offered for a short while during guidance.
    private(set) var detourOffer: DetourOffer?
    @ObservationIgnored private var detourAskedAt: Date?
    @ObservationIgnored private var detourTask: Task<Void, Never>?
    /// The arrival now against the first estimate, in whole minutes: negative is early. Nil under two minutes.
    private(set) var planDifference: TimeInterval?
    /// The last arrival: early or late against the first estimate, and why. Saved with the trip too.
    private(set) var lastReport: TripRouteReport?
    @ObservationIgnored private var timeline: TripTimeline?
    @ObservationIgnored private var pauseLookupAt: Date?
    @ObservationIgnored private var pausedStillSince: Date?
    @ObservationIgnored private var stretchesAskedAt: Date?
    @ObservationIgnored private var stretchesRefreshing = false
    @ObservationIgnored private let placeSearch: MapKitPlaceSearch
    /// When the arrived state last finished on its own, so the screen can return its camera and drawer to normal.
    private(set) var arrivalAutoEndedAt: Date?

    var voiceMode: NavigationVoiceMode {
        didSet {
            if oldValue != voiceMode { speech.stop() }
            if !fixture { defaults.set(voiceMode.rawValue, forKey: "navigation.voiceMode") }
        }
    }

    /// Rereads the preferences iCloud sync can change: voice, and the route avoidances.
    func reloadSyncedPreferences() {
        guard !fixture else { return }
        let voice = NavigationVoiceMode(rawValue: defaults.string(forKey: "navigation.voiceMode") ?? "") ?? .guidance
        if voice != voiceMode { voiceMode = voice }
        avoidHighways = defaults.bool(forKey: Self.avoidHighwaysKey)
        avoidTolls = defaults.bool(forKey: Self.avoidTollsKey)
        live.reloadSyncedPreferences()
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
        guard let position else { return isNavigating && !isPaused ? nil : roughPosition }
        if isNavigating && !isPaused {
            // Navigation keeps GPS running in the background, so a fresh fix stays valid across a return.
            guard isFresh(position) else { return nil }
            if !isRerouting, let mapAlignedPosition, mapAlignedPosition.timestamp == position.timestamp { return mapAlignedPosition }
            return position
        }
        // Browsing stops GPS while away. Only a fix received since the return is current.
        guard let mapFreshSince, position.timestamp >= mapFreshSince else { return roughPosition }
        return position
    }

    /// Until a precise fix arrives, the map shows where the phone roughly is: its last known place at once,
    /// then GPS's first coarse fixes. Display only: guidance, reports and recording never use it.
    private var roughPosition: NavigationPosition?

    private func setRough(_ location: CLLocation, now: Date = Date()) {
        guard Geo.valid(latitude: location.coordinate.latitude, longitude: location.coordinate.longitude),
              location.horizontalAccuracy >= 0, location.horizontalAccuracy <= 3_000 else { return }
        if let roughPosition, roughPosition.horizontalAccuracy < location.horizontalAccuracy,
           now.timeIntervalSince(roughPosition.timestamp) < 10 { return }
        roughPosition = NavigationPosition(coordinate: location.coordinate, speedMPS: 0, heading: nil,
                                           horizontalAccuracy: location.horizontalAccuracy,
                                           timestamp: min(now, max(location.timestamp, now.addingTimeInterval(-1))))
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
        placeSearch = MapKitPlaceSearch()
        destinationSearch = NavigationSearch(fixture: fixture)
        voiceMode = fixture ? .guidance : NavigationVoiceMode(rawValue: defaults.string(forKey: "navigation.voiceMode") ?? "") ?? .guidance
        avoidHighways = !fixture && defaults.bool(forKey: Self.avoidHighwaysKey)
        avoidTolls = !fixture && defaults.bool(forKey: Self.avoidTollsKey)
        if fixture { position = NavigationFixture.position }
        drive.navigationFix = { [weak self] point in self?.receive(point) }
        drive.roughFix = { [weak self] location in
            guard let self, self.mapVisible, self.foreground, !self.fixture else { return }
            if self.awaitingRouteOrigin, let destination = self.destination, location.horizontalAccuracy >= 0,
               location.horizontalAccuracy <= 100, abs(location.timestamp.timeIntervalSinceNow) <= 30 {
                self.awaitingRouteOrigin = false
                self.error = nil
                self.requestRoute(to: destination, from: location.coordinate, reroute: false)
            }
            if let position = self.position, let since = self.mapFreshSince, position.timestamp >= since { return }
            self.setRough(location)
        }
        live.speak = { [weak self] text in
            guard let self, !self.fixture, !self.isPaused, self.voiceMode != .mute,
                  self.isNavigating || (self.mapVisible && self.foreground) else { return false }
            return self.speech.speak(text)
        }
    }

    /// Told when a spoken line starts and when it is over.
    func onSpeaking(_ action: @escaping (Bool) -> Void) { speech.onSpeaking = action }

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

    /// The fresh fix, else the rough place the map shows, so search is local from the first moment.
    private var searchOrigin: CLLocationCoordinate2D? {
        position.flatMap { isFresh($0) ? $0.coordinate : nil } ?? (fixture ? nil : roughPosition?.coordinate)
    }

    /// Where a search for a stop is centred: the fresh fix, as for the destination search.
    var searchCoordinate: CLLocationCoordinate2D? { searchOrigin }

    /// A search of its own for picking a stop, so the destination search stays as it was.
    func makeStopSearch() -> NavigationSearch { NavigationSearch(fixture: fixture) }
    /// Test runs search along the route without the network.
    var searchesFixture: Bool { fixture }

    func clearSearch() { destinationSearch.clear() }

    func route(to place: NavigationPlace) {
        guard !isNavigating else { return }
        clearSearch()
        destination = place
        stops = []
        loadRoutePreview(to: place)
        findParking(for: place)
    }

    // MARK: Parking

    /// The destination's own parking lot, when one was found. Routes end at its entrance instead of the curb.
    private(set) var parking: ParkingSpot?
    /// The driver can choose the door over the lot.
    private(set) var parksInLot = true
    @ObservationIgnored private var parkingTask: Task<Void, Never>?

    private func findParking(for place: NavigationPlace) {
        parkingTask?.cancel()
        parking = nil
        guard !fixture else { return }
        parkingTask = Task { [weak self] in
            let spot = await ParkingFinder.find(for: place)
            guard let self, !Task.isCancelled, self.destination?.id == place.id, let spot else { return }
            self.parking = spot
            // The route on screen went to the curb; lay it again into the lot.
            if self.parksInLot, self.stops.isEmpty, !self.isNavigating { self.loadRoutePreview(to: place) }
        }
    }

    func setParksInLot(_ value: Bool) {
        guard parksInLot != value else { return }
        parksInLot = value
        guard let destination else { return }
        if isNavigating, let fix = position { requestRoute(to: destination, from: fix.coordinate, reroute: true) }
        else { loadRoutePreview(to: destination) }
    }

    /// Where a route to the place should end: the lot's entrance when parking is on, else the place.
    private func routeTarget(for place: NavigationPlace) -> MKMapItem {
        guard parksInLot, stops.isEmpty, place.id == destination?.id, let parking else { return place.mapItem }
        let item = MKMapItem(placemark: MKPlacemark(coordinate: parking.entrance))
        item.name = parking.name
        return item
    }

    /// The last step into the lot, in words a driver can follow.
    private func parkingArrival(for place: NavigationPlace) -> String? {
        guard parksInLot, stops.isEmpty, place.id == destination?.id, let parking else { return nil }
        return parking.belongsToPlace || parking.name == "Parking"
            ? "Turn into the parking for \(place.title)"
            : "Turn into \(parking.name) for \(place.title)"
    }

    /// The most stops one route takes.
    static let maxStops = 3

    var canAddStop: Bool { destination != nil && !hasArrived && stops.count < Self.maxStops }

    /// Adds a place to the route. Before the destination it goes after any stops already set; after the
    /// destination it becomes the new end, and the old destination becomes the last stop on the way. The route
    /// is laid again at once: in the preview its routes are replaced, and while guiding it reroutes from the car.
    func addStop(_ place: NavigationPlace, afterDestination: Bool = false) {
        guard canAddStop else { return }
        if afterDestination, let current = destination {
            stops.append(current)
            destination = place
            parking = nil
        } else {
            stops.append(place)
        }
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
            routes = routeAvoidance.allowed(routes)
            selectedRoute = routeAvoidance.preferredRoute(in: routes)
            rebuildAdvisories()
            updateLive()
            return
        }
        if let position, isFresh(position), position.horizontalAccuracy <= 35 {
            requestRoute(to: place, from: position.coordinate, reroute: false)
            return
        }
        // Routes show at once from where the phone was a moment ago. Apple's route from a spot within a block
        // is the same road, and guidance itself still waits for a precise fix to start.
        if let known = drive.lastKnownLocation, known.horizontalAccuracy >= 0, known.horizontalAccuracy <= 150,
           Date().timeIntervalSince(known.timestamp) <= 120 {
            requestRoute(to: place, from: known.coordinate, reroute: false)
            return
        }
        awaitingRouteOrigin = true
        error = "Waiting for a precise GPS fix to start the route."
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
        let started = now()
        timeline = TripTimeline(startedAt: started,
                                firstArrival: started.addingTimeInterval(selectedRoute?.expectedTravelTime ?? 0))
        lastReport = nil
        pausePlace = nil
        planDifference = nil
        stretchesAskedAt = started
        isNavigating = true
        synchronizeLocationDemand()
        applyPosition(position)
        fetchHERELimits(from: position.coordinate)
    }

    @ObservationIgnored private var hereAskedAt = Date.distantPast

    /// With the driver's HERE key, one routing request brings the legal limits along the whole drive. They are
    /// stored on the phone, so the readout uses them now and on later drives over the same roads. A reroute
    /// asks again at most every five minutes, to stay well inside the free plan.
    private func fetchHERELimits(from origin: CLLocationCoordinate2D, force: Bool = true) {
        guard !fixture, let key = HEREKey.read(), let end = selectedRoute?.arrivalCoordinate ?? destinationCoordinate else { return }
        let now = Date()
        guard force || now.timeIntervalSince(hereAskedAt) >= 300 else { return }
        hereAskedAt = now
        Task { [weak self] in
            let segments = await HERESpeedLimits.fetch(from: origin, to: end, key: key)
            guard !segments.isEmpty else { return }
            HERELimitCache.shared.store(segments)
            _ = self?.updateLive()
        }
    }

    /// Holds guidance on the current route: no steps, voice, reroutes or arrival until `resumeGuidance()`.
    func pauseGuidance() {
        guard isNavigating, !isPaused else { return }
        isPaused = true
        if let position { openPause(at: position.coordinate, since: now(), tapped: true) }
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
        closePauses(at: now())
        pausePlace = nil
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
        defer { WatchLink.shared.send(.idle) }
        isNavigating = false
        isPaused = false
        timeline = nil
        pausePlace = nil
        planDifference = nil
        pausedStillSince = nil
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
        parkingTask?.cancel()
        parking = nil
        stops = []
        resetRoutePreview()
    }

    private func resetRoutePreview() {
        cancelRouteRequest()
        fasterAvoided = nil
        routeTolls = [:]
        tollsAsked = []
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
        lastReport = nil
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
        // The last known place shows the map where the phone is at once; GPS refines it within seconds.
        if position.map({ $0.timestamp < cutoff }) ?? true, let known = drive.lastKnownLocation,
           Date().timeIntervalSince(known.timestamp) < 86_400 {
            roughPosition = nil
            setRough(known)
        }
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
        trackTimeline(fix)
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
        WatchLink.shared.send(WatchLink.state(for: self))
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
            let apple = liveSeconds(on: route, remaining: remaining) ?? route.expectedTravelTime * remainingFraction
            // The driver's own pace against Apple's plan nudges the time left, within 12% either way.
            let seconds = apple * (timeline?.pace ?? 1)
            timeRemaining = seconds
            estimatedArrival = Date().addingTimeInterval(seconds)
            if let timeline, let arrival = estimatedArrival {
                let gap = arrival.timeIntervalSince(timeline.firstArrival)
                // Early or late means nothing until some of the trip has been driven: right after Start the
                // gap is only Apple's live estimate moving, not the driver's pace.
                let judged = Self.paceIsKnown(elapsed: now().timeIntervalSince(timeline.startedAt),
                                              driven: snapshot.progress, length: route.geometry.length)
                let shown: TimeInterval? = judged && abs(gap) >= 120 ? (gap / 60).rounded() * 60 : nil
                if shown != planDifference { planDifference = shown }
            }
            updateTrafficDelay(on: route, seconds: apple, remainingFraction: remainingFraction)
            refreshLiveTime(on: route, from: fix.coordinate, remaining: remaining)
            refreshStretches(on: route, from: snapshot.progress)
            considerDetour(on: route, from: fix.coordinate, progress: snapshot.progress, remaining: remaining)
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
        let report = timeline?.report(arrivedAt: arrivedAt)
        drive.routeArrived(report: report)
        activities.end(arrived: true, at: arrivedAt, dismissAfter: arrivalHold)
        defer { WatchLink.shared.send(WatchLink.state(for: self)) }
        endNavigation()
        hasArrived = true
        arrivalNote = note?.text
        lastReport = report
        if !fixture && voiceMode == .guidance {
            // The arrival says how the trip went against the first estimate, once, in a few words.
            let summary = report.map { " \($0.spokenHeadline.prefix(1).uppercased())\($0.spokenHeadline.dropFirst())." } ?? ""
            speech.speak((note.map { "You have arrived. \($0.spoken)" } ?? "You have arrived.") + summary)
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
        WatchLink.shared.send(.idle)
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
                guard let notice = maneuver.notice, !notice.isEmpty, routeAvoidance.keeps(notice: notice),
                      !advisories.contains(where: { $0.title == notice }) else { continue }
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
        routeAdvisories = (selectedRoute?.notices ?? []).filter(routeAvoidance.keeps(notice:)).prefix(10).map {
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
        stretchesRefreshing = false
        stretchesAskedAt = Date()
        if !trafficStretches.isEmpty { trafficStretches = [] }
        guard !fixture else { return }
        let line = route.geometry
        let count = min(8, max(2, Int(line.length / 4_000)))
        guard line.length > 1_500 else { return }
        let night = Calendar.current.nextDate(after: Date(), matching: DateComponents(hour: 3), matchingPolicy: .nextTime) ?? Date()
        let id = route.id
        stretchTask = Task { [weak self] in
            var found: [TrafficStretch] = []
            var measured = 0
            var clearTotal: TimeInterval = 0
            for index in 0..<count {
                let start = line.length * Double(index) / Double(count)
                let end = line.length * Double(index + 1) / Double(count)
                guard let from = line.coordinate(at: start), let to = line.coordinate(at: end) else { continue }
                async let now = Self.travel(from: from, to: to, at: Date())
                async let clear = Self.travel(from: from, to: to, at: night)
                let (current, free) = await (now, clear)
                guard !Task.isCancelled, let self, self.selectedRoute?.id == id else { return }
                guard let current, let free, free.seconds > 20,
                      abs(current.meters - (end - start)) <= (end - start) * 0.2 else { continue }
                measured += 1
                clearTotal += free.seconds
                guard let level = TrafficStretch.level(now: current.seconds, clear: free.seconds) else { continue }
                found.append(TrafficStretch(routeID: id, start: start, end: end, heavy: level))
                self.trafficStretches = found
            }
            // Apple's 3 AM time for the whole trip can take another road and be dropped; then clear roads come
            // from this route's own stretches, so the traffic figure still shows.
            guard let self, !Task.isCancelled, self.selectedRoute?.id == id, measured == count, clearTotal > 0,
                  self.clearRoads?.routeID != id else { return }
            self.clearRoads = (id, clearTotal, route.distance)
            if self.timeRemaining == nil { self.trafficDelay = Self.delay(now: route.expectedTravelTime, clear: clearTotal) }
        }
    }

    /// Every two minutes while guiding, the road ahead is measured again and its traffic colors replaced in one
    /// step, so a jam that clears leaves the line and a new one appears, without the line flickering.
    private func refreshStretches(on route: DrivingRoute, from progress: Double) {
        guard !fixture, !stretchesRefreshing, guiding,
              Date().timeIntervalSince(stretchesAskedAt ?? .distantPast) >= Self.stretchRefreshSeconds else { return }
        let line = route.geometry
        let remaining = line.length - progress
        stretchesAskedAt = Date()
        guard remaining > 1_500 else {
            if trafficStretches.contains(where: { $0.end > progress }) {
                trafficStretches = trafficStretches.filter { $0.end <= progress }
            }
            return
        }
        let count = min(8, max(2, Int(remaining / 4_000)))
        let night = Calendar.current.nextDate(after: Date(), matching: DateComponents(hour: 3), matchingPolicy: .nextTime) ?? Date()
        let id = route.id
        stretchesRefreshing = true
        stretchTask = Task { [weak self] in
            var found: [TrafficStretch] = []
            var measured = 0
            var total: TimeInterval = 0
            var clearTotal: TimeInterval = 0
            for index in 0..<count {
                let start = progress + remaining * Double(index) / Double(count)
                let end = progress + remaining * Double(index + 1) / Double(count)
                guard let from = line.coordinate(at: start), let to = line.coordinate(at: end) else { continue }
                async let now = Self.travel(from: from, to: to, at: Date())
                async let clear = Self.travel(from: from, to: to, at: night)
                let (current, free) = await (now, clear)
                guard !Task.isCancelled, let self, self.selectedRoute?.id == id else { return }
                guard let current, let free, free.seconds > 20,
                      abs(current.meters - (end - start)) <= (end - start) * 0.2 else { continue }
                measured += 1
                total += current.seconds
                clearTotal += free.seconds
                if let level = TrafficStretch.level(now: current.seconds, clear: free.seconds) {
                    found.append(TrafficStretch(routeID: id, start: start, end: end, heavy: level))
                }
            }
            guard let self else { return }
            self.stretchesRefreshing = false
            // Nothing measured (offline) keeps the colors already shown rather than claiming clear roads.
            guard !Task.isCancelled, self.selectedRoute?.id == id, measured > 0 else { return }
            if found != self.trafficStretches { self.trafficStretches = found }
            // Every stretch ahead measured on this very road: their sum is Apple's live time for it, so the
            // arrival follows traffic even when Apple's own route from here would take another road.
            if measured == count {
                self.liveTime = (id, total, remaining)
                // The same stretches at 3 AM give clear roads on this road too, so the traffic figure in the
                // bar is measured on the route being driven, scaled to the whole route as the bar expects.
                let fraction = remaining / max(1, line.length)
                if clearTotal > 0, fraction > 0 { self.clearRoads = (id, clearTotal / fraction, route.distance) }
            }
        }
    }

    static let stretchRefreshSeconds: TimeInterval = 120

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

    /// Every minute while guiding, Apple's current time to the destination, so the arrival follows traffic.
    private func refreshLiveTime(on route: DrivingRoute, from coordinate: CLLocationCoordinate2D, remaining: Double) {
        guard !fixture, let destination, stops.isEmpty, remaining > 500,
              Date().timeIntervalSince(liveTimeAskedAt ?? .distantPast) >= 60 else { return }
        liveTimeAskedAt = Date()
        // Apple's live time is asked with the driver's avoid preferences and alternates, and only the option
        // that drives the road still ahead on this route counts. A bare ETA gives Apple's own fastest way (often
        // through a toll or another road), which was thrown away for not matching, so the time stayed frozen.
        let request = MKDirections.Request()
        request.source = MKMapItem(placemark: MKPlacemark(coordinate: coordinate))
        request.destination = destination.mapItem
        request.transportType = .automobile
        routeAvoidance.configure(request, reroute: false)
        request.requestsAlternateRoutes = true
        request.departureDate = Date()
        let id = route.id
        let previous = liveTime
        let ahead = route.geometry.coordinates(from: max(0, route.geometry.length - remaining), to: route.geometry.length)
        Task { [weak self] in
            guard let response = try? await MKDirections(request: request).calculate(),
                  let self, self.selectedRoute?.id == id,
                  let match = Self.liveMatch(response.routes.map { (NavigationLine.coordinates(of: $0.polyline), $0.distance, $0.expectedTravelTime) },
                                             ahead: ahead, remaining: remaining) else { return }
            self.liveTime = (id, match, remaining)
            if let previous, previous.routeID == id, previous.remaining > 0 {
                let expected = previous.seconds * min(1, remaining / previous.remaining)
                self.announceTrafficChange(match - expected)
            }
        }
    }

    /// Apple's current time for the option that drives the same road as what is left of the route, or nil.
    /// Each option is its coordinates, meters and seconds.
    nonisolated static func liveMatch(_ options: [([CLLocationCoordinate2D], Double, TimeInterval)],
                                      ahead: [CLLocationCoordinate2D], remaining: Double) -> TimeInterval? {
        for option in options where abs(option.1 - remaining) <= remaining * 0.15 {
            if ahead.count < 2 || UsualRoute.sameWay(option.0, ahead) { return option.2 }
        }
        return nil
    }

    /// Says so when Apple's live time ahead moves by three minutes or more: traffic cleared or built up.
    private func announceTrafficChange(_ change: TimeInterval) {
        guard !fixture, guiding, voiceMode != .mute, abs(change) >= 180 else { return }
        let minutes = Int((abs(change) / 60).rounded())
        let unit = minutes == 1 ? "minute" : "minutes"
        speech.speak(change < 0 ? "Traffic ahead has eased. About \(minutes) \(unit) saved."
                                : "Traffic is building ahead. About \(minutes) more \(unit).")
    }

    // MARK: Trip timeline

    /// Feeds each fix to the trip's timeline: where time goes against the first estimate, and long stops.
    private func trackTimeline(_ fix: NavigationPosition) {
        guard isNavigating, timeline != nil, let route = selectedRoute, fix.speedMPS >= 0 else { return }
        let progress = guiding && guidance.isOnRoute ? routeProgress : nil
        let inTraffic = progress.map { meters in
            trafficStretches.contains { $0.routeID == route.id && meters >= $0.start && meters <= $0.end }
        } ?? false
        let planSpeed = route.geometry.length / max(1, route.expectedTravelTime)
        let event = timeline?.record(at: fix.timestamp, progress: progress, speed: fix.speedMPS,
                                     planSpeed: planSpeed, inTraffic: inTraffic, paused: isPaused)
        if isPaused {
            followPause(fix)
        } else if fix.speedMPS >= 2, let index = timeline?.pauses.lastIndex(where: { !$0.tapped && $0.endedAt == nil }) {
            timeline?.pauses[index].endedAt = fix.timestamp
        }
        if case let .longStop(since) = event { openPause(at: fix.coordinate, since: since, tapped: false) }
    }

    /// Starts a stop at a place, and asks Apple what is there.
    private func openPause(at coordinate: CLLocationCoordinate2D, since: Date, tapped: Bool) {
        guard timeline != nil else { return }
        let pause = TripPause(startedAt: since, latitude: coordinate.latitude, longitude: coordinate.longitude, tapped: tapped)
        timeline?.pauses.append(pause)
        if tapped {
            pausePlace = pause
            pauseLookupAt = now()
            pausedStillSince = nil
        }
        lookUpPause(pause.id, at: coordinate)
    }

    /// Names a stop by the business there. A parking lot can lie well away from the store's own pin, so the
    /// search reaches 250 m and takes the nearest named place. A failed lookup keeps what was known.
    private func lookUpPause(_ id: UUID, at coordinate: CLLocationCoordinate2D) {
        guard !fixture else { return }
        Task { [weak self] in
            guard let self else { return }
            let items = (try? await self.placeSearch.pointsOfInterest(near: coordinate, radius: 250)) ?? []
            guard let item = PlaceNaming.choose(items, near: coordinate, radius: 250),
                  let index = self.timeline?.pauses.firstIndex(where: { $0.id == id }) else { return }
            self.timeline?.pauses[index].placeName = PlaceName.clean(item.name)
            self.timeline?.pauses[index].category = item.pointOfInterestCategory?.rawValue
            if self.pausePlace?.id == id { self.pausePlace = self.timeline?.pauses[index] }
        }
    }

    /// While paused the phone usually goes inside with the driver, so its fix gets closer to the store:
    /// the place is looked up again now and then. Driving somewhere else and staying starts a new stop.
    private func followPause(_ fix: NavigationPosition) {
        guard let index = timeline?.pauses.lastIndex(where: { $0.tapped && $0.endedAt == nil }),
              let pause = timeline?.pauses[index] else { return }
        let meters = NavigationLine.distance(pause.coordinate, fix.coordinate)
        if meters > 400 {
            guard fix.speedMPS < 1 else { pausedStillSince = nil; return }
            let since = pausedStillSince ?? fix.timestamp
            pausedStillSince = since
            if fix.timestamp.timeIntervalSince(since) >= TripTimeline.stopSeconds {
                timeline?.pauses[index].endedAt = since
                openPause(at: fix.coordinate, since: since, tapped: true)
            }
        } else if meters > 40, fix.horizontalAccuracy <= 50, fix.speedMPS < 2.5,
                  now().timeIntervalSince(pauseLookupAt ?? .distantPast) >= 60 {
            pauseLookupAt = now()
            lookUpPause(pause.id, at: fix.coordinate)
        }
    }

    private func closePauses(at time: Date) {
        guard let pauses = timeline?.pauses else { return }
        for index in pauses.indices where pauses[index].endedAt == nil { timeline?.pauses[index].endedAt = time }
        pausedStillSince = nil
    }

    private func resetGuidance() {
        detourOffer = nil
        detourTask?.cancel()
        detourTask = nil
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
        usualTask?.cancel()
        usualTask = nil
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
        // A reroute while driving keeps to the car's direction: alternates are asked for, so one that sets
        // off forward can be chosen over one that turns the car around.
        let moving = reroute ? RerouteHeading.usable(position) : nil
        let arrivalWords = parkingArrival(for: place)
        let request = MKDirections.Request()
        request.source = MKMapItem(placemark: MKPlacemark(coordinate: coordinate))
        request.destination = routeTarget(for: place)
        request.transportType = .automobile
        avoidance.configure(request, reroute: reroute)
        if moving != nil { request.requestsAlternateRoutes = true }
        request.departureDate = Date()
        let directions = MKDirections(request: request)
        #if DEBUG
        let requestedAt = Date()
        #endif
        self.directions = directions
        // With a preference set, Apple returns only routes that keep it, often just one. Asks with no
        // preference (and, avoiding tolls, with highways avoided too) find the other ways there. They go out
        // with the first ask, so the first routes show as soon as Apple answers and the rest join them.
        let extraTask: Task<[DrivingRoute], Never>? = !reroute && avoidance.isRequested
            ? Task { [weak self] in await self?.otherWays(to: place, from: coordinate, avoidance: avoidance) ?? [] }
            : nil
        routeTask = Task { [weak self] in
            guard let self else { return }
            defer {
                extraTask?.cancel()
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
                var available = response.routes.map(DrivingRoute.init).filter { $0.geometry.length > 0 }
                if let arrivalWords { available = available.map { $0.arriving(as: arrivalWords) } }
                if let moving {
                    let forward = available.filter { RerouteHeading.continuesForward($0.geometry, heading: moving.heading) }
                    if !forward.isEmpty {
                        // Apple lists the fastest first; the fastest that goes forward wins.
                        available = forward
                    } else if let ahead = await self.forwardRoute(to: place, from: coordinate, moving: moving, avoidance: avoidance) {
                        guard !Task.isCancelled, self.routeToken == token else { return }
                        available = [arrivalWords.map { ahead.arriving(as: $0) } ?? ahead]
                    }
                }
                // Only when Apple's own answer leaves nothing to show are the other ways waited for here.
                var pendingExtra = extraTask
                if let waiting = pendingExtra, avoidance.allowed(available).isEmpty {
                    pendingExtra = nil
                    var extra = await waiting.value
                    guard !Task.isCancelled, self.routeToken == token else { return }
                    if let arrivalWords { extra = extra.map { $0.arriving(as: arrivalWords) } }
                    available = RouteAvoidance.merged(available, adding: extra)
                }
                let offered = available
                available = avoidance.allowed(available)
                let hidden = offered.filter { route in !available.contains { $0.id == route.id } }
                self.fasterAvoided = hidden.min { $0.expectedTravelTime < $1.expectedTravelTime }
                    .map { (seconds: $0.expectedTravelTime, tolls: $0.hasTolls) }
                guard let best = avoidance.preferredRoute(in: available) else {
                    self.error = reroute ? "A new route is unavailable. Guidance will retry." : "Apple Maps found no driving route to this destination."
                    return
                }
                self.error = nil
                let preview = available.prefix(Self.appleRouteLimit)
                self.routes = preview.contains { $0.id == best.id } ? Array(preview) : Array(preview.prefix(2)) + [best]
                self.selectedRoute = best
                self.measureClearRoads(for: best, from: coordinate, to: place)
                self.measureStretches(on: best)
                if reroute {
                    self.rerouteGate.replaced(with: best.id)
                    self.fetchHERELimits(from: coordinate, force: false)
                }
                self.resetGuidance()
                self.rebuildAdvisories()
                if reroute, self.guiding, let fix = self.position, self.isFresh(fix) { self.applyPosition(fix) }
                else { self.updateLive() }
                if !reroute { self.offerUsualRoute(to: place, from: coordinate, token: token, avoidance: avoidance, arrivalWords: arrivalWords) }
                self.priceTolls()
                guard let pendingExtra else { return }
                // The first routes are on screen and can be started; the other ways join them when they come.
                self.isRouting = false
                self.directions = nil
                var extra = await pendingExtra.value
                guard !Task.isCancelled, self.routeToken == token, !self.isNavigating else { return }
                if let arrivalWords { extra = extra.map { $0.arriving(as: arrivalWords) } }
                self.addOtherWays(extra, offered: offered, avoidance: avoidance)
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

    /// Enough of the trip is behind the driver to call it early or late: five minutes on the way and a tenth of
    /// the route (or three miles, on a long one) driven.
    nonisolated static func paceIsKnown(elapsed: TimeInterval, driven: Double, length: Double) -> Bool {
        elapsed >= 300 && driven >= min(4_800, length * 0.1)
    }

    // MARK: Traffic detour

    /// With heavy traffic ahead, looks for the driver's own way around it: Apple's alternates plus side roads
    /// to either side of the jam, drops the detour Apple would give everyone (and any that mostly shares it),
    /// checks each on live traffic and offers the one that saves the most, only if it clearly saves time.
    private func considerDetour(on route: DrivingRoute, from coordinate: CLLocationCoordinate2D, progress: Double, remaining: Double) {
        if let offer = detourOffer, now().timeIntervalSince(offer.offeredAt) > TrafficDetour.offerSeconds { detourOffer = nil }
        guard !fixture, guiding, stops.isEmpty, detourOffer == nil, detourTask == nil, let destination,
              now().timeIntervalSince(detourAskedAt ?? .distantPast) >= TrafficDetour.checkSeconds,
              let jam = trafficStretches.first(where: { $0.routeID == route.id && $0.heavy && $0.end > progress
                  && $0.start - progress <= TrafficDetour.lookAheadMeters }),
              let currentSeconds = timeRemaining else { return }
        detourAskedAt = now()
        let line = route.geometry
        let ahead = line.coordinates(from: progress, to: line.length)
        let middleMeters = (max(jam.start, progress) + jam.end) / 2
        guard ahead.count > 1, let middle = line.coordinate(at: middleMeters),
              let heading = line.match(middle)?.heading else { return }
        let avoidance = routeAvoidance
        let target = routeTarget(for: destination)
        let id = route.id
        let origin = MKMapItem(placemark: MKPlacemark(coordinate: coordinate))
        func request(_ from: MKMapItem, _ to: MKMapItem, alternates: Bool) -> MKDirections.Request {
            let request = MKDirections.Request()
            request.source = from
            request.destination = to
            request.transportType = .automobile
            avoidance.configure(request, reroute: false)
            request.requestsAlternateRoutes = alternates
            request.departureDate = Date()
            return request
        }
        detourTask = Task { [weak self] in
            defer { if self?.selectedRoute?.id == id { self?.detourTask = nil } }
            var options: [DrivingRoute] = []
            var crowd: [CLLocationCoordinate2D]?
            if let response = try? await MKDirections(request: request(origin, target, alternates: true)).calculate() {
                let found = response.routes.map(DrivingRoute.init).filter { $0.geometry.length > 0 }
                // Apple's first choice that leaves this route is the detour every Apple Maps driver is sent on.
                if let first = found.first(where: { !UsualRoute.sameWay(NavigationLine.coordinates(of: $0.polyline), ahead) }) {
                    crowd = NavigationLine.coordinates(of: first.polyline)
                }
                options += found
            }
            for side in TrafficDetour.sidePoints(around: middle, heading: heading) {
                guard !Task.isCancelled else { return }
                let via = MKMapItem(placemark: MKPlacemark(coordinate: side))
                guard let first = try? await MKDirections(request: request(origin, via, alternates: false)).calculate().routes.first,
                      let second = try? await MKDirections(request: request(via, target, alternates: false)).calculate().routes.first,
                      let joined = DrivingRoute.joined([DrivingRoute.Leg(first), DrivingRoute.Leg(second)], stopTitles: [], through: true)
                else { continue }
                // A side point off any road can make Apple drive in and back out: such a route is not a detour.
                let direct = NavigationLine.distance(coordinate, side) + NavigationLine.distance(side, target.placemark.coordinate)
                if joined.geometry.length <= direct * 1.6 + 3_000 { options.append(joined) }
            }
            guard let self, !Task.isCancelled, self.guiding, self.selectedRoute?.id == id else { return }
            options = avoidance.tolls ? options.filter { !$0.hasTolls } : options
            options = avoidance.highways ? options.filter { !$0.hasHighways } : options
            let candidates = options.map { TrafficDetour.Candidate(coordinates: NavigationLine.coordinates(of: $0.polyline), seconds: $0.expectedTravelTime) }
            let live = self.timeRemaining ?? currentSeconds
            guard let pick = TrafficDetour.choose(currentSeconds: live, current: ahead, crowd: crowd, candidates: candidates) else { return }
            let saves = live - options[pick].expectedTravelTime
            self.detourOffer = DetourOffer(route: options[pick], saves: saves, offeredAt: self.now())
            if self.voiceMode != .mute {
                let minutes = max(1, Int((saves / 60).rounded()))
                self.speech.speak("Heavy traffic ahead. A quieter detour saves about \(minutes) minute\(minutes == 1 ? "" : "s").")
            }
        }
    }

    /// Switches guidance to the offered detour.
    func takeDetour() {
        guard isNavigating, let offer = detourOffer, let destination else { return }
        detourOffer = nil
        routes = [offer.route]
        selectedRoute = offer.route
        rerouteGate.replaced(with: offer.route.id)
        if let fix = position { measureClearRoads(for: offer.route, from: fix.coordinate, to: destination) }
        measureStretches(on: offer.route)
        resetGuidance()
        rebuildAdvisories()
        if guiding, let fix = position, isFresh(fix) { applyPosition(fix) } else { updateLive() }
    }

    func dismissDetour() {
        detourOffer = nil
    }

    /// Apple's own options shown in the preview; the driver's usual way can be one more.
    static let appleRouteLimit = 4

    /// The ways there that the driver's preferences held back, asked side by side: with no preference, and
    /// when only tolls are avoided, with highways avoided too (Apple tends to hold back a toll free way that
    /// a highway free ask brings out).
    private func otherWays(to place: NavigationPlace, from coordinate: CLLocationCoordinate2D,
                           avoidance: RouteAvoidance) async -> [DrivingRoute] {
        async let open = unrestrictedRoutes(to: place, from: coordinate)
        guard avoidance.tolls, !avoidance.highways else { return await open }
        async let quiet = unrestrictedRoutes(to: place, from: coordinate, avoiding: RouteAvoidance(highways: true, tolls: true))
        return await open + quiet
    }

    /// Adds the other ways to the routes on screen without moving the chosen one: new ways only, up to the
    /// preview's limit, and the note about a faster way that was left out.
    private func addOtherWays(_ extra: [DrivingRoute], offered: [DrivingRoute], avoidance: RouteAvoidance) {
        let all = RouteAvoidance.merged(offered, adding: extra)
        let allowed = avoidance.allowed(all)
        let hidden = all.filter { route in !allowed.contains { $0.id == route.id } }
        fasterAvoided = hidden.min { $0.expectedTravelTime < $1.expectedTravelTime }
            .map { (seconds: $0.expectedTravelTime, tolls: $0.hasTolls) }
        let shown = routes.filter { !$0.isUsual }.count
        let fresh = RouteAvoidance.merged(routes, adding: allowed).dropFirst(routes.count)
        let room = max(0, Self.appleRouteLimit - shown)
        guard room > 0, !fresh.isEmpty else { return }
        routes += fresh.prefix(room)
        priceTolls()
    }

    /// Asks HERE once for each toll route on screen what its tolls cost and where they are charged.
    /// Needs the driver's HERE key; without it the routes keep Apple's plain toll mark.
    func priceTolls() {
        guard !fixture, let key = HEREKey.read() else { return }
        for route in routes where route.hasTolls && !tollsAsked.contains(route.id) {
            tollsAsked.insert(route.id)
            let id = route.id, line = route.geometry
            Task { [weak self] in
                guard let tolls = await HERETolls.fetch(for: line, key: key), let self,
                      self.routes.contains(where: { $0.id == id }) || self.selectedRoute?.id == id else { return }
                self.routeTolls[id] = tolls
            }
        }
    }

    /// Every driving route Apple offers to `place` under `avoiding`, by default with no preference at all.
    private func unrestrictedRoutes(to place: NavigationPlace, from coordinate: CLLocationCoordinate2D,
                                    avoiding: RouteAvoidance = RouteAvoidance(highways: false, tolls: false)) async -> [DrivingRoute] {
        let request = MKDirections.Request()
        request.source = MKMapItem(placemark: MKPlacemark(coordinate: coordinate))
        request.destination = routeTarget(for: place)
        request.transportType = .automobile
        avoiding.configure(request, reroute: false)
        request.requestsAlternateRoutes = true
        request.departureDate = Date()
        guard let response = try? await MKDirections(request: request).calculate() else { return [] }
        return response.routes.map(DrivingRoute.init).filter { $0.geometry.length > 0 }
    }

    /// Saved drives from near `origin` to near `destination`, newest first. Set by the app from the trip store.
    @ObservationIgnored var usualTrips: ((_ origin: CLLocationCoordinate2D, _ destination: CLLocationCoordinate2D) async -> [[CLLocationCoordinate2D]])?
    @ObservationIgnored private var usualTask: Task<Void, Never>?

    /// Adds the way the driver usually goes here, learned from their trips, to the route options as
    /// "Your route". When one of Apple's options already drives that way, that option is marked instead.
    /// It honors the same avoid preferences: a usual way with tolls is not offered while tolls are avoided.
    private func offerUsualRoute(to place: NavigationPlace, from origin: CLLocationCoordinate2D, token: UUID,
                                 avoidance: RouteAvoidance, arrivalWords: String?) {
        usualTask?.cancel()
        guard let usualTrips else { return }
        let destination = place.mapItem.placemark.coordinate
        usualTask = Task { [weak self] in
            let paths = await usualTrips(origin, destination)
            guard let self, !Task.isCancelled, self.routeToken == token, !self.isNavigating,
                  let usual = UsualRoute.usualPath(among: paths) else { return }
            if let index = self.routes.firstIndex(where: { UsualRoute.sameWay(NavigationLine.coordinates(of: $0.polyline), usual) }) {
                self.markUsual(at: index)
                return
            }
            let points = [MKMapItem(placemark: MKPlacemark(coordinate: origin))]
                + UsualRoute.viaPoints(on: usual).map { MKMapItem(placemark: MKPlacemark(coordinate: $0)) }
                + [self.routeTarget(for: place)]
            var legs: [DrivingRoute.Leg] = []
            for index in 0..<(points.count - 1) {
                let request = MKDirections.Request()
                request.source = points[index]
                request.destination = points[index + 1]
                request.transportType = .automobile
                avoidance.configure(request, reroute: true)
                request.requestsAlternateRoutes = false
                request.departureDate = Date()
                guard let response = try? await MKDirections(request: request).calculate(), let leg = response.routes.first,
                      !Task.isCancelled, self.routeToken == token else { return }
                legs.append(DrivingRoute.Leg(leg))
            }
            guard var route = DrivingRoute.joined(legs, stopTitles: [], through: true),
                  !(avoidance.tolls && route.hasTolls), !(avoidance.highways && route.hasHighways),
                  UsualRoute.follows(NavigationLine.coordinates(of: route.polyline), usual: usual),
                  !self.isNavigating, self.routeToken == token else { return }
            // A usual way that has become far slower than the best option today is not worth offering.
            if let fastest = self.routes.map(\.expectedTravelTime).min(), route.expectedTravelTime > fastest * 1.6 + 600 { return }
            if let arrivalWords { route = route.arriving(as: arrivalWords) }
            route.isUsual = true
            self.routes.append(route)
            self.priceTolls()
        }
    }

    private func markUsual(at index: Int) {
        guard routes.indices.contains(index) else { return }
        routes[index].isUsual = true
        if selectedRoute?.id == routes[index].id { selectedRoute = routes[index] }
    }

    /// A reroute asked from a point a few seconds ahead on the car's heading, for when every route from the
    /// car's own spot starts with a U-turn. Nil when that fails too.
    private func forwardRoute(to place: NavigationPlace, from coordinate: CLLocationCoordinate2D,
                              moving: (heading: Double, speed: Double), avoidance: RouteAvoidance) async -> DrivingRoute? {
        let request = MKDirections.Request()
        let ahead = RerouteHeading.pointAhead(of: coordinate, heading: moving.heading, speed: moving.speed)
        request.source = MKMapItem(placemark: MKPlacemark(coordinate: ahead))
        request.destination = routeTarget(for: place)
        request.transportType = .automobile
        avoidance.configure(request, reroute: true)
        request.requestsAlternateRoutes = true
        request.departureDate = Date()
        guard let response = try? await MKDirections(request: request).calculate() else { return nil }
        let routes = response.routes.map(DrivingRoute.init).filter { $0.geometry.length > 0 }
        return avoidance.preferredRoute(in: routes.filter { RerouteHeading.continuesForward($0.geometry, heading: moving.heading) })
            ?? avoidance.preferredRoute(in: routes)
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
                self.measureStretches(on: route)
                self.priceTolls()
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
