import AVFoundation
import XCTest
@testable import Redline

final class NavigationVoiceTests: XCTestCase {
    func testStreetWordsAreSpelledOut() {
        XCTAssertEqual(VoiceChoice.spoken("Turn right onto N Main St"), "Turn right onto North Main Street")
        XCTAssertEqual(VoiceChoice.spoken("Turn left onto Oak Ave, then merge"), "Turn left onto Oak Avenue, then merge")
        XCTAssertEqual(VoiceChoice.spoken("Continue on Elm Dr."), "Continue on Elm Drive.")
        XCTAssertEqual(VoiceChoice.spoken("Keep right toward SE 14th Pkwy"), "Keep right toward Southeast 14th Parkway")
    }

    func testNamesStayNames() {
        XCTAssertEqual(VoiceChoice.spoken("Exit toward St Louis"), "Exit toward Saint Louis")
        XCTAssertEqual(VoiceChoice.spoken("Turn onto Dr Martin Luther King Jr Blvd"), "Turn onto Doctor Martin Luther King Junior Boulevard")
        XCTAssertEqual(VoiceChoice.spoken("You have arrived."), "You have arrived.")
    }

    func testRouteNumbers() {
        XCTAssertEqual(VoiceChoice.spoken("Merge onto I-35 N"), "Merge onto I 35 North")
        XCTAssertEqual(VoiceChoice.spoken("Take US-75 S"), "Take U.S. 75 South")
    }

    func testBestVoiceIsNeverNovelty() {
        guard let best = VoiceChoice.best(language: "en-US") else { return }
        XCTAssertFalse(best.voiceTraits.contains(.isNoveltyVoice))
        XCTAssertFalse(best.voiceTraits.contains(.isPersonalVoice))
        for voice in VoiceChoice.choices(language: "en-US") where !voice.voiceTraits.contains(.isPersonalVoice) {
            XCTAssertGreaterThanOrEqual(best.quality.rawValue, voice.quality.rawValue, "\(voice.name) beats \(best.name)")
        }
    }

    func testMissingChosenVoiceFallsBackToBest() {
        let defaults = UserDefaults.standard
        let old = defaults.string(forKey: VoiceChoice.key)
        defer { defaults.set(old, forKey: VoiceChoice.key) }
        defaults.set("com.example.voice.gone", forKey: VoiceChoice.key)
        XCTAssertEqual(VoiceChoice.voice()?.identifier, VoiceChoice.best()?.identifier)
    }
}
