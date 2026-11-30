import CoreLocation
import Foundation
import MapKit
import XCTest
@testable import Redline

/// Separate scheme only. Uses an unrelated public civic-area tile, never app state or a user's route.
final class LiveRoadDataDiagnostic: XCTestCase {
    @MainActor
    func testPublicAppleRouteAnchorAgreesWithDirectionalGeometry() async throws {
        let request = MKDirections.Request()
        request.source = MKMapItem(placemark: MKPlacemark(coordinate: .init(latitude: 41.879, longitude: -87.639)))
        request.destination = MKMapItem(placemark: MKPlacemark(coordinate: .init(latitude: 41.889, longitude: -87.620)))
        request.transportType = .automobile
        request.requestsAlternateRoutes = false
        let directions = MKDirections(request: request)
        let deadline = Task { @MainActor in
            do { try await Task.sleep(for: .seconds(20)) } catch { return }
            directions.cancel()
        }
        defer { deadline.cancel(); directions.cancel() }
        let response: MKDirections.Response
        do { response = try await directions.calculate() }
        catch {
            let failure = error as NSError
            XCTFail("Public Apple route diagnostic unavailable: domain=\(failure.domain), code=\(failure.code). No live route pass is established.")
            return
        }
        let providerRoute = try XCTUnwrap(response.routes.first)
        let route = DrivingRoute(providerRoute)
        var compared = 0
        var disagreements = 0
        for maneuver in route.maneuvers {
            guard ["arrow.turn.up.left", "arrow.turn.up.right"].contains(maneuver.symbol),
                  let side = NavigationManeuver.side(of: maneuver.symbol),
                  let angle = route.geometry.turnAngle(at: maneuver.meters), (20...160).contains(abs(angle)) else { continue }
            compared += 1
            if (angle > 0 ? 1 : -1) != side { disagreements += 1 }
        }
        print("PUBLIC_APPLE_ROUTE_PROBE anchor=\(route.stepAnchor.rawValue) maneuvers=\(route.maneuvers.count) comparedTurns=\(compared) sideDisagreements=\(disagreements)")
        XCTAssertGreaterThan(compared, 0, "The live route supplied no testable left/right turns.")
        XCTAssertEqual(disagreements, 0, "The calibrated anchor placed a directional instruction against its visible route geometry.")
    }

    func testOptedInAlternateOSMProviderReturnsParsedAndMatchedRoadData() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = NavigationRoadProvider.alternateResourceTimeout
        configuration.httpAdditionalHeaders = ["User-Agent": "Redline/1.3.0 (bounded public coverage diagnostic)"]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let data: PostedRoadData
        do {
            data = try await PostedRoadData.lookupOSM(near: .init(latitude: 41.884, longitude: -87.627), session: session,
                                                     allowAlternateServer: true)
        } catch {
            let failure = error as NSError
            XCTFail("Opted-in OSM provider transport failed: domain=\(failure.domain), code=\(failure.code). No live coverage pass is established.")
            return
        }
        let stops = data.controls.filter { $0.kind == .stop }.count
        let signals = data.controls.filter { $0.kind == .trafficSignal }.count
        let tagged = data.roads.filter { $0.tags["maxspeed"] != nil }.count
        var matchedLimits = 0
        for road in data.roads where road.geometry.length > 60 {
            let meters = road.geometry.length / 2
            guard let coordinate = road.geometry.coordinate(at: meters), let forward = road.geometry.heading(at: meters) else { continue }
            let reversed = road.tags["oneway"] == "-1"
            let heading = NavigationLine.normalized(forward + (reversed ? 180 : 0))
            guard let expected = road.limit(forward: !reversed),
                  let match = data.match(coordinate, accuracy: 4, heading: heading),
                  match.id == road.id, match.limit == expected else { continue }
            matchedLimits += 1
            break
        }
        var visibleControls = 0
        for control in data.controls.prefix(80) {
            guard let road = data.roads.first(where: { control.roadIDs.contains($0.id) }),
                  let at = road.geometry.match(control.coordinate)?.distanceAlong else { continue }
            for delta in [-35.0, 35.0] where (0...road.geometry.length).contains(at + delta) {
                guard let coordinate = road.geometry.coordinate(at: at + delta),
                      let forward = road.geometry.heading(at: at + delta) else { continue }
                let heading = NavigationLine.normalized(forward + (delta > 0 ? 180 : 0))
                let position = NavigationPosition(coordinate: coordinate, speedMPS: 8, heading: heading,
                                                  horizontalAccuracy: 4, timestamp: Date())
                visibleControls += NavigationRoadControl.visible([control], position: position, route: nil, progress: nil,
                                                                 context: .init(heading: heading, roadID: road.id)).count
            }
            if visibleControls > 0 { break }
        }
        print("PUBLIC_ROAD_PROBE optIn=true source=\(data.transportHost ?? "unknown") roads=\(data.roads.count) taggedLimits=\(tagged) stops=\(stops) signals=\(signals) matchedLimits=\(matchedLimits) visibleControls=\(visibleControls)")
        XCTAssertEqual(data.transportHost, NavigationRoadProvider.alternateHost, "This probe must prove the opted-in alternate itself, not silently pass on a fallback.")
        XCTAssertGreaterThan(data.roads.count, 0)
        XCTAssertGreaterThan(stops + signals, 0, "Live response supplied no supported mapped controls for the public sample.")
        XCTAssertGreaterThan(matchedLimits, 0, "No eligible tagged road produced a matching real posted limit.")
        XCTAssertGreaterThan(visibleControls, 0, "No mapped control survived the actual approach visibility filter.")
    }
}
