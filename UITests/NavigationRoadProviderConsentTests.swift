import CoreGraphics
import XCTest

@MainActor
final class NavigationRoadProviderConsentTests: XCTestCase {
    func testAlternateServerStartsOffAndRequiresDisclosureConfirmation() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-RedlineNavigationFixture", "-navigation.alternateRoadServer.v1", "NO"]
        app.launch()
        let coverage = app.buttons["navigation.speedLimit"]
        XCTAssertTrue(coverage.waitForExistence(timeout: 12))
        coverage.tap()
        let alternate = app.switches["navigation.alternateRoadServer"]
        for _ in 0..<4 where !alternate.isHittable { app.swipeUp() }
        XCTAssertTrue(alternate.waitForExistence(timeout: 5))
        XCTAssertEqual(alternate.value as? String, "0")
        let disclosure = app.staticTexts["navigation.alternateRoadDisclosure"]
        XCTAssertTrue(disclosure.exists)
        XCTAssertTrue(disclosure.label.contains("VK Maps in Russia"))
        XCTAssertTrue(disclosure.label.contains("rounded nearby map window"))
        capture("28-Alternate road server disclosure, default off")

        alternate.coordinate(withNormalizedOffset: CGVector(dx: 0.90, dy: 0.5)).tap()
        let confirmation = app.alerts["Use VK Maps road data?"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 4))
        let disclosureText = confirmation.staticTexts
            .matching(NSPredicate(format: "label == %@", NavigationRoadDisclosure.text)).firstMatch
        XCTAssertTrue(disclosureText.exists)
        XCTAssertEqual(disclosureText.label, NavigationRoadDisclosure.text)
        capture("29-Alternate road server explicit consent")
        confirmation.buttons["Cancel"].tap()
        XCTAssertTrue(confirmation.waitForNonExistence(timeout: 4))
        XCTAssertEqual(alternate.value as? String, "0")
        alternate.coordinate(withNormalizedOffset: CGVector(dx: 0.90, dy: 0.5)).tap()
        XCTAssertTrue(confirmation.waitForExistence(timeout: 4))
        confirmation.buttons["Enable alternate server"].tap()
        XCTAssertTrue(confirmation.waitForNonExistence(timeout: 4))
        XCTAssertEqual(alternate.value as? String, "1")
        alternate.coordinate(withNormalizedOffset: CGVector(dx: 0.90, dy: 0.5)).tap()
        XCTAssertEqual(alternate.value as? String, "0")
    }

    private func capture(_ name: String) {
        let image = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        image.name = name
        image.lifetime = .keepAlways
        add(image)
    }
}

private enum NavigationRoadDisclosure {
    static let text = "VK Maps in Russia receives the same rounded nearby map window, your connection IP address and Redline's project User-Agent. Your trips, personal reports and credentials are not sent."
}
