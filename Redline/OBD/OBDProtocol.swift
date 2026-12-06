import Foundation

/// One reading from the car's computer, decoded from an OBD-II mode 01 reply. Pure, so it is tested without a car.
enum OBDReading: Equatable, Sendable {
    case speed(kph: Double)
    case rpm(Double)
    case coolant(celsius: Double)
    case engineLoad(percent: Double)
    case throttle(percent: Double)
    case fuelLevel(percent: Double)
    case ambient(celsius: Double)
    case odometer(km: Double)
    case runTime(seconds: Double)
}

/// The PIDs Redline asks for, in the order one polling round sends them. Speed and RPM lead, since they
/// change fastest; the rest ride along less often.
enum OBDPID: String, CaseIterable, Sendable {
    case speed = "0D", rpm = "0C", load = "04", coolant = "05", throttle = "11", fuel = "2F",
         ambient = "46", runTime = "1F", odometer = "A6"

    var command: String { "01\(rawValue)" }
    /// Fast PIDs go every round; slow ones every tenth.
    var isFast: Bool { self == .speed || self == .rpm || self == .throttle || self == .load }
}

enum OBDParser {
    /// The commands that set up an ELM327 or STN adapter (OBDLink CX): reset, no echo, no line feeds,
    /// no spaces, no headers, automatic protocol.
    static let setup = ["ATZ", "ATE0", "ATL0", "ATS0", "ATH0", "ATSP0"]
    static let vinCommand = "0902"

    /// Decodes the reply to one mode 01 request. Replies may carry spaces, line breaks, "SEARCHING..." and
    /// the ">" prompt; anything that is not a matching 41 PID reply is nil.
    static func parse(_ reply: String, for pid: OBDPID) -> OBDReading? {
        let hex = reply.uppercased()
            .replacingOccurrences(of: "SEARCHING...", with: "")
            .filter { $0.isHexDigit }
        let marker = "41" + pid.rawValue
        guard let range = hex.range(of: marker) else { return nil }
        let data = hex[range.upperBound...]
        let bytes = stride(from: 0, to: data.count - 1, by: 2).compactMap { offset -> Int? in
            let start = data.index(data.startIndex, offsetBy: offset)
            return Int(data[start...data.index(after: start)], radix: 16)
        }
        func need(_ count: Int) -> Bool { bytes.count >= count }
        switch pid {
        case .speed: return need(1) ? .speed(kph: Double(bytes[0])) : nil
        case .rpm: return need(2) ? .rpm(Double(bytes[0] * 256 + bytes[1]) / 4) : nil
        case .load: return need(1) ? .engineLoad(percent: Double(bytes[0]) * 100 / 255) : nil
        case .coolant: return need(1) ? .coolant(celsius: Double(bytes[0]) - 40) : nil
        case .throttle: return need(1) ? .throttle(percent: Double(bytes[0]) * 100 / 255) : nil
        case .fuel: return need(1) ? .fuelLevel(percent: Double(bytes[0]) * 100 / 255) : nil
        case .ambient: return need(1) ? .ambient(celsius: Double(bytes[0]) - 40) : nil
        case .runTime: return need(2) ? .runTime(seconds: Double(bytes[0] * 256 + bytes[1])) : nil
        case .odometer:
            guard need(4) else { return nil }
            let raw = (bytes[0] << 24) | (bytes[1] << 16) | (bytes[2] << 8) | bytes[3]
            return .odometer(km: Double(raw) / 10)
        }
    }

    /// The VIN from a 0902 reply: the 17 printable characters after the 49 02 header, multi-frame or not.
    static func vin(from reply: String) -> String? {
        let lines = reply.uppercased().split(whereSeparator: { $0 == "\r" || $0 == "\n" })
        var hex = ""
        for line in lines {
            var text = line.filter { $0.isHexDigit || $0 == ":" }
            if let colon = text.firstIndex(of: ":") { text = String(text[text.index(after: colon)...]) }
            hex += text.filter(\.isHexDigit)
        }
        guard let range = hex.range(of: "4902") else { return nil }
        let data = hex[range.upperBound...]
        var characters: [Character] = []
        var index = data.startIndex
        while data.distance(from: index, to: data.endIndex) >= 2 {
            let next = data.index(index, offsetBy: 2)
            if let value = UInt8(data[index..<next], radix: 16), (0x30...0x5A).contains(value) {
                characters.append(Character(UnicodeScalar(value)))
            }
            index = next
        }
        let vin = String(characters.suffix(17))
        return vin.count == 17 ? vin : nil
    }
}

/// The car's live state as the adapter last reported it.
struct OBDSnapshot: Equatable, Sendable {
    var speedKph: Double?
    var rpm: Double?
    var coolantC: Double?
    var loadPercent: Double?
    var throttlePercent: Double?
    var fuelPercent: Double?
    var ambientC: Double?
    var odometerKm: Double?
    var runTime: Double?
    var updatedAt: Date?

    /// The engine runs at idle: turning, the car still.
    var idling: Bool { (rpm ?? 0) > 300 && (speedKph ?? 1) < 1 }

    mutating func apply(_ reading: OBDReading, at date: Date) {
        switch reading {
        case .speed(let kph): speedKph = kph
        case .rpm(let value): rpm = value
        case .coolant(let c): coolantC = c
        case .engineLoad(let p): loadPercent = p
        case .throttle(let p): throttlePercent = p
        case .fuelLevel(let p): fuelPercent = p
        case .ambient(let c): ambientC = c
        case .odometer(let km): odometerKm = km
        case .runTime(let s): runTime = s
        }
        updatedAt = date
    }
}
