import Contacts
import MapKit
import SwiftUI

/// The anchored result list under the Map's real text field. Search generations and stale
/// response protection remain in NavigationSearch; local rows never start a network request.
struct InlineDestinationResults: View {
    let query: String
    let search: NavigationSearch
    let visited: [SavedPlace]
    let saved: [SavedPlace]
    let recents: [SavedPlace]
    let activeGuidance: Bool
    let choose: (NavigationPlace) -> Void
    let submit: () -> Void
    let localError: String?
    let maximumHeight: CGFloat
    /// Places already shown above the rows, as tiles: a recent that is one of them is not listed again.
    var hidden: [SavedPlace] = []
    /// Searches the typed text can run around the driver, and the nearest places for it.
    var nearby: NearbySearch? = nil
    var searchNearby: (NearbyTopic) -> Void = { _ in }
    @Environment(\.cockpit) private var palette
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var resolving: Task<Void, Never>?
    @State private var contentHeight: CGFloat = 44
    /// Recents show the latest three until the driver asks for the rest.
    @State private var allRecents = false

    private var clean: String { NavigationSearch.normalized(query) }
    private func matches(_ values: [SavedPlace], excluding earlier: [SavedPlace] = []) -> [SavedPlace] {
        Array(values.filter { place in
            (clean.isEmpty || place.matches(clean)) && !earlier.contains { existing in
                existing.id == place.id || (existing.name.localizedCaseInsensitiveCompare(place.name) == .orderedSame &&
                    Geo.distance(existing.latitude, existing.longitude, place.latitude, place.longitude) < 20)
            }
        }.prefix(6))
    }
    private var visitedMatches: [SavedPlace] { clean.count >= 2 ? matches(visited) : [] }
    private var savedMatches: [SavedPlace] { matches(saved, excluding: visitedMatches) }
    private var recentMatches: [SavedPlace] { matches(recents, excluding: visitedMatches + savedMatches + hidden) }
    /// The hint answers a first typed letter, and fills the panel when there is nothing else to show. Over a
    /// list of recents at rest it is only noise.
    /// Apple's suggestions, less the places already listed as nearby with how far they are.
    private var suggestions: [NavigationSuggestion] {
        let listed = Set((nearby?.previews ?? []).map { $0.name.lowercased() })
        return Array(search.suggestions.filter { !listed.contains($0.title.lowercased()) }.prefix(6))
    }
    /// Only a first typed letter gets the hint. An empty field over no recents shows nothing at all, so the
    /// drawer is Search, the quick keys and Your places, with no box of instructions under them.
    private var showsHint: Bool { clean.count == 1 }
    private var isEmpty: Bool {
        clean.isEmpty && !activeGuidance && localError == nil && savedMatches.isEmpty && recentMatches.isEmpty
            && suggestions.isEmpty && search.results.isEmpty && !search.isSearching && search.error == nil
    }

    var body: some View {
        if !isEmpty { list }
    }

    private var list: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if activeGuidance {
                    Text("End the current guidance before choosing another destination.")
                        .font(.footnote).padding(12)
                }
                localSection("Visited places", values: visitedMatches)
                localSection("Saved", values: savedMatches)
                recentsSection
                if let localError { Text(localError).font(.footnote).padding(12) }
                if let nearby, clean.count >= 2 { nearbySection(nearby) }
                if !suggestions.isEmpty {
                    heading("Apple Maps suggestions")
                    ForEach(Array(suggestions.enumerated()), id: \.element.id) { index, suggestion in
                        Button {
                            resolving?.cancel()
                            resolving = Task {
                                if let place = await search.resolve(suggestion), !Task.isCancelled { choose(place) }
                            }
                        } label: { row(suggestion.title, subtitle: suggestion.subtitle, symbol: "magnifyingglass") }
                        .disabled(!search.canSelectResults || activeGuidance)
                        .accessibilityIdentifier("navigation.suggestion.\(index).\(suggestion.title)")
                    }
                }
                if !search.results.isEmpty {
                    heading("Apple Maps places")
                    ForEach(Array(search.results.prefix(6).enumerated()), id: \.element.id) { index, place in
                        Button { choose(place) } label: { row(place.title, subtitle: SavedPlace.address(of: place), symbol: "mappin") }
                            .disabled(!search.canSelectResults || activeGuidance)
                            .accessibilityIdentifier("navigation.destination.\(place.title)" + (search.results.filter { $0.title == place.title }.count > 1 ? ".\(index)" : ""))
                    }
                }
                if search.isSearching { ProgressView(search.isResolving ? "Finding that place" : "Searching Apple Maps").padding(12) }
                if let error = search.error { Text(error).font(.footnote).padding(12) }
                if clean.count >= 2, !search.isSearching {
                    Button(action: submit) {
                        row("Search Apple Maps", subtitle: "for \u{201C}\(query.trimmingCharacters(in: .whitespaces))\u{201D}",
                            symbol: "magnifyingglass")
                    }
                    .accessibilityIdentifier("navigation.searchSubmit")
                } else if showsHint {
                    // One short line at large text: the long hint ran past the drawer above the keyboard.
                    Text(typeSize.isAccessibilitySize
                         ? "Enter a place or address."
                         : "Enter an address or place. Visited matches appear first; other suggestions come from Apple Maps.")
                        .font(.footnote).foregroundStyle(palette.inkSoft).padding(12)
                }
            }
            .buttonStyle(.plain)
            .background {
                GeometryReader { geometry in
                    Color.clear.preference(key: InlineResultsHeight.self, value: geometry.size.height)
                }
            }
        }
        .frame(height: min(maximumHeight, max(44, contentHeight)))
        .onPreferenceChange(InlineResultsHeight.self) { height in
            if height.isFinite, abs(height - contentHeight) > 0.5 { contentHeight = height }
        }
        // A faint well on the drawer's glass, like the list of nearby places: no opaque card inside the glass.
        .background(palette.ink.opacity(0.06), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        // One container element carries the identifier and the panel's own frame. Without it SwiftUI may
        // hand the identifier down to the hint text alone, and the panel is then judged by a line of text.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("navigation.inlineResults")
        .onDisappear { resolving?.cancel() }
    }

    /// The three latest recents, then Show more for the rest. A typed search lists every match.
    @ViewBuilder private var recentsSection: some View {
        let all = recentMatches
        let folds = clean.isEmpty && all.count > 3
        localSection("Recents", values: folds && !allRecents ? Array(all.prefix(3)) : all)
        if folds {
            Button { withAnimation(.snappy(duration: 0.2)) { allRecents.toggle() } } label: {
                Label(allRecents ? "Show less" : "Show more", systemImage: allRecents ? "chevron.up" : "chevron.down")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(palette.inkSoft)
                    .padding(.horizontal, 12)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .accessibilityIdentifier("navigation.recentsMore")
        }
    }

    @ViewBuilder private func localSection(_ title: String, values: [SavedPlace]) -> some View {
        if !values.isEmpty {
            heading(title)
            ForEach(values) { place in
                Button { choose(place.navigationPlace) } label: { row(place.name, subtitle: place.address, symbol: symbol(for: place, under: title)) }
                    .disabled(activeGuidance)
                    .accessibilityIdentifier("navigation.local.\(place.id.uuidString)")
            }
        }
    }
    /// A search to run around the driver, then the nearest places for the typed text with how far and where.
    @ViewBuilder private func nearbySection(_ nearby: NearbySearch) -> some View {
        ForEach(Array(nearby.topics.enumerated()), id: \.element.id) { index, topic in
            Button { searchNearby(topic) } label: {
                NearbyRow(look: topic.look, title: topic.title, detail: "Search Nearby")
            }
            .disabled(activeGuidance)
            .accessibilityLabel("\(topic.title), Search Nearby")
            .accessibilityIdentifier(index == 0 ? "search.nearbyRow" : "search.nearbyRow.\(index)")
        }
        ForEach(Array(nearby.previews.enumerated()), id: \.element.id) { index, result in
            Button { choose(result.place) } label: {
                NearbyRow(look: result.look, title: result.name, detail: result.detail)
            }
            .disabled(activeGuidance)
            .accessibilityLabel(result.spoken)
            .accessibilityIdentifier("search.result.\(index)")
        }
    }
    /// A visited place and a recent show when they come from; a saved place shows what it is.
    private func symbol(for place: SavedPlace, under title: String) -> String {
        switch title {
        case "Visited places": "clock.arrow.circlepath"
        case "Recents": "clock"
        default: place.kind.symbol
        }
    }
    /// A section's name in the list: short, bold and in ink, as in Apple Maps.
    private func heading(_ title: String) -> some View {
        Text(title).font(.subheadline.weight(.bold)).foregroundStyle(palette.ink)
            .accessibilityAddTraits(.isHeader)
            .padding(.horizontal, 14).padding(.top, 14).padding(.bottom, 2)
    }
    /// One place: its symbol in a soft round disc, the name, and where it is on one quiet line, with a
    /// hairline under it that starts at the text.
    private func row(_ title: String, subtitle: String, symbol: String) -> some View {
        HStack(spacing: 12) {
            // Ink, not red: red stays for the route, the needle and the one primary action.
            Image(systemName: symbol)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(palette.ink)
                .frame(width: 34, height: 34)
                .background(palette.ink.opacity(0.08), in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(.semibold)).foregroundStyle(palette.ink).lineLimit(1)
                if !subtitle.isEmpty {
                    Text(subtitle).font(.footnote).foregroundStyle(palette.inkSoft).lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading).contentShape(Rectangle())
        .overlay(alignment: .bottom) {
            Rectangle().fill(palette.hairline).frame(height: 1).padding(.leading, 60).allowsHitTesting(false)
        }
    }
}

private struct InlineResultsHeight: PreferenceKey {
    static let defaultValue: CGFloat = 44
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

extension SavedPlace {
    init(_ place: NavigationPlace, kind: Kind = .favorite) {
        // Name first: the business or landmark, else the street address of an unnamed spot.
        self.init(kind: kind, name: PlaceName.display(name: place.mapItem.name, address: Self.address(of: place), fallback: place.title),
                  address: Self.address(of: place),
                  latitude: place.mapItem.placemark.coordinate.latitude, longitude: place.mapItem.placemark.coordinate.longitude)
        if let accuracy = place.mapItem.placemark.location?.horizontalAccuracy, (0...500).contains(accuracy) { referenceAccuracyMeters = accuracy }
    }
    var navigationPlace: NavigationPlace {
        // Keep an already known local address without a second geocoding request.
        let postal = CNMutablePostalAddress()
        postal.street = address
        let item = MKMapItem(placemark: MKPlacemark(coordinate: .init(latitude: latitude, longitude: longitude), postalAddress: postal))
        item.name = name
        return NavigationPlace(item)
    }
    static func address(of place: NavigationPlace) -> String {
        let mark = place.mapItem.placemark
        let street = [mark.subThoroughfare, mark.thoroughfare].compactMap { $0 }.joined(separator: " ")
        return [street, mark.locality, mark.administrativeArea, mark.postalCode].compactMap { $0 }
            .filter { !$0.isEmpty }.joined(separator: ", ")
    }
}
