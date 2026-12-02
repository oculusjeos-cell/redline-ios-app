import CoreLocation
import UIKit
import XCTest

/// Guidance on the rendered app, driven by simulated GPS over a synthetic route. `-RedlineGuidanceFixture`
/// lays the route from the first simulated fix with no Apple Maps request: 320 m north, a right turn onto
/// Test Street, then 260 m east to the drivable arrival point. The selected place sits 45 m north of that
/// point. No recorded trip, address or identity is used.
@MainActor
final class NavigationGuidancePolishTests: XCTestCase {
    private let origin = CLLocationCoordinate2D(latitude: 41.88188, longitude: -87.62793)
    private var north = 0.0
    private var east = 0.0
    private var track: [String] = []

    func testTurnSignPauseTrimBackgroundAndArrival() {
        continueAfterFailure = false
        defer { XCUIDevice.shared.location = nil }
        // A traffic switch saved off by an earlier version: traffic is shown anyway, so the route is drawn open.
        // The arrived screen is held 20 s instead of 8 s, so the checks below finish on a slow simulator.
        let app = launch(["-navigation.map.traffic", "NO", "-RedlineArrivalHold", "20"])
        let marker = self.marker(in: app)

        // The selected place and the drivable arrival point are two different pins.
        XCTAssertTrue(appears("navigation.destinationPin", in: app, within: 8), "No destination pin")
        XCTAssertTrue(appears("navigation.arrivalPin", in: app, within: 4), "No separate arrival point")
        app.buttons["navigation.start"].tap()

        let maneuver = app.staticTexts["navigation.maneuver"]
        XCTAssertTrue(maneuver.waitForExistence(timeout: 8))
        let symbol = app.descendants(matching: .any).matching(identifier: "navigation.maneuverSymbol").firstMatch
        let arrival = app.descendants(matching: .any).matching(identifier: "navigation.arrival").firstMatch
        drive(northTo: 110, course: 0)
        XCTAssertTrue(settles { maneuver.label == "Turn right onto Test Street" }, "Banner text: \(maneuver.label)")
        // The sign and the words name the same turn.
        XCTAssertEqual(symbol.label, "Turn right")
        let metrics = (arrival.value as? String) ?? ""
        XCTAssertTrue(metrics.contains("min left") && metrics.contains("arriving at") && metrics.contains("to go"),
                      "Arrival metrics: \(metrics)")
        track.append("guiding: \(maneuver.label), sign \(symbol.label), \(metrics)")
        // The mapped road before the turn has four lanes; the right two take it.
        let lanes = app.descendants(matching: .any).matching(identifier: "navigation.lanes").firstMatch
        XCTAssertTrue(lanes.waitForExistence(timeout: 5), "No lane guidance before the mapped turn")
        XCTAssertEqual(lanes.value as? String, "Use the right 2 lanes")

        // Both real fixture controls must survive MapKit decluttering. The opposite-direction stop
        // remains excluded by the source filter, leaving exactly one stop annotation.
        XCTAssertTrue(appears("navigation.roadControl.trafficSignal", in: app, within: 5), "No mapped signal on the map")
        let stops = app.descendants(matching: .any).matching(identifier: "navigation.roadControl.stop").count
        XCTAssertEqual(stops, 1, "Expected the upcoming stop only, excluding the opposite-direction stop")
        track.append("road controls: signal shown, \(stops) stop sign(s)")

        // The route behind the car is gone and the route ahead is drawn. The line is open in the middle
        // for the traffic colour, so the strips are wide enough to take in both red edges.
        guard let car = rest(of: marker) else { return XCTFail("The car did not settle on the map") }
        let ahead = redShare(in: CGRect(x: car.x - 6, y: car.y - 75, width: 12, height: 55))
        let behind = redShare(in: CGRect(x: car.x - 6, y: car.y + 20, width: 12, height: 55))
        track.append(String(format: "route blue share: ahead %.2f, behind %.2f", ahead, behind))
        capture("21-Guidance turn ahead, route trimmed behind")
        XCTAssertGreaterThan(ahead, 0.08, "The route ahead of the car is not drawn")
        XCTAssertLessThan(behind, 0.05, "The route behind the car is still drawn")
        XCTAssertTrue(openTripControls(app))
        assertEndOnOneLine(app, "guiding")

        // Pause, then leave the route on purpose: no reroute, no new turn.
        let pauseKey = app.buttons["navigation.pause"]
        let guidingKey = keyFace(pauseKey)
        track.append("pause key guiding: \(guidingKey?.summary ?? "unreadable")")
        XCTAssertTrue(guidingKey?.showsPause == true, "Pause key while guiding: \(guidingKey?.summary ?? "unreadable")")
        pauseKey.tap()
        let tapped = Date()
        XCTAssertTrue(settles(within: 3) { maneuver.label == "Guidance paused" })
        XCTAssertEqual(pauseKey.label, "Resume guidance")
        // Right after the tap the key can still be changing over (both signs half drawn on a grey fill),
        // so the capture waits for the screen pixels to show the key at rest.
        var pausedKey = keyFace(pauseKey)
        let rested = settles(within: 3) {
            pausedKey = keyFace(pauseKey)
            return pausedKey?.showsResume == true
        }
        track.append(String(format: "resume key %.1f s after tap: %@", Date().timeIntervalSince(tapped),
                            pausedKey?.summary ?? "unreadable"))
        capture("22-Guidance paused")
        XCTAssertTrue(rested, "Resume key is not one light play sign on ink: \(pausedKey?.summary ?? "unreadable")")
        assertEndOnOneLine(app, "paused")
        var rerouted = false
        for _ in 0..<14 {
            east += 12
            send(course: 90)
            Thread.sleep(forTimeInterval: 0.5)
            if maneuver.label != "Guidance paused" { rerouted = true }
        }
        XCTAssertFalse(rerouted, "Paused guidance changed the banner: \(maneuver.label)")
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "navigation.speed").firstMatch.exists)

        // Back on the route, Resume picks it up again.
        east = 0
        north = 150
        send(course: 0)
        app.buttons["navigation.pause"].tap()
        drive(northTo: 200, course: 0)
        XCTAssertTrue(settles(within: 6) { maneuver.label == "Turn right onto Test Street" }, "After resume: \(maneuver.label)")
        var resumedKey = keyFace(pauseKey)
        let backToPause = settles(within: 3) {
            resumedKey = keyFace(pauseKey)
            return resumedKey?.showsPause == true
        }
        track.append("pause key after resume: \(resumedKey?.summary ?? "unreadable")")
        XCTAssertTrue(backToPause, "Pause key after resume: \(resumedKey?.summary ?? "unreadable")")

        // Away and back while guiding: the car is drawn again at once.
        XCUIDevice.shared.press(.home)
        Thread.sleep(forTimeInterval: 1.5)
        north += 11
        send(course: 0)
        app.activate()
        let returned = Date()
        XCTAssertTrue(arrives(within: 12) { self.place(of: marker) != nil }, "The car did not come back after the app returned")
        track.append(String(format: "car drawn %.1f s after activate", Date().timeIntervalSince(returned)))

        // The turn, then the last street to the arrival point.
        drive(northTo: 320, course: 0)
        drive(eastTo: 262, course: 90)
        XCTAssertTrue(arrives(within: 10, course: 90) { maneuver.label == "You have arrived" }, "No arrival: \(maneuver.label)")
        let note = app.staticTexts["navigation.arrivalNote"]
        XCTAssertTrue(note.waitForExistence(timeout: 3))
        XCTAssertEqual(note.label, "Test Place is 150 ft to your left")
        // Arrived: no trail behind the car, in either camera orientation. Strips over the red place pin are skipped.
        XCTAssertTrue(appears("navigation.destinationPin", in: app, within: 3), "The place pin left after arrival")
        XCTAssertTrue(appears("navigation.arrivalPin", in: app, within: 3), "The arrival pin left after arrival")
        if let car = rest(of: marker) {
            let pin = app.descendants(matching: .any).matching(identifier: "navigation.destinationPin").firstMatch.frame
                .insetBy(dx: -12, dy: -12)
            let strips = [CGRect(x: car.x - 4, y: car.y + 20, width: 8, height: 55),
                          CGRect(x: car.x - 75, y: car.y - 4, width: 55, height: 8)].filter { !$0.intersects(pin) }
            let trail = strips.map(redShare(in:)).max()
            track.append(String(format: "arrived: trail blue share %.2f over %d strip(s)", trail ?? -1, strips.count))
            XCTAssertFalse(strips.isEmpty, "Every trail strip overlapped the place pin")
            XCTAssertLessThan(trail ?? 0, 0.05, "The driven route was drawn again after arrival")
        } else {
            XCTFail("The car did not settle after arrival")
        }
        capture("23-Arrived beside the selected place")

        // Then guidance ends on its own: the banner and the route leave and the map is back to search.
        let ended = settles(within: 30) {
            !maneuver.exists && !app.buttons["navigation.start"].exists && app.textFields["navigation.searchField"].exists
        }
        track.append("arrival ended on its own: \(ended)")
        XCTAssertTrue(ended, "Guidance did not end on its own after arrival")
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier: "navigation.destinationPin").firstMatch.exists,
                       "The place pin stayed after the arrival ended")
        capture("33-Arrival ended on its own")
        attachTrack("Guidance polish track")
    }

    func testTrafficLayerWithAndWithoutGuidanceInBothMapStyles() {
        continueAfterFailure = false
        defer { XCUIDevice.shared.location = nil }
        // Standard map. Traffic shows while browsing and drops away under the route while guiding.
        var app = launch(["-navigation.map.style", "Standard"])
        app.buttons["navigation.start"].tap()
        XCTAssertTrue(app.staticTexts["navigation.maneuver"].waitForExistence(timeout: 8))
        drive(northTo: 60, course: 0)
        if let car = rest(of: marker(in: app)) {
            let ahead = redShare(in: CGRect(x: car.x - 6, y: car.y - 75, width: 12, height: 55))
            track.append(String(format: "standard traffic guiding: route blue share ahead %.2f", ahead))
            XCTAssertGreaterThan(ahead, 0.05, "The open route line is not visible with traffic on")
        }
        capture("24-Standard traffic while guiding")
        XCTAssertTrue(openTripControls(app))
        assertEndOnOneLine(app, "guiding with traffic")
        app.buttons["navigation.end"].tap()
        let confirm = app.buttons["End navigation"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 4))
        confirm.tap()
        XCTAssertTrue(app.textFields["navigation.searchField"].waitForExistence(timeout: 6))
        capture("25-Standard traffic free drive")
        app.terminate()

        // Satellite map at an accessibility text size.
        north = 0
        east = 0
        app = launch(["-navigation.map.style", "Satellite",
                      "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"])
        capture("26-Satellite traffic route preview, large text")
        app.buttons["navigation.start"].tap()
        XCTAssertTrue(app.staticTexts["navigation.maneuver"].waitForExistence(timeout: 8))
        drive(northTo: 60, course: 0)
        XCTAssertTrue(openTripControls(app), "No trip controls at large text")
        for id in ["navigation.pause", "navigation.end"] {
            XCTAssertTrue(app.buttons[id].waitForExistence(timeout: 4), "\(id) missing at large text")
            XCTAssertTrue(app.buttons[id].isHittable, "\(id) not reachable at large text")
        }
        capture("27-Satellite traffic while guiding, large text")
        attachTrack("Traffic layer track")
    }

    func testRouteTurnsAndMappedControlsKeepGuidanceAndRespectOverviewAndPreference() {
        continueAfterFailure = true  // Report every layout check in one run.
        defer { XCUIDevice.shared.location = nil }
        for large in [false, true] {
            north = 0; east = 0
            let args = large ? ["-RedlineDark", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] : []
            let app = launch(args + ["-navigation.liveAlerts", "YES"])
            app.buttons["navigation.start"].tap()
            XCTAssertTrue(app.buttons["navigation.itinerary"].waitForExistence(timeout: 8))
            XCTAssertFalse(app.textFields["navigation.searchField"].exists, "Guidance must replace the idle search drawer")
            drive(northTo: 100, course: 0)
            let tripBar = app.descendants(matching: .any).matching(identifier: "navigation.tripBar").firstMatch
            XCTAssertTrue(tripBar.exists)
            let car = marker(in: app)
            XCTAssertTrue(car.exists)
            XCTAssertLessThan(car.frame.maxY, tripBar.frame.minY, "Floating summary must not cover the followed car")
            XCTAssertTrue(appears("navigation.roadControl.trafficSignal", in: app, within: 5))
            XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "navigation.roadControl.stop").count, 1)
            capture(large ? "Guidance glass summary and both controls XXXL dark" : "Guidance glass summary and both controls")
            app.buttons["navigation.itinerary"].tap()
            let turnList = app.descendants(matching: .any).matching(identifier: "navigation.turnList").firstMatch
            XCTAssertTrue(turnList.waitForExistence(timeout: 5), "The turn list did not drop down")
            let summary = app.descendants(matching: .any).matching(identifier: "navigation.itinerarySummary").firstMatch
            XCTAssertTrue(summary.waitForExistence(timeout: 5))
            XCTAssertTrue(summary.label.contains("Arrival") && summary.label.contains("Distance left"), "Summary: \(summary.label)")
            let current = app.descendants(matching: .any).matching(identifier: "navigation.routeStep.0").firstMatch
            XCTAssertTrue(current.waitForExistence(timeout: 5))
            XCTAssertTrue(current.label.contains("Current turn"))
            XCTAssertTrue(current.label.contains("Turn right onto Test Street"))
            XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "navigation.routeStep.1").firstMatch.exists)
            capture(large ? "Actual route itinerary XXXL dark" : "Actual route itinerary")
            // A second tap on the banner closes the drop-down list.
            app.buttons["navigation.itinerary"].tap()
            XCTAssertTrue(settles(within: 5) { !turnList.exists }, "The turn list did not close")
            XCTAssertTrue(openTripControls(app))
            app.buttons["navigation.pause"].tap()
            app.buttons["navigation.itinerary"].tap()
            XCTAssertTrue(app.staticTexts["Guidance paused. Resume from the map when ready."].waitForExistence(timeout: 5))
            capture(large ? "Paused actual itinerary XXXL dark" : "Paused actual itinerary")
            app.buttons["navigation.itinerary"].tap()
            XCTAssertTrue(settles(within: 5) { !turnList.exists }, "The paused turn list did not close")
            XCTAssertEqual(app.buttons["navigation.pause"].label, "Resume guidance")
            app.buttons["navigation.overview"].tap()
            XCTAssertTrue(settles { !app.descendants(matching: .any).matching(identifier: "navigation.roadControl.trafficSignal").firstMatch.exists })
            XCTAssertFalse(app.descendants(matching: .any).matching(identifier: "navigation.roadControl.stop").firstMatch.exists)
            capture(large ? "Route overview uncluttered XXXL dark" : "Route overview uncluttered")
            app.terminate()
        }
        north = 0; east = 0
        let disabled = launch(["-navigation.liveAlerts", "NO"])
        disabled.buttons["navigation.start"].tap()
        XCTAssertTrue(openTripControls(disabled))
        XCTAssertFalse(disabled.descendants(matching: .any).matching(identifier: "navigation.roadControl.trafficSignal").firstMatch.exists)
        XCTAssertFalse(disabled.descendants(matching: .any).matching(identifier: "navigation.roadControl.stop").firstMatch.exists)
        capture("Mapped controls disabled without invented fallback")
    }

    // MARK: App

    private func launch(_ arguments: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        // The camera keeps its default tilt: there is no pitch setting any more. Every pixel check below is
        // measured from the car's place on screen, never from where the header or a banner used to be.
        app.launchArguments = ["-RedlineGuidanceFixture"] + arguments
        send(course: 0)
        app.launch()
        // A relaunch right after `terminate()` once took over 20 s to lay the route (run 46541188857).
        XCTAssertTrue(arrives(within: 35) { app.buttons["navigation.start"].exists }, "The fixture route was not laid")
        return app
    }

    private func marker(in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier == %@ OR label == %@", "navigation.marker", "Your location"))
            .firstMatch
    }

    private func appears(_ id: String, in app: XCUIApplication, within timeout: TimeInterval) -> Bool {
        app.descendants(matching: .any).matching(identifier: id).firstMatch.waitForExistence(timeout: timeout)
    }

    // MARK: Simulated GPS

    private func send(course: Double) {
        let coordinate = CLLocationCoordinate2D(latitude: origin.latitude + north / 111_195,
                                                longitude: origin.longitude + east / (111_195 * cos(origin.latitude * .pi / 180)))
        XCUIDevice.shared.location = XCUILocation(location: CLLocation(
            coordinate: coordinate, altitude: 184, horizontalAccuracy: 5, verticalAccuracy: 4,
            course: course, courseAccuracy: 2, speed: 12, speedAccuracy: 1, timestamp: Date()))
    }

    /// About 11 m a fix, two fixes a second, which is 22 m/s on the map and 12 m/s as reported.
    private func drive(northTo target: Double, course: Double) {
        while north < target {
            north = min(target, north + 11)
            send(course: course)
            Thread.sleep(forTimeInterval: 0.5)
        }
    }

    private func drive(eastTo target: Double, course: Double) {
        while east < target {
            east = min(target, east + 11)
            send(course: course)
            Thread.sleep(forTimeInterval: 0.5)
        }
    }

    // MARK: Waiting

    /// Like `settles`, and resends the current place every second while it waits, as a parked phone does.
    private func arrives(within timeout: TimeInterval, course: Double = 0, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        var nextFix = Date()
        while true {
            if condition() { return true }
            if Date() >= deadline { return false }
            if Date() >= nextFix {
                send(course: course)
                nextFix = Date().addingTimeInterval(1)
            }
            Thread.sleep(forTimeInterval: 0.2)
        }
    }

    // MARK: Evidence

    private func place(of marker: XCUIElement) -> CGPoint? {
        guard marker.exists else { return nil }
        let frame = marker.frame
        guard frame.width > 0, frame.height > 0 else { return nil }
        return CGPoint(x: frame.midX, y: frame.midY)
    }

    private func rest(of marker: XCUIElement) -> CGPoint? {
        var last: CGPoint?
        let deadline = Date().addingTimeInterval(6)
        while Date() < deadline {
            Thread.sleep(forTimeInterval: 0.3)
            let now = place(of: marker)
            if let now, let last, abs(now.x - last.x) <= 1.5, abs(now.y - last.y) <= 1.5 { return now }
            last = now
        }
        return last
    }

    /// Share of pixels in a screen rectangle, in points, that are the route's red.
    /// End is one small square stop key with no word: a full touch target, never stretched or squeezed.
    private func assertEndOnOneLine(_ app: XCUIApplication, _ state: String) {
        let key = app.buttons["navigation.end"]
        let end = key.frame
        track.append(String(format: "End key %@: %.0f by %.0f pt", state, end.width, end.height))
        XCTAssertEqual(key.label, "End", "End lost its spoken name while \(state)")
        XCTAssertGreaterThanOrEqual(min(end.width, end.height), 44, "End is under a touch target while \(state)")
        XCTAssertLessThanOrEqual(max(end.width, end.height), 52, "End grew past a small key while \(state)")
        XCTAssertEqual(end.width, end.height, accuracy: 2, "End is not square while \(state)")
    }

    /// The screen pixels inside `rect` (points) as RGBA bytes, or nil when the crop is empty or cannot be drawn.
    private func bitmap(of rect: CGRect) -> (bytes: [UInt8], width: Int, height: Int)? {
        let shot = XCUIScreen.main.screenshot().image
        guard let image = shot.cgImage, shot.size.width > 0 else { return nil }
        let scale = CGFloat(image.width) / shot.size.width
        let pixels = CGRect(x: rect.minX * scale, y: rect.minY * scale, width: rect.width * scale, height: rect.height * scale)
            .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard !pixels.isEmpty, let crop = image.cropping(to: pixels.integral) else { return nil }
        let width = crop.width
        let height = crop.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(crop, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        return (bytes, width, height)
    }

    /// Share of pixels in the route's blue.
    private func redShare(in rect: CGRect) -> Double {
        guard let shot = bitmap(of: rect) else { return 0 }
        var red = 0
        for index in stride(from: 0, to: shot.bytes.count, by: 4)
        where shot.bytes[index + 2] >= 190 && shot.bytes[index] <= 90 && (70...180).contains(shot.bytes[index + 1]) {
            red += 1
        }
        return Double(red) / Double(shot.width * shot.height)
    }

    /// What the pause key shows, read from the screen pixels inside its frame.
    private struct KeyFace {
        /// Relative luminance of the key fill, sampled at mid height clear of the corners and the sign.
        let fill: Double
        /// Median relative luminance of the sign pixels (at least 3:1 against the fill).
        let glyph: Double
        /// Separate strokes of the sign on the 40, 50 and 60 percent rows: two bars for pause, one triangle for play.
        let strokes: [Int]
        /// Share of scanned pixels that are neither fill nor sign, as in a half drawn change over.
        let blend: Double

        var contrast: Double { (max(fill, glyph) + 0.05) / (min(fill, glyph) + 0.05) }
        /// One light play triangle on the ink fill, nothing half drawn.
        var showsResume: Bool { fill < 0.1 && glyph > 0.7 && strokes.allSatisfy { $0 == 1 } && contrast >= 7 && blend < 0.15 }
        /// Two ink bars on the light well.
        var showsPause: Bool { fill > 0.7 && glyph < 0.1 && strokes.allSatisfy { $0 == 2 } && contrast >= 7 && blend < 0.15 }
        var summary: String {
            String(format: "fill %.2f, sign %.2f, strokes %@, contrast %.1f, blend %.2f",
                   fill, glyph, strokes.map(String.init).joined(separator: "/"), contrast, blend)
        }
    }

    /// Nil when the key is missing, the crop cannot be read, or the fill is not one even colour.
    private func keyFace(_ key: XCUIElement) -> KeyFace? {
        guard key.exists, let shot = bitmap(of: key.frame), shot.width >= 24, shot.height >= 24 else { return nil }
        let width = shot.width
        let height = shot.height
        func linear(_ value: UInt8) -> Double {
            let channel = Double(value) / 255
            return channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
        }
        func luminance(_ x: Int, _ y: Int) -> Double {
            let index = (y * width + x) * 4
            return 0.2126 * linear(shot.bytes[index]) + 0.7152 * linear(shot.bytes[index + 1])
                + 0.0722 * linear(shot.bytes[index + 2])
        }
        func ratio(_ a: Double, _ b: Double) -> Double { (max(a, b) + 0.05) / (min(a, b) + 0.05) }
        let left = Int(Double(width) * 0.12)
        let right = Int(Double(width) * 0.88)
        let sides = Array(left..<Int(Double(width) * 0.24)) + Array(Int(Double(width) * 0.76)..<right)
        let samples = sides.map { luminance($0, height / 2) }.sorted()
        guard let darkest = samples.first, let lightest = samples.last, lightest - darkest < 0.05 else { return nil }
        let fill = samples[samples.count / 2]
        var strokes: [Int] = []
        var glyphs: [Double] = []
        var blended = 0
        var scanned = 0
        for share in [0.4, 0.5, 0.6] {
            let y = Int(Double(height) * share)
            var count = 0
            var gap = 2
            for x in left..<right {
                let value = luminance(x, y)
                let against = ratio(value, fill)
                scanned += 1
                if against >= 3 {
                    glyphs.append(value)
                    if gap >= 2 { count += 1 }
                    gap = 0
                } else {
                    gap += 1
                    if against >= 1.3 { blended += 1 }
                }
            }
            strokes.append(count)
        }
        glyphs.sort()
        let glyph = glyphs.isEmpty ? fill : glyphs[glyphs.count / 2]
        return KeyFace(fill: fill, glyph: glyph, strokes: strokes, blend: Double(blended) / Double(max(scanned, 1)))
    }

    private func attachTrack(_ name: String) {
        let log = XCTAttachment(string: track.joined(separator: "\n"))
        log.name = name
        log.lifetime = .keepAlways
        add(log)
    }
}
