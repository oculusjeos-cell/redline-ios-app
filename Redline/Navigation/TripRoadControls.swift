import CoreLocation
import Foundation

/// The mapped stop signs and traffic signals a recorded trip drove through, for its replay map. One OpenStreetMap
/// query per opened trip, sent to the usual Overpass hosts only and only while live road alerts are on. Like the
/// route camera lookup it covers the trip without its first and last 300 m, in boxes snapped outward to a 0.001
/// degree grid, so the exact start and end are never sent. Nothing is saved to disk.
enum TripRoadControls {
    static let maxBytes = 6_000_000

    /// Controls that face the way the car went where it passed them. A stop on a crossing street the trip drove
    /// straight across does not count, so the map shows the signs this driver actually had.
    static func passed(_ controls: [NavigationRoadControl], along points: [TripPoint]) -> [NavigationRoadControl] {
        let line = NavigationLine(points.map(\.mapCoordinate))
        guard line.length > 0 else { return [] }
        var kept: [NavigationRoadControl] = []
        for control in controls.sorted(by: { $0.id < $1.id }) {
            let faces = control.applicableHeadings.contains { heading in
                guard let match = line.match(control.coordinate, heading: heading) else { return false }
                return match.offsetFromLine <= 18 && NavigationLine.angle(heading, match.heading) <= 45
            }
            guard faces, !kept.contains(where: { $0.kind == control.kind && NavigationLine.distance($0.coordinate, control.coordinate) <= 12 }) else { continue }
            kept.append(control)
        }
        return kept
    }

    static func query(_ boxes: [RouteCameraLookup.Box], serverTimeout: Int) -> String {
        let locale = Locale(identifier: "en_US_POSIX")
        func value(_ number: Double) -> String { String(format: "%.3f", locale: locale, number) }
        let parts = boxes.map {
            "node[highway~\"^(stop|traffic_signals)$\"](\(value($0.south)),\(value($0.west)),\(value($0.north)),\(value($0.east)));"
        }
        // The roads through each control come too: they give the direction a stop faces.
        return "[out:json][timeout:\(serverTimeout)];(\(parts.joined()))->.c;(.c;way(bn.c)[highway];);out body geom;"
    }

    static func lookup(along points: [TripPoint]) async throws -> [NavigationRoadControl] {
        let line = NavigationLine(points.map(\.mapCoordinate))
        let boxes = RouteCameraLookup.boxes(along: line)
        guard !boxes.isEmpty else { return [] }
        return passed(try await fetch(boxes), along: points)
    }

    /// Every mapped control in `boxes` that a motor road runs through, with the directions it faces.
    static func fetch(_ boxes: [RouteCameraLookup.Box]) async throws -> [NavigationRoadControl] {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCache = nil
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        var lastError: Error = NavigationSourceError.unavailable
        for endpoint in NavigationRoadProvider.endpoints(allowAlternateServer: false) {
            try Task.checkCancellation()
            guard let url = URL(string: endpoint.url) else { continue }
            var request = URLRequest(url: url, timeoutInterval: 25)
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.httpBody = RouteCameraLookup.formBody(query(boxes, serverTimeout: 20))
            do {
                let data = try await NavigationNetwork.response(request, session: session, maxBytes: maxBytes)
                return try PostedRoadData.parse(data).controls
            }
            catch let error as URLError where error.code == .notConnectedToInternet || error.code == .cancelled { throw error }
            catch { lastError = error }
        }
        throw lastError
    }
}
