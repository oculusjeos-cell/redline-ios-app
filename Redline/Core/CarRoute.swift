import Foundation

/// One port of the current audio route, reduced to what car detection needs.
/// AVAudioSession port descriptions cannot be built in tests, so the route is read into these first.
struct AudioPort: Equatable, Sendable {
    enum Kind: Sendable { case bluetooth, carPlay, other }
    let kind: Kind
    let name: String
}

/// Which car, if any, is on the audio route. Pure, so tests can feed it routes.
enum CarRoute {
    /// Personal audio uses the same Bluetooth port types as a car, so it is told apart by name.
    private static let personalAudio = ["airpods", "beats", "buds", "headphone", "headset", "earbud", "earphone",
                                        "jabra", "bose qc", "wh-1000", "wf-1000", "soundcore", "hearing"]

    static func isPersonalAudio(_ name: String) -> Bool {
        let folded = name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        return personalAudio.contains { folded.contains($0) }
    }

    /// The car on this route now, already connected or just arrived. The known car wins. Otherwise a Bluetooth
    /// device that is not personal audio counts, and CarPlay always counts. CarPlay usually reports the generic
    /// name "CarPlay", so the car's own Bluetooth name is preferred when both are present.
    static func car(in ports: [AudioPort], known: String?) -> String? {
        let named = ports.compactMap { port -> AudioPort? in
            let name = port.name.trimmingCharacters(in: .whitespacesAndNewlines)
            return name.isEmpty || port.kind == .other ? nil : AudioPort(kind: port.kind, name: name)
        }
        if let known, let match = named.first(where: { $0.name.caseInsensitiveCompare(known) == .orderedSame }) { return match.name }
        let bluetooth = named.first { $0.kind == .bluetooth && !isPersonalAudio($0.name) }
        if let carPlay = named.first(where: { $0.kind == .carPlay }) { return bluetooth?.name ?? carPlay.name }
        return bluetooth?.name
    }

    /// Names of the car-capable ports on a route, for the parked-car lane.
    static func names(in ports: [AudioPort]) -> [String] {
        Set(ports.filter { $0.kind != .other }.map { $0.name.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }).sorted()
    }
}

/// Which car stayed connected through a drive. A name counts once it was on the route for at least half the
/// drive and two minutes, so a speaker passed at a stop or a short call does not become the car.
struct CarSighting: Equatable, Sendable {
    static let shortest: TimeInterval = 120

    private(set) var current: String?
    private var since: Date?
    private var presence: [String: TimeInterval] = [:]

    /// The route at `date`. Out-of-order observations are ignored.
    mutating func observe(_ car: String?, at date: Date) {
        if let since {
            guard date >= since else { return }
            if let current { presence[current, default: 0] += date.timeIntervalSince(since) }
        }
        current = car
        since = date
    }

    /// The car of a drive from `start` to `end`, or nil when none stayed long enough.
    func car(from start: Date, to end: Date) -> String? {
        var totals = presence
        if let current, let since, end > since { totals[current, default: 0] += end.timeIntervalSince(since) }
        let span = end.timeIntervalSince(start)
        guard let best = totals.max(by: { $0.value < $1.value || ($0.value == $1.value && $0.key > $1.key) }),
              best.value >= Self.shortest, best.value >= span / 2 else { return nil }
        return best.key
    }
}
