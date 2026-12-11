import MapKit
import UIKit
import XCTest
@testable import Redline

/// Follow and overview framing against the measured HUD, and how map pins share the screen. Sizes are
/// the guidance fixture's on a 402 by 874 pt phone: header to 182 pt, trip bar from 654 pt.
final class NavigationMapFramingTests: XCTestCase {
    private let height = 874.0
    private var focal: Double { height * NavigationMapFraming.fallbackFocalRatio }

    /// Where the car is drawn for a look-ahead fraction, from the top of the map view.
    private func carY(_ fraction: Double, pitch: Double = 54, offset: Double = 0) -> Double {
        height / 2 + offset + focal * tan(NavigationMapFraming.screenAngle(pitch: pitch, fraction: fraction))
    }

    func testScreenAngleAndFractionAreInverses() {
        for pitch in [0.0, 30, 54, 70] {
            for fraction in [-0.2, 0, 0.1, 0.2] {
                let angle = NavigationMapFraming.screenAngle(pitch: pitch, fraction: fraction)
                XCTAssertEqual(NavigationMapFraming.fraction(pitch: pitch, angle: angle), fraction, accuracy: 1e-9,
                               "pitch \(pitch), fraction \(fraction)")
            }
        }
        XCTAssertEqual(NavigationMapFraming.screenAngle(pitch: 54, fraction: 0), 0, accuracy: 1e-12)
    }

    func testMeasuredGuidanceDropGivesTheFallbackFocalLength() throws {
        // The guidance capture drew the car 213 pt below the centre with the 0.2 look-ahead at 54 degrees.
        let measured = try XCTUnwrap(NavigationMapFraming.focalLength(pitch: 54, fraction: 0.2, screenDrop: 213))
        XCTAssertEqual(measured / height, NavigationMapFraming.fallbackFocalRatio, accuracy: 0.05)
        XCTAssertNil(NavigationMapFraming.focalLength(pitch: 54, fraction: 0, screenDrop: 213), "No drop to measure")
        XCTAssertNil(NavigationMapFraming.focalLength(pitch: 54, fraction: 0.2, screenDrop: 1))
    }

    func testFollowKeepsItsUsualLookAheadWhenNothingCoversTheCar() {
        let none = NavigationMapFraming.followLookAhead(base: 0.2, pitch: 54, focal: focal, centerOffset: 0,
                                                        height: height, obstruction: MapObstruction())
        XCTAssertEqual(none, 0.2)
        // The idle drawer rests lower than the idle car, so free drive keeps its framing too.
        let idle = NavigationMapFraming.followLookAhead(base: 0.1, pitch: 54, focal: focal, centerOffset: 0, height: height,
                                                        obstruction: MapObstruction(top: 76, bottom: 228))
        XCTAssertEqual(idle, 0.1)
    }

    func testGuidanceCarClearsTheTripBar() {
        let bar = 654.0
        XCTAssertGreaterThan(carY(0.2) + NavigationMapFraming.markerRadius, bar, "The old framing hid the car under the bar")
        let obstruction = MapObstruction(top: 184, bottom: height - bar)
        let fraction = NavigationMapFraming.followLookAhead(base: 0.2, pitch: 54, focal: focal, centerOffset: 0,
                                                            height: height, obstruction: obstruction)
        XCTAssertLessThan(fraction, 0.2)
        XCTAssertGreaterThan(fraction, 0.1, "Only as much shorter as the bar needs")
        XCTAssertEqual(carY(fraction) + NavigationMapFraming.markerRadius + NavigationMapFraming.clearance, bar, accuracy: 0.01)
        // A measured centre offset moves the answer with it, so the car still clears the bar.
        let shifted = NavigationMapFraming.followLookAhead(base: 0.2, pitch: 54, focal: focal, centerOffset: 20,
                                                           height: height, obstruction: obstruction)
        XCTAssertEqual(carY(shifted, offset: 20) + NavigationMapFraming.markerRadius + NavigationMapFraming.clearance, bar,
                       accuracy: 0.01)
    }

    func testCrowdedLargeTextHudCentresTheCarInTheOpenBand() {
        // At the largest text sizes the header and the bar can leave less than a car's room between them.
        let obstruction = MapObstruction(top: 420, bottom: 427)
        let fraction = NavigationMapFraming.followLookAhead(base: 0.2, pitch: 54, focal: focal, centerOffset: 0,
                                                            height: height, obstruction: obstruction)
        XCTAssertEqual(carY(fraction), (420 + height - 427) / 2, accuracy: 0.01)
        XCTAssertGreaterThanOrEqual(fraction, -0.3)
    }

    func testObstructionIsMeasuredAgainstTheMapAndRoundedUp() {
        let map = CGRect(x: 0, y: 0, width: 402, height: 874)
        let measured = MapObstruction.measured(map: map, top: CGRect(x: 12, y: 60, width: 378, height: 72.2),
                                               bottom: CGRect(x: 12, y: 654.3, width: 378, height: 112),
                                               left: CGRect(x: 12, y: 500, width: 50.5, height: 142),
                                               right: CGRect(x: 324, y: 590, width: 66, height: 52))
        XCTAssertEqual(measured, MapObstruction(top: 136, left: 64, bottom: 220, right: 80))
        // A frame off the map or with no size says nothing about it.
        let ignored = MapObstruction.measured(map: map, top: .zero, bottom: CGRect(x: 0, y: 900, width: 402, height: 80),
                                              left: nil, right: CGRect(x: 324, y: 590, width: 0, height: 52))
        XCTAssertEqual(ignored, MapObstruction())
        // A map that starts lower on screen measures from its own top.
        let lower = MapObstruction.measured(map: map.offsetBy(dx: 0, dy: 40), top: CGRect(x: 12, y: 60, width: 378, height: 72),
                                            bottom: nil, left: nil, right: nil)
        XCTAssertEqual(lower.top, 92)
    }

    func testOverviewPaddingUsesTheHudPlusAMargin() throws {
        let safe = UIEdgeInsets(top: 62, left: 0, bottom: 34, right: 0)
        let phone = CGSize(width: 402, height: 874)
        // Guidance at the default text size, and the larger header and bar of the XXXL preview.
        let roomy = try XCTUnwrap(NavigationMapFraming.overviewPadding(MapObstruction(top: 184, left: 64, bottom: 220, right: 80),
                                                                       safeArea: safe, size: phone))
        XCTAssertEqual(roomy, UIEdgeInsets(top: 200, left: 76, bottom: 236, right: 92))
        let large = try XCTUnwrap(NavigationMapFraming.overviewPadding(MapObstruction(top: 300, left: 64, bottom: 320, right: 80),
                                                                       safeArea: safe, size: phone))
        XCTAssertEqual(large, UIEdgeInsets(top: 316, left: 76, bottom: 336, right: 92))
        let bare = try XCTUnwrap(NavigationMapFraming.overviewPadding(MapObstruction(), safeArea: safe, size: phone))
        XCTAssertEqual(bare, UIEdgeInsets(top: 78, left: 12, bottom: 50, right: 12), "The safe area is the floor")
    }

    func testCrowdedOverviewGivesUpOnlyTheMarginNeverTheCoveredEdge() throws {
        let safe = UIEdgeInsets(top: 62, left: 0, bottom: 34, right: 0)
        let band = NavigationMapFraming.minimumOverviewBand
        // 140 pt open: each margin shrinks to 10 so exactly the minimum band is left, and both panels stay covered.
        let tight = try XCTUnwrap(NavigationMapFraming.overviewPadding(MapObstruction(top: 200, bottom: 220), safeArea: safe,
                                                                       size: CGSize(width: 402, height: 560)))
        XCTAssertEqual(tight, UIEdgeInsets(top: 210, left: 12, bottom: 230, right: 12))
        XCTAssertEqual(560 - tight.top - tight.bottom, band, accuracy: 1e-9)
        // Exactly the minimum band open: no margin at all, the padding is the covered edge itself.
        let exact = try XCTUnwrap(NavigationMapFraming.overviewPadding(MapObstruction(top: 200, bottom: 220), safeArea: safe,
                                                                       size: CGSize(width: 402, height: 540)))
        XCTAssertEqual(exact, UIEdgeInsets(top: 200, left: 12, bottom: 220, right: 12))
        // The open band and its minimum hold over a sweep of crowded and roomy HUDs.
        for top in stride(from: 0.0, through: 480, by: 40) {
            for bottom in stride(from: 0.0, through: 480, by: 40) {
                let obstruction = MapObstruction(top: top, left: 64, bottom: bottom, right: 80)
                let covered = (top: max(top, 62), bottom: max(bottom, 34))
                let open = 874 - covered.top - covered.bottom
                guard let padding = NavigationMapFraming.overviewPadding(obstruction, safeArea: safe,
                                                                         size: CGSize(width: 402, height: 874)) else {
                    XCTAssertLessThan(open, band, "top \(top), bottom \(bottom) had room to fit")
                    continue
                }
                XCTAssertGreaterThanOrEqual(padding.top, covered.top, "top \(top), bottom \(bottom)")
                XCTAssertGreaterThanOrEqual(padding.bottom, covered.bottom, "top \(top), bottom \(bottom)")
                XCTAssertGreaterThanOrEqual(874 - padding.top - padding.bottom, band - 1e-9, "top \(top), bottom \(bottom)")
                XCTAssertLessThanOrEqual(padding.top - covered.top, 16)
            }
        }
    }

    func testOverviewThatCannotFitIsDeferredRatherThanDrawnUnderTheHud() {
        let safe = UIEdgeInsets(top: 62, left: 0, bottom: 34, right: 0)
        // The crowded XXXL header and bar leave 27 pt of map: fitting there would put route ends under them.
        XCTAssertNil(NavigationMapFraming.overviewPadding(MapObstruction(top: 420, bottom: 427), safeArea: safe,
                                                          size: CGSize(width: 402, height: 874)))
        XCTAssertNil(NavigationMapFraming.overviewPadding(MapObstruction(top: 200, bottom: 220), safeArea: safe,
                                                          size: CGSize(width: 402, height: 539)), "One point short of the band")
        XCTAssertNil(NavigationMapFraming.overviewPadding(MapObstruction(left: 200, right: 150), safeArea: safe,
                                                          size: CGSize(width: 402, height: 874)), "Too narrow between the side keys")
        XCTAssertNil(NavigationMapFraming.overviewPadding(MapObstruction(), safeArea: .zero, size: .zero), "Not laid out yet")
    }

    func testIncidentsAndRoadControlsAreBothKeptWithIncidentsDrawnAbove() {
        XCTAssertEqual(MapPinLayering.displayPriority(.incident), .required)
        XCTAssertEqual(MapPinLayering.displayPriority(.roadControl), .required)
        XCTAssertEqual(MapPinLayering.displayPriority(.place), .required)
        XCTAssertEqual(MapPinLayering.displayPriority(.other), .defaultHigh)
        let z = { (layer: MapPinLayering.Layer) in MapPinLayering.zPriority(layer).rawValue }
        XCTAssertGreaterThan(z(.place), z(.incident))
        XCTAssertGreaterThan(z(.incident), z(.roadControl))
        XCTAssertLessThan(z(.roadControl), MKAnnotationViewZPriority.defaultUnselected.rawValue)
        XCTAssertLessThan(z(.place), MKAnnotationViewZPriority.max.rawValue, "The car stays on top")
    }

    // MARK: Lift from the drawn car

    /// The largest-text guidance HUD of run 46541188857: header to 324 pt, trip bar 280 pt tall.
    private let tallHud = MapObstruction(top: 324, bottom: 280)

    func testLiftRaisesTheAimedCarButNeverIntoTheHeader() {
        func aimed(_ lift: Double?) -> Double {
            let fraction = lift.map {
                NavigationMapFraming.followLookAhead(base: 0.2, pitch: 54, focal: focal, centerOffset: 0, height: height,
                                                     obstruction: tallHud, lift: $0)
            } ?? NavigationMapFraming.followLookAhead(base: 0.2, pitch: 54, focal: focal, centerOffset: 0,
                                                       height: height, obstruction: tallHud)
            return carY(fraction)
        }
        // 874 - 280 - 14 clearance - 24 marker radius.
        XCTAssertEqual(aimed(0), 556, accuracy: 0.01)
        XCTAssertEqual(aimed(nil), aimed(0), accuracy: 1e-9, "No lift given is no lift")
        XCTAssertEqual(aimed(33), 523, accuracy: 0.01)
        // 324 + 14 + 24: the header's own clearance stops it.
        XCTAssertEqual(aimed(400), 362, accuracy: 0.01)
        XCTAssertEqual(aimed(-.infinity), 556, accuracy: 0.01, "A bad lift is ignored")
        XCTAssertEqual(aimed(.nan), 556, accuracy: 0.01, "A bad lift is ignored")
    }

    func testGrownLiftTakesTheWholeShortfallOnlyWhenTheCarSinksIntoItsClearance() {
        func grown(_ lift: Double, _ drawn: Double, _ expected: Double, _ hud: MapObstruction? = nil) -> Double? {
            NavigationMapFraming.grownLift(lift, drawnCenter: drawn, expectedCenter: expected, height: height,
                                           obstruction: hud ?? tallHud)
        }
        // The captured case: reckoned 556, drawn 589.
        XCTAssertEqual(grown(0, 589, 556), 33)
        XCTAssertNil(grown(0, 560, 556), "4 pt into the clearance is within tolerance")
        XCTAssertEqual(grown(0, 556 + NavigationMapFraming.liftTolerance + 1, 556), NavigationMapFraming.liftTolerance + 1)
        XCTAssertNil(grown(0, 640, 556), "84 pt over is a marker not placed yet, not a framing error")
        XCTAssertNil(grown(NavigationMapFraming.maximumLift, 589, 556), "At the ceiling the lift stays")
        XCTAssertNil(grown(33, 547, 523), "The car is already clear")
        XCTAssertNil(grown(40, 589, 556), "The lift never shrinks")
        XCTAssertNil(grown(0, .nan, 556))
        XCTAssertNil(grown(-1, 589, 556))
        // 530 + 14 + 24 is below the 556 panel line: no room, so the car stays centred in the open band.
        XCTAssertNil(grown(0, 589, 556, MapObstruction(top: 530, bottom: 280)))
        XCTAssertNil(grown(0, 589, 556, MapObstruction()), "No panel, nothing to clear")
        // A normal HUD: panel line 874 - 132 - 38 = 704, drawn 16 over, short by 30.
        XCTAssertEqual(grown(0, 720, 690, MapObstruction(top: 100, bottom: 132)), 30)
    }

    /// A route fitted under a tall route panel fills the open band, centred in it, not the whole view.
    func testVisibleRectPutsTheRouteInTheOpenBand() throws {
        let route = MKMapRect(x: 1_000, y: 2_000, width: 400, height: 200)
        let padding = UIEdgeInsets(top: 100, left: 20, bottom: 500, right: 20)
        let size = CGSize(width: 402, height: 874)
        let rect = try XCTUnwrap(NavigationMapFraming.visibleRect(fitting: route, padding: padding, size: size))
        // Open band 362 by 274: width sets the scale.
        let scale = 400.0 / 362
        XCTAssertEqual(rect.size.width, 402 * scale, accuracy: 0.001)
        XCTAssertEqual(rect.size.height, 874 * scale, accuracy: 0.001)
        // The route's centre lands at the band's centre (201, 237).
        XCTAssertEqual(route.midX, rect.origin.x + 201 * scale, accuracy: 0.001)
        XCTAssertEqual(route.midY, rect.origin.y + 237 * scale, accuracy: 0.001)
        XCTAssertNil(NavigationMapFraming.visibleRect(fitting: route, padding: UIEdgeInsets(top: 500, left: 0, bottom: 400, right: 0), size: size))
    }

    /// A map that shows twice the asked rect, shifted, is asked for half as much, shifted back.
    func testCorrectedUndoesWhatTheMapAddedAndStopsWhenClose() throws {
        let target = MKMapRect(x: 0, y: 0, width: 100, height: 200)
        let shown = MKMapRect(x: -40, y: -100, width: 200, height: 400)
        let next = try XCTUnwrap(NavigationMapFraming.corrected(target, shown: shown, target: target))
        XCTAssertEqual(next.size.width, 50, accuracy: 0.001)
        XCTAssertEqual(next.midX, 50 + (50 - 60), accuracy: 0.001)
        XCTAssertEqual(next.midY, 100 + (100 - 100), accuracy: 0.001)
        XCTAssertNil(NavigationMapFraming.corrected(target, shown: MKMapRect(x: 0.5, y: 0, width: 100.5, height: 201), target: target))
    }
}
