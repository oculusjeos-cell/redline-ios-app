import MapKit
import SwiftUI

enum NavigationCameraMode: Equatable {
    case follow, overview, browse
}

struct NavigationMapSurface: UIViewRepresentable {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let position: NavigationPosition?
    let routes: [DrivingRoute]
    let selectedRouteID: UUID?
    let destination: CLLocationCoordinate2D?
    /// The drivable point where the route ends, when it lies apart from the destination.
    var arrivalPoint: CLLocationCoordinate2D? = nil
    /// The chosen place's own kind, so its pin shows that icon and colour (a café cup, a fuel pump) instead
    /// of a flag. Nil for an address or a place with no known kind.
    var destinationLook: NearbyLook? = nil
    /// The stops still ahead on the route, in order.
    var stops: [CLLocationCoordinate2D] = []
    /// The route being driven, and its confirmed meters. The line behind the car is not drawn.
    var activeRoute: DrivingRoute? = nil
    var routeProgress: Double? = nil
    /// Slow and heavy stretches of the selected route, drawn on its line in amber and red.
    var trafficStretches: [TrafficStretch] = []
    let alerts: [NavigationAlert]
    /// Eligible mapped stop signs and traffic signals, capped again for the current camera.
    var roadControls: [NavigationRoadControl] = []
    /// Off a route, the mapped stop signs and signals wherever the map is zoomed in to street level.
    var browseControls = false
    let style: RouteMapStyle
    /// Ignored: Apple traffic is always shown, on both styles, whatever was saved before. Kept only until
    /// the screen drops the argument in the same change as this property.
    let showsTraffic: Bool
    let pitch: Double
    let guiding: Bool
    let cameraMode: NavigationCameraMode
    let cameraRequest: UUID
    let northRequest: UUID?
    var onBrowse: () -> Void
    var onBearing: (Double) -> Void
    var onPickRoute: (DrivingRoute) -> Void
    var onPickAlert: (NavigationAlert) -> Void
    /// A pin dropped with a long press, drawn at exactly this coordinate.
    var droppedPin: CLLocationCoordinate2D? = nil
    /// Where the car was left, drawn at exactly this coordinate.
    var parkedCar: CLLocationCoordinate2D? = nil
    /// A long press on the map, with the coordinate under the finger. Not called for a press on a pin.
    var onDropPin: (CLLocationCoordinate2D) -> Void = { _ in }
    var onPickDroppedPin: () -> Void = {}
    var onPickParkedCar: () -> Void = {}
    /// Map-view insets covered by the floating HUD, measured from its rendered frames at rest. The follow
    /// camera keeps the car above the bottom panel and the overview fits the route inside what is left.
    var obstruction = MapObstruction()
    /// The 3D map: raised buildings and terrain under a tilted camera. Off, the map is flat and the
    /// caller passes a pitch of zero.
    var raised = true
    /// Businesses and landmarks on Apple's map can be tapped. Off while a route is driven.
    var selectsPlaces = false
    /// A tapped business or landmark, as Apple describes it.
    var onPickPlace: (MKMapItem) -> Void = { _ in }
    /// The places a nearby search found, nearest first.
    var nearby: [NearbyPin] = []
    /// A new value frames the nearby places and the car once.
    var nearbyFit: UUID? = nil
    var onPickNearby: (UUID) -> Void = { _ in }
    /// Time bubbles on the routes while one is chosen. Empty while guiding.
    var routeCallouts: [RouteCallout] = []

    /// The follow camera's default tilt in degrees: enough to see the road ahead, not so much that the
    /// next turn falls behind the horizon.
    static let defaultPitch = 54.0

    /// Raised 3D buildings and terrain on a phone. The Intel simulator's software Metal crashes Apple's map
    /// renderer drawing them (VectorKit, floating point exception in the elevated polygon layer, then a lost
    /// Metal host), so that simulator alone draws the flat map.
    static var elevation: MKMapConfiguration.ElevationStyle {
        #if targetEnvironment(simulator) && arch(x86_64)
        .flat
        #else
        .realistic
        #endif
    }

    /// The map configuration for a style. Apple traffic is on for the standard and the hybrid map unless
    /// `traffic` is off: while guiding it is, so the yellow and orange road fill never shows through or
    /// around the route line. With `raised` off the map is flat everywhere; on, it is as raised as
    /// `elevation` allows.
    static func configuration(for style: RouteMapStyle, raised: Bool = true, traffic: Bool = true) -> MKMapConfiguration {
        let elevation: MKMapConfiguration.ElevationStyle = raised ? Self.elevation : .flat
        switch style {
        case .standard:
            let config = MKStandardMapConfiguration(elevationStyle: elevation, emphasisStyle: .default)
            config.showsTraffic = traffic
            return config
        case .satellite:
            let config = MKHybridMapConfiguration(elevationStyle: elevation)
            config.showsTraffic = traffic
            return config
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> MapCanvas {
        let map = MapCanvas()
        let coordinator = context.coordinator
        coordinator.attach(to: map)
        map.delegate = coordinator
        map.showsCompass = false
        map.isPitchEnabled = true
        map.isRotateEnabled = true
        map.setRegion(MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: 39, longitude: -97),
                                        span: MKCoordinateSpan(latitudeDelta: 36, longitudeDelta: 66)), animated: false)
        map.didResize = { [weak coordinator, weak map] in
            guard let map else { return }
            coordinator?.refreshCamera(map, resized: true)
        }
        map.didLeaveWindow = { [weak coordinator] in
            coordinator?.settle()
        }

        let tap = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.tappedRoute(_:)))
        let pan = UIPanGestureRecognizer(target: coordinator, action: #selector(Coordinator.gestureStarted(_:)))
        let pinch = UIPinchGestureRecognizer(target: coordinator, action: #selector(Coordinator.gestureStarted(_:)))
        let rotate = UIRotationGestureRecognizer(target: coordinator, action: #selector(Coordinator.gestureStarted(_:)))
        // A press held still drops a pin. Moving first is a pan, which the press then never sees.
        let press = UILongPressGestureRecognizer(target: coordinator, action: #selector(Coordinator.pressed(_:)))
        for recognizer in [tap, pan, pinch, rotate, press] {
            recognizer.delegate = coordinator
            recognizer.cancelsTouchesInView = false
            map.addGestureRecognizer(recognizer)
        }
        return map
    }

    /// The coordinate a pin is drawn at: exactly the one given, or nil when the map has no place for it.
    /// A pin is never moved to a nearby place, so beyond the Mercator edge near the poles there is none.
    nonisolated static func droppedCoordinate(_ coordinate: CLLocationCoordinate2D) -> CLLocationCoordinate2D? {
        guard CLLocationCoordinate2DIsValid(coordinate),
              Geo.valid(latitude: coordinate.latitude, longitude: coordinate.longitude),
              abs(coordinate.latitude) <= 85.051_128_78 else { return nil }
        return coordinate
    }

    func updateUIView(_ map: MapCanvas, context: Context) {
        let coordinator = context.coordinator
        coordinator.screen = self
        map.attributionTop = CGFloat(obstruction.top)
        coordinator.updateConfiguration(map)
        coordinator.updateOverlays(map)
        coordinator.updateTraffic()
        coordinator.updateAnnotations(map)
        coordinator.updateMarker(map)
        coordinator.refreshCamera(map)
    }

    static func dismantleUIView(_ map: MapCanvas, coordinator: Coordinator) {
        coordinator.settle()
    }

    final class MapCanvas: MKMapView {
        var didResize: (() -> Void)?
        var didLeaveWindow: (() -> Void)?
        private var previousSize: CGSize = .zero
        /// How far below the top edge the Apple Maps label and Legal link sit. They move from the bottom, where
        /// they crowd the drawer, to the top left, just under whatever the screen floats there.
        var attributionTop: CGFloat = 0 {
            didSet { if oldValue != attributionTop { setNeedsLayout() } }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            moveAttribution()
            guard bounds.size != previousSize, bounds.width >= 100, bounds.height >= 100 else { return }
            previousSize = bounds.size
            didResize?()
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil { didLeaveWindow?() }
        }

        /// MapKit lays its logo and Legal link out along the bottom edge on every pass. They keep their size and
        /// spacing and only shift as one block to the top left, staying fully visible.
        private func moveAttribution() {
            let marks = subviews.filter { view in
                let name = String(describing: type(of: view))
                return !view.isHidden && (name.contains("Attribution") || name.contains("AppleLogo") || name.contains("Legal"))
            }
            guard let first = marks.first else { return }
            let block = marks.dropFirst().reduce(first.frame) { $0.union($1.frame) }
            guard block.width > 0, block.height > 0, block.width < bounds.width * 0.8 else { return }
            let target = CGPoint(x: safeAreaInsets.left + 10, y: max(safeAreaInsets.top, attributionTop) + 6)
            let dx = target.x - block.minX, dy = target.y - block.minY
            guard abs(dx) > 0.5 || abs(dy) > 0.5 else { return }
            for view in marks { view.frame = view.frame.offsetBy(dx: dx, dy: dy) }
        }
    }

    @MainActor
    final class Coordinator: NSObject, MKMapViewDelegate, UIGestureRecognizerDelegate {
        var screen: NavigationMapSurface?
        weak var map: MKMapView?
        private var currentStyle: RouteMapStyle?
        private var currentRaised: Bool?
        private var currentTraffic: Bool?
        /// The lookup of the business or landmark last tapped on the map. A newer tap replaces it.
        private var placeRequest: MKMapItemRequest?
        private var overlayRouteIDs: [UUID] = []
        private var overlaySelection: UUID?
        private var overlayWalk: [Double] = []
        private var strokes: [ObjectIdentifier: Stroke] = [:]
        /// The selected route's renderer. Its line starts under the car, so the road behind is clear.
        private weak var selectedRenderer: RouteLineRenderer?
        /// What the traffic on the selected line was last drawn for: the stretches and where the line starts.
        private var trafficDrawn: (stretches: [TrafficStretch], from: Double)?
        private var trimmed: Double?
        private var controlPins: [Int64: RoadControlPin] = [:]
        private var controlsRange = false
        private var cameraKey: CameraKey?
        private var northRequest: UUID?
        private var lastBearing = 0.0
        /// MapKit's projection for this view size and these layout margins, measured once from the map itself.
        private var projection: (size: CGSize, margins: UIEdgeInsets, focal: Double, offset: Double)?
        /// How far the map has been seen to draw the car below where the framing put it.
        private var lift = FramingLift()
        /// One look at the drawn car is already on its way.
        private var clearCheckPending = false
        private let puck = MKPointAnnotation()
        private let destination = MKPointAnnotation()
        private let arrival = MKPointAnnotation()
        /// Kept apart from the car, the route and the alerts, so their updates never touch these pins.
        private let droppedPin = MKPointAnnotation()
        private let parkedCar = MKPointAnnotation()
        private var alertPins: [UUID: AlertPin] = [:]
        private var stopPins: [StopPin] = []
        private var nearbyPins: [UUID: NearbyAnnotation] = [:]
        private var calloutPins: [UUID: RouteCalloutAnnotation] = [:]
        private var nearbyFit: UUID?
        /// The driver moved the map after the nearby places were framed: a layout change leaves it alone.
        private var nearbyHeld = false

        // The car as it is drawn. The marker and the follow camera both read this one pose, so
        // they move together between GPS fixes. It is display only: the position that guidance,
        // speed and recording use is never changed here.
        private var motion = NavigationMapMotion()
        /// The pose on screen now. It keeps the last heading known, so a stopped car still faces its way.
        private var shown: NavigationMapPose?
        /// The fix last handed to `motion`. A fix redrawn on or off the route keeps its timestamp.
        private var stamp: FixKey?
        /// The pose the follow camera last settled on.
        private var cameraAnchor: NavigationMapPose?
        /// A small shift of a stopped car left the camera where it was.
        private var cameraLags = false
        private var blend: CameraBlend?
        private var puckOnMap = false
        private var cameraPlaced = false
        /// A map gesture has started and SwiftUI has not switched to browse yet.
        private var handsOnMap = false
        /// The app is inactive or in the background. Nothing ticks and nothing animates.
        private var paused = false
        /// The app has just come back. The next fix is shown where it is, with no glide and no pan.
        private var reacquire = false
        private var link: CADisplayLink?

        /// Called once, when the map view is made.
        func attach(to map: MKMapView) {
            self.map = map
            paused = UIApplication.shared.applicationState == .background
            let center = NotificationCenter.default
            // Inactive covers Control Center, a permission prompt and the app switcher. The map is
            // still on screen then, so the car stays drawn at its latest place and only the motion stops.
            center.addObserver(self, selector: #selector(appPaused),
                               name: UIApplication.willResignActiveNotification, object: nil)
            center.addObserver(self, selector: #selector(appPaused),
                               name: UIApplication.didEnterBackgroundNotification, object: nil)
            center.addObserver(self, selector: #selector(appResumed),
                               name: UIApplication.didBecomeActiveNotification, object: nil)
        }

        func updateConfiguration(_ map: MKMapView) {
            guard let screen else { return }
            // Apple's own places answer a tap only while the driver is choosing where to go.
            let features: MKMapFeatureOptions = screen.selectsPlaces ? [.pointsOfInterest] : []
            if map.selectableMapFeatures != features { map.selectableMapFeatures = features }
            guard currentStyle != screen.style || currentRaised != screen.raised || currentTraffic != screen.showsTraffic else { return }
            currentStyle = screen.style
            currentRaised = screen.raised
            currentTraffic = screen.showsTraffic
            map.preferredConfiguration = NavigationMapSurface.configuration(for: screen.style, raised: screen.raised,
                                                                            traffic: screen.showsTraffic)
        }

        func updateOverlays(_ map: MKMapView) {
            guard let screen else { return }
            let ids = screen.routes.map(\.id)
            var walk: [Double] = []
            if let from = screen.arrivalPoint, let to = screen.destination {
                walk = [from.latitude, from.longitude, to.latitude, to.longitude]
            }
            guard overlayRouteIDs != ids || overlaySelection != screen.selectedRouteID || overlayWalk != walk else { return }
            overlayRouteIDs = ids
            overlaySelection = screen.selectedRouteID
            overlayWalk = walk
            strokes.removeAll(keepingCapacity: true)
            map.removeOverlays(map.overlays)
            selectedRenderer = nil
            trimmed = nil

            for route in screen.routes where route.id != screen.selectedRouteID {
                addRoute(route.polyline, style: .alternate, to: map)
            }
            if let selected = screen.routes.first(where: { $0.id == screen.selectedRouteID }) {
                addRoute(selected.polyline, style: .selected, to: map)
            }
            // A dotted walk from the drivable arrival point to a place set back from the road.
            if walk.count == 4 {
                var ends = [CLLocationCoordinate2D(latitude: walk[0], longitude: walk[1]).clampedForMap,
                            CLLocationCoordinate2D(latitude: walk[2], longitude: walk[3]).clampedForMap]
                addRoute(MKPolyline(coordinates: &ends, count: 2), style: .walk, to: map)
            }
        }

        /// Colors the slow stretches of the selected line. Redrawn when they change, or when the car has moved
        /// on 30 m, so traffic behind the car leaves with the line.
        func updateTraffic() {
            guard let renderer = selectedRenderer, let screen,
                  let route = screen.routes.first(where: { $0.id == overlaySelection }) else { return }
            let stretches = screen.trafficStretches.filter { $0.routeID == route.id }
            let from = screen.activeRoute?.id == route.id ? (screen.routeProgress ?? 0) : 0
            if let trafficDrawn, trafficDrawn.stretches == stretches, abs(trafficDrawn.from - from) < 30 { return }
            trafficDrawn = (stretches, from)
            renderer.setTraffic(stretches, on: route.geometry, from: from)
        }

        /// Starts the selected line at the car's confirmed place on the route. Only the path changes,
        /// so the overlay stays on the map and nothing flickers.
        private func trimRoute() {
            guard let renderer = selectedRenderer else { return }
            if let screen, let route = screen.activeRoute, route.id == overlaySelection, screen.routeProgress != nil,
               let meters = shown?.routeProgress ?? screen.routeProgress,
               let indices = route.geometry.pointIndices(at: meters), let cut = route.geometry.coordinate(at: meters) {
                if let trimmed, abs(trimmed - meters) < 1 { return }
                trimmed = meters
                renderer.trim(at: MKMapPoint(cut), before: indices.last)
            } else if trimmed != nil {
                trimmed = nil
                renderer.trim(at: nil, before: 0)
            }
        }

        func updateAnnotations(_ map: MKMapView) {
            guard let screen else { return }
            set(destination, coordinate: screen.destination, title: "Destination", on: map)
            if destinationLookShown != screen.destinationLook, let view = map.view(for: destination) as? MKMarkerAnnotationView {
                styleDestination(view)
            }
            set(arrival, coordinate: screen.arrivalPoint, title: "Arrival point", on: map)
            updateStops(map, screen.stops)
            set(droppedPin, coordinate: screen.droppedPin, title: "Dropped pin", on: map, exact: true)
            set(parkedCar, coordinate: screen.parkedCar, title: "Parked car", on: map, exact: true)
            updateRoadControls(map)
            updateCallouts(map)

            let visibleAlerts = screen.alerts.prefix(35).filter { $0.coordinate != nil }
            let ids = Set(visibleAlerts.map(\.id))
            let removed = alertPins.keys.filter { !ids.contains($0) }
            for id in removed {
                if let pin = alertPins.removeValue(forKey: id) { map.removeAnnotation(pin) }
            }
            for alert in visibleAlerts {
                guard alertPins[alert.id] == nil, let coordinate = alert.coordinate else { continue }
                let pin = AlertPin(alertID: alert.id)
                pin.coordinate = coordinate.clampedForMap
                pin.title = alert.title
                alertPins[alert.id] = pin
                map.addAnnotation(pin)
            }

            let found = Set(screen.nearby.map(\.id))
            for id in nearbyPins.keys.filter({ !found.contains($0) }) {
                if let pin = nearbyPins.removeValue(forKey: id) { map.removeAnnotation(pin) }
            }
            // A place along the route can learn a better detour time after it is drawn.
            for place in screen.nearby {
                if let pin = nearbyPins[place.id], pin.subtitle != place.subtitle { pin.subtitle = place.subtitle }
            }
            for place in screen.nearby where nearbyPins[place.id] == nil {
                guard CLLocationCoordinate2DIsValid(place.coordinate) else { continue }
                let pin = NearbyAnnotation(place)
                nearbyPins[place.id] = pin
                map.addAnnotation(pin)
            }
        }

        /// One time bubble per route, redrawn only when what it says changes.
        private func updateCallouts(_ map: MKMapView) {
            guard let screen else { return }
            let wanted = screen.guiding ? [] : screen.routeCallouts
            let ids = Set(wanted.map(\.id))
            for (id, pin) in calloutPins where !ids.contains(id) {
                map.removeAnnotation(pin)
                calloutPins.removeValue(forKey: id)
            }
            for callout in wanted {
                if let pin = calloutPins[callout.id] {
                    guard pin.callout != callout else { continue }
                    pin.callout = callout
                    pin.coordinate = callout.coordinate.clampedForMap
                    (map.view(for: pin) as? RouteCalloutView)?.show(callout)
                } else {
                    let pin = RouteCalloutAnnotation(callout)
                    calloutPins[callout.id] = pin
                    map.addAnnotation(pin)
                }
            }
        }

        /// A bounded set of already-validated upcoming controls, below the car and incident pins.
        private func updateRoadControls(_ map: MKMapView) {
            guard let screen else { return }
            let distance = map.camera.centerCoordinateDistance
            controlsRange = distance <= (screen.guiding ? 4_500 : 2_200)
            var wanted = NavigationRoadControl.mapPresentation(screen.roadControls, guiding: screen.guiding,
                                                               overview: screen.cameraMode == .overview,
                                                               cameraDistance: distance)
            if !screen.guiding, screen.browseControls, distance <= 2_200 {
                let around = BrowseRoadControls.shared.controls(around: map.centerCoordinate) { [weak self, weak map] in
                    guard let self, let map else { return }
                    self.updateRoadControls(map)
                }
                let known = Set(wanted.map(\.id))
                wanted += around.filter { !known.contains($0.id) }.prefix(60)
            }
            let ids = Set(wanted.map(\.id))
            for (id, pin) in controlPins where !ids.contains(id) {
                map.removeAnnotation(pin)
                controlPins.removeValue(forKey: id)
            }
            for control in wanted where controlPins[control.id] == nil {
                let pin = RoadControlPin(control: control)
                pin.coordinate = control.coordinate.clampedForMap
                pin.title = control.title
                controlPins[control.id] = pin
                map.addAnnotation(pin)
            }
        }

        // MARK: Presented pose

        /// Hands each new fix to the motion model and draws the car where the model says it is now.
        func updateMarker(_ map: MKMapView) {
            guard let screen else { return }
            let position = screen.position
            let key = position.map(FixKey.init)
            guard key != stamp else {
                trimRoute()
                return
            }
            stamp = key
            let now = CACurrentMediaTime()

            guard let position else {
                motion.reset()
                shown = nil
                cameraAnchor = nil
                cameraLags = false
                blend = nil
                stopTicking()
                showMarker(on: map)
                return
            }

            // Reduce Motion, an unseen map and the first fix after a return all show the fix as it is.
            let direct = screen.reduceMotion || paused || reacquire || map.window == nil
            reacquire = false
            motion.ingest(position, at: now, animated: !direct, from: shown)
            present(at: now, on: map)

            let gliding = motion.isAnimating(at: now)
            if following(screen), let shown {
                if gliding {
                    // The tick carries the camera with the car. A camera left a little behind eases up to it.
                    if cameraLags, blend == nil {
                        blend = CameraBlend(from: CameraState(map.camera), start: now, duration: 0.3)
                    }
                } else {
                    recentre(on: shown, direct: direct, at: now, map: map, screen: screen)
                }
            }
            if gliding || blend != nil { startTicking() } else { stopTicking() }
        }

        /// One frame of a glide or a camera blend. The pose is drawn before the check for more
        /// motion, so the last frame shows the fix itself. Then the link stops.
        fileprivate func tick(at time: CFTimeInterval) {
            guard let map, let screen, !paused else {
                stopTicking()
                return
            }
            present(at: time, on: map)
            var moving = motion.isAnimating(at: time)

            if following(screen), let shown {
                let target = followCamera(for: shown, on: map, in: screen)
                if let blend {
                    let progress = blend.progress(at: time)
                    show(blend.from.mixed(with: target, by: progress), on: map)
                    if progress >= 1 { self.blend = nil } else { moving = true }
                } else {
                    show(target, on: map)
                }
                cameraAnchor = shown
                cameraLags = false
            } else {
                blend = nil
            }
            if !moving { stopTicking() }
        }

        /// Stops all motion with the car drawn at its latest fix. Used when the map leaves the
        /// screen and when the app stops being active, so nothing ticks unseen and no half-done
        /// glide is left to replay later.
        func settle() {
            let wasMoving = link != nil
            stopTicking()
            blend = nil
            guard let map, let screen else { return }
            let now = CACurrentMediaTime()
            if let position = screen.position, FixKey(position) == stamp {
                motion.ingest(position, at: now, animated: false, from: shown)
            }
            present(at: now, on: map)
            if wasMoving, following(screen), let shown {
                show(followCamera(for: shown, on: map, in: screen), on: map)
                cameraAnchor = shown
                cameraLags = false
            }
        }

        @objc private func appPaused() {
            paused = true
            settle()
        }

        /// Back on screen. If Follow is still on the camera goes straight to the car, with no
        /// catch-up pan. A browsed map and a route overview are left where the driver put them.
        @objc private func appResumed() {
            paused = false
            reacquire = true
            guard let map, let screen else { return }
            present(at: CACurrentMediaTime(), on: map)
            if following(screen), let shown {
                blend = nil
                show(followCamera(for: shown, on: map, in: screen), on: map)
                cameraAnchor = shown
                cameraLags = false
            }
        }

        private func present(at time: CFTimeInterval, on map: MKMapView) {
            if let pose = motion.pose(at: time) {
                // On the route the car is placed on the line itself, so a glide follows the road through a bend.
                var along: CLLocationCoordinate2D?
                if let meters = pose.routeProgress, let screen, screen.routeProgress != nil, let route = screen.activeRoute {
                    along = route.geometry.coordinate(at: meters)
                }
                // A slow or stopped car reports no course. It keeps the way it was last facing.
                shown = NavigationMapPose(coordinate: along ?? pose.coordinate, heading: pose.heading ?? shown?.heading,
                                          speedMPS: pose.speedMPS, routeProgress: along == nil ? nil : pose.routeProgress)
            } else {
                shown = nil
            }
            showMarker(on: map)
            trimRoute()
        }

        private func startTicking() {
            guard link == nil, !paused else { return }
            let link = CADisplayLink(target: TickRelay(self), selector: #selector(TickRelay.step(_:)))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
            link.add(to: .main, forMode: .common)
            self.link = link
        }

        private func stopTicking() {
            guard let link else { return }
            link.invalidate()
            self.link = nil
            if let map { reportBearing(of: map) }
        }

        private func showMarker(on map: MKMapView) {
            guard let shown else {
                if puckOnMap {
                    map.removeAnnotation(puck)
                    puckOnMap = false
                }
                return
            }
            let coordinate = shown.coordinate.clampedForMap
            if puck.coordinate.latitude != coordinate.latitude || puck.coordinate.longitude != coordinate.longitude {
                puck.coordinate = coordinate
            }
            if !puckOnMap {
                puck.title = "Your location"
                map.addAnnotation(puck)
                puckOnMap = true
            }
            if let view = map.view(for: puck) { pointPuck(view, in: map) }
        }

        /// Turns the arrow to the car's heading on screen. Without a heading the marker is a dot.
        private func pointPuck(_ view: MKAnnotationView, in map: MKMapView) {
            let heading = shown?.heading
            (view as? PuckView)?.directional = heading != nil
            let turn = heading.map { ($0 - map.camera.heading) * .pi / 180 } ?? 0
            view.transform = CGAffineTransform(rotationAngle: turn)
        }

        // MARK: Camera

        private func following(_ screen: NavigationMapSurface) -> Bool {
            screen.cameraMode == .follow && cameraPlaced && !handsOnMap
        }

        /// The car moved with no glide: a stopped car drifting, a long gap or a far jump.
        private func recentre(on pose: NavigationMapPose, direct: Bool, at now: CFTimeInterval,
                              map: MKMapView, screen: NavigationMapSurface) {
            let target = followCamera(for: pose, on: map, in: screen)
            guard let anchor = cameraAnchor else {
                blend = nil
                show(target, on: map)
                cameraAnchor = pose
                cameraLags = false
                return
            }
            let meters = MKMapPoint(anchor.coordinate.clampedForMap).distance(to: MKMapPoint(pose.coordinate.clampedForMap))
            let turned: Bool
            if let before = anchor.heading, let after = pose.heading {
                let turn = abs(after - before).truncatingRemainder(dividingBy: 360)
                turned = min(turn, 360 - turn) >= 8
            } else {
                turned = (anchor.heading == nil) != (pose.heading == nil)
            }
            // The camera keeps still for a shift this small, as it always has.
            if meters < 3, !turned {
                if meters > 0 || anchor.heading != pose.heading { cameraLags = true }
                return
            }
            cameraAnchor = pose
            cameraLags = false
            if direct || meters > 60 {
                blend = nil
                show(target, on: map)
            } else {
                blend = CameraBlend(from: CameraState(map.camera), start: now, duration: 0.35)
            }
        }

        func refreshCamera(_ map: MKMapView, resized: Bool = false) {
            guard let screen, map.bounds.width >= 100, map.bounds.height >= 100 else { return }
            let key = CameraKey(mode: screen.cameraMode, request: screen.cameraRequest,
                                pitch: screen.pitch, routeIDs: overlayRouteIDs, guiding: screen.guiding,
                                style: screen.style, framing: screen.obstruction)
            let prior = cameraKey
            let changed = key != prior
            cameraKey = key
            // A touch keeps the map until SwiftUI has left Follow, or the driver asks for the camera
            // again. A reroute or a style change in between must not take it back.
            if screen.cameraMode != .follow || prior?.request != screen.cameraRequest { handsOnMap = false }

            if let request = screen.northRequest, northRequest != request {
                northRequest = request
                blend = nil
                let camera = map.camera
                camera.heading = 0
                map.setCamera(camera, animated: !screen.reduceMotion)
                return
            }

            // A nearby search frames its places once. A change in what covers the map frames them again,
            // until the driver takes the map.
            if let request = screen.nearbyFit {
                let fresh = nearbyFit != request
                if fresh { nearbyFit = request; nearbyHeld = false }
                let moved = fresh || resized || prior?.framing != key.framing
                if screen.cameraMode == .browse, !nearbyHeld, moved, !screen.nearby.isEmpty {
                    blend = nil
                    fitNearby(screen.nearby, on: map, animated: fresh && !screen.reduceMotion)
                    return
                }
            } else {
                nearbyFit = nil
            }

            switch screen.cameraMode {
            case .browse:
                blend = nil
                if let prior, prior.pitch != screen.pitch || (prior.mode == .overview && prior.request != screen.cameraRequest) {
                    let camera = map.camera
                    camera.pitch = screen.pitch
                    map.setCamera(camera, animated: !screen.reduceMotion)
                }
            case .overview:
                blend = nil
                if changed || resized { fitRoutes(screen.routes, on: map, animated: !screen.reduceMotion && !resized) }
            case .follow:
                guard let shown, !handsOnMap else { return }
                let first = !cameraPlaced
                guard changed || resized || first else { return }
                // Recentre, a new pitch or a resize: the camera takes up the car's presented pose.
                let target = followCamera(for: shown, on: map, in: screen)
                cameraPlaced = true
                cameraAnchor = shown
                cameraLags = false
                let current = CameraState(map.camera)
                let far = MKMapPoint(x: current.x, y: current.y).distance(to: MKMapPoint(x: target.x, y: target.y)) > 3000
                if first || resized || far || paused || screen.reduceMotion || map.window == nil {
                    blend = nil
                    show(target, on: map)
                } else {
                    // A short ease that starts on this frame. The frame tick that moves the car
                    // drives it, so the two never fight.
                    blend = CameraBlend(from: current, start: CACurrentMediaTime(), duration: 0.35)
                    startTicking()
                }
            }
        }

        /// The follow camera for a presented pose: behind the car, looking a little way ahead of it,
        /// and further back at speed. The look-ahead only shortens when the usual framing would put the
        /// car under the measured bottom panel; it is plain arithmetic, so every frame stays cheap.
        private func followCamera(for pose: NavigationMapPose, on map: MKMapView, in screen: NavigationMapSurface) -> CameraState {
            let heading = pose.heading ?? (cameraPlaced ? map.camera.heading : 0)
            let distance = min(900, max(290, 295 + pose.speedMPS * 13))
            let height = Double(map.bounds.height)
            let fraction = followFraction(on: map, in: screen, lift: lift.current(
                height: height, pitch: screen.pitch, bottom: screen.obstruction.bottom))
            let focus = lookAhead(from: pose.coordinate.clampedForMap, heading: heading, distance: distance * fraction)
            let center = MKMapPoint(focus)
            return CameraState(x: center.x, y: center.y, distance: distance, heading: heading, pitch: screen.pitch)
        }

        /// The focal length and the centre offset the framing reckons with: measured, or the fallback.
        private func framingOptics(for map: MKMapView) -> (focal: Double, offset: Double) {
            (projection?.focal ?? Double(map.bounds.height) * NavigationMapFraming.fallbackFocalRatio, projection?.offset ?? 0)
        }

        /// The follow camera's look-ahead for the measured HUD, with the car aimed `lift` points higher.
        private func followFraction(on map: MKMapView, in screen: NavigationMapSurface, lift: Double) -> Double {
            let optics = framingOptics(for: map)
            return NavigationMapFraming.followLookAhead(
                base: screen.guiding ? 0.20 : 0.10, pitch: screen.pitch, focal: optics.focal,
                centerOffset: optics.offset, height: Double(map.bounds.height), obstruction: screen.obstruction, lift: lift)
        }

        private func show(_ state: CameraState, on map: MKMapView) {
            let camera = MKMapCamera(lookingAtCenter: MKMapPoint(x: state.x, y: state.y).coordinate.clampedForMap,
                                     fromDistance: state.distance, pitch: state.pitch, heading: state.heading)
            map.setCamera(camera, animated: false)
            // The arrow is turned against the camera, so it is set again for the new bearing.
            if let view = map.view(for: puck) { pointPuck(view, in: map) }
        }

        @objc func gestureStarted(_ recognizer: UIGestureRecognizer) {
            guard recognizer.state == .began else { return }
            // The driver has the map from this frame on. SwiftUI switches to browse a moment later.
            handsOnMap = true
            nearbyHeld = true
            blend = nil
            screen?.onBrowse()
        }

        @objc func tappedRoute(_ recognizer: UITapGestureRecognizer) {
            guard let screen, !screen.guiding, screen.routes.count > 1,
                  let map = recognizer.view as? MKMapView else { return }
            if let picked = route(near: recognizer.location(in: map), within: 22, of: screen.routes, on: map) {
                screen.onPickRoute(picked)
            }
        }

        /// The route whose line passes closest to a point of the map view, within a reach in points.
        private func route(near touch: CGPoint, within reach: CGFloat, of routes: [DrivingRoute],
                           on map: MKMapView) -> DrivingRoute? {
            var picked: DrivingRoute?
            var best = reach * reach
            for route in routes {
                let line = route.polyline
                guard line.pointCount > 1 else { continue }
                let points = line.points()
                var start = map.convert(points[0].coordinate, toPointTo: map)
                for index in 1..<line.pointCount {
                    let end = map.convert(points[index].coordinate, toPointTo: map)
                    let distance = squaredDistance(from: touch, toSegment: start, end)
                    if distance < best { picked = route; best = distance }
                    start = end
                }
            }
            return picked
        }

        /// A long press held still on the map hands its coordinate over once, when it is recognized.
        /// A press on a pin or on the car is left to that annotation.
        @objc func pressed(_ recognizer: UILongPressGestureRecognizer) {
            guard recognizer.state == .began, let map = recognizer.view as? MKMapView else { return }
            let point = recognizer.location(in: map)
            guard map.bounds.contains(point) else { return }
            var touched = map.hitTest(point, with: nil)
            while let view = touched, view !== map {
                if view is MKAnnotationView { return }
                touched = view.superview
            }
            guard let coordinate = NavigationMapSurface.droppedCoordinate(map.convert(point, toCoordinateFrom: map)) else { return }
            screen?.onDropPin(coordinate)
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            true
        }

        func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
            calibrateProjection(mapView)
            scheduleClearCheck()
            measureLineScale(mapView)
            if let view = mapView.view(for: puck) { pointPuck(view, in: mapView) }
            if let screen,
               !screen.guiding && screen.browseControls
                || (mapView.camera.centerCoordinateDistance <= (screen.guiding ? 4_500 : 2_200)) != controlsRange {
                updateRoadControls(mapView)
            }
            // While the frame tick steers the camera the bearing changes on every frame.
            // It is reported once, when the tick stops.
            if link != nil, let screen, following(screen) { return }
            reportBearing(of: mapView)
        }

        /// Measures where MapKit draws a ground point a known distance behind the camera centre, once per
        /// view size and set of layout margins, after a camera change has landed. The follow framing then
        /// needs no per-frame queries. MapKit centres the camera inside the margins, so the centre moves on
        /// screen when the tab bar leaves for guidance: a measurement from before that is out of date.
        private func calibrateProjection(_ map: MKMapView) {
            let size = map.bounds.size
            let margins = map.layoutMargins
            guard size.width >= 100, size.height >= 100, projection?.size != size || projection?.margins != margins else { return }
            let camera = map.camera
            let pitch = Double(camera.pitch)
            let distance = camera.centerCoordinateDistance
            guard pitch <= 70, distance > 50, distance < 50_000 else { return }
            let center = camera.centerCoordinate
            let behind = lookAhead(from: center, heading: camera.heading + 180, distance: distance * 0.2)
            let middle = map.convert(center, toPointTo: map)
            let back = map.convert(behind, toPointTo: map)
            guard middle.x.isFinite, middle.y.isFinite, back.x.isFinite, back.y.isFinite, abs(back.x - middle.x) < 6,
                  let focal = NavigationMapFraming.focalLength(pitch: pitch, fraction: 0.2, screenDrop: Double(back.y - middle.y)),
                  (Double(size.height) * 0.5...Double(size.height) * 8).contains(focal),
                  abs(middle.y - size.height / 2) < size.height * 0.3 else { return }
            projection = (size, margins, focal, Double(middle.y - size.height / 2))
            // What the old measurement was seen to be short by says nothing about this one.
            lift = FramingLift()
            // A follow camera placed with the fallback moves onto the measured framing once, now: eased, or
            // in one step under Reduce Motion, like any other camera change.
            if let screen, following(screen), let shown, blend == nil {
                if screen.reduceMotion {
                    show(followCamera(for: shown, on: map, in: screen), on: map)
                } else {
                    blend = CameraBlend(from: CameraState(map.camera), start: CACurrentMediaTime(), duration: 0.35)
                    startTicking()
                }
            }
        }

        /// Asks for one look at the drawn car a moment after the camera moved, when the map has laid the
        /// marker out. A look already on its way is enough, so a moving camera asks five times a second at most.
        private func scheduleClearCheck() {
            guard !clearCheckPending, let screen, following(screen), screen.obstruction.bottom > 0,
                  lift.points < NavigationMapFraming.maximumLift else { return }
            clearCheckPending = true
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(200))
                guard let self else { return }
                self.clearCheckPending = false
                self.holdCarClear()
            }
        }

        /// Checks that the followed car is really drawn clear of the bottom panel. The framing is arithmetic
        /// on a model of the map's projection, and the map can draw the car lower than the model says: under
        /// a tall trip bar at large text that hid half of the arrow. What the model is short by becomes the
        /// lift, and the camera eases onto it. The lift only grows for one layout and has a ceiling, and a
        /// lift that would not move the camera is not kept, so the camera cannot hunt.
        private func holdCarClear() {
            guard let map, let screen, following(screen), blend == nil, !cameraLags, !paused, puckOnMap, let shown,
                  let view = map.view(for: puck), let holder = view.superview else { return }
            let height = Double(map.bounds.height)
            let optics = framingOptics(for: map)
            let held = lift.current(height: height, pitch: screen.pitch, bottom: screen.obstruction.bottom)
            let before = followFraction(on: map, in: screen, lift: held)
            let expected = height / 2 + optics.offset
                + optics.focal * tan(NavigationMapFraming.screenAngle(pitch: screen.pitch, fraction: before))
            let drawn = Double(holder.convert(view.center, to: map).y)
            guard let grown = NavigationMapFraming.grownLift(held, drawnCenter: drawn, expectedCenter: expected,
                                                             height: height, obstruction: screen.obstruction),
                  followFraction(on: map, in: screen, lift: grown) < before else { return }
            lift.grow(to: grown)
            if screen.reduceMotion {
                show(followCamera(for: shown, on: map, in: screen), on: map)
            } else {
                blend = CameraBlend(from: CameraState(map.camera), start: CACurrentMediaTime(), duration: 0.35)
                startTicking()
            }
        }

        /// Gives the route line one width on the ground, measured where the car is. MapKit draws a pitched map
        /// from tiles of several zoom levels, and a width in points per tile made the line thin just ahead of
        /// the car and fat a little further on, stepping each time the car reached a new band of tiles.
        private func measureLineScale(_ map: MKMapView) {
            guard let renderer = selectedRenderer, map.bounds.width >= 100 else { return }
            var anchor = CGPoint(x: map.bounds.midX, y: map.bounds.midY)
            if CLLocationCoordinate2DIsValid(puck.coordinate), puck.coordinate.latitude != 0 || puck.coordinate.longitude != 0 {
                let point = map.convert(puck.coordinate, toPointTo: map)
                if map.bounds.insetBy(dx: 0, dy: 40).contains(point) { anchor = point }
            }
            let left = MKMapPoint(map.convert(CGPoint(x: anchor.x - 50, y: anchor.y), toCoordinateFrom: map))
            let right = MKMapPoint(map.convert(CGPoint(x: anchor.x + 50, y: anchor.y), toCoordinateFrom: map))
            let span = left.distance(to: right) / MKMetersPerMapPointAtLatitude(map.camera.centerCoordinate.latitude)
            guard span.isFinite, span > 0 else { return }
            renderer.setLineScale(MKZoomScale(100 / span))
        }

        private func reportBearing(of map: MKMapView) {
            let heading = map.camera.heading
            guard abs(heading - lastBearing) >= 1 else { return }
            lastBearing = heading
            Task { @MainActor [weak self] in self?.screen?.onBearing(heading) }
        }

        func mapView(_ mapView: MKMapView, rendererFor overlay: any MKOverlay) -> MKOverlayRenderer {
            guard let line = overlay as? MKPolyline else { return MKOverlayRenderer(overlay: overlay) }
            let style = strokes[ObjectIdentifier(line)] ?? .alternate
            if style == .selected {
                let renderer = RouteLineRenderer(line: line)
                selectedRenderer = renderer
                trimmed = nil
                trafficDrawn = nil
                trimRoute()
                updateTraffic()
                measureLineScale(mapView)
                return renderer
            }
            let renderer = MKPolylineRenderer(polyline: line)
            renderer.lineJoin = .round
            renderer.lineCap = .round
            switch style {
            case .selected:
                break
            case .walk:
                renderer.strokeColor = UIColor.darkGray.withAlphaComponent(0.9)
                renderer.lineWidth = 3
                renderer.lineDashPattern = [1, 6]
            case .alternate:
                renderer.strokeColor = UIColor(red: 0.47, green: 0.66, blue: 0.93, alpha: 0.85)
                renderer.lineWidth = 8
            }
            return renderer
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: any MKAnnotation) -> MKAnnotationView? {
            // One of Apple's own places, tapped: MapKit draws it.
            if annotation is MKMapFeatureAnnotation { return nil }
            if let marker = annotation as? RoadControlPin {
                let name = "NavigationRoadControl"
                let view = mapView.dequeueReusableAnnotationView(withIdentifier: name) as? RoadControlView
                    ?? RoadControlView(annotation: annotation, reuseIdentifier: name)
                view.annotation = annotation
                view.show(marker.control)
                return view
            }
            if let bubble = annotation as? RouteCalloutAnnotation {
                let name = "NavigationRouteCallout"
                let view = mapView.dequeueReusableAnnotationView(withIdentifier: name) as? RouteCalloutView
                    ?? RouteCalloutView(annotation: annotation, reuseIdentifier: name)
                view.annotation = annotation
                view.show(bubble.callout)
                return view
            }
            if annotation === puck {
                let name = "NavigationPuck"
                let view = mapView.dequeueReusableAnnotationView(withIdentifier: name) as? PuckView
                    ?? PuckView(annotation: annotation, reuseIdentifier: name)
                view.annotation = annotation
                pointPuck(view, in: mapView)
                return view
            }

            let name = "NavigationPin"
            let view = mapView.dequeueReusableAnnotationView(withIdentifier: name) as? MKMarkerAnnotationView
                ?? MKMarkerAnnotationView(annotation: annotation, reuseIdentifier: name)
            view.annotation = annotation
            let layer: MapPinLayering.Layer = [destination, arrival, droppedPin, parkedCar].contains { $0 === annotation } || annotation is StopPin
                ? .place : (annotation is AlertPin ? .incident : (annotation is NearbyAnnotation ? .result : .other))
            view.displayPriority = MapPinLayering.displayPriority(layer)
            view.zPriority = MapPinLayering.zPriority(layer)
            view.titleVisibility = .hidden
            view.subtitleVisibility = .hidden
            view.canShowCallout = false
            // Views are reused across pins, so each pin sets its own identifier.
            view.accessibilityLabel = annotation.title ?? nil
            view.accessibilityIdentifier = nil
            view.glyphText = nil
            if annotation === destination {
                styleDestination(view)
            } else if let stop = annotation as? StopPin {
                view.markerTintColor = UIColor(Color.redline)
                view.glyphText = "\(stop.number)"
                view.glyphImage = nil
                view.accessibilityIdentifier = "navigation.stopPin"
            } else if annotation === arrival {
                view.markerTintColor = .darkGray
                view.glyphImage = UIImage(systemName: "car.fill")
                view.accessibilityIdentifier = "navigation.arrivalPin"
            } else if annotation === droppedPin {
                view.markerTintColor = .systemRed
                view.glyphImage = UIImage(systemName: "mappin")
                view.accessibilityIdentifier = "navigation.droppedPin"
            } else if annotation === parkedCar {
                view.markerTintColor = .systemBlue
                view.glyphImage = UIImage(systemName: "parkingsign")
                view.accessibilityIdentifier = "navigation.parkedCarPin"
            } else if let marker = annotation as? AlertPin,
                      let alert = screen?.alerts.first(where: { $0.id == marker.alertID }) {
                view.markerTintColor = alert.kind == .speedCheck ? .systemIndigo : .systemOrange
                view.accessibilityIdentifier = "navigation.alertPin"
                view.glyphImage = UIImage(systemName: alert.mapSymbol)
            } else if let found = annotation as? NearbyAnnotation {
                view.markerTintColor = found.place.tint
                view.glyphImage = UIImage(systemName: found.place.symbol)
                // A found place is told apart by its name, so the map shows it where there is room.
                view.titleVisibility = .adaptive
                // A place along the route always shows what it adds to the trip.
                view.subtitleVisibility = found.place.subtitle == nil ? .adaptive : .visible
                view.accessibilityIdentifier = found.place.subtitle == nil ? "search.pin" : "alongRoute.pin"
            } else {
                return nil
            }
            return view
        }

        private var destinationLookShown: NearbyLook?

        /// The destination pin: the place's own icon and colour when Apple knows its kind, else the red pin.
        private func styleDestination(_ view: MKMarkerAnnotationView) {
            let look = screen?.destinationLook
            destinationLookShown = look
            if let look, look != .place {
                view.markerTintColor = UIColor(look.tint)
                view.glyphImage = UIImage(systemName: look.symbol)
            } else {
                view.markerTintColor = UIColor(Color.redline)
                view.glyphImage = UIImage(systemName: "mappin")
            }
            view.accessibilityIdentifier = "navigation.destinationPin"
        }

        /// One numbered pin per stop still ahead, rebuilt only when the stops change.
        private func updateStops(_ map: MKMapView, _ stops: [CLLocationCoordinate2D]) {
            let same = stops.count == stopPins.count && zip(stops, stopPins).allSatisfy {
                $0.latitude == $1.coordinate.latitude && $0.longitude == $1.coordinate.longitude
            }
            guard !same else { return }
            map.removeAnnotations(stopPins)
            stopPins = stops.enumerated().map { index, coordinate in
                let pin = StopPin(number: index + 1)
                pin.coordinate = coordinate.clampedForMap
                pin.title = "Stop \(index + 1)"
                return pin
            }
            map.addAnnotations(stopPins)
        }

        func mapView(_ mapView: MKMapView, didSelect view: MKAnnotationView) {
            if let annotation = view.annotation, annotation === droppedPin || annotation === parkedCar {
                mapView.deselectAnnotation(annotation, animated: false)
                if annotation === droppedPin { screen?.onPickDroppedPin() } else { screen?.onPickParkedCar() }
                return
            }
            if let bubble = view.annotation as? RouteCalloutAnnotation {
                mapView.deselectAnnotation(bubble, animated: false)
                if let route = screen?.routes.first(where: { $0.id == bubble.routeID }) { screen?.onPickRoute(route) }
                return
            }
            if let found = view.annotation as? NearbyAnnotation {
                mapView.deselectAnnotation(found, animated: false)
                screen?.onPickNearby(found.place.id)
                return
            }
            guard let marker = view.annotation as? AlertPin,
                  let alert = screen?.alerts.first(where: { $0.id == marker.alertID }) else { return }
            mapView.deselectAnnotation(marker, animated: false)
            screen?.onPickAlert(alert)
        }

        /// A tap on one of Apple's businesses or landmarks. Apple is asked what the place is, and the screen
        /// then shows its card with the destination flag on it, so the map's own selection is let go at once.
        func mapView(_ mapView: MKMapView, didSelect annotation: any MKAnnotation) {
            guard let feature = annotation as? MKMapFeatureAnnotation else { return }
            mapView.deselectAnnotation(feature, animated: false)
            guard let screen, screen.selectsPlaces else { return }
            // While routes are being chosen a tap on a line picks that route, so a place under a line gives way.
            if !screen.guiding, screen.routes.count > 1 {
                let point = mapView.convert(feature.coordinate, toPointTo: mapView)
                if route(near: point, within: 30, of: screen.routes, on: mapView) != nil { return }
            }
            placeRequest?.cancel()
            let request = MKMapItemRequest(mapFeatureAnnotation: feature)
            placeRequest = request
            request.getMapItem { [weak self] item, _ in
                Task { @MainActor [weak self] in
                    guard let self, self.placeRequest === request else { return }
                    self.placeRequest = nil
                    guard let item, let screen = self.screen, screen.selectsPlaces else { return }
                    screen.onPickPlace(item)
                }
            }
        }

        private func addRoute(_ line: MKPolyline, style: Stroke, to map: MKMapView) {
            strokes[ObjectIdentifier(line)] = style
            map.addOverlay(line, level: .aboveRoads)
        }

        /// Adds, moves or removes one pin, touching the map only when something changed. An `exact` pin is
        /// drawn at the coordinate as given, and an invalid one is not drawn.
        private func set(_ annotation: MKPointAnnotation, coordinate: CLLocationCoordinate2D?, title: String,
                         on map: MKMapView, exact: Bool = false) {
            let contained = map.annotations.contains { $0 === annotation }
            let coordinate = exact ? coordinate.flatMap(NavigationMapSurface.droppedCoordinate) : coordinate
            if let coordinate {
                let mapped = exact ? coordinate : coordinate.clampedForMap
                if annotation.coordinate.latitude != mapped.latitude || annotation.coordinate.longitude != mapped.longitude {
                    annotation.coordinate = mapped
                }
                if !contained {
                    annotation.title = title
                    map.addAnnotation(annotation)
                }
            } else if contained {
                map.removeAnnotation(annotation)
            }
        }

        private func fitRoutes(_ routes: [DrivingRoute], on map: MKMapView, animated: Bool) {
            // Fits inside the map left between the measured header, bottom panel, camera keys and speed
            // readout. When they leave too little open map, the camera stays put rather than fitting the
            // route under them; a smaller HUD or a resize changes the camera key and fits it again.
            guard let padding = NavigationMapFraming.overviewPadding(screen?.obstruction ?? MapObstruction(),
                                                                     safeArea: map.safeAreaInsets,
                                                                     size: map.bounds.size) else { return }
            let bounds: MKMapRect
            if let first = routes.first {
                bounds = routes.dropFirst().reduce(first.polyline.boundingMapRect) { $0.union($1.polyline.boundingMapRect) }
            } else if let screen, let destination = screen.destination, CLLocationCoordinate2DIsValid(destination) {
                // Routes still on their way: the car and the place are framed now, so the map is already over
                // the drive (and its tiles loading) when the routes land.
                var points = [MKMapPoint(destination.clampedForMap)]
                if let car = screen.position?.coordinate, CLLocationCoordinate2DIsValid(car) { points.append(MKMapPoint(car.clampedForMap)) }
                let xs = points.map(\.x), ys = points.map(\.y)
                bounds = MKMapRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
            } else {
                return
            }
            let width = max(2200, bounds.size.width)
            let height = max(2200, bounds.size.height)
            let fitted = MKMapRect(x: bounds.midX - width / 2, y: bounds.midY - height / 2, width: width, height: height)
            frame(fitted, padding: padding, on: map, animated: animated)
        }

        /// Puts `rect` exactly in the open map inside `padding`, flat and north up. MapKit's own edge padding
        /// is not used: it stacks on the map's safe area and layout margins, so a tall panel left a sliver of
        /// map and the route was drawn a few pixels wide over a whole country. The camera is placed, read
        /// back and corrected before anything is drawn, then eased there from where it was (or cut to, when
        /// it is far off, so the map never flies through a zoom that shows only empty tiles).
        private func frame(_ rect: MKMapRect, padding: UIEdgeInsets, on map: MKMapView, animated: Bool) {
            let size = map.bounds.size
            guard let target = NavigationMapFraming.visibleRect(fitting: rect, padding: padding, size: size) else { return }
            let start = map.camera.copy() as? MKMapCamera
            var request = target
            for _ in 0..<3 {
                map.setVisibleMapRect(request, animated: false)
                let camera = map.camera
                if camera.pitch != 0 || camera.heading != 0 {
                    camera.pitch = 0
                    camera.heading = 0
                    map.setCamera(camera, animated: false)
                }
                guard let shown = NavigationMapFraming.shownRect(map) else { break }
                guard let next = NavigationMapFraming.corrected(request, shown: shown, target: target) else { break }
                request = next
            }
            guard let start else { return }
            let end = map.camera.copy() as! MKMapCamera
            let ratio = max(start.centerCoordinateDistance, 1) / max(end.centerCoordinateDistance, 1)
            let apart = MKMapPoint(start.centerCoordinate.clampedForMap).distance(to: MKMapPoint(end.centerCoordinate.clampedForMap))
            let near = ratio < 6 && ratio > 1 / 6 && apart < max(start.centerCoordinateDistance, end.centerCoordinateDistance) * 1.5
            guard animated, near, map.window != nil else { return }
            map.setCamera(start, animated: false)
            map.setCamera(end, animated: true)
        }

        /// Fits the nearest found places and the car in the map left open, north up and flat. One far result
        /// does not shrink the rest to dots: the nearest ten set the frame.
        private func fitNearby(_ places: [NearbyPin], on map: MKMapView, animated: Bool) {
            guard let screen, !places.isEmpty,
                  let padding = NavigationMapFraming.overviewPadding(screen.obstruction, safeArea: map.safeAreaInsets,
                                                                     size: map.bounds.size) else { return }
            var points = places.prefix(10).map { MKMapPoint($0.coordinate.clampedForMap) }
            if let car = screen.position?.coordinate, CLLocationCoordinate2DIsValid(car) {
                points.append(MKMapPoint(car.clampedForMap))
            }
            let xs = points.map(\.x)
            let ys = points.map(\.y)
            guard let left = xs.min(), let right = xs.max(), let top = ys.min(), let bottom = ys.max() else { return }
            let width = max(2200, right - left)
            let height = max(2200, bottom - top)
            let fitted = MKMapRect(x: (left + right) / 2 - width / 2, y: (top + bottom) / 2 - height / 2,
                                   width: width, height: height)
            frame(fitted, padding: padding, on: map, animated: animated)
        }

        private func lookAhead(from coordinate: CLLocationCoordinate2D, heading: Double, distance: Double) -> CLLocationCoordinate2D {
            let origin = MKMapPoint(coordinate)
            let angle = heading * .pi / 180
            let length = MKMapPointsPerMeterAtLatitude(coordinate.latitude) * distance
            let worldWidth = MKMapRect.world.size.width
            let x = (origin.x + sin(angle) * length + worldWidth).truncatingRemainder(dividingBy: worldWidth)
            let shifted = MKMapPoint(x: x, y: origin.y - cos(angle) * length)
            return shifted.coordinate.clampedForMap
        }

        private func squaredDistance(from touch: CGPoint, toSegment start: CGPoint, _ end: CGPoint) -> CGFloat {
            let dx = end.x - start.x
            let dy = end.y - start.y
            let length = dx * dx + dy * dy
            guard length > 0 else { return .infinity }
            let ratio = min(1, max(0, ((touch.x - start.x) * dx + (touch.y - start.y) * dy) / length))
            let x = touch.x - (start.x + ratio * dx)
            let y = touch.y - (start.y + ratio * dy)
            return x * x + y * y
        }

        private enum Stroke { case selected, alternate, walk }

        /// A fix as drawn: its time, place and route distance.
        private struct FixKey: Equatable {
            let timestamp: Date
            let latitude: Double
            let longitude: Double
            let routeProgress: Double?

            init(_ position: NavigationPosition) {
                timestamp = position.timestamp
                latitude = position.coordinate.latitude
                longitude = position.coordinate.longitude
                routeProgress = position.routeProgress
            }
        }

        private final class RoadControlPin: MKPointAnnotation {
            let control: NavigationRoadControl

            init(control: NavigationRoadControl) {
                self.control = control
                super.init()
            }
        }

        private struct CameraKey: Equatable {
            let mode: NavigationCameraMode
            let request: UUID
            let pitch: Double
            let routeIDs: [UUID]
            let guiding: Bool
            let style: RouteMapStyle
            let framing: MapObstruction
        }

        private final class StopPin: MKPointAnnotation {
            let number: Int
            init(number: Int) {
                self.number = number
                super.init()
            }
        }

        private final class AlertPin: MKPointAnnotation {
            let alertID: UUID

            init(alertID: UUID) {
                self.alertID = alertID
                super.init()
            }
        }

        private final class NearbyAnnotation: MKPointAnnotation {
            let place: NearbyPin

            init(_ place: NearbyPin) {
                self.place = place
                super.init()
                coordinate = place.coordinate.clampedForMap
                title = place.title
                subtitle = place.subtitle
            }
        }
    }
}

// MARK: Presentation

/// How map pins share the screen. Places, incidents and the few mapped road controls are all required,
/// so MapKit never drops an incident because a stop sign or signal sits on top of it. Drawing order puts
/// incidents above controls and places above both; the car stays on top of everything.
enum MapPinLayering {
    enum Layer { case place, incident, roadControl, result, other }

    static func displayPriority(_ layer: Layer) -> MKFeatureDisplayPriority {
        layer == .other ? .defaultHigh : .required
    }

    static func zPriority(_ layer: Layer) -> MKAnnotationViewZPriority {
        let base = MKAnnotationViewZPriority.defaultUnselected.rawValue
        return switch layer {
        case .place: MKAnnotationViewZPriority(rawValue: base + 2)
        case .incident: MKAnnotationViewZPriority(rawValue: base + 1)
        case .roadControl: MKAnnotationViewZPriority(rawValue: base - 1)
        case .result, .other: .defaultUnselected
        }
    }
}

/// One place a nearby search found, as the map draws it.
struct NearbyPin: Identifiable {
    let id: UUID
    let coordinate: CLLocationCoordinate2D
    let title: String
    let symbol: String
    let tint: UIColor
    /// A second line under the name, such as "Adds 4 min" for a place along the route.
    var subtitle: String? = nil
}

/// Map-view insets, in points, covered by floating controls. Measured from rendered frames and rounded up
/// to 4 pt, so text that only changes width never moves the camera.
struct MapObstruction: Equatable {
    var top = 0.0
    var left = 0.0
    var bottom = 0.0
    var right = 0.0

    /// Insets of the given frames against the map's own frame, all in one coordinate space. A frame that
    /// does not overlap the map is ignored.
    static func measured(map: CGRect, top: CGRect?, bottom: CGRect?, left: CGRect?, right: CGRect?) -> MapObstruction {
        guard map.width > 0, map.height > 0 else { return MapObstruction() }
        func inset(_ frame: CGRect?, _ edge: (CGRect) -> CGFloat, limit: CGFloat) -> Double {
            guard let frame, frame.width > 0, frame.height > 0, frame.intersects(map) else { return 0 }
            let value = min(limit, max(0, edge(frame)))
            return Double((value / 4).rounded(.up) * 4)
        }
        return MapObstruction(top: inset(top, { $0.maxY - map.minY }, limit: map.height),
                              left: inset(left, { $0.maxX - map.minX }, limit: map.width),
                              bottom: inset(bottom, { map.maxY - $0.minY }, limit: map.height),
                              right: inset(right, { map.maxX - $0.minX }, limit: map.width))
    }
}

/// Screen framing for the follow camera and the route overview, from the measured HUD.
///
/// MapKit centres the camera on the view, and a ground point `fraction` of the camera distance behind the
/// centre is drawn `focal * tan(angle)` below it, where the angle depends only on the pitch and the fraction.
/// So the car's height on screen does not change with speed, and one measured focal length frames it.
enum NavigationMapFraming {
    /// Half the drawn car arrow with its keyline, rounded up so a turned arrow stays clear too.
    static let markerRadius = 24.0
    /// Gap kept between the car and the panel below it.
    static let clearance = 14.0
    /// Focal length over view height measured on the guidance fixture, used until the map has been measured.
    static let fallbackFocalRatio = 1.75

    /// Angle below the view axis, in radians, of a ground point `fraction` of the camera distance behind
    /// the camera centre. Negative fractions lie ahead of the centre, above the axis.
    static func screenAngle(pitch: Double, fraction: Double) -> Double {
        let p = pitch * .pi / 180
        return p - atan((sin(p) - fraction) / cos(p))
    }

    /// Inverse of `screenAngle`.
    static func fraction(pitch: Double, angle: Double) -> Double {
        let p = pitch * .pi / 180
        return sin(p) - cos(p) * tan(p - angle)
    }

    /// Focal length in points from one measured drop on screen. Nil when the measurement says nothing.
    static func focalLength(pitch: Double, fraction: Double, screenDrop: Double) -> Double? {
        let angle = screenAngle(pitch: pitch, fraction: fraction)
        guard angle.isFinite, angle > 0.01, screenDrop.isFinite, screenDrop > 4 else { return nil }
        return screenDrop / tan(angle)
    }

    /// The look-ahead fraction for the follow camera. It is `base` unless that would draw the car within
    /// `clearance` of the bottom panel; then it is just short enough to keep the car clear. When the header
    /// and the panel leave no room for that, the car sits in the middle of the open band. The look-ahead
    /// never puts the focus more than 0.3 of the distance behind the car.
    ///
    /// `lift` aims the car that many points higher than its place over the panel, though never into the
    /// header's own clearance. It is what the map was seen to draw the car lower by: see `grownLift`.
    static func followLookAhead(base: Double, pitch: Double, focal: Double, centerOffset: Double,
                                height: Double, obstruction: MapObstruction, lift: Double = 0) -> Double {
        guard obstruction.bottom > 0, focal.isFinite, focal > 0, height > 0, pitch.isFinite,
              (0..<80).contains(pitch) else { return base }
        let middle = height / 2 + centerOffset
        let usual = middle + focal * tan(screenAngle(pitch: pitch, fraction: base))
        let panelLine = height - obstruction.bottom - clearance - markerRadius
        let highest = obstruction.top + clearance + markerRadius
        let lowest = lift.isFinite && lift > 0 && panelLine >= highest ? max(highest, panelLine - lift) : panelLine
        guard usual > lowest else { return base }
        let target = panelLine >= highest ? lowest : (obstruction.top + height - obstruction.bottom) / 2
        let value = fraction(pitch: pitch, angle: atan((target - middle) / focal))
        guard value.isFinite else { return base }
        return max(-0.3, min(base, value))
    }

    /// Furthest the drawn car may sit into its clearance before the framing is corrected.
    static let liftTolerance = 6.0
    /// Most the framing is ever corrected by, in points.
    static let maximumLift = 80.0

    /// The lift after one look at the drawn car, or nil when the lift stays as it is. `drawnCenter` is the
    /// height on screen of the car's centre as the map drew it, and `expectedCenter` is where the framing
    /// reckoned it would be. The car is corrected only when it sits more than `liftTolerance` into its
    /// clearance over the bottom panel, and the lift is then all the framing was short by. A reading further
    /// out than `maximumLift` is a marker the map has not placed yet, not a framing error, and is ignored.
    /// The lift never shrinks here: a new layout starts it again.
    static func grownLift(_ lift: Double, drawnCenter: Double, expectedCenter: Double, height: Double,
                          obstruction: MapObstruction) -> Double? {
        guard obstruction.bottom > 0, height > 0, drawnCenter.isFinite, expectedCenter.isFinite,
              lift.isFinite, lift >= 0, lift < maximumLift else { return nil }
        let panelLine = height - obstruction.bottom - clearance - markerRadius
        // No room between the header and the panel: the car is in the middle of the open band and stays there.
        guard panelLine >= obstruction.top + clearance + markerRadius else { return nil }
        let over = drawnCenter - panelLine
        guard over > liftTolerance, over <= maximumLift else { return nil }
        let grown = min(maximumLift, max(lift, drawnCenter - expectedCenter))
        return grown > lift ? grown : nil
    }

    /// The whole view's map rect that shows `rect` as large as it fits, centred in the open map inside
    /// `padding`. Nil for an empty view or open map.
    static func visibleRect(fitting rect: MKMapRect, padding: UIEdgeInsets, size: CGSize) -> MKMapRect? {
        let openWidth = Double(size.width - padding.left - padding.right)
        let openHeight = Double(size.height - padding.top - padding.bottom)
        guard openWidth > 1, openHeight > 1, rect.size.width > 0, rect.size.height > 0 else { return nil }
        let scale = max(rect.size.width / openWidth, rect.size.height / openHeight)
        let centreX = Double(padding.left) + openWidth / 2
        let centreY = Double(padding.top) + openHeight / 2
        return MKMapRect(x: rect.midX - centreX * scale, y: rect.midY - centreY * scale,
                         width: Double(size.width) * scale, height: Double(size.height) * scale)
    }

    /// The map rect the whole view shows now, read from its corners. Nil when the map can't say.
    static func shownRect(_ map: MKMapView) -> MKMapRect? {
        let size = map.bounds.size
        let a = MKMapPoint(map.convert(.zero, toCoordinateFrom: map))
        let b = MKMapPoint(map.convert(CGPoint(x: size.width, y: size.height), toCoordinateFrom: map))
        guard a.x.isFinite, a.y.isFinite, b.x.isFinite, b.y.isFinite, b.x > a.x, b.y > a.y else { return nil }
        return MKMapRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y)
    }

    /// The next rect to ask MapKit for, given that asking `request` showed `shown` instead of `target`.
    /// Nil once the shown rect is within 2% of the target in size and place.
    static func corrected(_ request: MKMapRect, shown: MKMapRect, target: MKMapRect) -> MKMapRect? {
        let scale = target.size.width / shown.size.width
        let dx = target.midX - shown.midX
        let dy = target.midY - shown.midY
        guard scale.isFinite, scale > 0 else { return nil }
        if abs(scale - 1) < 0.02, abs(dx) < target.size.width * 0.02, abs(dy) < target.size.height * 0.02 { return nil }
        let width = request.size.width * scale
        let height = request.size.height * scale
        return MKMapRect(x: request.midX + dx - width / 2, y: request.midY + dy - height / 2, width: width, height: height)
    }

    /// Least open map, in points along each axis, worth fitting a route into.
    static let minimumOverviewBand = 120.0

    /// Edge padding for fitting a route: what the measured HUD or the system safe area actually covers, plus
    /// a small margin. Padding never drops below the covered edge, so a route end is never fitted under a
    /// panel; on a crowded axis only the margin gives way, down to `minimumOverviewBand` of open map. Nil when
    /// the panels leave less than that on either axis: the caller then keeps the current camera instead.
    static func overviewPadding(_ obstruction: MapObstruction, safeArea: UIEdgeInsets, size: CGSize) -> UIEdgeInsets? {
        func pair(_ low: Double, _ high: Double, margin: Double, length: Double) -> (Double, Double)? {
            let open = length - low - high
            guard open.isFinite, open >= minimumOverviewBand else { return nil }
            let spare = min(margin, (open - minimumOverviewBand) / 2)
            return (low + spare, high + spare)
        }
        guard let vertical = pair(max(obstruction.top, Double(safeArea.top)), max(obstruction.bottom, Double(safeArea.bottom)),
                                  margin: 16, length: Double(size.height)),
              let horizontal = pair(max(obstruction.left, Double(safeArea.left)), max(obstruction.right, Double(safeArea.right)),
                                    margin: 12, length: Double(size.width)) else { return nil }
        return UIEdgeInsets(top: vertical.0, left: horizontal.0, bottom: vertical.1, right: horizontal.1)
    }
}

/// The lift the follow framing has learned for one layout of the map.
private struct FramingLift {
    private var height = 0.0
    private var pitch = 0.0
    private var bottom = 0.0
    private(set) var points = 0.0

    /// The lift for this layout. A new view height or pitch, or a shorter bottom panel, starts from none
    /// again. A panel that grew keeps it, and so does a header that changed, so the car does not dip under
    /// the panel each time the turn banner takes another line.
    mutating func current(height: Double, pitch: Double, bottom: Double) -> Double {
        if height != self.height || pitch != self.pitch || bottom < self.bottom { points = 0 }
        self.height = height
        self.pitch = pitch
        self.bottom = bottom
        return points
    }

    mutating func grow(to points: Double) {
        self.points = max(self.points, points)
    }
}

/// A map camera as plain numbers, so two of them can be mixed.
private struct CameraState {
    var x: Double
    var y: Double
    var distance: Double
    var heading: Double
    var pitch: Double

    init(x: Double, y: Double, distance: Double, heading: Double, pitch: Double) {
        self.x = x
        self.y = y
        self.distance = distance
        self.heading = heading
        self.pitch = pitch
    }

    init(_ camera: MKMapCamera) {
        let center = MKMapPoint(camera.centerCoordinate)
        self.init(x: center.x, y: center.y, distance: camera.centerCoordinateDistance,
                  heading: camera.heading, pitch: Double(camera.pitch))
    }

    func mixed(with other: CameraState, by progress: Double) -> CameraState {
        // The map wraps at the date line and a bearing wraps at north. Both take the short way
        // round, so a recentre near 180 degrees of longitude never pans across the globe.
        let world = MKMapRect.world.size.width
        let across = Self.shortest(from: x, to: other.x, around: world)
        let turn = Self.shortest(from: heading, to: other.heading, around: 360)
        // Height is mixed as a ratio, so a zoom reads as even from start to end.
        let height = distance > 0 && other.distance > 0
            ? distance * pow(other.distance / distance, progress)
            : other.distance
        return CameraState(x: Self.wrapped(x + across * progress, around: world),
                           y: y + (other.y - y) * progress,
                           distance: height,
                           heading: Self.wrapped(heading + turn * progress, around: 360),
                           pitch: pitch + (other.pitch - pitch) * progress)
    }

    /// Signed shortest way from one value to another on a circle of the given size.
    private static func shortest(from start: Double, to end: Double, around size: Double) -> Double {
        var delta = (end - start).truncatingRemainder(dividingBy: size)
        if delta > size / 2 { delta -= size }
        if delta < -size / 2 { delta += size }
        return delta
    }

    /// The value brought into zero up to, and not including, `size`.
    private static func wrapped(_ value: Double, around size: Double) -> Double {
        let remainder = value.truncatingRemainder(dividingBy: size)
        let positive = remainder < 0 ? remainder + size : remainder
        return positive >= size ? 0 : positive
    }
}

/// The camera easing back onto the car: after a recentre, a pitch change, or a small shift
/// that had left it behind. The frame tick mixes from `from` to the car's live follow camera.
private struct CameraBlend {
    let from: CameraState
    let start: CFTimeInterval
    let duration: CFTimeInterval

    func progress(at time: CFTimeInterval) -> Double {
        let linear = min(1, max(0, (time - start) / duration))
        return 1 - (1 - linear) * (1 - linear) * (1 - linear)
    }
}

/// The map area a trim changes: both cut points and every route vertex between the old and the new
/// resume index, in either direction. Out-and-back routes and loops put dropped vertices far from both cuts.
enum RouteTrimDamage {
    static func rect(points: UnsafeBufferPointer<MKMapPoint>, from previous: MKMapPoint, resume previousIndex: Int,
                     to point: MKMapPoint, resume index: Int, pad: Double) -> MKMapRect {
        var minX = min(point.x, previous.x), maxX = max(point.x, previous.x)
        var minY = min(point.y, previous.y), maxY = max(point.y, previous.y)
        let low = max(0, min(previousIndex, index)), high = min(points.count, max(previousIndex, index))
        if low < high {
            for vertex in points[low..<high] {
                minX = min(minX, vertex.x); maxX = max(maxX, vertex.x)
                minY = min(minY, vertex.y); maxY = max(maxY, vertex.y)
            }
        }
        return MKMapRect(x: minX - pad, y: minY - pad, width: maxX - minX + pad * 2, height: maxY - minY + pad * 2)
    }
}

/// The selected route: a deep blue casing under a bold route blue line. The line starts under the car:
/// only its path is rebuilt as the car moves, never the overlay, so the map does not flicker.
private final class RouteLineRenderer: MKOverlayRenderer {
    /// Route blue, as drivers know it from Apple Maps. Red and yellow on a map read as traffic, so the route
    /// line stays clear of them and traffic beside it is never mistaken for the route.
    static let blue = UIColor(red: 0.04, green: 0.52, blue: 1, alpha: 1)
    private let line: MKPolyline
    // MapKit draws tiles on its own threads. Each draw takes one immutable path under the lock; the main
    // thread only ever swaps in a new path, so a tile never sees a path that is being changed or cleared.
    private let lock = NSLock()
    private var snapshot: CGPath?
    private var cut: MKMapPoint?
    private var resume: Int?
    /// The smallest zoom scale drawn lately, so a partial redraw always covers the casing.
    private var drawnScale: MKZoomScale?
    /// One zoom scale for every tile, so the line keeps one width on the ground. Nil uses each tile's own.
    private var lineScale: MKZoomScale?

    /// Sets the scale the line widths are measured at. Small changes are left alone, so a camera that
    /// moves a little does not redraw the line.
    func setLineScale(_ scale: MKZoomScale) {
        lock.lock()
        let old = lineScale
        let changed = old.map { abs(scale / $0 - 1) > 0.2 } ?? true
        if changed { lineScale = scale }
        lock.unlock()
        if changed { setNeedsDisplay() }
    }

    init(line: MKPolyline) {
        self.line = line
        super.init(overlay: line)
        snapshot = makePath(from: nil, resume: 0)
    }

    /// Starts the line at `point`, then follows the route from vertex `index`. Nil draws the whole route.
    /// The whole line is redrawn, so no cached tile keeps an older start.
    func trim(at point: MKMapPoint?, before index: Int) {
        let path = makePath(from: point, resume: index)
        lock.lock()
        snapshot = path
        cut = point
        resume = point == nil ? nil : index
        lock.unlock()
        // Every tile is redrawn. A partial redraw left tiles drawn at another zoom with an older start,
        // which showed as a short stub of line ahead of the car that grew and snapped back while driving.
        setNeedsDisplay()
    }

    private var trafficPaths: [(path: CGPath, heavy: Bool)] = []

    /// The slow stretches ahead of `progress`, drawn over the route blue in traffic colors.
    func setTraffic(_ stretches: [TrafficStretch], on line: NavigationLine, from progress: Double) {
        let paths = stretches.compactMap { stretch -> (path: CGPath, heavy: Bool)? in
            let start = max(stretch.start, progress)
            guard stretch.end - start > 5 else { return nil }
            let path = CGMutablePath()
            // The route's own vertices, so the traffic color sits exactly on the blue line through every curve.
            for coordinate in line.coordinates(from: start, to: stretch.end) {
                let point = point(for: MKMapPoint(coordinate))
                if path.isEmpty { path.move(to: point) } else { path.addLine(to: point) }
            }
            return path.isEmpty ? nil : (path.copy() ?? path, stretch.heavy)
        }
        lock.lock()
        trafficPaths = paths
        lock.unlock()
        setNeedsDisplay()
    }

    private func makePath(from start: MKMapPoint?, resume: Int) -> CGPath? {
        let count = line.pointCount
        guard count > 1 else { return nil }
        let points = line.points()
        let path = CGMutablePath()
        if let start, resume < count {
            path.move(to: point(for: start))
            for index in resume..<count { path.addLine(to: point(for: points[index])) }
        } else {
            path.move(to: point(for: points[0]))
            for index in 1..<count { path.addLine(to: point(for: points[index])) }
        }
        return path.copy()
    }

    override func draw(_ mapRect: MKMapRect, zoomScale: MKZoomScale, in context: CGContext) {
        lock.lock()
        let path = snapshot
        let traffic = trafficPaths
        drawnScale = min(drawnScale ?? zoomScale, zoomScale)
        let scale = lineScale ?? zoomScale
        lock.unlock()
        guard let path else { return }
        context.setLineJoin(.round)
        context.setLineCap(.round)
        // One bold solid line, about a lane wide: a deep blue casing and the bright route blue, so nothing
        // under it shows through and it reads at a glance over any road, label or traffic color.
        let casing = UIColor(red: 0.0, green: 0.22, blue: 0.55, alpha: 1)
        let strokes: [(color: UIColor, width: CGFloat, blend: CGBlendMode)] =
            [(casing, 17, .normal), (Self.blue, 12, .normal)]
        for stroke in strokes {
            context.setBlendMode(stroke.blend)
            context.setStrokeColor(stroke.color.cgColor)
            context.setLineWidth(stroke.width / scale)
            context.addPath(path)
            context.strokePath()
        }
        // Traffic replaces the line where it is: its own darker casing, then Apple's amber or red over the full
        // width, so no route blue shows under or beside a slow stretch. Butt caps keep each end square.
        context.setLineCap(.butt)
        for stretch in traffic {
            context.setStrokeColor((stretch.heavy ? Self.heavyCasing : Self.slowCasing).cgColor)
            context.setLineWidth(17.5 / scale)
            context.addPath(stretch.path)
            context.strokePath()
            context.setStrokeColor((stretch.heavy ? Self.heavy : Self.slow).cgColor)
            context.setLineWidth(12.5 / scale)
            context.addPath(stretch.path)
            context.strokePath()
        }
        context.setBlendMode(.normal)
    }

    static let slow = UIColor(red: 1, green: 0.72, blue: 0.12, alpha: 1)
    static let heavy = UIColor(red: 0.93, green: 0.2, blue: 0.16, alpha: 1)
    static let slowCasing = UIColor(red: 0.62, green: 0.4, blue: 0.0, alpha: 1)
    static let heavyCasing = UIColor(red: 0.5, green: 0.06, blue: 0.05, alpha: 1)
}

/// A mapped stop sign or traffic signal: a small symbol at the mapped node. It shows no light phase.
final class RoadControlView: MKAnnotationView {
    override init(annotation: (any MKAnnotation)?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        // The upstream selector caps this small set. MapKit must not silently hide every control
        // behind base-map labels; its drawing order still stays below incidents, normal pins and the car.
        displayPriority = MapPinLayering.displayPriority(.roadControl)
        zPriority = MapPinLayering.zPriority(.roadControl)
        collisionMode = .circle
        canShowCallout = false
        // Not a touch target: a tap still reaches the route under it.
        isEnabled = false
        isAccessibilityElement = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    func show(_ control: NavigationRoadControl) {
        image = control.kind == .stop ? Self.stop : Self.signal
        accessibilityLabel = control.title
        accessibilityHint = control.detail
        accessibilityIdentifier = "navigation.roadControl.\(control.kind.rawValue)"
    }

    /// A red octagon with a white rim and the word STOP.
    private static let stop: UIImage = UIGraphicsImageRenderer(size: CGSize(width: 22, height: 22)).image { _ in
        let octagon = UIBezierPath()
        for corner in 0..<8 {
            let angle = (CGFloat(corner) + 0.5) * .pi / 4
            let point = CGPoint(x: 11 + cos(angle) * 10, y: 11 + sin(angle) * 10)
            if corner == 0 { octagon.move(to: point) } else { octagon.addLine(to: point) }
        }
        octagon.close()
        UIColor.white.setFill()
        octagon.fill()
        let inner = UIBezierPath()
        for corner in 0..<8 {
            let angle = (CGFloat(corner) + 0.5) * .pi / 4
            let point = CGPoint(x: 11 + cos(angle) * 8.6, y: 11 + sin(angle) * 8.6)
            if corner == 0 { inner.move(to: point) } else { inner.addLine(to: point) }
        }
        inner.close()
        UIColor(red: 0.78, green: 0.06, blue: 0.08, alpha: 1).setFill()
        inner.fill()
        let text = NSAttributedString(string: "STOP", attributes: [
            .font: UIFont.systemFont(ofSize: 5.6, weight: .heavy), .foregroundColor: UIColor.white])
        let size = text.size()
        text.draw(at: CGPoint(x: 11 - size.width / 2, y: 11 - size.height / 2))
    }

    /// A signal head with its three lamps, all drawn alike: the phase is not known.
    private static let signal: UIImage = UIGraphicsImageRenderer(size: CGSize(width: 14, height: 24)).image { _ in
        let body = UIBezierPath(roundedRect: CGRect(x: 1, y: 1, width: 12, height: 22), cornerRadius: 3.5)
        UIColor(white: 0.12, alpha: 1).setFill()
        body.fill()
        UIColor.white.withAlphaComponent(0.85).setStroke()
        body.lineWidth = 1.2
        body.stroke()
        let lamps = [UIColor(red: 0.93, green: 0.26, blue: 0.21, alpha: 1),
                     UIColor(red: 0.98, green: 0.74, blue: 0.18, alpha: 1),
                     UIColor(red: 0.23, green: 0.78, blue: 0.38, alpha: 1)]
        for (index, lamp) in lamps.enumerated() {
            lamp.setFill()
            UIBezierPath(ovalIn: CGRect(x: 4, y: 3.5 + CGFloat(index) * 6, width: 6, height: 5)).fill()
        }
    }
}

/// The display link keeps its target alive, so it holds this relay and not the coordinator.
@MainActor
private final class TickRelay: NSObject {
    private weak var coordinator: NavigationMapSurface.Coordinator?

    init(_ coordinator: NavigationMapSurface.Coordinator) {
        self.coordinator = coordinator
    }

    @objc func step(_ link: CADisplayLink) {
        guard let coordinator else {
            link.invalidate()
            return
        }
        coordinator.tick(at: link.targetTimestamp)
    }
}

/// The car on the map: a compact blue arrow that points the way the car is heading, with a
/// white keyline and a soft shadow so it reads on the light map and on satellite imagery.
/// Until a heading is known it is a dot, since an arrow would claim a direction.
private final class PuckView: MKAnnotationView {
    var directional = true {
        didSet {
            if oldValue != directional { image = directional ? Self.arrow : Self.dot }
        }
    }

    override init(annotation: (any MKAnnotation)?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        image = Self.arrow
        displayPriority = .required
        zPriority = .max
        collisionMode = .circle
        canShowCallout = false
        // Not a touch target: a tap near the car still reaches the route under it.
        isEnabled = false
        isAccessibilityElement = true
        accessibilityLabel = "Your location"
        accessibilityIdentifier = "navigation.marker"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    private static let arrow = art(symbol: "location.north.fill", pointSize: 23)
    private static let dot = art(symbol: "circle.fill", pointSize: 14)

    /// Draws the symbol once as a plain bitmap: white keyline with one shared shadow, blue on top.
    private static func art(symbol: String, pointSize: CGFloat) -> UIImage {
        let configuration = UIImage.SymbolConfiguration(pointSize: pointSize, weight: .bold)
        guard let glyph = UIImage(systemName: symbol, withConfiguration: configuration) else { return UIImage() }
        let fill = glyph.withTintColor(UIColor(red: 0.04, green: 0.45, blue: 0.98, alpha: 1), renderingMode: .alwaysOriginal)
        let line = glyph.withTintColor(.white, renderingMode: .alwaysOriginal)
        let keyline: CGFloat = 2.5
        let margin = keyline + 4
        let size = CGSize(width: glyph.size.width + margin * 2, height: glyph.size.height + margin * 2)
        return UIGraphicsImageRenderer(size: size).image { renderer in
            let context = renderer.cgContext
            let origin = CGPoint(x: margin, y: margin)
            context.saveGState()
            context.setShadow(offset: CGSize(width: 0, height: 1), blur: 3,
                              color: UIColor.black.withAlphaComponent(0.45).cgColor)
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            for step in 0..<16 {
                let angle = CGFloat(step) / 16 * 2 * .pi
                line.draw(at: CGPoint(x: origin.x + cos(angle) * keyline, y: origin.y + sin(angle) * keyline))
            }
            context.endTransparencyLayer()
            context.restoreGState()
            fill.draw(at: origin)
        }
    }
}

extension NavigationAlert.Kind {
    var mapSymbol: String {
        switch self {
        case .hazard: "exclamationmark.triangle.fill"
        case .speedCheck: "eye.fill"
        case .weather: "cloud.heavyrain.fill"
        case .roadwork: "cone.fill"
        case .advisory: "info.circle.fill"
        }
    }
}

extension NavigationAlert {
    /// A fixed camera from map data reads as a camera. A driver's own speed-check report keeps the eye.
    var mapSymbol: String {
        kind == .speedCheck && source == "OpenStreetMap" ? "camera.fill" : kind.mapSymbol
    }
}
