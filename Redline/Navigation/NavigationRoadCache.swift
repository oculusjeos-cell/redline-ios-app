import CoreLocation
import Foundation

/// Independent lifetimes prevent a transient inventory failure from evicting OSM roads and cameras.
struct NavigationRoadCache {
    struct Tile {
        let center: CLLocationCoordinate2D
        let data: PostedRoadData
        let expires: Date
    }

    private var mapped: [Tile] = []
    private var references: [Tile] = []

    func base(near coordinate: CLLocationCoordinate2D, now: Date) -> Tile? { nearest(mapped, coordinate, now) }
    func inventory(near coordinate: CLLocationCoordinate2D, now: Date) -> Tile? { nearest(references, coordinate, now) }

    func tile(near coordinate: CLLocationCoordinate2D, now: Date, includeInventory: Bool) -> Tile? {
        let base = base(near: coordinate, now: now)
        let reference = includeInventory ? inventory(near: coordinate, now: now) : nil
        guard let selected = base ?? reference else { return nil }
        let data = PostedRoadData(roads: (base?.data.roads ?? []) + (reference?.data.roads ?? []), cameras: base?.data.cameras ?? [],
                                  controls: base?.data.controls ?? [])
        return Tile(center: selected.center, data: data, expires: selected.expires)
    }

    mutating func insertBase(_ data: PostedRoadData, near coordinate: CLLocationCoordinate2D, now: Date) {
        mapped = Array((mapped.filter { $0.expires > now && NavigationLine.distance($0.center, coordinate) > 100 } + [Tile(center: coordinate, data: data, expires: now.addingTimeInterval(1_200))]).suffix(5))
    }

    mutating func insertInventory(_ data: PostedRoadData, near coordinate: CLLocationCoordinate2D, now: Date, fallback: Bool) {
        let lifetime: TimeInterval = fallback ? 120 : 1_200
        references = Array((references.filter { $0.expires > now && NavigationLine.distance($0.center, coordinate) > 100 } + [Tile(center: coordinate, data: data, expires: now.addingTimeInterval(lifetime))]).suffix(5))
    }

    mutating func removeBase() { mapped = [] }
    mutating func removeAll() { mapped = []; references = [] }

    private func nearest(_ tiles: [Tile], _ coordinate: CLLocationCoordinate2D, _ now: Date) -> Tile? {
        tiles.lazy.filter { $0.expires > now }.map { ($0, NavigationLine.distance($0.center, coordinate)) }
            .filter { $0.1 < 810 }.min { $0.1 < $1.1 }?.0
    }
}
