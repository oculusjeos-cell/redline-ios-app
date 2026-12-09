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
    /// Apple's own item for the place, when it is a point of interest: it opens Apple's full place card with
    /// hours, photos and ratings, which MapKit shows but does not hand to apps.
    var mapItem: MKMapItem?

    init(name: String, named: Bool, category: String? = nil, address: String = "", phone: String? = nil, website: URL? = nil,
         mapItem: MKMapItem? = nil) {
        self.name = name; self.named = named; self.category = category
        self.address = address; self.phone = phone; self.website = website; self.mapItem = mapItem
    }

    /// A business or landmark Apple knows, whose full card is worth opening.
    var hasAppleDetails: Bool {
        guard named, let mapItem else { return false }
        return mapItem.pointOfInterestCategory != nil || mapItem.phoneNumber != nil || mapItem.url != nil
    }

    init(_ place: NavigationPlace) {
        let street = SavedPlace.address(of: place)
        let given = place.mapItem.name
        self.init(name: PlaceName.display(name: given, address: street, fallback: "Destination"),
                  named: EndpointName.clean(given, address: street) != nil,
                  category: place.categoryName,
                  address: street.isEmpty ? place.subtitle : street,
                  phone: PlaceName.clean(place.mapItem.phoneNumber),
                  website: place.mapItem.url,
                  mapItem: place.mapItem)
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

    /// How the website row reads: the site's name for the big social sites, else its domain.
    var webTitle: String? {
        guard let host = webHost?.lowercased() else { return nil }
        let known = ["facebook.com": "Facebook page", "instagram.com": "Instagram", "x.com": "X profile",
                     "twitter.com": "X profile", "tiktok.com": "TikTok", "yelp.com": "Yelp page", "linktr.ee": "Linktree"]
        if let name = known.first(where: { host == $0.key || host.hasSuffix("." + $0.key) })?.value { return name }
        return webHost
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
        merged.mapItem = mapItem?.pointOfInterestCategory != nil ? mapItem : (other.mapItem ?? mapItem)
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
    /// False in the Map drawer, whose own header carries the name and the kind.
    var showsTitle = true
    /// The drive time of the route on the map, shown on Directions.
    var eta: String?
    /// True while that route is still being found.
    var routing = false
    @Environment(\.cockpit) private var palette
    @Environment(\.openURL) private var openURL
    @State private var appleCard: MKMapItem?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if showsTitle { title }
            PlaceActions(content: content, ids: ids, directionsDisabled: directionsDisabled,
                         directions: directions, saved: saved, save: save, eta: eta, routing: routing)
            if let note {
                Text(note)
                    .font(.footnote)
                    .foregroundStyle(palette.inkSoft)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if content.hasAppleDetails { appleDetailsRow }
            facts
            if let coordinate, let showTrips {
                PlaceTripsRow(coordinate: coordinate, id: ids.trips, show: showTrips)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .mapItemDetailSheet(item: $appleCard, displaysMap: false)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(ids.card)
    }

    private var title: some View {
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
    }

    /// Apple's full card for the place: open hours, photos, ratings and what it offers.
    private var appleDetailsRow: some View {
        Button { appleCard = content.mapItem } label: {
            HStack(spacing: 12) {
                Image(systemName: "clock.fill")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(palette.signal)
                    .frame(width: 30, height: 30)
                    .background(palette.signal.opacity(0.14), in: Circle())
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Hours, photos and reviews")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(palette.ink)
                    Text("From Apple Maps")
                        .font(.caption)
                        .foregroundStyle(palette.inkSoft)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(palette.inkFaint)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 13)
            .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
            .background(palette.well, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens Apple's place card with open hours, photos and ratings.")
        .accessibilityIdentifier("place.appleDetails")
    }

    private struct Fact {
        let title: String
        let value: String
        let id: String
        var url: URL? = nil
        var symbol: String? = nil
    }

    private var factRows: [Fact] {
        var rows: [Fact] = []
        // An address that only repeats the name above it is not shown twice.
        if !content.address.isEmpty, content.address.localizedCaseInsensitiveCompare(content.name) != .orderedSame {
            rows.append(Fact(title: "Address", value: content.address, id: ids.address))
        }
        if let url = content.dialURL, let phone = content.phone {
            rows.append(Fact(title: "Phone", value: phone, id: ids.call + ".number", url: url, symbol: "phone"))
        }
        if let title = content.webTitle, let url = content.webURL {
            rows.append(Fact(title: "Website", value: title, id: ids.website + ".host", url: url, symbol: "arrow.up.right"))
        }
        return rows
    }

    /// Address, phone and website as plain lines. The keys above act on them.
    @ViewBuilder private var facts: some View {
        let rows = factRows
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                    if index > 0 { Rectangle().fill(palette.hairline).frame(height: 1) }
                    HStack(alignment: .center, spacing: 10) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(row.title)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(palette.inkSoft)
                            Text(verbatim: row.value)
                                .font(.subheadline)
                                .foregroundStyle(row.url == nil ? palette.ink : palette.signal)
                                .fixedSize(horizontal: false, vertical: true)
                                .textSelection(.enabled)
                                .accessibilityIdentifier(row.id)
                        }
                        Spacer(minLength: 0)
                        if let symbol = row.symbol {
                            Image(systemName: symbol)
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(palette.inkSoft)
                                .accessibilityHidden(true)
                        }
                    }
                    .padding(.vertical, 11)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture { if let url = row.url { openURL(url) } }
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
    /// The drive time of the route on the map. Directions then reads "12 min", as the key does in Apple Maps.
    var eta: String?
    /// True while that route is still being found.
    var routing = false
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
                PlaceActionLabel(title: eta ?? "Directions",
                                 symbol: eta == nil ? "arrow.triangle.turn.up.right.diamond.fill" : "car.fill",
                                 busy: routing && eta == nil)
            }
            .buttonStyle(PlaceActionStyle(primary: true))
            .disabled(directionsDisabled)
            // Always Directions to VoiceOver and to tests. The drive time is its value.
            .accessibilityLabel("Directions")
            .accessibilityValue(eta.map { "\($0) drive" } ?? (routing ? "Finding the route" : ""))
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
    /// A spinner stands in for the glyph while the key's figure is still being worked out.
    var busy = false
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.cockpit) private var palette

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(HStackLayout(spacing: 10))
            : AnyLayout(VStackLayout(spacing: 4))
        layout {
            if busy {
                ProgressView()
                    .controlSize(.small)
                    .tint(palette.onSignal)
                    .accessibilityHidden(true)
            } else {
                Image(systemName: symbol)
                    .font(.body.weight(.semibold))
                    .accessibilityHidden(true)
            }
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
