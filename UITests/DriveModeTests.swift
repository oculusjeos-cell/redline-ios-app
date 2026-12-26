import CoreLocation
import XCTest

/// Drive mode: opens in landscape, plays sample music, shows the turn and gives the portrait app back.
@MainActor
final class DriveModeTests: XCTestCase {
    private let origin = CLLocationCoordinate2D(latitude: 41.88188, longitude: -87.62793)
    private var north = 0.0

    func testMusicAndPlaces() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-RedlineNavigationFixture"]
        app.launch()
        XCTAssertTrue(app.buttons["navigation.more"].waitForExistence(timeout: 15))
        app.buttons["navigation.more"].tap()
        app.buttons["Drive mode"].tap()
        let play = app.buttons["drive.playPause"]
        XCTAssertTrue(play.waitForExistence(timeout: 8))
        XCTAssertTrue(settles { app.windows.firstMatch.frame.width > app.windows.firstMatch.frame.height }, "Drive mode did not turn to landscape")
        XCTAssertEqual(play.label, "Play")
        Thread.sleep(forTimeInterval: 2)
        capture("shot-drive-1-idle")
        play.tap()
        XCTAssertTrue(settles { play.label == "Pause" })
        let song = app.staticTexts["drive.song"]
        let before = song.label
        app.buttons["drive.next"].tap()
        XCTAssertTrue(settles { song.label != before })
        app.buttons["drive.previous"].tap()
        XCTAssertTrue(settles { song.label == before })
        app.buttons["drive.lists"].tap()
        let list = app.buttons["drive.list.Late Drives"]
        XCTAssertTrue(list.waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 0.6)
        capture("shot-drive-2-playlists")
        list.tap()
        XCTAssertTrue(settles { song.exists && song.label == "Slow Orbit" })
        app.buttons["drive.like"].tap()
        XCTAssertTrue(settles { app.buttons["drive.like"].label == "Unlike" })
        capture("shot-drive-3-playing")

        app.buttons["drive.close"].tap()
        XCTAssertTrue(app.buttons["navigation.more"].waitForExistence(timeout: 8))
        XCTAssertTrue(settles { app.windows.firstMatch.frame.width < app.windows.firstMatch.frame.height }, "The app did not turn back to portrait")
        Thread.sleep(forTimeInterval: 1.5)
        capture("shot-drive-4-back")
    }

    func testGuidance() {
        continueAfterFailure = false
        defer { XCUIDevice.shared.location = nil }
        let app = XCUIApplication()
        app.launchArguments = ["-RedlineGuidanceFixture", "-RedlineHighwayFixture", "-RedlineMusicFixture"]
        send()
        app.launch()
        XCTAssertTrue(waits(35) { app.buttons["navigation.start"].exists }, "The fixture route was not laid")
        // Guidance needs a fix from the last few seconds, and the waiting above can outlast one.
        send()
        app.buttons["navigation.start"].tap()
        XCTAssertTrue(waits(12) { app.buttons["navigation.tripHandle"].exists || app.buttons["navigation.end"].exists }, "Guidance did not start")
        XCTAssertTrue(openTripControls(app))
        app.buttons["navigation.tripDriveMode"].tap()
        XCTAssertTrue(app.buttons["drive.playPause"].waitForExistence(timeout: 8))
        app.buttons["drive.playPause"].tap()
        for _ in 0..<8 { north += 11; send(); Thread.sleep(forTimeInterval: 0.5) }
        let turn = app.descendants(matching: .any).matching(identifier: "drive.turn").firstMatch
        XCTAssertTrue(waits(10) { turn.label.contains("Take exit 56") }, "Turn: \(turn.label)")
        capture("shot-drive-5-guidance")
        send()
        app.buttons["drive.trip"].tap()
        let end = app.buttons["drive.endRoute"]
        XCTAssertTrue(end.waitForExistence(timeout: 4))
        capture("shot-drive-6-trip-keys")
        end.tap()
        XCTAssertTrue(settles { !turn.exists }, "The route did not end")
        XCTAssertTrue(app.buttons["drive.playPause"].exists)
        app.buttons["drive.close"].tap()
        XCTAssertTrue(app.buttons["navigation.more"].waitForExistence(timeout: 8))
    }

    private func send() {
        let coordinate = CLLocationCoordinate2D(latitude: origin.latitude + north / 111_195, longitude: origin.longitude)
        XCUIDevice.shared.location = XCUILocation(location: CLLocation(
            coordinate: coordinate, altitude: 184, horizontalAccuracy: 5, verticalAccuracy: 4,
            course: 0, courseAccuracy: 2, speed: 12, speedAccuracy: 1, timestamp: Date()))
    }

    private func waits(_ timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            send()
            RunLoop.current.run(until: Date().addingTimeInterval(1))
        }
        return condition()
    }
}
