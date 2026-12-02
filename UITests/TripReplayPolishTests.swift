import UIKit
import XCTest

/// Trip replay on the rendered app, over the synthetic fixture trips (`-RedlineFixture`): no recorded trip,
/// address or identity is used. The frame by frame motion and the clock are proved by TelemetryTests. This
/// test proves the rendered map: the camera stays locked on the moving marker, a map moved by hand is kept
/// while playback runs, Play gives the camera back, and Pause holds the marker and the time in place.
@MainActor
final class TripReplayPolishTests: XCTestCase {
    private var track: [String] = []

    /// The replay map opens full screen with its own play key and timeline, so it can be pinched and moved
    /// while it plays without a page scrolling under it, and closes back to the trip.
    func testReplayMapOpensFullScreenAndPlaysThere() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-RedlineFixture"]
        app.launch()
        let trips = app.tabBars.buttons["Trips"]
        XCTAssertTrue(trips.waitForExistence(timeout: 12))
        trips.tap()
        openFirstPlace(in: app)
        let row = app.descendants(matching: .any).matching(identifier: "trip.row").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 6))
        row.tap()

        let expand = app.buttons["replay.expand"]
        XCTAssertTrue(expand.waitForExistence(timeout: 5))
        expand.tap()
        let map = app.maps.firstMatch
        XCTAssertTrue(map.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(map.frame.height, app.frame.height * 0.8, "The replay map did not fill the screen")
        let play = app.buttons["replay.play"]
        XCTAssertTrue(play.waitForExistence(timeout: 3) && play.isHittable)
        play.tap()
        map.pinch(withScale: 1.8, velocity: 1.5)
        XCTAssertEqual(app.buttons["replay.play"].label, "Pause replay", "A pinch must not stop the replay")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "Replay full screen"
        shot.lifetime = .keepAlways
        add(shot)
        let collapse = app.buttons["replay.collapse"]
        XCTAssertTrue(collapse.exists)
        collapse.tap()
        XCTAssertTrue(app.buttons["replay.expand"].waitForExistence(timeout: 5))
        XCTAssertTrue(settles(within: 5) { app.maps.firstMatch.frame.height < app.frame.height * 0.7 })
    }

    func testReplayFollowsTheMarkerKeepsAHandMovedMapAndPausesInPlace() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-RedlineFixture"]
        app.launch()
        let trips = app.tabBars.buttons["Trips"]
        XCTAssertTrue(trips.waitForExistence(timeout: 12))
        trips.tap()
        openFirstPlace(in: app)
        let row = app.descendants(matching: .any).matching(identifier: "trip.row").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 6))
        row.tap()

        let play = app.buttons["replay.play"]
        XCTAssertTrue(play.waitForExistence(timeout: 5))
        for _ in 0..<5 where !play.isHittable {
            let bottom = app.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: 0.78))
            let top = app.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: 0.30))
            bottom.press(forDuration: 0.05, thenDragTo: top)
        }
        XCTAssertTrue(play.isHittable)
        // The map view itself. The `trip.routeMap` identifier resolved to the 44 pt layers button laid over the map
        // (run 46231920976 track: map centre 151 pt left of the marker), so the drag below never reached the map.
        let map = app.maps.firstMatch
        XCTAssertTrue(map.waitForExistence(timeout: 3))
        XCTAssertGreaterThan(map.frame.height, 300, "The route map was not found")
        mapCentre = CGPoint(x: map.frame.midX, y: map.frame.midY)
        let timeline = app.sliders["replay.timeline"]

        // Twice speed. The fixture trip lasts 297 s, so 10x ended playback after 30 s, while each marker query takes
        // 2 to 5 s on the CI simulator (run 46516734223: the trip ended mid-check and the marker unpinned). At 2x
        // the trip plays for about 148 s, enough for follow, pause, browse and play again.
        app.buttons["replay.rate"].tap()
        let double = app.buttons["2×"]
        XCTAssertTrue(double.waitForExistence(timeout: 3), "No 2x speed")
        double.tap()
        XCTAssertTrue(settles(within: 5) { (app.buttons["replay.rate"].value as? String) == "2×" })

        play.tap()
        // The map's own marker, and the marker pinned to the map's centre while the camera follows. Only the one
        // drawn is an accessibility element, so VoiceOver and this test meet one marker at a time.
        let marker = app.descendants(matching: .any).matching(identifier: "replay.marker").firstMatch
        let followed = app.descendants(matching: .any).matching(identifier: "replay.followMarker").firstMatch
        let anyMarker = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier IN %@", ["replay.marker", "replay.followMarker"]))
        // Lock-on waits for MapKit's own marker view and the camera's ease, which took 5 to 10 s on the CI simulator.
        guard followed.waitForExistence(timeout: 20) else {
            attachHierarchy(app)
            return XCTFail("No followed replay marker after Play")
        }
        // From here every step reports, so one run shows follow, pause, browse and return together.
        continueAfterFailure = true
        // Let the camera land on the marker, then watch it over ten samples of playback.
        // Every reading waits 0.2 s after the previous query, so none lands on the frame right after a query's hold.
        Thread.sleep(forTimeInterval: 1.5)
        // While following, exactly one marker is exposed, the pinned one (run 46235287796 found the hidden map
        // marker exposed beside it under the same identifier, and its frame ran up to 16 pt off the drawn pin).
        let markers = anyMarker.count
        if markers != 1 { attachHierarchy(app) }
        XCTAssertEqual(markers, 1, "More than one replay marker is exposed while following")
        // The route is drawn in the same red, so the count is compared with the map's own marker after the pause.
        let followRed = redPixels(in: followed.screenshot().image)
        track.append("follow marker red pixels: \(followRed)")
        Thread.sleep(forTimeInterval: 0.2)
        let watchStart = Date()
        guard let locked = place(of: followed) else {
            attachHierarchy(app)
            return XCTFail("The marker has no place on screen")
        }
        note("follow 0", locked)
        let startTime = timeline.value as? String
        var drift = 0.0
        for step in 1...10 {
            Thread.sleep(forTimeInterval: 0.2)
            guard let now = place(of: followed) else { return XCTFail("The marker left the map while following") }
            drift = max(drift, distance(now, locked))
            note(String(format: "follow %ld at %.2f s", step, Date().timeIntervalSince(watchStart)), now)
        }
        let followTime = timeline.value as? String
        track.append(String(format: "follow: marker drift %.1f pt over %.1f s, time %@ to %@", drift,
                            Date().timeIntervalSince(watchStart), startTime ?? "?", followTime ?? "?"))
        // Kept before the assertions, so a failure still shows every sample.
        attachTrack("Trip replay follow track")
        capture("31-Replay following")
        XCTAssertNotEqual(startTime, followTime, "Playback did not run")
        XCTAssertLessThanOrEqual(drift, 6, "The camera did not stay on the moving marker")
        XCTAssertTrue(map.frame.contains(locked), "The followed marker is outside the map")

        // Pausing while following hands over to the map's own marker at the recorded coordinate for that moment. It
        // must appear where the followed marker was drawn, as the only exposed marker.
        play.tap()
        XCTAssertTrue(settles(within: 6) { play.label == "Play replay" })
        Thread.sleep(forTimeInterval: 0.4)
        XCTAssertEqual(anyMarker.count, 1, "More than one replay marker is exposed when paused")
        guard let trueMarker = place(of: marker) else { return XCTFail("The marker left the map when paused") }
        note("paused while following", trueMarker)
        let pausedRed = redPixels(in: marker.screenshot().image)
        track.append("paused marker red pixels: \(pausedRed)")
        XCTAssertGreaterThan(pausedRed, 100, "The map's marker is not drawn when paused")
        XCTAssertGreaterThanOrEqual(Double(followRed), 0.6 * Double(pausedRed), "The followed marker is not drawn")
        XCTAssertLessThanOrEqual(distance(trueMarker, locked), 6, "The followed marker was not on the recorded position")
        play.tap()
        Thread.sleep(forTimeInterval: 1.5)

        // A one-finger drag takes the map. The marker then moves on the still map, away from where it was held.
        let from = map.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.5))
        let to = map.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.5))
        // A slow, held drag: on the arm64 simulator a quick flick was sometimes not taken as a pan at all
        // (run 46541188857), and once only broke following without moving the map.
        from.press(forDuration: 0.1, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.1)
        Thread.sleep(forTimeInterval: 1)
        guard let moved = place(of: marker) else { return XCTFail("The marker left the hand-moved map") }
        note("browse", moved)
        capture("32-Replay map moved by hand")
        // Following would hold the marker where it was locked; on the hand-moved map it is drawn elsewhere.
        XCTAssertGreaterThan(distance(moved, locked), 20, "Following took the hand-moved map back")

        // Pause holds the marker and the time.
        play.tap()
        XCTAssertTrue(settles(within: 6) { play.label == "Play replay" })
        Thread.sleep(forTimeInterval: 0.3)
        let pausedTime = timeline.value as? String
        let pausedPlace = place(of: marker)
        Thread.sleep(forTimeInterval: 1)
        XCTAssertEqual(timeline.value as? String, pausedTime, "Time ran while paused")
        if let pausedPlace, let still = place(of: marker) {
            XCTAssertLessThanOrEqual(distance(still, pausedPlace), 1.5, "The marker moved while paused")
        } else {
            XCTFail("The marker left the map when paused")
        }

        // Play gives the camera back to the marker.
        play.tap()
        let returned = settles(within: 10) {
            guard let now = self.place(of: followed) else { return false }
            return self.distance(now, locked) <= 6
        }
        note("play again", place(of: followed))
        capture("33-Replay following again")
        XCTAssertTrue(returned, "Play did not bring the camera back to the marker")
        play.tap()
        attachTrack("Trip replay track")
    }

    // MARK: Helpers

    /// The map's centre on screen, read once before playback, so the track shows how far the marker sits from it.
    private var mapCentre: CGPoint?

    /// One accessibility query per reading. Each query holds the app's main thread for a fraction of a second, and
    /// on the first frame after that hold MapKit draws the marker at its new place before the camera's move lands
    /// (run 46229639445 video: the pin about 14 pt ahead for one or two frames, then centred). Reading `exists` and
    /// then `frame` made the second query land on exactly that frame, so it measured the test's own hold.
    private func place(of element: XCUIElement) -> CGPoint? {
        guard let snapshot = try? element.snapshot() else { return nil }
        let frame = snapshot.frame
        guard frame.width > 0, frame.height > 0 else { return nil }
        return CGPoint(x: frame.midX, y: frame.midY)
    }

    private func distance(_ a: CGPoint, _ b: CGPoint) -> Double {
        Double(hypot(a.x - b.x, a.y - b.y))
    }

    private func note(_ name: String, _ point: CGPoint?) {
        guard let point else { return track.append("\(name): no marker") }
        let centre = mapCentre ?? point
        track.append(String(format: "%@: x %.1f y %.1f, from map centre %+.1f %+.1f", name, point.x, point.y,
                            point.x - centre.x, point.y - centre.y))
    }

    private func attachTrack(_ name: String) {
        let log = XCTAttachment(string: track.joined(separator: "\n"))
        log.name = name
        log.lifetime = .keepAlways
        add(log)
    }

    private func attachHierarchy(_ app: XCUIApplication) {
        let tree = XCTAttachment(string: app.debugDescription)
        tree.name = "Replay accessibility tree"
        tree.lifetime = .keepAlways
        add(tree)
        attachTrack("Trip replay track at failure")
    }

    /// Pixels close to the Redline marker red (strong red, weak green and blue) in an element's screenshot.
    private func redPixels(in image: UIImage) -> Int {
        guard let cgImage = image.cgImage else { return 0 }
        let width = cgImage.width, height = cgImage.height
        guard width > 0, height > 0 else { return 0 }
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return 0 }
        var count = 0
        for index in stride(from: 0, to: pixels.count, by: 4) {
            let r = Int(pixels[index]), g = Int(pixels[index + 1]), b = Int(pixels[index + 2])
            if r > 170, g < 110, b < 110 { count += 1 }
        }
        return count
    }
}
