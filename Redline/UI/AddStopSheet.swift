import SwiftUI

/// Picks a place to drive through on the way. With a route, one tap on a kind (gas, food, coffee) finds those
/// places along the road still to drive, each with the time it adds, and shows them on the map too; Add puts
/// one in as the next stop. A typed search works like the Map's, with saved places first, and then asks whether
/// to stop there before the destination or go on to it after, since that changes the route.
struct AddStopSheet: View {
    let navigation: DriveNavigation
    let saved: SavedPlaces
    let along: AlongRouteSearch
    let choose: (_ place: NavigationPlace, _ afterDestination: Bool) -> Void
    @State private var picked: NavigationPlace?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @State private var query = ""
    @State private var search: NavigationSearch?
    @State private var detent: PresentationDetent = .large
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                if along.kind == nil { field }
                if let kind = along.kind {
                    AlongRouteResults(kind: kind, along: along, add: { add($0.place, after: false) },
                                      back: { along.clear(); detent = .large })
                } else if let search {
                    ScrollView {
                        VStack(spacing: 14) {
                            if canSearchAlong {
                                if query.isEmpty {
                                    kindRows(AlongRouteSearch.kinds)
                                } else if let kind = NearbyKind.asked(by: query) {
                                    kindRows([kind])
                                }
                            }
                            InlineDestinationResults(query: query, search: search, visited: [], saved: saved.places,
                                                     recents: saved.recents, activeGuidance: false,
                                                     choose: pick, submit: { search.submit(query, near: navigation.searchCoordinate) },
                                                     localError: nil, maximumHeight: 520)
                        }
                    }
                    .scrollDismissesKeyboard(.immediately)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.top, 4)
            .navigationTitle(along.kind == nil ? "Add Stop" : "")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }
                        .accessibilityLabel("Cancel")
                        .accessibilityIdentifier("navigation.stopCancel")
                }
            }
        }
        // Half height lets the places found along the route show on the map above the list.
        .presentationDetents([.medium, .large], selection: $detent)
        .presentationBackgroundInteraction(.enabled(upThrough: .medium))
        .presentationDragIndicator(.visible)
        .onAppear {
            if search == nil { search = navigation.makeStopSearch() }
            focused = true
        }
        .onChange(of: query) { _, value in search?.update(value, near: navigation.searchCoordinate) }
        .confirmationDialog(picked.map { "When do you want to stop at \($0.title)?" } ?? "Add a stop",
                            isPresented: Binding(get: { picked != nil }, set: { if !$0 { picked = nil } }),
                            titleVisibility: .visible, presenting: picked) { place in
            Button("Before \(destinationTitle)") { add(place, after: false) }
                .accessibilityIdentifier("navigation.stopBefore")
            Button("After \(destinationTitle)") { add(place, after: true) }
                .accessibilityIdentifier("navigation.stopAfter")
            Button("Cancel", role: .cancel) { picked = nil }
        }
        .onDisappear {
            search?.clear()
            along.clear()
        }
    }

    /// The search capsule, like the Map's.
    private var field: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("Search for a stop", text: $query)
                .textInputAutocapitalization(.words)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .focused($focused)
                .onSubmit { search?.submit(query, near: navigation.searchCoordinate) }
                .accessibilityIdentifier("navigation.stopSearchField")
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear")
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 44)
        .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
    }

    private var canSearchAlong: Bool { navigation.selectedRoute != nil }

    /// One row per kind, on one rounded card: icon disc, then the name.
    private func kindRows(_ kinds: [NearbyKind]) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(kinds.enumerated()), id: \.element.id) { index, kind in
                Button { searchAlong(kind) } label: {
                    HStack(spacing: 12) {
                        Image(systemName: kind.look.symbol)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 32, height: 32)
                            .background(kind.look.tint.gradient, in: Circle())
                        Text(kind.title)
                            .font(.body.weight(.medium))
                            .foregroundStyle(.primary)
                        Spacer(minLength: 0)
                        if kinds.count == 1 {
                            Text("Along route")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.horizontal, 14)
                    .frame(minHeight: 52)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(kind.title) along route")
                .accessibilityIdentifier("navigation.alongKind.\(kind.title)")
                if index < kinds.count - 1 {
                    Divider().padding(.leading, 58)
                }
            }
        }
        .background(Color(uiColor: .secondarySystemGroupedBackground),
                    in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func searchAlong(_ kind: NearbyKind) {
        guard let route = navigation.selectedRoute else { return }
        focused = false
        let progress = navigation.isNavigating ? (navigation.routeProgress ?? 0) : 0
        along.search(kind, on: route, from: progress, fixture: navigation.searchesFixture)
        withAnimation(SheetPhysics.settle) { detent = .medium }
    }

    private var destinationTitle: String { navigation.destination?.title ?? "your destination" }

    private func pick(_ place: NavigationPlace) {
        focused = false
        picked = place
    }

    private func add(_ place: NavigationPlace, after: Bool) {
        picked = nil
        choose(place, after)
        dismiss()
    }
}

/// The places of one kind found along the route, least time added first. A place picked on the map comes first.
private struct AlongRouteResults: View {
    let kind: NearbyKind
    let along: AlongRouteSearch
    let add: (AlongRouteSearch.Result) -> Void
    let back: () -> Void

    private var ordered: [AlongRouteSearch.Result] {
        let list = along.ordered
        guard let focused = along.focused, let first = list.first(where: { $0.id == focused }) else {
            return list
        }
        return [first] + list.filter { $0.id != focused }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Button(action: back) {
                    Image(systemName: "chevron.left")
                        .font(.body.weight(.semibold))
                        .frame(width: 36, height: 36)
                        .background(Color(uiColor: .tertiarySystemFill), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Back")
                .accessibilityIdentifier("navigation.alongBack")
                VStack(alignment: .leading, spacing: 1) {
                    Text(kind.title)
                        .font(.title3.weight(.bold))
                    Text(along.isSearching ? "Searching along route" : "\(along.results.count) along route")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .contentTransition(.numericText())
                }
                Spacer(minLength: 0)
                if along.hasPrices { sortPill }
            }
            if along.isSearching && along.results.isEmpty {
                ProgressView()
                    .frame(maxWidth: .infinity, minHeight: 80)
            } else if along.results.isEmpty {
                Text("Nothing found along this route")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 80)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(ordered) { result in
                            row(result, highlighted: result.id == along.focused)
                            if result.id != ordered.last?.id { Divider().padding(.leading, 58) }
                        }
                    }
                    .background(Color(uiColor: .secondarySystemGroupedBackground),
                                in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                }
            }
        }
        .animation(SheetPhysics.settle, value: along.results.count)
    }

    /// Gas by price or by the time it adds: one pill that flips between the two.
    private var sortPill: some View {
        Button {
            withAnimation(SheetPhysics.settle) { along.cheapestFirst.toggle() }
        } label: {
            Label(along.cheapestFirst ? "Cheapest" : "Fastest",
                  systemImage: along.cheapestFirst ? "dollarsign" : "clock")
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 12)
                .frame(height: 34)
                .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(along.cheapestFirst ? "Sorted by price" : "Sorted by time added")
        .accessibilityIdentifier("navigation.alongSort")
    }

    /// The price as a figure on the right, green for the cheapest on the route.
    @ViewBuilder private func priceTag(_ result: AlongRouteSearch.Result) -> some View {
        if let price = result.price {
            let cheapest = along.cheapest.map { abs($0 - price.dollars) < 0.005 } ?? false
            Text(price.text)
                .font(.system(.headline, design: .rounded).weight(.bold))
                .monospacedDigit()
                .foregroundStyle(cheapest ? Color.green : Color.primary)
                .accessibilityLabel("\(price.text) a gallon\(cheapest ? ", cheapest" : "")")
        }
    }

    private func row(_ result: AlongRouteSearch.Result, highlighted: Bool) -> some View {
        let town = result.place.mapItem.placemark.locality
        let detail = [result.addedText, "\(NavigationFormat.distance(result.ahead)) ahead", town].compactMap { $0 }
        return HStack(spacing: 12) {
            Image(systemName: result.look.symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 34, height: 34)
                .background(result.look.tint.gradient, in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(result.place.title)
                    .font(.body.weight(.semibold))
                    .lineLimit(1)
                Text(detail.joined(separator: " · "))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .monospacedDigit()
            }
            Spacer(minLength: 0)
            priceTag(result)
            Button { add(result) } label: {
                VStack(spacing: 1) {
                    Image(systemName: "plus")
                        .font(.system(size: 15, weight: .bold))
                    Text("Add")
                        .font(.caption2.weight(.semibold))
                }
                .foregroundStyle(Color.accentColor)
                .frame(width: 50, height: 46)
                .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Add \(result.place.title)")
            .accessibilityIdentifier("navigation.alongAdd.\(result.place.title)")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(highlighted ? Color.accentColor.opacity(0.1) : Color.clear)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("navigation.alongResult.\(result.place.title)")
    }
}
