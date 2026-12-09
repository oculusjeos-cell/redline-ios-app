import CoreLocation
import XCTest
@testable import Redline

final class TrafficDetourTests: XCTestCase {
    private func line(_ points: [(Double, Double)]) -> [CLLocationCoordinate2D] {
        points.map { CLLocationCoordinate2D(latitude: $0.0, longitude: $0.1) }
    }

    /// Straight east along the main road.
    private var main: [CLLocationCoordinate2D] { line(stride(from: 0.0, through: 0.20, by: 0.01).map { (30.0, -86.0 + $0) }) }
    /// The detour everyone gets: a big road just north.
    private var crowd: [CLLocationCoordinate2D] { line([(30.0, -86.0), (30.03, -85.97)] + stride(from: -85.95, through: -85.83, by: 0.02).map { (30.03, $0) } + [(30.0, -85.80)]) }
    /// A quieter side road to the south.
    private var side: [CLLocationCoordinate2D] { line([(30.0, -86.0), (29.96, -85.97)] + stride(from: -85.95, through: -85.83, by: 0.02).map { (29.96, $0) } + [(30.0, -85.80)]) }

    func testOnlyAClearSavingIsWorthATurn() {
        XCTAssertFalse(TrafficDetour.worthTaking(current: 1_800, detour: 1_700))
        XCTAssertTrue(TrafficDetour.worthTaking(current: 1_800, detour: 1_500))
        XCTAssertFalse(TrafficDetour.worthTaking(current: 6_000, detour: 5_700), "Five minutes of a 100 minute drive is under 7%")
    }

    func testTheCrowdsDetourIsSkippedForTheDriversOwn() {
        let candidates = [TrafficDetour.Candidate(coordinates: crowd, seconds: 900),
                          TrafficDetour.Candidate(coordinates: side, seconds: 1_000),
                          TrafficDetour.Candidate(coordinates: main, seconds: 800)]
        XCTAssertEqual(TrafficDetour.choose(currentSeconds: 1_600, current: main, crowd: crowd, candidates: candidates), 1)
    }

    func testNoOfferWhenNothingSavesEnough() {
        let candidates = [TrafficDetour.Candidate(coordinates: side, seconds: 1_550)]
        XCTAssertNil(TrafficDetour.choose(currentSeconds: 1_600, current: main, crowd: crowd, candidates: candidates))
    }

    func testSharedFractionMeasuresOnlyTheOffRoutePart() {
        XCTAssertEqual(TrafficDetour.sharedFraction(main, with: crowd, off: main), 1)
        XCTAssertGreaterThan(TrafficDetour.sharedFraction(crowd, with: crowd, off: main), 0.9)
        XCTAssertLessThan(TrafficDetour.sharedFraction(side, with: crowd, off: main), 0.1)
    }

    func testSidePointsSitSquareToTheRoad() {
        let middle = CLLocationCoordinate2D(latitude: 30.0, longitude: -86.0)
        let points = TrafficDetour.sidePoints(around: middle, heading: 90)
        XCTAssertEqual(points.count, 4)
        for point in points { XCTAssertEqual(point.longitude, middle.longitude, accuracy: 0.001) }
        XCTAssertEqual(NavigationLine.distance(middle, points[0]), 2_500, accuracy: 25)
        XCTAssertEqual(NavigationLine.distance(middle, points[3]), 5_000, accuracy: 50)
    }
}
