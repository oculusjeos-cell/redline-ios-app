import CoreLocation
import Foundation
import MapKit

/// A place the driver stopped at during a guided trip: a pause they tapped, or a long stand still on their own.
/// The place and what they were likely doing there are filled in once Apple names the spot.
struct TripPause: Codable, Sendable, Equatable, Identifiable {
    var id = UUID()
    var startedAt: Date
    var endedAt: Date?
    var latitude: Double
    var longitude: Double
    /// True when the driver tapped Pause; false for a long stop the app noticed on its own.
    var tapped: Bool
    var placeName: String?
    /// Apple's point of interest category raw value, such as "MKPOICategoryGasStation".
    var category: String?

    var coordinate: CLLocationCoordinate2D { .init(latitude: latitude, longitude: longitude) }

    func duration(until now: Date) -> TimeInterval { max(0, (endedAt ?? now).timeIntervalSince(startedAt)) }

    var activity: PlaceActivity { PlaceActivity.guess(category: category, name: placeName) }

    /// "Walmart · Shopping", "Shopping", or nil while the place is unknown.
    var label: String? {
        let doing = activity == .unknown ? nil : activity.title
        switch (placeName, doing) {
        case let (name?, doing?): return "\(name) · \(doing)"
        case let (name?, nil): return name
        case let (nil, doing?): return doing
        default: return nil
        }
    }
}

/// What a driver was most likely doing at a stop, from Apple's category for the place, else its name.
enum PlaceActivity: String, Codable, Sendable, CaseIterable {
    case gas, charging, eating, coffee, groceries, shopping, pharmacy, banking, medical, workout,
         school, outdoors, lodging, entertainment, drinks, carCare, mail, laundry, worship, unknown

    var title: String {
        switch self {
        case .gas: "Gas or snacks"
        case .charging: "Charging"
        case .eating: "Eating"
        case .coffee: "Coffee"
        case .groceries: "Groceries"
        case .shopping: "Shopping"
        case .pharmacy: "Pharmacy"
        case .banking: "Banking"
        case .medical: "Medical visit"
        case .workout: "Workout"
        case .school: "School"
        case .outdoors: "Outdoors"
        case .lodging: "Hotel"
        case .entertainment: "Fun"
        case .drinks: "Drinks"
        case .carCare: "Car care"
        case .mail: "Mail"
        case .laundry: "Laundry"
        case .worship: "Worship"
        case .unknown: "Stop"
        }
    }

    var symbol: String {
        switch self {
        case .gas: "fuelpump.fill"
        case .charging: "bolt.car.fill"
        case .eating: "fork.knife"
        case .coffee: "cup.and.saucer.fill"
        case .groceries: "cart.fill"
        case .shopping: "bag.fill"
        case .pharmacy: "cross.case.fill"
        case .banking: "banknote.fill"
        case .medical: "stethoscope"
        case .workout: "figure.run"
        case .school: "graduationcap.fill"
        case .outdoors: "tree.fill"
        case .lodging: "bed.double.fill"
        case .entertainment: "ticket.fill"
        case .drinks: "wineglass.fill"
        case .carCare: "wrench.and.screwdriver.fill"
        case .mail: "envelope.fill"
        case .laundry: "washer.fill"
        case .worship: "building.columns.fill"
        case .unknown: "mappin"
        }
    }

    static func guess(category raw: String?, name: String?) -> PlaceActivity {
        if let raw, let found = byCategory[raw] { return found }
        guard let name = name?.lowercased(), !name.isEmpty else { return .unknown }
        for (activity, words) in byName where words.contains(where: { name.contains($0) }) { return activity }
        return .unknown
    }

    private static let byCategory: [String: PlaceActivity] = {
        let pairs: [(MKPointOfInterestCategory, PlaceActivity)] = [
            (.gasStation, .gas), (.evCharger, .charging), (.restaurant, .eating), (.bakery, .eating),
            (.cafe, .coffee), (.foodMarket, .groceries), (.store, .shopping), (.pharmacy, .pharmacy),
            (.bank, .banking), (.atm, .banking), (.hospital, .medical), (.fitnessCenter, .workout),
            (.school, .school), (.university, .school), (.park, .outdoors), (.beach, .outdoors),
            (.nationalPark, .outdoors), (.campground, .outdoors), (.marina, .outdoors), (.hotel, .lodging),
            (.movieTheater, .entertainment), (.amusementPark, .entertainment), (.museum, .entertainment),
            (.theater, .entertainment), (.stadium, .entertainment), (.zoo, .entertainment),
            (.aquarium, .entertainment), (.nightlife, .drinks), (.brewery, .drinks), (.winery, .drinks),
            (.carRental, .carCare), (.postOffice, .mail), (.laundry, .laundry), (.library, .school),
        ]
        return Dictionary(pairs.map { ($0.0.rawValue, $0.1) }, uniquingKeysWith: { first, _ in first })
    }()

    /// Common US chains and words, for places Apple gives no category.
    private static let byName: [(PlaceActivity, [String])] = [
        (.gas, ["shell", "exxon", "chevron", "mobil", "circle k", "wawa", "racetrac", "raceway", "7-eleven", "speedway",
                "sunoco", "marathon", "buc-ee", "valero", "citgo", "murphy usa", "quiktrip", "qt ", "pilot", "love's",
                "gas station", "fuel"]),
        (.coffee, ["starbucks", "dunkin", "coffee", "dutch bros", "tim hortons"]),
        (.eating, ["mcdonald", "burger", "wendy", "taco", "chick-fil-a", "subway", "pizza", "grill", "restaurant",
                   "diner", "kitchen", "popeyes", "kfc", "sonic", "arby", "chipotle", "whataburger", "zaxby",
                   "waffle house", "ihop", "denny", "applebee", "steak", "bbq", "sushi", "cafe"]),
        (.groceries, ["publix", "kroger", "winn-dixie", "aldi", "whole foods", "trader joe", "safeway", "h-e-b",
                      "food lion", "grocery", "market"]),
        (.shopping, ["walmart", "target", "costco", "sam's club", "home depot", "lowe's", "best buy", "mall",
                     "dollar general", "dollar tree", "family dollar", "tj maxx", "ross", "outlet", "store", "shop"]),
        (.pharmacy, ["cvs", "walgreens", "rite aid", "pharmacy"]),
        (.banking, ["bank", "credit union", "atm"]),
        (.carCare, ["autozone", "o'reilly", "advance auto", "jiffy lube", "car wash", "tire", "auto"]),
        (.workout, ["gym", "fitness", "planet fitness", "la fitness"]),
        (.worship, ["church", "chapel", "mosque", "synagogue", "temple"]),
    ]
}

/// Follows a guided trip from start to arrival: where the time went against the first arrival estimate.
/// Pure, so it is tested without GPS.
struct TripTimeline {
    let startedAt: Date
    /// The first arrival estimate, when guidance started.
    let firstArrival: Date
    var pauses: [TripPause] = []
    /// Standing still for `stopSeconds` or more outside traffic: a stop of the driver's own.
    private(set) var stoppedSeconds: TimeInterval = 0
    /// Time lost to slow traffic: below plan speed in a slow stretch, or standing in one.
    private(set) var trafficSeconds: TimeInterval = 0
    /// Time moving (and at short waits like lights), and Apple's planned time for the same meters.
    private(set) var movingSeconds: TimeInterval = 0
    private(set) var plannedSeconds: TimeInterval = 0
    private var last: (time: Date, progress: Double?)?
    private var standstillSince: Date?
    private var standstillPending: TimeInterval = 0
    private var standstillLogged = false

    /// A stand still this long outside traffic counts as a stop rather than a light.
    static let stopSeconds: TimeInterval = 90
    /// A stop this long is logged as a place, like a tapped pause.
    static let logSeconds: TimeInterval = 180

    init(startedAt: Date, firstArrival: Date) {
        self.startedAt = startedAt
        self.firstArrival = firstArrival
    }

    enum Event: Equatable { case longStop(since: Date) }

    /// One GPS sample. `progress` is meters along the current route, nil when unknown or paused.
    /// `planSpeed` is the route's planned average in meters per second.
    mutating func record(at time: Date, progress: Double?, speed: Double, planSpeed: Double,
                         inTraffic: Bool, paused: Bool) -> Event? {
        defer { last = (time, progress) }
        guard let previous = last else { return nil }
        let dt = min(60, max(0, time.timeIntervalSince(previous.time)))
        guard dt > 0 else { return nil }
        if paused {
            standstillSince = nil
            standstillPending = 0
            standstillLogged = false
            return nil
        }
        if speed < 1 {
            standstillSince = standstillSince ?? previous.time
            if inTraffic {
                trafficSeconds += dt
                return nil
            }
            standstillPending += dt
            let held = time.timeIntervalSince(standstillSince ?? time)
            if held >= Self.stopSeconds {
                stoppedSeconds += standstillPending
                standstillPending = 0
            }
            if held >= Self.logSeconds, !standstillLogged, let since = standstillSince {
                standstillLogged = true
                return .longStop(since: since)
            }
            return nil
        }
        // Moving again: a short wait was a light or a turn, part of driving.
        movingSeconds += standstillPending
        standstillPending = 0
        standstillSince = nil
        standstillLogged = false
        var meters = 0.0
        if let now = progress, let before = previous.progress, now >= before, now - before < 3_000 { meters = now - before }
        let planned = planSpeed > 0 ? meters / planSpeed : dt
        plannedSeconds += planned
        if inTraffic, dt > planned {
            trafficSeconds += dt - planned
            movingSeconds += planned
        } else {
            movingSeconds += dt
        }
        return nil
    }

    /// The driver's pace against Apple's plan, once there is enough driving to tell: 0.9 is 10% quicker.
    var pace: Double? {
        guard plannedSeconds >= 240 else { return nil }
        return min(1.12, max(0.88, movingSeconds / plannedSeconds))
    }

    func report(arrivedAt: Date) -> TripRouteReport {
        let paused = pauses.filter(\.tapped).reduce(0) { $0 + $1.duration(until: arrivedAt) }
        return TripRouteReport(startedAt: startedAt, firstArrival: firstArrival, arrivedAt: arrivedAt,
                               pausedSeconds: paused, stoppedSeconds: stoppedSeconds,
                               trafficSeconds: trafficSeconds, pauses: pauses.map {
                                   var pause = $0
                                   if pause.endedAt == nil { pause.endedAt = arrivedAt }
                                   return pause
                               })
    }
}

/// How a guided trip went against its first arrival estimate, and why. Saved with the trip.
struct TripRouteReport: Codable, Sendable, Equatable {
    var startedAt: Date
    var firstArrival: Date
    var arrivedAt: Date
    var pausedSeconds: TimeInterval
    var stoppedSeconds: TimeInterval
    var trafficSeconds: TimeInterval
    var pauses: [TripPause]

    /// Positive is later than first estimated.
    var difference: TimeInterval { arrivedAt.timeIntervalSince(firstArrival) }
    /// Whatever the pauses, stops and traffic do not explain: the driver's pace and short waits.
    var drivingSeconds: TimeInterval { difference - pausedSeconds - stoppedSeconds - trafficSeconds }

    static func minutes(_ seconds: TimeInterval) -> Int { Int((abs(seconds) / 60).rounded()) }

    /// "4 min early", "6 min late" or "On time".
    var headline: String {
        let minutes = Self.minutes(difference)
        if minutes == 0 { return "On time" }
        return difference < 0 ? "\(minutes) min early" : "\(minutes) min late"
    }

    var spokenHeadline: String {
        let minutes = Self.minutes(difference)
        if minutes == 0 { return "right on time" }
        let unit = minutes == 1 ? "minute" : "minutes"
        return difference < 0 ? "\(minutes) \(unit) early" : "\(minutes) \(unit) late"
    }

    struct Reason: Equatable, Identifiable {
        let id: String
        let title: String
        let symbol: String
        /// Positive is time added, negative time saved.
        let seconds: TimeInterval
        var detail: String {
            let minutes = TripRouteReport.minutes(seconds)
            return seconds < 0 ? "saved \(minutes) min" : "+\(minutes) min"
        }
    }

    /// Each cause of a minute or more, largest first.
    var reasons: [Reason] {
        var items: [Reason] = []
        let tapped = pauses.filter(\.tapped)
        if pausedSeconds >= 60 {
            let places = tapped.compactMap(\.label)
            let title = places.isEmpty ? "Paused" : "Paused at \(places.prefix(2).joined(separator: ", "))"
            items.append(Reason(id: "paused", title: title, symbol: tapped.first?.activity.symbol ?? "pause.fill", seconds: pausedSeconds))
        }
        if stoppedSeconds >= 60 {
            let places = pauses.filter { !$0.tapped }.compactMap(\.label)
            let title = places.isEmpty ? "Stops" : "Stopped at \(places.prefix(2).joined(separator: ", "))"
            items.append(Reason(id: "stops", title: title, symbol: "parkingsign", seconds: stoppedSeconds))
        }
        if trafficSeconds >= 60 {
            items.append(Reason(id: "traffic", title: "Traffic", symbol: "car.2.fill", seconds: trafficSeconds))
        }
        if abs(drivingSeconds) >= 60 {
            items.append(Reason(id: "driving", title: drivingSeconds < 0 ? "Your pace" : "Lights and pace",
                                symbol: "speedometer", seconds: drivingSeconds))
        }
        return items.sorted { abs($0.seconds) > abs($1.seconds) }
    }

    /// One short line for the arrival banner: the headline and the biggest reason.
    var bannerLine: String {
        guard let top = reasons.first else { return headline }
        let word: String = switch top.id {
        case "paused": "paused"
        case "stops": "stops"
        case "traffic": "traffic"
        default: "pace"
        }
        return "\(headline) · \(word) \(top.detail)"
    }
}
