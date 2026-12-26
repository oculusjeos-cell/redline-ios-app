import CoreLocation
import SwiftUI

/// The driving screen for a phone lying in a mount: the map with the next turn, speed and arrival on the left,
/// and beatsnav's music with keys big enough to hit without looking on the right.
struct DriveModeView: View {
    var body: some View {
        GeometryReader { space in
            let insets = space.safeAreaInsets
            let width = space.size.width + insets.leading + insets.trailing
            HStack(spacing: 0) {
                DriveMapSide(insets: insets)
                    .frame(width: width * 0.6)
                DriveMusicSide()
                    .padding(.leading, 18)
                    .padding(.trailing, max(18, insets.trailing))
                    .padding(.top, 16)
                    .padding(.bottom, max(16, insets.bottom))
                    .frame(width: width * 0.4)
                    .background(Color.black)
                    .environment(\.colorScheme, .dark)
            }
            .ignoresSafeArea()
        }
        .background(Color.black.ignoresSafeArea())
        // Everything here is already large. Bigger text would push the keys off a screen this low.
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            DriveMode.shared.appeared()
        }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("drive.mode")
    }
}

/// The turn banner's glass over a darker ground: a light map shows through less, so the figures stay easy to read.
private struct DriveGlass: ViewModifier {
    let cornerRadius: CGFloat

    func body(content: Content) -> some View {
        content
            .background(Color.black.opacity(0.5), in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .modifier(TurnGlass(cornerRadius: cornerRadius))
    }
}

// MARK: Map

private struct DriveMapSide: View {
    let insets: EdgeInsets
    @Environment(DriveNavigation.self) private var navigation
    @Environment(DriveController.self) private var drive
    @AppStorage("navigation.map.style") private var style: RouteMapStyle = .standard
    @AppStorage("navigation.map.pitch") private var raised = true
    @State private var cameraMode = NavigationCameraMode.follow
    @State private var cameraRequest = UUID()
    @State private var map: CGRect?
    @State private var top: CGRect?
    @State private var bottom: CGRect?
    /// End and Pause stand in for the arrival figures for a few seconds after a tap on them.
    @State private var tripKeys = false
    /// A place was picked: guidance starts as soon as its route is found.
    @State private var going = false
    @State private var saved = SavedPlaces()

    private var guiding: Bool { navigation.isNavigating || navigation.hasArrived }

    var body: some View {
        ZStack {
            surface.onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { map = $0 }
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 10) {
                    VStack(alignment: .leading, spacing: 8) {
                        if guiding { DriveTurnCard() } else { DrivePlaces(saved: saved, going: $going) }
                        if let ahead = navigation.nextRoadAlert { alert(ahead) }
                    }
                    .frame(maxWidth: 330, alignment: .leading)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { top = $0 }
                    Spacer(minLength: 0)
                    VStack(spacing: 10) {
                        key("xmark", "Close Drive mode", id: "drive.close") { DriveMode.shared.close() }
                        if cameraMode != .follow {
                            key("location.fill", "Follow my location", id: "drive.follow", action: follow)
                        }
                    }
                }
                Spacer(minLength: 0)
                HStack(alignment: .bottom, spacing: 10) {
                    speed
                    Spacer(minLength: 0)
                    if guiding { trip }
                }
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { bottom = $0 }
            }
            .padding(.leading, max(16, insets.leading))
            .padding(.trailing, 14)
            .padding(.top, 14)
            .padding(.bottom, max(14, insets.bottom))
        }
        .clipped()
        // Starts once the route is found, and tries again until GPS is precise enough to guide.
        .task(id: going) {
            while going, !Task.isCancelled {
                if navigation.selectedRoute != nil, !navigation.isRouting { navigation.startNavigation() }
                if navigation.isNavigating || navigation.destination == nil { going = false }
                try? await Task.sleep(for: .milliseconds(400))
            }
        }
        .onChange(of: navigation.isNavigating) { _, on in
            tripKeys = false
            if on { going = false; follow() }
        }
        // A map that was dragged goes back to the car by itself: the driver's hands are busy.
        .task(id: cameraMode) {
            guard cameraMode == .browse else { return }
            try? await Task.sleep(for: .seconds(10))
            if !Task.isCancelled { follow() }
        }
        .task(id: tripKeys) {
            guard tripKeys else { return }
            try? await Task.sleep(for: .seconds(6))
            if !Task.isCancelled { withAnimation { tripKeys = false } }
        }
    }

    private var surface: some View {
        let route = navigation.hasArrived ? nil : navigation.selectedRoute
        return NavigationMapSurface(
            position: navigation.mapPresentationPosition,
            routes: route.map { [$0] } ?? [],
            selectedRouteID: route?.id,
            destination: navigation.destinationCoordinate,
            arrivalPoint: navigation.arrivalPoint,
            stops: navigation.stops.map(\.mapItem.placemark.coordinate),
            activeRoute: navigation.isNavigating ? navigation.selectedRoute : nil,
            routeProgress: navigation.isNavigating ? navigation.routeProgress : nil,
            trafficStretches: navigation.trafficStretches,
            alerts: navigation.alerts,
            roadControls: navigation.roadControls,
            style: style,
            showsTraffic: !navigation.isNavigating,
            pitch: raised ? NavigationMapSurface.defaultPitch : 0,
            guiding: navigation.isNavigating,
            cameraMode: cameraMode,
            cameraRequest: cameraRequest,
            northRequest: nil,
            onBrowse: { if cameraMode != .browse { cameraMode = .browse } },
            onBearing: { _ in },
            onPickRoute: { _ in },
            onPickAlert: { _ in },
            obstruction: map.map { .measured(map: $0, top: guiding ? top : nil, bottom: bottom, left: nil, right: nil) } ?? MapObstruction(),
            raised: raised
        )
        .accessibilityIdentifier("drive.map")
    }

    private func follow() {
        cameraMode = .follow
        cameraRequest = UUID()
    }

    private func key(_ symbol: String, _ name: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 20, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 54, height: 54)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .modifier(DriveGlass(cornerRadius: 27))
        .accessibilityLabel(name)
        .accessibilityIdentifier(id)
    }

    private func alert(_ ahead: RoadAlertAhead) -> some View {
        HStack(spacing: 8) {
            Image(systemName: ahead.alert.mapSymbol).foregroundStyle(NavigationScreen.trafficAmber)
            Text(ahead.alert.title).lineLimit(1).minimumScaleFactor(0.8)
            if ahead.meters >= 15 { Text(NavigationFormat.ahead(ahead.meters)).foregroundStyle(NavigationScreen.trafficAmber).fixedSize() }
        }
        .font(.headline)
        .foregroundStyle(.white)
        .padding(.horizontal, 14)
        .frame(minHeight: 44)
        .modifier(DriveGlass(cornerRadius: 22))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("drive.alert")
    }

    /// How fast, in the biggest figures on the map, with the limit's sign beside it.
    private var speed: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let fix = navigation.displayPosition(at: context.date)
            let mph = MapHUDPolicy.speedMPH(fix?.speedMPS)
            HStack(spacing: 12) {
                VStack(spacing: -4) {
                    Text(mph.map { $0.formatted(.number.precision(.fractionLength(0))) } ?? TelemetryFormat.blank)
                        .font(.system(size: 50, weight: .bold, design: .rounded).monospacedDigit())
                        .contentTransition(.numericText())
                        .lineLimit(1)
                    Text("mph").font(.system(size: 14, weight: .semibold)).foregroundStyle(.white.opacity(0.7))
                }
                .frame(minWidth: 84)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Current speed")
                .accessibilityValue(mph.map { "\($0.formatted(.number.precision(.fractionLength(0)))) miles per hour" } ?? "Waiting for GPS")
                .accessibilityIdentifier("drive.speedNow")
                if fix != nil, let limit = navigation.speedLimit?.signMPH {
                    PostedLimitSign(mph: limit).scaleEffect(1.35).frame(width: 52, height: 65)
                }
            }
            .foregroundStyle(.white)
            .animation(.easeOut(duration: 0.18), value: mph)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .modifier(DriveGlass(cornerRadius: 24))
        }
    }

    /// Arrival, time and distance left. A tap swaps them for Pause and End.
    private var trip: some View {
        Group {
            if navigation.hasArrived {
                wideKey("Done", "checkmark", tint: .white.opacity(0.2), id: "drive.done") { navigation.endNavigation() }
            } else if tripKeys || navigation.isPaused {
                HStack(spacing: 10) {
                    wideKey(navigation.isPaused ? "Resume" : "Pause", navigation.isPaused ? "play.fill" : "pause.fill",
                            tint: .white.opacity(0.2), id: "drive.pauseRoute") {
                        navigation.isPaused ? navigation.resumeGuidance() : navigation.pauseGuidance()
                    }
                    wideKey("End", "stop.fill", tint: Color(red: 0.85, green: 0.15, blue: 0.13), id: "drive.endRoute") { navigation.endTrip() }
                }
            } else {
                Button { withAnimation(.easeOut(duration: 0.2)) { tripKeys = true } } label: { figures }
                    .buttonStyle(.plain)
                    .accessibilityHint("Shows Pause and End")
                    .accessibilityIdentifier("drive.trip")
            }
        }
    }

    private var figures: some View {
        TimelineView(.periodic(from: .now, by: 2)) { context in
            let live = navigation.displayPosition(at: context.date) != nil && !navigation.isRerouting
            HStack(spacing: 14) {
                figure(live ? navigation.estimatedArrival?.formatted(date: .omitted, time: .shortened) : nil)
                figure(live ? navigation.timeRemaining.map(NavigationScreen.timeLeft) : nil)
                figure(live ? navigation.distanceRemaining.map(NavigationFormat.distance) : nil)
            }
            .padding(.horizontal, 16)
            .frame(height: 60)
            .contentShape(Rectangle())
        }
        .modifier(DriveGlass(cornerRadius: 24))
    }

    private func figure(_ value: String?) -> some View {
        let parts = NavigationScreen.figureParts(value ?? TelemetryFormat.blank)
        return HStack(alignment: .firstTextBaseline, spacing: 3) {
            Text(parts.number).font(.system(size: 24, weight: .bold, design: .rounded).monospacedDigit())
            if let unit = parts.unit {
                Text(unit).font(.system(size: 14, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.7))
            }
        }
        .foregroundStyle(.white)
        .lineLimit(1)
        .minimumScaleFactor(0.7)
    }

    private func wideKey(_ title: String, _ symbol: String, tint: Color, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.system(size: 19, weight: .bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 18)
                .frame(height: 60)
                .background(tint, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .background(Color.black.opacity(0.55), in: Capsule())
        .accessibilityIdentifier(id)
    }
}

/// The next turn like a road sign: the arrow, how far, and the road it leads to.
private struct DriveTurnCard: View {
    @Environment(DriveNavigation.self) private var navigation
    private let night = CockpitPalette(scheme: .dark, contrast: .standard)

    var body: some View {
        TimelineView(.periodic(from: .now, by: 2)) { context in
            let hasFix = navigation.displayPosition(at: context.date) != nil
            let turning = hasFix && !navigation.isPaused && !navigation.isRerouting && !navigation.hasArrived
            let words = navigation.bannerWords(hasFix: hasFix)
            let signage = turning ? RoadSignage.read(words) : RoadSignage()
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 14) {
                    Group {
                        if navigation.isRerouting { ProgressView().controlSize(.large).tint(.white) } else {
                            ManeuverGlyph(symbol: navigation.bannerSymbol(hasFix: hasFix), size: 48, weight: .bold)
                        }
                    }
                    .frame(width: 58, height: 58)
                    VStack(alignment: .leading, spacing: 2) {
                        if turning, let meters = navigation.distanceToManeuver {
                            HStack(alignment: .firstTextBaseline) {
                                Text(NavigationFormat.distance(meters))
                                    .font(.system(size: 40, weight: .bold).monospacedDigit())
                                    .contentTransition(.numericText())
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.7)
                                Spacer(minLength: 0)
                                if let exit = signage.exit { ExitTag(text: exit) }
                            }
                        }
                        HStack(spacing: 7) {
                            ForEach(signage.shields) { RoadShieldView(shield: $0, height: 28) }
                            Text(navigation.hasArrived ? navigation.destination?.title ?? words : signage.line(for: words))
                                .font(.system(size: 21, weight: .semibold))
                                .lineLimit(2)
                                .minimumScaleFactor(0.75)
                        }
                        if turning, let lanes = navigation.nextLanes { LaneRow(lanes: lanes, night: night) }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                if turning, let then = navigation.stepAfterNext {
                    HStack(spacing: 8) {
                        Text("Then").foregroundStyle(.white.opacity(0.7))
                        ManeuverGlyph(symbol: then.symbol, size: 18, weight: .bold)
                        Text(RoadSignage.read(then.instruction).line(for: then.instruction)).lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .font(.system(size: 17, weight: .semibold))
                    .padding(.horizontal, 18)
                    .padding(.vertical, 8)
                    .background(Color.black.opacity(0.25))
                }
            }
            .foregroundStyle(.white)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel([turning ? navigation.distanceToManeuver.map(NavigationFormat.distance) : nil, words].compactMap { $0 }.joined(separator: ", "))
            .accessibilityIdentifier("drive.turn")
        }
        .modifier(DriveGlass(cornerRadius: 26))
    }
}

/// Without a route: Home, Work and the last places, one tap each. The route starts as soon as it is found.
private struct DrivePlaces: View {
    let saved: SavedPlaces
    @Binding var going: Bool
    @Environment(DriveNavigation.self) private var navigation

    private var places: [SavedPlace] {
        let anchors = [SavedPlace.Kind.home, .work].compactMap { kind in saved.places.first { $0.kind == kind } }
        let others = saved.places.filter { $0.kind != .home && $0.kind != .work }
        return Array(SavedPlace.distinct(anchors + saved.recents + others, limit: 3))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let destination = navigation.destination {
                HStack(spacing: 8) {
                    Button(action: go) {
                        HStack(spacing: 12) {
                            if navigation.isRouting || (going && navigation.selectedRoute == nil) { ProgressView().tint(.white) } else {
                                Image(systemName: "arrow.triangle.turn.up.right.diamond.fill").font(.system(size: 24))
                            }
                            VStack(alignment: .leading, spacing: 0) {
                                Text(destination.title).font(.system(size: 20, weight: .bold)).lineLimit(1)
                                if let route = navigation.selectedRoute {
                                    Text("Go · \(NavigationScreen.timeLeft(route.expectedTravelTime))").font(.system(size: 16, weight: .semibold)).opacity(0.85)
                                } else if let error = navigation.error {
                                    Text(error).font(.system(size: 14, weight: .medium)).lineLimit(2)
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .frame(minHeight: 64)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("drive.go")
                    Button { going = false; navigation.clearRoute() } label: {
                        Image(systemName: "xmark").font(.system(size: 17, weight: .bold)).foregroundStyle(.white.opacity(0.7))
                            .frame(width: 54, height: 64).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Cancel")
                }
                .modifier(DriveGlass(cornerRadius: 24))
            } else {
                ForEach(places) { place in
                    Button {
                        going = true
                        navigation.route(to: place.navigationPlace)
                    } label: {
                        Label { Text(place.name).lineLimit(1) } icon: {
                            Image(systemName: place.kind == .favorite ? "mappin" : place.kind.symbol).frame(width: 28)
                        }
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .frame(width: 230, alignment: .leading)
                        .frame(height: 56)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .modifier(DriveGlass(cornerRadius: 24))
                    .accessibilityIdentifier("drive.place")
                }
            }
        }
    }

    private func go() {
        if navigation.selectedRoute != nil { navigation.startNavigation() } else { going = true; navigation.route(to: navigation.destination!) }
    }
}

// MARK: Music

private struct DriveMusicSide: View {
    @Environment(DriveMusic.self) private var music
    @Environment(\.openURL) private var openURL
    @State private var picking = false

    var body: some View {
        Group {
            if music.status == .empty { empty } else if picking { DriveMusicLists(picking: $picking) } else { player }
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(.easeOut(duration: 0.2), value: picking)
    }

    /// beatsnav has not shared anything yet, which it does the first time it is opened.
    private var empty: some View {
        VStack(spacing: 18) {
            Image(systemName: "music.note").font(.system(size: 44, weight: .semibold)).foregroundStyle(.white.opacity(0.6))
            Button { if let url = URL(string: "beatsnav://share") { openURL(url) } } label: {
                Text("Open beatsnav").font(.system(size: 20, weight: .bold)).foregroundStyle(.black)
                    .padding(.horizontal, 26).frame(height: 60).background(.white, in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("drive.openBeatsnav")
        }
    }

    private var player: some View {
        let song = music.current
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 14) {
                DriveArt(url: song?.artwork, size: 92)
                VStack(alignment: .leading, spacing: 4) {
                    Text(song?.title ?? "Your music").font(.system(size: 23, weight: .bold)).lineLimit(2).minimumScaleFactor(0.8)
                        .accessibilityIdentifier("drive.song")
                    Text(music.problem ?? song?.artist ?? "").font(.system(size: 18, weight: .medium))
                        .foregroundStyle(music.problem == nil ? .white.opacity(0.7) : NavigationScreen.trafficAmber).lineLimit(2).minimumScaleFactor(0.8)
                }
                Spacer(minLength: 0)
            }
            .frame(height: 96)
            Spacer(minLength: 8)
            DriveMusicProgress()
            Spacer(minLength: 8)
            HStack(spacing: 0) {
                key("backward.fill", 32, "Previous song", id: "drive.previous", action: music.previous)
                Spacer(minLength: 0)
                Button {
                    if music.isRefused, let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) } else { music.toggle() }
                } label: {
                    Group {
                        if music.isLoading { ProgressView().controlSize(.large).tint(.black) } else {
                            Image(systemName: music.isPlaying ? "pause.fill" : "play.fill").font(.system(size: 44, weight: .bold))
                                .contentTransition(.symbolEffect(.replace))
                        }
                    }
                    .foregroundStyle(.black)
                    .frame(width: 100, height: 100)
                    .background(.white, in: Circle())
                    .contentShape(Circle())
                }
                .buttonStyle(DrivePress())
                .accessibilityLabel(music.isPlaying ? "Pause" : "Play")
                .accessibilityIdentifier("drive.playPause")
                Spacer(minLength: 0)
                key("forward.fill", 32, "Next song", id: "drive.next", action: music.next)
            }
            Spacer(minLength: 10)
            HStack(spacing: 10) {
                pill("music.note.list", music.lists.isEmpty ? "No lists" : "Playlists", id: "drive.lists") { picking = true }
                    .disabled(music.lists.isEmpty)
                let liked = song.map { music.liked.contains($0.id) } ?? false
                Button(action: music.toggleLike) {
                    Image(systemName: liked ? "heart.fill" : "heart").font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(liked ? Color(red: 1, green: 0.33, blue: 0.4) : .white)
                        .frame(width: 72, height: 58).background(.white.opacity(0.14), in: Capsule()).contentShape(Capsule())
                }
                .buttonStyle(DrivePress())
                .disabled(song == nil)
                .accessibilityLabel(liked ? "Unlike" : "Like")
                .accessibilityIdentifier("drive.like")
            }
        }
        .sensoryFeedback(.impact(weight: .medium), trigger: music.isPlaying)
        .sensoryFeedback(.impact(weight: .medium), trigger: song?.id)
    }

    private func key(_ symbol: String, _ size: CGFloat, _ name: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: size, weight: .bold)).frame(width: 78, height: 100).contentShape(Rectangle())
        }
        .buttonStyle(DrivePress())
        .accessibilityLabel(name)
        .accessibilityIdentifier(id)
    }

    private func pill(_ symbol: String, _ title: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol).font(.system(size: 19, weight: .semibold)).lineLimit(1)
                .frame(maxWidth: .infinity).frame(height: 58)
                .background(.white.opacity(0.14), in: Capsule()).contentShape(Capsule())
        }
        .buttonStyle(DrivePress())
        .accessibilityIdentifier(id)
    }
}

/// On its own, so only this line is redrawn as the song goes on.
private struct DriveMusicProgress: View {
    @Environment(DriveMusic.self) private var music

    var body: some View {
        let length = max(1, music.current?.duration ?? 1)
        let share = min(1, max(0, music.time / length))
        Capsule().fill(.white.opacity(0.2)).frame(height: 6)
            .overlay(alignment: .leading) {
                GeometryReader { space in
                    Capsule().fill(.white).frame(width: max(6, space.size.width * share))
                }
            }
            .animation(.linear(duration: 1), value: music.time)
            .accessibilityHidden(true)
    }
}

/// The mix, liked songs and playlists as tall rows. A tap plays; the key at the end shuffles.
private struct DriveMusicLists: View {
    @Binding var picking: Bool
    @Environment(DriveMusic.self) private var music

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { picking = false } label: {
                Label("Playlists", systemImage: "chevron.left").font(.system(size: 21, weight: .bold))
                    .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("drive.lists.back")
            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(music.lists) { list in
                        HStack(spacing: 0) {
                            Button { play(list, nil) } label: {
                                HStack(spacing: 14) {
                                    Image(systemName: symbol(list)).font(.system(size: 20, weight: .semibold)).frame(width: 28)
                                    Text(list.name).font(.system(size: 20, weight: .semibold)).lineLimit(1)
                                    Spacer(minLength: 0)
                                }
                                .padding(.leading, 16).frame(height: 62).contentShape(Rectangle())
                            }
                            .accessibilityIdentifier("drive.list.\(list.name)")
                            if list.kind == .playlist {
                                Button { play(list, true) } label: {
                                    Image(systemName: "shuffle").font(.system(size: 18, weight: .semibold)).foregroundStyle(.white.opacity(0.8))
                                        .frame(width: 60, height: 62).contentShape(Rectangle())
                                }
                                .accessibilityLabel("Shuffle \(list.name)")
                            }
                        }
                        .buttonStyle(.plain)
                        .background(.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    }
                }
            }
            .scrollIndicators(.hidden)
        }
    }

    private func play(_ list: MusicShare.List, _ shuffled: Bool?) {
        music.play(list, shuffled: shuffled)
        picking = false
    }

    private func symbol(_ list: MusicShare.List) -> String {
        switch list.kind { case .mix: "sparkles"; case .liked: "heart.fill"; case .playlist: "music.note.list" }
    }
}

private struct DriveArt: View {
    let url: URL?
    let size: CGFloat

    var body: some View {
        AsyncImage(url: url, transaction: Transaction(animation: .easeOut(duration: 0.25))) { phase in
            if let image = phase.image { image.resizable().scaledToFill() } else {
                ZStack {
                    LinearGradient(colors: [.white.opacity(0.22), .white.opacity(0.1)], startPoint: .top, endPoint: .bottom)
                    Image(systemName: "music.note").font(.system(size: size * 0.36, weight: .semibold)).foregroundStyle(.white.opacity(0.6))
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityHidden(true)
    }
}

/// Gives way under the finger, so a tap is felt without a look.
private struct DrivePress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.92 : 1)
            .opacity(configuration.isPressed ? 0.75 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}
