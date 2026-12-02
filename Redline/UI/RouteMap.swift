import MapKit
import SwiftUI

extension TripPoint {
    var mapCoordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude).clampedForMap
    }
}

extension CLLocationCoordinate2D {
    var clampedForMap: Self {
        // Apple Maps uses a Mercator projection, which has no finite coordinate at the poles.
        let edge = 85.051_128_78
        return Self(latitude: min(edge, max(-edge, latitude)), longitude: longitude)
    }
}

enum RouteMapStyle: String, CaseIterable, Identifiable {
    case standard = "Standard"
    case satellite = "Satellite"

    var id: Self { self }
}

enum RouteMapLayer: String, CaseIterable, Identifiable {
    case speed = "Speed"
    case routes = "Routes"
    case heat = "Heatmap"

    var id: Self { self }
}

struct RouteMapControls: View {
    @Binding var style: RouteMapStyle
    @Binding var pitched: Bool
    @Environment(\.cockpit) private var palette

    var body: some View {
        Menu {
            Picker("Map style", selection: $style) {
                ForEach(RouteMapStyle.allCases) { Text($0.rawValue).tag($0) }
            }
            Toggle("3D map", isOn: $pitched)
        } label: {
            // Opaque key, so it stays legible over satellite imagery.
            Label("Map options", systemImage: "square.3.layers.3d")
                .labelStyle(.iconOnly)
                .font(.body.weight(.semibold))
                .foregroundStyle(palette.ink)
                .frame(width: 44, height: 44)
                .floatingSurface(cornerRadius: 14)
        }
        .accessibilityIdentifier("map.options")
    }
}

struct RouteMap: UIViewRepresentable {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let routes: [[TripPoint]]
    let revision: UUID
    let layer: RouteMapLayer
    let style: RouteMapStyle
    let pitched: Bool
    var focus: MapFocus? = nil
    /// Trip replay. The marker moves with playback on every display frame, and the camera follows it
    /// until the map is dragged by hand.
    var replay: Replay? = nil
    var onPick: ((TripPoint) -> Void)? = nil
    /// Mapped stop signs and traffic signals the trip drove through.
    var controls: [NavigationRoadControl] = []

    /// The camera distance for a replay centred on the marker: a little wider than the 900 m close-up,
    /// so the road ahead and behind stays in view.
    static let replayCameraDistance: CLLocationDistance = 1_200

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView()
        let coordinator = context.coordinator
        map.delegate = coordinator
        map.showsCompass = true
        map.isPitchEnabled = true
        let tap = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.tapped(_:)))
        // A one-finger drag hands the camera to the person; a pinch or a turn only pauses following while it lasts.
        let pan = UIPanGestureRecognizer(target: coordinator, action: #selector(Coordinator.handled(_:)))
        pan.maximumNumberOfTouches = 1
        let pinch = UIPinchGestureRecognizer(target: coordinator, action: #selector(Coordinator.handled(_:)))
        let rotate = UIRotationGestureRecognizer(target: coordinator, action: #selector(Coordinator.handled(_:)))
        for recognizer in [tap, pan, pinch, rotate] {
            recognizer.delegate = coordinator
            recognizer.cancelsTouchesInView = false
            map.addGestureRecognizer(recognizer)
        }
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        let coordinator = context.coordinator
        coordinator.onPick = onPick
        coordinator.reduceMotion = reduceMotion

        if coordinator.style != style {
            coordinator.style = style
            switch style {
            case .standard:
                let config = MKStandardMapConfiguration(elevationStyle: NavigationMapSurface.elevation, emphasisStyle: .muted)
                config.pointOfInterestFilter = .excludingAll
                map.preferredConfiguration = config
            case .satellite:
                let config = MKHybridMapConfiguration(elevationStyle: NavigationMapSurface.elevation)
                config.pointOfInterestFilter = .excludingAll
                map.preferredConfiguration = config
            }
        }

        let dataChanged = coordinator.revision != revision
        if dataChanged || coordinator.layer != layer {
            let overlays = coordinator.prepare(routes: routes, newData: dataChanged, layer: layer)
            coordinator.revision = revision
            coordinator.layer = layer
            map.removeOverlays(map.overlays)
            map.addOverlays(overlays, level: .aboveRoads)

            if dataChanged, let bounds = coordinator.routeBounds {
                let expectedRevision = revision
                Task { @MainActor [weak map, weak coordinator] in
                    guard let map, coordinator?.revision == expectedRevision else { return }
                    map.setVisibleMapRect(bounds, edgePadding: UIEdgeInsets(top: 56, left: 32, bottom: 44, right: 32), animated: false)
                    if pitched { setPitch(map, animated: false) }
                }
            }
        }

        if coordinator.pitched != pitched {
            coordinator.pitched = pitched
            setPitch(map, animated: !dataChanged && !reduceMotion)
        }

        coordinator.showControls(controls, on: map)

        if let replay {
            coordinator.apply(replay, on: map)
        } else {
            coordinator.endReplay(on: map)
        }

        if let focus, coordinator.focusID != focus.id {
            coordinator.focusID = focus.id
            let coordinate = focus.coordinate.clampedForMap
            let camera = MKMapCamera(lookingAtCenter: coordinate, fromDistance: focus.distance,
                                     pitch: pitched ? 50 : 0, heading: map.camera.heading)
            coordinator.moveCamera(camera, on: map, animated: !reduceMotion)
            if onPick == nil {
                coordinator.showMarker(at: coordinate, title: "Frequent place", on: map)
            }
        } else if focus == nil && onPick == nil && coordinator.focusID != nil {
            coordinator.focusID = nil
            coordinator.hideMarker(on: map)
        }
    }

    static func dismantleUIView(_ map: MKMapView, coordinator: Coordinator) {
        coordinator.stopTicking()
    }

    private func setPitch(_ map: MKMapView, animated: Bool) {
        let camera = map.camera
        camera.pitch = pitched ? 50 : 0
        map.setCamera(camera, animated: animated)
    }

    struct MapFocus {
        let id = UUID()
        let coordinate: CLLocationCoordinate2D
        /// Camera distance in meters. Atlas keeps the 900 m close-up; replay passes `replayCameraDistance`.
        var distance: CLLocationDistance = 900
    }

    struct Replay {
        let timeline: TripReplayTimeline
        let playback: TripReplayPlayback
        /// The marker is on the map: after Play, a scrub or a tap on the route.
        let visible: Bool
    }

    @MainActor
    final class Coordinator: NSObject, MKMapViewDelegate, UIGestureRecognizerDelegate {
        var revision: UUID?
        var layer: RouteMapLayer?
        var style: RouteMapStyle?
        var pitched = false
        var focusID: UUID?
        var routeBounds: MKMapRect?
        var onPick: ((TripPoint) -> Void)?
        var reduceMotion = false
        let marker = MKPointAnnotation()
        private var markerOnMap = false

        // Replay. The frame tick reads the playback anchor, so the marker and the readout agree on the time.
        private var replay: Replay?
        private var replayHint: Int?
        private var link: CADisplayLink?
        /// A one-finger drag took the camera. Play or Center on sample gives it back to the marker.
        private var followSuspended = false
        /// A touch is moving the map right now.
        private var touching = false
        /// A pinch set the distance, so a new Play keeps it instead of the replay default.
        private var userZoomed = false
        /// An animated camera move is running; the follow camera waits for it rather than cutting it short.
        private var easingUntil: CFTimeInterval = 0

        func apply(_ new: Replay, on map: MKMapView) {
            let wasPlaying = replay?.playback.isPlaying ?? false
            if replay?.timeline.count != new.timeline.count { replayHint = nil }
            replay = new
            mapView = map
            guard new.visible else {
                stopTicking()
                hideMarker(on: map)
                return
            }
            let now = CACurrentMediaTime()
            guard let frame = frame(at: now) else { return }
            showMarker(at: frame, title: "Recorded point", on: map)
            if new.playback.isPlaying {
                if !wasPlaying {
                    followSuspended = false
                    let distance = userZoomed ? map.camera.centerCoordinateDistance : RouteMap.replayCameraDistance
                    let camera = MKMapCamera(lookingAtCenter: frame, fromDistance: distance,
                                             pitch: pitched ? 50 : 0, heading: map.camera.heading)
                    moveCamera(camera, on: map, animated: !reduceMotion)
                }
                startTicking()
            } else {
                if followPinned {
                    // Paused while locked: the camera lands on the paused coordinate, so the map's marker shows
                    // again exactly where the pinned one was drawn.
                    let camera = map.camera
                    camera.centerCoordinate = frame
                    map.setCamera(camera, animated: false)
                }
                stopTicking()
            }
        }

        func endReplay(on map: MKMapView) {
            guard replay != nil else { return }
            replay = nil
            replayHint = nil
            stopTicking()
            hideMarker(on: map)
        }

        /// A focus request or the start of playback. Following resumes once the move has landed.
        func moveCamera(_ camera: MKMapCamera, on map: MKMapView, animated: Bool) {
            if replay != nil { followSuspended = false }
            easingUntil = animated ? CACurrentMediaTime() + 0.8 : 0
            pinFollowMarker(false, on: map)
            map.setCamera(camera, animated: animated)
        }

        private func frame(at time: CFTimeInterval) -> CLLocationCoordinate2D? {
            guard let replay else { return nil }
            let offset = replay.playback.offset(at: time, duration: replay.timeline.duration)
            guard let frame = replay.timeline.frame(at: offset, hint: &replayHint) else { return nil }
            return CLLocationCoordinate2D(latitude: frame.latitude, longitude: frame.longitude).clampedForMap
        }

        fileprivate func tick(at time: CFTimeInterval) {
            guard let map = mapView, map.window != nil, let replay, replay.playback.isPlaying,
                  let coordinate = frame(at: time) else {
                stopTicking()
                return
            }
            marker.coordinate = coordinate
            if followSuspended || touching || time < easingUntil {
                // The camera eases back onto the marker once the hand or the camera move lets go.
                catchingUp = true
                catchUpOffset = nil
                pinFollowMarker(false, on: map)
            } else if reduceMotion {
                // No continuous panning: the camera steps once the marker nears the edge.
                if !map.bounds.insetBy(dx: 34, dy: 34).contains(map.convert(coordinate, toPointTo: map)) {
                    map.setCenter(coordinate, animated: false)
                }
                catchingUp = false
                pinFollowMarker(false, on: map)
            } else {
                let camera = map.camera
                camera.centerCoordinate = catchingUp ? approach(camera.centerCoordinate, coordinate, on: map) : coordinate
                map.setCamera(camera, animated: false)
                // Locked on the marker: the camera centre is the marker, so the marker is drawn at the centre.
                pinFollowMarker(!catchingUp, on: map)
            }
            if replay.playback.offset(at: time, duration: replay.timeline.duration) >= replay.timeline.duration {
                stopTicking()
            }
        }

        /// The camera's offset from the marker shrinks by a fifth each frame, settling in about half a second at
        /// 60 Hz, then the camera locks. The offset is kept relative to the marker, so a moving marker cannot hold
        /// the camera a few frames behind it, and it is compared in map points on both sides (the old exit compared
        /// metres with map points, about 9 screen points at Chicago, and could miss the exit while the car moved).
        /// A far gap, as across the antimeridian, is taken in one step.
        private func approach(_ center: CLLocationCoordinate2D, _ target: CLLocationCoordinate2D,
                              on map: MKMapView) -> CLLocationCoordinate2D {
            let from = MKMapPoint(center)
            let to = MKMapPoint(target)
            let pointsPerScreenPoint = map.visibleMapRect.size.width / max(1, Double(map.bounds.width))
            let offset = catchUpOffset ?? (x: from.x - to.x, y: from.y - to.y)
            let gap = hypot(offset.x, offset.y)
            guard gap.isFinite, gap < MKMapRect.world.size.width / 4,
                  gap > pointsPerScreenPoint else {
                catchingUp = false
                catchUpOffset = nil
                return target
            }
            let kept = (x: offset.x * 0.8, y: offset.y * 0.8)
            catchUpOffset = kept
            return MKMapPoint(x: to.x + kept.x, y: to.y + kept.y).coordinate.clampedForMap
        }

        private weak var mapView: MKMapView?
        private var catchingUp = false
        /// The camera's offset from the marker during the catch-up, in map points.
        private var catchUpOffset: (x: Double, y: Double)?

        // While the camera is locked on the marker, the marker is a view pinned to the map's centre and the map
        // annotation is hidden. MapKit moves an annotation to its new coordinate at once but lands a camera move on
        // a later rendered frame, so after any main-thread pause the annotation was drawn up to 14 pt ahead of the
        // centre for a frame or two (run 46231920976 video). The pinned view cannot run ahead of the camera. Pause,
        // a hand on the map, a camera move and the catch-up all show the annotation at the timed coordinate again.
        // Only the marker on screen is an accessibility element. MapKit kept a hidden annotation view in its
        // accessibility tree whatever its accessibility flags said (runs 46235287796 and 46237464343: two markers
        // exposed while one centred pin was drawn), so while pinned the annotation is off the map: removed once on
        // entry, added back once at the current timed coordinate on pause, a hand on the map, a camera move or the
        // end. The pinned view stays drawn, out of accessibility, until MapKit has added the annotation's view.
        private var followPinned = false
        /// The size and anchor of MapKit's own marker view, kept for the pinned view.
        private var markerGeometry: (bounds: CGRect, offset: CGPoint)?
        /// Counts hand-backs to the map's annotation, so a late fallback cannot hide a newer pinned view.
        private var handBack = 0
        private lazy var followMarker: MKMarkerAnnotationView = {
            let view = MKMarkerAnnotationView(annotation: self.marker, reuseIdentifier: nil)
            self.styleMarker(view)
            view.isUserInteractionEnabled = false
            view.isHidden = true
            view.isAccessibilityElement = false
            view.accessibilityElementsHidden = true
            view.accessibilityIdentifier = "replay.followMarker"
            view.prepareForDisplay()
            return view
        }()

        private func styleMarker(_ view: MKMarkerAnnotationView) {
            view.markerTintColor = UIColor(Color.redline)
            view.glyphImage = UIImage(systemName: "location.fill")
            view.displayPriority = .required
            view.titleVisibility = .hidden
            view.canShowCallout = false
        }

        private func pinFollowMarker(_ pinned: Bool, on map: MKMapView) {
            if pinned {
                if !followPinned {
                    // The pinned view takes the exact size and anchor of MapKit's own marker view, so it starts only
                    // once that view has been drawn.
                    if let live = map.view(for: marker), !live.bounds.isEmpty {
                        markerGeometry = (live.bounds, live.centerOffset)
                    }
                    guard markerOnMap, let geometry = markerGeometry else { return }
                    if followMarker.superview !== map { map.addSubview(followMarker) }
                    followMarker.bounds = geometry.bounds
                    followMarker.centerOffset = geometry.offset
                    followMarker.accessibilityLabel = marker.title ?? "Recorded point"
                    followMarker.isHidden = false
                    expose(followMarker, true, as: "replay.followMarker")
                    followPinned = true
                    handBack += 1
                    map.removeAnnotation(marker)
                }
                let anchor = followMarker.centerOffset
                followMarker.center = CGPoint(x: map.bounds.midX + anchor.x, y: map.bounds.midY + anchor.y)
            } else if followPinned {
                followPinned = false
                expose(followMarker, false, as: "replay.followMarker")
                handBack += 1
                let token = handBack
                if markerOnMap {
                    // Back on the map at the marker's coordinate, which the tick keeps at the current timed point.
                    map.addAnnotation(marker)
                    Task { @MainActor [weak self] in
                        try? await Task.sleep(for: .milliseconds(250))
                        self?.endHandBack(token)
                    }
                } else {
                    endHandBack(token)
                }
            }
        }

        /// MapKit added the annotation's view again, or the fallback ran out: the pinned view goes.
        private func endHandBack(_ token: Int) {
            guard token == handBack, !followPinned else { return }
            followMarker.isHidden = true
        }

        func mapView(_ mapView: MKMapView, didAdd views: [MKAnnotationView]) {
            if views.contains(where: { $0.annotation === marker }) { endHandBack(handBack) }
        }

        /// The pinned view and the map's annotation view are one marker to VoiceOver: only the one drawn is exposed,
        /// each under its own identifier.
        private func expose(_ view: MKAnnotationView, _ shown: Bool, as identifier: String? = nil) {
            view.isAccessibilityElement = shown
            view.accessibilityElementsHidden = !shown
            // The identifier stays when hidden, so a node MapKit still exposes is found and counted, never anonymous.
            view.accessibilityIdentifier = identifier ?? (onPick == nil ? "map.focusMarker" : "replay.marker")
        }

        private func startTicking() {
            guard link == nil else { return }
            let link = CADisplayLink(target: ReplayTick(self), selector: #selector(ReplayTick.step(_:)))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
            link.add(to: .main, forMode: .common)
            self.link = link
        }

        func stopTicking() {
            link?.invalidate()
            link = nil
            if let mapView { pinFollowMarker(false, on: mapView) }
        }

        @objc func handled(_ recognizer: UIGestureRecognizer) {
            switch recognizer.state {
            case .began:
                touching = true
                easingUntil = 0
                // The hand moves the map from this frame, so the marker goes back to its place on the map now.
                if let mapView { pinFollowMarker(false, on: mapView) }
                if recognizer is UIPanGestureRecognizer, replay?.playback.isPlaying == true { followSuspended = true }
                if recognizer is UIPinchGestureRecognizer { userZoomed = true }
            case .ended, .cancelled, .failed:
                touching = false
            default:
                break
            }
        }

        func showMarker(at coordinate: CLLocationCoordinate2D, title: String, on map: MKMapView) {
            if marker.coordinate.latitude != coordinate.latitude || marker.coordinate.longitude != coordinate.longitude {
                marker.coordinate = coordinate
            }
            if !markerOnMap {
                marker.title = title
                map.addAnnotation(marker)
                markerOnMap = true
            }
        }

        func hideMarker(on map: MKMapView) {
            let wasOnMap = markerOnMap
            markerOnMap = false
            pinFollowMarker(false, on: map)
            // A hand-back still running from the last frame of playback ends with the marker.
            endHandBack(handBack)
            guard wasOnMap else { return }
            map.removeAnnotation(marker)
        }

        private var routes: [[TripPoint]] = []
        private var heat: HeatOverlay?
        private var lineStyles: [ObjectIdentifier: (color: UIColor, width: CGFloat)] = [:]

        func prepare(routes: [[TripPoint]], newData: Bool, layer: RouteMapLayer) -> [any MKOverlay] {
            if newData {
                self.routes = routes
                routeBounds = bounds(for: routes.flatMap { $0 })
                heat = nil
            }
            lineStyles.removeAll(keepingCapacity: true)

            if layer == .heat {
                if heat == nil { heat = HeatOverlay(routes: routes) }
                if let heat { return [heat] }
                return []
            }

            let outline = routes.flatMap { route -> [MKPolyline] in
                var segments: [MKPolyline] = []
                var batch: [CLLocationCoordinate2D] = []
                for sample in route {
                    if sample.isSegmentStart {
                        appendLine(batch, to: &segments)
                        batch.removeAll(keepingCapacity: true)
                    }
                    batch.append(sample.mapCoordinate)
                }
                appendLine(batch, to: &segments)
                return segments
            }

            var overlays: [any MKOverlay] = []
            if !outline.isEmpty {
                let overlay = MKMultiPolyline(outline)
                lineStyles[ObjectIdentifier(overlay)] = layer == .routes
                    ? (UIColor(Color.redline).withAlphaComponent(0.65), 5)
                    : (UIColor.black.withAlphaComponent(0.8), 8)
                overlays.append(overlay)
            }
            if layer == .speed {
                var lines: [SpeedBand: [MKPolyline]] = [:]
                for route in routes {
                    var band: SpeedBand?
                    var batch: [CLLocationCoordinate2D] = []
                    /// Files the run of samples gathered so far under its speed band.
                    func closeRun() {
                        guard let band else { return }
                        var bucket = lines.removeValue(forKey: band) ?? []
                        appendLine(batch, to: &bucket)
                        lines[band] = bucket
                    }
                    for (previous, sample) in zip(route, route.dropFirst()) {
                        let nextBand = SpeedBand(speedMPS: (sample.speedMPS + previous.speedMPS) / 2)
                        if sample.isSegmentStart || band != nextBand {
                            closeRun()
                            batch.removeAll(keepingCapacity: true)
                        }
                        if sample.isSegmentStart {
                            band = nil
                            continue
                        }
                        if batch.isEmpty { batch.append(previous.mapCoordinate) }
                        batch.append(sample.mapCoordinate)
                        band = nextBand
                    }
                    closeRun()
                }
                for band in SpeedBand.allCases {
                    guard let polylines = lines[band], !polylines.isEmpty else { continue }
                    let overlay = MKMultiPolyline(polylines)
                    lineStyles[ObjectIdentifier(overlay)] = (UIColor(band.color), 5)
                    overlays.append(overlay)
                }
            }
            return overlays
        }

        private func appendLine(_ coordinates: [CLLocationCoordinate2D], to lines: inout [MKPolyline]) {
            if coordinates.count >= 2 {
                lines.append(MKPolyline(coordinates: coordinates, count: coordinates.count))
            }
        }

        private func bounds(for points: [TripPoint]) -> MKMapRect? {
            guard let first = points.first else { return nil }
            let origin = MKMapPoint(first.mapCoordinate)
            var minX = origin.x, minY = origin.y, maxX = origin.x, maxY = origin.y
            for point in points.dropFirst() {
                let position = MKMapPoint(point.mapCoordinate)
                minX = min(minX, position.x)
                minY = min(minY, position.y)
                maxX = max(maxX, position.x)
                maxY = max(maxY, position.y)
            }
            let minimum = MKMapPointsPerMeterAtLatitude(first.mapCoordinate.latitude) * 220
            let width = max(maxX - minX, minimum)
            let height = max(maxY - minY, minimum)
            return MKMapRect(x: (minX + maxX - width) / 2, y: (minY + maxY - height) / 2,
                             width: width, height: height)
        }

        @objc func tapped(_ recognizer: UITapGestureRecognizer) {
            guard recognizer.state == .ended,
                  let onPick, let map = recognizer.view as? MKMapView else { return }
            let touch = recognizer.location(in: map)
            var nearest: TripPoint?
            var bestDistanceSquared = 28.0 * 28.0
            var nearestAlongRoute: TripPoint?
            var routeDistanceSquared = 14.0 * 14.0

            for route in routes {
                var previous: (point: TripPoint, pixel: CGPoint)?
                for point in route {
                    let pixel = map.convert(point.mapCoordinate, toPointTo: map)
                    let distanceSquared = squaredDistance(touch, pixel)
                    if distanceSquared < bestDistanceSquared {
                        nearest = point
                        bestDistanceSquared = distanceSquared
                    }
                    if let previous, !point.isSegmentStart {
                        let distanceToLine = squaredDistance(touch, toSegmentFrom: previous.pixel, to: pixel)
                        if distanceToLine < routeDistanceSquared {
                            routeDistanceSquared = distanceToLine
                            nearestAlongRoute = distanceSquared <= squaredDistance(touch, previous.pixel)
                                ? point : previous.point
                        }
                    }
                    previous = (point, pixel)
                }
            }
            if let nearest = nearest ?? nearestAlongRoute { onPick(nearest) }
        }

        private func squaredDistance(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
            let dx = a.x - b.x
            let dy = a.y - b.y
            return dx * dx + dy * dy
        }

        private func squaredDistance(_ touch: CGPoint, toSegmentFrom start: CGPoint, to end: CGPoint) -> CGFloat {
            let dx = end.x - start.x
            let dy = end.y - start.y
            let lengthSquared = dx * dx + dy * dy
            guard lengthSquared > 0 else { return squaredDistance(touch, start) }
            let dot = (touch.x - start.x) * dx + (touch.y - start.y) * dy
            let t = min(1, max(0, dot / lengthSquared))
            return squaredDistance(touch, CGPoint(x: start.x + dx * t, y: start.y + dy * t))
        }

        /// MapKit's own gestures run alongside these. The page the map sits in never scrolls under a finger that
        /// is moving the map, so a drag or pinch on a playing replay moves only the map.
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            !Self.isPageScroll(otherGestureRecognizer, around: gestureRecognizer.view)
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            (gestureRecognizer is UIPanGestureRecognizer || gestureRecognizer is UIPinchGestureRecognizer)
                && Self.isPageScroll(otherGestureRecognizer, around: gestureRecognizer.view)
        }

        private static func isPageScroll(_ recognizer: UIGestureRecognizer, around map: UIView?) -> Bool {
            guard let map, let scroll = recognizer.view as? UIScrollView, recognizer === scroll.panGestureRecognizer,
                  scroll !== map else { return false }
            return map.isDescendant(of: scroll)
        }

        func mapView(_ mapView: MKMapView, rendererFor overlay: any MKOverlay) -> MKOverlayRenderer {
            if let heat = overlay as? HeatOverlay { return HeatRenderer(overlay: heat) }
            guard let line = overlay as? MKMultiPolyline else { return MKOverlayRenderer(overlay: overlay) }
            let renderer = MKMultiPolylineRenderer(multiPolyline: line)
            let style = lineStyles[ObjectIdentifier(line)]
            renderer.strokeColor = style?.color ?? UIColor(Color.redline)
            renderer.lineWidth = style?.width ?? 5
            renderer.lineCap = .round
            renderer.lineJoin = .round
            return renderer
        }

        final class ControlPin: MKPointAnnotation {
            let control: NavigationRoadControl
            init(_ control: NavigationRoadControl) {
                self.control = control
                super.init()
                coordinate = control.coordinate.clampedForMap
                title = control.title
            }
        }
        private var controlPins: [Int64: ControlPin] = [:]

        func showControls(_ controls: [NavigationRoadControl], on map: MKMapView) {
            let wanted = Set(controls.map(\.id))
            guard wanted != Set(controlPins.keys) else { return }
            let gone = controlPins.filter { !wanted.contains($0.key) }
            map.removeAnnotations(Array(gone.values))
            for id in gone.keys { controlPins.removeValue(forKey: id) }
            let added = controls.filter { controlPins[$0.id] == nil }.map(ControlPin.init)
            for pin in added { controlPins[pin.control.id] = pin }
            map.addAnnotations(added)
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: any MKAnnotation) -> MKAnnotationView? {
            if let pin = annotation as? ControlPin {
                let name = "TripRoadControl"
                let view = mapView.dequeueReusableAnnotationView(withIdentifier: name) as? RoadControlView
                    ?? RoadControlView(annotation: annotation, reuseIdentifier: name)
                view.annotation = annotation
                view.show(pin.control)
                return view
            }
            guard annotation === marker else { return nil }
            let name = "SamplePin"
            let view = mapView.dequeueReusableAnnotationView(withIdentifier: name) as? MKMarkerAnnotationView
                ?? MKMarkerAnnotationView(annotation: annotation, reuseIdentifier: name)
            view.annotation = annotation
            styleMarker(view)
            // The annotation is off the map while the pinned view stands in for it, so a view made here is shown.
            view.isHidden = false
            expose(view, true)
            return view
        }
    }
}

enum SpeedBand: CaseIterable {
    case slow, city, open, fast

    init(speedMPS: Double) {
        switch TelemetryFormat.mph(speedMPS) {
        case ..<20: self = .slow
        case ..<40: self = .city
        case ..<60: self = .open
        default: self = .fast
        }
    }

    var color: Color {
        switch self {
        case .slow: Color(red: 0.21, green: 0.74, blue: 0.95)
        case .city: Color(red: 0.30, green: 0.80, blue: 0.49)
        case .open: Color(red: 1, green: 0.74, blue: 0.25)
        case .fast: .instrumentRed
        }
    }

    var label: String {
        switch self {
        case .slow: "Below 20"
        case .city: "20 to 39"
        case .open: "40 to 59"
        case .fast: "60 and up"
        }
    }
}

private final class HeatOverlay: NSObject, MKOverlay {
    struct Cell: Hashable {
        let x: Int
        let y: Int

        init(_ point: MKMapPoint) {
            x = Int(floor(point.x / HeatOverlay.cellSize))
            y = Int(floor(point.y / HeatOverlay.cellSize))
        }

        var center: MKMapPoint {
            MKMapPoint(x: (Double(x) + 0.5) * HeatOverlay.cellSize,
                       y: (Double(y) + 0.5) * HeatOverlay.cellSize)
        }
    }

    static let cellSize = 1_024.0
    let counts: [Cell: Int]
    let maximum: Int
    let coordinate: CLLocationCoordinate2D
    let boundingMapRect: MKMapRect

    init?(routes: [[TripPoint]]) {
        var counts: [Cell: Int] = [:]
        for route in routes {
            var visited: Set<Cell> = []
            var last: MKMapPoint?
            for point in route {
                let current = MKMapPoint(point.mapCoordinate)
                visited.insert(Cell(current))
                if let last, !point.isSegmentStart {
                    let dx = current.x - last.x
                    let dy = current.y - last.y
                    // Interpolate normal gaps without bridging unrecorded stretches.
                    if max(abs(dx), abs(dy)) < 64 * Self.cellSize {
                        let steps = Int(ceil(max(abs(dx), abs(dy)) / (Self.cellSize / 2)))
                        if steps > 1 {
                            for step in 1..<steps {
                                let fraction = Double(step) / Double(steps)
                                visited.insert(Cell(MKMapPoint(x: last.x + fraction * dx,
                                                                y: last.y + fraction * dy)))
                            }
                        }
                    }
                }
                last = current
            }
            for cell in visited { counts[cell, default: 0] += 1 }
        }
        guard let maximum = counts.values.max(), let first = counts.keys.first else { return nil }
        let size = Self.cellSize * 3
        var bounds = MKMapRect(x: first.center.x - size / 2, y: first.center.y - size / 2, width: size, height: size)
        for cell in counts.keys {
            bounds = bounds.union(MKMapRect(x: cell.center.x - size / 2, y: cell.center.y - size / 2,
                                           width: size, height: size))
        }
        self.counts = counts
        self.maximum = maximum
        boundingMapRect = bounds
        coordinate = MKMapPoint(x: bounds.midX, y: bounds.midY).coordinate
        super.init()
    }
}

private final class HeatRenderer: MKOverlayRenderer {
    override func draw(_ mapRect: MKMapRect, zoomScale: MKZoomScale, in context: CGContext) {
        guard let heat = overlay as? HeatOverlay else { return }
        let radius = HeatOverlay.cellSize * 1.5
        let visible = mapRect.insetBy(dx: -radius, dy: -radius)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        for (cell, count) in heat.counts where visible.contains(cell.center) {
            let ratio = (log(Double(count)) + 1) / (log(Double(max(4, heat.maximum))) + 1)
            let green = 0.70 - ratio * 0.43
            let components: [CGFloat] = [1, green, 0.10, 0.32 + ratio * 0.45, 1, green, 0.10, 0]
            guard let gradient = CGGradient(colorSpace: colorSpace, colorComponents: components,
                                            locations: [0, 1], count: 2) else { continue }
            let center = point(for: cell.center)
            context.drawRadialGradient(gradient, startCenter: center, startRadius: 0,
                                       endCenter: center, endRadius: radius, options: [])
        }
    }
}

/// The display link keeps its target alive, so it holds this relay and not the coordinator.
@MainActor
private final class ReplayTick: NSObject {
    private weak var coordinator: RouteMap.Coordinator?

    init(_ coordinator: RouteMap.Coordinator) {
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
