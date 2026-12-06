import XCTest
import CoreLocation
import UIKit

@MainActor
final class NavigationTests: XCTestCase {
    func testDashboardTripAtlasAndSettings() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-RedlineFixture"]
        app.launch()
        let tabs = app.tabBars
        XCTAssertTrue(tabs.buttons["Map"].waitForExistence(timeout: 12))
        openDashboard(in: app)
        XCTAssertTrue(dashboardStatus(in: app).waitForExistence(timeout: 5))
        capture("01-Dashboard")
        app.buttons["navigation.dashboardDone"].tap()
        XCTAssertTrue(app.buttons["navigation.dashboardDone"].waitForNonExistence(timeout: 5))

        // The tab bar slides back in as the Dashboard closes; tap Trips once it can take the touch.
        let tripsTab = tabs.buttons["Trips"]
        let hittable = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isHittable == true"), object: tripsTab)
        XCTAssertEqual(XCTWaiter.wait(for: [hittable], timeout: 5), .completed, "The Trips tab never became tappable")
        tripsTab.tap()
        // Trips is the logbook: every route on a map with the list as a sheet below. The map's Heatmap layer
        // lives here now that Atlas is merged in.
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "atlas.map").firstMatch.waitForExistence(timeout: 8))
        capture("05-Logbook map")
        let heatmap = app.buttons["Heatmap"].firstMatch
        XCTAssertTrue(heatmap.waitForExistence(timeout: 5))
        heatmap.tap()
        // A capture at touch up shows the pressed pill and the old overlay. Wait for the settled
        // screen: the Heatmap pill inked and the heat tiles drawn on the map.
        let inked = settles(within: 10) {
            self.share(of: heatmap.screenshot()) { red, green, blue in max(red, green, blue) <= 80 } >= 0.5
        }
        // The map takes the top of the screen above the logbook sheet, so the heat covers less of it than
        // the old full screen Atlas did.
        let heated = settles(within: 10) {
            self.share(of: XCUIScreen.main.screenshot()) { red, green, blue in
                red >= 225 && green >= 90 && green <= 205 && blue <= 130 && red - blue >= 110
            } >= 0.02
        }
        capture("05b-Heatmap")
        XCTAssertTrue(heatmap.isSelected, "Heatmap is not the selected map layer")
        XCTAssertTrue(inked, "The Heatmap segment never showed its selected fill")
        XCTAssertTrue(heated, "The heat overlay never rendered on the logbook map")
        // Trips list places. The fixture's six trips all end at Navy Pier, so they are one place.
        let place = app.descendants(matching: .any).matching(identifier: "trips.place").firstMatch
        if !place.waitForExistence(timeout: 4) {
            for _ in 0..<5 where !place.exists { app.collectionViews.firstMatch.swipeUp() }
        }
        XCTAssertTrue(place.waitForExistence(timeout: 6))
        XCTAssertTrue(place.label.contains("6 trips"), "The fixture trips did not gather into one place: \(place.label)")
        capture("02-Trips")
        place.tap()
        let trip = app.descendants(matching: .any).matching(identifier: "trip.row").firstMatch
        XCTAssertTrue(trip.waitForExistence(timeout: 6))
        trip.tap()
        XCTAssertTrue(app.buttons["trip.export"].waitForExistence(timeout: 5))
        capture("03-Trip detail")
        app.buttons["trip.export"].tap()
        XCTAssertTrue(app.buttons["Export GPX"].waitForExistence(timeout: 3))
        app.buttons["Export GPX"].tap()
        XCTAssertTrue(app.buttons["Close"].waitForExistence(timeout: 8) || app.staticTexts["Save to Files"].exists)
        if app.buttons["Close"].exists { app.buttons["Close"].tap() }
        else { app.swipeDown() }

        let play = app.buttons["replay.play"]
        for _ in 0..<5 where !play.isHittable {
            let bottom = app.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: 0.78))
            let top = app.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: 0.30))
            bottom.press(forDuration: 0.05, thenDragTo: top)
        }
        XCTAssertTrue(play.isHittable)
        play.tap()
        let sample = app.descendants(matching: .any).matching(identifier: "replay.sample").firstMatch
        XCTAssertTrue(sample.waitForExistence(timeout: 5))
        capture("03b-Route replay")

        tabs.buttons["Stats"].tap()
        XCTAssertTrue(app.navigationBars["Stats"].waitForExistence(timeout: 5))
        capture("04-Stats")
        tabs.buttons["Garage"].tap()
        XCTAssertTrue(app.navigationBars["Garage"].waitForExistence(timeout: 5))
        capture("05c-Garage")
        tabs.buttons["Settings"].tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
        capture("06-Settings")
        app.terminate()
        app.launchArguments = ["-RedlineFixture", "-RedlineDark", "-map.pitch", "YES", "-map.style", "Satellite"]
        app.launch()
        openDashboard(in: app)
        XCTAssertTrue(dashboardStatus(in: app).waitForExistence(timeout: 6))
        capture("07-Dashboard dark")
        app.buttons["navigation.dashboardDone"].tap()
        tabs.buttons["Trips"].tap()
        let map = app.descendants(matching: .any).matching(identifier: "atlas.map").firstMatch
        XCTAssertTrue(map.waitForExistence(timeout: 8))
        capture("07b-Logbook 3D satellite")
    }

    /// No buttons and no sign of recording: simulated driving records a trip on its own. The app ending
    /// mid-drive keeps the trip, and the next launch files it in Trips.
    func testDrivingRecordsOnItsOwnAndSurvivesTheAppEnding() {
        continueAfterFailure = false
        let app = XCUIApplication()
        defer { XCUIDevice.shared.location = nil }
        XCUIDevice.shared.location = fix(41.88188)
        app.launch()
        openDashboard(in: app)
        XCTAssertTrue(dashboardStatus(in: app).waitForExistence(timeout: 12))
        // Eight fixes 3 s and about 56 m apart at 15 m/s, the drive AutoRecordTests proves starts a kept trip.
        for step in 1..<8 {
            Thread.sleep(forTimeInterval: 3)
            XCUIDevice.shared.location = fix(41.88188 + Double(step) * 0.0005, speed: 15)
        }
        Thread.sleep(forTimeInterval: 3)
        app.terminate()

        // With recording off, launch finishes the trip the ended app left instead of resuming it.
        app.launchArguments = ["-RedlineRecordingOff"]
        app.launch()
        app.tabBars.buttons["Trips"].tap()
        openFirstPlace(in: app)
        let trip = app.descendants(matching: .any).matching(identifier: "trip.row").firstMatch
        XCTAssertTrue(trip.waitForExistence(timeout: 8))
        trip.tap()
        XCTAssertTrue(app.buttons["trip.export"].waitForExistence(timeout: 6))
        capture("08-Persisted simulator GPS trip")
    }

    /// The car is learned from drives: Settings shows it with nothing to set up and no recording switch.
    func testCarNeedsNoSetup() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-RedlineNavigationFixture"]
        app.launch()
        app.tabBars.buttons["Settings"].tap()
        let car = app.descendants(matching: .any).matching(identifier: "settings.vehicle").firstMatch
        for _ in 0..<4 where !car.waitForExistence(timeout: 2) { app.swipeUp() }
        XCTAssertTrue(car.exists)
        XCTAssertFalse(app.buttons["settings.vehicle.forget"].exists, "No car is known in the fixture")
        XCTAssertFalse(app.switches["settings.automatic"].exists)
    }

    func testDefaultMapSearchRouteGuidanceAndReport() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-RedlineNavigationFixture"]
        app.launch()

        let search = app.textFields["navigation.searchField"]
        XCTAssertTrue(search.waitForExistence(timeout: 12))
        XCTAssertTrue(app.tabBars.buttons["Map"].isSelected)
        XCTAssertTrue(app.buttons["navigation.speedLimit"].exists)
        // The live map carries one search row, the More key, the speed readout and recentre.
        let follow = app.buttons["navigation.follow"]
        XCTAssertTrue(app.buttons["navigation.more"].exists)
        XCTAssertEqual(follow.value as? String, "Following")
        XCTAssertFalse(app.buttons["navigation.overview"].exists)
        capture("09-Live navigation map")
        search.tap()
        let field = app.textFields["navigation.searchField"]
        XCTAssertTrue(field.waitForExistence(timeout: 6))
        field.tap()
        field.typeText("Millennium Park")
        let destination = app.buttons["navigation.destination.Millennium Park"]
        XCTAssertTrue(destination.waitForExistence(timeout: 8))
        openDirections(to: destination, in: app)

        let alternate = app.buttons["navigation.route.Columbus Drive"]
        XCTAssertTrue(alternate.waitForExistence(timeout: 8))
        alternate.tap()
        XCTAssertTrue(alternate.isSelected)
        XCTAssertTrue(app.buttons["navigation.overview"].exists)
        XCTAssertEqual(follow.value as? String, "Not following")
        capture("10-Route choices")

        // Route preferences sit behind one disclosure in the route panel, closed by default.
        let options = app.buttons["navigation.routeOptions"]
        let highways = app.switches["navigation.avoidHighways"]
        let tolls = app.switches["navigation.avoidTolls"]
        XCTAssertTrue(options.exists)
        XCTAssertFalse(highways.exists)
        options.tap()
        XCTAssertTrue(highways.waitForExistence(timeout: 4))
        XCTAssertEqual(highways.value as? String, "0")
        XCTAssertEqual(tolls.value as? String, "0")
        highways.coordinate(withNormalizedOffset: CGVector(dx: 0.90, dy: 0.5)).tap()
        XCTAssertEqual(highways.value as? String, "1")
        XCTAssertTrue(options.exists, "Route options left the panel while directions were requested again")
        tolls.coordinate(withNormalizedOffset: CGVector(dx: 0.90, dy: 0.5)).tap()
        XCTAssertEqual(tolls.value as? String, "1")
        // The new directions select the route without highways or tolls.
        XCTAssertTrue(alternate.waitForExistence(timeout: 8))
        XCTAssertTrue(settles(within: 5) { alternate.isSelected }, "The route without highways or tolls was not selected")
        let warning = app.staticTexts["navigation.routeWarning"]
        XCTAssertFalse(warning.exists)
        capture("10b-Route options")
        // Choosing the route that conflicts with the preferences says so in words.
        app.buttons["navigation.route.Michigan Avenue"].tap()
        XCTAssertTrue(warning.waitForExistence(timeout: 4))
        XCTAssertEqual(warning.label, "This route includes highways and tolls.")
        capture("10c-Route conflict")
        alternate.tap()
        XCTAssertTrue(alternate.isSelected)
        XCTAssertFalse(warning.exists)

        app.buttons["navigation.start"].tap()
        let maneuver = app.staticTexts["navigation.maneuver"]
        XCTAssertTrue(maneuver.waitForExistence(timeout: 7))
        XCTAssertTrue(settles(within: 6) { maneuver.label == "Turn right toward Millennium Park" },
                      "The next turn for Columbus Drive never showed")
        XCTAssertEqual(follow.value as? String, "Following")
        let arrival = app.descendants(matching: .any).matching(identifier: "navigation.arrival").firstMatch
        XCTAssertTrue(arrival.exists)
        capture("11-Turn guidance")

        openDashboard(in: app)
        XCTAssertTrue(dashboardStatus(in: app).waitForExistence(timeout: 5))
        app.buttons["navigation.dashboardDone"].tap()
        XCTAssertTrue(app.staticTexts["navigation.maneuver"].waitForExistence(timeout: 5))

        // Voice lives in More while guiding; the trip bar has no voice key.
        XCTAssertFalse(app.buttons["navigation.voice"].exists, "The trip bar still has a voice key")
        openMore("Voice", in: app)
        let alertsOnly = app.buttons["Alerts only"].firstMatch
        XCTAssertTrue(alertsOnly.waitForExistence(timeout: 5), "More > Voice has no Alerts only")
        alertsOnly.tap()
        XCTAssertTrue(app.staticTexts["navigation.maneuver"].waitForExistence(timeout: 5))

        openMore("Report", in: app)
        let report = app.buttons["navigation.reportHazard"]
        XCTAssertTrue(report.waitForExistence(timeout: 5))
        report.tap()
        let alerts = app.buttons["navigation.alerts"]
        XCTAssertTrue(alerts.waitForExistence(timeout: 5))
        alerts.tap()
        XCTAssertTrue(app.staticTexts["On this iPhone"].waitForExistence(timeout: 5))
        capture("12-Alert sources")
        app.buttons["navigation.sheetDone"].tap()

        XCTAssertTrue(openTripControls(app))
        app.buttons["navigation.end"].tap()
        app.buttons["End navigation"].tap()
        XCTAssertTrue(search.waitForExistence(timeout: 6))
    }

    func testSatelliteMapAndSourcesInDarkAppearance() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-RedlineNavigationFixture", "-RedlineDark"]
        app.launch()

        let layers = app.buttons["navigation.layers"]
        XCTAssertTrue(layers.waitForExistence(timeout: 8))
        // The style persists, and an earlier test may leave Satellite chosen. Tapping the checked option
        // is a no-op that does not always close the menu, so start from Standard: each tap is a real change.
        if layers.value as? String == "Satellite" { chooseStyle("Standard", with: layers, in: app) }
        chooseStyle("Satellite", with: layers, in: app)

        app.buttons["navigation.speedLimit"].tap()
        XCTAssertTrue(app.navigationBars["Sources and coverage"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Posted limit"].exists)
        capture("14-Posted limit coverage")
        let limits = app.switches["navigation.limitLookup"]
        XCTAssertTrue(limits.exists)
        limits.coordinate(withNormalizedOffset: CGVector(dx: 0.90, dy: 0.5)).tap()
        XCTAssertEqual(limits.value as? String, "0")
        let unknown = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@ AND label CONTAINS %@", "Posted limit", "Unavailable")).firstMatch
        XCTAssertTrue(unknown.waitForExistence(timeout: 4))
        XCTAssertEqual(app.switches["navigation.liveAlerts"].value as? String, "1")
        app.buttons["navigation.sheetDone"].tap()
        capture("13-Dark 3D satellite navigation")
    }

    /// Picks a map style from the Layers menu and checks the menu closes on the new style.
    private func chooseStyle(_ name: String, with layers: XCUIElement, in app: XCUIApplication) {
        layers.tap()
        let option = app.buttons[name]
        XCTAssertTrue(option.waitForExistence(timeout: 5))
        XCTAssertFalse(app.sliders["Map pitch"].exists)
        option.tap()
        XCTAssertTrue(option.waitForNonExistence(timeout: 5), "The Layers menu stayed open after choosing \(name)")
        XCTAssertEqual(layers.value as? String, name)
    }

    private func openDashboard(in app: XCUIApplication) {
        openMore("Dashboard", in: app)
    }

    /// Picks an entry from the Map tab's More menu.
    private func openMore(_ entry: String, in app: XCUIApplication) {
        let more = app.buttons["navigation.more"]
        XCTAssertTrue(more.waitForExistence(timeout: 10))
        more.tap()
        let item = app.buttons[entry].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 5), "More has no \(entry) entry")
        item.tap()
    }

    private func fix(_ latitude: Double, speed: Double = 12) -> XCUILocation {
        XCUILocation(location: CLLocation(coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: -87.62793),
                                          altitude: 184, horizontalAccuracy: 6, verticalAccuracy: 4,
                                          course: 0, courseAccuracy: 2, speed: speed, speedAccuracy: 1, timestamp: Date()))
    }

    /// The Dashboard's status line, present whenever the Dashboard is open.
    private func dashboardStatus(in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: "drive.status").firstMatch
    }

    /// Share of a screenshot's pixels that pass `test`, read from a 64 by 64 reduction of the image.
    private func share(of screenshot: XCUIScreenshot, passing test: (Int, Int, Int) -> Bool) -> Double {
        guard let image = screenshot.image.cgImage else { return 0 }
        let side = 64
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: side, height: side,
                                          bitsPerComponent: 8, bytesPerRow: side * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return 0 }
        var passing = 0
        for index in stride(from: 0, to: pixels.count, by: 4) {
            if test(Int(pixels[index]), Int(pixels[index + 1]), Int(pixels[index + 2])) { passing += 1 }
        }
        return Double(passing) / Double(side * side)
    }
}
