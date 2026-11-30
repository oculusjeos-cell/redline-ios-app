import MapKit
import SwiftUI

struct TripHistoryView: View {
    @Environment(TripStore.self) private var store
    @Environment(\.cockpit) private var palette
    @State private var query = ""
    @State private var filter: HistoryFilter = .all
    @State private var order: HistoryOrder = .newest
    @State private var pendingRename: TripSummary?
    @State private var pendingDelete: TripSummary?
    @State private var draft = ""
    @State private var error: String?

    private var results: [TripSummary] {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matching = store.trips.filter { trip in
            filter.includes(trip)
                && (search.isEmpty || [trip.displayName, trip.startAddress ?? "", trip.endAddress ?? "",
                                       trip.startPlaceName ?? "", trip.endPlaceName ?? "",
                                       trip.startedAt.formatted(date: .abbreviated, time: .omitted)]
                    .contains { $0.localizedStandardContains(search) })
        }
        return matching.sorted { left, right in
            switch order {
            case .newest: left.startedAt > right.startedAt
            case .oldest: left.startedAt < right.startedAt
            case .longest: left.distanceMeters > right.distanceMeters
            }
        }
    }

    /// Count and total distance of the trips on screen.
    private var tally: String {
        let meters = results.reduce(0) { $0 + $1.distanceMeters }
        let count = results.count == 1 ? "1 trip" : "\(results.count) trips"
        return "\(count) · \(TelemetryFormat.distance(meters)) mi"
    }

    var body: some View {
        List {
            if !results.isEmpty {
                Section {
                    ForEach(results) { trip in
                        NavigationLink(value: trip.id) { TripListRow(trip: trip) }
                            .accessibilityIdentifier("trip.row")
                            .listRowBackground(palette.surface)
                            .listRowSeparatorTint(palette.hairline)
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button(role: .destructive) { pendingDelete = trip } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                            }
                            .swipeActions(edge: .leading, allowsFullSwipe: false) {
                                Button { rename(trip) } label: { Label("Rename", systemImage: "pencil") }
                                    .tint(.redline)
                            }
                            .contextMenu {
                                Button("Rename", systemImage: "pencil") { rename(trip) }
                                Button("Delete", systemImage: "trash", role: .destructive) { pendingDelete = trip }
                            }
                    }
                } header: {
                    Text(tally)
                        .font(CockpitType.unit(.caption))
                        .foregroundStyle(palette.inkSoft)
                        .textCase(nil)
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(palette.backdrop)
        .overlay {
            if results.isEmpty {
                if store.trips.isEmpty {
                    ContentUnavailableView("No saved trips", systemImage: "road.lanes",
                                           description: Text("Open the Dashboard from the Map tab and start a trip to save your route."))
                } else {
                    ContentUnavailableView("No matching trips", systemImage: "magnifyingglass",
                                           description: Text("Try a different search or filter."))
                }
            }
        }
        .navigationTitle("Trips")
        .navigationDestination(for: UUID.self) { TripDetailView(tripID: $0) }
        .searchable(text: $query, prompt: "Name, address or date")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("Show", selection: $filter) {
                        ForEach(HistoryFilter.allCases) { Text($0.rawValue).tag($0) }
                    }
                    Picker("Sort", selection: $order) {
                        ForEach(HistoryOrder.allCases) { Text($0.rawValue).tag($0) }
                    }
                } label: {
                    Label("Filter trips", systemImage: filter == .all ? "line.3.horizontal.decrease"
                          : "line.3.horizontal.decrease.circle.fill")
                }
                .accessibilityIdentifier("trips.filters")
            }
        }
        .alert("Rename trip", isPresented: pending($pendingRename), presenting: pendingRename) { trip in
            TextField("Trip name", text: $draft)
                .textInputAutocapitalization(.words)
            Button("Cancel", role: .cancel) { pendingRename = nil }
            Button("Save") { attempt { try store.rename(trip.id, to: draft.trimmingCharacters(in: .whitespacesAndNewlines)) } }
        } message: { _ in
            Text("Leave the name empty to use the automatic title.")
        }
        .confirmationDialog("Delete trip?", isPresented: pending($pendingDelete), titleVisibility: .visible,
                            presenting: pendingDelete) { trip in
            Button("Delete \(trip.displayName)", role: .destructive) { attempt { try store.delete(trip.id) } }
        } message: { _ in
            Text("The route and all its recorded data will be removed from this device.")
        }
        .alert("Trip changes", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK") { error = nil }
        } message: {
            Text(error ?? "")
        }
    }

    private func pending(_ item: Binding<TripSummary?>) -> Binding<Bool> {
        Binding(get: { item.wrappedValue != nil }, set: { if !$0 { item.wrappedValue = nil } })
    }

    private func rename(_ trip: TripSummary) {
        draft = trip.name
        pendingRename = trip
    }

    private func attempt(_ action: () throws -> Void) {
        do { try action() } catch { self.error = error.localizedDescription }
    }

    enum HistoryFilter: String, CaseIterable, Identifiable {
        case all = "All trips"
        case week = "Last 7 days"
        case month = "Last 30 days"
        case interrupted = "Interrupted recordings"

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

    enum HistoryOrder: String, CaseIterable, Identifiable {
        case newest = "Newest first"
        case oldest = "Oldest first"
        case longest = "Longest first"

        var id: Self { self }
    }
}

private struct TripListRow: View {
    let trip: TripSummary
    @Environment(\.cockpit) private var palette
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        // Three figures on one line, or one per line when the type is very large.
        let figures = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 14))
        VStack(alignment: .leading, spacing: 7) {
            Text(trip.displayName)
                .font(.headline)
                .foregroundStyle(palette.ink)
            Text(trip.startedAt, format: .dateTime.month(.abbreviated).day().hour().minute())
                .font(.subheadline)
                .foregroundStyle(palette.inkSoft)
            figures {
                figure(TelemetryFormat.distance(trip.distanceMeters), "mi")
                figure(TelemetryFormat.duration(trip.duration), "")
                figure(TelemetryFormat.speed(trip.maximumSpeedMPS), "mph max")
            }
            if trip.interrupted {
                Label("Interrupted", systemImage: "exclamationmark.circle")
                    .font(.caption)
                    .foregroundStyle(palette.inkSoft)
            }
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }

    private func figure(_ value: String, _ unit: String) -> some View {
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

struct TripDetailView: View {
    let tripID: UUID
    @Environment(TripStore.self) private var store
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
                    Text(trip.startedAt, format: .dateTime.weekday(.wide).month(.wide).day().year())
                        .font(.title3.weight(.bold))
                        .foregroundStyle(palette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                    if trip.interrupted {
                        Label("Recording interrupted", systemImage: "exclamationmark.circle")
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
                .foregroundStyle(palette.ink)
                // Grows with the symbol at large text instead of letting it run into the words.
                .padding(4)
                .frame(minWidth: 30, minHeight: 30)
                .background(palette.well, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .accessibilityHidden(true)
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
                    VStack(alignment: .leading, spacing: 4) {
                        Text(TelemetryFormat.span(stop.duration))
                            .font(CockpitType.value(.headline))
                            .accessibilityLabel(TelemetryFormat.spokenSpan(stop.duration))
                            .foregroundStyle(palette.ink)
                        Text("\(stop.startedAt.formatted(date: .omitted, time: .standard)) to \(stop.endedAt.formatted(date: .omitted, time: .standard))")
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(palette.ink)
                        Text(coordinateLabel(latitude: stop.latitude, longitude: stop.longitude))
                            .font(CockpitType.unit(.caption))
                            .foregroundStyle(palette.inkSoft)
                            .textSelection(.enabled)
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
                            .foregroundStyle(palette.ink)
                            .padding(4)
                            .frame(minWidth: 30, minHeight: 30)
                            .background(palette.well, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                            .accessibilityHidden(true)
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
                            Text(coordinateLabel(latitude: event.latitude, longitude: event.longitude))
                                .font(CockpitType.unit(.caption))
                                .foregroundStyle(palette.inkSoft)
                                .textSelection(.enabled)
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

    private var duration: TimeInterval { timeline.duration }

    /// Trip seconds now. While playing, the map reads the same anchor on every display frame.
    private var offset: TimeInterval { playback.offset(at: CACurrentMediaTime(), duration: duration) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            InstrumentHeader(title: "Route and replay", detail: "Colored by speed")
                .padding(.horizontal, 4)
                .padding(.top, 4)
            RouteMap(routes: [points], revision: revision, layer: .speed, style: style, pitched: pitched,
                     focus: focus, replay: .init(timeline: timeline, playback: playback, visible: hasSelection),
                     onPick: select)
                .frame(height: 340)
                .clipShape(.rect(cornerRadius: 22))
                .overlay {
                    RoundedRectangle(cornerRadius: 22)
                        .strokeBorder(palette.hairline, lineWidth: 1)
                        .allowsHitTesting(false)
                }
                .overlay(alignment: .topLeading) {
                    RouteMapControls(style: $style, pitched: $pitched).padding(12)
                }
                .accessibilityIdentifier("trip.routeMap")

            InstrumentSurface {
                VStack(alignment: .leading, spacing: 12) {
                    // The readout refreshes four times a second while playing. The marker moves on every
                    // display frame inside the map, without re-rendering this view.
                    TimelineView(.animation(minimumInterval: 0.25, paused: !playback.isPlaying)) { _ in
                        let now = offset
                        VStack(alignment: .leading, spacing: 12) {
                            replayControls(at: now)
                            InstrumentRule()
                            if hasSelection, let sample = sample(at: now) {
                                sampleDetails(sample)
                            } else {
                                Text("Tap the route or scrub the timeline to inspect a recorded point.")
                                    .font(.footnote)
                                    .foregroundStyle(palette.inkSoft)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    InstrumentRule()
                    speedLegend
                }
            }
        }
        .task(id: playback) { await stopAtEnd() }
        .onChange(of: replayRate) { _, rate in
            playback.setRate(rate.rawValue, at: CACurrentMediaTime(), duration: duration)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { pause() }
        }
        .onDisappear { pause() }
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
                    Text(TelemetryFormat.speed(point.speedMPS, precision: 2))
                        .font(CockpitType.value(.title2))
                        .foregroundStyle(palette.ink)
                    Text("mph")
                        .font(CockpitType.unit(.caption))
                        .foregroundStyle(palette.inkSoft)
                }
                Text(point.timestamp, format: .dateTime.month(.abbreviated).day().hour().minute().second().secondFraction(.fractional(3)))
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(palette.ink)
                Text(coordinateLabel(latitude: point.latitude, longitude: point.longitude))
                    .font(CockpitType.unit(.footnote))
                    .foregroundStyle(palette.inkSoft)
                    .textSelection(.enabled)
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
