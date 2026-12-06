import CoreBluetooth
import Foundation
import Observation

/// A Bluetooth LE OBD adapter, such as the OBDLink CX: finds it, sets it up as an ELM327 / STN interface,
/// and polls the car for speed, RPM and engine data. The CX exposes a UART service FFF0 with notify FFF1 and
/// write FFF2; common ELM327 BLE adapters use FFE0 with FFE1 for both, so both are accepted.
@MainActor @Observable
final class OBDAdapter: NSObject {
    enum State: Equatable {
        case idle, bluetoothOff, unauthorized, scanning, connecting, waiting, settingUp, live, failed(String)

        var title: String {
            switch self {
            case .idle: "Not connected"
            case .bluetoothOff: "Bluetooth is off"
            case .unauthorized: "Bluetooth access is off for Redline"
            case .scanning: "Looking for your adapter"
            case .connecting: "Connecting"
            case .waiting: "Waiting for your car"
            case .settingUp: "Talking to your car"
            case .live: "Live"
            case .failed(let reason): reason
            }
        }
    }

    struct Found: Identifiable, Equatable {
        let id: UUID
        let name: String
        let rssi: Int
    }

    private(set) var state: State = .idle
    private(set) var found: [Found] = []
    private(set) var snapshot = OBDSnapshot()
    private(set) var vin: String?
    private(set) var connectedID: UUID?

    @ObservationIgnored private var central: CBCentralManager?
    @ObservationIgnored private var peripherals: [UUID: CBPeripheral] = [:]
    @ObservationIgnored private var peripheral: CBPeripheral?
    @ObservationIgnored private var writer: CBCharacteristic?
    @ObservationIgnored private var buffer = ""
    @ObservationIgnored private var pending: CheckedContinuation<String, Never>?
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var wantsScan = false
    @ObservationIgnored private var autoConnect: UUID?
    /// The adapter Redline stays paired with: it reconnects on its own whenever the car powers it.
    @ObservationIgnored private var linkedID: UUID?
    @ObservationIgnored private var sendToken = 0
    /// Every fresh reading, as it arrives.
    @ObservationIgnored var onSnapshot: ((OBDSnapshot) -> Void)?

    /// The car's data while it is live and recent; nil otherwise, so callers fall back to GPS.
    var liveSnapshot: OBDSnapshot? {
        guard state == .live, let at = snapshot.updatedAt, Date().timeIntervalSince(at) <= 3 else { return nil }
        return snapshot
    }

    static let services = [CBUUID(string: "FFF0"), CBUUID(string: "FFE0")]
    static let notifyIDs = [CBUUID(string: "FFF1"), CBUUID(string: "FFE1")]
    static let writeIDs = [CBUUID(string: "FFF2"), CBUUID(string: "FFE1")]

    /// Starts Bluetooth on first use only, so the permission prompt comes when the driver asks for it.
    func scan(connectingTo known: UUID? = nil) {
        autoConnect = known
        wantsScan = true
        found = []
        if central == nil {
            central = CBCentralManager(delegate: self, queue: .main)
        } else {
            startScanIfReady()
        }
    }

    func connect(_ id: UUID) {
        guard let central, let peripheral = peripherals[id] ?? central.retrievePeripherals(withIdentifiers: [id]).first else { return }
        central.stopScan()
        self.peripheral = peripheral
        linkedID = id
        peripheral.delegate = self
        state = .connecting
        central.connect(peripheral)
    }

    func disconnect() {
        linkedID = nil
        autoConnect = nil
        pollTask?.cancel()
        if let peripheral { central?.cancelPeripheralConnection(peripheral) }
        central?.stopScan()
        peripheral = nil
        writer = nil
        connectedID = nil
        snapshot = OBDSnapshot()
        state = .idle
    }

    private func startScanIfReady() {
        guard let central, wantsScan else { return }
        switch central.state {
        case .poweredOn:
            if let known = autoConnect, central.retrievePeripherals(withIdentifiers: [known]).first != nil {
                connect(known)
                return
            }
            state = .scanning
            central.scanForPeripherals(withServices: Self.services)
        case .poweredOff: state = .bluetoothOff
        case .unauthorized: state = .unauthorized
        case .unsupported: state = .failed("This iPhone has no Bluetooth LE")
        default: break
        }
    }

    // MARK: Commands

    /// Sends one command and waits for the ">" prompt, up to `timeout` seconds. Writes go in MTU sized chunks.
    private func send(_ command: String, timeout: Double = 4) async -> String {
        guard let peripheral, let writer else { return "" }
        buffer = ""
        let data = Data((command + "\r").utf8)
        let type: CBCharacteristicWriteType = writer.properties.contains(.write) ? .withResponse : .withoutResponse
        let chunk = max(20, peripheral.maximumWriteValueLength(for: type))
        var offset = 0
        while offset < data.count {
            peripheral.writeValue(data.subdata(in: offset..<min(data.count, offset + chunk)), for: writer, type: type)
            offset += chunk
        }
        sendToken += 1
        let token = sendToken
        return await withCheckedContinuation { continuation in
            pending = continuation
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(timeout))
                guard let self, self.sendToken == token, let waiting = self.pending else { return }
                self.pending = nil
                waiting.resume(returning: self.buffer)
            }
        }
    }

    private func setUpAndPoll() {
        pollTask?.cancel()
        state = .settingUp
        pollTask = Task { [weak self] in
            guard let self else { return }
            for command in OBDParser.setup { _ = await self.send(command, timeout: command == "ATZ" ? 3 : 2) }
            self.vin = OBDParser.vin(from: await self.send(OBDParser.vinCommand, timeout: 6))
            // The first request after ATSP0 searches for the car's protocol and can take several seconds.
            let first = await self.send(OBDPID.speed.command, timeout: 10)
            guard !Task.isCancelled else { return }
            if let reading = OBDParser.parse(first, for: .speed) {
                self.snapshot.apply(reading, at: Date())
                self.state = .live
                self.onSnapshot?(self.snapshot)
            } else {
                self.state = .failed("The car didn't answer. Turn the ignition on and try again.")
                return
            }
            var round = 0
            while !Task.isCancelled {
                for pid in OBDPID.allCases where pid.isFast || round % 10 == 0 {
                    let reply = await self.send(pid.command, timeout: 2)
                    guard !Task.isCancelled else { return }
                    if let reading = OBDParser.parse(reply, for: pid) {
                        self.snapshot.apply(reading, at: Date())
                        self.onSnapshot?(self.snapshot)
                    }
                }
                round += 1
            }
        }
    }
}

extension OBDAdapter: CBCentralManagerDelegate, CBPeripheralDelegate {
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        MainActor.assumeIsolated { startScanIfReady() }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                                    advertisementData: [String: Any], rssi RSSI: NSNumber) {
        MainActor.assumeIsolated {
            let id = peripheral.identifier
            peripherals[id] = peripheral
            let name = peripheral.name ?? (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? "OBD adapter"
            if !found.contains(where: { $0.id == id }) { found.append(Found(id: id, name: name, rssi: RSSI.intValue)) }
            if autoConnect == id { connect(id) }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        MainActor.assumeIsolated {
            connectedID = peripheral.identifier
            peripheral.discoverServices(Self.services)
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: (any Error)?) {
        MainActor.assumeIsolated { state = .failed("Couldn't connect to the adapter") }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: (any Error)?) {
        MainActor.assumeIsolated {
            pollTask?.cancel()
            writer = nil
            connectedID = nil
            snapshot = OBDSnapshot()
            if let pending { self.pending = nil; pending.resume(returning: "") }
            // A linked adapter loses power with the car: a pending connect has no timeout, so it comes back
            // on its own at the next drive.
            if linkedID == peripheral.identifier {
                state = .waiting
                central.connect(peripheral)
            } else if state != .idle {
                state = .failed("The adapter disconnected")
            }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: (any Error)?) {
        MainActor.assumeIsolated {
            for service in peripheral.services ?? [] { peripheral.discoverCharacteristics(nil, for: service) }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: (any Error)?) {
        MainActor.assumeIsolated {
            let characteristics = service.characteristics ?? []
            if let notify = characteristics.first(where: { Self.notifyIDs.contains($0.uuid) }) {
                // Subscribing asks iOS to pair with the CX the first time (bonding is open for 5 minutes after power on).
                peripheral.setNotifyValue(true, for: notify)
            }
            if let write = characteristics.first(where: { Self.writeIDs.contains($0.uuid) }) {
                writer = write
                setUpAndPoll()
            }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: (any Error)?) {
        MainActor.assumeIsolated {
            guard let data = characteristic.value, let text = String(data: data, encoding: .ascii) else { return }
            buffer += text
            if buffer.contains(">"), let waiting = pending {
                pending = nil
                let reply = buffer.replacingOccurrences(of: ">", with: "")
                buffer = ""
                waiting.resume(returning: reply)
            }
        }
    }
}
