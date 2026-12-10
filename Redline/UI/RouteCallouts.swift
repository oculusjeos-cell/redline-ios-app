import MapKit
import SwiftUI
import UIKit

/// The time bubble on each route line while routes are chosen, as Apple Maps shows them: the drive time and,
/// under it, Your route or Fastest. The chosen route's bubble is filled blue, the others dark. A toll route
/// carries a green $ disc. A tap on a bubble picks that route.
struct RouteCallout: Identifiable, Equatable {
    /// The route's own id.
    let id: UUID
    let coordinate: CLLocationCoordinate2D
    let time: String
    let note: String?
    let tolls: Bool
    let usual: Bool
    let selected: Bool

    static func == (lhs: RouteCallout, rhs: RouteCallout) -> Bool {
        lhs.id == rhs.id && lhs.time == rhs.time && lhs.note == rhs.note && lhs.tolls == rhs.tolls
            && lhs.usual == rhs.usual && lhs.selected == rhs.selected
            && lhs.coordinate.latitude == rhs.coordinate.latitude && lhs.coordinate.longitude == rhs.coordinate.longitude
    }

    /// One bubble per route. Each sits where its line runs furthest from the others, so bubbles of routes
    /// that share most of the road still point at the part that differs.
    static func make(for routes: [DrivingRoute], selected: UUID?) -> [RouteCallout] {
        guard !routes.isEmpty else { return [] }
        let fastest = routes.count > 1 ? routes.min { $0.expectedTravelTime < $1.expectedTravelTime }?.id : nil
        return routes.compactMap { route in
            guard let point = anchor(for: route, among: routes) else { return nil }
            let note: String? = route.isUsual ? "Your route" : (route.id == fastest ? "Fastest" : nil)
            return RouteCallout(id: route.id, coordinate: point, time: shortTime(route.expectedTravelTime),
                                note: note, tolls: route.hasTolls, usual: route.isUsual, selected: route.id == selected)
        }
    }

    /// "1 hr 8 min", "45 min".
    static func shortTime(_ seconds: TimeInterval) -> String {
        let minutes = max(1, Int((seconds / 60).rounded()))
        if minutes < 60 { return "\(minutes) min" }
        return minutes % 60 == 0 ? "\(minutes / 60) hr" : "\(minutes / 60) hr \(minutes % 60) min"
    }

    /// The point along the middle of the route that lies furthest from every other route.
    static func anchor(for route: DrivingRoute, among routes: [DrivingRoute]) -> CLLocationCoordinate2D? {
        let line = route.geometry
        guard line.length > 0 else { return nil }
        let others = routes.filter { $0.id != route.id }.map(\.geometry)
        guard !others.isEmpty else { return line.coordinate(at: line.length * 0.5) }
        var best: (CLLocationCoordinate2D, Double)?
        for step in 0...24 {
            let meters = line.length * (0.15 + 0.7 * Double(step) / 24)
            guard let point = line.coordinate(at: meters) else { continue }
            let gap = others.compactMap { $0.match(point)?.offsetFromLine }.min() ?? 0
            if best == nil || gap > best!.1 { best = (point, gap) }
        }
        return best?.0 ?? line.coordinate(at: line.length * 0.5)
    }
}

/// The bubble as SwiftUI, drawn once into an image for the map.
struct RouteCalloutBubble: View {
    let callout: RouteCallout

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 7) {
                if callout.tolls {
                    Text("$")
                        .font(.system(size: 13, weight: .heavy, design: .rounded))
                        .foregroundStyle(.white)
                        .frame(width: 20, height: 20)
                        .background(Color(red: 0.2, green: 0.7, blue: 0.35), in: Circle())
                } else if callout.usual {
                    Image(systemName: "person.crop.circle.badge.checkmark")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(callout.selected ? .white : Color(red: 0.4, green: 0.65, blue: 1))
                }
                VStack(alignment: .leading, spacing: 0) {
                    Text(callout.time)
                        .font(.system(size: 16, weight: .bold))
                        .monospacedDigit()
                    if let note = callout.note {
                        Text(note)
                            .font(.system(size: 14, weight: .semibold))
                            .opacity(callout.selected ? 0.9 : 0.75)
                    }
                }
            }
            .foregroundStyle(callout.selected ? Color.white : Color(red: 0.45, green: 0.7, blue: 1))
            .padding(.horizontal, 11)
            .padding(.vertical, 7)
            .background(callout.selected ? Color(red: 0.13, green: 0.47, blue: 1) : Color(white: 0.13, opacity: 0.94),
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.white.opacity(callout.selected ? 0.25 : 0.12), lineWidth: 1)
            }
            // The tail points down to the route at the bubble's leading corner.
            CalloutTail()
                .fill(callout.selected ? Color(red: 0.13, green: 0.47, blue: 1) : Color(white: 0.13, opacity: 0.94))
                .frame(width: 14, height: 9)
                .padding(.leading, 10)
                .offset(y: -1)
        }
        .shadow(color: .black.opacity(0.3), radius: 5, y: 2)
        .padding(6)
        .environment(\.colorScheme, .dark)
    }
}

private struct CalloutTail: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.minX + 1, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

final class RouteCalloutAnnotation: NSObject, MKAnnotation {
    let routeID: UUID
    @objc dynamic var coordinate: CLLocationCoordinate2D
    var callout: RouteCallout

    init(_ callout: RouteCallout) {
        routeID = callout.id
        coordinate = callout.coordinate.clampedForMap
        self.callout = callout
    }
}

final class RouteCalloutView: MKAnnotationView {
    override init(annotation: (any MKAnnotation)?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        canShowCallout = false
        displayPriority = .required
        collisionMode = .rectangle
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    @MainActor
    func show(_ callout: RouteCallout) {
        let renderer = ImageRenderer(content: RouteCalloutBubble(callout: callout))
        renderer.scale = UIScreen.main.scale
        image = renderer.uiImage
        let size = image?.size ?? .zero
        // The tail's tip is near the bottom left of the image: put that point on the route.
        centerOffset = CGPoint(x: size.width / 2 - 17, y: -size.height / 2 + 6)
        zPriority = MKAnnotationViewZPriority(rawValue: callout.selected ? 900 : 850)
        accessibilityLabel = [callout.time, callout.note, callout.tolls ? "Tolls" : nil].compactMap { $0 }.joined(separator: ", ")
        accessibilityValue = callout.selected ? "Selected" : nil
        accessibilityIdentifier = "navigation.routeCallout"
    }
}

/// Remembers the bubbles for one set of routes, so the map's frequent redraws do not measure the lines again.
@MainActor
final class RouteCalloutCache {
    private var key: [UUID] = []
    private var selected: UUID?
    private var usual: [Bool] = []
    private var made: [RouteCallout] = []

    func callouts(for routes: [DrivingRoute], selected: UUID?) -> [RouteCallout] {
        let ids = routes.map(\.id)
        let usual = routes.map(\.isUsual)
        if ids != key || selected != self.selected || usual != self.usual {
            key = ids
            self.selected = selected
            self.usual = usual
            made = RouteCallout.make(for: routes, selected: selected)
        }
        return made
    }
}
