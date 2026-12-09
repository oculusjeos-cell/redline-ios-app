import UIKit
import XCTest

@MainActor
final class NavigationPolishNextTests: XCTestCase {
    func testNamedEndpointsKeepTheirAddressReadableAtUsualAndLargeType() {
        continueAfterFailure = false
        for large in [false, true] {
            let app = XCUIApplication()
            app.launchArguments = ["-RedlineFixture", "-RedlineEndpointNameFixture"]
            if large { app.launchArguments += ["-RedlineDark", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
            app.launch()
            XCTAssertTrue(app.tabBars.buttons["Trips"].waitForExistence(timeout: 12))
            app.tabBars.buttons["Trips"].tap()
            openFirstPlace(in: app)
            let row = app.descendants(matching: .any).matching(identifier: "trip.row").firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 6)); row.tap()
            // The endpoint is intentionally one coherent VoiceOver element.
            let endpoint = app.descendants(matching: .any).matching(NSPredicate(
                format: "label CONTAINS %@ AND label CONTAINS %@", "Fixture start place", "Union Station, Chicago")).firstMatch
            XCTAssertTrue(endpoint.waitForExistence(timeout: 5))
            let viewport = bringEndpointFullyIntoView(endpoint, in: app)
            XCTAssertTrue(endpoint.isHittable)
            XCTAssertGreaterThan(endpoint.frame.height, 30)
            capture(large ? "Polish named endpoint dark large type" : "Polish named endpoint light usual type")
            XCTAssertTrue(viewport.contains(endpoint.frame), "The entire name/address row must fit clear of the navigation and tab bars")
            app.terminate()
        }
    }

    func testHeaderOrderLayersAndStatsAtUsualAndLargeType() {
        continueAfterFailure = true  // Report every layout check in one run.
        for large in [false, true] {
            let app = XCUIApplication()
            app.launchArguments = ["-RedlineNavigationFixture", "-navigation.map.traffic", "NO"]
            if large {
                app.launchArguments += ["-RedlineDark", "-RedlineConnectedHUDTest", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
            }
            app.launch()
            let search = app.textFields["navigation.searchField"]
            let layers = app.buttons["navigation.layers"]
            let more = app.buttons["navigation.more"]
            XCTAssertTrue(search.waitForExistence(timeout: 12))
            XCTAssertTrue(layers.isHittable)
            XCTAssertTrue(more.isHittable)
            XCTAssertGreaterThanOrEqual(search.frame.width, 44)
            XCTAssertGreaterThanOrEqual(layers.frame.width, 44)
            XCTAssertGreaterThanOrEqual(more.frame.width, 44)
            let follow = app.buttons["navigation.follow"]
            XCTAssertLessThanOrEqual(layers.frame.maxY, follow.frame.minY + 1)
            XCTAssertEqual(layers.frame.midX, follow.frame.midX, accuracy: 2)
            XCTAssertLessThan(layers.frame.midX, app.frame.midX)
            XCTAssertGreaterThan(search.frame.midY, app.frame.midY)
            XCTAssertTrue(app.frame.contains(search.frame))
            XCTAssertTrue(app.frame.contains(more.frame))
            XCTAssertFalse(app.buttons["navigation.saved"].exists, "No standalone Saved control on the idle map")
            let speed = app.descendants(matching: .any).matching(identifier: "navigation.speed").firstMatch
            if large {
                XCTAssertTrue(speed.exists)
                XCTAssertGreaterThanOrEqual(speed.frame.width, 44)
                XCTAssertGreaterThan(speed.frame.height, 44)
                XCTAssertTrue(app.frame.contains(speed.frame))
                XCTAssertTrue((speed.value as? String ?? "").contains("miles per hour"))
                XCTAssertTrue(hasRenderedNeedle(speed), "Connected HUD must retain the visible working needle and real speed digits")
            } else { XCTAssertFalse(speed.exists, "An unknown vehicle connection must not claim a connected-car speed HUD") }
            capture(large ? "Polish header dark large type" : "Polish header light usual type")
            let layout = XCTAttachment(string: "screen=\(app.frame) search=\(search.frame) layers=\(layers.frame) more=\(more.frame)")
            layout.name = large ? "Header bounds large type" : "Header bounds usual type"
            layout.lifetime = .keepAlways
            add(layout)
            // The style persists across launches. Choose the one not in use, since tapping the checked
            // option is a no-op that does not always close the menu.
            let style = layers.value as? String == "Satellite" ? "Standard" : "Satellite"
            layers.tap()
            let option = app.buttons[style]
            XCTAssertTrue(option.waitForExistence(timeout: 4))
            XCTAssertFalse(app.sliders["Map pitch"].exists)
            option.tap()
            XCTAssertTrue(option.waitForNonExistence(timeout: 4), "The Layers menu stayed open after choosing \(style)")
            XCTAssertEqual(layers.value as? String, style)
            app.buttons["navigation.drawerHandle"].tap()
            XCTAssertTrue(app.buttons["navigation.saved"].waitForExistence(timeout: 4))
            capture(large ? "Places expanded dark large type" : "Places expanded usual type")
            search.tap()
            search.typeText("q")
            let inline = app.descendants(matching: .any).matching(identifier: "navigation.inlineResults").firstMatch
            XCTAssertTrue(inline.waitForExistence(timeout: 5))
            if !large {
                // The panel is one container element carrying the identifier (it once fell through to the hint
                // text alone). Judge every element that carries it: none may be panel-sized, and the panel itself
                // must keep the one-line hint's height.
                let tagged = app.descendants(matching: .any).matching(identifier: "navigation.inlineResults")
                let compact = NSPredicate { _, _ in
                    let all = tagged.allElementsBoundByIndex.map { $0.frame.height }
                    return !all.isEmpty && all.allSatisfy { $0 < 200 } && all.contains { $0 > 40 }
                }
                let shrank = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: compact, object: nil)], timeout: 5)
                let frames = tagged.allElementsBoundByIndex.map { "\($0.elementType.rawValue) \($0.frame)" }.joined(separator: "\n")
                let record = XCTAttachment(string: frames + "\n\n" + app.debugDescription)
                record.name = "Inline results frames"
                record.lifetime = .keepAlways
                add(record)
                XCTAssertEqual(shrank, .completed, "The one-line hint must shrink rather than reserve a full suggestions panel: \(frames)")
            }
            let keyboard = app.keyboards.firstMatch
            XCTAssertTrue(keyboard.exists)
            XCTAssertLessThanOrEqual(inline.frame.maxY, keyboard.frame.minY + 1)
            capture(large ? "Polish anchored hint large type keyboard" : "Polish compact anchored hint keyboard")
            app.buttons["Clear search"].tap()
            app.buttons["Close search"].tap()
            app.tabBars.buttons["Stats"].tap()
            let time = app.descendants(matching: .any).matching(identifier: "stats.movingTime").firstMatch
            bringFullyIntoView(time, in: app)
            XCTAssertTrue(time.waitForExistence(timeout: 6))
            XCTAssertTrue((time.value as? String ?? time.label).contains("min"))
            XCTAssertGreaterThan(time.frame.height, 12)
            XCTAssertTrue(app.frame.insetBy(dx: 0, dy: 100).contains(time.frame), "The complete duration must clear the floating tab bar")
            capture(large ? "Polish Stats dark large type" : "Polish Stats light usual type")
            app.tabBars.buttons["Settings"].tap()
            XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
            let location = app.descendants(matching: .any).matching(identifier: "settings.readiness.Location").firstMatch
            bringFullyIntoView(location, in: app)
            XCTAssertTrue(app.frame.insetBy(dx: 0, dy: 100).contains(location.frame))
            capture(large ? "Polish Settings dark large type" : "Polish Settings light usual type")
            if large {
                for title in ["Location accuracy", "Motion & Fitness"] {
                    let check = app.descendants(matching: .any).matching(identifier: "settings.readiness.\(title)").firstMatch
                    bringFullyIntoView(check, in: app)
                    XCTAssertTrue(check.exists)
                    XCTAssertTrue(app.frame.insetBy(dx: 0, dy: 100).contains(check.frame))
                    XCTAssertFalse((check.value as? String ?? "").isEmpty)
                    capture("Polish Settings complete \(title) large type")
                }
            }
            app.terminate()
        }
    }

    func testAtlasNamedVisitsHideAndRestoreAcrossRelaunch() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-RedlineFixture", "-RedlineAtlasFixture"]
        app.launch()
        openAtlas(app)
        // Clean up only a prior run's synthetic place suppression, through the product's own action.
        if app.buttons["atlas.restorePlaces"].exists { app.buttons["atlas.restorePlaces"].tap() }
        let place = app.buttons["atlas.place"].firstMatch
        bringFullyIntoView(place, in: app)
        XCTAssertTrue(place.waitForExistence(timeout: 6))
        XCTAssertTrue(place.label.contains("Local market"))
        XCTAssertTrue(place.label.contains("2 visits"))
        XCTAssertFalse(place.label.contains("41.88188"))
        XCTAssertTrue(app.frame.insetBy(dx: 0, dy: 100).contains(place.frame))
        capture("Polish Atlas named genuine visits")
        // The context menu can need a longer hold on a newer simulator; hold again once if it did not open.
        let findName = app.buttons["Find name with Apple"]
        place.press(forDuration: 1.0)
        if !findName.waitForExistence(timeout: 3) { place.press(forDuration: 1.5) }
        XCTAssertTrue(findName.waitForExistence(timeout: 4), "The place's menu did not open")
        findName.tap()
        let disclosureText = "This sends this place's location to Apple's geocoding service. No trip or route is sent. The returned address is cached on this iPhone."
        let disclosure = app.staticTexts.matching(NSPredicate(format: "label == %@", disclosureText)).firstMatch
        XCTAssertTrue(disclosure.waitForExistence(timeout: 4))
        XCTAssertEqual(disclosure.label, disclosureText)
        capture("Polish Atlas explicit Apple name disclosure")
        let cancel = app.buttons["Cancel"]
        if cancel.exists {
            cancel.tap()
        } else {
            // Native popover confirmation dialogs use an outside tap instead of a Cancel button.
            let popover = app.popovers.firstMatch
            XCTAssertTrue(popover.waitForExistence(timeout: 4))
            let outside = CGPoint(x: app.frame.minX + 8, y: app.frame.midY)
            XCTAssertTrue(app.frame.contains(outside))
            XCTAssertFalse(popover.frame.contains(outside))
            app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: outside.x - app.frame.minX, dy: outside.y - app.frame.minY)).tap()
        }
        XCTAssertTrue(disclosure.waitForNonExistence(timeout: 4))
        XCTAssertTrue(place.waitForExistence(timeout: 4))
        XCTAssertTrue(place.label.contains("2 visits"))
        capture("Polish Atlas name lookup dismissed")
        place.swipeLeft()
        let hide = app.buttons["Hide"].firstMatch
        XCTAssertTrue(hide.waitForExistence(timeout: 4))
        hide.tap()
        XCTAssertTrue(place.waitForNonExistence(timeout: 5))
        app.terminate()
        app.launch()
        openAtlas(app)
        XCTAssertTrue(app.buttons["atlas.restorePlaces"].waitForExistence(timeout: 6))
        XCTAssertFalse(app.buttons["atlas.place"].firstMatch.exists)
        app.buttons["atlas.restorePlaces"].tap()
        bringFullyIntoView(place, in: app)
        XCTAssertTrue(place.waitForExistence(timeout: 5))
        XCTAssertTrue(place.label.contains("2 visits"))
        XCTAssertTrue(app.frame.insetBy(dx: 0, dy: 100).contains(place.frame))
        capture("Polish Atlas restored without deleting trip")
        app.buttons["trips.section.History"].tap()
        raiseLogbook(in: app)
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "trips.place").firstMatch.waitForExistence(timeout: 5))
    }

    /// Atlas lives in the Trips logbook now: its places are the Places section under the map.
    private func openAtlas(_ app: XCUIApplication) {
        XCTAssertTrue(app.tabBars.buttons["Trips"].waitForExistence(timeout: 12))
        app.tabBars.buttons["Trips"].tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "atlas.map").firstMatch.waitForExistence(timeout: 8))
        let places = app.buttons["trips.section.Places"]
        XCTAssertTrue(places.waitForExistence(timeout: 5))
        places.tap()
    }
    private func bringEndpointFullyIntoView(_ element: XCUIElement, in app: XCUIApplication) -> CGRect {
        let screen = app.frame
        let navigation = app.navigationBars.firstMatch.frame
        let tabs = app.tabBars.firstMatch.frame
        let top = max(screen.minY, navigation.maxY) + 8
        let bottom = min(screen.maxY, tabs.minY) - 8
        let viewport = CGRect(x: screen.minX, y: top, width: screen.width, height: bottom - top)
        var progress = ["screen=\(screen) navigation=\(navigation) tabs=\(tabs) viewport=\(viewport)"]
        // The old fixed 227 pt drag repeatedly overshot in the actual run46239077273 movie. Move only the
        // missing distance (bounded to 90 pt), then read the settled row again. No partial row is accepted.
        for attempt in 0..<12 {
            guard let frame = try? element.snapshot().frame else { break }
            progress.append("step \(attempt): row=\(frame) contained=\(viewport.contains(frame))")
            if viewport.contains(frame) { break }
            guard !frame.isEmpty, frame.height <= viewport.height, frame.width <= viewport.width else { break }
            let missing = frame.minY < viewport.minY ? viewport.minY - frame.minY + 12 : viewport.maxY - frame.maxY - 12
            let travel = max(-90, min(90, missing))
            let start = app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: screen.width * 0.94, dy: viewport.midY - screen.minY))
            let end = start.withOffset(CGVector(dx: 0, dy: travel))
            start.press(forDuration: 0.05, thenDragTo: end)
        }
        progress.append("final row=\(element.frame) contained=\(viewport.contains(element.frame))")
        let bounds = XCTAttachment(string: progress.joined(separator: "\n"))
        bounds.name = "Endpoint full-row viewport and scroll progress"
        bounds.lifetime = .keepAlways
        add(bounds)
        return viewport
    }
    private func bringFullyIntoView(_ element: XCUIElement, in app: XCUIApplication) {
        let viewport = app.frame.insetBy(dx: 0, dy: 100)
        for _ in 0..<10 {
            if element.exists && viewport.contains(element.frame) { return }
            let up = !element.exists || element.frame.maxY > viewport.maxY
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: up ? 0.72 : 0.38))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: up ? 0.46 : 0.64))
            start.press(forDuration: 0.05, thenDragTo: end)
        }
    }
    private func hasRenderedNeedle(_ element: XCUIElement) -> Bool {
        guard let image = element.screenshot().image.cgImage,
              let data = NSMutableData(length: image.width * image.height * 4),
              let context = CGContext(data: data.mutableBytes, width: image.width, height: image.height,
                bitsPerComponent: 8, bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let bytes = data.bytes.assumingMemoryBound(to: UInt8.self)
        var count = 0
        for pixel in 0..<(image.width * image.height) {
            let offset = pixel * 4
            let red = Int(bytes[offset]), green = Int(bytes[offset + 1]), blue = Int(bytes[offset + 2])
            if red > 150 && red > green * 3 / 2 && red > blue * 3 / 2 { count += 1 }
        }
        return count > 5
    }
}
