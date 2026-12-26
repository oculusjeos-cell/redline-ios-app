import AVFAudio
import Foundation
import Observation

/// The car on the audio route. Nothing to set up: Redline learns the car from the Bluetooth or CarPlay route
/// that stays connected through a drive. It only assists recording. Motion and routes start trips; the car
/// names them, ends them sooner once it disconnects, and marks where it was parked.
@MainActor @Observable
final class CarConnection {
    /// The car Redline knows: learned from drives, or the name typed into an older vehicle setup.
    private(set) var name: String?
    /// The car on the audio route right now.
    private(set) var connectedName: String?

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let fixture: Bool
    @ObservationIgnored private var observer: (any NSObjectProtocol)?
    @ObservationIgnored private var deadlineTask: Task<Void, Never>?
    @ObservationIgnored private var parkingPending: VehicleTransition?
    @ObservationIgnored private var parkingDisconnected = false
    /// A car came onto the route.
    @ObservationIgnored var onConnected: (() -> Void)?
    /// The named car's device went away at the date given.
    @ObservationIgnored var onDisconnected: ((String, Date) -> Void)?
    @ObservationIgnored var onParkingObserved: ((VehicleTransition) -> Void)?
    @ObservationIgnored var onParkingCancelled: ((Bool) -> Void)?
    @ObservationIgnored var onParkingConfirmed: ((VehicleTransition) -> Void)?
    @ObservationIgnored var parkingRouteIsGone: (() -> Bool)?

    static let nameKey = "car.name.v1"
    static let legacyKey = "vehicleAutomation.v1"

    init(defaults: UserDefaults, fixture: Bool) {
        self.defaults = defaults
        self.fixture = fixture
        if !fixture { name = Self.storedName(in: defaults) }
    }

    /// The saved car. An older vehicle setup contributes only its typed name; its mode is ignored,
    /// so nothing stored can pause recording.
    static func storedName(in defaults: UserDefaults) -> String? {
        if let saved = defaults.string(forKey: nameKey) { return clean(saved) }
        guard let data = defaults.data(forKey: legacyKey),
              let legacy = try? JSONDecoder().decode(LegacySetup.self, from: data) else { return nil }
        return clean(legacy.name)
    }

    private struct LegacySetup: Decodable { let name: String? }

    /// Rereads the saved car, such as after iCloud sync brought it from another iPhone.
    func reloadStoredName() {
        guard !fixture else { return }
        name = Self.storedName(in: defaults)
    }

    private static func clean(_ name: String?) -> String? {
        let value = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return value.isEmpty ? nil : value
    }

    /// Starts watching the route and reads the one already connected, so a car paired before launch counts at once.
    func start() {
        guard !fixture, observer == nil else { return }
        observer = NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification,
                                                          object: nil, queue: .main) { [weak self] notification in
            MainActor.assumeIsolated { self?.inspect(notification) }
        }
        refresh()
        scheduleDeadline()
    }

    /// Rereads the current route: launch, foreground and background wakes.
    func refresh() {
        guard !fixture else { return }
        inspect(nil)
        processPending()
    }

    /// Remembers the car of a finished drive when none is known yet. A known car stays until it is forgotten.
    func learn(_ car: String?) {
        guard name == nil, let car = Self.clean(car) else { return }
        name = car
        if !fixture { defaults.set(car, forKey: Self.nameKey) }
    }

    func forget() {
        name = nil
        parkingPending = nil
        parkingDisconnected = false
        onParkingCancelled?(false)
        scheduleDeadline()
        guard !fixture else { return }
        defaults.set("", forKey: Self.nameKey)
        defaults.removeObject(forKey: Self.legacyKey)
    }

    /// A route reading: the ports now and, after a route change, the ports before it.
    func routeChanged(to ports: [AudioPort], from previous: [AudioPort]?, deviceUnavailable: Bool, at date: Date) {
        let car = CarRoute.car(in: ports, known: name)
        let was = connectedName
        if car != was { connectedName = car }
        if car != nil, was == nil { onConnected?() }
        // A category or output choice that hides the car is not a disconnect; only its device going away is.
        if car == nil, deviceUnavailable, let lost = previous.flatMap({ CarRoute.car(in: $0, known: name) }) ?? was {
            onDisconnected?(lost, date)
            NotificationCenter.default.post(name: .redlineCarLeft, object: nil)
        }
        observeParkingRoute(previousNames: previous.map { CarRoute.names(in: $0) } ?? [], currentNames: CarRoute.names(in: ports),
                            deviceUnavailable: deviceUnavailable, at: date)
    }

    func processPending(at date: Date = Date()) {
        guard let parking = parkingPending, date >= parking.deadline else { return }
        let gone = parkingRouteIsGone?() ?? (fixture || !CarRoute.names(in: Self.currentPorts()).contains(where: { isCar($0) }))
        parkingPending = nil
        if gone { onParkingConfirmed?(parking) }
        else { parkingDisconnected = false; onParkingCancelled?(true) }
        scheduleDeadline()
    }

    func restoreParkingCandidate(_ transition: VehicleTransition?) {
        parkingPending = transition
        parkingDisconnected = transition != nil
        scheduleDeadline()
    }

    /// The known car's device going away starts a parking candidate; the car coming back cancels it.
    func observeParkingRoute(previousNames: [String], currentNames: [String], deviceUnavailable: Bool, at date: Date) {
        guard name != nil else { return }
        if currentNames.contains(where: { isCar($0) }) {
            parkingPending = nil; parkingDisconnected = false; onParkingCancelled?(true); scheduleDeadline()
        } else if deviceUnavailable, previousNames.contains(where: { isCar($0) }), !parkingDisconnected {
            parkingDisconnected = true
            let transition = VehicleTransition(id: UUID(), connected: false, observedAt: date)
            parkingPending = transition
            onParkingObserved?(transition)
            scheduleDeadline()
        }
    }

    private func isCar(_ candidate: String) -> Bool {
        guard let name else { return false }
        return name.caseInsensitiveCompare(candidate.trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame
    }

    private func scheduleDeadline() {
        deadlineTask?.cancel()
        deadlineTask = nil
        guard observer != nil, let next = parkingPending?.deadline else { return }
        deadlineTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(max(0, next.timeIntervalSinceNow))) } catch { return }
            guard !Task.isCancelled else { return }
            self?.processPending()
        }
    }

    private func inspect(_ notification: Notification?) {
        let reason = (notification?.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt)
            .flatMap(AVAudioSession.RouteChangeReason.init(rawValue:))
        let previous = (notification?.userInfo?[AVAudioSessionRouteChangePreviousRouteKey] as? AVAudioSessionRouteDescription)
            .map { Self.ports(in: $0) }
        routeChanged(to: Self.currentPorts(), from: previous, deviceUnavailable: reason == .oldDeviceUnavailable, at: Date())
    }

    private static func currentPorts() -> [AudioPort] { ports(in: AVAudioSession.sharedInstance().currentRoute) }

    private static func ports(in route: AVAudioSessionRouteDescription) -> [AudioPort] {
        (route.outputs + route.inputs).map { port in
            let kind: AudioPort.Kind = switch port.portType {
            case .carAudio: .carPlay
            case .bluetoothA2DP, .bluetoothHFP, .bluetoothLE: .bluetooth
            default: .other
            }
            return AudioPort(kind: kind, name: port.portName)
        }
    }
}
