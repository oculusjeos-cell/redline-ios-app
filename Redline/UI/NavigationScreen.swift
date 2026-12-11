import CoreLocation
import MapKit
import SwiftUI

// The map stays continuous underneath an idle places drawer or a floating guidance summary.
// Camera keys sit lower left; the compact speed/limit readout sits opposite. Native attribution
// keeps its own bottom strip. Opening route turns never replaces or pauses the active route.

struct NavigationScreen: View {
    @Binding var hudHidden: Bool
    @Environment(TripStore.self) private var store
    @Environment(DriveNavigation.self) private var navigation
    @Environment(DriveController.self) private var drive
    /// Carries a place between tabs. Absent in a view built on its own, which then stays on the Map.
    @Environment(PlaceRouter.self) private var router: PlaceRouter?
    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.cockpit) private var palette
    @AppStorage("navigation.map.style") private var style: RouteMapStyle = .standard
    @State private var modal: Modal?
    @State private var cameraMode: NavigationCameraMode = .follow
    @State private var cameraRequest = UUID()
    @State private var northRequest: UUID?
    @State private var bearing = 0.0
    @State private var confirmingEnd = false
    @State private var showsRouteOptions = false
    @State private var saved = SavedPlaces()
    @State private var addingStop = false
    /// Places of one kind along the route, found from Add Stop and drawn on the map while it is open.
    @State private var alongRoute = AlongRouteSearch()
    /// The camera to go back to once places along the route are no longer shown.
    @State private var cameraBeforeAlong: NavigationCameraMode?
    @State private var calloutCache = RouteCalloutCache()
    /// The in-route bar swiped up: Add stop, Pause and End show under the three figures. At rest the bar
    /// holds only arrival, time left and distance, so nothing on screen invites a tap while driving.
    @State private var tripControlsOpen = false
    /// Live drag of the trip bar's keys, in points; positive is down. The keys slide out with the finger.
    @State private var tripDrag: CGFloat = 0
    /// The place panel dragged down past its rest: only its header shows, and the place stays chosen until
    /// its X is pressed. Dragging up or tapping the handle brings the rest back.
    @State private var placeTucked = false
    @State private var panelScrolled = false
    @State private var query = ""
    /// Search Nearby: what the typed text can search around the driver, and the search that was run.
    @State private var nearby = NearbySearch()
    /// A new value frames the found places on the map once.
    @State private var nearbyFit: UUID?
    @State private var drawerDetent: DrawerDetent = .compact
    /// Live drag of the drawer, in points; positive is down. Plain state, cleared in the same spring that
    /// lands the drawer, so the drawer never blinks back to its old stop as the finger lifts.
    @State private var drawerDrag: CGFloat = 0
    /// Full height of the nearby results' rows, so the drawer's stops match what there is to show.
    @State private var nearbyContentHeight: CGFloat = 0
    /// Height of the drawer's places section at rest, so a drag starts from where the drawer is.
    @State private var drawerSectionHeight: CGFloat = 0
    /// Measured heights the open drawer is budgeted from: the handle with Search, the header and tiles of
    /// Your places, the camera keys above the drawer, and the route preview's own content.
    @State private var drawerHeadHeight: CGFloat = 84
    @State private var placesHeaderHeight: CGFloat = 132
    @State private var bottomZoneHeight: CGFloat = 154
    @State private var previewHeight: CGFloat = 240
    /// The place panel's content runs on below what is in view.
    @State private var panelRunsOn = false
    /// Route options and Start under the route preview, with their padding.
    @State private var previewActionsHeight: CGFloat = 70
    @State private var tripMetricsHeight: CGFloat = 96
    @State private var tripControlsHeight: CGFloat = 56
    /// The turn list under the banner is open. It is the banner's own height that holds its place in the layout.
    @State private var turnsOpen = false
    @State private var bannerHeight: CGFloat = 62
    /// When the last drawer drag settled. A drag that ends on the handle also lands as a tap on it.
    @State private var drawerDragEnded = Date.distantPast
    /// Rendered frames of the floating HUD, so the map can keep the car and the route clear of it.
    @State private var hud = HUDFrames()
    @FocusState private var searchFocused: Bool
    @State private var visited: [SavedPlace] = []
    @State private var localSearchError: String?
    @State private var pendingKind: SavedPlace.Kind?
    @State private var pendingReplacement: SavedPlace?
    @State private var nextModal: Modal?
    @State private var focusAfterSheet = false
    @State private var droppedPin: MapPinSelection?
    @State private var pinNames = MapPinNames()
    /// The 3D map: one tap in the More menu. Settings mirrors it.
    @AppStorage("navigation.map.pitch") private var raised = true
    /// The route preferences from Settings. Every new destination starts from them.
    @AppStorage(RouteDefaults.highwaysKey) private var defaultAvoidHighways = false
    @AppStorage(RouteDefaults.tollsKey) private var defaultAvoidTolls = false
    /// What the drawer shows for the chosen place: its card, or its routes with the card under them.
    @State private var placeStage: PlaceStage = .route
    /// The routes were opened from the card, so a back key returns to it.
    @State private var cameFromCard = false
    /// What Apple knows about the chosen place beyond what the pick carried: category, phone, website.
    @State private var placeDetails: NavigationPlace?
    /// The pin whose details the drawer shows.
    @State private var panelPin: MapPinSelection?
    /// Height of the handle and the header of a place in the drawer.
    @State private var panelHeadHeight: CGFloat = 86
    var showDashboard: () -> Void

    private var guiding: Bool { navigation.isNavigating || navigation.hasArrived }
    private var previewing: Bool { navigation.destination != nil && !guiding }
    private var activeGuidance: Bool { navigation.isNavigating && !navigation.hasArrived }

    /// The pin in the drawer, while it is still on the map.
    private var shownPin: MapPinSelection? {
        guard let pin = panelPin, !guiding else { return nil }
        if pin.kind == .parked { return drive.parkedCar.pin?.id == pin.id ? pin : nil }
        return droppedPin?.id == pin.id ? pin : nil
    }

    /// False in a test launch, which carries one of the app's own `-Redline` arguments: a tap on the map
    /// there must not depend on what Apple's map happens to draw under it.
    private static let reachesApple = !ProcessInfo.processInfo.arguments.contains { $0.hasPrefix("-Redline") }
    /// A test launch that seeds the browsing map's stop signs and signals, so no server is asked.
    private static let browseControlsFixture: Bool = {
        guard ProcessInfo.processInfo.arguments.contains("-RedlineBrowseControlsFixture") else { return false }
        MainActor.assumeIsolated { BrowseRoadControls.shared.seed(NavigationFixture.browseControls) }
        return true
    }()
    /// The guidance fixture seeds its own destination. Apple is not asked about it.
    private static let seededDestination = ProcessInfo.processInfo.arguments.contains("-RedlineGuidanceFixture")

    /// One place has the drawer: a pin, or the chosen destination. Search and Your places return when it closes.
    private var showsPanel: Bool { shownPin != nil || previewing }
    /// The search that was run has the drawer while no place is open over it.
    private var nearbyList: NearbyList? { showsPanel || guiding ? nil : nearby.list }
    /// The drawer shows the chosen place's routes, with Route options and Start pinned under them.
    private var choosingRoute: Bool { previewing && shownPin == nil && placeStage == .route }

    /// Open means the places section shows: the half or full detent. Opening from compact goes to half.
    private var drawerExpanded: Bool {
        get { drawerDetent != .compact }
        nonmutating set { drawerDetent = newValue ? max(drawerDetent, .medium) : .compact }
    }

    /// The map insets the HUD covers. The bottom is the trip bar while guiding, otherwise the drawer as
    /// it rests at its compact detent, so opening or dragging the drawer never moves the map.
    private func mapObstruction(within screen: CGRect) -> MapObstruction {
        // The map's own frame, measured two ways that give the same rectangle: on the map itself, and as
        // the screen area the map bleeds into. Their union guards the camera against either one stopping
        // short at the safe area.
        let map = hud.map.map { $0.union(screen) } ?? screen
        if hudHidden { return .measured(map: map, top: hud.top, bottom: nil, left: nil, right: nil) }
        return .measured(map: map, top: hud.top, bottom: guiding ? hud.tripBar : hud.drawer,
                         left: hud.rail, right: hud.speed)
    }

    /// The next turn always uses the night face, so it reads the same over any map style.
    private var night: CockpitPalette { CockpitPalette(scheme: .dark, contrast: contrast) }

    var body: some View {
        mapSection
        .background(palette.surface)
        .modifier(TabBarBacking())
        // Saved places that iCloud sync brought from another iPhone. A modifier keeps the body quick to type-check.
        .modifier(SyncedPlacesReload(saved: saved))
        .onChange(of: navigation.selectedRoute?.id) { _, id in
            guard !navigation.isNavigating else { return }
            // A place closed over a nearby search goes back to the found places, not to the car.
            if id == nil, nearby.list != nil { frameNearby() } else { setCamera(id == nil ? .follow : .overview) }
        }
        .onChange(of: navigation.isNavigating) { _, navigating in
            turnsOpen = false
            // The options panel closes with the preview, so the next preview opens with the camera keys.
            if navigating {
                searchFocused = false; drawerExpanded = false; showsRouteOptions = false; panelPin = nil
                navigation.clearSearch()
                // The found places leave the map with the search: a driven route has the screen.
                nearby.clearTyping(); nearby.closeList(); nearbyFit = nil
            }
            setCamera(navigating || navigation.selectedRoute == nil ? .follow : .overview)
        }
        // A destination that arrives from anywhere but a tapped place opens on its routes: Directions in
        // Trips, a saved place, a route restored at launch.
        .onChange(of: navigation.destination?.id) { _, id in
            if id == nil { placeStage = .route; cameFromCard = false; placeDetails = nil }
        }
        .task(id: navigation.destination?.id) { await lookUpPlace() }
        .onChange(of: navigation.hasArrived) { _, arrived in if arrived { turnsOpen = false } }
        // The route ended on its own a moment after arrival: the map goes back to how it rests.
        .onChange(of: navigation.arrivalAutoEndedAt) { _, ended in
            guard ended != nil else { return }
            turnsOpen = false
            showsRouteOptions = false
            drawerDetent = .compact
            // A pin's sheet opened over the trip bar belongs to the route that is gone.
            if case .some(.pin) = modal { nextModal = nil; modal = nil }
            setCamera(.follow)
        }
        .sheet(item: $modal, onDismiss: continueAfterSheet) { sheet in
            switch sheet {
            case .saved:
                SavedPlacesView(saved: saved, choose: { pickPlace($0.navigationPlace) },
                    edit: { queueSheet(.editPlace($0)) }, chooseOnMap: beginMapSelection,
                    imported: { queueSheet(.editPlace($0)) }, showParking: {
                        if let pin = drive.parkedCar.pin { modal = nil; showPin(MapPinSelection(pin)) }
                    })
            case .editPlace(let place):
                SavedPlaceEditor(saved: saved, replace: { pendingReplacement = $0; beginMapSelection($0.kind) }, place: place)
            case .pin(let pin):
                // Only while a route is driven or has just ended: the drawer is the trip bar then. At any
                // other time a pin's details are the drawer's own content.
                MapPinDetails(pin: pin, names: pinNames, activeGuidance: activeGuidance,
                    save: { queueSheet(.editPlace(preparedSavedPlace($0))) }, directions: { place in
                        guard !activeGuidance else { return }
                        pendingKind = nil; pendingReplacement = nil
                        chooseDestination(place.navigationPlace)
                    }, remove: {
                        if pin.kind == .parked { drive.parkedCar.dismiss() } else { droppedPin = nil }
                        modal = nil
                    // No way into Trips from a pin while a route is being driven.
                    }, showTrips: router == nil || activeGuidance ? nil : showTrips)
            case .coverage:
                NavigationCoverageSheet()
            case .reports:
                NavigationReportSheet()
            case .alerts:
                NavigationAlertsSheet(selected: nil)
            case .alert(let alert):
                NavigationAlertsSheet(selected: alert)
            }
        }
        .alert("Navigation", isPresented: Binding(
            // A place in the drawer says in its own panel why it has no route yet. Any other error interrupts.
            get: { navigation.error != nil && !searchFocused && !navigation.isNavigating && !routeErrorInPanel },
            set: { if !$0 { navigation.clearError() } }
        )) {
            Button("OK", action: navigation.clearError)
        } message: {
            Text(navigation.error ?? "")
        }
        // Directions pressed on a place in Trips: the place arrives here and its routes are laid.
        // The same hand-off runs when the Map tab shows, in case the change landed while the tab was hidden.
        .onChange(of: router?.destination?.id, initial: true) { _, _ in routeFromTrips() }
        .onAppear {
            RouteDefaults.seed()
            // No place is open, so the route preferences are the ones from Settings again.
            if navigation.destination == nil && !navigation.isNavigating { applyRouteDefaults() }
            routeFromTrips()
        }
        .onChange(of: query) { _, value in
            guard !activeGuidance else { return }
            navigation.search(value)
            nearby.update(value, near: navigation.searchCoordinate)
        }
        .onChange(of: searchFocused) { _, focused in
            if focused && !activeGuidance {
                drawerExpanded = true
                navigation.search(query)
                nearby.update(query, near: navigation.searchCoordinate)
            } else {
                searchFocused = false
                navigation.clearSearch()
                nearby.clearTyping()
            }
        }
        .onChange(of: hudHidden) { _, hidden in
            if hidden { searchFocused = false; turnsOpen = false; navigation.clearSearch(); nearby.clearTyping() }
        }
        // Each answer of a nearby search is framed once, unless a place is open over the list.
        .onChange(of: nearby.list?.id) { _, id in
            if id != nil, !showsPanel, !guiding { frameNearby() }
        }
        .task(id: store.trips.map(EndpointRevision.init)) {
            do { let values = try await store.recentMapEndpoints(); try Task.checkCancellation(); visited = values; localSearchError = nil }
            catch { if !Task.isCancelled { localSearchError = "Visited places are unavailable. Your saved places and Apple search still work." } }
        }
        .confirmationDialog("End navigation?", isPresented: $confirmingEnd, titleVisibility: .visible) {
            Button("End navigation", role: .destructive, action: endNavigation)
        }
    }

    // MARK: Map

    private var mapSection: some View {
        // The map runs under the status bar, and under the tab bar while nothing is docked.
        // MapKit keeps the Apple Maps mark and the Legal link inside the safe area.
        let bleed: Edge.Set = [.top, .bottom]
        return GeometryReader { geometry in
          // The camera keys leave while Search or the full drawer needs their room, and at large text
          // whenever the drawer is open.
          // Open route options take the same room in a route preview, so Start and both switches show.
          let railFits = guiding || drawerDetent == .compact
              || (drawerDetent == .medium && !typeSize.isAccessibilitySize)
          let optionsOpen = choosingRoute && showsRouteOptions
          let showsRail = !searchFocused && !optionsOpen && railFits
          // The whole area the map covers: this view's frame grown by the safe area it bleeds through.
          let inner = geometry.frame(in: .global)
          let insets = geometry.safeAreaInsets
          let screen = CGRect(x: inner.minX, y: inner.minY - insets.top, width: inner.width,
                              height: inner.height + insets.top + insets.bottom)
          ZStack {
            mapCanvas(within: screen)
                // Measured before the bleed, so this is the map view's own frame, from the top of the
                // screen to the bottom: the frame MapKit lays the camera out in. Measured after the bleed
                // it stops at the safe area, and the car is then framed as if the panels were shorter.
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { hud.map = $0 }
                // The keyboard never resizes the map either: Search opens over it.
                .ignoresSafeArea(.all, edges: bleed)

            // Keeps the clock and status icons readable over any map style.
            VStack(spacing: 0) {
                Color.clear
                    .frame(height: 0)
                    .background(.ultraThinMaterial)
                Spacer(minLength: 0)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 6) {
                Group {
                    if hudHidden {
                        HStack { Spacer(); moreMenu(ink: palette.ink).floatingSurface(cornerRadius: Self.topKey / 2) }
                    } else {
                        VStack(alignment: .leading, spacing: 6) {
                            topZone(in: geometry.size.height)
                                // The open turn list hangs below the banner, over the alert and the keys.
                                .zIndex(1)
                            // The nearest alert on the road ahead leads, with its distance. Without one
                            // the first notice shows on its own.
                            if let ahead = navigation.nextRoadAlert {
                                alertPill(ahead.alert, meters: ahead.meters)
                            } else if let first = navigation.alerts.first(where: { !Self.isRouteNotice($0) }) {
                                alertPill(first, meters: nil)
                            }
                        }
                    }
                }
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { hud.top = $0 }
                .zIndex(1)
                Spacer(minLength: 0)
                if !hudHidden {
                    if showsRail {
                        bottomZone
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { bottomZoneHeight = $0 }
                    }
                    if guiding, let offer = navigation.detourOffer {
                        detourCard(offer)
                            .padding(.bottom, 8)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                    if guiding {
                        tripBar(in: geometry.size.height)
                    } else {
                        discoveryDrawer(height: geometry.size.height,
                                        room: drawerRoom(in: geometry.size.height, underRail: showsRail))
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .padding(.bottom, hudHidden ? 0 : 24)
            // A driving HUD has to leave the map in view, so its text stops growing at the third
            // accessibility size. Sheets and the other tabs follow the full setting.
            .dynamicTypeSize(...DynamicTypeSize.accessibility3)
          }
        }
    }

    /// The floating trip summary. At large text its rows scroll inside the height the header and the camera
    /// keys leave free, so the bar never pushes them off the screen. Its frame is the glass panel itself.
    private func tripBar(in height: CGFloat) -> some View {
        let header = max(44, hud.top?.height ?? 44)
        let cap = max(150, min(320, height - 8 - header - 18 - bottomZoneHeight - 24))
        // Pause, voice and End stay in view at any text size: only the figures above them scroll.
        return guidanceBar(metricsCap: typeSize.isAccessibilitySize ? max(44, cap - tripControlsHeight - 22) : nil)
        .modifier(MapGlassSurface(cornerRadius: 26))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("navigation.tripBar")
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { hud.tripBar = $0 }
    }

    /// The driver's own way around heavy traffic: what it saves, big enough to read at a glance, and one large
    /// Take key. It goes away by itself if not taken.
    private func detourCard(_ offer: DetourOffer) -> some View {
        let minutes = max(1, Int((offer.saves / 60).rounded()))
        return HStack(spacing: 10) {
            Image(systemName: "arrow.triangle.branch")
                .font(.title3.weight(.bold))
                .foregroundStyle(Self.aheadGreen)
                .frame(width: 36, height: 36)
                .background(Self.aheadGreen.opacity(0.16), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text("Saves \(minutes) min")
                    .font(CockpitType.value(.headline))
                    .foregroundStyle(palette.ink)
                Text("Quieter detour around traffic")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(palette.inkSoft)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            Spacer(minLength: 4)
            Button { withAnimation(NavigationScreen.panelSpring) { navigation.takeDetour() } } label: {
                Text("Take").font(.headline).padding(.horizontal, 16).frame(minHeight: 44)
            }
            .buttonStyle(CockpitButtonStyle(role: .engage))
            .fixedSize()
            .accessibilityIdentifier("navigation.detour.take")
            Button { withAnimation(NavigationScreen.panelSpring) { navigation.dismissDetour() } } label: {
                Image(systemName: "xmark").font(.subheadline.weight(.bold)).frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .foregroundStyle(palette.inkSoft)
            .accessibilityLabel("Keep this route")
            .accessibilityIdentifier("navigation.detour.dismiss")
        }
        .padding(.leading, 10)
        .padding(.trailing, 4)
        .padding(.vertical, 6)
        .modifier(MapGlassSurface(cornerRadius: 22))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("navigation.detour")
    }

    /// Tallest the drawer can stand without pushing the top controls up or sinking under the tab bar or
    /// the keyboard: the safe height less the header, the camera keys while they show, and the gaps.
    private func drawerRoom(in height: CGFloat, underRail: Bool) -> CGFloat {
        let header = max(44, hud.top?.height ?? 44)
        let rail = underRail ? bottomZoneHeight + 6 : 0
        return max(160, height - 8 - header - 12 - rail - 24)
    }

    private func mapCanvas(within screen: CGRect) -> some View {
        NavigationMapSurface(
            position: navigation.mapPresentationPosition,
            routes: visibleRoutes,
            selectedRouteID: navigation.selectedRoute?.id,
            destination: navigation.destinationCoordinate,
            arrivalPoint: navigation.arrivalPoint,
            destinationLook: navigation.destination?.mapItem.pointOfInterestCategory.map { NearbyLook.look(for: $0) },
            stops: navigation.stops.map(\.mapItem.placemark.coordinate),
            activeRoute: navigation.isNavigating ? navigation.selectedRoute : nil,
            routeProgress: navigation.isNavigating ? navigation.routeProgress : nil,
            trafficStretches: navigation.trafficStretches,
            alerts: navigation.alerts,
            roadControls: navigation.roadControls,
            browseControls: navigation.isLiveAlertsEnabled && (Self.reachesApple || Self.browseControlsFixture),
            style: style,
            showsTraffic: !navigation.isNavigating,
            pitch: raised ? NavigationMapSurface.defaultPitch : 0,
            guiding: navigation.isNavigating,
            cameraMode: cameraMode,
            cameraRequest: cameraRequest,
            northRequest: northRequest,
            onBrowse: {
                if cameraMode != .browse { cameraMode = .browse }
            },
            onBearing: { bearing = $0 },
            onPickRoute: navigation.selectRoute,
            onPickAlert: { if !hudHidden { modal = .alert($0) } },
            droppedPin: droppedPin?.coordinate,
            parkedCar: drive.parkedCar.pin.map { .init(latitude: $0.latitude, longitude: $0.longitude) },
            onDropPin: { coordinate in
                guard !hudHidden else { return }
                guard Geo.valid(latitude: coordinate.latitude, longitude: coordinate.longitude) else { return }
                let pin = MapPinSelection(coordinate: coordinate)
                droppedPin = pin
                showPin(pin)
            },
            onPickDroppedPin: { if let pin = droppedPin { showPin(pin) } },
            onPickParkedCar: { if let pin = drive.parkedCar.pin { showPin(MapPinSelection(pin)) } },
            obstruction: mapObstruction(within: screen),
            raised: raised,
            // Apple's businesses and landmarks answer a tap while a destination can still be chosen.
            selectsPlaces: Self.reachesApple && !guiding && !hudHidden,
            onPickPlace: pickMapPlace,
            nearby: nearbyPins + alongRoute.pins + tollPins,
            nearbyFit: nearbyFit,
            onPickNearby: { id in
                if alongRoute.results.contains(where: { $0.id == id }) {
                    withAnimation(SheetPhysics.settle) { alongRoute.focused = id }
                    return
                }
                if let result = nearby.list?.results.first(where: { $0.id == id }) { pickNearby(result) }
            },
            routeCallouts: showsRouteCallouts
                ? calloutCache.callouts(for: visibleRoutes, selected: navigation.selectedRoute?.id) : []
        )
        .accessibilityIdentifier("navigation.map")
        // Finding routes: the map goes over the drive at once, so its tiles load while Apple answers.
        .onChange(of: navigation.isRouting) { _, routing in frameRouteSearch(routing) }
        // While guiding, places found along the route are framed with the whole route, then the camera goes back.
        .onChange(of: alongRoute.kind?.id) { _, kind in
            if kind != nil, navigation.isNavigating, cameraBeforeAlong == nil {
                cameraBeforeAlong = cameraMode
                setCamera(.overview)
            } else if kind == nil, let prior = cameraBeforeAlong {
                cameraBeforeAlong = nil
                setCamera(prior == .browse ? .follow : prior)
            }
        }
    }

    /// Time bubbles go on the lines while the route panel is open, before Start.
    private var showsRouteCallouts: Bool {
        choosingRoute && !navigation.isRouting
    }

    /// Where the chosen route's tolls are charged, each with its price, while it is previewed or driven.
    private var tollPins: [NearbyPin] {
        guard !navigation.hasArrived, let route = navigation.selectedRoute,
              let tolls = navigation.routeTolls[route.id] else { return [] }
        return tolls.points.map { point in
            let price = point.priceText(tolls.currency)
            return NearbyPin(id: AlongRouteSearch.stableID("toll|\(point.name)", point.coordinate), coordinate: point.coordinate,
                             title: point.name, symbol: "dollarsign", tint: UIColor(red: 0.2, green: 0.7, blue: 0.35, alpha: 1),
                             subtitle: price ?? "Toll")
        }
    }

    private var visibleRoutes: [DrivingRoute] {
        // Arrived: the driven route is not drawn again. The place and arrival pins stay; a new search
        // clears arrival and previews its routes as usual.
        if navigation.hasArrived { return [] }
        if navigation.isNavigating, let selected = navigation.selectedRoute { return [selected] }
        // A place's card draws the one route its drive time is for. The other routes come with the route panel.
        if placeStage == .info, let selected = navigation.selectedRoute { return [selected] }
        return navigation.routes
    }

    // MARK: Top zone

    private func topZone(in height: CGFloat) -> some View {
        HStack(alignment: .top, spacing: 8) {
            if guiding {
                turnPanel(cap: turnListCap(in: height))
            } else { Spacer(minLength: 0) }
            moreMenu(ink: palette.ink).floatingSurface(cornerRadius: Self.topKey / 2)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("navigation.header")
    }

    /// The next turn and, opened, the turns after it: one glass panel that grows down from the banner over
    /// the map. Its place in the layout stays the banner's, so nothing under it moves and the camera holds.
    private func turnPanel(cap: CGFloat) -> some View {
        let open = turnsOpen && navigation.selectedRoute != nil
        return TimelineView(.periodic(from: .now, by: 2)) { context in
            let hasFix = navigation.displayPosition(at: context.date) != nil
            VStack(spacing: 0) {
                // The whole banner is the key. It sits behind the banner's content, so the symbol and the
                // instruction stay their own elements for VoiceOver and UI tests.
                maneuverBanner(hasFix: hasFix, open: open)
                    // Always its own full height: the open list must never squeeze the sign above it.
                    .fixedSize(horizontal: false, vertical: true)
                    .allowsHitTesting(false)
                    .background { turnsKey(hasFix: hasFix, open: open) }
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { bannerHeight = $0 }
                if open, let route = navigation.selectedRoute {
                    turnList(route, hasFix: hasFix, cap: cap)
                        .transition(.opacity)
                }
            }
            .modifier(TurnGlass(cornerRadius: Self.topKey / 2))
            .frame(height: open ? bannerHeight : nil, alignment: .top)
        }
    }

    /// Opens and closes the turn list: a tap, or a swipe down to open and up to close.
    private func turnsKey(hasFix: Bool, open: Bool) -> some View {
        Button { showTurns(!turnsOpen) } label: {
            Color.clear.contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .buttonStyle(.plain)
        // Swipe down to open, up to close: judged on how far the swipe would carry, so a nudge does nothing
        // and a quick flick is enough. Only a mostly vertical swipe counts.
        .gesture(SheetPan(listScrolls: false, changed: { _ in }, ended: { travel, speed in
            let reach = travel + SheetPhysics.projection(of: speed)
            guard abs(reach) >= 50 else { return }
            showTurns(reach > 0)
        }))
        .accessibilityLabel("Route turns")
        .accessibilityValue(instruction(hasFix: hasFix))
        .accessibilityHint(open ? "Closes the list of turns." : "Shows the turns ahead under this banner. Guidance continues.")
        .accessibilityIdentifier("navigation.itinerary")
    }

    private func showTurns(_ open: Bool) {
        guard open != turnsOpen else { return }
        withAnimation(reduceMotion ? nil : SheetPhysics.settle) { turnsOpen = open }
    }

    /// The steps from the current one on. Steps already driven are left out.
    private func turnList(_ route: DrivingRoute, hasFix: Bool, cap: CGFloat) -> TurnList {
        let progress = navigation.routeProgress ?? 0
        let first = route.maneuvers.firstIndex { $0.meters >= max(8, progress - 12) } ?? route.maneuvers.count
        var steps: [TurnStep] = []
        for (index, step) in route.maneuvers.enumerated() where index >= first {
            steps.append(TurnStep(id: index, symbol: step.symbol, instruction: step.instruction,
                                  meters: max(0, step.meters - progress), current: index == first))
        }
        let trip = tripSummary(hasFix: hasFix)
        return TurnList(steps: steps, destination: navigation.destination?.title, detail: trip.shown,
                        spokenDetail: trip.spoken, paused: navigation.isPaused, cap: cap,
                        close: { showTurns(false) })
    }

    /// Tallest the open turn list may stand: down to the trip bar, and never more than half the screen.
    private func turnListCap(in height: CGFloat) -> CGFloat {
        let bar = hud.tripBar?.height ?? 72
        return max(96, min(height * 0.5, height - 8 - bannerHeight - 28 - 12 - bar - 24))
    }

    /// The trip under the destination in the turn list: when and how far, from the live route. It uses the
    /// trip bar's freshness rule, so without a fresh fix it says Updating rather than a stale estimate.
    private func tripSummary(hasFix: Bool) -> (shown: String, spoken: String) {
        let current = tripIsCurrent(hasFix: hasFix) && !navigation.hasArrived
        let arrival = current ? navigation.estimatedArrival.map { $0.formatted(date: .omitted, time: .shortened) } : nil
        let left = current ? navigation.timeRemaining.map(Self.timeLeft) : nil
        let distance = current ? navigation.distanceRemaining.map(NavigationFormat.distance) : nil
        let held = navigation.isPaused ? "Held"
            : navigation.hasArrived ? "Arrived"
            : current ? TelemetryFormat.blank : "Updating"
        let figures: [String] = [arrival.map { "Arrive \($0)" }, left, distance].compactMap { $0 }
        let spoken = "Arrival \(arrival ?? held), Time left \(left ?? held), Distance left \(distance ?? held)"
        return (figures.isEmpty ? held : figures.joined(separator: "  ·  "), spoken)
    }

    /// Time left in whole minutes, rounded up: never 0 min while the route is still being driven.
    private static func timeLeft(_ seconds: TimeInterval) -> String {
        let minutes = max(1, Int((seconds / 60).rounded(.up)))
        if minutes < 60 { return "\(minutes) min" }
        return minutes % 60 == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(minutes % 60) min"
    }

    /// The drawer is one glass panel with one of three contents: Search and Your places, the places a nearby
    /// search found, or one place (a pin, or the chosen destination as its card or its routes). A place takes
    /// the drawer over, and closing it gives the drawer back to what was under it. Nothing opens as a second
    /// sheet on top of it.
    private func discoveryDrawer(height: CGFloat, room: CGFloat) -> some View {
        Group {
            if showsPanel {
                placePanel(height: height, room: room)
            } else if let list = nearbyList {
                nearbyPanel(list, height: height, room: room)
            } else {
                browseDrawer(height: height, room: room)
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 12)
        .modifier(MapGlassSurface(cornerRadius: 26, neutral: true))
        // One pan for the whole drawer: the handle, the header, Search and the rows all move it the same way.
        .contentShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .gesture(drawerPan(height: height, room: room))
        // A place opening or closing resizes the glass with the same spring as a drag, never in one cut.
        .animation(reduceMotion ? nil : Self.panelSpring, value: showsPanel)
        .animation(reduceMotion ? nil : Self.panelSpring, value: panelKey)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("navigation.discoveryDrawer")
        // Add Stop takes the drawer's place while it is up, so two panels never stack over each other.
        .opacity(addingStop ? 0 : 1)
        .allowsHitTesting(!addingStop)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: addingStop)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
            // Only the drawer at rest frames the map, so opening or dragging it never moves the camera.
            if drawerDetent == .compact && !searchFocused && drawerDrag == 0 { hud.drawer = frame }
        }
    }

    /// Compact shows Search; half and full show Your places with its tiles, then recents and results. A drag
    /// anywhere on the drawer moves it with the finger and it settles on the stop the swipe carries it to.
    /// Rows scroll inside the drawer at full height, and map gestures outside it keep their native behavior.
    private func browseDrawer(height: CGFloat, room: CGFloat) -> some View {
        let sizes = browseSizes(height: height, room: room)
        let full = sizes.full, half = sizes.half
        let open = drawerExpanded || searchFocused
        let rest = open ? drawerSectionHeight : 0
        let live = SheetPhysics.rubberBand(rest - drawerDrag, lower: 0, upper: sizes.placesHead + full)
        let showsPlaces = open || drawerDrag < -2
        return VStack(spacing: 0) {
            VStack(spacing: 0) {
                // A tap on the handle opens or closes the drawer. A drag anywhere on the drawer moves it: the
                // drawer's one pan takes it, so a drag can never land here as a tap.
                Capsule().fill(palette.inkSoft.opacity(0.55)).frame(width: 36, height: 5)
                    .frame(maxWidth: .infinity).frame(height: 28).contentShape(Rectangle())
                    .onTapGesture {
                        // A drag that ends over the handle also lands as a tap on it; that tap is not one.
                        guard !justDragged else { return }
                        if drawerExpanded { searchFocused = false }
                        withAnimation(reduceMotion ? nil : Self.panelSpring) { drawerExpanded.toggle() }
                    }
                    .accessibilityElement()
                    .accessibilityAddTraits(.isButton)
                    .accessibilityLabel(drawerExpanded ? "Collapse places" : "Expand places")
                    .accessibilityValue(drawerDetent.spokenName)
                    .accessibilityIdentifier("navigation.drawerHandle")
                    .accessibilityAction {
                        if drawerExpanded { searchFocused = false }
                        withAnimation(reduceMotion ? nil : Self.panelSpring) { drawerExpanded.toggle() }
                    }
                    .accessibilityAdjustableAction { direction in
                        withAnimation(reduceMotion ? nil : Self.panelSpring) {
                            if direction == .increment { drawerDetent = drawerDetent.raised }
                            else if direction == .decrement {
                                drawerDetent = drawerDetent.lowered
                                if drawerDetent == .compact { searchFocused = false }
                            }
                        }
                    }
                searchControl
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { drawerHeadHeight = $0 }
            if showsPlaces {
                placesSection(maximumHeight: searchFocused || drawerDetent == .large || drawerDrag < 0 ? full : half)
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { value in
                        if drawerDrag == 0 { drawerSectionHeight = value }
                    }
                    .frame(height: drawerDrag == 0 ? nil : max(0, live), alignment: .top)
                    .clipped()
                    .padding(.top, 8)
            }
        }
    }

    // MARK: Nearby places

    /// The places a nearby search found, in the drawer: the handle, what was searched with the key that
    /// closes it, and the places, nearest first. At rest it shows a few of them and leaves their pins in view.
    private func nearbyPanel(_ list: NearbyList, height: CGFloat, room: CGFloat) -> some View {
        let stops = nearbyStops(height: height, room: room)
        let live = SheetPhysics.rubberBand(stops[drawerDetent.rawValue] - drawerDrag, lower: stops[0], upper: stops[2])
        let count = list.results.count
        var found: String?
        if list.loading { found = "Searching nearby" }
        else if count > 0 { found = count == 1 ? "1 place nearby" : "\(count) places nearby" }
        return VStack(spacing: 0) {
            VStack(spacing: 0) {
                panelHandle(more: "Show more places", less: "Show fewer places")
                PlacePanelHeader(name: list.topic.title, kind: found,
                                 ids: PlaceCardIDs(name: "search.nearbyTitle", category: "search.nearbyCount"),
                                 closeLabel: "Close nearby places", closeID: "search.nearbyClose", close: closeNearby)
                    .padding(.horizontal, 4)
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { panelHeadHeight = $0 }
            NearbyResults(list: list, height: live, choose: pickNearby,
                          retry: { nearby.open(list.topic, near: navigation.searchCoordinate) },
                          measure: { nearbyContentHeight = $0 })
                .padding(.horizontal, 4)
        }
    }

    /// The found places as the map draws them. The one that is open as the destination wears the flag instead.
    private var nearbyPins: [NearbyPin] {
        guard !guiding, let list = nearby.list else { return [] }
        let chosen = navigation.destinationCoordinate
        return list.results.compactMap { result in
            let point = result.coordinate
            if let chosen, Geo.distance(chosen.latitude, chosen.longitude, point.latitude, point.longitude) < 15 {
                return nil
            }
            return NearbyPin(id: result.id, coordinate: point, title: result.name, symbol: result.look.symbol,
                             tint: UIColor(result.look.tint))
        }
    }

    // MARK: Place panel

    /// One place in the drawer: the handle and the header, the content, which scrolls, and on the routes of
    /// a destination the route options and Start, pinned. At rest it shows a peek of the content and leaves
    /// the map and the route in view. The handle raises it to half the screen, then to all the room there is.
    private func placePanel(height: CGFloat, room: CGFloat) -> some View {
        // A drag moves the content's edge with the finger, from the header alone up to the full height, so
        // tucking it away and bringing it back follow the hand the whole way instead of jumping at the end.
        let stops = placeStops(height: height, room: room)
        let shown = SheetPhysics.rubberBand(stops[placeIndex] - drawerDrag, lower: 0, upper: stops[3])
        // Where the panel ends is set by the screen, not by the cards, so it can cut one a few points in. The
        // content fades out over its last points while there is more below, inside its own frame, so a tucked
        // panel never shows a sliver of the card under its header.
        let fades = panelRunsOn && previewHeight > shown + 1 && shown > 40
        let fade = fades ? 20 / shown : 0
        return VStack(spacing: 0) {
            panelHead
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { panelHeadHeight = $0 }
            ScrollView {
                panelContent
                    .padding(.horizontal, 4)
                    .padding(.top, 10)
                    .padding(.bottom, 4)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { previewHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            // The bar would sit on the keys' edge; the fade at the bottom already says there is more.
            .scrollIndicators(.hidden)
            // The card scrolls at every stop; pulling down from its top lowers the window.
            .scrollDisabled(placeTucked)
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentOffset.y + geometry.containerSize.height < geometry.contentSize.height - 1
            } action: { _, more in
                panelRunsOn = more
            }
            .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y > 2 } action: { _, scrolled in
                panelScrolled = scrolled
            }
            .frame(height: shown)
            .clipped()
            .mask {
                LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 1 - fade),
                                       .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom)
            }
            .overlay(alignment: .top) {
                // A hairline under the header once the card has scrolled under it, so the two never run together.
                Rectangle().fill(palette.hairline).frame(height: 1)
                    .opacity(panelScrolled && shown > 0 ? 1 : 0)
                    .allowsHitTesting(false)
            }
            // Another place, or the other side of this one, starts at its top.
            .id(panelKey)
            if choosingRoute && !placeTucked {
                routeActions
                    .padding(.horizontal, 4)
                    .padding(.top, 8)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { previewActionsHeight = $0 }
            }
        }
        .onChange(of: panelKey) { _, _ in placeTucked = false }
    }

    private var panelKey: String {
        if let pin = shownPin { return "pin.\(pin.id.uuidString)" }
        return placeStage == .info ? "card" : "routes"
    }

    /// The handle, then the place's name with the keys that go back and close.
    private var panelHead: some View {
        VStack(spacing: 0) {
            panelHandle(more: "Show more of this place", less: "Show less of this place")
            if let pin = shownPin {
                pinHeader(pin)
            } else if let destination = navigation.destination {
                placeHeader(destination)
            }
        }
    }

    /// The handle of a panel: a tap takes it between its rest and half the screen.
    private func panelHandle(more: String, less: String) -> some View {
        // Only a touch lifted where it began is a tap. A moved touch belongs to the panel's drag, so a drag
        // never lands as a tap that closes the panel.
        Capsule().fill(palette.inkSoft.opacity(0.55)).frame(width: 36, height: 5)
            .frame(maxWidth: .infinity).frame(height: 28).contentShape(Rectangle())
            .onTapGesture { if !justDragged { togglePanel() } }
            .accessibilityElement()
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(drawerDetent == .compact ? more : less)
            .accessibilityValue(drawerDetent.spokenName)
            .accessibilityIdentifier("navigation.drawerHandle")
            .accessibilityAction { togglePanel() }
            .accessibilityAdjustableAction { direction in
                withAnimation(reduceMotion ? nil : Self.panelSpring) {
                    if direction == .increment { drawerDetent = drawerDetent.raised }
                    else if direction == .decrement { drawerDetent = drawerDetent.lowered }
                }
            }
    }

    private func togglePanel() {
        withAnimation(reduceMotion ? nil : Self.panelSpring) {
            if placeTucked { placeTucked = false; drawerDetent = .compact; return }
            drawerDetent = drawerDetent == .compact ? .medium : .compact
        }
    }

    /// The browse drawer's budget: the header and tiles of Your places, and the most the rows may take at
    /// half and at full height. The open drawer spends its room from the top down, so it never grows past
    /// the top controls, the tab bar or the keyboard, at any text size. While a search is typed the results
    /// also take the room Your places stood in.
    private func browseSizes(height: CGFloat, room: CGFloat) -> (placesHead: CGFloat, half: CGFloat, full: CGFloat) {
        let typing = searchFocused && !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let placesHead: CGFloat = typing ? 0 : placesHeaderHeight + 8
        let section = max(88, room - drawerHeadHeight - 20)
        let full = max(44, section - placesHead)
        let half = min(full, max(44, height * 0.42))
        return (placesHead, half, full)
    }

    /// How much of the nearby list shows at compact, half and full height. Never more than the rows need.
    private func nearbyStops(height: CGFloat, room: CGFloat) -> [CGFloat] {
        let content = max(44, nearbyContentHeight)
        let full = min(content, max(44, room - panelHeadHeight - 20))
        let peek = min(full, max(150, height * 0.24) + 64)
        let half = min(full, max(peek, height * 0.46))
        return [peek, half, full]
    }

    /// How much of a place shows under its header: tucked away, at rest, at half and at full height. The
    /// card and a pin stand as tall at rest as the routes with their keys, so the map keeps its frame when
    /// the drawer turns from one to the other. No stop stands taller than the card itself, so a drag never
    /// has a stretch where the finger moves and the card does not.
    private func placeStops(height: CGFloat, room: CGFloat) -> [CGFloat] {
        let pinned: CGFloat = choosingRoute ? previewActionsHeight : 0
        let content = max(44, previewHeight)
        let full = min(content, max(44, room - panelHeadHeight - 20 - pinned))
        let glance = max(150, height * 0.24)
        let peek = min(full, choosingRoute ? glance : glance + 64)
        let half = min(full, max(peek, height * 0.46))
        return [0, peek, half, full]
    }

    /// A drag is under way or just ended, so a tap the system reports on a handle came from it.
    private var justDragged: Bool { drawerDrag != 0 || Date().timeIntervalSince(drawerDragEnded) < 0.45 }

    /// Where the place panel rests among its stops: tucked is the first, then compact, half and full.
    private var placeIndex: Int { placeTucked ? 0 : drawerDetent.rawValue + 1 }

    /// The stops of whatever the drawer shows, how much of it shows at rest, and how to settle on a stop.
    private func drawerStops(height: CGFloat, room: CGFloat) -> (stops: [CGFloat], rest: Int, lowest: CGFloat) {
        if showsPanel {
            return (placeStops(height: height, room: room), placeIndex, 0)
        }
        if nearbyList != nil {
            let stops = nearbyStops(height: height, room: room)
            return (stops, drawerDetent.rawValue, stops[0])
        }
        let sizes = browseSizes(height: height, room: room)
        let open = drawerExpanded || searchFocused
        let rest = open ? drawerSectionHeight : 0
        // The stop the drawer rests on is where it really is: its rows can stand shorter than the budget.
        // Search open from compact rests at the top stop.
        let current = !open ? 0 : (drawerDetent == .compact ? 2 : drawerDetent.rawValue)
        var stops: [CGFloat] = [0, sizes.placesHead + sizes.half, sizes.placesHead + sizes.full]
        stops[current] = rest
        return (stops, current, 0)
    }

    /// The drawer's one drag. It follows the finger from the first point it moves, stretches past the
    /// lowest and highest stops, hands over to the rows at full height, and lands where the throw carries
    /// it, at the finger's speed.
    private func drawerPan(height: CGFloat, room: CGFloat) -> SheetPan {
        // Lists scroll at every stop, in whatever window the drawer gives them. A pull down from a list's
        // top lowers the drawer; the handle, header and Search move it either way.
        let listScrolls = !(showsPanel && placeTucked)
        return SheetPan(listScrolls: listScrolls,
                        changed: { drawerDrag = $0 },
                        ended: { travel, speed in
            drawerDragEnded = Date()
            let layout = drawerStops(height: height, room: room)
            let stops = layout.stops
            let shown = SheetPhysics.rubberBand(stops[layout.rest] - travel, lower: layout.lowest,
                                                upper: stops.max() ?? 0)
            let target = SheetPhysics.landing(height: shown, velocity: -speed, stops: stops)
            let spring = SheetPhysics.spring(from: shown, to: stops[target], velocity: -speed)
            withAnimation(reduceMotion ? nil : spring) {
                drawerDrag = 0
                if showsPanel {
                    // Down from rest tucks the place to its header, kept until its X.
                    placeTucked = target == 0
                    drawerDetent = DrawerDetent(rawValue: max(0, target - 1)) ?? .compact
                } else if nearbyList != nil {
                    drawerDetent = DrawerDetent(rawValue: target) ?? .compact
                } else {
                    if target == 0 { searchFocused = false }
                    drawerDetent = DrawerDetent(rawValue: target) ?? .compact
                }
            }
        })
    }

    /// One spring for every move of the drawer the app makes or a tap asks for: quick to land, no bounce.
    /// A drag lands on its own spring that starts at the finger's speed.
    static let panelSpring = SheetPhysics.settle

    private func pinHeader(_ pin: MapPinSelection) -> some View {
        let content = MapPinDetails.content(for: pin, names: pinNames)
        return PlacePanelHeader(name: content.name, kind: content.category ?? pin.title, ids: MapPinDetails.ids,
                                closeLabel: "Close pin details", close: closePin)
            .padding(.horizontal, 4)
    }

    private func placeHeader(_ destination: NavigationPlace) -> some View {
        let content = PlaceCardContent(destination).adding(placeDetails)
        // Without a category the line under the name says what the place is to the driver, or where it is.
        let address = SavedPlace.address(of: destination)
        let line = address.isEmpty ? destination.subtitle : address
        let fallback: String? = savedMatch(for: destination) != nil ? "Saved place" : (line.isEmpty ? nil : line)
        var back: (() -> Void)?
        if placeStage == .route && cameFromCard { back = showCard }
        // How far it is, by road once a route is laid, as the crow flies until then: "Nightlife · 12 mi".
        let kind = [content.category ?? fallback, placeDistance(destination)].compactMap { $0 }.joined(separator: " · ")
        return PlacePanelHeader(name: content.name, kind: kind.isEmpty ? nil : kind, back: back,
                                closeLabel: "Clear destination", close: closePlace)
            .padding(.horizontal, 4)
    }

    private func placeDistance(_ destination: NavigationPlace) -> String? {
        let meters: Double
        if let route = navigation.selectedRoute {
            meters = route.distance
        } else if let origin = navigation.searchCoordinate {
            let point = destination.mapItem.placemark.coordinate
            meters = Geo.distance(origin.latitude, origin.longitude, point.latitude, point.longitude)
        } else {
            return nil
        }
        guard meters.isFinite, meters > 0 else { return nil }
        let miles = TelemetryFormat.miles(meters)
        if miles < 0.1 { return "\(Int((meters / 0.3048 / 10).rounded()) * 10) ft" }
        return miles < 10 ? "\(miles.formatted(.number.precision(.fractionLength(1)))) mi" : "\(Int(miles.rounded())) mi"
    }

    @ViewBuilder private var panelContent: some View {
        if let pin = shownPin {
            MapPinDetails(pin: pin, names: pinNames, activeGuidance: false, embedded: true,
                save: { modal = .editPlace(preparedSavedPlace($0)) },
                directions: { place in
                    pendingKind = nil; pendingReplacement = nil
                    chooseDestination(place.navigationPlace)
                }, remove: {
                    if pin.kind == .parked { drive.parkedCar.dismiss() } else { droppedPin = nil }
                    closePin()
                }, showTrips: router == nil ? nil : showTrips)
        } else if let destination = navigation.destination {
            VStack(alignment: .leading, spacing: 12) {
                routeStatus(destination)
                placeInfo(destination)
            }
        }
    }

    /// What stands where the routes go: why there is none yet, the search for them, or on the route panel the
    /// routes themselves. A place's card shows only a failure: its Directions key carries the drive time.
    @ViewBuilder private func routeStatus(_ destination: NavigationPlace) -> some View {
        // In words, in the place's own panel. An alert would interrupt every place opened without a GPS fix.
        if let error = navigation.error { PlaceRouteNotice(text: error) }
        if navigation.isRouting {
            // The stops are known before the routes: they stand in place, and the route card below shows
            // the search, so nothing moves when the routes land.
            if placeStage == .route { routeChoices }
        } else if navigation.routes.isEmpty {
            Button { navigation.route(to: destination) } label: {
                Label("Try directions again", systemImage: "arrow.clockwise")
            }
            .buttonStyle(CockpitButtonStyle(role: .quiet))
            .accessibilityIdentifier("navigation.retryRoute")
        } else if placeStage == .route {
            routeChoices
        }
    }

    /// The place's own card under the header: its keys, address, phone, website and trips. On the card
    /// Directions leads and carries the drive time; on the route panel Start is the way forward instead.
    private func placeInfo(_ destination: NavigationPlace) -> some View {
        let match = savedMatch(for: destination)
        let card = placeStage == .info
        let content = PlaceCardContent(destination).adding(placeDetails)
        let point = destination.mapItem.placemark.coordinate
        var directions: (() -> Void)?
        if card { directions = showRoutes }
        var eta: String?
        if card, let route = navigation.selectedRoute { eta = TelemetryFormat.duration(route.expectedTravelTime) }
        return VStack(alignment: .leading, spacing: 14) {
            // Save lives on the place card only. The route panel keeps to the route: its stops and Start.
            PlaceCard(content: content, ids: PlaceCardIDs(save: "place.save"),
                      directions: directions, saved: match != nil,
                      save: card ? { modal = .editPlace(match ?? SavedPlace(destination)) } : nil,
                      coordinate: point, showTrips: router == nil ? nil : showTrips,
                      showsTitle: false, eta: eta, routing: card && navigation.isRouting)
            if let parking = navigation.parking { parkingRow(parking) }
            // Home, Work and Family are the driver's own places: no street picture of them is asked for.
            if match.map({ $0.kind == .favorite }) ?? true {
                PlaceLookAround(coordinate: point)
            }
        }
    }

    /// The place's own lot: the route ends at its entrance, or at the door when the driver turns it off.
    private func parkingRow(_ spot: ParkingSpot) -> some View {
        HStack(spacing: 12) {
            Text("P")
                .font(.system(size: 17, weight: .heavy, design: .rounded))
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(Color(red: 0.12, green: 0.42, blue: 0.95), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(spot.belongsToPlace || spot.name == "Parking" ? "Parking lot" : spot.name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(palette.ink)
                    .lineLimit(1)
                Text(navigation.parksInLot ? "Route goes into the lot" : "Route goes to the door")
                    .font(.caption)
                    .foregroundStyle(palette.inkSoft)
            }
            Spacer(minLength: 8)
            Toggle("Route into the parking lot", isOn: Binding(get: { navigation.parksInLot },
                                                               set: { navigation.setParksInLot($0) }))
                .labelsHidden()
                .tint(palette.signalFill)
                .accessibilityIdentifier("place.parking")
        }
        .padding(.horizontal, 13)
        .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
        .background(palette.well, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func placesSection(maximumHeight: CGFloat) -> some View {
        let browsing = query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        // A typed search shows its results alone. The header returns when the field is cleared or closed.
        let typing = searchFocused && !browsing
        return VStack(spacing: 8) {
            if !typing {
                VStack(spacing: 8) {
                    // The quick keys sit under an empty Search field: one tap searches that kind nearby.
                    if browsing { NearbyChips(pick: searchNearby) }
                    placesHeader
                    if browsing { placeTiles }
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { placesHeaderHeight = $0 }
            }
            // While nothing is typed the tiles carry the saved places, so the rows are recents. Typing
            // searches the saved places again, with their addresses.
            InlineDestinationResults(query: query, search: navigation.destinationSearch, visited: visited,
                saved: browsing ? [] : saved.places, recents: saved.recents, activeGuidance: false,
                choose: pickPlace, submit: { navigation.submitSearch(query) }, localError: localSearchError,
                maximumHeight: maximumHeight, hidden: browsing ? saved.places : [],
                nearby: nearby, searchNearby: searchNearby)
        }
    }

    /// The section title with the key that opens the full saved list. They share a line while they fit
    /// and stack at large text.
    private var placesHeader: some View {
        let title = Text("Your places")
            .font(.title3.weight(.bold))
            .foregroundStyle(palette.ink)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
        let manage = Button {
            searchFocused = false; pendingKind = nil; pendingReplacement = nil; modal = .saved
        } label: {
            HStack(spacing: 3) {
                Text("Manage")
                Image(systemName: "chevron.right").font(.caption.weight(.bold))
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(palette.inkSoft)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Manage saved places")
        .accessibilityIdentifier("navigation.saved")
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 12) {
                title
                Spacer(minLength: 0)
                manage
            }
            VStack(alignment: .leading, spacing: 0) {
                title
                manage
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 4)
    }

    /// Home and Work first, then the other saved places, then a key that adds one: one row that swipes
    /// sideways. An empty Home or Work is an outlined slot that asks to be set.
    private var placeTiles: some View {
        let others = Array(saved.places.filter { $0.kind != .home && $0.kind != .work }.prefix(12))
        return ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: typeSize.isAccessibilitySize ? 8 : 4) {
                ForEach([SavedPlace.Kind.home, .work]) { kind in
                    let place = saved.places.first { $0.kind == kind }
                    PlaceTile(title: place == nil ? "Set \(kind.rawValue)" : kind.rawValue,
                              symbol: kind.symbol, filled: place != nil) {
                        if let place { pickPlace(place.navigationPlace) }
                        else { pendingReplacement = nil; pendingKind = kind; searchFocused = true }
                    }
                    .accessibilityIdentifier("navigation.place.\(kind.rawValue)")
                }
                ForEach(others) { place in
                    PlaceTile(title: place.name, symbol: place.kind.symbol, filled: true) {
                        pickPlace(place.navigationPlace)
                    }
                    .accessibilityIdentifier("navigation.place.\(place.id.uuidString)")
                }
                PlaceTile(title: "Add", symbol: "plus", filled: false) {
                    pendingReplacement = nil; pendingKind = .favorite; searchFocused = true
                }
                .accessibilityLabel("Add a saved place")
                .accessibilityHint("Search for the place, then name it.")
                .accessibilityIdentifier("navigation.place.add")
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 12)
        }
        .scrollIndicators(.hidden)
        // One soft card holds the tiles, as Apple Maps sets its Places row apart from the list under it.
        .background(palette.ink.opacity(0.06), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private var searchControl: some View {
        HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(palette.inkSoft)
                    .onTapGesture { if !activeGuidance { searchFocused = true } }
                TextField("Search for a place or address", text: $query)
                .focused($searchFocused)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.words)
                .submitLabel(.search)
                .onSubmit { if !activeGuidance { navigation.submitSearch(query) } }
                .disabled(activeGuidance)
                .font(.body)
                .foregroundStyle(palette.ink)
                .frame(minWidth: 44, minHeight: 44)
                .accessibilityLabel("Search for a destination")
                .accessibilityHint(activeGuidance ? "End guidance before choosing another destination." : "Visited places appear first in suggestions.")
                .accessibilityIdentifier("navigation.searchField")
                if searchFocused {
                    Button {
                        if query.isEmpty {
                            searchFocused = false; pendingKind = nil; pendingReplacement = nil
                        } else { query = "" }
                    } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(palette.inkSoft).frame(width: 44, height: 44) }
                    .accessibilityLabel(query.isEmpty ? "Close search" : "Clear search")
                }
        }
            .padding(.leading, 14)
            .padding(.trailing, searchFocused ? 0 : 14)
            .frame(minHeight: 48)
            .frame(maxWidth: .infinity, alignment: .leading)
            // A quiet well, so the field reads as a field on the glass over any map.
            .background(palette.ink.opacity(0.08), in: Capsule())
            .contentShape(Rectangle())
    }

    private var layersMenu: some View {
        Menu {
            Picker("Map style", selection: $style) {
                ForEach(RouteMapStyle.allCases) { option in
                    Label(option.rawValue, systemImage: option == .standard ? "map" : "globe.americas.fill").tag(option)
                }
            }
        } label: {
            Image(systemName: "square.3.layers.3d")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(palette.ink)
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .floatingSurface(cornerRadius: 22)
        .accessibilityLabel("Layers")
        .accessibilityValue(style.rawValue)
        .accessibilityHint("Choose Standard or Satellite. Apple Maps traffic is always enabled.")
        .accessibilityIdentifier("navigation.layers")
    }

    /// Everything that is not needed at a glance: Dashboard, reports, alerts, voice and the
    /// map's own settings.
    /// Apple's route notices, like "A faster route is available with tolls", stay in Alerts and off the map.
    static func isRouteNotice(_ alert: NavigationAlert) -> Bool {
        alert.kind == .advisory && alert.source == "Apple Maps"
    }

    /// The More bubble and the turn banner beside it share one height, so their tops and bottoms line up.
    static let topKey: CGFloat = 60

    private func moreMenu(ink: Color) -> some View {
        Menu {
            Button { hudHidden.toggle() } label: {
                Label(hudHidden ? "Show HUD" : "Hide HUD", systemImage: hudHidden ? "eye" : "eye.slash")
            }
            Divider()
            Button(action: showDashboard) {
                Label("Dashboard", systemImage: "speedometer")
            }
            Button { modal = .reports } label: {
                Label("Report", systemImage: "exclamationmark.bubble")
            }
            Button { modal = .alerts } label: {
                Label("Alerts", systemImage: "exclamationmark.shield")
            }
            Picker(selection: Binding(get: { navigation.voiceMode }, set: { navigation.voiceMode = $0 })) {
                ForEach(NavigationVoiceMode.allCases) { mode in
                    Label(mode.title, systemImage: mode.symbol).tag(mode)
                }
            } label: {
                Label("Voice", systemImage: navigation.voiceMode.symbol)
            }
            .pickerStyle(.menu)

            Divider()

            // One tap, here on the map it changes. Settings shows the same switch.
            Toggle(isOn: $raised) {
                Label("3D map", systemImage: "view.3d")
            }
            .accessibilityIdentifier("navigation.map3D")
            if guiding {
                Picker(selection: $style) {
                    ForEach(RouteMapStyle.allCases) { option in
                        Label(option.rawValue, systemImage: option == .standard ? "map" : "globe.americas.fill").tag(option)
                    }
                } label: {
                    Label("Map style", systemImage: "square.3.layers.3d")
                }
                .pickerStyle(.menu)
            }
            Button(action: faceNorth) {
                Label("North up", systemImage: "location.north.line")
            }
            Button { modal = .coverage } label: {
                Label("Sources and coverage", systemImage: "info.circle")
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 22, weight: .bold))
                .foregroundStyle(ink)
                .frame(width: Self.topKey, height: Self.topKey)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("More")
        .accessibilityValue(hudHidden ? "HUD hidden" : "HUD visible")
        .accessibilityHint(hudHidden ? "Open this menu and choose Show HUD to restore map controls." : "Map controls, sources and Hide HUD.")
        .accessibilityIdentifier("navigation.more")
    }

    /// Next manoeuvre, on the turn panel's glass, read like a road sign: a large arrow, the distance, the route
    /// shield and the road or place it leads to, and the green exit tab. The chevron says the banner opens the turns ahead.
    private func maneuverBanner(hasFix: Bool, open: Bool) -> some View {
        let night = self.night
        let actionable = !navigation.isRerouting && !navigation.isPaused && (navigation.hasArrived || hasFix)
        let guidingTurn = actionable && !navigation.hasArrived
        let words = instruction(hasFix: hasFix)
        // Shields and the exit number only for a real turn: states like Paused keep their plain words.
        let signage = guidingTurn ? RoadSignage.read(words) : RoadSignage()
        // The open turn list already shows the next turns, so the Then strip steps aside.
        let then = guidingTurn && !open ? thenStep() : nil
        return VStack(alignment: .leading, spacing: 0) {
        HStack(alignment: .center, spacing: 12) {
            Group {
                if navigation.isRerouting {
                    ProgressView().tint(.white)
                } else {
                    ManeuverGlyph(symbol: maneuverSymbol(hasFix: hasFix), size: 32, weight: .bold)
                }
            }
            // The arrow alone, large and white, like the sign it stands for. Faint while there is nothing to act on.
            .foregroundStyle(actionable ? night.ink : night.inkSoft)
            .frame(width: 50, height: 50)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(symbolDescription(maneuverSymbol(hasFix: hasFix)))
            .accessibilityIdentifier("navigation.maneuverSymbol")

            VStack(alignment: .leading, spacing: 2) {
                if let distance = navigation.distanceToManeuver,
                   !navigation.isRerouting, !navigation.hasArrived, !navigation.isPaused, hasFix {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(NavigationFormat.distance(distance))
                            .font(Font.system(size: 30, weight: .bold).monospacedDigit())
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                            .contentTransition(.numericText())
                        Spacer(minLength: 0)
                        if let exit = signage.exit {
                            ExitTag(text: exit)
                                .accessibilityIdentifier("navigation.exitTag")
                        }
                    }
                }
                HStack(alignment: .center, spacing: 7) {
                    ForEach(signage.shields) { shield in
                        RoadShieldView(shield: shield, height: 26)
                            .accessibilityHidden(true)
                    }
                    Text(signage.line(for: words))
                        .font(.title3.weight(.semibold))
                        // The whole instruction is spoken and is the label; the screen shows the road it leads to.
                        .accessibilityLabel(words)
                        .accessibilityIdentifier("navigation.maneuver")
                        .lineLimit(2)
                        .minimumScaleFactor(0.75)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("navigation.signage")
                if let lanes = navigation.nextLanes, actionable, !navigation.hasArrived {
                    laneRow(lanes)
                }
                if let destination = navigation.destination?.title, navigation.hasArrived {
                    Text(destination).font(.subheadline).foregroundStyle(night.inkSoft)
                }
                if navigation.hasArrived, let note = navigation.arrivalNote {
                    Text(note)
                        .font(.footnote)
                        .foregroundStyle(night.inkSoft)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("navigation.arrivalNote")
                }
                // How the trip went against the first estimate, in one short line: "4 min early · paused +12 min".
                if navigation.hasArrived, let report = navigation.lastReport {
                    Text(report.bannerLine)
                        .font(.footnote.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(report.difference <= -60 ? Self.aheadGreen : night.inkSoft)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .accessibilityIdentifier("navigation.tripReport")
                }
                if navigation.isPaused {
                    // Where the driver stopped and what they are likely doing, once Apple names the place.
                    if let pause = navigation.pausePlace, let label = pause.label {
                        Label(label, systemImage: pause.activity.symbol)
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(night.inkSoft)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .accessibilityIdentifier("navigation.pausePlace")
                    } else {
                        Text("No turns or rerouting until you resume.")
                            .font(.footnote)
                            .foregroundStyle(night.inkSoft)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if navigation.isNavigating, let error = navigation.error {
                    Text(error).font(.caption).foregroundStyle(night.inkSoft).lineLimit(2)
                }
            }
            Spacer(minLength: 0)
            if navigation.selectedRoute != nil {
                Image(systemName: "chevron.down")
                    .font(.footnote.weight(.bold))
                    .foregroundStyle(night.inkSoft)
                    .rotationEffect(.degrees(open ? 180 : 0))
                    .accessibilityHidden(true)
            }
        }
        .padding(.leading, 6)
        .padding(.trailing, 13)
        .padding(.vertical, 6)
        .frame(minHeight: Self.topKey)
        if let then {
            thenRow(then)
        }
        }
        .foregroundStyle(night.ink)
        .accessibilityElement(children: .contain)
    }

    /// The turn after the next one, when it comes soon after: a small arrow and its shield on a darker strip
    /// under the banner, so a quick pair of turns is never a surprise.
    private func thenRow(_ step: NavigationManeuver) -> some View {
        let night = self.night
        let signage = RoadSignage.read(step.instruction)
        return HStack(spacing: 8) {
            Text("Then")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(night.inkSoft)
            ManeuverGlyph(symbol: step.symbol, size: 15, weight: .bold)
                .frame(width: 22, height: 22)
            ForEach(signage.shields) { shield in
                RoadShieldView(shield: shield, height: 19)
            }
            Text(signage.line(for: step.instruction))
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.black.opacity(0.22))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Then \(step.instruction)")
        .accessibilityIdentifier("navigation.thenStep")
    }

    /// The step after the one the banner shows, when it is within about a mile of it.
    private func thenStep() -> NavigationManeuver? {
        guard let route = navigation.selectedRoute, let current = navigation.nextInstruction else { return nil }
        let progress = navigation.routeProgress ?? 0
        let steps = route.maneuvers
        guard let index = steps.indices.first(where: {
            steps[$0].meters >= max(8, progress - 12) && steps[$0].instruction == current
        }), index + 1 < steps.count else { return nil }
        let next = steps[index + 1]
        guard !next.instruction.isEmpty, next.meters - steps[index].meters <= 1_600 else { return nil }
        return next
    }

    /// The lanes before the turn, left to right: the ones that take it bright, the rest faint.
    private func laneRow(_ lanes: [NavigationLane]) -> some View {
        let night = self.night
        return HStack(spacing: 3) {
            ForEach(lanes) { lane in
                Image(systemName: lane.symbol)
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(lane.recommended ? night.ink : night.ink.opacity(0.32))
                    .frame(width: 28, height: 30)
                    .background(lane.recommended ? night.ink.opacity(0.16) : Color.clear,
                                in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
        }
        .padding(.top, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Lanes")
        .accessibilityValue(LaneGuidance.spoken(lanes))
        .accessibilityIdentifier("navigation.lanes")
    }

    private func instruction(hasFix: Bool) -> String {
        if navigation.hasArrived { return "You have arrived" }
        if navigation.isPaused { return "Guidance paused" }
        if navigation.isRerouting { return "Finding a new route" }
        if !hasFix { return "Waiting for GPS" }
        return navigation.nextInstruction ?? "Continue along the route"
    }

    /// Spoken name of the banner symbol. It matches the turn the text names.
    private func symbolDescription(_ symbol: String) -> String {
        switch symbol {
        case "flag.checkered": "Arrival"
        case "pause.fill": "Paused"
        case "arrow.triangle.2.circlepath": "Rerouting"
        case "location.magnifyingglass": "Checking your location"
        case "location.slash": "No GPS"
        default: ManeuverArt(symbol: symbol)?.spoken ?? "Straight ahead"
        }
    }

    private func maneuverSymbol(hasFix: Bool) -> String {
        if navigation.hasArrived { return "flag.checkered" }
        if navigation.isPaused { return "pause.fill" }
        if !hasFix { return "location.slash" }
        return navigation.nextManeuverSymbol ?? "arrow.up"
    }

    /// Shown only while there is an alert. With a distance it is the nearest alert on the road ahead.
    /// The full list and its sources open in a sheet.
    private func alertPill(_ first: NavigationAlert, meters: Double?) -> some View {
        let more = max(0, navigation.alerts.count - 1)
        // Within a car length or two the alert is here, and a distance would only flicker.
        let ahead = meters.flatMap { $0 >= 15 ? $0 : nil }
        // Large text gets a second line where the map has the room: not over the road while guiding.
        let lines = typeSize.isAccessibilitySize && !guiding ? 2 : 1
        return Button { modal = .alerts } label: {
            HStack(spacing: 7) {
                Image(systemName: first.mapSymbol)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(palette.signal)
                Text(first.title)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(palette.ink)
                    .lineLimit(lines)
                    // On its single line a long alert tightens a little before it is cut short.
                    .minimumScaleFactor(lines > 1 ? 1 : 0.8)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                if let ahead {
                    // The figure keeps its width: a long title gives way first.
                    Text(NavigationFormat.ahead(ahead))
                        .font(CockpitType.unit(.footnote))
                        .foregroundStyle(palette.signal)
                        .lineLimit(1)
                        .fixedSize()
                }
                if more > 0 {
                    Text("+\(more.formatted())")
                        .font(CockpitType.unit(.caption))
                        .foregroundStyle(palette.inkSoft)
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, lines > 1 ? 6 : 0)
            .frame(minHeight: 34)
            .floatingSurface(cornerRadius: 17)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(more > 0
            ? "\(first.title) and \(more.formatted()) more \(more == 1 ? "alert" : "alerts")" : first.title)
        .accessibilityValue(ahead.map(NavigationFormat.spokenAhead) ?? "")
        .accessibilityHint("Shows alerts and their sources")
        .accessibilityIdentifier("navigation.alerts")
    }

    // MARK: Bottom zone

    /// Speed on the left, camera keys on the right. Both clear the Apple Maps mark and Legal.
    private var bottomZone: some View {
        HStack(alignment: .bottom, spacing: 8) {
            // The camera keys stay outside the clock that ages the speed readout. Inside it the Layers
            // menu was rebuilt every second while it was open, and a tap on one of its rows could miss.
            mapRail
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { hud.rail = $0 }
            Spacer(minLength: 0)
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let usable = navigation.displayPosition(at: context.date)
                let connected = MapVehicleConnection.isConnected(carName: drive.vehicle.connectedName)
                let showSpeed = MapHUDPolicy.showsSpeed(activeGuidance: activeGuidance, connected: connected, hidden: hudHidden)
                VStack(alignment: .trailing, spacing: 8) {
                    if requiresLocation { locationControl }
                    if showSpeed || signLimit(usable) != nil {
                        speedChip(usable, showSpeed: showSpeed)
                            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { hud.speed = $0 }
                            .onDisappear { hud.speed = nil }
                    }
                }
            }
        }
        .padding(.bottom, 6)
    }

    /// The number for the speed limit sign, or nil for no sign at all. Only a posted US limit gets one:
    /// an inventory reference or an odd value shows nothing here, and stays a labelled row in the coverage sheet.
    private func signLimit(_ usable: NavigationPosition?) -> Int? {
        guard usable != nil else { return nil }
        return navigation.speedLimit?.signMPH
    }

    private func speedChip(_ usable: NavigationPosition?, showSpeed: Bool) -> some View {
            HStack(alignment: .center, spacing: 9) {
                if showSpeed { MapSpeedGauge(speedMPS: usable?.speedMPS, compact: guiding) }

                if let limit = signLimit(usable) {
                    Button { modal = .coverage } label: { PostedLimitSign(mph: limit) }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("navigation.speedLimit")
                }
            }
            .padding(.horizontal, guiding ? 6 : 8)
            .padding(.vertical, guiding ? 4 : 6)
            .floatingSurface(cornerRadius: guiding ? 15 : 18)
            // A corner readout: large text makes its digits larger, but it stays a corner readout.
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    /// Camera keys. Recentre is always here. North up and the route overview appear only
    /// while they have something to do.
    private var mapRail: some View {
        let turn = abs(bearing.truncatingRemainder(dividingBy: 360))
        let offNorth = min(turn, 360 - turn) >= 2
        return VStack(spacing: 2) {
            if offNorth && cameraMode != .follow {
                MapRailButton(label: "North up", id: "navigation.compass", symbol: "location.north.line",
                              rotation: -bearing, action: faceNorth)
            }

            if navigation.selectedRoute != nil {
                MapRailButton(label: cameraMode == .overview ? "Follow route" : "Route overview",
                              id: "navigation.overview", symbol: "point.topleft.down.to.point.bottomright.curvepath",
                              tone: cameraMode == .overview ? .lit : .idle) {
                    setCamera(cameraMode == .overview ? .follow : .overview)
                }
            }

            // While a route is driven the rail is the two camera keys. The map style is in More then.
            if !guiding { layersMenu }

            // Recentre calls for attention once the driver has dragged the camera off the car.
            MapRailButton(label: "Follow my location", id: "navigation.follow",
                          symbol: cameraMode == .follow ? "location.fill" : "location",
                          tone: cameraMode == .follow ? .lit : (cameraMode == .browse ? .call : .idle),
                          value: cameraMode == .follow ? "Following" : "Not following") {
                if navigation.locationAuthorization == .notDetermined { navigation.requestLocationAccess() }
                setCamera(.follow)
            }
        }
        .padding(3)
        .floatingSurface(cornerRadius: 17)
        .accessibilityElement(children: .contain)
    }

    private var requiresLocation: Bool {
        switch navigation.locationAuthorization {
        case .authorizedWhenInUse, .authorizedAlways: !navigation.isPreciseLocation
        default: true
        }
    }

    private var locationControl: some View {
        let title: String = switch navigation.locationAuthorization {
        case .notDetermined: "Enable live location"
        case .authorizedWhenInUse, .authorizedAlways: "Turn on Precise Location"
        default: "Open location settings"
        }
        return Button {
            if navigation.locationAuthorization == .notDetermined {
                navigation.requestLocationAccess()
            } else if let url = URL(string: UIApplication.openSettingsURLString) {
                openURL(url)
            }
        } label: {
            Label(title, systemImage: "location.slash")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(palette.ink)
                .padding(.horizontal, 13)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .floatingSurface(cornerRadius: 22)
        .accessibilityIdentifier("navigation.permission")
    }

    // MARK: Floating trip summary

    /// While driving a route: when and how far, then pause and End, on one line. At large text the figures
    /// take the lines above the keys. The metrics carry the bar's padding inside their own element, so the
    /// bar's accessibility frame starts at the glass edge. Voice is in More.
    /// Pause, End and Add stop show when the bar is swiped up, and always while paused or arrived, where
    /// Resume or End is the next thing the driver needs.
    private var tripControlsShown: Bool {
        tripControlsOpen || tripControlsPinned
    }

    /// Paused or arrived, the keys stay out whatever the finger does.
    private var tripControlsPinned: Bool { navigation.isPaused || navigation.hasArrived }

    /// How much of the keys shows mid-drag, stretched a little past fully out.
    private var tripReveal: CGFloat {
        let full = max(44, tripControlsHeight)
        return SheetPhysics.rubberBand((tripControlsOpen ? full : 0) - tripDrag, lower: 0, upper: full)
    }

    private func guidanceBar(metricsCap: CGFloat?) -> some View {
        let metrics = TimelineView(.periodic(from: .now, by: 2)) { context in
            arrivalMetrics(hasFix: navigation.displayPosition(at: context.date) != nil, slim: metricsCap == nil)
        }
        return VStack(spacing: 0) {
            tripHandle
            if let metricsCap {
                ScrollView {
                    metrics.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { tripMetricsHeight = $0 }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(height: min(metricsCap, max(44, tripMetricsHeight)))
            } else {
                metrics
            }
            if tripControlsShown || (!tripControlsPinned && tripDrag < -1) {
                tripControls
                    .padding(.horizontal, 14)
                    .padding(.top, 4)
                    .padding(.bottom, 14)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { value in
                        if tripDrag == 0 { tripControlsHeight = value }
                    }
                    // While a finger drags the bar, the keys show as far as it has pulled them.
                    .frame(height: tripDrag == 0 || tripControlsPinned ? nil : max(0, tripReveal), alignment: .top)
                    .clipped()
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        // Swipe up for the keys, down to tuck them away again. The keys follow the finger and land open or
        // shut by the same rules as every sheet in the app.
        .gesture(SheetPan(listScrolls: true, changed: { travel in
            if !tripControlsPinned { tripDrag = travel }
        }, ended: { travel, speed in
            guard !tripControlsPinned else { return }
            let full = max(44, tripControlsHeight)
            let shown = SheetPhysics.rubberBand((tripControlsOpen ? full : 0) - travel, lower: 0, upper: full)
            let open = SheetPhysics.landing(height: shown, velocity: -speed, stops: [0, full]) == 1
            withAnimation(reduceMotion ? nil : SheetPhysics.spring(from: shown, to: open ? full : 0, velocity: -speed)) {
                tripControlsOpen = open
                tripDrag = 0
            }
        }))
        .sheet(isPresented: $addingStop) {
            AddStopSheet(navigation: navigation, saved: saved, along: alongRoute) { navigation.addStop($0, afterDestination: $1) }
        }
        .modifier(ShareETASheet(navigation: navigation))
        .onChange(of: navigation.isNavigating) { _, guiding in
            if !guiding { tripControlsOpen = false }
        }
    }

    /// The grabber on top of the bar. A tap opens or tucks the keys, for anyone who does not swipe.
    private var tripHandle: some View {
        Button {
            withAnimation(reduceMotion ? nil : Self.panelSpring) { tripControlsOpen.toggle() }
        } label: {
            Capsule().fill(palette.inkSoft.opacity(0.55)).frame(width: 36, height: 5)
                .frame(maxWidth: .infinity).frame(height: 18).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(tripControlsShown ? "Hide trip controls" : "Show trip controls")
        .accessibilityHint("Pause, End, Share ETA and Add stop")
        .accessibilityIdentifier("navigation.tripHandle")
    }

    /// Add stop takes the width, Pause and End sit beside it as the same two square keys as before.
    private var tripControls: some View {
        HStack(spacing: 10) {
            if navigation.canAddStop && !navigation.hasArrived {
                Button { addingStop = true } label: {
                    Label("Add stop", systemImage: "plus")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(palette.ink)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(palette.well, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Search for a place to drive through on the way.")
                .accessibilityIdentifier("navigation.tripAddStop")
            } else {
                Spacer(minLength: 0)
            }
            if !navigation.hasArrived { shareControl }
            if !navigation.hasArrived { pauseControl }
            endControl
        }
    }

    /// Share ETA: the arrival and a map link through the share sheet. Once sent, the key turns green when the
    /// arrival has moved enough to send a new time.
    private var shareControl: some View {
        let stale = ShareETA.shared.needsUpdate(arrival: navigation.estimatedArrival, destination: navigation.destination?.title)
        return Button { ShareETA.shared.ask() } label: {
            Image(systemName: "square.and.arrow.up")
                .font(.callout.weight(.semibold))
                .foregroundStyle(stale ? palette.surface : palette.ink)
                .frame(width: 44, height: 44)
                .background(stale ? Self.aheadGreen : palette.well, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(stale ? "Share updated ETA" : "Share ETA")
        .accessibilityIdentifier("navigation.shareETA")
    }

    /// Time left in large type, with the arrival time and the distance left on the line under it. Paused,
    /// the estimate is held, since the car is not following the route. `slim` is the one-line bar, where
    /// the figures share the line with the keys.
    private func arrivalMetrics(hasFix: Bool, slim: Bool) -> some View {
        let current = tripIsCurrent(hasFix: hasFix)
        let lead: String = if navigation.hasArrived {
            "Arrived"
        } else if navigation.isPaused {
            "Paused"
        } else if !current {
            "Updating"
        } else {
            navigation.timeRemaining.map(Self.timeLeft) ?? TelemetryFormat.blank
        }
        let time = current ? navigation.estimatedArrival.map { $0.formatted(date: .omitted, time: .shortened) } : nil
        let distance = current ? navigation.distanceRemaining.map(NavigationFormat.distance) : nil
        // Apple's live times say how much traffic adds, from a minute. It has its own amber chip above the figures.
        let traffic = current && !navigation.hasArrived ? navigation.trafficDelay.map { "+\(Self.timeLeft($0)) traffic" } : nil
        // How the arrival stands against the first estimate gets a chip of its own beside it, so the two never
        // take turns in one place.
        let plan: (text: String, early: Bool)? = current && !navigation.hasArrived
            ? navigation.planDifference.map { gap -> (text: String, early: Bool) in
                let minutes = TripRouteReport.minutes(gap)
                return (gap < 0 ? "\(minutes) min early" : "\(minutes) min late", gap < 0)
            } : nil
        let spokenTime = [time.map { "arriving at \($0)" }, traffic.map { "including \($0.dropFirst())" }, plan?.text]
            .compactMap { $0 }.joined(separator: ", ")
        let spokenDistance = distance.map { "\($0) to go" }
        let spoken = [lead == "Arrived" || lead == "Paused" || lead == "Updating" ? lead : "\(lead) left",
                      spokenTime.isEmpty ? nil : spokenTime, spokenDistance].compactMap { $0 }.joined(separator: ", ")
        // Arrival and distance share a line while they fit. Beside the keys the word Arrive gives way
        // first. At large text each takes its own line rather than breaking at the separator.
        let detailLines: [String] = [time.map { "Arrive \($0)" }, distance, traffic, plan?.text].compactMap { $0 }
        let detail = detailLines.joined(separator: "  ·  ")
        let short = [time, distance].compactMap { $0 }.joined(separator: "  ·  ")
        // Arrived, paused or waiting for a fix, there are no live figures. The bar says so once, in words.
        let figures = current && !navigation.hasArrived
        let noteText: String = navigation.hasArrived ? (navigation.destination?.title ?? "Destination")
            : (navigation.isPaused ? "Arrival and distance are held" : "Arrival and distance will return shortly")
        let note: String? = figures || typeSize.isAccessibilitySize ? nil : noteText
        if slim && figures {
            // Three figures side by side in large type, as a driver reads them at a glance: arrival, time left
            // and distance left. The values speak for themselves, so there are no words under them. Traffic and
            // early or late sit in two separate chips on one line above, only when there is something to say.
            return AnyView(VStack(spacing: 6) {
                if traffic != nil || plan != nil {
                    HStack(spacing: 8) {
                        if let traffic {
                            tripChip(traffic, symbol: "car.2.fill", tint: Self.trafficAmber)
                                .accessibilityIdentifier("navigation.trafficChip")
                        }
                        Spacer(minLength: 0)
                        if let plan {
                            tripChip(plan.text, symbol: plan.early ? "checkmark.circle.fill" : "clock.fill",
                                     tint: plan.early ? Self.aheadGreen : palette.inkSoft)
                                .accessibilityIdentifier("navigation.planChip")
                        }
                    }
                    .padding(.horizontal, 4)
                    .transition(.opacity)
                }
                HStack(alignment: .center, spacing: 0) {
                    tripFigure(time ?? TelemetryFormat.blank)
                    figureDivider
                    tripFigure(lead)
                    figureDivider
                    tripFigure(distance ?? TelemetryFormat.blank)
                }
                .padding(.horizontal, 4)
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.35), value: traffic != nil || plan != nil)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 12)
            .padding(.top, 2)
            .padding(.bottom, tripControlsShown ? 6 : 14)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Arrival")
            .accessibilityValue(spoken)
            .accessibilityIdentifier("navigation.arrival"))
        }
        return AnyView(VStack(alignment: .leading, spacing: 2) {
            Text(lead)
                .font(.title3.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(traffic == nil ? palette.ink : Self.trafficAmber)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            if let note {
                Text(note)
                    .font(.caption)
                    .foregroundStyle(palette.inkSoft)
                    .lineLimit(2)
            } else if !detail.isEmpty {
                ViewThatFits(in: .horizontal) {
                    Text(detail).lineLimit(1)
                    if slim {
                        Text(short).lineLimit(1).minimumScaleFactor(0.75)
                    } else {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(detailLines, id: \.self) { line in
                                Text(line).lineLimit(1).minimumScaleFactor(0.7)
                            }
                        }
                    }
                }
                .font(.subheadline)
                .monospacedDigit()
                .foregroundStyle(palette.inkSoft)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, 14)
        .padding(.trailing, 14)
        .padding(.top, slim ? 10 : 12)
        .padding(.bottom, slim ? 10 : 0)
        // The keys are 48 pt: the bar keeps their height with the same room above and below.
        .frame(minHeight: slim ? 68 : nil)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Arrival")
        .accessibilityValue(spoken)
        .accessibilityIdentifier("navigation.arrival"))
    }

    /// Apple Maps' traffic yellow, readable on the dark glass.
    static let trafficAmber = Color(red: 1, green: 0.78, blue: 0.22)
    /// Ahead of the first estimate: a calm green, readable on the dark glass.
    static let aheadGreen = Color(red: 0.33, green: 0.86, blue: 0.47)

    /// One trip figure: the number in big rounded type with its unit smaller and quieter beside it, as in
    /// Apple Maps, so the three figures read at a glance and never run edge to edge.
    private func tripFigure(_ value: String) -> some View {
        let parts = Self.figureParts(value)
        var figure = Text(parts.number).font(.system(.title2, design: .rounded, weight: .bold)).foregroundStyle(palette.ink)
        if let unit = parts.unit {
            figure = figure + Text(" " + unit).font(.system(.subheadline, design: .rounded, weight: .semibold))
                .foregroundStyle(palette.inkSoft)
        }
        return figure
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .frame(maxWidth: .infinity)
            .contentTransition(.numericText())
    }

    /// "8:49 AM" is 8:49 and AM, "43.0 mi" is 43.0 and mi. Anything else ("1 h 5 min", "Paused") stays whole.
    static func figureParts(_ value: String) -> (number: String, unit: String?) {
        let pieces = value.split(separator: " ")
        guard pieces.count == 2, pieces[0].allSatisfy({ $0.isNumber || ":.,".contains($0) }),
              pieces[1].allSatisfy(\.isLetter) else { return (value, nil) }
        return (String(pieces[0]), String(pieces[1]))
    }

    /// A faint hairline between two trip figures, so each stands in its own space.
    private var figureDivider: some View {
        Rectangle().fill(palette.hairline).frame(width: 1, height: 22).accessibilityHidden(true)
    }

    /// One short fact about the arrival: a symbol and a few words on a tinted capsule.
    private func tripChip(_ text: String, symbol: String, tint: Color) -> some View {
        Label(text, systemImage: symbol)
            .font(.footnote.weight(.semibold))
            .monospacedDigit()
            .foregroundStyle(tint)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(tint.opacity(0.16), in: Capsule())
    }

    /// Whether the route's arrival, time and distance describe the car now: not rerouting or paused, and a
    /// fresh fix (or the trip is over). Otherwise they are the last known values and are not shown as current.
    private func tripIsCurrent(hasFix: Bool) -> Bool {
        !navigation.isRerouting && !navigation.isPaused && (hasFix || navigation.hasArrived)
    }

    /// Pause holds guidance where it is: no turns, no voice and no reroute while the driver leaves
    /// the route on purpose. Resume picks the route up from the car's place.
    private var pauseControl: some View {
        let paused = navigation.isPaused
        return Button {
            if paused { navigation.resumeGuidance() } else { navigation.pauseGuidance() }
        } label: {
            // Resume is the one filled key while paused, in ink rather than red, so it never reads as End.
            Label(paused ? "Resume" : "Pause", systemImage: paused ? "play.fill" : "pause.fill")
                .labelStyle(.iconOnly)
                .font(.callout.weight(.semibold))
                .foregroundStyle(paused ? palette.surface : palette.ink)
                .frame(width: 44, height: 44)
                .background(paused ? palette.ink : palette.well,
                            in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(paused ? "Resume guidance" : "Pause guidance")
        .accessibilityIdentifier("navigation.pause")
    }

    private var endControl: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return Button {
            if navigation.hasArrived { endNavigation() }
            else { confirmingEnd = true }
        } label: {
            Label("End", systemImage: "stop.fill")
                .labelStyle(.iconOnly)
                .font(.callout.weight(.bold))
                .foregroundStyle(palette.signal)
                .frame(width: 44, height: 44)
                .background(palette.well, in: shape)
                .overlay {
                    shape
                        .strokeBorder(palette.signal.opacity(0.6), lineWidth: 1.5)
                        .allowsHitTesting(false)
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("End")
        .accessibilityIdentifier("navigation.end")
    }

    // MARK: Route preview

    /// From and to, with the stops between and Add Stop under them, on one card like Apple's Directions.
    /// The routes themselves page under it, pinned with Start (`routePager`); each is also a bubble on the map.
    @ViewBuilder private var routeChoices: some View {
        routeStops
    }

    /// The stops on the way, each with a key that takes it off, then Add stop.
    @ViewBuilder private var routeStops: some View {
        VStack(alignment: .leading, spacing: 0) {
            waypointRow(symbol: "location.fill", tint: Color(red: 0.13, green: 0.47, blue: 1), title: "My Location")
            ForEach(Array(navigation.stops.enumerated()), id: \.element.id) { index, stop in
                waypointRule
                HStack(spacing: 12) {
                    Text("\(index + 1)")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(palette.onSignal)
                        .frame(width: 30, height: 30)
                        .background(palette.signalFill, in: Circle())
                        .accessibilityHidden(true)
                    Text(stop.title)
                        .font(.body.weight(.medium))
                        .foregroundStyle(palette.ink)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Button { navigation.removeStop(stop) } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.title3)
                            .foregroundStyle(palette.inkFaint)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Remove stop \(stop.title)")
                    .accessibilityIdentifier("navigation.stop.remove.\(index)")
                }
                .frame(minHeight: 50)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("navigation.stop.\(index)")
            }
            if let destination = navigation.destination {
                waypointRule
                waypointRow(symbol: navigation.destination?.mapItem.pointOfInterestCategory
                                .map { NearbyLook.look(for: $0).symbol } ?? "mappin",
                            tint: navigation.destination?.mapItem.pointOfInterestCategory
                                .map { NearbyLook.look(for: $0).tint } ?? palette.signalFill,
                            title: destination.title)
            }
            if navigation.canAddStop {
                waypointRule
                Button { addingStop = true } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "plus")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.white)
                            .frame(width: 30, height: 30)
                            .background(Color(red: 0.13, green: 0.47, blue: 1), in: Circle())
                        Text("Add Stop")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(Color(red: 0.35, green: 0.62, blue: 1))
                        Spacer(minLength: 0)
                    }
                    .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Add stop")
                .accessibilityHint("Search for a place to drive through on the way.")
                .accessibilityIdentifier("navigation.addStop")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 4)
        .background(palette.well, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .sheet(isPresented: $addingStop) {
            AddStopSheet(navigation: navigation, saved: saved, along: alongRoute) { navigation.addStop($0, afterDestination: $1) }
        }
        .modifier(ShareETASheet(navigation: navigation))
    }

    private func waypointRow(symbol: String, tint: Color, title: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.subheadline.weight(.bold))
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(tint.gradient, in: Circle())
                .accessibilityHidden(true)
            Text(title)
                .font(.body.weight(.medium))
                .foregroundStyle(palette.ink)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .frame(minHeight: 50)
        .accessibilityElement(children: .combine)
    }

    private var waypointRule: some View {
        Rectangle().fill(palette.hairline).frame(height: 1).padding(.leading, 42)
    }

    /// The open route options, then Route options and Start: pinned under the scrolling routes, so both
    /// switches and Start stay in reach however tall the place above them grows.
    private var routeActions: some View {
        VStack(spacing: 8) {
            // Stays in place while routes are recalculated, so both preferences can be set in a row.
            if showsRouteOptions { routeOptions }
            HStack(spacing: 8) {
                routeOptionsKey(symbolOnly: typeSize.isAccessibilitySize)
                Spacer(minLength: 0)
                if navigation.routes.count > 1 { pageDots }
            }
            routePager
        }
    }

    /// One card per route, paged sideways like Apple's: the big drive time, arrival and distance, what kind of
    /// route it is. The card on screen is the chosen route, and choosing a bubble on the map turns to its card.
    /// Start stays put on the right while the cards move under it.
    private var routePager: some View {
        let start = Button {
            navigation.startNavigation()
        } label: {
            Text("GO")
                .font(.system(size: 26, weight: .heavy, design: .rounded))
                .foregroundStyle(palette.onSignal)
                .frame(width: 86, height: 86)
                .background(palette.signalFill.gradient, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .buttonStyle(.plain)
        .opacity(navigation.selectedRoute == nil ? 0 : navigation.isRouting ? 0.45 : 1)
        .disabled(navigation.selectedRoute == nil || navigation.isRouting)
        .accessibilityLabel("Start guidance")
        .accessibilityIdentifier("navigation.start")
        return ZStack(alignment: .trailing) {
            if navigation.routes.isEmpty && navigation.isRouting { RouteCardPlaceholder(palette: palette) }
            ScrollView(.horizontal) {
                HStack(spacing: 10) {
                    ForEach(navigation.routes) { route in
                        routeButton(route)
                            .containerRelativeFrame(.horizontal)
                            .id(route.id)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollIndicators(.hidden)
            .scrollTargetBehavior(.viewAligned)
            .scrollPosition(id: Binding(get: { navigation.selectedRoute?.id }, set: { id in
                guard let id, id != navigation.selectedRoute?.id,
                      let route = navigation.routes.first(where: { $0.id == id }) else { return }
                navigation.selectRoute(route)
            }))
            .scrollDisabled(navigation.routes.count < 2)
            start.padding(.trailing, 14)
        }
    }

    private var pageDots: some View {
        HStack(spacing: 7) {
            ForEach(navigation.routes) { route in
                Circle()
                    .fill(route.id == navigation.selectedRoute?.id ? palette.ink : palette.inkFaint)
                    .frame(width: 7, height: 7)
            }
        }
        .padding(.trailing, 6)
        .accessibilityHidden(true)
    }

    /// Words under the chosen route when a preference costs time: "A faster route is available with tolls."
    private func fasterNote(for route: DrivingRoute) -> String? {
        let faster = { (seconds: TimeInterval) in seconds < route.expectedTravelTime - 60 }
        // A faster route that Avoid tolls or Avoid highways left out.
        if let hidden = navigation.fasterAvoided, faster(hidden.seconds) {
            return hidden.tolls ? "A faster route is available with tolls." : "A faster route is available with highways."
        }
        if navigation.avoidTolls, !route.hasTolls,
           navigation.routes.contains(where: { $0.hasTolls && faster($0.expectedTravelTime) }) {
            return "A faster route is available with tolls."
        }
        if navigation.avoidHighways, !route.hasHighways,
           navigation.routes.contains(where: { $0.hasHighways && faster($0.expectedTravelTime) }) {
            return "A faster route is available with highways."
        }
        return nil
    }

    private func routeButton(_ route: DrivingRoute) -> some View {
        let selected = route.id == navigation.selectedRoute?.id
        let warning = navigation.routeAvoidanceWarning(for: route)
        let note = selected ? fasterNote(for: route) : nil
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        let fastest = navigation.routes.count > 1
            && navigation.routes.min(by: { $0.expectedTravelTime < $1.expectedTravelTime })?.id == route.id
        let traffic = navigation.trafficDelay(for: route).map { ", including \(Self.timeLeft($0)) of traffic" } ?? ""
        let arrival = Date().addingTimeInterval(route.expectedTravelTime).formatted(date: .omitted, time: .shortened)
        let tollCost: String = navigation.routeTolls[route.id]?.costText.map { " " + $0 } ?? ""
        let tollWords: String = route.hasTolls ? ", tolls" + tollCost : ""
        let summary = "\(route.isUsual ? "Your route, " : "")\(fastest ? "Fastest, " : "")\(route.name), \(TelemetryFormat.duration(route.expectedTravelTime))\(traffic), arrive \(arrival), \(TelemetryFormat.distance(route.distance)) miles\(tollWords)"
        return Button { navigation.selectRoute(route) } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(RouteCallout.shortTime(route.expectedTravelTime))
                    .font(.system(size: 30, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(palette.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                // The clock time this route gets you there, kept current while the routes are on screen.
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    Text("\(context.date.addingTimeInterval(route.expectedTravelTime).formatted(date: .omitted, time: .shortened)) ETA · \(TelemetryFormat.distance(route.distance)) mi")
                        .font(.body.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(palette.inkSoft)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .accessibilityIdentifier("navigation.routeArrival")
                }
                HStack(spacing: 8) {
                    if route.isUsual {
                        // The way the driver usually goes, learned from their trips.
                        Label("Your route", systemImage: "person.crop.circle.badge.checkmark")
                            .foregroundStyle(Color(red: 0.4, green: 0.65, blue: 1))
                            .accessibilityIdentifier("navigation.usualRoute")
                    } else if fastest {
                        Label("Fastest", systemImage: "bolt.fill")
                            .foregroundStyle(Self.aheadGreen)
                    } else {
                        Text("via \(route.name)")
                            .foregroundStyle(palette.inkSoft)
                    }
                    if route.hasTolls {
                        Text(navigation.routeTolls[route.id]?.costText.map { "\($0) tolls" } ?? "$ Tolls")
                            .font(.caption.weight(.heavy))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color(red: 0.2, green: 0.7, blue: 0.35), in: Capsule())
                    }
                    if let traffic = navigation.trafficDelay(for: route) {
                        Text("\(Self.timeLeft(traffic)) traffic")
                            .foregroundStyle(Self.trafficAmber)
                    }
                }
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                if let text = note ?? (selected ? warning : nil) {
                    Label(text, systemImage: "exclamationmark.circle.fill")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(palette.inkSoft)
                        .symbolRenderingMode(.multicolor)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 4)
                        .accessibilityIdentifier(note == nil ? "navigation.routeWarning" : "navigation.fasterNote")
                }
            }
            .padding(.leading, 16)
            // Room on the right for Start, which stays over the cards.
            .padding(.trailing, 112)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity, minHeight: 116, alignment: .leading)
            .background(palette.well, in: shape)
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(warning.map { "\(summary). \($0)" } ?? summary)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("navigation.route.\(route.name)")
    }

    private var avoidanceSummary: String {
        switch (navigation.avoidHighways, navigation.avoidTolls) {
        case (true, true): "Avoid highways, tolls"
        case (true, false): "Avoid highways"
        case (false, true): "Avoid tolls"
        case (false, false): "No preferences"
        }
    }

    /// Opens the two route preferences: a small capsule that names what is set, like Apple's Avoid Tolls tag.
    private func routeOptionsKey(symbolOnly: Bool) -> some View {
        let active = navigation.avoidHighways || navigation.avoidTolls
        return Button {
            withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) { showsRouteOptions.toggle() }
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "slider.horizontal.3")
                    .font(.subheadline.weight(.semibold))
                if !symbolOnly {
                    Text(avoidanceSummary)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                }
                Image(systemName: "chevron.up")
                    .font(.caption2.weight(.bold))
                    .rotationEffect(.degrees(showsRouteOptions ? 180 : 0))
            }
            .foregroundStyle(active ? Color.white : palette.ink)
            .padding(.horizontal, 13)
            .frame(minHeight: 36)
            .background(active ? Color(red: 0.13, green: 0.47, blue: 1).opacity(0.85) : palette.well, in: Capsule())
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Route options")
        .accessibilityValue("\(avoidanceSummary), \(showsRouteOptions ? "expanded" : "collapsed")")
        .accessibilityIdentifier("navigation.routeOptions")
    }

    /// The two preferences for the route on screen. They start from the defaults in Settings, and changing
    /// one asks Apple Maps for new directions.
    private var routeOptions: some View {
        VStack(alignment: .leading, spacing: 0) {
            Toggle("Avoid highways", isOn: Binding(get: { navigation.avoidHighways },
                                                   set: { navigation.avoidHighways = $0 }))
                .frame(minHeight: 44)
                .accessibilityIdentifier("navigation.avoidHighways")
            InstrumentRule()
            Toggle("Avoid tolls", isOn: Binding(get: { navigation.avoidTolls },
                                                set: { navigation.avoidTolls = $0 }))
                .frame(minHeight: 44)
                .accessibilityIdentifier("navigation.avoidTolls")

        }
        .font(.subheadline.weight(.medium))
        .foregroundStyle(palette.ink)
        .padding(.horizontal, 13)
        .padding(.vertical, 2)
        .background(palette.well, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    // MARK: State

    /// A tapped place takes the drawer. One of the driver's saved places opens on its routes, with its details
    /// under them. Any other place opens on its card, with the best route drawn and its drive time on
    /// Directions. A place picked to fill Home, Work or a new saved place goes to its editor.
    private func pickPlace(_ place: NavigationPlace) {
        guard !activeGuidance else { return }
        if pendingReplacement != nil || pendingKind != nil { chooseDestination(place); return }
        showPlace(place, stage: savedMatch(for: place) == nil ? .info : .route, remember: true)
    }

    /// A business or landmark tapped on the map: its card, with the best route drawn. It joins the recents
    /// only when Directions is pressed, so looking around the map leaves no trail.
    private func pickMapPlace(_ item: MKMapItem) {
        guard !guiding, !hudHidden, modal == nil else { return }
        let place = NavigationPlace(item)
        if pendingReplacement != nil || pendingKind != nil { chooseDestination(place); return }
        showPlace(place, stage: .info, remember: false)
    }

    /// Puts a place in the drawer and asks for its routes at once, so the drive time and the best route are
    /// there before any key is pressed.
    private func showPlace(_ place: NavigationPlace, stage: PlaceStage, remember: Bool) {
        if remember { saved.remember(SavedPlace(place)) }
        searchFocused = false
        query = ""
        nextModal = nil; modal = nil
        showsRouteOptions = false
        cameFromCard = false
        applyRouteDefaults()
        withAnimation(reduceMotion ? nil : Self.panelSpring) {
            panelPin = nil
            drawerDetent = .compact
            placeStage = stage
        }
        navigation.route(to: place)
    }

    /// Directions on the card: the same drawer turns to the routes, the route options and Start.
    private func showRoutes() {
        guard let place = navigation.destination else { return }
        saved.remember(SavedPlace(place))
        // The route failed or never came: ask again instead of opening on nothing.
        if navigation.routes.isEmpty && !navigation.isRouting { navigation.route(to: place) }
        withAnimation(reduceMotion ? nil : Self.panelSpring) {
            cameFromCard = true
            placeStage = .route
            drawerDetent = .compact
        }
    }

    /// Back from the routes to the place's card. The chosen route stays on the map.
    private func showCard() {
        withAnimation(reduceMotion ? nil : Self.panelSpring) {
            showsRouteOptions = false
            cameFromCard = false
            placeStage = .info
            drawerDetent = .compact
        }
    }

    /// Closes the place: its route leaves the map, and Search and Your places return.
    private func closePlace() {
        placeTucked = false
        withAnimation(reduceMotion ? nil : Self.panelSpring) {
            showsRouteOptions = false
            drawerDetent = .compact
            navigation.clearRoute()
        }
        // What the panel said about the route goes with it, so no alert follows the close.
        navigation.clearError()
        // Over a nearby search the map goes back to the found places, and the drawer to their list.
        if nearby.list != nil { frameNearby() } else { setCamera(.follow) }
    }

    /// Runs a search around the driver: its places take the drawer and stand on the map as pins.
    private func searchNearby(_ topic: NearbyTopic) {
        guard !activeGuidance else { return }
        searchFocused = false
        query = ""
        withAnimation(reduceMotion ? nil : Self.panelSpring) {
            showsRouteOptions = false
            panelPin = nil
            drawerDetent = .compact
        }
        nearby.open(topic, near: navigation.searchCoordinate)
    }

    /// One of the found places: its card takes the drawer, and closing the card returns to the list. A place
    /// picked to fill Home, Work or a new saved place goes to its editor.
    private func pickNearby(_ result: NearbyResult) {
        guard !activeGuidance, !hudHidden else { return }
        if pendingReplacement != nil || pendingKind != nil { chooseDestination(result.place); return }
        showPlace(result.place, stage: .info, remember: false)
    }

    /// Closes the nearby search: its pins leave the map, and Search and Your places return.
    private func closeNearby() {
        nearby.closeList()
        nearbyFit = nil
        withAnimation(reduceMotion ? nil : Self.panelSpring) { drawerDetent = .compact }
        setCamera(.follow)
    }

    /// Frames the found places and the car. The map is the driver's from there on.
    private func frameNearby() {
        cameraMode = .browse
        nearbyFit = UUID()
    }

    /// A pin's details take the drawer. While a route is driven the drawer is the trip bar, so they open as
    /// a sheet instead.
    private func showPin(_ pin: MapPinSelection) {
        guard !hudHidden else { return }
        if guiding { modal = .pin(pin); return }
        searchFocused = false
        nextModal = nil; modal = nil
        withAnimation(reduceMotion ? nil : Self.panelSpring) {
            showsRouteOptions = false
            drawerDetent = .compact
            panelPin = pin
        }
    }

    /// Closes the pin's details. A dropped pin leaves the map with them; the parked car stays, where a tap
    /// opens it again.
    private func closePin() {
        placeTucked = false
        withAnimation(reduceMotion ? nil : Self.panelSpring) {
            if let pin = panelPin, pin.kind != .parked, droppedPin?.id == pin.id { droppedPin = nil }
            panelPin = nil
            drawerDetent = .compact
        }
    }

    /// Every new destination starts from the route preferences in Settings. Route options change them for
    /// the route on screen only.
    private func applyRouteDefaults() {
        guard !navigation.isNavigating else { return }
        // The place on screen is being replaced: its routes are not asked for again with the new preferences.
        if navigation.destination != nil { navigation.clearRoute() }
        if navigation.avoidHighways != defaultAvoidHighways { navigation.avoidHighways = defaultAvoidHighways }
        if navigation.avoidTolls != defaultAvoidTolls { navigation.avoidTolls = defaultAvoidTolls }
    }

    /// A route error is said in words in the open place's own panel, so it raises no alert there.
    private var routeErrorInPanel: Bool { previewing && shownPin == nil }

    /// Asks Apple for what the chosen place's pick did not carry: its category, phone and website. A search
    /// result and a place tapped on the map already have them. Home, Work and Family are the driver's own
    /// names for a place, so Apple is not asked about those.
    private func lookUpPlace() async {
        placeDetails = nil
        guard let place = navigation.destination, !guiding, !Self.seededDestination else { return }
        let known = PlaceCardContent(place)
        guard known.named, known.dialURL == nil, known.webURL == nil else { return }
        if let match = savedMatch(for: place), match.kind != .favorite { return }
        let point = place.mapItem.placemark.coordinate
        let found = await navigation.placeDetails(name: place.mapItem.name, address: known.address,
                                                  latitude: point.latitude, longitude: point.longitude)
        if !Task.isCancelled { placeDetails = found }
    }

    /// The saved place a picked place is: the same name within 20 m.
    private func savedMatch(for place: NavigationPlace) -> SavedPlace? {
        let point = place.mapItem.placemark.coordinate
        return saved.places.first {
            $0.name.localizedCaseInsensitiveCompare(place.title) == .orderedSame
                && Geo.distance($0.latitude, $0.longitude, point.latitude, point.longitude) < 20
        }
    }

    private func routeFromTrips() {
        guard let place = router?.takeDestination() else { return }
        pendingKind = nil; pendingReplacement = nil; nextModal = nil; modal = nil
        chooseDestination(place)
    }

    /// Opens the place's trips in the Trips tab. The place stays in the Map drawer for the way back.
    private func showTrips(_ route: TripPlaceRoute) {
        nextModal = nil; modal = nil
        router?.showTrips(route)
    }

    /// Lays the routes to a place and opens the drawer on them: Directions on a pin or in Trips, and a place
    /// picked to fill Home, Work or a new saved place, whose editor opens over the routes.
    private func chooseDestination(_ place: NavigationPlace) {
        guard !activeGuidance else { return }
        let editing = pendingReplacement != nil || pendingKind != nil
        showPlace(place, stage: .route, remember: true)
        if editing { modal = .editPlace(preparedSavedPlace(SavedPlace(place))) }
    }

    private func preparedSavedPlace(_ place: SavedPlace) -> SavedPlace {
        var value = place
        if let previous = pendingReplacement { value.id = previous.id; value.kind = previous.kind; value.name = previous.name }
        else if let kind = pendingKind {
            value.kind = kind
            if kind == .home || kind == .work { value.name = kind.rawValue }
        }
        pendingReplacement = nil; pendingKind = nil
        return value
    }

    private func queueSheet(_ next: Modal) { nextModal = next; modal = nil }
    private func beginMapSelection(_ kind: SavedPlace.Kind) {
        // Search takes the focus once the sheet is gone, so it has to be in the drawer: an open place closes.
        if previewing { closePlace() }
        panelPin = nil
        pendingKind = kind; focusAfterSheet = true; modal = nil
    }
    private func continueAfterSheet() {
        if let next = nextModal { nextModal = nil; modal = next }
        else if focusAfterSheet { focusAfterSheet = false; searchFocused = true }
    }

    private struct EndpointRevision: Equatable {
        let id: UUID
        let points: Int
        let end: Date
        let startAddress: String?
        let endAddress: String?
        let startPlaceName: String?
        let endPlaceName: String?
        init(_ value: TripSummary) {
            id = value.id; points = value.pointCount; end = value.endedAt
            startAddress = value.startAddress; endAddress = value.endAddress
            startPlaceName = value.startPlaceName; endPlaceName = value.endPlaceName
        }
    }

    private func faceNorth() {
        cameraMode = .browse
        northRequest = UUID()
    }

    private func frameRouteSearch(_ routing: Bool) {
        guard routing, !navigation.isNavigating, placeStage == .route, navigation.selectedRoute == nil,
              navigation.destination != nil, cameraMode != .overview else { return }
        setCamera(.overview)
    }

    private func setCamera(_ mode: NavigationCameraMode) {
        cameraMode = mode
        cameraRequest = UUID()
    }

    private func endNavigation() {
        navigation.endTrip()
        navigation.clearRoute()
        navigation.clearError()
        setCamera(.follow)
    }

    private enum Modal: Identifiable {
        case saved, editPlace(SavedPlace), pin(MapPinSelection), coverage, reports, alerts, alert(NavigationAlert)

        var id: String {
            switch self {
            case .saved: "saved"
            case .editPlace(let place): "edit.\(place.id.uuidString)"
            case .pin(let pin): "pin.\(pin.id.uuidString)"
            case .coverage: "coverage"
            case .reports: "reports"
            case .alerts: "alerts"
            case .alert(let alert): alert.id.uuidString
            }
        }
    }
}

/// Real system Liquid Glass on current OS versions; the older supported OS keeps a readable material.
/// Apply once to each large floating surface rather than stacking glass behind every metric.
/// The discovery drawer's resting heights: Search alone, half the screen, or nearly all of it.
enum DrawerDetent: Int, Comparable {
    case compact, medium, large

    static func < (lhs: DrawerDetent, rhs: DrawerDetent) -> Bool { lhs.rawValue < rhs.rawValue }
    var raised: DrawerDetent { DrawerDetent(rawValue: rawValue + 1) ?? .large }
    var lowered: DrawerDetent { DrawerDetent(rawValue: rawValue - 1) ?? .compact }
    var spokenName: String {
        switch self {
        case .compact: "Collapsed"
        case .medium: "Half height"
        case .large: "Full height"
        }
    }
}

/// Global frames of the floating HUD pieces that can cover the map. Nil until rendered.
private struct HUDFrames: Equatable {
    var map: CGRect?
    var top: CGRect?
    var tripBar: CGRect?
    var drawer: CGRect?
    var rail: CGRect?
    var speed: CGRect?
}

private struct MapGlassSurface: ViewModifier {
    let cornerRadius: CGFloat
    /// A neutral wash under the glass, so a large panel reads as one clean surface instead of taking on the
    /// blue of the water or the green of a park beneath it.
    var neutral = false
    @Environment(\.cockpit) private var palette
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if #available(iOS 26, *) {
            content.glassEffect(neutral ? .regular.tint(palette.backdrop.opacity(0.62)) : .regular, in: shape)
        } else {
            content.background(.regularMaterial, in: shape)
                .overlay { shape.strokeBorder(palette.hairline, lineWidth: 1).allowsHitTesting(false) }
                .shadow(color: .black.opacity(0.12), radius: 12, y: 5)
        }
    }
}

/// Before iOS 26 the tab bar is a solid bar. It needs its backing while the map runs under it.
private struct TabBarBacking: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content
        } else {
            content.toolbarBackground(.visible, for: .tabBar)
        }
    }
}

/// One key on the map rail. `lit` marks an active mode, `call` asks to be pressed.
private struct MapRailButton: View {
    enum Tone { case idle, lit, call }

    let label: String
    let id: String
    let symbol: String
    var tone: Tone = .idle
    var rotation = 0.0
    /// Spoken state, such as Following.
    var value: String? = nil
    var action: () -> Void
    @Environment(\.cockpit) private var palette

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 20, weight: .semibold))
                .rotationEffect(.degrees(rotation))
                .foregroundStyle(foreground)
                .frame(width: 44, height: 44)
                .background(fill, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityValue(value ?? "")
        .accessibilityIdentifier(id)
    }

    private var foreground: Color {
        switch tone {
        case .idle: palette.ink
        case .lit: palette.signal
        case .call: palette.onSignal
        }
    }

    private var fill: Color {
        switch tone {
        case .idle: Color.clear
        case .lit: palette.well
        case .call: palette.signalFill
        }
    }
}

/// One saved place in the drawer: a round symbol over its name, or a single-line chip at large text.
/// A filled tile is a place to drive to; an outlined one is an empty slot.
private struct PlaceTile: View {
    let title: String
    let symbol: String
    let filled: Bool
    let action: () -> Void
    @Environment(\.cockpit) private var palette
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Button(action: action) {
            if typeSize.isAccessibilitySize {
                HStack(spacing: 8) {
                    disc(36)
                    Text(title).font(.subheadline.weight(.semibold)).lineLimit(1)
                }
                .padding(.leading, 6)
                .padding(.trailing, 14)
                .frame(minHeight: 48)
                .background(palette.ink.opacity(0.08), in: Capsule())
                .contentShape(Capsule())
            } else {
                VStack(spacing: 6) {
                    disc(54)
                    Text(title).font(.footnote.weight(.semibold)).lineLimit(1)
                }
                .frame(width: 74)
                .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(filled ? palette.ink : palette.inkSoft)
    }

    /// Home blue, Work brown, other places orange, as Apple Maps colours them; an empty slot stays outlined.
    private var tint: Color {
        switch symbol {
        case "house.fill": .blue
        case "briefcase.fill": .brown
        default: .orange
        }
    }

    private func disc(_ side: CGFloat) -> some View {
        Image(systemName: symbol)
            .font(.system(size: side * 0.4, weight: .semibold))
            .foregroundStyle(filled ? Color.white : palette.inkSoft)
            .frame(width: side, height: side)
            .background(filled ? tint.gradient : palette.ink.opacity(0.0).gradient, in: Circle())
            .overlay {
                Circle()
                    .strokeBorder(palette.inkFaint, style: StrokeStyle(lineWidth: 1.5, dash: [4, 4]))
                    .opacity(filled ? 0 : 1)
                    .allowsHitTesting(false)
            }
            .accessibilityHidden(true)
    }
}

/// The US speed limit sign: a white upright plate with a black border, SPEED over LIMIT, then the number.
/// It is sized to sit beside the speed on the map and keeps sign colours in both appearances.
private struct PostedLimitSign: View {
    /// A posted limit in mph, from `PostedSpeedLimit.signMPH`.
    let mph: Int

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: -1.5) {
                Text("SPEED")
                Text("LIMIT")
            }
            .font(.system(size: 7.5, weight: .bold))
            .fontWidth(.condensed)
            .tracking(0.3)
            Text(mph.formatted(.number.grouping(.never)))
                .font(.system(size: 21, weight: .bold))
                .fontWidth(.condensed)
                .monospacedDigit()
                .padding(.top, -2)
        }
        .foregroundStyle(.black)
        .lineLimit(1)
        .fixedSize()
        .frame(width: 38, height: 48)
        .background(.white, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                .strokeBorder(.black, lineWidth: 1.5)
                .padding(2)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .strokeBorder(.black.opacity(0.18), lineWidth: 1)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Speed limit")
        .accessibilityValue("\(mph) miles per hour")
        .accessibilityHint("Opens road data sources and settings")
    }
}

enum NavigationFormat {
    static func distance(_ meters: Double) -> String {
        if meters < 245 { return "\(TelemetryFormat.feet(meters)) ft" }
        return "\(TelemetryFormat.distance(meters)) mi"
    }

    /// A glanceable distance to an alert ahead: feet in steps of 50 close in, tenths of a mile beyond.
    static func ahead(_ meters: Double) -> String {
        guard meters < 245 else { return distance(meters) }
        return "\(aheadFeet(meters)) ft"
    }

    /// The same distance for VoiceOver, with the units said in full.
    static func spokenAhead(_ meters: Double) -> String {
        guard meters < 245 else { return "\(TelemetryFormat.distance(meters)) miles ahead" }
        return "\(aheadFeet(meters)) feet ahead"
    }

    private static func aheadFeet(_ meters: Double) -> String {
        let feet = max(50, (meters / 0.3048 / 50).rounded() * 50)
        return feet.formatted(.number.precision(.fractionLength(0)))
    }
}

extension NavigationVoiceMode {
    var symbol: String {
        switch self {
        case .guidance: "speaker.wave.2.fill"
        case .alertsOnly: "speaker.wave.1.fill"
        case .mute: "speaker.slash.fill"
        }
    }
}

/// Rereads saved places when iCloud sync writes them.
private struct SyncedPlacesReload: ViewModifier {
    let saved: SavedPlaces
    func body(content: Content) -> some View {
        content.onReceive(NotificationCenter.default.publisher(for: .redlineSyncApplied)) { _ in saved.reload() }
    }
}


/// Stands where the route card goes while Apple finds the routes: the card's own shape and lines, softly
/// pulsing, so the panel keeps its size and the card fills in where it already is.
private struct RouteCardPlaceholder: View {
    let palette: CockpitPalette
    @State private var lit = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let bar = palette.inkFaint.opacity(lit ? 0.5 : 0.25)
        VStack(alignment: .leading, spacing: 10) {
            Capsule().fill(bar).frame(width: 150, height: 26)
            Capsule().fill(bar).frame(width: 190, height: 14)
            Capsule().fill(bar).frame(width: 96, height: 14)
        }
        .padding(.leading, 16)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, minHeight: 116, alignment: .leading)
        .background(palette.well, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .accessibilityElement()
        .accessibilityLabel("Finding routes")
        .accessibilityIdentifier("navigation.routeLoading")
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true)) { lit = true }
        }
    }
}
