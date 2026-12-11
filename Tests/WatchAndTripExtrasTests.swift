import CoreLocation
import XCTest
@testable import Redline

final class WatchTurnCuesTests: XCTestCase {
    func testHeadsUpThenTurnOncePerTurn() {
        var cues = WatchTurnCues()
        // 25 m/s (56 mph): heads-up at 500 m, turn at 100 m.
        XCTAssertNil(cues.cue(turn: "a", symbol: "arrow.turn.up.left", meters: 900, speed: 25))
        XCTAssertEqual(cues.cue(turn: "a", symbol: "arrow.turn.up.left", meters: 480, speed: 25), .prepare(side: -1))
        XCTAssertNil(cues.cue(turn: "a", symbol: "arrow.turn.up.left", meters: 300, speed: 25))
        XCTAssertEqual(cues.cue(turn: "a", symbol: "arrow.turn.up.left", meters: 90, speed: 25), .turn(side: -1))
        XCTAssertNil(cues.cue(turn: "a", symbol: "arrow.turn.up.left", meters: 20, speed: 25))
        // The next turn starts over.
        XCTAssertEqual(cues.cue(turn: "b", symbol: "maneuver.exit.right", meters: 400, speed: 25), .prepare(side: 1))
    }

    func testCloseTurnSkipsStraightToTurnCue() {
        var cues = WatchTurnCues()
        XCTAssertEqual(cues.cue(turn: "a", symbol: "arrow.up", meters: 30, speed: 5), .turn(side: nil))
        XCTAssertNil(cues.cue(turn: "a", symbol: "arrow.up", meters: 100, speed: 5))
    }

    func testSlowTrafficKeepsFloors() {
        XCTAssertEqual(WatchTurnCues.prepareMeters(speed: 0), WatchTurnCues.prepareFloor)
        XCTAssertEqual(WatchTurnCues.turnMeters(speed: 0), WatchTurnCues.turnFloor)
        XCTAssertEqual(WatchTurnCues.prepareMeters(speed: 200), WatchTurnCues.prepareCeiling)
    }

    func testArrivalOncePerDestination() {
        var cues = WatchTurnCues()
        XCTAssertEqual(cues.arrived(at: "Home"), .arrived)
        XCTAssertNil(cues.arrived(at: "Home"))
        XCTAssertEqual(cues.arrived(at: "Work"), .arrived)
    }

    func testSides() {
        XCTAssertEqual(WatchTurnCues.side(of: "maneuver.fork.left"), -1)
        XCTAssertEqual(WatchTurnCues.side(of: "arrow.triangle.turn.up.right.circle"), 1)
        XCTAssertNil(WatchTurnCues.side(of: "arrow.uturn.up"))
    }
}

final class WatchTurnTrackerTests: XCTestCase {
    private let turns = [
        WatchTurn(id: "1", instruction: "Turn left", symbol: "arrow.turn.up.left", latitude: 30.000, longitude: -90.000),
        WatchTurn(id: "2", instruction: "Turn right", symbol: "arrow.turn.up.right", latitude: 30.010, longitude: -90.000),
    ]

    func testStepsToNextTurnOncePassed() throws {
        var tracker = WatchTurnTracker()
        var target = try XCTUnwrap(tracker.target(in: turns, latitude: 29.995, longitude: -90.0))
        XCTAssertEqual(target.turn.id, "1")
        XCTAssertEqual(target.meters, 556, accuracy: 5)
        // Close by, then moving away: the first turn is done.
        _ = tracker.target(in: turns, latitude: 29.9995, longitude: -90.0)
        target = try XCTUnwrap(tracker.target(in: turns, latitude: 30.001, longitude: -90.0))
        XCTAssertEqual(target.turn.id, "2")
    }

    func testPhonePositionMarksEarlierTurnsPassed() throws {
        var tracker = WatchTurnTracker()
        tracker.phoneIsAt("2", in: turns)
        let target = try XCTUnwrap(tracker.target(in: turns, latitude: 29.99, longitude: -90.0))
        XCTAssertEqual(target.turn.id, "2")
    }
}

final class WatchNavStateTests: XCTestCase {
    func testMessageRoundTrip() throws {
        let state = WatchNavState(phase: .guiding, destination: "Home", instruction: "Turn left onto Main St",
                                  symbol: "arrow.turn.up.left", maneuverMeters: 120, arrival: Date(timeIntervalSince1970: 1_000),
                                  metersRemaining: 5_000, speedLimitMPH: 45, turnID: "x",
                                  upcoming: [WatchTurn(id: "x", instruction: "Turn left", symbol: "arrow.turn.up.left",
                                                       latitude: 1, longitude: 2)],
                                  sentAt: Date(timeIntervalSince1970: 900))
        let decoded = try XCTUnwrap(WatchNavState(message: state.message()))
        XCTAssertEqual(decoded, state)
    }

    func testPacingSendsChangesAtOnceAndCountdownInSteps() {
        var pacing = WatchNavPacing()
        let start = Date(timeIntervalSince1970: 0)
        func state(_ meters: Double, turn: String = "a", at seconds: TimeInterval) -> WatchNavState {
            WatchNavState(phase: .guiding, destination: "D", instruction: "Turn", symbol: "arrow.up",
                          maneuverMeters: meters, turnID: turn, sentAt: start.addingTimeInterval(seconds))
        }
        XCTAssertTrue(pacing.shouldSend(state(2_000, at: 0), at: start))
        XCTAssertFalse(pacing.shouldSend(state(1_990, at: 1), at: start.addingTimeInterval(1)))
        XCTAssertTrue(pacing.shouldSend(state(1_900, at: 4), at: start.addingTimeInterval(4)))
        XCTAssertTrue(pacing.shouldSend(state(1_890, turn: "b", at: 5), at: start.addingTimeInterval(5)))
        XCTAssertTrue(pacing.shouldSend(state(300, turn: "b", at: 6), at: start.addingTimeInterval(6)))
    }

    func testWatchDistanceText() {
        XCTAssertEqual(WatchFormat.distance(100), "350 ft")
        XCTAssertEqual(WatchFormat.distance(1_609.344), "1.0 mi")
        XCTAssertEqual(WatchFormat.distance(40_000), "25 mi")
    }
}

final class GasPricesTests: XCTestCase {
    func testPolylineEncodesGoogleExample() {
        let line = [CLLocationCoordinate2D(latitude: 38.5, longitude: -120.2),
                    CLLocationCoordinate2D(latitude: 40.7, longitude: -120.95),
                    CLLocationCoordinate2D(latitude: 43.252, longitude: -126.453)]
        XCTAssertEqual(GooglePolyline.encode(line), "_p~iF~ps|U_ulLnnqC_mqNvxq`@")
    }

    func testParseReadsGradePrice() throws {
        let json = """
        {"places":[
          {"displayName":{"text":"Shell"},"location":{"latitude":30.1,"longitude":-90.1},
           "fuelOptions":{"fuelPrices":[
             {"type":"REGULAR_UNLEADED","price":{"currencyCode":"USD","units":"3","nanos":190000000},"updateTime":"2026-12-11T10:00:00Z"},
             {"type":"PREMIUM","price":{"currencyCode":"USD","units":"3","nanos":890000000}}]}},
          {"displayName":{"text":"No prices"},"location":{"latitude":30.2,"longitude":-90.2}}
        ]}
        """
        let regular = GasPrices.parse(Data(json.utf8), grade: .regular)
        XCTAssertEqual(regular.count, 1)
        XCTAssertEqual(regular.first?.dollars ?? 0, 3.19, accuracy: 0.001)
        XCTAssertEqual(regular.first?.text, "$3.19")
        XCTAssertNotNil(regular.first?.updated)
        let premium = GasPrices.parse(Data(json.utf8), grade: .premium)
        XCTAssertEqual(premium.first?.dollars ?? 0, 3.89, accuracy: 0.001)
        XCTAssertTrue(GasPrices.parse(Data(json.utf8), grade: .diesel).isEmpty)
    }

    func testPriceMatchesNearbyStationOnly() {
        let price = GasPrice(name: "Shell", coordinate: CLLocationCoordinate2D(latitude: 30, longitude: -90), dollars: 3, updated: nil)
        XCTAssertNotNil(GasPrices.price(for: CLLocationCoordinate2D(latitude: 30.0005, longitude: -90), in: [price]))
        XCTAssertNil(GasPrices.price(for: CLLocationCoordinate2D(latitude: 30.01, longitude: -90), in: [price]))
    }

    func testGoogleKeyShape() {
        XCTAssertNotNil(GoogleKey.normalized(" AIzaSyA1234567890abcdefghijklmnopqrstu "))
        XCTAssertNil(GoogleKey.normalized("not a key"))
    }
}

final class FuelCostTests: XCTestCase {
    func testDollarsFromMilesMPGAndPrice() {
        XCTAssertEqual(FuelCost.dollars(meters: 1_609.344 * 30, mpg: 30, price: 3.5) ?? 0, 3.5, accuracy: 0.0001)
        XCTAssertNil(FuelCost.dollars(meters: 0, mpg: 30, price: 3.5))
        XCTAssertEqual(FuelCost.text(4.256), "$4.26")
        XCTAssertEqual(FuelCost.text(123.4), "$123")
    }

    func testTripUsesItsOwnCar() {
        var trip = TripSummary(id: UUID(), startedAt: Date(), endedAt: Date())
        trip.distanceMeters = 1_609.344 * 20
        trip.vehicleName = "BMW"
        var bmw = GarageCar(name: "328i", connection: "BMW")
        bmw.mpg = 20
        let other = GarageCar(name: "Truck", connection: "Ford")
        XCTAssertEqual(FuelCost.car(for: trip, in: [other, bmw])?.name, "328i")
        let defaults = UserDefaults(suiteName: "FuelCostTests")!
        defaults.removePersistentDomain(forName: "FuelCostTests")
        FuelCost.setPrice(4, byDriver: true, defaults)
        XCTAssertEqual(FuelCost.dollars(for: trip, cars: [other, bmw], defaults: defaults) ?? 0, 4, accuracy: 0.001)
        // A price seen on a route does not replace the driver's own.
        FuelCost.setPrice(3, byDriver: false, defaults)
        XCTAssertEqual(FuelCost.pricePerGallon(defaults), 4)
    }

    func testElectricHasNoFuelCost() {
        var car = GarageCar(name: "EV")
        car.fuel = .electric
        XCTAssertNil(FuelCost.mpg(for: car))
    }

    func testTypicalIsMiddlePrice() {
        XCTAssertEqual(FuelCost.typical([3.4, 2.9, 3.1]), 3.1)
        XCTAssertNil(FuelCost.typical([]))
    }
}

final class ShareETATests: XCTestCase {
    func testMessageHasTimeAndMapLink() {
        let now = Date(timeIntervalSince1970: 0)
        let text = ShareETA.message(destination: "Home", arrival: now.addingTimeInterval(18 * 60),
                                    coordinate: CLLocationCoordinate2D(latitude: 30.5, longitude: -90.25), update: false, now: now)
        XCTAssertTrue(text.hasPrefix("On my way to Home. Arriving around "))
        XCTAssertTrue(text.contains("(18 min)"))
        XCTAssertTrue(text.contains("https://maps.apple.com/?ll=30.500000,-90.250000&q=Home"))
        let update = ShareETA.message(destination: "Home", arrival: now.addingTimeInterval(600), coordinate: nil, update: true, now: now)
        XCTAssertTrue(update.hasPrefix("Update: now arriving at Home around"))
    }

    func testUpdateAfterFiveMinutes() {
        let sent = Date(timeIntervalSince1970: 0)
        XCTAssertFalse(ShareETA.moved(from: sent, to: sent.addingTimeInterval(240)))
        XCTAssertTrue(ShareETA.moved(from: sent, to: sent.addingTimeInterval(300)))
        XCTAssertTrue(ShareETA.moved(from: sent, to: sent.addingTimeInterval(-360)))
    }
}
