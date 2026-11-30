import CoreLocation
import MapKit
import Observation
import SwiftUI

/// What a place card shows. Built from a search result, a saved place, a pin or a place in Trips.
struct PlaceCardContent: Equatable {
    var name: String
    /// False when the name is only the street address: a house, or a spot Apple has no name for.
    var named: Bool
    var category: String?
    var address: String
    var phone: String?
    var website: URL?

    init(name: String, named: Bool, category: String? = nil, address: String = "", phone: String? = nil, website: URL? = nil) {
        self.name = name; self.named = named; self.category = category
        self.address = address; self.phone = phone; self.website = website
    }

    init(_ place: NavigationPlace) {
        let street = SavedPlace.address(of: place)
        let given = place.mapItem.name
        self.init(name: PlaceName.display(name: given, address: street, fallback: "Destination"),
                  named: EndpointName.clean(given, address: street) != nil,
                  category: place.categoryName,
                  address: street.isEmpty ? place.subtitle : street,
                  phone: PlaceName.clean(place.mapItem.phoneNumber),
                  website: place.mapItem.url)
    }

    /// The number to dial: digits and a plus sign only, so nothing else can ride in a tel: link.
    var dialURL: URL? {
        let digits = phone?.filter { "+0123456789".contains($0) } ?? ""
        return digits.isEmpty ? nil : URL(string: "tel:" + digits)
    }

    /// The place's own website. Only http and https open; any other scheme is not shown.
    var webURL: URL? {
        guard let website, ["https", "http"].contains(website.scheme?.lowercased() ?? ""), website.host() != nil else { return nil }
        return website
    }

    /// "example.com" for the website row.
    var webHost: String? {
        guard let host = webURL?.host() else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// Adds what Apple knows about the point of interest here. A place with a name takes the category, phone and
    /// website only from the point of interest of the same name, so "Home" never shows a neighbour's phone number.
    func adding(_ details: NavigationPlace?) -> PlaceCardContent {
        guard let details else { return self }
        let other = PlaceCardContent(details)
        guard other.name.localizedCaseInsensitiveCompare(name) == .orderedSame else { return self }
        var merged = self
        merged.category = category ?? other.category
        merged.phone = phone ?? other.phone
        merged.website = website ?? other.website
        if merged.address.isEmpty { merged.address = other.address }
        return merged
    }
}

/// The identifiers a card gives its parts. The pin sheet keeps the identifiers it had before the card.
struct PlaceCardIDs {
    var card = "place.card"
    var name = "place.name"
    var category = "place.category"
    var address = "place.address"
    var directions = "place.directions"
    var call = "place.call"
    var website = "place.website"
    var save = "place.save"
    var trips = "place.trips"
}

/// Hands a place from one tab to another: Directions from Trips to the Map, and a place's trips from the Map to Trips.
@MainActor @Observable
final class PlaceRouter {
    private(set) var destination: NavigationPlace?
    private(set) var trips: TripPlaceRoute?

    func directions(to place: NavigationPlace) { destination = place }
    func showTrips(_ route: TripPlaceRoute) { trips = route }

    func takeDestination() -> NavigationPlace? {
        defer { destination = nil }
        return destination
    }

    func takeTrips() -> TripPlaceRoute? {
        defer { trips = nil }
        return trips
    }
}

/// A place the way Apple Maps shows one: its name and category, Directions first among the keys, then its
/// address, phone and website, and the trips that ended there.
struct PlaceCard: View {
    let content: PlaceCardContent
    var ids = PlaceCardIDs()
    /// Shown under the name when Apple gives the place no category: "Dropped pin", "Saved place".
    var caption: String?
    var directionsDisabled = false
    /// Why Directions is off, under the keys.
    var note: String?
    var directions: (() -> Void)?
    var saved = false
    var save: (() -> Void)?
    /// Where the place is, to count the trips that ended there. No count without it.
    var coordinate: CLLocationCoordinate2D?
    var showTrips: ((TripPlaceRoute) -> Void)?
    @Environment(\.cockpit) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(content.name)
                    .font(.title2.weight(.bold))
                    .foregroundStyle(palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier(ids.name)
                if let kind = content.category ?? caption, kind != content.name {
                    Text(kind)
                        .font(.subheadline)
                        .foregroundStyle(palette.inkSoft)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier(ids.category)
                }
            }
            PlaceActions(content: content, ids: ids, directionsDisabled: directionsDisabled,
                         directions: directions, saved: saved, save: save)
            if let note {
                Text(note)
                    .font(.footnote)
                    .foregroundStyle(palette.inkSoft)
                    .fixedSize(horizontal: false, vertical: true)
            }
            facts
            if let coordinate, let showTrips {
                PlaceTripsRow(coordinate: coordinate, id: ids.trips, show: showTrips)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(ids.card)
    }

    private struct Fact {
        let title: String
        let value: String
        let id: String
    }

    private var factRows: [Fact] {
        var rows: [Fact] = []
        // An address that only repeats the name above it is not shown twice.
        if !content.address.isEmpty, content.address.localizedCaseInsensitiveCompare(content.name) != .orderedSame {
            rows.append(Fact(title: "Address", value: content.address, id: ids.address))
        }
        if content.dialURL != nil, let phone = content.phone {
            rows.append(Fact(title: "Phone", value: phone, id: ids.call + ".number"))
        }
        if let host = content.webHost { rows.append(Fact(title: "Website", value: host, id: ids.website + ".host")) }
        return rows
    }

    /// Address, phone and website as plain lines. The keys above act on them.
    @ViewBuilder private var facts: some View {
        let rows = factRows
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                    if index > 0 { Rectangle().fill(palette.hairline).frame(height: 1) }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(row.title)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(palette.inkSoft)
                        Text(verbatim: row.value)
                            .font(.subheadline)
                            .foregroundStyle(palette.ink)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                            .accessibilityIdentifier(row.id)
                    }
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.horizontal, 13)
            .background(palette.well, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }
}

/// The keys of a place. Directions leads in the accent and the rest are quiet tiles: one row while it fits,
/// Directions on its own line when it does not, and one key per line at very large text.
struct PlaceActions: View {
    let content: PlaceCardContent
    var ids = PlaceCardIDs()
    var directionsDisabled = false
    var directions: (() -> Void)?
    var saved = false
    var save: (() -> Void)?
    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var typeSize

    /// False when the place has no key to show, so the caller can leave the row out.
    var hasKeys: Bool { directions != nil || content.dialURL != nil || content.webURL != nil || save != nil }

    var body: some View {
        if typeSize.isAccessibilitySize {
            VStack(spacing: 8) { lead; others }
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 8) { lead; others }
                VStack(spacing: 8) {
                    lead
                    HStack(alignment: .top, spacing: 8) { others }
                }
                VStack(spacing: 8) { lead; others }
            }
        }
    }

    @ViewBuilder private var lead: some View {
        if let directions {
            Button(action: directions) {
                PlaceActionLabel(title: "Directions", symbol: "arrow.triangle.turn.up.right.diamond.fill")
            }
            .buttonStyle(PlaceActionStyle(primary: true))
            .disabled(directionsDisabled)
            .accessibilityIdentifier(ids.directions)
        }
    }

    @ViewBuilder private var others: some View {
        if let url = content.dialURL {
            Button { openURL(url) } label: { PlaceActionLabel(title: "Call", symbol: "phone.fill") }
                .buttonStyle(PlaceActionStyle(primary: false))
                .accessibilityValue(content.phone ?? "")
                .accessibilityIdentifier(ids.call)
        }
        if let url = content.webURL {
            Button { openURL(url) } label: { PlaceActionLabel(title: "Website", symbol: "safari") }
                .buttonStyle(PlaceActionStyle(primary: false))
                .accessibilityValue(content.webHost ?? "")
                .accessibilityHint("Opens in your browser.")
                .accessibilityIdentifier(ids.website)
        }
        if let save {
            Button(action: save) {
                PlaceActionLabel(title: saved ? "Saved" : "Save", symbol: saved ? "star.fill" : "star")
            }
            .buttonStyle(PlaceActionStyle(primary: false))
            .accessibilityHint(saved ? "Edits this saved place." : "Names and saves this place.")
            .accessibilityIdentifier(ids.save)
        }
    }
}

/// A glyph over its word, or beside it at very large text.
private struct PlaceActionLabel: View {
    let title: String
    let symbol: String
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(HStackLayout(spacing: 10))
            : AnyLayout(VStackLayout(spacing: 4))
        layout {
            Image(systemName: symbol)
                .font(.body.weight(.semibold))
                .accessibilityHidden(true)
            Text(title)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
    }
}

private struct PlaceActionStyle: ButtonStyle {
    let primary: Bool

    func makeBody(configuration: Configuration) -> some View {
        PlaceActionBody(primary: primary, configuration: configuration)
    }
}

private struct PlaceActionBody: View {
    let primary: Bool
    let configuration: ButtonStyleConfiguration
    @Environment(\.cockpit) private var palette
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 15, style: .continuous)
        configuration.label
            .font(.footnote.weight(.semibold))
            .foregroundStyle(primary ? palette.onSignal : palette.ink)
            .padding(.horizontal, 6)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 56)
            .background { shape.fill(primary ? palette.signalFill : palette.well) }
            .overlay {
                if !primary { shape.strokeBorder(palette.hairline, lineWidth: 1).allowsHitTesting(false) }
            }
            .opacity(isEnabled ? (configuration.isPressed ? 0.78 : 1) : 0.45)
            .contentShape(shape)
    }
}

/// "3 trips here" for the place at a coordinate, with the way into those trips. Shows nothing when no trip
/// ended there.
struct PlaceTripsRow: View {
    let coordinate: CLLocationCoordinate2D
    var id = "place.trips"
    let show: (TripPlaceRoute) -> Void
    @Environment(TripStore.self) private var store
    @Environment(\.cockpit) private var palette
    @State private var index = TripPlaceIndex()

    var body: some View {
        let group = TripPlaceGroup.group(near: coordinate.latitude, longitude: coordinate.longitude,
                                         in: index.groups(store.trips))
        // A stack, not a group: it stays in the tree while empty, so the trips are still read.
        VStack(spacing: 0) {
            if let group {
                Button { show(TripPlaceRoute(id: group.id, filter: .all)) } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "list.bullet.rectangle")
                            .foregroundStyle(palette.inkSoft)
                            .accessibilityHidden(true)
                        Text(group.count == 1 ? "1 trip here" : "\(group.count) trips here")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(palette.ink)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(palette.inkSoft)
                            .accessibilityHidden(true)
                    }
                    .padding(.horizontal, 13)
                    .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                    .background(palette.well, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Shows these trips in the Trips tab.")
                .accessibilityIdentifier(id)
            }
        }
        .task(id: store.trips.count) { await index.refresh(from: store) }
    }
}

/// The card for a place picked on the Map tab, as a sheet. Directions hands the place back to the map, which
/// lays the routes and shows Start.
struct PlaceCardSheet: View {
    let place: NavigationPlace
    /// False when the card opens from a route that is already on screen.
    let offersDirections: Bool
    let activeGuidance: Bool
    /// True when the place is one of the driver's saved places.
    let saved: Bool
    /// False for Home, Work and Family: no point of interest goes by those names, so Apple is not asked.
    let looksUp: Bool
    let directions: () -> Void
    let save: () -> Void
    let showTrips: ((TripPlaceRoute) -> Void)?
    @Environment(DriveNavigation.self) private var navigation
    @State private var details: NavigationPlace?

    private var content: PlaceCardContent { PlaceCardContent(place).adding(details) }

    var body: some View {
        NavigationSheet(title: "") {
            ScrollView {
                PlaceCard(content: content, caption: saved ? "Saved place" : nil,
                          directionsDisabled: activeGuidance,
                          note: offersDirections && activeGuidance
                              ? "End the current guidance before starting directions to another place." : nil,
                          directions: offersDirections ? directions : nil, saved: saved, save: save,
                          coordinate: place.mapItem.placemark.coordinate, showTrips: showTrips)
                    .padding(.horizontal, 16)
                    .padding(.top, 4)
                    .padding(.bottom, 16)
            }
        }
        .presentationDetents([.medium, .large])
        .task(id: place.id) {
            // A search result already carries what Apple knows. A saved or recent place is looked up by its name.
            let known = PlaceCardContent(place)
            guard looksUp, known.named, known.dialURL == nil, known.webURL == nil else { return }
            let point = place.mapItem.placemark.coordinate
            let found = await navigation.placeDetails(name: place.mapItem.name, address: known.address,
                                                      latitude: point.latitude, longitude: point.longitude)
            if !Task.isCancelled { details = found }
        }
    }
}
