import Foundation

struct TripPoint: Identifiable, Codable, Sendable {
    var id = UUID()
    let timestamp: Date
    let latitude: Double
    let longitude: Double
    let speedMPS: Double
    let altitude: Double
    let horizontalAccuracy: Double
    let heading: Double?
    let verticalAccuracy: Double?
    let accelerationMPS2: Double?
    let isSegmentStart: Bool
}

struct TripStop: Identifiable, Codable, Sendable {
    var id = UUID()
    let startedAt: Date
    let endedAt: Date
    let latitude: Double
    let longitude: Double
    var duration: TimeInterval { endedAt.timeIntervalSince(startedAt) }
}

struct DrivingEvent: Identifiable, Codable, Sendable {
    enum Kind: String, Codable, Sendable { case acceleration, braking }

    var id = UUID()
    let timestamp: Date
    let kind: Kind
    let accelerationMPS2: Double
    let latitude: Double
    let longitude: Double
    let speedMPS: Double
}

struct TripSummary: Identifiable, Codable, Sendable {
    let id: UUID
    var name = ""
    let startedAt: Date
    var endedAt: Date
    var startAddress: String?
    var endAddress: String?
    /// An associated named place from a precise primary endpoint result, never a nearby search guess.
    var startPlaceName: String?
    var endPlaceName: String?
    /// The car whose Bluetooth or CarPlay route stayed connected through the drive.
    var vehicleName: String?
    var distanceMeters = 0.0
    var duration = 0.0
    var movingDuration = 0.0
    var maximumSpeedMPS = 0.0
    var averageSpeedMPS = 0.0
    var movingAverageSpeedMPS = 0.0
    var stopCount = 0
    var eventCount = 0
    var pointCount = 0
    var interrupted = false
    /// For a guided trip that arrived: early or late against the first estimate, and why.
    var routeReport: TripRouteReport?
    /// Set when the car's own OBD data drove the speed, braking and idle figures, at least in part.
    var carData: Bool?
    /// Time the engine idled with the car still, from the car's RPM and speed. Only with car data.
    var idleDuration: TimeInterval?
    var maximumRPM: Double?

    var displayName: String {
        if !name.isEmpty { return name }
        if let endAddress, let destination = endAddress.split(separator: ",").first {
            return "Drive to \(destination)"
        }
        return "Drive on \(startedAt.formatted(.dateTime.month(.abbreviated).day()))"
    }
}

struct TripDetail: Codable, Sendable {
    var summary: TripSummary
    var points: [TripPoint]
    var stops: [TripStop]
    var events: [DrivingEvent]
}

enum TripExportFormat: String, CaseIterable, Identifiable, Sendable {
    case csv, json, gpx
    var id: Self { self }
}

struct GPSFix: Sendable {
    let timestamp: Date
    let latitude: Double
    let longitude: Double
    let altitude: Double
    let horizontalAccuracy: Double
    let verticalAccuracy: Double
    let speed: Double
    let speedAccuracy: Double
    let heading: Double
}

enum Geo {
    static func valid(latitude: Double, longitude: Double) -> Bool {
        latitude.isFinite && longitude.isFinite && abs(latitude) <= 90 && abs(longitude) <= 180
    }

    static func distance(_ a: TripPoint, _ b: TripPoint) -> Double {
        distance(a.latitude, a.longitude, b.latitude, b.longitude)
    }

    static func distance(_ latitudeA: Double, _ longitudeA: Double, _ latitudeB: Double, _ longitudeB: Double) -> Double {
        let radians = Double.pi / 180
        let a = latitudeA * radians
        let b = latitudeB * radians
        let h = pow(sin((b - a) / 2), 2) + cos(a) * cos(b) * pow(sin((longitudeB - longitudeA) * radians / 2), 2)
        return 12_742_000 * asin(sqrt(max(0, min(1, h))))
    }
}
