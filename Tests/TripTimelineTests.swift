import CoreLocation
import MapKit
import XCTest
@testable import Redline

final class TripTimelineTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    func testPauseAndStopAndTrafficExplainALateArrival() {
        var timeline = TripTimeline(startedAt: start, firstArrival: start.addingTimeInterval(400))
        var time = start
        var progress = 0.0
        func drive(_ seconds: Int, speed: Double, traffic: Bool = false, paused: Bool = false) -> TripTimeline.Event? {
            var event: TripTimeline.Event?
            for _ in 0..<seconds {
                time.addTimeInterval(1)
                if !paused { progress += speed }
                event = timeline.record(at: time, progress: paused ? nil : progress, speed: speed, planSpeed: 10,
                                        inTraffic: traffic, paused: paused) ?? event
            }
            return event
        }
        _ = timeline.record(at: time, progress: 0, speed: 10, planSpeed: 10, inTraffic: false, paused: false)
        XCTAssertNil(drive(120, speed: 10))
        // A red light: a short wait is part of driving, not a stop.
        XCTAssertNil(drive(40, speed: 0))
        XCTAssertEqual(timeline.stoppedSeconds, 0)
        XCTAssertNil(drive(30, speed: 10))
        // A long stand still is a stop, and is logged as a place once.
        XCTAssertEqual(drive(200, speed: 0), .longStop(since: start.addingTimeInterval(190)))
        XCTAssertEqual(timeline.stoppedSeconds, 200, accuracy: 1)
        // Slow traffic at half plan speed: the extra time is traffic.
        _ = drive(100, speed: 5, traffic: true)
        XCTAssertEqual(timeline.trafficSeconds, 50, accuracy: 2)
        // A tapped pause is not counted by the samples; its own span is.
        timeline.pauses.append(TripPause(startedAt: time, endedAt: time.addingTimeInterval(300),
                                         latitude: 30, longitude: -86, tapped: true, placeName: "Walmart",
                                         category: MKPointOfInterestCategory.store.rawValue))
        _ = drive(300, speed: 0, paused: true)
        XCTAssertEqual(timeline.stoppedSeconds, 200, accuracy: 1)

        let report = timeline.report(arrivedAt: start.addingTimeInterval(1_000))
        XCTAssertEqual(report.headline, "10 min late")
        XCTAssertEqual(report.pausedSeconds, 300)
        XCTAssertEqual(report.reasons.first?.id, "paused")
        XCTAssertEqual(report.reasons.first?.title, "Paused at Walmart · Shopping")
        XCTAssertTrue(report.bannerLine.hasPrefix("10 min late · paused +5 min"), report.bannerLine)
        XCTAssertEqual(report.pausedSeconds + report.stoppedSeconds + report.trafficSeconds + report.drivingSeconds,
                       report.difference, accuracy: 0.001)
    }

    func testQuickDrivingIsAnEarlyArrivalWithPaceSaved() {
        let report = TripRouteReport(startedAt: start, firstArrival: start.addingTimeInterval(1_200),
                                     arrivedAt: start.addingTimeInterval(960), pausedSeconds: 0, stoppedSeconds: 0,
                                     trafficSeconds: 0, pauses: [])
        XCTAssertEqual(report.headline, "4 min early")
        XCTAssertEqual(report.spokenHeadline, "4 minutes early")
        XCTAssertEqual(report.reasons.map(\.title), ["Your pace"])
        XCTAssertEqual(report.reasons.first?.detail, "saved 4 min")
    }

    func testPaceNeedsEnoughDrivingAndStaysWithinBounds() {
        var timeline = TripTimeline(startedAt: start, firstArrival: start.addingTimeInterval(900))
        var time = start
        var progress = 0.0
        _ = timeline.record(at: time, progress: 0, speed: 20, planSpeed: 10, inTraffic: false, paused: false)
        for _ in 0..<100 {
            time.addTimeInterval(1); progress += 20
            _ = timeline.record(at: time, progress: progress, speed: 20, planSpeed: 10, inTraffic: false, paused: false)
        }
        XCTAssertEqual(timeline.pace ?? 0, 0.88, accuracy: 0.001, "Twice plan speed is capped at 12% quicker")
        var short = TripTimeline(startedAt: start, firstArrival: start)
        _ = short.record(at: start, progress: 0, speed: 10, planSpeed: 10, inTraffic: false, paused: false)
        _ = short.record(at: start.addingTimeInterval(10), progress: 100, speed: 10, planSpeed: 10, inTraffic: false, paused: false)
        XCTAssertNil(short.pace)
    }

    func testActivityFromCategoryThenName() {
        XCTAssertEqual(PlaceActivity.guess(category: MKPointOfInterestCategory.gasStation.rawValue, name: nil), .gas)
        XCTAssertEqual(PlaceActivity.guess(category: MKPointOfInterestCategory.restaurant.rawValue, name: "Joe's"), .eating)
        XCTAssertEqual(PlaceActivity.guess(category: nil, name: "Walmart Supercenter"), .shopping)
        XCTAssertEqual(PlaceActivity.guess(category: nil, name: "Circle K"), .gas)
        XCTAssertEqual(PlaceActivity.guess(category: nil, name: "Starbucks"), .coffee)
        XCTAssertEqual(PlaceActivity.guess(category: nil, name: "Unknown Spot"), .unknown)
        XCTAssertEqual(PlaceActivity.gas.title, "Gas or snacks")
        let pause = TripPause(startedAt: start, latitude: 0, longitude: 0, tapped: true, placeName: "Shell",
                              category: MKPointOfInterestCategory.gasStation.rawValue)
        XCTAssertEqual(pause.label, "Shell · Gas or snacks")
    }

    func testReportSurvivesTheTripArchive() throws {
        var summary = TripSummary(id: UUID(), startedAt: start, endedAt: start.addingTimeInterval(600))
        summary.routeReport = TripRouteReport(startedAt: start, firstArrival: start, arrivedAt: start.addingTimeInterval(120),
                                              pausedSeconds: 0, stoppedSeconds: 0, trafficSeconds: 0, pauses: [])
        let decoded = try JSONDecoder().decode(TripSummary.self, from: JSONEncoder().encode(summary))
        XCTAssertEqual(decoded.routeReport, summary.routeReport)
        // Trips saved before reports existed still open.
        var old = try JSONSerialization.jsonObject(with: JSONEncoder().encode(summary)) as? [String: Any]
        old?["routeReport"] = nil
        let legacy = try JSONDecoder().decode(TripSummary.self, from: JSONSerialization.data(withJSONObject: old ?? [:]))
        XCTAssertNil(legacy.routeReport)
    }
}

final class TollNoticeTests: XCTestCase {
    func testAvoidingTollsDropsFasterTollRouteSuggestions() {
        let avoid = RouteAvoidance(highways: false, tolls: true)
        XCTAssertFalse(avoid.keeps(notice: "A faster route is available with tolls"))
        XCTAssertFalse(avoid.keeps(notice: "Faster route with tolls available"))
        XCTAssertTrue(avoid.keeps(notice: "This route has tolls"), "A plain toll warning stays")
        XCTAssertTrue(avoid.keeps(notice: "Road closed ahead"))
        let any = RouteAvoidance(highways: false, tolls: false)
        XCTAssertTrue(any.keeps(notice: "A faster route is available with tolls"))
        let highways = RouteAvoidance(highways: true, tolls: false)
        XCTAssertFalse(highways.keeps(notice: "A faster route using the highway is available"))
    }

    func testLineShapeBetweenTwoDistancesKeepsEveryCorner() {
        let origin = CLLocationCoordinate2D(latitude: 41.88, longitude: -87.63)
        let corner = NavigationFixture.offset(origin, north: 300, east: 0)
        let end = NavigationFixture.offset(origin, north: 300, east: 300)
        let line = NavigationLine([origin, corner, end])
        let shape = line.coordinates(from: 100, to: 500)
        XCTAssertEqual(shape.count, 3, "Start, the corner, and the end")
        XCTAssertEqual(NavigationLine.distance(shape[1], corner), 0, accuracy: 0.5)
        XCTAssertTrue(line.coordinates(from: 500, to: 100).isEmpty)
    }
}

final class DrivingRecordsTests: XCTestCase {
    func testRecordsAndStreaks() {
        let calendar = Calendar(identifier: .gregorian)
        let day = calendar.startOfDay(for: Date(timeIntervalSince1970: 1_800_000_000))
        func trip(_ daysAgo: Int, meters: Double, speed: Double, place: String) -> TripSummary {
            let start = calendar.date(byAdding: .day, value: -daysAgo, to: day)!.addingTimeInterval(3_600)
            var summary = TripSummary(id: UUID(), startedAt: start, endedAt: start.addingTimeInterval(meters / 10))
            summary.distanceMeters = meters
            summary.duration = meters / 10
            summary.maximumSpeedMPS = speed
            summary.endAddress = "1 Main St, \(place), FL"
            return summary
        }
        let trips = [trip(0, meters: 5_000, speed: 20, place: "Destin"), trip(1, meters: 9_000, speed: 35, place: "Niceville"),
                     trip(2, meters: 1_000, speed: 15, place: "Destin"), trip(6, meters: 2_000, speed: 10, place: "Destin")]
        let records = DrivingRecords(trips, now: day.addingTimeInterval(7_200), calendar: calendar)
        XCTAssertEqual(records.topSpeed?.value, 35)
        XCTAssertEqual(records.topSpeed?.place, "Niceville")
        XCTAssertEqual(records.longestDrive?.value, 9_000)
        XCTAssertEqual(records.bestDay?.value, 9_000)
        XCTAssertEqual(records.longestStreak, 3)
        XCTAssertEqual(records.currentStreak, 3)
        XCTAssertNil(DrivingRecords([]).topSpeed)
    }
}
