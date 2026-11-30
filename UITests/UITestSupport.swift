import XCTest

/// Helpers every UI test shares.
@MainActor
extension XCTestCase {
    /// Keeps a screenshot of the whole screen with the test's results.
    func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// Polls until `condition` holds, so a check or capture sees a settled screen and not the frame at touch up.
    func settles(within timeout: TimeInterval = 8, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            if condition() { return true }
            if Date() >= deadline { return false }
            Thread.sleep(forTimeInterval: 0.2)
        }
    }
}
