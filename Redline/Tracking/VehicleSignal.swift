import Foundation

enum VehicleAutomationMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case off, bluetoothAudio, bluetoothAndFocus, carPlay

    var id: Self { self }

    var title: String {
        switch self {
        case .off: "Off"
        case .bluetoothAudio: "Bluetooth audio route"
        case .bluetoothAndFocus: "Bluetooth + Driving Focus"
        case .carPlay: "CarPlay"
        }
    }
}

struct VehicleTransition: Codable, Equatable, Sendable {
    let id: UUID
    let connected: Bool
    let observedAt: Date

    var deadline: Date { observedAt.addingTimeInterval(60) }
    var startExpiration: Date { deadline.addingTimeInterval(120) }
}

struct VehicleSignal: Codable, Equatable, Sendable {
    private(set) var connected: Bool?
    private(set) var pending: VehicleTransition?
    private(set) var deferredStop: VehicleTransition?
    private var latestChange: Date?

    @discardableResult
    mutating func receive(connected: Bool, at date: Date) -> VehicleTransition? {
        guard latestChange.map({ date >= $0 }) ?? true else { return nil }
        guard self.connected != connected else { return pending }
        self.connected = connected
        latestChange = date
        let transition = VehicleTransition(id: UUID(), connected: connected, observedAt: date)
        pending = transition
        return transition
    }

    mutating func takeReady(at date: Date, token: UUID? = nil) -> VehicleTransition? {
        guard let pending, token == nil || token == pending.id, date >= pending.deadline else { return nil }
        self.pending = nil
        // A late Shortcuts run or an old persisted connect signal cannot start a new trip hours later.
        guard !pending.connected || date < pending.startExpiration else { return nil }
        return pending
    }

    mutating func deferElapsedStop(at date: Date) {
        guard let pending, !pending.connected, date >= pending.deadline else { return }
        if deferredStop == nil { deferredStop = pending }
        self.pending = nil
    }

    mutating func takeDeferredStop() -> VehicleTransition? {
        let stop = deferredStop
        deferredStop = nil
        return stop
    }

    mutating func cancelDisconnect(at date: Date) {
        guard let pending, !pending.connected, date >= pending.observedAt, date < pending.deadline else { return }
        self.pending = nil
        connected = nil
        latestChange = date
    }

    mutating func cancelStart(resetConnection: Bool = false) {
        guard pending?.connected == true else { return }
        pending = nil
        if resetConnection { connected = nil }
    }
}

struct VehicleAutomationState: Codable, Equatable, Sendable {
    var mode = VehicleAutomationMode.off
    var name = ""
    var signal = VehicleSignal()

    func matches(name: String) -> Bool {
        !self.name.isEmpty && self.name.caseInsensitiveCompare(name.trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame
    }
}
