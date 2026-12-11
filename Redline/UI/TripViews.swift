import MapKit
import SwiftUI

/// The Trips tab: one row per place driven to. A place opens the trips that ended there.
struct TripHistoryView: View {
    @Environment(TripStore.self) private var store
    @Environment(DriveController.self) private var drive
    @Environment(\.cockpit) private var palette
    @AppStorage("trips.placeOrder") private var order: PlaceOrder = .recent
    @State private var query = ""
    @State private var filter: TripFilter = .all
    @State private var editor = TripEditor()
    @State private var index = TripPlaceIndex()

    private var search: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// The filter applies before grouping, so every count on screen agrees with it.
    private var shown: [TripSummary] { store.trips.filter { filter.includes($0) } }

    private func placeGroups(in trips: [TripSummary]) -> [TripPlaceGroup] {
        let groups = index.groups(trips)
        let search = self.search
        let found = search.isEmpty ? groups : groups.filter {
            $0.name.localizedStandardContains(search) || ($0.detail?.localizedStandardContains(search) ?? false)
        }
        switch order {
        case .recent: return found
        case .frequent: return found.sorted { $0.count != $1.count ? $0.count > $1.count : $0.latest > $1.latest }
        case .name: return found.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
    }

    /// Single trips that match a search, newest first. Empty while nothing is typed.
    private func matchingTrips(in trips: [TripSummary]) -> [TripSummary] {
        let search = self.search
        guard !search.isEmpty else { return [] }
        let found = trips.filter { trip in
            [trip.displayName, trip.startAddress ?? "", trip.endAddress ?? "",
             trip.startPlaceName ?? "", trip.endPlaceName ?? "",
             trip.startedAt.formatted(date: .abbreviated, time: .omitted)]
                .contains { $0.localizedStandardContains(search) }
        }
        return found.sorted { $0.startedAt > $1.startedAt }
    }

    /// Count and total distance of the trips on screen, so a filter still shows how far.
    private func tally(_ trips: [TripSummary]) -> String {
        let meters = trips.reduce(0) { $0 + $1.distanceMeters }
        return "\(TripCount.text(trips.count)) · \(TelemetryFormat.distance(meters)) mi"
    }

    // MARK: Logbook

    /// History lists drives by place; Places lists where you stopped. Both share the map above.
    enum LogSection: String, CaseIterable, Identifiable {
        case history = "History", places = "Places"
        var id: Self { self }
    }

    @State private var section: LogSection = .history
    @State private var atlas = AtlasModel()
    @State private var layer: RouteMapLayer = .routes
    @State private var focus: RouteMap.MapFocus?
    @State private var selectedPlace: UUID?
    /// Where the logbook sheet rests: just its header over a full map, halfway, or nearly full screen.
    enum Detent: Int, CaseIterable { case collapsed, resting, open }
    @State private var detent: Detent = .resting
    /// The finger's travel while it drags the sheet, from where the drag was recognized. Plain state, not
    /// gesture state, so the end of a drag clears it in the same spring that lands the sheet: a gesture
    /// state cleared itself a frame early and the sheet blinked back to its old stop before it moved.
    @State private var dragging: CGFloat = 0
    @State private var headerHeight: CGFloat = 170
    @AppStorage("map.style") private var style: RouteMapStyle = .standard
    @AppStorage("map.pitch") private var pitched = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize

    /// One spring for every move of the sheet, the same as the Map tab's place panel.
    private static let spring = SheetPhysics.settle

    /// The whole tab: every route on a map, with the logbook as a sheet over it, like a driver's log on the
    /// passenger seat. The sheet is laid out once at its full height and slides as one piece, so nothing
    /// inside it reflows while it moves.
    var body: some View {
        GeometryReader { geometry in
            let full = geometry.size.height
            let stops = sheetStops(full: full)
            let tallest = stops[.open]!
            let rest = tallest - stops[detent]!
            let offset = SheetPhysics.rubberBand(rest + dragging, lower: 0, upper: tallest - stops[.collapsed]!)
            let shown = tallest - offset
            ZStack(alignment: .top) {
                map(topInset: geometry.safeAreaInsets.top)
                panel(height: tallest, shown: shown, stops: stops)
                    .offset(y: full - tallest + offset)
            }
        }
        .background(palette.backdrop)
        .toolbar(.hidden, for: .navigationBar)
        .navigationTitle("Trips")
        .navigationDestination(for: UUID.self) { TripDetailView(tripID: $0) }
        .navigationDestination(for: TripPlaceRoute.self) { TripPlaceView(route: $0, index: index) }
        .modifier(TripEditDialogs(editor: editor))
        .task(id: store.trips.map(\.id)) { await index.refresh(from: store) }
        .task(id: store.trips.map(AtlasModel.TripRevision.init)) { await atlas.load(from: store) }
        .onAppear { index.reloadSaved() }
    }

    /// How much of the sheet shows at each stop: the header alone, a little over half the screen, or all
    /// but a strip of map at the top.
    private func sheetStops(full: CGFloat) -> [Detent: CGFloat] {
        let collapsed = min(full * 0.5, headerHeight + 14)
        let resting = max(collapsed + 120, full * (typeSize.isAccessibilitySize ? 0.72 : 0.58))
        return [.collapsed: collapsed, .resting: min(resting, full - 80), .open: full - 64]
    }

    /// Where a released drag lands, by the rules every sheet in the app shares.
    static func landing(shown: CGFloat, velocity: CGFloat, stops: [Detent: CGFloat]) -> Detent {
        let order = Detent.allCases
        return order[SheetPhysics.landing(height: shown, velocity: velocity, stops: order.map { stops[$0]! })]
    }

    /// The sheet's drag, on the whole sheet. Below full height it moves the sheet wherever it starts, as in
    /// Apple Maps. Fully open, the list scrolls, and pulling down from the list's top lowers the sheet.
    private func sheetPan(stops: [Detent: CGFloat]) -> SheetPan {
        SheetPan(listScrolls: detent == .open,
                 changed: { dragging = $0 },
                 ended: { travel, speed in
                     let tallest = stops[.open]!
                     let rest = tallest - stops[detent]!
                     let offset = SheetPhysics.rubberBand(rest + travel, lower: 0, upper: tallest - stops[.collapsed]!)
                     let shown = tallest - offset
                     let target = Self.landing(shown: shown, velocity: -speed, stops: stops)
                     let spring = SheetPhysics.spring(from: shown, to: stops[target]!, velocity: -speed)
                     withAnimation(reduceMotion ? nil : spring) {
                         detent = target
                         dragging = 0
                     }
                 })
    }

    private func map(topInset: CGFloat) -> some View {
        ZStack(alignment: .top) {
            if atlas.loaded && !atlas.routes.isEmpty {
                RouteMap(routes: atlas.routes, revision: atlas.revision, layer: layer, style: style, pitched: pitched, focus: focus)
                    .accessibilityIdentifier("atlas.map")
            } else {
                Rectangle().fill(palette.well)
                    .overlay {
                        if !atlas.loaded { ProgressView() }
                        else if store.trips.isEmpty {
                            Label("Your routes show up here", systemImage: "map").font(.subheadline).foregroundStyle(palette.inkSoft)
                        }
                    }
                    .accessibilityIdentifier("atlas.map")
            }
            // A soft wash under the status bar, as in Apple Maps, so the clock never sits on street names.
            LinearGradient(colors: [palette.backdrop.opacity(0.9), palette.backdrop.opacity(0)], startPoint: .top, endPoint: .bottom)
                .frame(height: topInset + 34)
                .allowsHitTesting(false)
            HStack(alignment: .top) {
                RouteMapControls(style: $style, pitched: $pitched)
                Spacer(minLength: 8)
                CockpitSegments("Map layer", selection: $layer, options: [RouteMapLayer.routes, RouteMapLayer.heat]) { $0.rawValue }
                    .frame(maxWidth: 210)
                    .floatingSurface(cornerRadius: 18)
                    .accessibilityIdentifier("atlas.layer")
            }
            .padding(.horizontal, 14)
            // The map runs under the status bar; its controls start below the clock and the Dynamic Island.
            .padding(.top, topInset + 6)
        }
        .ignoresSafeArea(edges: .top)
    }

    private func panel(height: CGFloat, shown: CGFloat, stops: [Detent: CGFloat]) -> some View {
        let shape = UnevenRoundedRectangle(topLeadingRadius: 30, topTrailingRadius: 30, style: .continuous)
        // The list fades out as the sheet nears its header, so a collapsed sheet shows no rows under the tab bar.
        let listOpacity = min(1, max(0, (shown - stops[.collapsed]!) / 70))
        return VStack(spacing: 0) {
            header
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { headerHeight = $0 }
                .contentShape(Rectangle())
            Group {
                switch section {
                case .history: historyList
                case .places: AtlasPlacesList(model: atlas, focus: $focus, selectedPlace: $selectedPlace)
                }
            }
            // Below full height the list holds still and a drag on it moves the sheet; open, it scrolls.
            .scrollDisabled(detent != .open)
            .opacity(listOpacity)
            .allowsHitTesting(listOpacity > 0.5)
        }
        .frame(height: height, alignment: .top)
        .contentShape(Rectangle())
        .gesture(sheetPan(stops: stops))
        .frame(maxWidth: .infinity)
        .background {
            // Liquid Glass, like the Map tab's drawer, with the same neutral wash so the rows read cleanly over
            // any map. It reaches past the bottom of the screen, so the sheet never shows map under it mid-spring.
            LogbookGlass(shape: shape).padding(.bottom, -400)
        }
        .onChange(of: selectedPlace) { _, chosen in
            // A picked place lowers the sheet so the map can show it.
            if chosen != nil, detent == .open { withAnimation(reduceMotion ? nil : Self.spring) { detent = .resting } }
        }
    }

    private var header: some View {
        VStack(spacing: 12) {
            Button {
                withAnimation(reduceMotion ? nil : Self.spring) { detent = detent == .open ? .resting : .open }
            } label: {
                Capsule().fill(palette.inkSoft.opacity(0.5)).frame(width: 38, height: 5)
                    .frame(maxWidth: .infinity, minHeight: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(detent == .open ? "Show less of the logbook" : "Show more of the logbook")
            .accessibilityIdentifier("trips.sheetHandle")
            .accessibilityAdjustableAction { direction in
                withAnimation(reduceMotion ? nil : Self.spring) {
                    if direction == .increment { detent = Detent(rawValue: detent.rawValue + 1) ?? .open }
                    else if direction == .decrement { detent = Detent(rawValue: detent.rawValue - 1) ?? .collapsed }
                }
            }
            .padding(.bottom, -6)
            HStack(alignment: .center, spacing: 10) {
                Text("Logbook")
                    .font(.system(.largeTitle, design: .rounded, weight: .heavy))
                    .foregroundStyle(palette.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                if section == .history { filterMenu }
            }
            HStack(spacing: 8) {
                ForEach(LogSection.allCases) { option in
                    Button { withAnimation(.snappy) { section = option } } label: {
                        Text(option.rawValue)
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 16).frame(minHeight: 36)
                            .foregroundStyle(section == option ? palette.onSignal : palette.ink)
                            .background(section == option ? palette.signalFill : palette.well, in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(section == option ? .isSelected : [])
                    .accessibilityIdentifier("trips.section.\(option.rawValue)")
                }
                Spacer(minLength: 0)
            }
            // Always laid out, so the header keeps one height and the sheet's stops never shift by a row.
            searchField
                .opacity(section == .history ? 1 : 0)
                .allowsHitTesting(section == .history)
                .accessibilityHidden(section != .history)
        }
        .padding(.horizontal, 18)
        .padding(.bottom, 8)
    }

    private var filterMenu: some View {
        Menu {
            Picker("Show", selection: $filter) {
                ForEach(TripFilter.allCases) { Text($0.rawValue).tag($0) }
            }
            Picker("Sort places", selection: $order) {
                ForEach(PlaceOrder.allCases) { Text($0.rawValue).tag($0) }
            }
        } label: {
            Image(systemName: filter == .all ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill")
                .font(.body.weight(.semibold))
                .foregroundStyle(palette.ink)
                .frame(width: 40, height: 40)
                .background(palette.well, in: Circle())
        }
        .accessibilityLabel("Filter trips")
        .accessibilityIdentifier("trips.filters")
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(palette.inkSoft)
            TextField("Place, trip name or date", text: $query)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .accessibilityIdentifier("trips.search")
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(palette.inkFaint) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 40)
        .background(palette.well, in: Capsule())
    }

    private var historyList: some View {
        let trips = shown
        let places = placeGroups(in: trips)
        let found = matchingTrips(in: trips)
        let searching = !search.isEmpty
        return List {
            if !searching && !trips.isEmpty {
                Section {
                    TripLogbookCard(trips: trips, order: $order)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
            }
            if !places.isEmpty {
                Section {
                    ForEach(places) { place in
                        NavigationLink(value: TripPlaceRoute(id: place.id, filter: filter)) { TripPlaceRow(place: place) }
                            .accessibilityIdentifier("trips.place")
                            .listRowBackground(palette.surface)
                            .listRowSeparatorTint(palette.hairline)
                    }
                } header: {
                    TripListHeader(searching ? "Places" : tally(trips))
                }
            }
            if !found.isEmpty {
                Section {
                    TripRows(trips: found, title: .name, editor: editor)
                } header: {
                    TripListHeader("Trips")
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.immediately)
        .overlay {
            // Nothing is judged empty until the places have been worked out once.
            if index.isLoaded && places.isEmpty && found.isEmpty {
                if store.trips.isEmpty {
                    ContentUnavailableView("No trips yet", systemImage: "road.lanes", description: Text(emptyHint))
                } else {
                    ContentUnavailableView("No matching trips", systemImage: "magnifyingglass",
                                           description: Text("Try a different search or filter."))
                }
            }
        }
    }

    /// Says what will fill the list, and names the one permission in the way when there is one.
    private var emptyHint: String {
        let always = drive.authorization == .authorizedAlways
        guard always || drive.authorization == .authorizedWhenInUse else {
            return "Redline needs location access before your drives can show up here. Allow it in Settings."
        }
        guard drive.isPrecise else {
            return "Turn on Precise Location for Redline in iPhone Settings so your drives show up here."
        }
        return always
            ? "Your drives show up here on their own, grouped by where they ended."
            : "Allow background location in Settings so every drive shows up here."
    }

    enum PlaceOrder: String, CaseIterable, Identifiable {
        case recent = "Most recent"
        case frequent = "Most trips"
        case name = "Name"

        var id: Self { self }

        /// The word on the sort pill.
        var short: String {
            switch self {
            case .recent: "Recent"
            case .frequent: "Most trips"
            case .name: "A to Z"
            }
        }

        var symbol: String {
            switch self {
            case .recent: "clock.fill"
            case .frequent: "flame.fill"
            case .name: "textformat"
            }
        }
    }
}

/// The top of Trips, like a logbook's cover: how many drives, how far and how long, the last twelve weeks
/// as bars, and pills to sort the places below.
private struct TripLogbookCard: View {
    let trips: [TripSummary]
    @Binding var order: TripHistoryView.PlaceOrder
    @Environment(\.cockpit) private var palette
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let meters = trips.reduce(0) { $0 + $1.distanceMeters }
        let driven = trips.reduce(0) { $0 + $1.duration }
        let calendar = Calendar.current
        let month = calendar.dateInterval(of: .month, for: .now)
        let thisMonth = trips.filter { month?.contains($0.startedAt) ?? false }.count
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .bottom, spacing: 12) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(trips.count.formatted())
                        .font(ScoreType.hero(64))
                        .foregroundStyle(palette.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                    Label(trips.count == 1 ? "Drive" : "Drives", systemImage: "point.topleft.down.to.point.bottomright.curvepath.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(palette.inkSoft)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(trips.count) drives")
                Spacer(minLength: 8)
                if !typeSize.isAccessibilitySize {
                    WeeklyBars(trips: trips)
                        .frame(width: 150, height: 64)
                }
            }
            ScoreRow(items: [
                .init(id: "logDistance", value: "\(TelemetryFormat.distance(meters)) mi", caption: "Distance",
                      identifier: "trips.logbook.distance"),
                .init(id: "logDriven", value: TelemetryFormat.duration(driven), caption: "Driven",
                      identifier: "trips.logbook.driven"),
                .init(id: "logMonth", value: thisMonth.formatted(), caption: "This month",
                      identifier: "trips.logbook.month"),
            ])
            HStack(spacing: 8) {
                ForEach(TripHistoryView.PlaceOrder.allCases) { option in
                    Button { withAnimation(.snappy) { order = option } } label: {
                        // A plain stack, not a Label: inside a List a Label takes the list's wide icon column.
                        HStack(spacing: 5) {
                            Image(systemName: option.symbol).imageScale(.small)
                            Text(option.short)
                        }
                            .font(.footnote.weight(.semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .padding(.horizontal, 12)
                            .frame(minHeight: 36)
                            .foregroundStyle(order == option ? palette.onSignal : palette.ink)
                            .background(order == option ? palette.signalFill : palette.well, in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(order == option ? .isSelected : [])
                    .accessibilityIdentifier("trips.sort.\(option.rawValue)")
                }
                Spacer(minLength: 0)
            }
        }
        .padding(18)
        .background {
            RoundedRectangle(cornerRadius: 30, style: .continuous)
                .fill(LinearGradient(colors: [palette.face, palette.faceEdge], startPoint: .top, endPoint: .bottom))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 30, style: .continuous)
                .strokeBorder(palette.hairline, lineWidth: 1)
                .allowsHitTesting(false)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("trips.logbook")
    }
}

/// The last twelve weeks of driving distance as slim bars, this week in red.
private struct WeeklyBars: View {
    let trips: [TripSummary]
    @Environment(\.cockpit) private var palette

    var body: some View {
        let calendar = Calendar.current
        let thisWeek = calendar.dateInterval(of: .weekOfYear, for: .now)?.start ?? .now
        let weeks: [(start: Date, meters: Double)] = (0..<12).reversed().map { back in
            let start = calendar.date(byAdding: .weekOfYear, value: -back, to: thisWeek) ?? thisWeek
            let end = calendar.date(byAdding: .weekOfYear, value: 1, to: start) ?? start
            return (start, trips.filter { $0.startedAt >= start && $0.startedAt < end }.reduce(0) { $0 + $1.distanceMeters })
        }
        let top = max(1, weeks.map(\.meters).max() ?? 1)
        VStack(alignment: .trailing, spacing: 4) {
            HStack(alignment: .bottom, spacing: 4) {
                ForEach(Array(weeks.enumerated()), id: \.offset) { index, week in
                    Capsule()
                        .fill(index == weeks.count - 1 ? palette.signal : palette.signal.opacity(0.35))
                        .frame(width: 7, height: max(4, 46 * week.meters / top))
                }
            }
            .frame(height: 46, alignment: .bottom)
            Text("12 WEEKS")
                .font(.caption2.weight(.bold))
                .tracking(1.2)
                .foregroundStyle(palette.inkSoft)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Distance by week, last 12 weeks")
        .accessibilityValue("This week \(TelemetryFormat.distance(weeks.last?.meters ?? 0)) miles")
    }
}

/// Which trips the Trips tab counts and lists.
enum TripFilter: String, CaseIterable, Identifiable {
    case all = "All trips"
    case week = "Last 7 days"
    case month = "Last 30 days"
    case interrupted = "Interrupted trips"

    var id: Self { self }

    func includes(_ trip: TripSummary) -> Bool {
        switch self {
        case .all: return true
        case .interrupted: return trip.interrupted
        case .week, .month:
            let days = self == .week ? 7 : 30
            guard let beginning = Calendar.current.date(byAdding: .day, value: -days, to: .now) else { return true }
            return trip.startedAt >= beginning
        }
    }
}

/// A place opened from the Trips tab. It carries the filter in use, so the list that opens
/// holds exactly the trips the row counted.
struct TripPlaceRoute: Hashable {
    let id: String
    let filter: TripFilter
}

/// What the grouping needs beyond the trips themselves: where each trip ended and the
/// saved places. Read once by the Trips tab and shared with the place it opens.
@MainActor @Observable
final class TripPlaceIndex {
    private var ends: [UUID: TripEnd]?
    private var saved: [SavedPlace] = []

    /// False until the end points have been read once. Grouping before that would sort trips
    /// by name alone and then reshuffle them a moment later.
    var isLoaded: Bool { ends != nil }

    func groups(_ trips: [TripSummary]) -> [TripPlaceGroup] {
        guard let ends else { return [] }
        return TripPlaceGroup.groups(trips, ends: ends, saved: saved)
    }

    /// Saved places are edited on the Map tab, so they are read again each time Trips shows.
    func reloadSaved() {
        let fresh = SavedPlaces().places
        if fresh != saved { saved = fresh }
    }

    func refresh(from store: TripStore) async {
        reloadSaved()
        do {
            let fresh = try await store.tripEnds()
            if !Task.isCancelled { ends = fresh }
        } catch is CancellationError {
            return
        } catch {
            // Without end points the trips still group by destination name.
            if ends == nil { ends = [:] }
        }
    }
}

private enum TripCount {
    static func text(_ count: Int) -> String { count == 1 ? "1 trip" : "\(count) trips" }
}

private enum TripDay {
    /// "today", "yesterday", or the date, to follow the words "Last drive".
    static func label(_ date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return "today" }
        if calendar.isDateInYesterday(date) { return "yesterday" }
        return dated(date, weekday: false)
    }

    /// The year shows only when it is not this year.
    static func dated(_ date: Date, weekday: Bool) -> String {
        guard Calendar.current.isDate(date, equalTo: .now, toGranularity: .year) else {
            return date.formatted(.dateTime.month(.abbreviated).day().year())
        }
        if weekday { return date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()) }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }
}

/// Caption above a group of rows, in the readout face.
private struct TripListHeader: View {
    private let text: String
    @Environment(\.cockpit) private var palette

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(CockpitType.unit(.caption))
            .foregroundStyle(palette.inkSoft)
            .textCase(nil)
    }
}

/// One place: its name, how many trips ended there and when the last one was.
private struct TripPlaceRow: View {
    let place: TripPlaceGroup
    @Environment(\.cockpit) private var palette
    @Environment(\.dynamicTypeSize) private var typeSize

    private var meters: Double { place.trips.reduce(0) { $0 + $1.distanceMeters } }
    private var last: String { "Last drive \(TripDay.label(place.latest))" }

    var body: some View {
        let figures = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 14))
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: place.symbol)
                .font(.subheadline.weight(.semibold))
                .rowBadge()
            VStack(alignment: .leading, spacing: 7) {
                Text(place.name)
                    .font(.headline)
                    .foregroundStyle(palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
                Text(place.detail.map { "\($0) · \(last)" } ?? last)
                    .font(.subheadline)
                    .foregroundStyle(palette.inkSoft)
                    .fixedSize(horizontal: false, vertical: true)
                figures {
                    TripFigure(place.count.formatted(), place.count == 1 ? "trip" : "trips")
                    TripFigure(TelemetryFormat.distance(meters), "mi")
                }
            }
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(place.name), \(TripCount.text(place.count))")
        .accessibilityValue("\(TelemetryFormat.distance(meters)) miles. \(last)")
        .accessibilityHint("Shows the trips to this place.")
    }
}

/// The trips that ended at one place, newest first.
private struct TripPlaceView: View {
    let route: TripPlaceRoute
    let index: TripPlaceIndex
    @Environment(TripStore.self) private var store
    @Environment(DriveNavigation.self) private var navigation
    /// Carries Directions to the Map tab. Absent in a view built on its own, which then shows no Directions.
    @Environment(PlaceRouter.self) private var router: PlaceRouter?
    @Environment(\.openURL) private var openURL
    @Environment(\.cockpit) private var palette
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var order: TripOrder = .newest
    /// What Apple knows about the business or landmark here: its category, phone and website.
    @State private var details: NavigationPlace?
    @State private var editor = TripEditor()
    /// The name this screen opened with. The title keeps it once the last trip here is gone.
    @State private var title = ""
    /// The trips last listed here. A place's id can change when its oldest trip is deleted
    /// or an address arrives, and these find the same place again.
    @State private var members: Set<UUID> = []

    /// Read from the store on every pass, so a rename, a delete or a new address shows at once.
    private var place: TripPlaceGroup? {
        let groups = index.groups(store.trips.filter { route.filter.includes($0) })
        return groups.first { $0.id == route.id }
            ?? groups.first { group in group.trips.contains { members.contains($0.id) } }
    }

    private func ordered(_ trips: [TripSummary]) -> [TripSummary] {
        switch order {
        case .newest: return trips
        case .oldest: return trips.reversed()
        case .longest: return trips.sorted { $0.distanceMeters > $1.distanceMeters }
        }
    }

    var body: some View {
        let place = self.place
        List {
            if let place {
                Section {
                    summary(place)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                }
                Section {
                    TripRows(trips: ordered(place.trips), title: .day, editor: editor)
                } header: {
                    if route.filter != .all { TripListHeader(route.filter.rawValue) }
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(palette.backdrop)
        .overlay {
            // Opened from a place card on the Map, this screen can show before the places are worked out.
            if place == nil && index.isLoaded {
                ContentUnavailableView("No trips here", systemImage: "mappin.slash",
                                       description: nil)
            }
        }
        .navigationTitle(place?.name ?? title)
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: place?.trips.map(\.id), initial: true) { _, ids in
            guard let ids else { return }
            members = Set(ids)
            if let place { title = place.name }
        }
        .task { if !index.isLoaded { await index.refresh(from: store) } }
        .task(id: place?.id) {
            details = nil
            guard let place, let anchor = place.anchor, place.id != Self.unnamedID else { return }
            let found = await navigation.placeDetails(name: place.name, address: place.detail,
                                                      latitude: anchor.latitude, longitude: anchor.longitude)
            if !Task.isCancelled { details = found }
        }
        .toolbar {
            // At very large text the keys would push the first trip off the screen, so they move to a menu.
            if typeSize.isAccessibilitySize, let place {
                let card = placeCard(for: place)
                let directions = directionsAction(to: place)
                if directions != nil || card.dialURL != nil || card.webURL != nil {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            if let directions {
                                Button(action: directions) {
                                    Label("Directions", systemImage: "arrow.triangle.turn.up.right.diamond")
                                }
                                .disabled(guiding)
                                .accessibilityIdentifier(Self.cardIDs.directions)
                            }
                            if let url = card.dialURL {
                                Button { openURL(url) } label: { Label("Call", systemImage: "phone") }
                                    .accessibilityIdentifier(Self.cardIDs.call)
                            }
                            if let url = card.webURL {
                                Button { openURL(url) } label: { Label("Website", systemImage: "safari") }
                                    .accessibilityIdentifier(Self.cardIDs.website)
                            }
                        } label: {
                            Label("Place actions", systemImage: "ellipsis.circle")
                        }
                        .accessibilityIdentifier("trips.place.actions")
                    }
                }
            }
            if let place, place.count > 1 {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Picker("Sort", selection: $order) {
                            ForEach(TripOrder.allCases) { Text($0.rawValue).tag($0) }
                        }
                    } label: {
                        Label("Sort trips", systemImage: "arrow.up.arrow.down")
                    }
                    .accessibilityIdentifier("trips.order")
                }
            }
        }
        // Deleting the last trip leaves nothing to show, so the screen steps back to the places.
        .modifier(TripEditDialogs(editor: editor, afterDelete: { if self.place == nil { dismiss() } }))
    }

    /// The keys under a place in Trips. Their identifiers differ from the Map card's, so a test finds one of each.
    private static let cardIDs = PlaceCardIDs(card: "trips.place.card", name: "trips.place.name",
        category: "trips.place.category", address: "trips.place.address", directions: "trips.place.directions",
        call: "trips.place.call", website: "trips.place.website", save: "trips.place.save", trips: "trips.place.trips")

    /// The place as a destination on the Map. The newest trip there gives the fullest address.
    private func mapPlace(for place: TripPlaceGroup) -> NavigationPlace? {
        guard place.id != Self.unnamedID, let anchor = place.anchor else { return nil }
        let address = place.trips.first(where: { $0.endAddress != nil })?.endAddress ?? place.detail ?? ""
        return SavedPlace(name: place.name, address: address, latitude: anchor.latitude, longitude: anchor.longitude)
            .navigationPlace
    }

    /// Apple's category, phone and website show only for the point of interest that goes by this place's name.
    private func placeCard(for place: TripPlaceGroup) -> PlaceCardContent {
        PlaceCardContent(name: place.name, named: true, address: place.detail ?? "").adding(details)
    }

    /// Hands the place to the Map tab, which lays its routes. Nil when the place has no known position.
    private func directionsAction(to place: TripPlaceGroup) -> (() -> Void)? {
        guard let router, let target = mapPlace(for: place) else { return nil }
        return { router.directions(to: target) }
    }

    /// A route in progress is not replaced from Trips.
    private var guiding: Bool { navigation.isNavigating && !navigation.hasArrived }

    private func summary(_ place: TripPlaceGroup) -> some View {
        let meters = place.trips.reduce(0) { $0 + $1.distanceMeters }
        let card = placeCard(for: place)
        let directions = directionsAction(to: place)
        let offersDirections = directions != nil
        let guiding = self.guiding
        let keys = PlaceActions(content: card, ids: Self.cardIDs, directionsDisabled: guiding, directions: directions)
        return InstrumentSurface(.face) {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(place.name)
                        .font(.title3.weight(.bold))
                        .foregroundStyle(palette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                    // Not at very large text: one more line there would push the first trip off the screen.
                    if let category = card.category, !typeSize.isAccessibilitySize {
                        Text(category)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(palette.inkSoft)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier(Self.cardIDs.category)
                    }
                    if let detail = place.detail {
                        Text(detail)
                            .font(.subheadline)
                            .foregroundStyle(palette.inkSoft)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if typeSize.isAccessibilitySize {
                    // Very large type: two stacked readouts would push the first trip off the screen.
                    Text("\(TripCount.text(place.count)) · \(TelemetryFormat.distance(meters)) mi")
                        .font(.headline)
                        .foregroundStyle(palette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel("\(TripCount.text(place.count)), \(TelemetryFormat.distance(meters)) miles")
                } else {
                    HStack(alignment: .top, spacing: 10) {
                        InstrumentReadout(title: "Trips", value: place.count.formatted(), scale: .primary)
                        InstrumentReadout(title: "Distance", value: TelemetryFormat.distance(meters), unit: "mi",
                                          scale: .primary, spoken: "\(TelemetryFormat.distance(meters)) miles")
                    }
                }
                // At very large text these keys are in the menu at the top instead.
                if keys.hasKeys && !typeSize.isAccessibilitySize {
                    keys
                    if guiding && offersDirections {
                        Text("End the current guidance before starting directions to this place.")
                            .font(.footnote)
                            .foregroundStyle(palette.inkSoft)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if place.id == Self.unnamedID {
                    Text("These trips have no destination address yet. Open a trip to look its address up now.")
                        .font(.footnote)
                        .foregroundStyle(palette.inkSoft)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// The id the grouping gives the trips that have no destination yet.
    private static let unnamedID = "unnamed"

    enum TripOrder: String, CaseIterable, Identifiable {
        case newest = "Newest first"
        case oldest = "Oldest first"
        case longest = "Longest first"

        var id: Self { self }
    }
}

/// The rename and delete in progress for one list of trips.
@MainActor @Observable
final class TripEditor {
    var renaming: TripSummary?
    var deleting: TripSummary?
    var draft = ""
    var error: String?

    func rename(_ trip: TripSummary) {
        draft = trip.name
        renaming = trip
    }
}

/// Trip rows with their swipe and touch-and-hold actions. Used by every list of trips.
private struct TripRows: View {
    let trips: [TripSummary]
    let title: TripListRow.Title
    let editor: TripEditor
    @Environment(\.cockpit) private var palette

    var body: some View {
        ForEach(trips) { trip in
            NavigationLink(value: trip.id) { TripListRow(trip: trip, title: title) }
                .accessibilityIdentifier("trip.row")
                .listRowBackground(palette.surface)
                .listRowSeparatorTint(palette.hairline)
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    Button(role: .destructive) { editor.deleting = trip } label: {
                        Label("Delete", systemImage: "trash")
                    }
                }
                .swipeActions(edge: .leading, allowsFullSwipe: false) {
                    Button { editor.rename(trip) } label: { Label("Rename", systemImage: "pencil") }
                        .tint(.redline)
                }
                .contextMenu {
                    Button("Rename", systemImage: "pencil") { editor.rename(trip) }
                    Button("Delete", systemImage: "trash", role: .destructive) { editor.deleting = trip }
                }
        }
    }
}

/// The rename alert, the delete confirmation and their error, for a list that shows `TripRows`.
private struct TripEditDialogs: ViewModifier {
    @Bindable var editor: TripEditor
    var afterDelete: () -> Void = {}
    @Environment(TripStore.self) private var store

    func body(content: Content) -> some View {
        content
            .alert("Rename trip", isPresented: presented($editor.renaming), presenting: editor.renaming) { trip in
                TextField("Trip name", text: $editor.draft)
                    .textInputAutocapitalization(.words)
                Button("Cancel", role: .cancel) { editor.renaming = nil }
                Button("Save") {
                    attempt { try store.rename(trip.id, to: editor.draft.trimmingCharacters(in: .whitespacesAndNewlines)) }
                }
            } message: { _ in
                Text("Leave the name empty to use the automatic title.")
            }
            .confirmationDialog("Delete trip?", isPresented: presented($editor.deleting), titleVisibility: .visible,
                                presenting: editor.deleting) { trip in
                Button("Delete \(trip.displayName)", role: .destructive) {
                    attempt { try store.delete(trip.id) }
                    afterDelete()
                }
            } message: { _ in
                Text("The route and all its recorded data will be removed from this device.")
            }
            .alert("Trip changes", isPresented: Binding(get: { editor.error != nil }, set: { if !$0 { editor.error = nil } })) {
                Button("OK") { editor.error = nil }
            } message: {
                Text(editor.error ?? "")
            }
    }

    private func presented(_ item: Binding<TripSummary?>) -> Binding<Bool> {
        Binding(get: { item.wrappedValue != nil }, set: { if !$0 { item.wrappedValue = nil } })
    }

    private func attempt(_ action: () throws -> Void) {
        do { try action() } catch { editor.error = error.localizedDescription }
    }
}

/// A value and its unit on one line: "6 trips", "1.5 mi".
private struct TripFigure: View {
    private let value: String
    private let unit: String
    @Environment(\.cockpit) private var palette

    init(_ value: String, _ unit: String) {
        self.value = value
        self.unit = unit
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 3) {
            Text(value)
                .font(CockpitType.value(.subheadline))
                .foregroundStyle(palette.ink)
            if !unit.isEmpty {
                Text(unit)
                    .font(CockpitType.unit())
                    .foregroundStyle(palette.inkSoft)
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.75)
    }
}

private struct TripListRow: View {
    /// What leads the row. Inside a place every automatic title would repeat the place,
    /// so the day leads there. A name the driver chose always leads.
    enum Title { case name, day }

    let trip: TripSummary
    var title: Title = .name
    @Environment(\.cockpit) private var palette
    @Environment(\.dynamicTypeSize) private var typeSize

    private var leadsWithDay: Bool { title == .day && trip.name.isEmpty }

    /// Where the trip began, for the line under the day.
    private var origin: String? {
        if let name = trip.startPlaceName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty { return name }
        guard let street = trip.startAddress?.split(separator: ",").first else { return nil }
        let line = street.trimmingCharacters(in: .whitespacesAndNewlines)
        return line.isEmpty ? nil : line
    }

    private var time: String { trip.startedAt.formatted(date: .omitted, time: .shortened) }

    var body: some View {
        // Three figures on one line, or one per line when the type is very large.
        let figures = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 14))
        VStack(alignment: .leading, spacing: 7) {
            Text(leadsWithDay ? TripDay.dated(trip.startedAt, weekday: true) : trip.displayName)
                .font(.headline)
                .foregroundStyle(palette.ink)
            Group {
                if leadsWithDay {
                    Text(origin.map { "\(time) from \($0)" } ?? time)
                } else {
                    Text(trip.startedAt, format: .dateTime.month(.abbreviated).day().hour().minute())
                }
            }
            .font(.subheadline)
            .foregroundStyle(palette.inkSoft)
            figures {
                TripFigure(TelemetryFormat.distance(trip.distanceMeters), "mi")
                TripFigure(TelemetryFormat.duration(trip.duration), "")
                TripFigure(TelemetryFormat.speed(trip.maximumSpeedMPS), "mph max")
            }
            if trip.interrupted {
                // Symbol and word side by side, not a Label: in a List a Label indents its title
                // and pulls the row separator in with it.
                HStack(spacing: 5) {
                    Image(systemName: "exclamationmark.circle").accessibilityHidden(true)
                    Text("Interrupted")
                }
                .font(.caption)
                .foregroundStyle(palette.inkSoft)
            }
        }
        .padding(.vertical, 6)
        .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
        .accessibilityElement(children: .combine)
    }
}

struct TripDetailView: View {
    let tripID: UUID
    @Environment(TripStore.self) private var store
    @Environment(Garage.self) private var garage
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.cockpit) private var palette
    @State private var detail: TripDetail?
    /// Built once per load, so a replay frame never rescans the points.
    @State private var timeline: TripReplayTimeline?
    @State private var loadError: String?
    @State private var error: String?
    /// The trip whose addresses are being looked up. A lookup for a trip no longer shown changes nothing here.
    @State private var resolvingID: UUID?
    @State private var addressFailed = false
    @State private var share: ShareFile?

    var body: some View {
        Group {
            if let detail {
                CockpitPage {
                    summary(detail.summary)
                    if let report = detail.summary.routeReport { routeReport(report) }
                    if !detail.points.isEmpty, let timeline, timeline.count == detail.points.count {
                        TripReplayView(points: detail.points, timeline: timeline)
                    }
                    stops(detail.stops)
                    events(detail.events)
                }
            } else if let loadError {
                ContentUnavailableView {
                    Label("Trip unavailable", systemImage: "exclamationmark.circle")
                } description: {
                    Text(loadError)
                } actions: {
                    Button("Try again", action: load)
                }
            } else {
                ProgressView("Loading trip")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.backdrop)
        .navigationTitle(detail?.summary.displayName ?? "Trip")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: tripID) {
            load()
            await resolveMissingAddresses()
        }
        .toolbar {
            if detail != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Export CSV", systemImage: "tablecells") { export(.csv) }
                        Button("Export JSON", systemImage: "curlybraces") { export(.json) }
                        Button("Export GPX", systemImage: "location") { export(.gpx) }
                    } label: {
                        Label("Export trip", systemImage: "square.and.arrow.up")
                    }
                    .accessibilityIdentifier("trip.export")
                }
            }
        }
        .sheet(item: $share) { file in ShareSheet(url: file.url) }
        .alert("Trip details", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK") { error = nil }
        } message: {
            Text(error ?? "")
        }
    }

    private func summary(_ trip: TripSummary) -> some View {
        let stacked = typeSize.isAccessibilitySize
        let lead = stacked
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 14))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 10))
        return InstrumentSurface(.face) {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(trip.startedAt, format: .dateTime.weekday(.wide).month(.wide).day().hour().minute())
                        .font(.title3.weight(.bold))
                        .foregroundStyle(palette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                    if trip.interrupted {
                        Label("Trip interrupted", systemImage: "exclamationmark.circle")
                            .font(.subheadline)
                            .foregroundStyle(palette.inkSoft)
                    }
                }

                lead {
                    InstrumentReadout(title: "Distance", value: TelemetryFormat.distance(trip.distanceMeters), unit: "mi",
                                      scale: .primary, spoken: "\(TelemetryFormat.distance(trip.distanceMeters)) miles")
                    InstrumentReadout(title: "Elapsed", value: TelemetryFormat.span(trip.duration),
                                      scale: .primary, spoken: TelemetryFormat.spokenSpan(trip.duration))
                }

                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8, alignment: .topLeading),
                                         count: stacked ? 1 : 2),
                          alignment: .leading, spacing: 8) {
                    InstrumentWell { speedReadout("Top speed", trip.maximumSpeedMPS, precision: 0) }
                    InstrumentWell {
                        InstrumentReadout(title: "Moving time",
                                          value: TelemetryFormat.span(trip.movingDuration),
                                          scale: .compact, spoken: TelemetryFormat.spokenSpan(trip.movingDuration))
                    }
                    InstrumentWell { speedReadout("Average speed", trip.averageSpeedMPS, precision: 1) }
                    InstrumentWell { speedReadout("Moving average", trip.movingAverageSpeedMPS, precision: 1) }
                    if let fuel = FuelCost.dollars(for: trip, cars: garage.cars) {
                        InstrumentWell {
                            InstrumentReadout(title: "Fuel", value: FuelCost.text(fuel), scale: .compact,
                                              spoken: "about \(FuelCost.text(fuel)) in fuel")
                        }
                        .accessibilityIdentifier("trip.fuel")
                    }
                    if trip.carData == true {
                        InstrumentWell {
                            InstrumentReadout(title: "Idle time", value: TelemetryFormat.span(trip.idleDuration ?? 0),
                                              scale: .compact, spoken: TelemetryFormat.spokenSpan(trip.idleDuration ?? 0))
                        }
                        if let rpm = trip.maximumRPM {
                            InstrumentWell {
                                InstrumentReadout(title: "Peak RPM", value: rpm.formatted(.number.precision(.fractionLength(0))),
                                                  scale: .compact, spoken: "\(Int(rpm)) RPM")
                            }
                        }
                    }
                }
                if trip.carData == true {
                    Label("Speed, braking and idle from your car", systemImage: "cable.connector")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(palette.inkSoft)
                        .accessibilityIdentifier("trip.carData")
                }

                InstrumentRule()
                locationRow("Start", name: trip.startPlaceName, address: trip.startAddress, time: trip.startedAt,
                            icon: "circle.inset.filled")
                locationRow("End", name: trip.endPlaceName, address: trip.endAddress, time: trip.endedAt, icon: "flag.checkered")
                if Self.missesAddress(trip) {
                    if resolvingID == tripID {
                        ProgressView("Looking up addresses")
                            .font(.footnote)
                            .foregroundStyle(palette.inkSoft)
                    } else if addressFailed {
                        // The automatic lookup ran and found nothing, or had no network. Trying again is optional.
                        Button("Try the address lookup again") {
                            Task { await resolveAddresses(reportingErrors: true) }
                        }
                        .buttonStyle(CockpitButtonStyle(role: .quiet))
                    }
                }
            }
        }
    }

    /// How a guided trip went against its first arrival estimate: the headline, then each reason with its minutes,
    /// and the places it stopped at with what was likely done there.
    private func routeReport(_ report: TripRouteReport) -> some View {
        InstrumentSurface {
            VStack(alignment: .leading, spacing: 12) {
                InstrumentHeader(title: "Arrival")
                HStack(alignment: .firstTextBaseline) {
                    Text(report.headline)
                        .font(CockpitType.value(.title2))
                        .foregroundStyle(palette.ink)
                    Spacer(minLength: 8)
                    Text("Estimated \(report.firstArrival.formatted(date: .omitted, time: .shortened)), arrived \(report.arrivedAt.formatted(date: .omitted, time: .shortened))")
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(palette.inkSoft)
                        .multilineTextAlignment(.trailing)
                }
                .accessibilityElement(children: .combine)
                ForEach(report.reasons) { reason in
                    InstrumentRule()
                    HStack(spacing: 12) {
                        Image(systemName: reason.symbol)
                            .font(.footnote.weight(.semibold))
                            .rowBadge()
                        Text(reason.title)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(palette.ink)
                            .lineLimit(2)
                        Spacer(minLength: 8)
                        Text(reason.detail)
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                            .foregroundStyle(reason.seconds < 0 ? Color(red: 0.2, green: 0.7, blue: 0.35) : palette.inkSoft)
                    }
                    .accessibilityElement(children: .combine)
                }
                ForEach(report.pauses.filter { $0.duration(until: report.arrivedAt) >= 60 }) { pause in
                    InstrumentRule()
                    HStack(spacing: 12) {
                        Image(systemName: pause.activity.symbol)
                            .font(.footnote.weight(.semibold))
                            .rowBadge()
                        VStack(alignment: .leading, spacing: 2) {
                            Text(pause.placeName ?? (pause.tapped ? "Paused" : "Stopped"))
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(palette.ink)
                            Text([pause.activity == .unknown ? nil : pause.activity.title,
                                  pause.startedAt.formatted(date: .omitted, time: .shortened)].compactMap { $0 }.joined(separator: " · "))
                                .font(.footnote)
                                .foregroundStyle(palette.inkSoft)
                        }
                        Spacer(minLength: 8)
                        Text(TelemetryFormat.span(pause.duration(until: report.arrivedAt)))
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(palette.inkSoft)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
        .accessibilityIdentifier("trip.routeReport")
    }

    private func speedReadout(_ title: String, _ metersPerSecond: Double, precision: Int) -> some View {
        InstrumentReadout(title: title, value: TelemetryFormat.speed(metersPerSecond, precision: precision), unit: "mph",
                          scale: .compact,
                          spoken: "\(TelemetryFormat.speed(metersPerSecond, precision: precision)) miles per hour")
    }

    /// The lines an endpoint shows: a saved place name on top with the address beneath it, or the address
    /// alone. A name that only repeats the address's first line is not shown twice.
    static func endpointLines(name: String?, address: String?) -> (primary: String?, secondary: String?) {
        let address = address.flatMap { value -> String? in
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        guard let name = EndpointName.clean(name, address: address) else { return (address, nil) }
        return (name, address)
    }

    private func locationRow(_ title: String, name: String?, address: String?, time: Date, icon: String) -> some View {
        let lines = Self.endpointLines(name: name, address: address)
        return HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.footnote.weight(.semibold))
                .rowBadge()
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(CockpitType.label).foregroundStyle(palette.inkSoft)
                if let primary = lines.primary {
                    Text(primary)
                        .font(lines.secondary == nil ? .subheadline.weight(.medium) : .subheadline.weight(.semibold))
                        .foregroundStyle(palette.ink).textSelection(.enabled)
                }
                if let secondary = lines.secondary {
                    Text(secondary).font(.footnote).foregroundStyle(palette.inkSoft).textSelection(.enabled)
                }
                Text(time, format: .dateTime.month(.abbreviated).day().hour().minute().second())
                    .font(CockpitType.unit(.footnote))
                    .foregroundStyle(palette.inkSoft)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func stops(_ stops: [TripStop]) -> some View {
        InstrumentSurface {
            VStack(alignment: .leading, spacing: 12) {
                InstrumentHeader(title: "Stops", detail: stops.isEmpty ? nil : stops.count.formatted())
                if stops.isEmpty {
                    Text("No stops detected").font(.subheadline).foregroundStyle(palette.inkSoft)
                }
                ForEach(stops) { stop in
                    InstrumentRule()
                    HStack(alignment: .firstTextBaseline) {
                        Text(TelemetryFormat.span(stop.duration))
                            .font(CockpitType.value(.title3))
                            .accessibilityLabel(TelemetryFormat.spokenSpan(stop.duration))
                            .foregroundStyle(palette.ink)
                        Spacer(minLength: 8)
                        Text("\(stop.startedAt.formatted(date: .omitted, time: .shortened)) to \(stop.endedAt.formatted(date: .omitted, time: .shortened))")
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(palette.inkSoft)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    private func events(_ events: [DrivingEvent]) -> some View {
        InstrumentSurface {
            VStack(alignment: .leading, spacing: 12) {
                InstrumentHeader(title: "Acceleration and braking", detail: events.isEmpty ? nil : events.count.formatted())
                if events.isEmpty {
                    Text("No events detected").font(.subheadline).foregroundStyle(palette.inkSoft)
                }
                ForEach(events) { event in
                    InstrumentRule()
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: event.kind == .acceleration ? "arrow.up.right" : "arrow.down.right")
                            .font(.footnote.weight(.bold))
                            .rowBadge()
                        VStack(alignment: .leading, spacing: 4) {
                            Text(event.kind == .acceleration ? "Acceleration" : "Braking")
                                .font(.headline)
                                .foregroundStyle(palette.ink)
                            Text("\(TelemetryFormat.speed(event.speedMPS, precision: 1)) mph · \(event.accelerationMPS2.formatted(.number.precision(.fractionLength(2)))) m/s²")
                                .font(CockpitType.value(.subheadline))
                                .foregroundStyle(palette.ink)
                            Text(event.timestamp, format: .dateTime.hour().minute().second())
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(palette.inkSoft)
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    private func load() {
        do {
            let loaded = try store.loadTrip(tripID)
            timeline = TripReplayTimeline(points: loaded.points)
            detail = loaded
            loadError = nil
        } catch {
            loadError = error.localizedDescription
        }
    }

    private func export(_ format: TripExportFormat) {
        do { share = ShareFile(url: try store.exportTrip(tripID, format: format)) }
        catch { self.error = error.localizedDescription }
    }

    /// A start or end place without an address, on a trip with points to look one up from.
    private static func missesAddress(_ trip: TripSummary) -> Bool {
        trip.pointCount > 0 && ((trip.startAddress?.isEmpty ?? true) || (trip.endAddress?.isEmpty ?? true))
    }

    /// Looks up a missing start or end address once, when the trip is opened. The list never looks any up,
    /// and a trip whose addresses are saved makes no request.
    private func resolveMissingAddresses() async {
        guard let summary = detail?.summary, summary.id == tripID, Self.missesAddress(summary) else { return }
        await resolveAddresses(reportingErrors: false)
    }

    private func resolveAddresses(reportingErrors: Bool) async {
        let id = tripID
        guard resolvingID == nil else { return }
        resolvingID = id
        addressFailed = false
        defer { if resolvingID == id { resolvingID = nil } }
        var failure: Error?
        do { try await store.resolveAddresses(id) } catch { failure = error }
        // Another trip opened, or this one closed, while the lookup ran: its result is saved, nothing is shown.
        guard !Task.isCancelled, detail?.summary.id == id else { return }
        load()
        if let failure {
            addressFailed = true
            if reportingErrors { error = failure.localizedDescription }
        }
    }
}

private struct TripReplayView: View {
    let points: [TripPoint]
    let timeline: TripReplayTimeline
    @Environment(\.cockpit) private var palette
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("map.style") private var style: RouteMapStyle = .standard
    @AppStorage("map.pitch") private var pitched = false
    @State private var revision = UUID()
    @State private var playback = TripReplayPlayback()
    @State private var hasSelection = false
    @State private var replayRate: ReplayRate = .normal
    @State private var focus: RouteMap.MapFocus?
    /// The replay map fills the screen, with nothing around it to scroll.
    @State private var expanded = false
    @State private var controls: [NavigationRoadControl] = []

    private var duration: TimeInterval { timeline.duration }

    /// Live road alerts cover OpenStreetMap lookups; with them off, the trip asks nothing.
    private static var looksUpControls: Bool {
        let defaults = UserDefaults.standard
        let enabled = defaults.object(forKey: "navigation.liveAlerts") == nil || defaults.bool(forKey: "navigation.liveAlerts")
        return enabled && !ProcessInfo.processInfo.arguments.contains { $0.hasPrefix("-Redline") }
    }

    private func map(live: Bool) -> RouteMap {
        RouteMap(routes: [points], revision: revision, layer: .speed, style: style, pitched: pitched,
                 focus: focus, replay: live ? .init(timeline: timeline, playback: playback, visible: hasSelection) : nil,
                 onPick: select, controls: controls)
    }

    /// The play key, timeline and the point under the marker. The readout refreshes four times a second while
    /// playing. The marker moves on every display frame inside the map, without re-rendering this view.
    private var readout: some View {
        TimelineView(.animation(minimumInterval: 0.25, paused: !playback.isPlaying)) { _ in
            let now = offset
            VStack(alignment: .leading, spacing: 12) {
                replayControls(at: now)
                InstrumentRule()
                if hasSelection, let sample = sample(at: now) {
                    sampleDetails(sample)
                } else {
                    EmptyView()
                }
            }
        }
    }

    private func expandKey(full: Bool) -> some View {
        Button { expanded = !full } label: {
            Image(systemName: full ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                .font(.body.weight(.semibold))
                .foregroundStyle(palette.ink)
                .frame(width: 44, height: 44)
                .floatingSurface(cornerRadius: 14)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(full ? "Close full screen map" : "Full screen map")
        .accessibilityIdentifier(full ? "replay.collapse" : "replay.expand")
    }

    private var fullScreen: some View {
        map(live: true)
            .accessibilityIdentifier("trip.routeMap.full")
            .ignoresSafeArea()
            .overlay(alignment: .topLeading) {
                RouteMapControls(style: $style, pitched: $pitched).padding(12)
            }
            .overlay(alignment: .topTrailing) { expandKey(full: true).padding(12) }
            .safeAreaInset(edge: .bottom) {
                readout
                    .padding(16)
                    .floatingSurface(cornerRadius: 24)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 4)
            }
    }

    /// Trip seconds now. While playing, the map reads the same anchor on every display frame.
    private var offset: TimeInterval { playback.offset(at: CACurrentMediaTime(), duration: duration) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            InstrumentHeader(title: "Replay", detail: controlsDetail)
                .padding(.horizontal, 4)
                .padding(.top, 4)
            map(live: !expanded)
                // On the map itself: set after the overlays it would rename the keys laid over the map.
                .accessibilityIdentifier("trip.routeMap")
                .frame(height: 380)
                .clipShape(.rect(cornerRadius: 22))
                .overlay {
                    RoundedRectangle(cornerRadius: 22)
                        .strokeBorder(palette.hairline, lineWidth: 1)
                        .allowsHitTesting(false)
                }
                .overlay(alignment: .topLeading) {
                    RouteMapControls(style: $style, pitched: $pitched).padding(12)
                }
                .overlay(alignment: .topTrailing) { expandKey(full: false).padding(12) }

            InstrumentSurface {
                VStack(alignment: .leading, spacing: 12) {
                    if !expanded { readout }
                    InstrumentRule()
                    speedLegend
                }
            }
        }
        .fullScreenCover(isPresented: $expanded) { fullScreen }
        .task(id: playback) { await stopAtEnd() }
        .task(id: points.count) { await loadControls() }
        .onChange(of: replayRate) { _, rate in
            playback.setRate(rate.rawValue, at: CACurrentMediaTime(), duration: duration)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { pause() }
        }
        .onDisappear { pause() }
    }

    /// How many mapped stop signs and signals the trip passed, once they are known.
    private var controlsDetail: String? {
        let stops = controls.filter { $0.kind == .stop }.count
        let signals = controls.count - stops
        var parts: [String] = []
        if stops > 0 { parts.append(stops == 1 ? "1 stop sign" : "\(stops) stop signs") }
        if signals > 0 { parts.append(signals == 1 ? "1 signal" : "\(signals) signals") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func loadControls() async {
        guard Self.looksUpControls, controls.isEmpty, points.count > 1 else { return }
        let points = self.points
        guard let found = try? await Task.detached(priority: .utility, operation: {
            try await TripRoadControls.lookup(along: points)
        }).value, !Task.isCancelled else { return }
        controls = found
    }

    /// The recorded point the readout shows: the one the marker is on or nearest to.
    private func sample(at offset: TimeInterval) -> TripPoint? {
        guard let frame = timeline.frame(at: offset), points.indices.contains(frame.sampleIndex) else { return nil }
        return points[frame.sampleIndex]
    }

    /// Sleeps until playback reaches the end of the trip, then leaves it paused there.
    private func stopAtEnd() async {
        guard let end = playback.endTime(duration: duration) else { return }
        let wait = end - CACurrentMediaTime()
        if wait > 0 {
            do { try await Task.sleep(for: .seconds(wait)) } catch { return }
        }
        playback.pause(at: CACurrentMediaTime(), duration: duration)
    }

    private func pause() {
        playback.pause(at: CACurrentMediaTime(), duration: duration)
    }

    private var speedLegend: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Route speed · mph").font(CockpitType.label).foregroundStyle(palette.inkSoft)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { speedLabels }
                VStack(alignment: .leading, spacing: 5) { speedLabels }
            }
        }
    }

    private var speedLabels: some View {
        ForEach(SpeedBand.allCases, id: \.self) { band in
            Label {
                Text(band.label)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(palette.ink)
                    .fixedSize(horizontal: true, vertical: false)
            } icon: {
                Capsule().fill(band.color).frame(width: 14, height: 5)
            }
        }
    }

    private func replayControls(at offset: TimeInterval) -> some View {
        VStack(spacing: 2) {
            HStack(spacing: 10) {
                Button {
                    let now = CACurrentMediaTime()
                    if playback.isPlaying {
                        playback.pause(at: now, duration: duration)
                    } else {
                        hasSelection = true
                        playback.play(at: now, duration: duration)
                    }
                } label: {
                    Image(systemName: playback.isPlaying ? "pause.fill" : "play.fill")
                        .font(.headline)
                        .foregroundStyle(palette.onSignal)
                        .frame(width: 48, height: 48)
                        .background(palette.signalFill, in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .disabled(duration == 0)
                .opacity(duration == 0 ? 0.45 : 1)
                .accessibilityLabel(playback.isPlaying ? "Pause replay" : "Play replay")
                .accessibilityIdentifier("replay.play")

                Slider(value: Binding(get: { offset }, set: { value in
                    hasSelection = true
                    playback.seek(to: value, duration: duration)
                }), in: 0...max(duration, 0.1))
                .tint(palette.signal)
                .disabled(duration == 0)
                .accessibilityLabel("Trip timeline")
                .accessibilityValue(TelemetryFormat.duration(offset, includeSeconds: true))
                .accessibilityIdentifier("replay.timeline")

                Menu {
                    Picker("Playback speed", selection: $replayRate) {
                        ForEach(ReplayRate.allCases) { Text($0.label).tag($0) }
                    }
                } label: {
                    Text(replayRate.label)
                        .font(CockpitType.value(.subheadline))
                        .foregroundStyle(palette.ink)
                        .padding(.horizontal, 8)
                        .frame(minWidth: 48, minHeight: 44)
                        .background(palette.well, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .accessibilityLabel("Playback speed")
                .accessibilityValue(replayRate.label)
                .accessibilityIdentifier("replay.rate")
            }
            HStack {
                Text(TelemetryFormat.duration(offset, includeSeconds: true))
                Spacer()
                Text(TelemetryFormat.duration(duration, includeSeconds: true))
            }
            .font(CockpitType.unit(.caption))
            .foregroundStyle(palette.inkSoft)
            .accessibilityHidden(true)
        }
    }

    private func sampleDetails(_ point: TripPoint) -> some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(TelemetryFormat.speed(point.speedMPS, precision: 0))
                        .font(CockpitType.value(.largeTitle))
                        .foregroundStyle(palette.ink)
                        .contentTransition(.numericText())
                    Text("mph")
                        .font(CockpitType.unit(.subheadline))
                        .foregroundStyle(palette.inkSoft)
                }
                Text(point.timestamp, format: .dateTime.hour().minute().second())
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(palette.ink)
                Text(sampleMeasurements(point))
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(palette.inkSoft)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("replay.sample")
            Spacer(minLength: 0)
            Button {
                focus = .init(coordinate: point.mapCoordinate, distance: RouteMap.replayCameraDistance)
            } label: {
                Label("Center on sample", systemImage: "scope")
                    .labelStyle(.iconOnly)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(palette.ink)
                    .frame(width: 44, height: 44)
                    .background(palette.well, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private func sampleMeasurements(_ point: TripPoint) -> String {
        var values = ["GPS ±\(TelemetryFormat.feet(point.horizontalAccuracy)) ft"]
        if point.verticalAccuracy != nil { values.append("Altitude \(TelemetryFormat.feet(point.altitude)) ft") }
        if let heading = point.heading { values.append("Course \(heading.formatted(.number.precision(.fractionLength(0))))°") }
        return values.joined(separator: " · ")
    }

    private func select(_ point: TripPoint) {
        guard let index = points.firstIndex(where: { $0.id == point.id }) else { return }
        hasSelection = true
        playback.seek(to: timeline.offset(of: index), duration: duration)
    }

    enum ReplayRate: Double, Identifiable, CaseIterable {
        case half = 0.5, normal = 1, double = 2, five = 5, ten = 10

        var id: Self { self }
        var label: String { "\(rawValue.formatted())×" }
    }
}

func coordinateLabel(latitude: Double, longitude: Double) -> String {
    let precision: FloatingPointFormatStyle<Double> = .number.precision(.fractionLength(6))
    return "\(latitude.formatted(precision)), \(longitude.formatted(precision))"
}

struct ShareFile: Identifiable {
    let url: URL
    var id: URL { url }
}

struct ShareSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

/// The logbook sheet's surface: Liquid Glass on iOS 26 with a neutral wash, a solid sheet before it.
private struct LogbookGlass: View {
    let shape: UnevenRoundedRectangle
    @Environment(\.cockpit) private var palette

    var body: some View {
        if #available(iOS 26, *) {
            Color.clear.glassEffect(.regular.tint(palette.backdrop.opacity(0.62)), in: shape)
        } else {
            shape.fill(palette.backdrop)
                .overlay { shape.strokeBorder(palette.hairline, lineWidth: 1).allowsHitTesting(false) }
                .shadow(color: .black.opacity(0.22), radius: 18, y: -2)
        }
    }
}
