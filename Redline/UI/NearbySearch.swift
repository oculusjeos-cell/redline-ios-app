import CoreLocation
import MapKit
import Observation
import SwiftUI

// Search Nearby: a typed word that names a kind of place ("coffee", "gas", "smoke shop") offers one row
// that searches around the driver, with the nearest named places under it. Running it puts the places in
// the Map drawer, nearest first, and on the map as pins. Apple's search answers any words: the table below
// only picks an icon and fills the quick keys.

// MARK: Looks

/// How a kind of place is drawn: its glyph and the colour of the disc behind it.
struct NearbyLook: Equatable {
    let symbol: String
    let tint: Color

    /// A search with no known kind.
    static let generic = NearbyLook(symbol: "magnifyingglass", tint: Color(uiColor: .systemGray))
    /// A place with no known kind.
    static let place = NearbyLook(symbol: "mappin", tint: Color(uiColor: .systemGray))

    private static let food = Color.orange
    private static let drink = Color.brown
    private static let road = Color.blue
    private static let green = Color.green
    private static let care = Color.pink
    private static let stay = Color.purple
    private static let shop = Color(red: 0.93, green: 0.62, blue: 0.08)
    private static let civic = Color.indigo
    private static let play = Color.teal

    private static let byCategory: [MKPointOfInterestCategory: NearbyLook] = [
        .restaurant: .init(symbol: "fork.knife", tint: food),
        .bakery: .init(symbol: "birthday.cake.fill", tint: food),
        .cafe: .init(symbol: "cup.and.saucer.fill", tint: drink),
        .brewery: .init(symbol: "mug.fill", tint: drink),
        .winery: .init(symbol: "wineglass.fill", tint: stay),
        .nightlife: .init(symbol: "wineglass.fill", tint: stay),
        .foodMarket: .init(symbol: "cart.fill", tint: green),
        .store: .init(symbol: "bag.fill", tint: shop),
        .gasStation: .init(symbol: "fuelpump.fill", tint: road),
        .evCharger: .init(symbol: "bolt.car.fill", tint: green),
        .parking: .init(symbol: "parkingsign", tint: road),
        .carRental: .init(symbol: "car.2.fill", tint: road),
        .airport: .init(symbol: "airplane", tint: road),
        .publicTransport: .init(symbol: "tram.fill", tint: road),
        .atm: .init(symbol: "banknote.fill", tint: green),
        .bank: .init(symbol: "building.columns.fill", tint: civic),
        .pharmacy: .init(symbol: "pills.fill", tint: care),
        .hospital: .init(symbol: "cross.case.fill", tint: care),
        .hotel: .init(symbol: "bed.double.fill", tint: stay),
        .campground: .init(symbol: "tent.fill", tint: green),
        .park: .init(symbol: "tree.fill", tint: green),
        .nationalPark: .init(symbol: "tree.fill", tint: green),
        .beach: .init(symbol: "beach.umbrella.fill", tint: play),
        .marina: .init(symbol: "sailboat.fill", tint: play),
        .fitnessCenter: .init(symbol: "dumbbell.fill", tint: play),
        .stadium: .init(symbol: "sportscourt.fill", tint: play),
        .amusementPark: .init(symbol: "sparkles", tint: play),
        .aquarium: .init(symbol: "fish.fill", tint: play),
        .zoo: .init(symbol: "pawprint.fill", tint: play),
        .movieTheater: .init(symbol: "film.fill", tint: stay),
        .theater: .init(symbol: "theatermasks.fill", tint: stay),
        .museum: .init(symbol: "building.columns.fill", tint: civic),
        .library: .init(symbol: "books.vertical.fill", tint: civic),
        .school: .init(symbol: "graduationcap.fill", tint: civic),
        .university: .init(symbol: "graduationcap.fill", tint: civic),
        .postOffice: .init(symbol: "envelope.fill", tint: civic),
        .police: .init(symbol: "shield.fill", tint: civic),
        .fireStation: .init(symbol: "flame.fill", tint: care),
        .laundry: .init(symbol: "washer.fill", tint: play),
        .restroom: .init(symbol: "toilet.fill", tint: civic)
    ]

    static func look(for category: MKPointOfInterestCategory?) -> NearbyLook {
        category.flatMap { byCategory[$0] } ?? place
    }
}

/// A kind of place a typed word can name. It gives the row its icon and the quick keys their search.
/// It is not a list of what can be searched: any words go to Apple.
struct NearbyKind: Identifiable {
    /// "Gas Stations": the row's title.
    let title: String
    /// "Gas Station": one of them.
    let single: String
    /// Typed words that mean this kind. A phrase has a space in it.
    let words: [String]
    let category: MKPointOfInterestCategory?
    let look: NearbyLook

    var id: String { title }

    init(_ title: String, _ single: String, _ words: [String], _ category: MKPointOfInterestCategory?,
         look: NearbyLook? = nil) {
        self.title = title
        self.single = single
        self.words = words
        self.category = category
        self.look = look ?? NearbyLook.look(for: category)
    }

    /// Phrases come before the single words they contain: "smoke shop" before "shop", "parking" before "park".
    static let all: [NearbyKind] = [
        .init("Car Washes", "Car Wash", ["car wash", "carwash"], nil,
              look: NearbyLook(symbol: "car.fill", tint: .teal)),
        .init("Car Rentals", "Car Rental", ["car rental", "rental car"], .carRental),
        .init("Auto Repair", "Auto Repair", ["auto repair", "mechanic", "oil change", "tire", "tires"], nil,
              look: NearbyLook(symbol: "wrench.and.screwdriver.fill", tint: Color(uiColor: .systemGray))),
        .init("Smoke Shops", "Smoke Shop", ["smoke shop", "smoke", "vape", "tobacco"], nil,
              look: NearbyLook(symbol: "smoke.fill", tint: Color(uiColor: .systemGray))),
        .init("EV Chargers", "EV Charger", ["ev charging", "ev charger", "ev", "charging", "charger"], .evCharger),
        .init("Post Offices", "Post Office", ["post office"], .postOffice),
        .init("Restaurants", "Restaurant",
              ["restaurant", "food", "eat", "dinner", "lunch", "breakfast", "pizza", "burger", "taco", "sushi", "diner"],
              .restaurant),
        .init("Coffee", "Coffee", ["coffee", "cafe", "espresso"], .cafe),
        .init("Gas Stations", "Gas Station", ["gas", "fuel", "petrol", "diesel", "gasoline"], .gasStation),
        .init("Groceries", "Grocery", ["grocery", "groceries", "supermarket", "market"], .foodMarket),
        .init("Pharmacies", "Pharmacy", ["pharmacy", "pharmacies", "drugstore", "drug store"], .pharmacy),
        .init("Hospitals", "Hospital", ["hospital", "urgent care", "emergency room", "clinic"], .hospital),
        .init("Hotels", "Hotel", ["hotel", "motel", "lodging", "inn"], .hotel),
        .init("Parking", "Parking", ["parking", "garage", "car park"], .parking),
        .init("ATMs", "ATM", ["atm", "atms", "cash machine"], .atm),
        .init("Banks", "Bank", ["bank"], .bank),
        .init("Bars", "Bar", ["bar", "bars", "pub", "pubs", "nightlife", "nightclub", "cocktail"], .nightlife),
        .init("Bakeries", "Bakery", ["bakery", "bakeries", "donut", "donuts"], .bakery),
        .init("Stores", "Store", ["store", "shop", "shopping", "mall", "outlet"], .store),
        .init("Gyms", "Gym", ["gym", "gyms", "fitness", "workout"], .fitnessCenter),
        .init("Parks", "Park", ["park", "playground"], .park),
        .init("Laundry", "Laundry", ["laundry", "laundromat", "dry cleaner"], .laundry),
        .init("Movie Theaters", "Movie Theater", ["movie", "movies", "cinema"], .movieTheater),
        .init("Libraries", "Library", ["library", "libraries"], .library),
        .init("Restrooms", "Restroom", ["restroom", "bathroom", "toilet"], .restroom),
        .init("Transit", "Transit Stop", ["transit", "subway", "train station", "bus stop"], .publicTransport)
    ]

    /// Words a driver puts around a kind of place: "gas station near me", "best coffee shop".
    private static let fillers: Set<String> = [
        "near", "nearby", "me", "around", "here", "close", "closest", "nearest", "by", "the", "a", "an", "in", "my",
        "area", "to", "find", "open", "now", "best", "good", "cheap", "hour", "hours", "station", "stations",
        "store", "stores", "shop", "shops", "place", "places", "spot", "spots"
    ]

    /// The kind a typed text asks for, when the text is a kind of place and nothing else: "coffee",
    /// "gas station near me", "smoke shop". A name that only has such a word in it ("Millennium Park",
    /// "Joe's Coffee") is a place, not a kind, and gets nil. This decides whether Search Nearby is offered.
    static func asked(by text: String) -> NearbyKind? {
        let typed = text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        guard !typed.isEmpty else { return nil }
        // A finished word wins over one still being typed: "park" is Parks, not the start of "parking".
        for typing in [false, true] {
            let kind = all.first { kind in
                kind.words.contains { key in asks(typed, for: key, typing: typing) }
            }
            if let kind { return kind }
        }
        return nil
    }

    /// Whether the typed words are this key, in order, with only filler words around it. With `typing`,
    /// the last word typed may be unfinished: it counts from its third letter, or as the start of a filler.
    private static func asks(_ typed: [String], for key: String, typing: Bool) -> Bool {
        let wanted = key.split(separator: " ").map(String.init)
        guard !wanted.isEmpty, typed.count >= wanted.count else { return false }
        let last = typed.count - 1
        for start in 0...(typed.count - wanted.count) {
            let end = start + wanted.count
            let fits = wanted.indices.allSatisfy { index -> Bool in
                let word = typed[start + index]
                let want = wanted[index]
                if word == want { return true }
                if word == want + "s" || word == want + "es" { return true }
                return typing && start + index == last && word.count >= 3 && want.hasPrefix(word)
            }
            guard fits else { continue }
            let around = typed.indices.filter { $0 < start || $0 >= end }
            let plain = around.allSatisfy { index -> Bool in
                let word = typed[index]
                if fillers.contains(word) { return true }
                return typing && index == last && fillers.contains { $0.hasPrefix(word) }
            }
            if plain { return true }
        }
        return false
    }

    /// The kind a text has a word of, if any: "Joe's Coffee" is Coffee. It picks an icon for a suggestion or
    /// a search, and never decides that a row is offered. A word still being typed counts from its third
    /// letter, and a plural counts as its word.
    static func matching(_ text: String) -> NearbyKind? {
        let lowered = text.lowercased()
        let typed = lowered.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        return all.first { kind in
            kind.words.contains { key in
                if key.contains(" ") { return lowered.contains(key) }
                return typed.contains { word in
                    word == key || (word.count >= 3 && key.hasPrefix(word)) || (key.count >= 4 && word.hasPrefix(key))
                }
            }
        }
    }

    /// The quick keys under an empty Search field, in the order shown.
    static let chips: [NearbyChip] = [
        ("Food", "Restaurants"), ("Gas", "Gas Stations"), ("Coffee", "Coffee"), ("Groceries", "Groceries"),
        ("Pharmacy", "Pharmacies"), ("Hotels", "Hotels"), ("Parking", "Parking"), ("ATM", "ATMs"),
        ("EV charging", "EV Chargers"), ("Hospitals", "Hospitals"), ("Bars", "Bars"), ("Shopping", "Stores"),
        ("Car wash", "Car Washes")
    ].compactMap { label, title in
        all.first { $0.title == title }.map { NearbyChip(label: label, kind: $0) }
    }
}

/// One quick key: a kind of place searched around the driver in one tap.
struct NearbyChip: Identifiable {
    let label: String
    let kind: NearbyKind

    /// "food", "ev-charging": the end of the key's identifier.
    var id: String { label.lowercased().replacingOccurrences(of: " ", with: "-") }
    var topic: NearbyTopic { NearbyTopic(kind, byCategory: true) }
}

// MARK: Values

/// One search that can be run around the driver: "Coffee, Search Nearby".
struct NearbyTopic: Identifiable {
    let title: String
    /// The words Apple is asked for.
    let term: String
    let category: MKPointOfInterestCategory?
    var look: NearbyLook
    /// A quick key asks for its category around the driver before it asks in words.
    var byCategory = false
    /// Apple's own suggestion for this search, when it made one.
    fileprivate var completion: MKLocalSearchCompletion?

    var id: String { title.lowercased() }

    init(_ kind: NearbyKind, byCategory: Bool = false) {
        title = kind.title
        term = kind.title
        category = kind.category
        look = kind.look
        self.byCategory = byCategory && kind.category != nil
    }

    /// The typed words themselves, when Apple suggested nothing and places still came back.
    init(typed text: String, look: NearbyLook) {
        title = text.prefix(1).uppercased() + text.dropFirst()
        term = text
        category = nil
        self.look = look
    }

    fileprivate init(_ completion: MKLocalSearchCompletion, look: NearbyLook) {
        title = completion.title
        term = completion.title
        category = nil
        self.look = look
        self.completion = completion
    }
}

/// One named place a nearby search found.
struct NearbyResult: Identifiable {
    let id: UUID
    let place: NavigationPlace
    let name: String
    /// Street and town, as far as they are known.
    let address: String
    /// From the driver, when the driver's position is known.
    let meters: Double?
    let look: NearbyLook

    var coordinate: CLLocationCoordinate2D { place.mapItem.placemark.coordinate }

    /// "0.4 mi  ·  120 Main St, Springfield"
    var detail: String {
        [meters.map(NavigationFormat.distance), address.isEmpty ? nil : address].compactMap { $0 }
            .joined(separator: "  ·  ")
    }

    /// The same for VoiceOver and for tests: the name, then how far, then where.
    var spoken: String {
        [name, meters.map { "\(NavigationFormat.distance($0)) away" }, address.isEmpty ? nil : address]
            .compactMap { $0 }.joined(separator: ", ")
    }

    init(place: NavigationPlace, address: String, meters: Double?, look: NearbyLook) {
        id = place.id
        self.place = place
        name = place.title
        self.address = address
        self.meters = meters
        self.look = look
    }

    init(_ item: MKMapItem, near origin: CLLocationCoordinate2D?, fallback: NearbyLook) {
        let mark = item.placemark
        let street = [mark.subThoroughfare, mark.thoroughfare].compactMap { $0 }.joined(separator: " ")
        let lines: [String?] = [street, mark.locality]
        let address = lines.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
        let meters = origin.map { from in
            CLLocation(latitude: from.latitude, longitude: from.longitude)
                .distance(from: CLLocation(latitude: mark.coordinate.latitude, longitude: mark.coordinate.longitude))
        }
        let look = item.pointOfInterestCategory.map { NearbyLook.look(for: $0) } ?? fallback
        self.init(place: NavigationPlace(item), address: address, meters: meters, look: look)
    }
}

/// The search that was run. Its results are the list in the drawer and the pins on the map.
struct NearbyList: Identifiable {
    /// New for every answer, so the map frames each answer once.
    let id = UUID()
    let topic: NearbyTopic
    var results: [NearbyResult] = []
    var loading = false
    /// Apple could not be asked. An empty answer is not a failure.
    var failed = false
}

// MARK: Model

/// What is being typed (a row that searches nearby, and the nearest places under it) and, apart from it,
/// the search that was run. The run search stays until it is closed: choosing one of its places clears the
/// typed text, and the list must be there to come back to.
@MainActor @Observable
final class NearbySearch {
    private(set) var topics: [NearbyTopic] = []
    private(set) var previews: [NearbyResult] = []
    private(set) var list: NearbyList?

    @ObservationIgnored private let fixture: Bool
    @ObservationIgnored private let backend = NearbyBackend()
    @ObservationIgnored private var query = ""
    @ObservationIgnored private var typed = UUID()
    @ObservationIgnored private var typing: Task<Void, Never>?
    /// Apple's suggestions for the typed text. Nil until it has answered.
    @ObservationIgnored private var offered: [NearbyTopic]?
    @ObservationIgnored private var listed = UUID()
    @ObservationIgnored private var listing: Task<Void, Never>?

    init() {
        // A test launch carries one of the app's own arguments. It never asks Apple.
        fixture = ProcessInfo.processInfo.arguments.contains { $0.hasPrefix("-Redline") }
    }

    /// The text in Search changed. One suggestion request and one place search follow, once typing rests.
    func update(_ raw: String, near origin: CLLocationCoordinate2D?) {
        let text = NavigationSearch.normalized(raw)
        guard text != query else { return }
        query = text
        stopTyping()
        // Two letters at least. Text that starts with a number is an address.
        guard text.count >= 2, let first = text.first, !first.isNumber else {
            topics = []
            previews = []
            return
        }
        let kind = NearbyKind.asked(by: text)
        if fixture {
            topics = kind.map { [NearbyTopic($0)] } ?? []
            previews = kind.map { Array(NearbyFixture.results(for: $0, near: origin).prefix(4)) } ?? []
            return
        }
        // A word that names a kind of place gets its row at once. What was shown for the last text stays
        // until Apple answers for this one, so the rows do not blink between letters.
        if topics.isEmpty, let kind { topics = [NearbyTopic(kind)] }
        let token = typed
        typing = Task { [weak self] in
            guard let self else { return }
            do { try await Task.sleep(for: .milliseconds(450)) } catch { return }
            guard !Task.isCancelled, self.typed == token else { return }
            self.backend.complete(text, near: origin) { [weak self] completions in
                guard let self, self.typed == token else { return }
                var seen = Set<String>()
                self.offered = completions.filter { seen.insert($0.title.lowercased()).inserted }.prefix(2).map {
                    NearbyTopic($0, look: NearbyKind.matching($0.title)?.look ?? kind?.look ?? .generic)
                }
                self.settle(text, kind: kind)
            }
            do {
                let items = try await self.backend.places(matching: text, near: origin)
                guard !Task.isCancelled, self.typed == token else { return }
                self.previews = Array(Self.results(items, near: origin, fallback: kind?.look ?? .place, reach: NearbyRadius.meters)
                    .prefix(8))
            } catch {
                guard !Task.isCancelled, self.typed == token else { return }
                self.previews = []
            }
            self.settle(text, kind: kind)
        }
    }

    /// Search was closed or cleared. The run search is not touched.
    func clearTyping() {
        query = ""
        stopTyping()
        topics = []
        previews = []
    }

    /// Runs a search around the driver. Its places replace any list that was open.
    func open(_ topic: NearbyTopic, near origin: CLLocationCoordinate2D?) {
        stopListing()
        if fixture {
            let kind = NearbyKind.matching(topic.term)
            list = NearbyList(topic: topic, results: kind.map { NearbyFixture.results(for: $0, near: origin) } ?? [])
            return
        }
        list = NearbyList(topic: topic, loading: true)
        let token = listed
        listing = Task { [weak self] in
            guard let self else { return }
            do {
                let items = try await self.backend.places(for: topic, near: origin)
                guard !Task.isCancelled, self.listed == token else { return }
                let results = Self.results(items, near: origin, fallback: topic.look, reach: NearbyRadius.meters)
                self.list = NearbyList(topic: topic, results: Array(results.prefix(25)))
            } catch {
                guard !Task.isCancelled, self.listed == token else { return }
                let nothing = (error as? MKError)?.code == .placemarkNotFound
                self.list = NearbyList(topic: topic, failed: !nothing)
            }
        }
    }

    func closeList() {
        stopListing()
        list = nil
    }

    private func stopTyping() {
        typed = UUID()
        typing?.cancel()
        typing = nil
        offered = nil
        backend.cancelTyping()
    }

    private func stopListing() {
        listed = UUID()
        listing?.cancel()
        listing = nil
        backend.cancelList()
    }

    /// Apple's suggestion leads. Without one, a word that names a kind keeps its row, and words that
    /// brought back several places get a row of their own. One place or two is a name, not a kind.
    private func settle(_ text: String, kind: NearbyKind?) {
        let common = Self.commonLook(previews)
        if let offered, !offered.isEmpty {
            topics = offered.map { topic in
                var topic = topic
                if topic.look == .generic, let common { topic.look = common }
                return topic
            }
        } else if let kind {
            topics = [NearbyTopic(kind)]
        } else if offered != nil, previews.count >= 3 {
            topics = [NearbyTopic(typed: text, look: common ?? .generic)]
        } else if offered != nil {
            topics = []
        }
    }

    /// The look most of the places share, when most of them have a known kind.
    private static func commonLook(_ results: [NearbyResult]) -> NearbyLook? {
        var counts: [String: (look: NearbyLook, count: Int)] = [:]
        for result in results where result.look != .place {
            counts[result.look.symbol, default: (result.look, 0)].count += 1
        }
        guard let best = counts.values.max(by: { $0.count < $1.count }), best.count * 2 >= results.count else {
            return nil
        }
        return best.look
    }

    /// Named places within reach, nearest first, each listed once.
    private static func results(_ items: [MKMapItem], near origin: CLLocationCoordinate2D?, fallback: NearbyLook,
                                reach: Double) -> [NearbyResult] {
        var seen = Set<String>()
        var found: [NearbyResult] = []
        for item in items {
            let coordinate = item.placemark.coordinate
            guard CLLocationCoordinate2DIsValid(coordinate) else { continue }
            let result = NearbyResult(item, near: origin, fallback: fallback)
            if let meters = result.meters, meters > reach { continue }
            let key = "\(result.name.lowercased())|\(Int(coordinate.latitude * 5000))|\(Int(coordinate.longitude * 5000))"
            if seen.insert(key).inserted { found.append(result) }
        }
        return found.sorted { ($0.meters ?? .greatestFiniteMagnitude) < ($1.meters ?? .greatestFiniteMagnitude) }
    }
}

/// How far quick searches reach around the driver, in miles. Set in Settings; 50 miles unless changed.
enum NearbyRadius {
    static let key = "nearby.radiusMiles"
    static let choices = [5, 10, 25, 50, 100]
    static let defaultMiles = 50

    static var miles: Int { miles(in: .standard) }

    static func miles(in defaults: UserDefaults) -> Int {
        let stored = defaults.integer(forKey: key)
        return choices.contains(stored) ? stored : defaultMiles
    }

    static var meters: Double { Double(miles) * 1_609.344 }
}

/// Apple's side of the search. The suggestion request and the two place searches are held apart, so the
/// typed text can be cancelled without touching the list that is loading.
@MainActor
private final class NearbyBackend: NSObject, MKLocalSearchCompleterDelegate {
    private var completer: MKLocalSearchCompleter?
    private var receive: (([MKLocalSearchCompletion]) -> Void)?
    private var typingSearch: MKLocalSearch?
    private var listSearch: MKLocalSearch?

    private func region(around origin: CLLocationCoordinate2D, meters: Double) -> MKCoordinateRegion {
        MKCoordinateRegion(center: origin, latitudinalMeters: meters, longitudinalMeters: meters)
    }

    /// Apple's suggested searches for a typed text: the ones it offers to run nearby.
    func complete(_ text: String, near origin: CLLocationCoordinate2D?,
                  receive: @escaping ([MKLocalSearchCompletion]) -> Void) {
        completer?.delegate = nil
        completer?.cancel()
        let completer = MKLocalSearchCompleter()
        completer.resultTypes = [.query]
        if let origin { completer.region = region(around: origin, meters: NearbyRadius.meters * 2) }
        self.completer = completer
        self.receive = receive
        completer.delegate = self
        completer.queryFragment = text
    }

    func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        guard completer === self.completer else { return }
        receive?(completer.results)
    }

    func completer(_ completer: MKLocalSearchCompleter, didFailWithError error: Error) {
        guard completer === self.completer else { return }
        receive?([])
    }

    /// Businesses and landmarks for a typed text, around the driver.
    func places(matching text: String, near origin: CLLocationCoordinate2D?) async throws -> [MKMapItem] {
        typingSearch?.cancel()
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = text
        request.resultTypes = [.pointOfInterest]
        if let origin { request.region = region(around: origin, meters: NearbyRadius.meters * 2) }
        let search = MKLocalSearch(request: request)
        typingSearch = search
        defer { if typingSearch === search { typingSearch = nil } }
        let response = try await search.start()
        try Task.checkCancellation()
        return response.mapItems
    }

    /// The places of a search that was run. A quick key asks for its category around the driver first.
    func places(for topic: NearbyTopic, near origin: CLLocationCoordinate2D?) async throws -> [MKMapItem] {
        listSearch?.cancel()
        if topic.byCategory, let category = topic.category, let origin {
            let request = MKLocalPointsOfInterestRequest(center: origin,
                radius: min(NearbyRadius.meters, MKLocalPointsOfInterestRequest.maxRadius))
            request.pointOfInterestFilter = MKPointOfInterestFilter(including: [category])
            if let items = try? await run(MKLocalSearch(request: request)), !items.isEmpty { return items }
            try Task.checkCancellation()
        }
        let request: MKLocalSearch.Request
        if let completion = topic.completion {
            request = MKLocalSearch.Request(completion: completion)
        } else {
            request = MKLocalSearch.Request()
            request.naturalLanguageQuery = topic.term
        }
        request.resultTypes = [.pointOfInterest]
        if let origin { request.region = region(around: origin, meters: NearbyRadius.meters * 2) }
        return try await run(MKLocalSearch(request: request))
    }

    private func run(_ search: MKLocalSearch) async throws -> [MKMapItem] {
        listSearch = search
        defer { if listSearch === search { listSearch = nil } }
        let response = try await search.start()
        try Task.checkCancellation()
        return response.mapItems
    }

    func cancelTyping() {
        completer?.delegate = nil
        completer?.cancel()
        completer = nil
        receive = nil
        typingSearch?.cancel()
        typingSearch = nil
    }

    func cancelList() {
        listSearch?.cancel()
        listSearch = nil
    }
}

/// Made-up places for test launches: six of each kind around the fixture position, with invented names
/// and addresses. Nothing here is a real business.
enum NearbyFixture {
    private static let names = ["Harbor", "Maple", "Summit", "Juniper", "Lantern", "Copper"]

    static func results(for kind: NearbyKind, near origin: CLLocationCoordinate2D?) -> [NearbyResult] {
        let center = origin ?? NavigationFixture.position.coordinate
        let turn = kind.title.unicodeScalars.reduce(0) { ($0 + Int($1.value)) % 360 }
        return names.enumerated().map { index, name in
            let meters = 320.0 + Double(index) * 410
            let bearing = Double((turn + index * 97) % 360) * .pi / 180
            let latitude = center.latitude + meters * cos(bearing) / 111_320
            let longitude = center.longitude + meters * sin(bearing) / (111_320 * cos(center.latitude * .pi / 180))
            let street = "\(100 + index * 120) Sample St"
            let mark = MKPlacemark(coordinate: .init(latitude: latitude, longitude: longitude),
                                   addressDictionary: ["Street": street, "City": "Chicago", "State": "IL"])
            let item = MKMapItem(placemark: mark)
            item.name = "\(name) \(kind.single)"
            item.pointOfInterestCategory = kind.category
            return NearbyResult(place: NavigationPlace(item), address: "\(street), Chicago", meters: meters,
                                look: kind.look)
        }
    }
}

// MARK: Views

/// The round icon of a kind of place.
struct NearbyIcon: View {
    let look: NearbyLook
    var size: CGFloat = 32

    var body: some View {
        Image(systemName: look.symbol)
            .font(.system(size: size * 0.44, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(look.tint.gradient, in: Circle())
            .accessibilityHidden(true)
    }
}

/// A row with a round icon: a search to run nearby, or one place with how far and where.
struct NearbyRow: View {
    let look: NearbyLook
    let title: String
    let detail: String
    @Environment(\.cockpit) private var palette

    var body: some View {
        HStack(spacing: 12) {
            NearbyIcon(look: look)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(palette.ink)
                if !detail.isEmpty {
                    Text(detail)
                        .font(.footnote)
                        .monospacedDigit()
                        .foregroundStyle(palette.inkSoft)
                        .lineLimit(2)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
        .contentShape(Rectangle())
    }
}

/// The quick keys under an empty Search field: one row that swipes sideways.
struct NearbyChips: View {
    let pick: (NearbyTopic) -> Void
    @Environment(\.cockpit) private var palette

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(NearbyKind.chips) { chip in
                    Button { pick(chip.topic) } label: {
                        HStack(spacing: 6) {
                            Image(systemName: chip.kind.look.symbol)
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(chip.kind.look.tint)
                                .accessibilityHidden(true)
                            Text(chip.label)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(palette.ink)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 12)
                        .frame(minHeight: 36)
                        .background(palette.well, in: Capsule())
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(chip.kind.title) nearby")
                    .accessibilityIdentifier("search.chip.\(chip.id)")
                }
            }
            .padding(.horizontal, 4)
        }
        .scrollIndicators(.hidden)
    }
}

/// The places of a search that was run, nearest first. They scroll inside the height the drawer gives.
struct NearbyResults: View {
    let list: NearbyList
    let height: CGFloat
    let choose: (NearbyResult) -> Void
    let retry: () -> Void
    /// Reports the rows' full height, so the drawer's stops never sit above or below what there is to show.
    var measure: (CGFloat) -> Void = { _ in }
    @Environment(\.cockpit) private var palette
    @State private var measured: CGFloat = 0

    var body: some View {
        ScrollView {
            rows.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { measured = $0; measure($0) }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: min(height, max(44, measured)))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("search.nearbyList")
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: 0) {
            if list.loading {
                ProgressView("Searching nearby")
                    .frame(maxWidth: .infinity, minHeight: 64)
            } else if list.results.isEmpty {
                empty
            } else {
                ForEach(Array(list.results.enumerated()), id: \.element.id) { index, result in
                    Button { choose(result) } label: {
                        NearbyRow(look: result.look, title: result.name, detail: result.detail)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(result.spoken)
                    .accessibilityIdentifier("search.result.\(index)")
                    if index < list.results.count - 1 {
                        Rectangle().fill(palette.hairline).frame(height: 1).padding(.leading, 56)
                    }
                }
            }
        }
        .padding(.top, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var empty: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(list.failed ? "Search is unavailable. Check your connection and try again."
                 : "Nothing found nearby for \(list.topic.title).")
                .font(.subheadline)
                .foregroundStyle(palette.inkSoft)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("search.nearbyEmpty")
            if list.failed {
                Button("Try again", action: retry)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(palette.ink)
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("search.nearbyRetry")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }
}
