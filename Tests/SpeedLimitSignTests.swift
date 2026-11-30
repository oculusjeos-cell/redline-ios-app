import CoreLocation
import XCTest
@testable import Redline

/// The map's SPEED LIMIT sign only ever carries a posted US limit in mph. Raw tag text, a Florida DOT inventory
/// reference and values no US sign could show give no sign at all.
final class SpeedLimitSignTests: XCTestCase {
    private func limit(_ tags: [String: String], source: PostedRoadData.Road.Source = .openStreetMap) -> PostedSpeedLimit? {
        PostedRoadData.Road(id: 1, tags: tags, geometry: NavigationLine([
            .init(latitude: 30, longitude: -84), .init(latitude: 30.002, longitude: -84)
        ]), source: source).limit(forward: true)
    }

    func testNonNumericTagsGiveNoLimitAndNoSign() {
        let bad = ["none", "signals", "walk", "variable", "R.ref", "US:urban", "US:FL:urban", "", "   ", "mph", "nan mph",
                   "inf", "-25 mph", "0", "0 mph", "999 mph", "35 knots", "35 mph;45 mph", "35-45 mph", "ref", "FDOT REF"]
        for raw in bad {
            let value = limit(["maxspeed": raw])
            XCTAssertNil(value, "maxspeed \"\(raw)\" gave \(String(describing: value))")
            XCTAssertNil(value?.signMPH, "maxspeed \"\(raw)\" drew a sign")
        }
        XCTAssertNil(limit([:]), "A road with no maxspeed gave a limit")
        XCTAssertNil(limit(["ref": "SR 61", "name": "R.ref"]), "A road ref leaked into the limit")
    }

    func testPostedMilesPerHourGiveTheSign() {
        for (raw, mph) in [("35 mph", 35), ("35mph", 35), ("45 MPH", 45), (" 25 mph ", 25), ("70 mph", 70), ("85 mph", 85)] {
            let value = limit(["maxspeed": raw])
            XCTAssertEqual(value?.mph, mph, "maxspeed \"\(raw)\"")
            XCTAssertEqual(value?.signMPH, mph, "maxspeed \"\(raw)\" sign")
        }
    }

    func testKilometreValuesConvertAndOnlyWholeUSLimitsBecomeASign() {
        // 56 km/h is 34.8 mph, posted as 35.
        XCTAssertEqual(limit(["maxspeed": "56 km/h"])?.signMPH, 35)
        // Unitless means km/h in OpenStreetMap: 50 km/h is 31 mph, which no US sign shows.
        let unitless = limit(["maxspeed": "50"])
        XCTAssertEqual(unitless?.mph, 31)
        XCTAssertNil(unitless?.signMPH)
        XCTAssertNil(limit(["maxspeed": "33 mph"])?.signMPH, "33 mph is not a posted US limit")
        XCTAssertNil(limit(["maxspeed": "90 mph"])?.signMPH, "No US limit is above 85 mph")
        XCTAssertNil(PostedSpeedLimit(mph: 0, source: "OpenStreetMap").signMPH)
    }

    func testInventoryReferenceNeverDrawsTheSign() {
        let reference = limit(["maxspeed": "30 mph"], source: .floridaDOT)
        XCTAssertEqual(reference?.mph, 30)
        XCTAssertEqual(reference?.isInventoryReference, true)
        XCTAssertNil(reference?.signMPH, "A Florida DOT inventory reference drew the posted limit sign")
    }
}
