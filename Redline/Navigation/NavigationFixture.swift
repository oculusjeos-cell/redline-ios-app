import CoreLocation
import Foundation
import MapKit

/// Synthetic places and routes for tests. Public landmark coordinates only; no recorded trip data.
enum NavigationFixture {
    static var position: NavigationPosition {
        .init(coordinate: .init(latitude: 41.8873, longitude: -87.6244), speedMPS: 8.5,
              heading: 180, horizontalAccuracy: 4, timestamp: Date())
    }

    /// Where the routes end: the drivable point on the street beside the park.
    static var arrival: CLLocationCoordinate2D { .init(latitude: 41.8826, longitude: -87.6226) }

    /// The selected place sits inside the park, away from the street where the routes end.
    static var place: NavigationPlace {
        let item = MKMapItem(placemark: MKPlacemark(coordinate: .init(latitude: 41.8829, longitude: -87.6236),
                                                    addressDictionary: ["City": "Chicago", "State": "IL"]))
        item.name = "Millennium Park"
        return NavigationPlace(item)
    }

    /// A place to add as a stop on the way to the park, north west of it.
    static var stop: NavigationPlace {
        let item = MKMapItem(placemark: MKPlacemark(coordinate: .init(latitude: 41.8862, longitude: -87.6262),
                                                    addressDictionary: ["City": "Chicago", "State": "IL"]))
        item.name = "Test Coffee"
        return NavigationPlace(item)
    }

    /// A mapped road with lanes under the start of a fixture route: four lanes, the right two for a right turn.
    static func laneRoads(for route: DrivingRoute) -> [PostedRoadData.Road] {
        let points = NavigationLine.coordinates(of: route.polyline)
        guard points.count >= 2 else { return [] }
        let first = Array(points.prefix(2))
        return [PostedRoadData.Road(id: -100, tags: ["highway": "primary", "oneway": "yes", "lanes": "4",
                                                      "turn:lanes": "left|through|through;right|right"],
                                    geometry: NavigationLine(first), nodeIDs: [-101, -102], points: first)]
    }

    /// The place card's details without the network: a named park with a phone and a website.
    static func details(name: String?, latitude: Double, longitude: Double) -> NavigationPlace {
        let item = MKMapItem(placemark: MKPlacemark(coordinate: .init(latitude: latitude, longitude: longitude),
                                                    addressDictionary: ["City": "Chicago", "State": "IL"]))
        item.name = PlaceName.clean(name) ?? "Millennium Park"
        item.pointOfInterestCategory = .park
        item.phoneNumber = "+1 312 555 0100"
        item.url = URL(string: "https://example.com/millennium-park")
        return NavigationPlace(item)
    }

    static var routes: [DrivingRoute] {
        let start = position.coordinate
        let end = arrival
        let michigan = [start, .init(latitude: 41.8848, longitude: -87.6244), .init(latitude: 41.88255, longitude: -87.6244), end]
        let columbus = [start, .init(latitude: 41.8873, longitude: -87.6203),
                        .init(latitude: 41.8826, longitude: -87.6203), end]
        let michiganSteps: [(String, String?, Int)] = [("", nil, 0), ("Turn left toward Millennium Park", nil, 0),
                                                         ("Arrive at Millennium Park", nil, 2)]
        let columbusSteps: [(String, String?, Int)] = [("", nil, 0), ("Turn right toward Millennium Park", nil, 0),
                                                         ("Turn right onto Monroe Street", nil, 1), ("Arrive at Millennium Park", nil, 2)]
        return [make(michigan, name: "Michigan Avenue", duration: 228, steps: michiganSteps, hasHighways: true, hasTolls: true),
                make(columbus, name: "Columbus Drive", duration: 303, steps: columbusSteps)]
    }

    /// Builds a route shaped like a MapKit response: an empty zero length start step, then one step per
    /// road, each running from its first vertex up to the maneuver its instruction names.
    static func make(_ coords: [CLLocationCoordinate2D], name: String, duration: TimeInterval,
                     steps: [(String, String?, Int)], hasHighways: Bool = false, hasTolls: Bool = false,
                     anchor: DrivingRoute.StepAnchor? = nil) -> DrivingRoute {
        let distances = zip(coords, coords.dropFirst()).map { NavigationLine.distance($0.0, $0.1) }
        // Each step starts at the given vertex and runs to the next step's vertex, or the end.
        var shaped: [(String, String?, CLLocationCoordinate2D?, Double)] = []
        for (index, step) in steps.enumerated() {
            let from = step.2
            let to = index + 1 < steps.count ? steps[index + 1].2 : coords.count - 1
            let length = index == 0 && step.0.isEmpty ? 0 : distances[min(from, to)..<max(from, to)].reduce(0, +)
            shaped.append((step.0, step.1, coords[from], length))
        }
        return DrivingRoute(polyline: MKPolyline(coordinates: coords, count: coords.count),
                            distance: distances.reduce(0, +), expectedTravelTime: duration, name: name,
                            steps: shaped, notices: ["Use caution near the park entrance."],
                            hasHighways: hasHighways, hasTolls: hasTolls, anchor: anchor)
    }

    // MARK: Moving guidance fixture

    /// A point a given distance north and east of another, in meters.
    static func offset(_ origin: CLLocationCoordinate2D, north: Double, east: Double) -> CLLocationCoordinate2D {
        .init(latitude: origin.latitude + north / 111_195,
              longitude: origin.longitude + east / (111_195 * cos(origin.latitude * .pi / 180)))
    }

    /// From a simulated fix: 320 m north, a right turn, 260 m east to the drivable arrival point.
    static func guidanceRoute(from origin: CLLocationCoordinate2D) -> DrivingRoute {
        if ProcessInfo.processInfo.arguments.contains("-RedlineHighwayFixture") { return highwayRoute(from: origin) }
        let corner = offset(origin, north: 320, east: 0)
        let end = offset(origin, north: 320, east: 260)
        return make([origin, corner, end], name: "Test Street", duration: 75,
                    steps: [("", nil, 0), ("Turn right onto Test Street", nil, 0), ("Arrive at Test Place", nil, 1)])
    }

    /// The same trip told with highway wording, for screenshots of route shields and exit tabs. Ends at the
    /// same arrival point as `guidanceRoute`.
    static func highwayRoute(from origin: CLLocationCoordinate2D) -> DrivingRoute {
        let points = [origin, offset(origin, north: 300, east: 0), offset(origin, north: 320, east: 40),
                      offset(origin, north: 320, east: 150), offset(origin, north: 320, east: 260)]
        return make(points, name: "Test Highway", duration: 75,
                    steps: [("", nil, 0), ("Take exit 56 toward FL-85/Niceville", nil, 0),
                            ("Merge onto I-10 E toward Tallahassee", nil, 1),
                            ("Continue onto CR-189 / Log Lake Rd", nil, 2), ("Arrive at Test Place", nil, 3)])
    }

    /// The selected place for the moving fixture, 45 m north of the arrival point, set back from the street.
    static func guidancePlace(from origin: CLLocationCoordinate2D) -> NavigationPlace {
        let item = MKMapItem(placemark: MKPlacemark(coordinate: offset(origin, north: 365, east: 260)))
        item.name = "Test Place"
        return NavigationPlace(item)
    }

    /// Synthetic mapped controls for the static preview, provider independent. Negative ids never meet an
    /// OpenStreetMap node id. A signal on the Michigan Avenue leg for southbound cars, and a stop sign at the
    /// Columbus Drive corner.
    static var roadControls: [NavigationRoadControl] {
        [NavigationRoadControl(id: -1, kind: .trafficSignal, coordinate: .init(latitude: 41.8848, longitude: -87.6244),
                               applicableHeadings: [180], directionKnown: true, roadIDs: [-1]),
         NavigationRoadControl(id: -2, kind: .stop, coordinate: .init(latitude: 41.8873, longitude: -87.6203),
                               applicableHeadings: [90, 180], directionKnown: true, roadIDs: [-2])]
    }

    /// Synthetic controls for the browsing map off a route: two signals on the cross streets either side of
    /// the fix, where only the browse lookup shows them.
    static var browseControls: [NavigationRoadControl] {
        let here = position.coordinate
        return [NavigationRoadControl(id: -21, kind: .trafficSignal, coordinate: offset(here, north: 0, east: 140),
                                      applicableHeadings: [90, 270], directionKnown: true, roadIDs: [-21]),
                NavigationRoadControl(id: -22, kind: .trafficSignal, coordinate: offset(here, north: 0, east: -140),
                                      applicableHeadings: [90, 270], directionKnown: true, roadIDs: [-22])]
    }

    /// Synthetic mapped controls on the moving route: a signal 160 m up the first street and a stop sign at
    /// the corner, both for northbound cars, plus a stop sign for the opposite direction that must stay hidden.
    static func guidanceControls(from origin: CLLocationCoordinate2D) -> [NavigationRoadControl] {
        [NavigationRoadControl(id: -11, kind: .trafficSignal, coordinate: offset(origin, north: 160, east: 0),
                               applicableHeadings: [0], directionKnown: true, roadIDs: [-11]),
         NavigationRoadControl(id: -12, kind: .stop, coordinate: offset(origin, north: 318, east: 0),
                               applicableHeadings: [0], directionKnown: true, roadIDs: [-11]),
         NavigationRoadControl(id: -13, kind: .stop, coordinate: offset(origin, north: 240, east: 0),
                               applicableHeadings: [180], directionKnown: true, roadIDs: [-11])]
    }

    /// A reroute for the moving fixture: straight to the arrival point.
    /// The static preview through added stops: straight legs from the fix to each stop and on to the place.
    static func stopRoute(from origin: CLLocationCoordinate2D, through stops: [NavigationPlace],
                          to place: NavigationPlace) -> DrivingRoute? {
        let points = [origin] + stops.map(\.mapItem.placemark.coordinate) + [place.mapItem.placemark.coordinate]
        let legs = (0..<(points.count - 1)).map { index in
            let meters = NavigationLine.distance(points[index], points[index + 1])
            return DrivingRoute.Leg(coordinates: [points[index], points[index + 1]], distance: meters,
                                    expectedTravelTime: max(10, meters / 12), name: "Test Street",
                                    steps: [("", nil, points[index], 0), ("Arrive at \(place.title)", nil, points[index + 1], meters)])
        }
        return DrivingRoute.joined(legs, stopTitles: stops.map(\.title))
    }

    static func directRoute(from origin: CLLocationCoordinate2D, to end: CLLocationCoordinate2D) -> DrivingRoute {
        make([origin, end], name: "Test Street", duration: max(10, NavigationLine.distance(origin, end) / 12),
             steps: [("", nil, 0), ("Arrive at Test Place", nil, 0)])
    }
}
