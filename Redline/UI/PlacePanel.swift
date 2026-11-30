import CoreLocation
import MapKit
import SwiftUI

// A chosen place lives in the Map drawer itself: it takes the room of Search and Your places until it is
// closed. Nothing opens a second sheet over the drawer.

/// What the Map drawer shows for a chosen place.
enum PlaceStage: Equatable {
    /// The place's card. Directions carries the drive time, and the best route is already on the map.
    case info
    /// The routes to choose from, the route options and Start, with the card under them.
    case route
}

/// Route preferences every new destination starts from, set in Settings. Route options in the route panel
/// change them for the one route on screen.
enum RouteDefaults {
    static let highwaysKey = "navigation.default.avoidHighways"
    static let tollsKey = "navigation.default.avoidTolls"

    /// The first launch with the defaults in Settings takes over what the driver last chose on a route.
    /// A fixture launch never reads the driver's own preferences.
    static func seed(_ defaults: UserDefaults = .standard) {
        let arguments = ProcessInfo.processInfo.arguments
        guard !arguments.contains("-RedlineFixture"), !arguments.contains("-RedlineNavigationFixture") else { return }
        if defaults.object(forKey: highwaysKey) == nil {
            defaults.set(defaults.bool(forKey: "navigation.avoidHighways"), forKey: highwaysKey)
        }
        if defaults.object(forKey: tollsKey) == nil {
            defaults.set(defaults.bool(forKey: "navigation.avoidTolls"), forKey: tollsKey)
        }
    }
}

/// The top of a place in the drawer: its name and kind, the way back to its card from its routes, and the
/// key that closes it.
struct PlacePanelHeader: View {
    let name: String
    /// The category, or what the place is to the driver: "Saved place", "Dropped pin".
    var kind: String?
    var ids = PlaceCardIDs()
    /// Shown on the routes of a place whose card was open first.
    var back: (() -> Void)?
    var closeLabel = "Close"
    /// The close key's identifier. A place and a pin share one, so a test closes either the same way.
    var closeID = "navigation.clearRoute"
    let close: () -> Void
    @Environment(\.cockpit) private var palette

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            if let back {
                Button(action: back) { key("chevron.left") }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Place details")
                    .accessibilityHint("Shows the place's card again. The route stays on the map.")
                    .accessibilityIdentifier("place.back")
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .font(.title3.weight(.bold))
                    .foregroundStyle(palette.ink)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier(ids.name)
                if let kind, kind != name {
                    Text(kind)
                        .font(.subheadline)
                        .foregroundStyle(palette.inkSoft)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier(ids.category)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            Button(action: close) { key("xmark") }
                .buttonStyle(.plain)
                .accessibilityLabel(closeLabel)
                .accessibilityIdentifier(closeID)
        }
    }

    private func key(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.body.weight(.semibold))
            .foregroundStyle(palette.inkSoft)
            .frame(width: 44, height: 44)
            .background(palette.well, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
            .contentShape(Rectangle())
    }
}

/// A route error in the drawer, in words, where the routes would be.
struct PlaceRouteNotice: View {
    let text: String
    @Environment(\.cockpit) private var palette

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(palette.signal)
                .accessibilityHidden(true)
            Text(text)
                .foregroundStyle(palette.ink)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("navigation.routeError")
        }
        .font(.footnote.weight(.medium))
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A street-level picture of the place, where Apple has one. Tapping it opens Look Around. It takes no room
/// while it loads and none where there is no imagery.
struct PlaceLookAround: View {
    let coordinate: CLLocationCoordinate2D
    @State private var scene: MKLookAroundScene?
    @Environment(\.cockpit) private var palette

    /// Off in the simulator, and in fixture launches, which never reach Apple.
    static var isAvailable: Bool {
        #if targetEnvironment(simulator)
        return false
        #else
        return !ProcessInfo.processInfo.arguments.contains { $0.hasPrefix("-Redline") && $0.hasSuffix("Fixture") }
        #endif
    }

    private var key: String { "\(coordinate.latitude),\(coordinate.longitude)" }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let scene {
                Text("Look Around")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(palette.inkSoft)
                LookAroundPreview(initialScene: scene)
                    .frame(height: 150)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .accessibilityLabel("Look Around")
                    .accessibilityHint("Opens Apple's street-level view of this place.")
                    .accessibilityIdentifier("place.lookAround")
            }
        }
        .task(id: key) { await load() }
    }

    private func load() async {
        scene = nil
        guard Self.isAvailable, CLLocationCoordinate2DIsValid(coordinate) else { return }
        let request = MKLookAroundSceneRequest(coordinate: coordinate)
        let found: MKLookAroundScene? = await withCheckedContinuation { continuation in
            request.getSceneWithCompletionHandler { scene, _ in continuation.resume(returning: scene) }
        }
        if !Task.isCancelled { scene = found }
    }
}
