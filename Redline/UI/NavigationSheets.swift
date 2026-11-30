import SwiftUI

struct NavigationSheet<Content: View>: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.cockpit) private var palette
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        NavigationStack {
            content
                .background(palette.backdrop)
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                            .accessibilityIdentifier("navigation.sheetDone")
                    }
                }
        }
        .presentationDragIndicator(.visible)
    }
}

struct NavigationCoverageSheet: View {
    @Environment(DriveNavigation.self) private var navigation
    @Environment(\.cockpit) private var palette
    @State private var confirmingAlternateRoadServer = false

    var body: some View {
        @Bindable var model = navigation

        NavigationSheet(title: "Sources and coverage") {
            Form {
                Section("Map and directions") {
                    Text("Apple Maps provides map detail, road traffic colors, destination search and driving directions.")
                    Text("Traffic colors show where Apple has available congestion coverage, with or without a route. Redline does not read or export Apple's traffic layer as incident data.")
                }
                .listRowBackground(palette.surface)

                Section {
                    Toggle("Look up posted speed limits", isOn: $model.isSpeedLimitLookupEnabled)
                        .accessibilityIdentifier("navigation.limitLookup")
                    LabeledContent("Posted limit", value: postedLimit)
                    if let limit = navigation.speedLimit {
                        if limit.isInventoryReference { LabeledContent("Inventory reference", value: "\(limit.mph) mph") }
                        LabeledContent("Source", value: limit.source)
                    }
                } header: {
                    Text("Speed limits")
                } footer: {
                    Text("Redline shows numeric limits from matched OpenStreetMap roads. In Florida, FDOT REF can supplement an untagged eligible road or provide a fallback when mapped data is unavailable. A precise moving fix and close centerline agreement are required. Inventory values can include unsigned-road defaults and are not confirmation of current posted signs. Follow the signs you see on the road.")
                }
                .listRowBackground(palette.surface)

                Section {
                    Toggle("Live road and weather alerts", isOn: $model.isLiveAlertsEnabled)
                        .accessibilityIdentifier("navigation.liveAlerts")
                    Text("Alerts may include National Weather Service warnings, state transportation agency work zones, and cameras mapped in OpenStreetMap. Mapped stop signs and signals appear at close zoom when their road relationship is supported. Signal phase and exact lane control are unavailable. Your reports appear on this device only.")
                    Link("© OpenStreetMap contributors", destination: URL(string: "https://www.openstreetmap.org/copyright")!)
                    if navigation.isMapboxTokenSet {
                        Text("Crashes, closures and road work on your route come from Mapbox. While guidance runs, your position on the route and your destination are sent to Mapbox.")
                        Link("© Mapbox", destination: URL(string: "https://www.mapbox.com/about/maps/")!)
                    }
                    Text(navigation.dataStatus)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    // Traffic incidents follow this switch, so their note is only true while it is on.
                    if model.isLiveAlertsEnabled, let traffic = navigation.trafficStatus {
                        Text(traffic)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("navigation.trafficStatus")
                    }
                } header: {
                    Text("Alerts")
                } footer: {
                    Text("This switch controls road controls and live road/weather lookups. Tile requests use a rounded area; statewide work-zone feeds send no route or GPS fix. Apple map traffic has its own Map options switch. Mapped coverage and reports may be incomplete; follow current signs and conditions.")
                }
                .listRowBackground(palette.surface)

                Section {
                    Text("Optional, off by default. " + NavigationRoadProvider.disclosure)
                        .font(.footnote)
                        .accessibilityIdentifier("navigation.alternateRoadDisclosure")
                    Toggle("Use alternate public road server", isOn: Binding(
                        get: { model.isAlternateRoadServerEnabled },
                        set: { enabled in
                            if enabled { confirmingAlternateRoadServer = true }
                            else { model.isAlternateRoadServerEnabled = false }
                        }))
                        .accessibilityIdentifier("navigation.alternateRoadServer")
                    Link("Public server details", destination: URL(string: "https://wiki.openstreetmap.org/wiki/Overpass_API")!)
                } header: {
                    Text("Alternate road server")
                } footer: {
                    Text("Uses VK Maps first, with the usual OpenStreetMap servers as fallbacks. These public services can be unavailable, and mapped signs and limits can be incomplete. Turn this off to return to the usual servers.")
                }
                .listRowBackground(palette.surface)
            }
            .scrollContentBackground(.hidden)
        }
        .alert("Use VK Maps road data?", isPresented: $confirmingAlternateRoadServer) {
            Button("Enable alternate server") { model.isAlternateRoadServerEnabled = true }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(NavigationRoadProvider.disclosure)
        }
    }

    private var postedLimit: String {
        guard let speedLimit = navigation.speedLimit, !speedLimit.isInventoryReference else { return "Unavailable" }
        return "\(speedLimit.mph) mph"
    }
}

struct NavigationReportSheet: View {
    @Environment(DriveNavigation.self) private var navigation
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.cockpit) private var palette

    var body: some View {
        // Two large keys: quick to hit from the driving seat. They stack at very large type.
        let keys = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 10))
            : AnyLayout(HStackLayout(spacing: 10))
        NavigationSheet(title: "Report an alert") {
            CockpitPage {
                InstrumentSurface {
                    VStack(alignment: .leading, spacing: 14) {
                        InstrumentHeader(title: "At your current location")
                        keys {
                            report(.hazard, title: "Hazard")
                            report(.speedCheck, title: "Speed check")
                        }
                        Text(navigation.position == nil
                             ? "Redline needs a GPS fix to attach a location."
                             : "Reports appear in Redline on this iPhone only.")
                            .font(.footnote)
                            .foregroundStyle(palette.inkSoft)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func report(_ kind: NavigationAlert.Kind, title: String) -> some View {
        let unavailable = navigation.position == nil
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        return Button {
            navigation.addReport(kind)
            dismiss()
        } label: {
            VStack(spacing: 10) {
                Image(systemName: kind.mapSymbol)
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(palette.signal)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.headline)
                    .foregroundStyle(palette.ink)
                    .multilineTextAlignment(.center)
            }
            .padding(.vertical, 14)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: 104)
            .background(palette.well, in: shape)
            .overlay {
                shape
                    .strokeBorder(palette.hairline, lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(unavailable)
        .opacity(unavailable ? 0.45 : 1)
        .accessibilityIdentifier(kind == .hazard ? "navigation.reportHazard" : "navigation.reportSpeedCheck")
    }
}

struct NavigationAlertsSheet: View {
    @Environment(DriveNavigation.self) private var navigation
    @Environment(\.cockpit) private var palette
    let selected: NavigationAlert?

    var body: some View {
        NavigationSheet(title: selected?.title ?? (navigation.isNavigating ? "Alerts ahead" : "Nearby alerts")) {
            if let selected {
                detail(selected)
            } else if navigation.alerts.isEmpty {
                ContentUnavailableView("No alerts available", systemImage: "exclamationmark.shield",
                                       description: Text([navigation.dataStatus, trafficNote].compactMap { $0 }.joined(separator: " ")))
            } else {
                List {
                    Section {
                        ForEach(navigation.alerts) { alert in
                            NavigationLink {
                                detail(alert).navigationTitle(alert.title).navigationBarTitleDisplayMode(.inline)
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: alert.mapSymbol)
                                        .font(.body.weight(.semibold))
                                        .foregroundStyle(palette.signal)
                                        .frame(width: 38, height: 38)
                                        .background(palette.well, in: Circle())
                                        .accessibilityHidden(true)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(alert.title).font(.headline).foregroundStyle(palette.ink)
                                        Text(alert.source).font(.subheadline).foregroundStyle(palette.inkSoft)
                                    }
                                    if let meters = metersAhead(alert) {
                                        Spacer(minLength: 8)
                                        Text(NavigationFormat.ahead(meters))
                                            .font(CockpitType.unit(.subheadline))
                                            .foregroundStyle(palette.inkSoft)
                                            .lineLimit(1)
                                            .fixedSize()
                                            .accessibilityLabel(NavigationFormat.spokenAhead(meters))
                                    }
                                }
                                .frame(minHeight: 48)
                            }
                            .listRowBackground(palette.surface)
                            .listRowSeparatorTint(palette.hairline)
                        }
                    } footer: {
                        if let trafficNote {
                            Text(trafficNote)
                                .accessibilityIdentifier("navigation.trafficStatus")
                        }
                    }
                }
                .scrollContentBackground(.hidden)
            }
        }
    }

    /// Why traffic incidents are missing from this list. Incidents follow the live alerts switch, so
    /// there is nothing to explain while that switch is off.
    private var trafficNote: String? {
        navigation.isLiveAlertsEnabled ? navigation.trafficStatus : nil
    }

    /// Only the nearest alert on the road ahead carries a distance.
    private func metersAhead(_ alert: NavigationAlert) -> Double? {
        guard let ahead = navigation.nextRoadAlert, ahead.alert.id == alert.id, ahead.meters >= 15 else { return nil }
        return ahead.meters
    }

    private func detail(_ alert: NavigationAlert) -> some View {
        CockpitPage {
            InstrumentSurface {
                VStack(alignment: .leading, spacing: 12) {
                    Label {
                        Text(alert.title)
                            .foregroundStyle(palette.ink)
                    } icon: {
                        Image(systemName: alert.mapSymbol)
                            .foregroundStyle(palette.signal)
                    }
                    .font(.title2.weight(.bold))
                    .accessibilityAddTraits(.isHeader)
                    if !alert.detail.isEmpty {
                        Text(alert.detail)
                            .foregroundStyle(palette.ink)
                            .textSelection(.enabled)
                    }
                    InstrumentRule()
                    if let meters = metersAhead(alert) {
                        LabeledContent("Ahead", value: NavigationFormat.ahead(meters)).font(.subheadline)
                    }
                    LabeledContent("Source", value: alert.source).font(.subheadline)
                }
            }
        }
    }
}
