import CoreLocation
import Foundation
import MapKit

/// The guidance engine. Kept under its earlier name for existing callers.
typealias GuidanceProgress = RouteProgressTracker

enum RouteMapAlignment {
    /// Where the map draws the car while a route is followed: on the route line at confirmed progress, when the
    /// fix confidently matches it. This needs no posted road data. An unambiguous independent road match that
    /// disagrees, as on a parallel frontage road, keeps the measured fix. Recorded GPS is never changed.
    static func position(_ fix: NavigationPosition, snapshot: RouteProgressTracker.Snapshot, on route: DrivingRoute,
                         independentlyMatchedRoad road: RoadMatch?, now: Date = .now) -> NavigationPosition? {
        guard snapshot.confident, (-1...14).contains(now.timeIntervalSince(fix.timestamp)),
              let coordinate = route.geometry.coordinate(at: snapshot.progress) else { return nil }
        if let road, road.id != nil,
           NavigationLine.distance(road.coordinate, coordinate) > max(10, fix.horizontalAccuracy) { return nil }
        // A fix only slightly behind confirmed progress is jitter; one well behind is not on this stretch.
        guard NavigationLine.distance(coordinate, fix.coordinate) <= max(15, min(25, fix.horizontalAccuracy * 1.8)) else { return nil }
        return NavigationPosition(coordinate: coordinate, speedMPS: fix.speedMPS,
                                  heading: route.geometry.heading(at: snapshot.progress) ?? fix.heading,
                                  horizontalAccuracy: fix.horizontalAccuracy, timestamp: fix.timestamp,
                                  routeProgress: snapshot.progress)
    }
}

struct LocalNavigationReport: Codable {
    let id: UUID
    let kind: NavigationAlert.Kind
    let latitude: Double
    let longitude: Double
    let heading: Double?
    let roadID: Int64?
    let created: Date
    let expires: Date

    init(kind: NavigationAlert.Kind, position: NavigationPosition, heading: Double?, roadID: Int64?, snap: CLLocationCoordinate2D?) {
        id = UUID()
        self.kind = kind
        latitude = (snap ?? position.coordinate).latitude
        longitude = (snap ?? position.coordinate).longitude
        self.heading = heading
        self.roadID = roadID
        created = Date()
        expires = created.addingTimeInterval(kind == .speedCheck ? 30 * 60 : 90 * 60)
    }

    var coordinate: CLLocationCoordinate2D { .init(latitude: latitude, longitude: longitude) }

    var alert: NavigationAlert {
        NavigationAlert(id: id, kind: kind, title: kind.title, detail: "Your temporary report", coordinate: coordinate, source: "On this iPhone")
    }
}

enum RelevantRoadAlert {
    static func route(_ coordinate: CLLocationCoordinate2D, direction: Double?, route: DrivingRoute,
                      progress: Double, limit: Double, maxOffset: Double = 19) -> Double? {
        let end = min(route.geometry.length, progress + limit)
        guard end > progress,
              let match = route.geometry.match(coordinate, meters: progress...end, heading: direction),
              match.offsetFromLine <= maxOffset, match.distanceAlong > progress + 4,
              direction.map({ NavigationLine.angle($0, match.heading) <= 45 }) ?? true else { return nil }
        return match.distanceAlong - progress
    }

    static func ahead(_ coordinate: CLLocationCoordinate2D, direction: Double?, from position: NavigationPosition,
                      limit: Double, maxCrossTrack: Double = 19) -> Double? {
        guard position.horizontalAccuracy <= 20, let travel = position.heading,
              direction.map({ NavigationLine.angle(travel, $0) <= 38 }) ?? true,
              let relative = NavigationLine.heading(from: position.coordinate, to: coordinate) else { return nil }
        let angularDistance = NavigationLine.angle(travel, relative)
        let distance = NavigationLine.distance(position.coordinate, coordinate)
        guard distance <= limit, angularDistance < 50,
              sin(angularDistance * .pi / 180) * distance <= maxCrossTrack else { return nil }
        return distance
    }
}
