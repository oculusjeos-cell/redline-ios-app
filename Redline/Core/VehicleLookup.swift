import Foundation

/// A Vehicle Identification Number: cleaned up, checked, and the model year it encodes.
enum VIN {
    /// Upper case, letters and digits only. I, O and Q never appear in a VIN.
    static func normalized(_ text: String) -> String {
        String(text.uppercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }.prefix(17))
    }

    /// 17 characters with no I, O or Q.
    static func isWellFormed(_ vin: String) -> Bool {
        vin.count == 17 && vin.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) && !"IOQ".contains($0) }
    }

    /// The 9th character check digit North American VINs carry. Others may not use it, so a miss is a
    /// warning, not a refusal.
    static func checkDigitMatches(_ vin: String) -> Bool {
        guard isWellFormed(vin) else { return false }
        let values: [Character: Int] = [
            "A": 1, "B": 2, "C": 3, "D": 4, "E": 5, "F": 6, "G": 7, "H": 8, "J": 1, "K": 2, "L": 3, "M": 4, "N": 5,
            "P": 7, "R": 9, "S": 2, "T": 3, "U": 4, "V": 5, "W": 6, "X": 7, "Y": 8, "Z": 9,
        ]
        let weights = [8, 7, 6, 5, 4, 3, 2, 10, 0, 9, 8, 7, 6, 5, 4, 3, 2]
        var sum = 0
        for (index, character) in vin.enumerated() {
            let value = character.wholeNumberValue ?? values[character] ?? 0
            sum += value * weights[index]
        }
        let remainder = sum % 11
        let expected: Character = remainder == 10 ? "X" : Character(String(remainder))
        return Array(vin)[8] == expected
    }
}

/// What the US government's free vPIC decoder (NHTSA) knows about a VIN. Every field is what the maker
/// filed for that VIN pattern; empty fields were not filed.
struct VehicleSpecs: Codable, Equatable, Sendable {
    var vin: String
    var make: String?
    var model: String?
    var year: Int?
    var trim: String?
    var series: String?
    var body: String?
    var doors: Int?
    var drive: String?
    var engine: String?
    var cylinders: Int?
    var displacementL: Double?
    var horsepower: Int?
    var fuel: String?
    var transmission: String?
    var manufacturer: String?
    var plant: String?
    var vehicleType: String?
    /// vPIC's own note when the VIN had a problem, such as a check digit miss.
    var note: String?

    /// Label and value pairs, in reading order, for the fields that came back.
    var rows: [(String, String)] {
        let engineText: String? = {
            var parts: [String] = []
            if let displacementL { parts.append("\(displacementL.formatted(.number.precision(.fractionLength(1)))) L") }
            if let cylinders { parts.append("\(cylinders) cyl") }
            if let engine { parts.append(engine) }
            return parts.isEmpty ? nil : parts.joined(separator: " · ")
        }()
        return [
            ("Year", year.map(String.init)), ("Make", make), ("Model", model), ("Series", series), ("Trim", trim),
            ("Body", body), ("Doors", doors.map(String.init)), ("Drive", drive), ("Engine", engineText),
            ("Horsepower", horsepower.map { "\($0) HP" }), ("Fuel", fuel), ("Transmission", transmission),
            ("Built by", manufacturer), ("Plant", plant),
        ].compactMap { label, value in value.map { (label, $0) } }
    }

    /// The Garage's fuel choice for the decoded fuel type.
    var garageFuel: GarageCar.Fuel? {
        guard let fuel = fuel?.lowercased() else { return nil }
        if fuel.contains("electric") && !fuel.contains("gasoline") { return .electric }
        if fuel.contains("hybrid") || (fuel.contains("electric") && fuel.contains("gasoline")) { return .hybrid }
        if fuel.contains("diesel") { return .diesel }
        if fuel.contains("gasoline") || fuel.contains("ethanol") || fuel.contains("flexible") { return .gas }
        return nil
    }

    /// Decodes a vPIC DecodeVinValuesExtended reply. Nil when vPIC found no make or year for the VIN.
    static func parse(vpic data: Data, vin: String) -> VehicleSpecs? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let result = (object["Results"] as? [[String: Any]])?.first else { return nil }
        func text(_ key: String) -> String? {
            guard let value = result[key] as? String else { return nil }
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty || trimmed == "Not Applicable" || trimmed == "0" ? nil : trimmed
        }
        func number(_ key: String) -> Double? { text(key).flatMap { Double($0) } }
        var specs = VehicleSpecs(vin: vin)
        specs.make = text("Make").map(Self.titled)
        specs.model = text("Model")
        specs.year = number("ModelYear").map { Int($0) }
        specs.trim = [text("Trim"), text("Trim2")].compactMap { $0 }.joined(separator: " ").nilIfEmpty
        specs.series = [text("Series"), text("Series2")].compactMap { $0 }.joined(separator: " ").nilIfEmpty
        specs.body = text("BodyClass")
        specs.doors = number("Doors").map { Int($0) }
        specs.drive = text("DriveType")
        specs.engine = [text("EngineConfiguration").map { "\($0)" }, text("Turbo") == "Yes" ? "Turbo" : nil,
                        text("EngineModel")].compactMap { $0 }.joined(separator: " ").nilIfEmpty
        specs.cylinders = number("EngineCylinders").map { Int($0) }
        specs.displacementL = number("DisplacementL")
        specs.horsepower = (number("EngineHP") ?? number("EngineHP_to")).map { Int($0.rounded()) }
        specs.fuel = [text("FuelTypePrimary"), text("FuelTypeSecondary")].compactMap { $0 }.joined(separator: " / ").nilIfEmpty
        let speeds = text("TransmissionSpeeds").map { "\($0)-speed" }
        specs.transmission = [speeds, text("TransmissionStyle")].compactMap { $0 }.joined(separator: " ").nilIfEmpty
        specs.manufacturer = text("Manufacturer")
        specs.plant = [text("PlantCity").map(Self.titled), text("PlantCountry").map(Self.titled)]
            .compactMap { $0 }.joined(separator: ", ").nilIfEmpty
        specs.vehicleType = text("VehicleType")
        if let code = text("ErrorCode"), code != "0" { specs.note = text("ErrorText") }
        guard specs.make != nil, specs.year != nil else { return nil }
        return specs
    }

    private static func titled(_ text: String) -> String {
        text.count <= 3 ? text.uppercased() : text.capitalized
    }
}

/// One safety recall NHTSA lists for the car's make, model and year.
struct VehicleRecall: Codable, Identifiable, Equatable, Sendable {
    var id: String { campaign }
    let campaign: String
    let component: String
    let summary: String
    let consequence: String?
    let remedy: String?
    let reported: String?

    static func parse(_ data: Data) -> [VehicleRecall] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = object["results"] as? [[String: Any]] else { return [] }
        var seen = Set<String>()
        return results.compactMap { item in
            guard let campaign = item["NHTSACampaignNumber"] as? String, seen.insert(campaign).inserted else { return nil }
            return VehicleRecall(campaign: campaign,
                                 component: (item["Component"] as? String)?.capitalized ?? "Recall",
                                 summary: item["Summary"] as? String ?? "",
                                 consequence: item["Consequence"] as? String,
                                 remedy: item["Remedy"] as? String,
                                 reported: item["ReportReceivedDate"] as? String)
        }
    }
}

/// Free lookups from NHTSA: the VIN decoder (vPIC) and the recalls list. No account or key.
enum VehicleLookup {
    enum Failure: LocalizedError {
        case notFound, offline
        var errorDescription: String? {
            switch self {
            case .notFound: "NHTSA has no vehicle for that VIN. Check each character against the sticker in the door jamb."
            case .offline: "Couldn't reach NHTSA. Check your connection and try again."
            }
        }
    }

    static func decode(_ vin: String) async throws -> VehicleSpecs {
        guard let url = URL(string: "https://vpic.nhtsa.dot.gov/api/vehicles/DecodeVinValuesExtended/\(vin)?format=json") else {
            throw Failure.notFound
        }
        let data: Data
        do { (data, _) = try await URLSession.shared.data(from: url) } catch { throw Failure.offline }
        guard let specs = VehicleSpecs.parse(vpic: data, vin: vin) else { throw Failure.notFound }
        return specs
    }

    /// Recalls for the car. NHTSA files some models under the series name (a BMW "3-Series" as "328i"), so
    /// both are tried. An empty list can also mean the lookup failed.
    static func recalls(for specs: VehicleSpecs) async -> [VehicleRecall] {
        guard let make = specs.make, let year = specs.year else { return [] }
        let names = [specs.model, specs.series, specs.model?.replacingOccurrences(of: "-", with: " ")]
            .compactMap { $0 }.filter { !$0.isEmpty }
        var found: [VehicleRecall] = []
        for name in NSOrderedSet(array: names).array.compactMap({ $0 as? String }) {
            var parts = URLComponents(string: "https://api.nhtsa.gov/recalls/recallsByVehicle")!
            parts.queryItems = [.init(name: "make", value: make), .init(name: "model", value: name),
                                .init(name: "modelYear", value: String(year))]
            guard let url = parts.url, let (data, _) = try? await URLSession.shared.data(from: url) else { continue }
            for recall in VehicleRecall.parse(data) where !found.contains(where: { $0.campaign == recall.campaign }) {
                found.append(recall)
            }
        }
        return found
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
