import Foundation

// The guidance the iPhone sends to Redline on Apple Watch, and the decisions the watch makes from it.
// The app and the watch app both compile this file, so it uses Foundation and nothing of the app's.

/// One snapshot of guidance for the watch. Sent as a dictionary of plain values through Watch Connectivity.
struct WatchNavState: Codable, Equatable, Sendable {
    enum Phase: String, Codable, Sendable {
        case idle, guiding, paused, rerouting, arrived
    }

    var phase: Phase
    var destination: String
    var instruction: String
    /// A maneuver symbol name, as `ManeuverArt` draws it.
    var symbol: String
    var maneuverMeters: Double?
    /// Where the next maneuver is, so the watch can count down with its own GPS between phone updates.
    var maneuverLatitude: Double?
    var maneuverLongitude: Double?
    /// The maneuver after the next one, when it comes soon after.
    var thenSymbol: String?
    var arrival: Date?
    var metersRemaining: Double?
    var speedLimitMPH: Int?
    /// Changes with every new maneuver, so the watch taps once per turn.
    var turnID: String
    /// The next maneuvers, the current one first, so the watch keeps tapping from its own GPS while the
    /// phone's messages wait (the watch app is in the background or the phone is out of reach).
    var upcoming: [WatchTurn] = []
    var sentAt: Date

    static let idle = WatchNavState(phase: .idle, destination: "", instruction: "", symbol: "arrow.up",
                                    turnID: "", sentAt: .distantPast)

    var isActive: Bool { phase != .idle }

    // MARK: Transport

    static let messageKey = "nav"

    func message() -> [String: Any] {
        guard let data = try? JSONEncoder().encode(self) else { return [:] }
        return [Self.messageKey: data]
    }

    init?(message: [String: Any]) {
        guard let data = message[Self.messageKey] as? Data,
              let state = try? JSONDecoder().decode(WatchNavState.self, from: data) else { return nil }
        self = state
    }

    init(phase: Phase, destination: String, instruction: String, symbol: String, maneuverMeters: Double? = nil,
         maneuverLatitude: Double? = nil, maneuverLongitude: Double? = nil, thenSymbol: String? = nil,
         arrival: Date? = nil, metersRemaining: Double? = nil, speedLimitMPH: Int? = nil, turnID: String,
         upcoming: [WatchTurn] = [], sentAt: Date) {
        self.phase = phase
        self.destination = destination
        self.instruction = instruction
        self.symbol = symbol
        self.maneuverMeters = maneuverMeters
        self.maneuverLatitude = maneuverLatitude
        self.maneuverLongitude = maneuverLongitude
        self.thenSymbol = thenSymbol
        self.arrival = arrival
        self.metersRemaining = metersRemaining
        self.speedLimitMPH = speedLimitMPH
        self.turnID = turnID
        self.upcoming = upcoming
        self.sentAt = sentAt
    }
}

/// When the iPhone sends a new state to the watch. Maneuver changes and the final approach go at once,
/// the countdown in steps, and a heartbeat keeps the watch from showing old figures.
struct WatchNavPacing {
    static let heartbeat: TimeInterval = 20
    static let gap: TimeInterval = 4
    static let closeGap: TimeInterval = 1
    /// Inside this distance of the turn, the countdown updates each second.
    static let close = 400.0

    private(set) var sent: WatchNavState?

    mutating func shouldSend(_ state: WatchNavState, at now: Date) -> Bool {
        var send = true
        if let sent {
            let elapsed = now.timeIntervalSince(sent.sentAt)
            let changed = state.phase != sent.phase || state.turnID != sent.turnID || state.instruction != sent.instruction
                || state.speedLimitMPH != sent.speedLimitMPH
            let close = (state.maneuverMeters ?? .infinity) < Self.close
            send = changed || elapsed >= Self.heartbeat || elapsed >= (close ? Self.closeGap : Self.gap)
        }
        if send { sent = state }
        return send
    }
}

/// The taps on the wrist for a turn: one heads-up a little before it, then the turn itself, each once.
/// Left and right feel different, like Apple Maps, so the driver knows the side without looking.
struct WatchTurnCues {
    enum Cue: Equatable {
        /// The turn is coming up.
        case prepare(side: Int?)
        /// Turn now.
        case turn(side: Int?)
        case arrived
    }

    /// The heads-up comes about this many seconds before the turn at the car's speed, never under `prepareFloor`.
    static let prepareSeconds: TimeInterval = 20
    static let prepareFloor = 150.0
    static let prepareCeiling = 1_600.0
    /// The turn tap comes about this many seconds before the turn, never under `turnFloor`.
    static let turnSeconds: TimeInterval = 4
    static let turnFloor = 40.0
    /// A phone state younger than this is used as is; older, the watch steps through the turns itself.
    static let freshSeconds: TimeInterval = 6

    private var prepared: String?
    private var turned: String?
    private var arrivedFor: String?

    init() {}

    static func side(of symbol: String) -> Int? {
        if symbol.hasSuffix(".left") { return -1 }
        if symbol.hasSuffix(".right") || symbol.hasPrefix("arrow.triangle.turn.up.right") { return 1 }
        return nil
    }

    static func prepareMeters(speed: Double) -> Double {
        min(prepareCeiling, max(prepareFloor, speed * prepareSeconds))
    }

    static func turnMeters(speed: Double) -> Double {
        max(turnFloor, speed * turnSeconds)
    }

    /// The cue due now for the turn `id`, if any. `meters` is the best distance to it, `speed` in m/s.
    mutating func cue(turn id: String, symbol: String, meters: Double, speed: Double) -> Cue? {
        guard !id.isEmpty else { return nil }
        let side = Self.side(of: symbol)
        let speed = max(0, speed)
        if meters <= Self.turnMeters(speed: speed) {
            guard turned != id else { return nil }
            turned = id
            prepared = id
            return .turn(side: side)
        }
        if meters <= Self.prepareMeters(speed: speed) {
            guard prepared != id else { return nil }
            prepared = id
            return .prepare(side: side)
        }
        return nil
    }

    /// The arrival cue, once per destination.
    mutating func arrived(at destination: String) -> Cue? {
        guard arrivedFor != destination else { return nil }
        arrivedFor = destination
        return .arrived
    }

    mutating func reset() {
        prepared = nil
        turned = nil
        arrivedFor = nil
    }
}

/// A maneuver ahead, where it is and how it looks.
struct WatchTurn: Codable, Equatable, Sendable, Identifiable {
    var id: String
    var instruction: String
    var symbol: String
    var latitude: Double
    var longitude: Double

    static func id(latitude: Double, longitude: Double, symbol: String) -> String {
        String(format: "%.4f,%.4f|", latitude, longitude) + symbol
    }
}

/// Steps through the phone's list of upcoming turns with the watch's own GPS, for when the phone's
/// messages are late. A turn counts as passed once the watch came close to it and is moving away again.
struct WatchTurnTracker {
    /// Closer than this, a turn is done.
    static let passMeters = 25.0
    /// Within this of a turn, moving away by `awayMeters` past the closest point means it was passed.
    static let nearMeters = 90.0
    static let awayMeters = 35.0

    private(set) var passed: Set<String> = []
    private var closest: [String: Double] = [:]

    /// The current target turn and its straight-line distance, after taking in a watch position.
    mutating func target(in turns: [WatchTurn], latitude: Double, longitude: Double) -> (turn: WatchTurn, meters: Double)? {
        for turn in turns where !passed.contains(turn.id) {
            let meters = Self.meters(latitude, longitude, turn.latitude, turn.longitude)
            let best = min(closest[turn.id] ?? .infinity, meters)
            closest[turn.id] = best
            if meters <= Self.passMeters || (best <= Self.nearMeters && meters - best >= Self.awayMeters) {
                passed.insert(turn.id)
                continue
            }
            return (turn, meters)
        }
        return nil
    }

    /// The phone's own position on the route wins: turns before its current one are passed.
    mutating func phoneIsAt(_ current: String, in turns: [WatchTurn]) {
        guard let index = turns.firstIndex(where: { $0.id == current }) else { return }
        for turn in turns[..<index] { passed.insert(turn.id) }
    }

    mutating func reset() {
        passed = []
        closest = [:]
    }

    static func meters(_ lat1: Double, _ lon1: Double, _ lat2: Double, _ lon2: Double) -> Double {
        let radius = 6_371_000.0
        let p1 = lat1 * .pi / 180, p2 = lat2 * .pi / 180
        let dp = (lat2 - lat1) * .pi / 180, dl = (lon2 - lon1) * .pi / 180
        let a = sin(dp / 2) * sin(dp / 2) + cos(p1) * cos(p2) * sin(dl / 2) * sin(dl / 2)
        return 2 * radius * atan2(sqrt(a), sqrt(1 - a))
    }
}

/// Short distance text for the wrist: feet close in, tenths of a mile beyond.
enum WatchFormat {
    static func distance(_ meters: Double) -> String {
        if meters < 245 {
            let feet = max(50, (meters / 0.3048 / 50).rounded() * 50)
            return "\(Int(feet)) ft"
        }
        let miles = meters / 1_609.344
        return miles < 10 ? String(format: "%.1f mi", miles) : "\(Int(miles.rounded())) mi"
    }
}
