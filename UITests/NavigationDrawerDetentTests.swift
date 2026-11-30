import CoreLocation
import UIKit
import XCTest

/// The idle drawer on the rendered app: Search rests low, a swipe opens Your places, and neither opening
/// nor closing it moves the map. Uses the synthetic navigation fixture and a synthetic fix only.
@MainActor
final class NavigationDrawerDetentTests: XCTestCase {
    func testSwipeAndTapOpenThePlacesDrawerWithoutMovingTheMap() throws {
        continueAfterFailure = true  // Report every layout check in one run.
        defer { XCUIDevice.shared.location = nil }
        for large in [false, true] {
            XCUIDevice.shared.location = XCUILocation(location: CLLocation(
                coordinate: CLLocationCoordinate2D(latitude: 41.88188, longitude: -87.62793), altitude: 180,
                horizontalAccuracy: 5, verticalAccuracy: 4, course: 0, courseAccuracy: 2, speed: 0, speedAccuracy: 1,
                timestamp: Date()))
            let app = XCUIApplication()
            app.launchArguments = ["-RedlineNavigationFixture"]
                + (large ? ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] : [])
            app.launch()
            let field = app.textFields["navigation.searchField"]
            XCTAssertTrue(field.waitForExistence(timeout: 12))
            let drawer = app.descendants(matching: .any).matching(identifier: "navigation.discoveryDrawer").firstMatch
            let handle = app.buttons["navigation.drawerHandle"]
            let manage = app.buttons["navigation.saved"]
            XCTAssertTrue(drawer.exists)
            XCTAssertFalse(manage.exists, "Search rests alone at the compact detent")
            XCTAssertGreaterThan(field.frame.midY, app.frame.midY, "Search rests in the lower half")
            let resting = drawer.frame
            // The drawer is one container: its own frame, with Search and the handle inside it.
            XCTAssertTrue(resting.insetBy(dx: -1, dy: -1).contains(field.frame))
            XCTAssertTrue(resting.insetBy(dx: -1, dy: -1).contains(handle.frame))
            let marker = app.descendants(matching: .any)
                .matching(NSPredicate(format: "identifier == %@ OR label == %@", "navigation.marker", "Your location"))
                .firstMatch
            let carBefore = try requireSettled(marker, in: app, drawer: drawer, "before opening the drawer")
            capture(large ? "Drawer compact XXXL" : "Drawer compact")

            // Drag up from the handle the way a finger does: a real press-and-drag well past the handle's own
            // 44pt, so the gesture is judged on its travel and not on XCTest's short element swipe.
            drag(handle, by: -220)
            XCTAssertTrue(manage.waitForExistence(timeout: 4), "A swipe up did not open Your places")
            let risen = NSPredicate { _, _ in drawer.frame.minY < resting.minY - 80 }
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: risen, object: nil)], timeout: 3), .completed,
                           "The drawer did not rise")
            XCTAssertLessThan(field.frame.minY - drawer.frame.minY, 120, "Search left the drawer's top edge")
            let carAfter = try requireSettled(marker, in: app, drawer: drawer, "with the drawer open")
            XCTAssertEqual(carAfter.x, carBefore.x, accuracy: 2, "Opening the drawer moved the map")
            XCTAssertEqual(carAfter.y, carBefore.y, accuracy: 2, "Opening the drawer moved the map")
            capture(large ? "Drawer open XXXL" : "Drawer open")

            // Drag down closes it again, back to the same resting frame.
            drag(handle, by: 220)
            XCTAssertTrue(manage.waitForNonExistence(timeout: 4), "A swipe down did not close Your places")
            let back = NSPredicate { _, _ in abs(drawer.frame.minY - resting.minY) <= 2 }
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: back, object: nil)], timeout: 3), .completed,
                           "The closed drawer rests at \(drawer.frame.minY), not \(resting.minY)")

            // The tap path and the VoiceOver value still work without a drag.
            handle.tap()
            XCTAssertTrue(manage.waitForExistence(timeout: 4))
            XCTAssertEqual(handle.value as? String, "Half height")
            handle.tap()
            XCTAssertTrue(manage.waitForNonExistence(timeout: 4))
            XCTAssertEqual(handle.value as? String, "Collapsed")
            app.terminate()
        }
    }

    /// Presses the element's centre and drags it vertically by `distance` points at a finger's pace.
    private func drag(_ element: XCUIElement, by distance: CGFloat) {
        let start = element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let end = start.withOffset(CGVector(dx: 0, dy: distance))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .default, thenHoldForDuration: 0.05)
    }

    private func settled(_ marker: XCUIElement) -> CGPoint? {
        var last: CGPoint?
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            Thread.sleep(forTimeInterval: 0.3)
            guard marker.exists, marker.frame.width > 0 else { last = nil; continue }
            let now = CGPoint(x: marker.frame.midX, y: marker.frame.midY)
            if let last, abs(now.x - last.x) <= 1, abs(now.y - last.y) <= 1 { return now }
            last = now
        }
        return nil
    }

    /// The fixture car's settled centre. A missing or still-moving marker fails the test, with the element
    /// tree, the marker and drawer geometry and a screenshot attached, instead of skipping the map check.
    private func requireSettled(_ marker: XCUIElement, in app: XCUIApplication, drawer: XCUIElement,
                                _ moment: String) throws -> CGPoint {
        if let point = settled(marker) { return point }
        let markerFrame = marker.exists ? "\(marker.frame)" : "missing"
        let drawerFrame = drawer.exists ? "\(drawer.frame)" : "missing"
        let geometry = "marker \(markerFrame); drawer \(drawerFrame); window \(app.frame)"
        let tree = XCTAttachment(string: geometry + "\n\n" + app.debugDescription)
        tree.name = "Marker not settled \(moment)"
        tree.lifetime = .keepAlways
        add(tree)
        capture("Marker not settled \(moment)")
        return try XCTUnwrap(nil as CGPoint?, "The fixture car marker did not settle \(moment): \(geometry)")
    }

    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
