import CoreLocation
import Foundation

/// The mapped stop signs and traffic signals around where the map is looked at, without a route. The map
/// asks for the 0.01 degree tiles around its centre once it is zoomed in to street level; each tile is
/// asked for once an hour, from the usual Overpass hosts, and only while live road alerts are on. The
/// request names the tiles on screen, never where the car is. Nothing is saved to disk.
@MainActor
final class BrowseRoadControls {
    static let shared = BrowseRoadControls()
    nonisolated static let grid = 0.01

    struct Tile: Hashable {
        let x: Int
        let y: Int
        init(x: Int, y: Int) { self.x = x; self.y = y }
        init(_ coordinate: CLLocationCoordinate2D) {
            x = Int((coordinate.longitude / BrowseRoadControls.grid).rounded(.down))
            y = Int((coordinate.latitude / BrowseRoadControls.grid).rounded(.down))
        }
    }

    private var loaded: [Tile: (controls: [NavigationRoadControl], at: Date)] = [:]
    private var retryAfter: [Tile: Date] = [:]
    private var task: Task<Void, Never>?
    private var asking: Set<Tile> = []
    /// A test launch: seeded controls only, and nothing is asked of a server.
    private var seeded: [NavigationRoadControl]?

    func seed(_ controls: [NavigationRoadControl]) { seeded = controls }

    /// The tiles of a 3 by 3 block around `center`.
    nonisolated static func block(around center: CLLocationCoordinate2D) -> [Tile] {
        let middle = Tile(center)
        return (-1...1).flatMap { dy in (-1...1).map { dx in Tile(x: middle.x + dx, y: middle.y + dy) } }
    }

    /// The box that covers `tiles`, for one query.
    nonisolated static func box(covering tiles: [Tile]) -> RouteCameraLookup.Box? {
        guard let minX = tiles.map(\.x).min(), let maxX = tiles.map(\.x).max(),
              let minY = tiles.map(\.y).min(), let maxY = tiles.map(\.y).max() else { return nil }
        return .init(south: Double(minY) * grid, west: Double(minX) * grid,
                     north: Double(maxY + 1) * grid, east: Double(maxX + 1) * grid)
    }

    /// The controls already known around `center`, nearest first. Missing tiles are asked for, and
    /// `changed` runs once they arrive.
    func controls(around center: CLLocationCoordinate2D, changed: @escaping @MainActor () -> Void) -> [NavigationRoadControl] {
        if let seeded {
            return seeded.sorted { NavigationLine.distance($0.coordinate, center) < NavigationLine.distance($1.coordinate, center) }
        }
        let now = Date()
        let tiles = Self.block(around: center)
        let missing = tiles.filter { tile in
            if let entry = loaded[tile], now.timeIntervalSince(entry.at) < 3_600 { return false }
            if let retry = retryAfter[tile], now < retry { return false }
            return !asking.contains(tile)
        }
        if !missing.isEmpty, task == nil, let box = Self.box(covering: missing) {
            asking = Set(missing)
            task = Task { [weak self] in
                let result = try? await TripRoadControls.fetch([box])
                guard let self else { return }
                self.task = nil
                self.asking = []
                let done = Date()
                if let result {
                    var byTile: [Tile: [NavigationRoadControl]] = Dictionary(uniqueKeysWithValues: missing.map { ($0, []) })
                    for control in result where byTile[Tile(control.coordinate)] != nil {
                        byTile[Tile(control.coordinate), default: []].append(control)
                    }
                    for (tile, controls) in byTile { self.loaded[tile] = (controls, done) }
                    if self.loaded.count > 300 {
                        for (tile, _) in self.loaded.sorted(by: { $0.value.at < $1.value.at }).prefix(100) { self.loaded[tile] = nil }
                    }
                } else {
                    for tile in missing { self.retryAfter[tile] = done.addingTimeInterval(60) }
                }
                changed()
            }
        }
        var seen = Set<Int64>()
        return tiles.flatMap { loaded[$0]?.controls ?? [] }
            .filter { seen.insert($0.id).inserted }
            .sorted { NavigationLine.distance($0.coordinate, center) < NavigationLine.distance($1.coordinate, center) }
    }
}
