import CoreLocation
import Foundation
import Observation

@MainActor @Observable
final class NavigationLiveData {
    private(set) var speedLimit: PostedSpeedLimit?
    private(set) var alerts: [NavigationAlert] = []
    private(set) var roadControls: [NavigationRoadControl] = []
    private(set) var dataStatus = "Waiting for a precise GPS fix."
    private(set) var isSpeedLimitLookupEnabled: Bool
    private(set) var isLiveAlertsEnabled: Bool
    private(set) var isAlternateRoadServerEnabled: Bool
    /// The nearest alert ahead with its distance, for the on-route banner.
    private(set) var nextRoadAlert: RoadAlertAhead?
    /// Developer-only: a Mapbox token is stored on this iPhone for traffic incidents.
    private(set) var isMapboxTokenSet = false
    /// Why traffic incidents are not shown, or nil when they are working.
    private(set) var trafficStatus: String?
    /// Developer options in Settings, off by default. The Mapbox token field lives there.
    private(set) var isDeveloperOptionsEnabled: Bool

    @ObservationIgnored var speak: ((String) -> Bool)?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let session: URLSession
    @ObservationIgnored private let alternateRoadSession: URLSession
    @ObservationIgnored private let fixture: Bool
    @ObservationIgnored private var reports: [LocalNavigationReport]
    @ObservationIgnored private var roadCache = NavigationRoadCache()
    @ObservationIgnored private var controlContinuity = NavigationRoadControlContinuity()
    @ObservationIgnored private var weather: WeatherSample?
    @ObservationIgnored private var workZones: [String: WorkZoneSample] = [:]
    @ObservationIgnored private var zoneRequests: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var zoneRetry: [String: Date] = [:]
    @ObservationIgnored private var failedZones: Set<String> = []
    @ObservationIgnored private var roadRequest: Task<Void, Never>?
    @ObservationIgnored private var inventoryRequest: Task<Void, Never>?
    @ObservationIgnored private var weatherRequest: Task<Void, Never>?
    @ObservationIgnored private var nextRoadRequest = Date.distantPast
    @ObservationIgnored private var nextInventoryRequest = Date.distantPast
    @ObservationIgnored private var inventoryUnavailable = false
    @ObservationIgnored private var inventoryGeneration = UUID()
    @ObservationIgnored private var nextWeatherRequest = Date.distantPast
    @ObservationIgnored private var roadUnavailable = false
    @ObservationIgnored private var weatherUnavailable = false
    @ObservationIgnored private var stateGeneration = UUID()
    @ObservationIgnored private var roadGeneration = UUID()
    @ObservationIgnored private var alertGeneration = UUID()
    @ObservationIgnored private var lastContext: Context?
    @ObservationIgnored private var lastEvaluation = Date.distantPast
    @ObservationIgnored private var lastSpoken = Date.distantPast
    @ObservationIgnored private var spoken: [String: Date] = [:]
    @ObservationIgnored private let tokenStore: MapboxTokenStore
    @ObservationIgnored private var incidentProvider: IncidentProvider?
    @ObservationIgnored private var providerGeneration = UUID()
    @ObservationIgnored private var routeCameras: [Int64: PostedRoadData.Camera] = [:]
    @ObservationIgnored private var cameraRouteKey: String?
    @ObservationIgnored private var cameraRequest: Task<Void, Never>?
    @ObservationIgnored private var nextCameraRequest = Date.distantPast
    @ObservationIgnored private var camerasProjectedFor: UUID?
    @ObservationIgnored private var projectedCameras: [RouteAlertPoint] = []
    @ObservationIgnored private var projectedIncidents: [RouteAlertPoint] = []
    @ObservationIgnored private var incidentsRoute: UUID?
    @ObservationIgnored private var incidentsFetched = Date.distantPast
    @ObservationIgnored private var incidentIDs: [String: UUID] = [:]
    @ObservationIgnored private var trafficRequest: Task<Void, Never>?
    @ObservationIgnored private var nextTrafficRequest = Date.distantPast
    @ObservationIgnored private var trafficFailure: IncidentProviderFailure?
    @ObservationIgnored private let roadAlertFixture: Bool

    private struct Context {
        let position: NavigationPosition
        let route: DrivingRoute?
        let progress: Double?
        let advisories: [NavigationAlert]
    }

    private typealias RoadTile = NavigationRoadCache.Tile

    private struct WeatherSample {
        let coordinate: CLLocationCoordinate2D
        let alerts: [OperationalAlert]
        let fetched: Date
    }

    private struct WorkZoneSample {
        let alerts: [OperationalAlert]
        let fetched: Date
    }

    private struct Candidate {
        let key: String
        let item: NavigationAlert
        let distance: Double?
        var voiceAllowed = true
    }

    private static let reportKey = "navigation.personalReports.v1"
    static let developerOptionsKey = "developer.options.v1"
    /// Route-wide alerts reach this far ahead; at most `farAlertLimit` of them beyond the near horizon.
    static let routeAlertReach = 40_000.0
    static let farAlertLimit = 6
    static let pollInterval: TimeInterval = 60

    /// The fixture's crash, ahead of the fixture car, for rendered banner checks.
    static let fixtureRoadAlert = NavigationAlert(id: UUID(uuidString: "6A1B3C9E-0D52-4E1F-9B7A-2C4D5E6F7A81")!, kind: .hazard,
        title: "Crash", detail: "Right lane blocked", coordinate: .init(latitude: 41.8835, longitude: -87.6244), source: "Mapbox")

    private static func flag(_ key: String, in defaults: UserDefaults, default value: Bool) -> Bool {
        defaults.object(forKey: key) == nil ? value : defaults.bool(forKey: key)
    }

    init(defaults: UserDefaults, fixture: Bool, tokenStore: MapboxTokenStore? = nil) {
        self.defaults = defaults
        self.fixture = fixture
        self.tokenStore = tokenStore ?? (fixture ? MemoryMapboxTokenStore() as MapboxTokenStore : KeychainMapboxTokenStore())
        roadAlertFixture = fixture && ProcessInfo.processInfo.arguments.contains("-RedlineRoadAlertFixture")
        isDeveloperOptionsEnabled = !fixture && defaults.bool(forKey: Self.developerOptionsKey)
        // bool(forKey:) also reads "YES"/"NO" launch arguments, which arrive as strings, not Bool.
        isSpeedLimitLookupEnabled = fixture || Self.flag("navigation.postedLimits", in: defaults, default: true)
        isLiveAlertsEnabled = fixture || Self.flag("navigation.liveAlerts", in: defaults, default: true)
        isAlternateRoadServerEnabled = NavigationRoadProvider.isAlternateEnabled(in: defaults)
        if !fixture, let data = defaults.data(forKey: Self.reportKey),
           let entries = try? JSONDecoder().decode([LocalNavigationReport].self, from: data) {
            reports = entries.filter { $0.expires > Date() }
        } else { reports = [] }

        let config = URLSessionConfiguration.ephemeral
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.3.0"
        config.httpAdditionalHeaders = ["User-Agent": "Redline/\(version) (iPhone navigation)"]
        config.timeoutIntervalForResource = 25
        config.httpMaximumConnectionsPerHost = 2
        session = URLSession(configuration: config)
        let alternateConfig = URLSessionConfiguration.ephemeral
        alternateConfig.httpAdditionalHeaders = config.httpAdditionalHeaders
        alternateConfig.timeoutIntervalForResource = NavigationRoadProvider.alternateResourceTimeout
        alternateConfig.httpMaximumConnectionsPerHost = 2
        alternateRoadSession = URLSession(configuration: alternateConfig)
        incidentProvider = self.tokenStore.read().flatMap(MapboxToken.normalized).map { MapboxIncidentProvider(token: $0) as IncidentProvider }
        isMapboxTokenSet = incidentProvider != nil
        updateTrafficStatus()
    }

    /// Rereads the road data switches iCloud sync can change.
    func reloadSyncedPreferences() {
        guard !fixture else { return }
        setSpeedLimitLookupEnabled(Self.flag("navigation.postedLimits", in: defaults, default: true))
        setLiveAlertsEnabled(Self.flag("navigation.liveAlerts", in: defaults, default: true))
        setAlternateRoadServerEnabled(NavigationRoadProvider.isAlternateEnabled(in: defaults))
    }

    func setDeveloperOptionsEnabled(_ enabled: Bool) {
        guard enabled != isDeveloperOptionsEnabled else { return }
        isDeveloperOptionsEnabled = enabled
        if !fixture { defaults.set(enabled, forKey: Self.developerOptionsKey) }
        updateTrafficStatus()
    }

    /// Developer-only. An empty value removes the token.
    func setMapboxToken(_ raw: String) -> MapboxToken.Update {
        guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return clearMapboxToken() }
        guard let token = MapboxToken.normalized(raw) else { return .rejected(MapboxToken.rejection(for: raw)) }
        guard tokenStore.save(token) else { return .notSaved }
        setIncidentProvider(MapboxIncidentProvider(token: token))
        return .saved
    }

    @discardableResult
    func clearMapboxToken() -> MapboxToken.Update {
        _ = tokenStore.save(nil)
        setIncidentProvider(nil)
        return .removed
    }

    private func setIncidentProvider(_ provider: IncidentProvider?) {
        incidentProvider = provider
        isMapboxTokenSet = provider != nil
        cancelTraffic()
        trafficFailure = nil
        projectedIncidents = []
        incidentsRoute = nil
        incidentIDs = [:]
        updateTrafficStatus()
        refresh()
    }

    private func updateTrafficStatus() {
        let status: String?
        if incidentProvider == nil {
            // The token field is developer-only, so only a developer is told to add one.
            status = isDeveloperOptionsEnabled
                ? "Add a Mapbox token in Settings to see crashes, closures and road work on your route." : nil
        } else {
            switch trafficFailure {
            case .unauthorized?: status = "Mapbox did not accept the token. Check it in Settings."
            case .noRoute?: status = "Mapbox could not match this route, so traffic incidents are not shown."
            case .rateLimited?: status = "Mapbox is limiting requests. Traffic incidents will retry shortly."
            case .unavailable?: status = "Traffic incidents are temporarily unavailable."
            case nil: status = nil
            }
        }
        if trafficStatus != status { trafficStatus = status }
    }

    deinit {
        session.invalidateAndCancel()
        alternateRoadSession.invalidateAndCancel()
    }

    func setAlternateRoadServerEnabled(_ enabled: Bool) {
        guard enabled != isAlternateRoadServerEnabled else { return }
        isAlternateRoadServerEnabled = enabled
        if !fixture { defaults.set(enabled, forKey: NavigationRoadProvider.preferenceKey) }
        cancelRoadLookup()
        roadCache.removeBase()
        roadUnavailable = false
        roadControls = []
        speedLimit = nil
        controlContinuity.reset()
        refresh()
    }

    func setSpeedLimitLookupEnabled(_ enabled: Bool) {
        guard enabled != isSpeedLimitLookupEnabled else { return }
        isSpeedLimitLookupEnabled = enabled
        if !fixture { defaults.set(enabled, forKey: "navigation.postedLimits") }
        if !enabled {
            speedLimit = nil
            cancelInventoryLookup()
        }
        if !enabled && !isLiveAlertsEnabled { discardRoadData() }
        refresh()
    }

    func setLiveAlertsEnabled(_ enabled: Bool) {
        guard enabled != isLiveAlertsEnabled else { return }
        isLiveAlertsEnabled = enabled
        if !fixture { defaults.set(enabled, forKey: "navigation.liveAlerts") }
        if !enabled {
            cancelAlerts()
            routeCameras = [:]
            cameraRouteKey = nil
            camerasProjectedFor = nil
            projectedCameras = []
            nextCameraRequest = .distantPast
            weather = nil
            workZones = [:]
            failedZones = []
            zoneRetry = [:]
            nextWeatherRequest = .distantPast
        }
        if !enabled && !isSpeedLimitLookupEnabled { discardRoadData() }
        refresh()
    }

    private func discardRoadData() {
        cancelRoadLookup()
        cancelInventoryLookup()
        roadCache.removeAll()
    }

    private func cancelRoadLookup() {
        roadGeneration = UUID()
        roadRequest?.cancel()
        roadRequest = nil
        nextRoadRequest = .distantPast
    }

    private func cancelInventoryLookup() {
        inventoryGeneration = UUID()
        inventoryRequest?.cancel()
        inventoryRequest = nil
        nextInventoryRequest = .distantPast
        inventoryUnavailable = false
    }

    func suspend() {
        stateGeneration = UUID()
        roadRequest?.cancel()
        roadRequest = nil
        cancelInventoryLookup()
        cancelAlerts()
        clearPosition(advisories: [])
    }

    private func cancelAlerts() {
        alertGeneration = UUID()
        weatherRequest?.cancel()
        weatherRequest = nil
        zoneRequests.values.forEach { $0.cancel() }
        zoneRequests = [:]
        if cameraRequest != nil {
            // The route's cameras were never fetched: ask again on the next evaluation.
            cameraRouteKey = nil
            nextCameraRequest = .distantPast
        }
        cameraRequest?.cancel()
        cameraRequest = nil
        cancelTraffic()
        projectedIncidents = []
        incidentsRoute = nil
    }

    private func cancelTraffic() {
        providerGeneration = UUID()
        trafficRequest?.cancel()
        trafficRequest = nil
        nextTrafficRequest = .distantPast
    }

    func clearPosition(advisories: [NavigationAlert]) {
        lastContext = nil
        speedLimit = nil
        alerts = advisories
        nextRoadAlert = nil
        roadControls = []
        controlContinuity.reset()
        dataStatus = "Waiting for a precise GPS fix."
    }

    @discardableResult
    func update(position: NavigationPosition?, route: DrivingRoute?, progress: Double?, advisories: [NavigationAlert]) -> RoadMatch? {
        guard let position else { clearPosition(advisories: advisories); return nil }
        let oldAdvisories = lastContext?.advisories.map(\.id) ?? []
        let context = Context(position: position, route: route, progress: progress, advisories: advisories)
        lastContext = context
        return evaluate(context, force: oldAdvisories != advisories.map(\.id))
    }

    private func refresh() {
        if let lastContext { evaluate(lastContext, force: true) }
    }

    func addReport(_ kind: NavigationAlert.Kind, at position: NavigationPosition, route: DrivingRoute?, progress: Double?) {
        let tile = tile(near: position.coordinate, now: Date())
        let onRoad = tile?.data.match(position.coordinate, accuracy: position.horizontalAccuracy, heading: position.heading)
        let planned: NavigationLine.Match?
        if let route, let progress {
            planned = route.geometry.match(position.coordinate, meters: max(0, progress - 50)...min(progress + 50, route.geometry.length),
                                           heading: position.heading)
        } else { planned = nil }
        let snap = planned.flatMap { $0.offsetFromLine <= 22 ? $0 : nil }
        let marker = LocalNavigationReport(kind: kind, position: position, heading: onRoad?.heading ?? snap?.heading ?? position.heading,
                                          roadID: onRoad?.id, snap: onRoad?.coordinate ?? snap?.coordinate)
        let now = Date()
        reports.removeAll { ($0.kind == kind && NavigationLine.distance($0.coordinate, marker.coordinate) < 35 && $0.heading == marker.heading) || $0.expires <= now }
        reports = Array((reports + [marker]).suffix(50))
        if !fixture, let encoded = try? JSONEncoder().encode(reports) { defaults.set(encoded, forKey: Self.reportKey) }
        // A report authored at the current position is already known to the driver.
        spoken[marker.id.uuidString] = now
        refresh()
    }

    /// The mapped OpenStreetMap roads already loaded around a point, for lane guidance. No request is made.
    func mappedRoads(near coordinate: CLLocationCoordinate2D) -> [PostedRoadData.Road] {
        roadCache.base(near: coordinate, now: Date())?.data.roads ?? []
    }

    private func tile(near coordinate: CLLocationCoordinate2D, now: Date) -> RoadTile? {
        roadCache.tile(near: coordinate, now: now, includeInventory: isSpeedLimitLookupEnabled)
    }

    @discardableResult
    private func evaluate(_ context: Context, force: Bool) -> RoadMatch? {
        let now = Date()
        let position = context.position
        if fixture {
            speedLimit = isSpeedLimitLookupEnabled ? PostedSpeedLimit(mph: 30, source: "OpenStreetMap") : nil
            let own = reports.filter { $0.expires > now }.map(\.alert)
            let road = roadAlertFixture ? [Self.fixtureRoadAlert] : []
            let items = context.advisories + own + road
            if alerts.map(\.id) != items.map(\.id) { alerts = items }
            let ahead = roadAlertFixture ? RoadAlertAhead(alert: Self.fixtureRoadAlert, meters: 420) : nil
            if nextRoadAlert?.alert.id != ahead?.alert.id { nextRoadAlert = ahead }
            dataStatus = "Navigation preview."
            return nil
        }
        guard now.timeIntervalSince(position.timestamp) < 16 else { clearPosition(advisories: context.advisories); return nil }
        let cached = tile(near: position.coordinate, now: now)
        let needsRoadData = isSpeedLimitLookupEnabled || isLiveAlertsEnabled
        let match = needsRoadData ? cached?.data.match(position.coordinate, accuracy: position.horizontalAccuracy, heading: position.heading) : nil
        let controlContext = controlContinuity.update(position, road: match, now: now)
        let controls = isLiveAlertsEnabled ? NavigationRoadControl.visible(cached?.data.controls ?? [], position: position,
                            route: context.route, progress: context.progress, context: controlContext) : []
        if controls.map(\.id) != roadControls.map(\.id) { roadControls = controls }
        // The driver's HERE limits, stored from earlier requests, win over OpenStreetMap where they cover the road.
        let hereLimit = isSpeedLimitLookupEnabled
            ? HERELimitCache.shared.limit(at: position.coordinate, heading: position.heading).map { PostedSpeedLimit(mph: $0, source: "HERE") }
            : nil
        let visibleLimit = isSpeedLimitLookupEnabled ? (hereLimit ?? match?.limit) : nil
        if speedLimit != visibleLimit { speedLimit = visibleLimit }
        let base = roadCache.base(near: position.coordinate, now: now)
        if needsRoadData, position.horizontalAccuracy <= 24, base == nil, now >= nextRoadRequest, roadRequest == nil {
            lookupRoads(position.coordinate, now: now)
        }
        if isSpeedLimitLookupEnabled, (0...7).contains(position.horizontalAccuracy), position.heading != nil,
           speedLimit == nil, PostedRoadData.floridaMayCover(position.coordinate),
           base == nil || base?.data.hasPotentialInventorySupplement == true,
           roadCache.inventory(near: position.coordinate, now: now) == nil,
           now >= nextInventoryRequest, inventoryRequest == nil {
            lookupInventory(position.coordinate, now: now)
        }
        let nearFeeds = isLiveAlertsEnabled ? WorkZoneFeed.nearby(position.coordinate) : []
        if isLiveAlertsEnabled {
            lookupWeather(position.coordinate, now: now)
            for feed in nearFeeds { lookupWorkZones(feed, now: now) }
            if let route = context.route, let progress = context.progress {
                prepareRouteAlerts(route)
                lookupRouteCameras(route, now: now)
                lookupTraffic(route, progress: progress, now: now)
            }
        }

        var status: String
        if roadRequest != nil || inventoryRequest != nil || weatherRequest != nil || !zoneRequests.isEmpty { status = "Checking available road data."
        } else if !isSpeedLimitLookupEnabled && !isLiveAlertsEnabled { status = "Optional road-data lookups are off."
        } else if needsRoadData && roadUnavailable && cached == nil { status = "Posted road data is temporarily unavailable."
        } else if isLiveAlertsEnabled && WeatherAdvisorySource.mayCover(position.coordinate) && weatherUnavailable { status = "Weather alerts are temporarily unavailable."
        } else if nearFeeds.contains(where: { failedZones.contains($0.name) }) { status = "A local work-zone feed is temporarily unavailable."
        } else if isSpeedLimitLookupEnabled && speedLimit == nil && inventoryUnavailable && PostedRoadData.floridaMayCover(position.coordinate) {
            status = "Florida DOT inventory is temporarily unavailable. No posted limit is verified."
        } else if isSpeedLimitLookupEnabled && speedLimit == nil { status = "A posted speed limit could not be verified for this road."
        } else if speedLimit?.isInventoryReference == true { status = "Florida DOT inventory reference. Follow current road signs."
        } else { status = "Alerts depend on source coverage and freshness." }
        if dataStatus != status { dataStatus = status }

        guard force || now.timeIntervalSince(lastEvaluation) >= 2.5 else { return match }
        lastEvaluation = now
        var candidates = candidates(for: context, tile: cached, currentRoad: match, feeds: nearFeeds, now: now)
        candidates.sort { ($0.distance ?? -1) < ($1.distance ?? -1) }
        let visible = Array(candidates.prefix(14).map(\.item))
        if visible.map(\.id) != alerts.map(\.id) { alerts = visible }
        let ahead = candidates.first { $0.distance != nil }.map { RoadAlertAhead(alert: $0.item, meters: $0.distance ?? 0) }
        if nextRoadAlert?.alert.id != ahead?.alert.id || abs((nextRoadAlert?.meters ?? 0) - (ahead?.meters ?? 0)) >= 5 {
            nextRoadAlert = ahead
        }

        let horizon = min(850, max(180, position.speedMPS * 23))
        guard now.timeIntervalSince(lastSpoken) >= 9 else { return match }
        spoken = spoken.filter { now.timeIntervalSince($0.value) < 7_200 }
        let next = candidates.first {
            $0.voiceAllowed && spoken[$0.key] == nil && ($0.distance.map { $0 > 12 && $0 <= horizon } ?? true)
        }
        if let next {
            let message = next.distance == nil ? next.item.title : "\(next.item.title) ahead."
            if speak?(message) == true { spoken[next.key] = now; lastSpoken = now }
        }
        return match
    }

    private func candidates(for context: Context, tile: RoadTile?, currentRoad: RoadMatch?, feeds: [WorkZoneFeed], now: Date) -> [Candidate] {
        let pos = context.position
        let route = context.route
        let progress = context.progress
        let horizon = route == nil ? 900.0 : 2_000.0
        var output = context.advisories.map { Candidate(key: "Apple Maps/\($0.title)", item: $0, distance: nil, voiceAllowed: route != nil) }

        if isLiveAlertsEnabled, let weather, now.timeIntervalSince(weather.fetched) < 480,
           NavigationLine.distance(weather.coordinate, pos.coordinate) <= 4_000 {
            output += weather.alerts.filter { $0.ends > now }.map { Candidate(key: $0.key, item: $0.item(), distance: nil) }
        }

        for report in reports where report.expires > now {
            let distance: Double?
            if let route, let progress, report.heading != nil {
                distance = RelevantRoadAlert.route(report.coordinate, direction: report.heading, route: route, progress: progress, limit: horizon)
            } else if let roadID = report.roadID, roadID == currentRoad?.id, report.heading != nil {
                distance = RelevantRoadAlert.ahead(report.coordinate, direction: report.heading, from: pos, limit: horizon)
            } else { distance = nil }
            let rightHere = NavigationLine.distance(report.coordinate, pos.coordinate) < 38
            if distance != nil || rightHere {
                output.append(Candidate(key: report.id.uuidString, item: report.alert, distance: distance, voiceAllowed: distance != nil))
            }
        }

        if isLiveAlertsEnabled {
            for feed in feeds {
                guard let work = workZones[feed.name], now.timeIntervalSince(work.fetched) < 1_200 else { continue }
                for event in work.alerts where event.ends > now {
                    guard let heading = event.heading,
                          let nearby = bestWorkZonePoint(event.geometry, heading: heading, context: context, limit: horizon,
                                                        roads: tile?.data, currentRoad: currentRoad) else { continue }
                    output.append(Candidate(key: event.key, item: event.item(at: nearby.0), distance: nearby.1))
                }
            }
        }

        var routeKeys = Set<String>()
        if isLiveAlertsEnabled, let route, let progress {
            var far = 0
            let fresh = incidentsRoute == route.id && now.timeIntervalSince(incidentsFetched) < 300
            let points = ((fresh ? projectedIncidents : []) + (camerasProjectedFor == route.id ? projectedCameras : []))
                .sorted { $0.along < $1.along }
            for point in points {
                let distance = point.along - progress
                guard distance > 4, distance <= Self.routeAlertReach, !routeKeys.contains(point.key) else { continue }
                if distance > horizon {
                    guard far < Self.farAlertLimit else { continue }
                    far += 1
                }
                routeKeys.insert(point.key)
                output.append(Candidate(key: point.key, item: point.item, distance: distance, voiceAllowed: point.voiceAllowed))
            }
        }

        if isLiveAlertsEnabled, let tile {
            for camera in tile.data.cameras where !routeKeys.contains("OSM camera/\(camera.nodeID)") {
                let distance: Double?
                if let route, let progress, let m = route.geometry.match(camera.coordinate,
                       meters: progress...min(route.geometry.length, progress + horizon)) {
                    let sameAxis = camera.heading.map { let d = NavigationLine.angle($0, m.heading); return min(d, 180 - d) <= 35 } ?? true
                    distance = sameAxis ? RelevantRoadAlert.route(camera.coordinate, direction: m.heading, route: route,
                                                                 progress: progress, limit: horizon, maxOffset: 12) : nil
                } else if let roadID = currentRoad?.id, let heading = currentRoad?.heading,
                          tile.data.match(camera.coordinate, accuracy: 7, heading: heading)?.id == roadID {
                    let sameAxis = camera.heading.map { let d = NavigationLine.angle($0, heading); return min(d, 180 - d) <= 35 } ?? true
                    distance = sameAxis ? RelevantRoadAlert.ahead(camera.coordinate, direction: heading, from: pos, limit: horizon, maxCrossTrack: 15) : nil
                } else { distance = nil }
                if let distance {
                    let item = NavigationAlert(id: camera.id, kind: .speedCheck, title: "Mapped speed camera",
                        detail: "Fixed camera in map data. Operating status and enforced direction are unknown.",
                        coordinate: camera.coordinate, source: "OpenStreetMap")
                    output.append(Candidate(key: "OSM camera/\(camera.nodeID)", item: item, distance: distance, voiceAllowed: false))
                }
            }
        }
        return output
    }

    private func bestWorkZonePoint(_ points: [CLLocationCoordinate2D], heading: Double, context: Context, limit: Double,
                                   roads: PostedRoadData?, currentRoad: RoadMatch?) -> (CLLocationCoordinate2D, Double)? {
        // Work-zone feeds can include distant points. Avoid projecting those onto the active route.
        let pos = context.position
        var best: (CLLocationCoordinate2D, Double)?
        for point in points where abs(point.latitude - pos.coordinate.latitude) < 0.025 {
            guard NavigationLine.distance(pos.coordinate, point) <= limit + 250 else { continue }
            let distance: Double?
            if let route = context.route, let progress = context.progress {
                distance = RelevantRoadAlert.route(point, direction: heading, route: route, progress: progress, limit: limit)
            } else if let roadID = currentRoad?.id,
                      let ahead = RelevantRoadAlert.ahead(point, direction: heading, from: pos, limit: limit, maxCrossTrack: 13),
                      roads?.match(point, accuracy: 7, heading: heading)?.id == roadID {
                distance = ahead
            } else {
                distance = nil
            }
            if let distance, distance < (best?.1 ?? .infinity) { best = (point, distance) }
        }
        return best
    }

    /// Projects the route's cameras once per route, and drops incidents measured on an earlier route.
    private func prepareRouteAlerts(_ route: DrivingRoute) {
        if camerasProjectedFor != route.id {
            camerasProjectedFor = route.id
            projectedCameras = routeCameras.values.compactMap { camera in
                guard let along = RouteAlertProjection.along(camera.coordinate, direction: camera.heading, axisOnly: true,
                                                             route: route, maxOffset: 15) else { return nil }
                let item = NavigationAlert(id: camera.id, kind: .speedCheck, title: "Mapped speed camera",
                    detail: "Fixed camera in map data. Operating status and enforced direction are unknown.",
                    coordinate: camera.coordinate, source: "OpenStreetMap")
                return RouteAlertPoint(key: "OSM camera/\(camera.nodeID)", item: item, along: along, voiceAllowed: false)
            }
        }
        if let incidentsRoute, incidentsRoute != route.id {
            self.incidentsRoute = nil
            projectedIncidents = []
            if trafficRequest == nil { nextTrafficRequest = .distantPast }
        }
    }

    private func lookupRouteCameras(_ route: DrivingRoute, now: Date) {
        guard let key = RouteCameraLookup.key(for: route.geometry), key != cameraRouteKey,
              cameraRequest == nil, now >= nextCameraRequest else { return }
        cameraRouteKey = key
        let boxes = RouteCameraLookup.boxes(along: route.geometry)
        guard !boxes.isEmpty else { return }
        // One query per route shape, and reroutes at most every three minutes.
        nextCameraRequest = now.addingTimeInterval(180)
        let generation = alertGeneration
        cameraRequest = Task { [weak self] in
            guard let self else { return }
            do {
                let cameras = try await RouteCameraLookup.fetch(boxes, session: self.session)
                guard !Task.isCancelled, self.alertGeneration == generation else { return }
                if self.routeCameras.count + cameras.count > 800 { self.routeCameras = [:] }
                for camera in cameras where self.routeCameras[camera.nodeID] == nil { self.routeCameras[camera.nodeID] = camera }
                self.camerasProjectedFor = nil
            } catch {
                guard !Task.isCancelled, self.alertGeneration == generation else { return }
                self.cameraRouteKey = nil
                self.nextCameraRequest = Date().addingTimeInterval(120)
            }
            self.cameraRequest = nil
            self.refresh()
        }
    }

    /// Polls the incident provider while guiding, from the car's place on the route to the arrival point.
    private func lookupTraffic(_ route: DrivingRoute, progress: Double, now: Date) {
        guard let provider = incidentProvider, trafficFailure != .unauthorized, trafficRequest == nil,
              now >= nextTrafficRequest, route.geometry.length - progress > 300,
              let start = route.geometry.coordinate(at: progress), let end = route.arrivalCoordinate else { return }
        nextTrafficRequest = now.addingTimeInterval(Self.pollInterval)
        let generation = providerGeneration
        let routeID = route.id
        trafficRequest = Task { [weak self] in
            guard let self else { return }
            do {
                let incidents = try await provider.incidents(from: start, to: end, session: self.session)
                guard !Task.isCancelled, self.providerGeneration == generation else { return }
                self.trafficFailure = nil
                if let route = self.lastContext?.route, route.id == routeID {
                    self.projectIncidents(incidents, on: route, source: provider.name)
                }
            } catch {
                guard !Task.isCancelled, self.providerGeneration == generation else { return }
                let failure = error as? IncidentProviderFailure ?? .unavailable
                self.trafficFailure = failure
                if failure != .unauthorized {
                    self.nextTrafficRequest = Date().addingTimeInterval(failure == .rateLimited ? 300 : 120)
                }
            }
            self.trafficRequest = nil
            self.updateTrafficStatus()
            self.refresh()
        }
    }

    /// Keeps each incident's id across polls so a selected pin stays selected.
    private func projectIncidents(_ incidents: [RouteIncident], on route: DrivingRoute, source: String) {
        var ids: [String: UUID] = [:]
        projectedIncidents = incidents.compactMap { incident in
            guard let along = RouteAlertProjection.along(incident.coordinate, direction: incident.heading, axisOnly: false,
                                                         route: route, maxOffset: 40) else { return nil }
            let id = incidentIDs[incident.id] ?? UUID()
            ids[incident.id] = id
            let item = NavigationAlert(id: id, kind: incident.kind, title: incident.title, detail: incident.detail,
                                       coordinate: incident.coordinate, source: source)
            return RouteAlertPoint(key: "\(source)/\(incident.id)", item: item, along: along, voiceAllowed: true)
        }
        incidentIDs = ids
        incidentsRoute = route.id
        incidentsFetched = Date()
    }

    private func lookupRoads(_ coordinate: CLLocationCoordinate2D, now: Date) {
        let state = stateGeneration
        let generation = roadGeneration
        let allowAlternateServer = isAlternateRoadServerEnabled
        let requestSession = allowAlternateServer ? alternateRoadSession : session
        roadUnavailable = false
        nextRoadRequest = now.addingTimeInterval(25)
        roadRequest = Task { [weak self] in
            guard let self else { return }
            do {
                let data = try await PostedRoadData.lookupOSM(near: coordinate, session: requestSession,
                                                            allowAlternateServer: allowAlternateServer)
                guard !Task.isCancelled, self.stateGeneration == state, self.roadGeneration == generation else { return }
                self.roadCache.insertBase(data, near: coordinate, now: Date())
            } catch {
                guard !Task.isCancelled, self.stateGeneration == state, self.roadGeneration == generation else { return }
                self.roadUnavailable = true
                self.nextRoadRequest = Date().addingTimeInterval(90)
            }
            self.roadRequest = nil
            self.refresh()
        }
    }

    private func lookupInventory(_ coordinate: CLLocationCoordinate2D, now: Date) {
        let state = stateGeneration
        let generation = inventoryGeneration
        nextInventoryRequest = now.addingTimeInterval(25)
        inventoryUnavailable = false
        inventoryRequest = Task { [weak self] in
            guard let self else { return }
            do {
                let data = try await PostedRoadData.lookupFlorida(near: coordinate, session: self.session)
                guard !Task.isCancelled, self.stateGeneration == state, self.inventoryGeneration == generation else { return }
                let fetched = Date()
                let fallback = self.roadCache.base(near: coordinate, now: fetched) == nil
                self.roadCache.insertInventory(data, near: coordinate, now: fetched, fallback: fallback)
            } catch {
                guard !Task.isCancelled, self.stateGeneration == state, self.inventoryGeneration == generation else { return }
                self.inventoryUnavailable = true
                self.nextInventoryRequest = Date().addingTimeInterval(90)
            }
            self.inventoryRequest = nil
            self.refresh()
        }
    }

    private func lookupWeather(_ coordinate: CLLocationCoordinate2D, now: Date) {
        guard WeatherAdvisorySource.mayCover(coordinate), weatherRequest == nil, now >= nextWeatherRequest else { return }
        if let weather, now.timeIntervalSince(weather.fetched) < 300,
           NavigationLine.distance(weather.coordinate, coordinate) < 3_500 { return }
        let generation = alertGeneration
        nextWeatherRequest = now.addingTimeInterval(120)
        weatherUnavailable = false
        weatherRequest = Task { [weak self] in
            guard let self else { return }
            do {
                let alerts = try await WeatherAdvisorySource.fetch(near: coordinate, session: self.session)
                guard !Task.isCancelled, self.alertGeneration == generation else { return }
                self.weather = WeatherSample(coordinate: coordinate, alerts: alerts, fetched: Date())
            } catch {
                guard !Task.isCancelled, self.alertGeneration == generation else { return }
                self.weatherUnavailable = true
            }
            self.weatherRequest = nil
            self.refresh()
        }
    }

    private func lookupWorkZones(_ feed: WorkZoneFeed, now: Date) {
        guard zoneRequests[feed.name] == nil, now >= (zoneRetry[feed.name] ?? .distantPast),
              now.timeIntervalSince(workZones[feed.name]?.fetched ?? .distantPast) >= 480 else { return }
        let generation = alertGeneration
        zoneRetry[feed.name] = now.addingTimeInterval(180)
        zoneRequests[feed.name] = Task { [weak self] in
            guard let self else { return }
            do {
                let alerts = try await feed.fetch(session: self.session)
                guard !Task.isCancelled, self.alertGeneration == generation else { return }
                self.workZones = self.workZones.filter { now.timeIntervalSince($0.value.fetched) < 1_200 }
                self.workZones[feed.name] = WorkZoneSample(alerts: alerts, fetched: Date())
                self.failedZones.remove(feed.name)
            } catch {
                guard !Task.isCancelled, self.alertGeneration == generation else { return }
                self.failedZones.insert(feed.name)
            }
            self.zoneRequests[feed.name] = nil
            self.refresh()
        }
    }
}
