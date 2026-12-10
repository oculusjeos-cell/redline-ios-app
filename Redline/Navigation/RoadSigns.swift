import Foundation

/// A route number as the sign on the road shows it: an Interstate, a US route, a state route or a county road.
struct RoadShield: Hashable, Identifiable {
    enum Kind: String, Hashable {
        case interstate, us, state, county
    }

    let kind: Kind
    /// The number on the sign, with any letter: "10", "98", "189", "35E".
    let number: String

    var id: String { "\(kind.rawValue)-\(number)" }

    /// How VoiceOver reads it.
    var spoken: String {
        switch kind {
        case .interstate: "Interstate \(number)"
        case .us: "US \(number)"
        case .state: "State route \(number)"
        case .county: "County road \(number)"
        }
    }
}

/// What a turn instruction says, laid out the way road signs read at a glance: the route shields, the road
/// or place it leads to, and the exit number. "Take exit 56 toward FL-85/Niceville" reads as
/// [85] "to Niceville" with "Exit 56"; "Turn right onto US-98 E / Miracle Strip Pkwy SE" as [98] "Miracle Strip Pkwy SE".
/// The full instruction is still what is spoken and read by VoiceOver.
struct RoadSignage: Equatable {
    var shields: [RoadShield] = []
    /// The short words beside the shields: a road name, "to Niceville", "East to Tallahassee". Nil when the
    /// instruction names nothing the arrow does not already say; the caller shows the instruction instead.
    var caption: String?
    /// "Exit 56", or a roundabout's "1st Exit".
    var exit: String?

    /// Words to show under the distance: the caption, or the instruction itself when nothing was found.
    func line(for instruction: String) -> String {
        caption ?? instruction
    }

    private static let directionWords: [String: String] = [
        "N": "North", "S": "South", "E": "East", "W": "West",
        "NB": "North", "SB": "South", "EB": "East", "WB": "West",
        "NORTH": "North", "SOUTH": "South", "EAST": "East", "WEST": "West",
    ]

    private static let states: Set<String> = [
        "AL", "AK", "AZ", "AR", "CA", "CO", "CT", "DE", "FL", "GA", "HI", "ID", "IL", "IN", "IA", "KS", "KY", "LA",
        "ME", "MD", "MA", "MI", "MN", "MS", "MO", "MT", "NE", "NV", "NH", "NJ", "NM", "NY", "NC", "ND", "OH", "OK",
        "OR", "PA", "RI", "SC", "SD", "TN", "TX", "UT", "VT", "VA", "WA", "WV", "WI", "WY", "DC",
        "SR", "SH", "M", "K",
    ]

    private static let ordinals: [String: String] = [
        "first": "1st", "second": "2nd", "third": "3rd", "fourth": "4th", "fifth": "5th", "sixth": "6th",
        "1st": "1st", "2nd": "2nd", "3rd": "3rd", "4th": "4th", "5th": "5th", "6th": "6th",
    ]

    /// Reads an English provider instruction. Anything it does not understand is left to the instruction.
    static func read(_ instruction: String) -> RoadSignage {
        let text = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return RoadSignage() }
        var signage = RoadSignage()
        let lower = text.lowercased()

        // Roundabout exit first: "take the 1st exit" there is an ordinal, not an exit number.
        if lower.contains("roundabout") || lower.contains("traffic circle") || lower.contains("rotary"),
           let match = firstMatch(#"take the (first|second|third|fourth|fifth|sixth|1st|2nd|3rd|4th|5th|6th) exit"#, in: lower),
           let ordinal = ordinals[match[1]] {
            signage.exit = "\(ordinal) Exit"
        } else if let match = firstMatch(#"\bexits? ([0-9]{1,4}[a-z]?(?:[-/][0-9]{0,4}[a-z])?)\b"#, in: lower) {
            signage.exit = "Exit \(match[1].uppercased())"
        }

        // The road being joined, and where it heads.
        // A leading space lets " onto " and " on " match at the very start: "Continue on CR-189".
        let spaced = " " + text
        var target = phrase(after: [" onto ", " on to ", " on "], in: spaced, stoppingAt: [" toward ", " towards ", ", then", ". "])
        // "on the left", "on the ramp": a side or a ramp, not a road.
        if let found = target?.lowercased(), found.hasPrefix("the ") || found == "left" || found == "right" { target = nil }
        let toward = phrase(after: [" toward ", " towards "], in: spaced, stoppingAt: [", then", ". "])

        var names: [String] = []
        var heading: String?
        if let target {
            let roads = readRoads(target)
            signage.shields += roads.shields
            names += roads.names
            heading = roads.direction
        }
        var places: [String] = []
        if let toward {
            let roads = readRoads(toward)
            for found in roads.shields where !signage.shields.contains(found) { signage.shields.append(found) }
            places += roads.names
            if heading == nil { heading = roads.direction }
        }
        signage.shields = Array(signage.shields.prefix(2))

        if let name = names.first {
            signage.caption = name
        } else if let place = places.first {
            signage.caption = [heading, "to \(place)"].compactMap { $0 }.joined(separator: " ")
        } else if !signage.shields.isEmpty {
            signage.caption = heading ?? ""
        }
        if signage.caption?.isEmpty == true, signage.shields.isEmpty { signage.caption = nil }
        return signage
    }

    /// Route numbers, a direction and plain names from a "/" or ";" separated road list.
    private static func readRoads(_ list: String) -> (shields: [RoadShield], names: [String], direction: String?) {
        var shields: [RoadShield] = []
        var names: [String] = []
        var direction: String?
        let parts = list.components(separatedBy: CharacterSet(charactersIn: "/;"))
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        for part in parts {
            if let found = Self.shield(in: part) {
                if !shields.contains(found.0) { shields.append(found.0) }
                if direction == nil { direction = found.1 }
            } else {
                names.append(part)
            }
        }
        return (shields, names, direction)
    }

    /// One route number and its direction: "I-10 E", "US 98", "FL-85 S", "CR-189", "State Road 20 West".
    static func shield(in part: String) -> (RoadShield, String?)? {
        let words = part.replacingOccurrences(of: "-", with: " ")
            .split(separator: " ").map { String($0) }
        guard !words.isEmpty else { return nil }
        let upper = words.map { $0.uppercased().replacingOccurrences(of: ".", with: "") }

        var kind: RoadShield.Kind?
        var numberIndex = 1
        switch upper[0] {
        case "I": kind = .interstate
        case "INTERSTATE": kind = .interstate
        case "US", "USHWY", "USH": kind = .us
        case "CR", "CORD": kind = .county
        case "COUNTY":
            if upper.count > 2, upper[1] == "ROAD" || upper[1] == "RD" || upper[1] == "ROUTE" { kind = .county; numberIndex = 2 }
        case "STATE":
            if upper.count > 2, ["ROAD", "ROUTE", "HIGHWAY", "HWY", "RTE"].contains(upper[1]) { kind = .state; numberIndex = 2 }
        case "HWY", "HIGHWAY", "RTE", "ROUTE", "SR", "SH":
            kind = .state
        default:
            if states.contains(upper[0]) { kind = .state }
            // "I10" written together.
            if kind == nil, upper[0].hasPrefix("I"), upper[0].count > 1, upper[0].dropFirst().allSatisfy(\.isNumber) {
                return finish(.interstate, String(upper[0].dropFirst()), rest: Array(upper.dropFirst()))
            }
        }
        // "US Hwy 90", "U S 1".
        if kind == .us, upper.count > 2, ["HWY", "HIGHWAY", "ROUTE", "RTE"].contains(upper[1]) { numberIndex = 2 }
        guard let kind, upper.count > numberIndex else { return nil }
        let number = upper[numberIndex]
        guard let first = number.first, first.isNumber, number.count <= 5,
              number.allSatisfy({ $0.isNumber || $0.isLetter }),
              number.filter(\.isLetter).count <= 1 else { return nil }
        let rest = Array(upper.dropFirst(numberIndex + 1))
        // A business or bypass loop keeps its number; anything longer is a road name, not a shield.
        let allowed: Set<String> = ["BUS", "BUSINESS", "BYP", "BYPASS", "ALT", "TOLL", "EXPY", "EXPRESS", "SPUR", "LOOP"]
        let extra = rest.filter { directionWords[$0] == nil && !allowed.contains($0) }
        guard extra.isEmpty else { return nil }
        return finish(kind, number, rest: rest)
    }

    private static func finish(_ kind: RoadShield.Kind, _ number: String, rest: [String]) -> (RoadShield, String?) {
        let heading = rest.compactMap { directionWords[$0] }.first
        return (RoadShield(kind: kind, number: number), heading)
    }

    /// Words after the first marker that appears, cut at the first stop that follows.
    private static func phrase(after markers: [String], in text: String, stoppingAt stops: [String]) -> String? {
        let lower = text.lowercased()
        var best: Range<String.Index>?
        for marker in markers {
            if let range = lower.range(of: marker.lowercased()), best == nil || range.lowerBound < best!.lowerBound {
                best = range
            }
        }
        guard let start = best?.upperBound else { return nil }
        var end = text.endIndex
        for stop in stops {
            if let range = lower.range(of: stop.lowercased(), range: start..<lower.endIndex), range.lowerBound < end {
                end = range.lowerBound
            }
        }
        let words = text[start..<end].trimmingCharacters(in: CharacterSet.whitespaces.union(.punctuationCharacters))
        return words.isEmpty ? nil : words
    }

    private static func firstMatch(_ pattern: String, in text: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, range: range) else { return nil }
        return (0..<match.numberOfRanges).map { index in
            Range(match.range(at: index), in: text).map { String(text[$0]) } ?? ""
        }
    }
}
