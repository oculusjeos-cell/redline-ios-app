import XCTest
import UIKit

/// Walks every main screen and prints a small JPEG of each into the test log, so a reviewer without the
/// result bundle can see the screens. Checks little: other tests own behaviour.
@MainActor
final class GalleryTests: XCTestCase {
    private func shot(_ name: String) {
        Thread.sleep(forTimeInterval: 0.8)
        let image = XCUIScreen.main.screenshot().image
        let width: CGFloat = 330
        let size = CGSize(width: width, height: (image.size.height / image.size.width * width).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let small = UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
        guard let data = small.jpegData(compressionQuality: 0.6) else { return }
        let text = data.base64EncodedString()
        print("GALLERY-BEGIN \(name)")
        var index = text.startIndex
        while index < text.endIndex {
            let end = text.index(index, offsetBy: 6000, limitedBy: text.endIndex) ?? text.endIndex
            print("GALLERY-DATA \(text[index..<end])")
            index = end
        }
        print("GALLERY-END \(name)")
    }

    private func dragSheet(_ app: XCUIApplication, toY y: CGFloat) {
        let title = app.staticTexts["Logbook"].firstMatch
        guard title.waitForExistence(timeout: 4) else { return }
        title.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: y)))
    }

    func testGallery() {
        for dark in [true, false] {
            let app = XCUIApplication()
            app.launchArguments = ["-RedlineFixture"] + (dark ? ["-RedlineDark"] : [])
            app.launch()
            let mode = dark ? "dark" : "light"
            XCTAssertTrue(app.tabBars.buttons["Map"].waitForExistence(timeout: 12))
            shot("\(mode) 01 map")
            app.tabBars.buttons["Trips"].tap()
            _ = app.staticTexts["Logbook"].waitForExistence(timeout: 6)
            shot("\(mode) 02 logbook rest")
            dragSheet(app, toY: 0.92)
            shot("\(mode) 03 logbook collapsed")
            dragSheet(app, toY: 0.05)
            shot("\(mode) 04 logbook open")
            app.buttons["trips.section.Places"].tap()
            shot("\(mode) 05 logbook places")
            app.buttons["trips.section.History"].tap()
            let place = app.descendants(matching: .any).matching(identifier: "trips.place").firstMatch
            if place.waitForExistence(timeout: 4) {
                place.tap()
                shot("\(mode) 06 place trips")
                let row = app.descendants(matching: .any).matching(identifier: "trip.row").firstMatch
                if row.waitForExistence(timeout: 4) {
                    row.tap()
                    _ = app.buttons["trip.export"].waitForExistence(timeout: 5)
                    shot("\(mode) 07 trip detail")
                    app.swipeUp()
                    shot("\(mode) 08 trip detail lower")
                }
            }
            app.tabBars.buttons["Stats"].tap()
            shot("\(mode) 09 stats")
            app.swipeUp()
            shot("\(mode) 10 stats lower")
            app.tabBars.buttons["Garage"].tap()
            shot("\(mode) 11 garage empty")
            let add = app.buttons["garage.add"]
            if add.waitForExistence(timeout: 4) {
                add.tap()
                let name = app.textFields["garage.editor.name"]
                if name.waitForExistence(timeout: 4) {
                    shot("\(mode) 12 garage editor")
                    name.tap()
                    name.typeText("328i")
                    app.buttons["garage.editor.save"].tap()
                    _ = name.waitForNonExistence(timeout: 4)
                    shot("\(mode) 13 garage car")
                    app.swipeUp()
                    shot("\(mode) 14 garage lower")
                    app.swipeUp()
                    shot("\(mode) 15 garage bottom")
                }
            }
            app.tabBars.buttons["Settings"].tap()
            shot("\(mode) 16 settings")
            app.swipeUp()
            shot("\(mode) 17 settings lower")
            app.terminate()
        }

        // The Map tab with a place and its routes, and guidance.
        let app = XCUIApplication()
        app.launchArguments = ["-RedlineNavigationFixture", "-RedlineDark"]
        app.launch()
        let search = app.textFields["navigation.searchField"]
        XCTAssertTrue(search.waitForExistence(timeout: 12))
        shot("nav 18 live map")
        search.tap()
        let field = app.textFields["navigation.searchField"]
        if field.waitForExistence(timeout: 6) {
            field.tap()
            field.typeText("Millennium Park")
            shot("nav 19 search")
            let destination = app.buttons["navigation.destination.Millennium Park"]
            if destination.waitForExistence(timeout: 8) {
                destination.tap()
                _ = app.descendants(matching: .any).matching(identifier: "place.name").firstMatch.waitForExistence(timeout: 8)
                shot("nav 20 place card")
                let directions = app.buttons["place.directions"]
                if directions.waitForExistence(timeout: 4) { directions.tap() }
                let start = app.buttons["navigation.start"]
                if start.waitForExistence(timeout: 10) {
                    shot("nav 21 routes")
                    start.tap()
                    Thread.sleep(forTimeInterval: 2)
                    shot("nav 22 guidance")
                    if openTripControls(app) { shot("nav 23 trip controls") }
                }
            }
        }
    }
}
