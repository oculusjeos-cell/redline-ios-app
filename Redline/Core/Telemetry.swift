import Foundation

struct TelemetryFilter {
    static let maximumPlausibleSpeed = 105.0
    static let segmentGap: TimeInterval = 75
    private(set) var last: TripPoint?
    private var markNextSegment: Bool

    init(last: TripPoint? = nil, markNextSegment: Bool = false) {
        self.last = last
        self.markNextSegment = markNextSegment
    }

    mutating func ingest(_ fix: GPSFix) -> TripPoint? {
        guard Geo.valid(latitude: fix.latitude, longitude: fix.longitude),
              fix.altitude.isFinite, fix.horizontalAccuracy.isFinite,
              (0...45).contains(fix.horizontalAccuracy), fix.timestamp.timeIntervalSinceReferenceDate.isFinite else { return nil }

        let elapsed = last.map { fix.timestamp.timeIntervalSince($0.timestamp) }
        if let elapsed, elapsed < 0.5 { return nil }
        let gap = markNextSegment || (elapsed.map { $0 > Self.segmentGap } ?? true)
        let reported = fix.speed.isFinite && (0...Self.maximumPlausibleSpeed).contains(fix.speed)
            && (0...5).contains(fix.speedAccuracy) ? fix.speed : nil
        var speed = reported ?? 0
        var acceleration: Double?

        if let last, let elapsed, !gap {
            let offset = Geo.distance(last.latitude, last.longitude, fix.latitude, fix.longitude)
            let uncertainty = max(last.horizontalAccuracy, fix.horizontalAccuracy)
            let lowerBound = max(0, offset - uncertainty) / elapsed
            guard lowerBound <= Self.maximumPlausibleSpeed else { return nil }
            if let reported {
                let allowedChange = 12 * elapsed + 4
                if abs(reported - last.speedMPS) > allowedChange,
                   abs(reported - offset / elapsed) > max(8, uncertainty / elapsed) {
                    return nil
                }
            } else if elapsed <= 20 {
                speed = offset > max(5, uncertainty * 0.65) ? min(Self.maximumPlausibleSpeed, offset / elapsed) : 0
                if abs(speed - last.speedMPS) > 12 * elapsed + 4 { return nil }
            }
            if reported != nil, fix.speedAccuracy <= 2.5, elapsed <= 5, last.horizontalAccuracy <= 25 {
                let rate = (speed - last.speedMPS) / elapsed
                if abs(rate) <= 12 { acceleration = rate }
            }
        }

        let point = TripPoint(timestamp: fix.timestamp, latitude: fix.latitude, longitude: fix.longitude,
                              speedMPS: speed < 0.65 ? 0 : speed, altitude: fix.altitude,
                              horizontalAccuracy: fix.horizontalAccuracy,
                              heading: (0..<360).contains(fix.heading) ? fix.heading : nil,
                              verticalAccuracy: fix.verticalAccuracy.isFinite && fix.verticalAccuracy >= 0 ? fix.verticalAccuracy : nil,
                              accelerationMPS2: acceleration, isSegmentStart: gap)
        last = point
        markNextSegment = false
        return point
    }
}

struct DriveStartDetector {
    private var candidate: [TripPoint] = []

    mutating func consider(_ point: TripPoint, automotive: Bool, pedestrian: Bool) -> [TripPoint]? {
        let threshold = automotive ? 5.0 : 9.0
        if pedestrian || point.speedMPS < threshold || point.isSegmentStart { candidate.removeAll() }
        guard !pedestrian, point.speedMPS >= threshold else { return nil }
        if let first = candidate.first, point.timestamp.timeIntervalSince(first.timestamp) > 30 {
            candidate.removeAll()
        }
        candidate.append(point)
        guard let start = candidate.first, candidate.count >= 3,
              point.timestamp.timeIntervalSince(start.timestamp) >= (automotive ? 4 : 6),
              Geo.distance(start, point) >= (automotive ? 25 : 45) else { return nil }
        candidate[0] = TripPoint(id: start.id, timestamp: start.timestamp, latitude: start.latitude, longitude: start.longitude,
                                 speedMPS: start.speedMPS, altitude: start.altitude, horizontalAccuracy: start.horizontalAccuracy,
                                 heading: start.heading, verticalAccuracy: start.verticalAccuracy,
                                 accelerationMPS2: nil, isSegmentStart: true)
        let confirmed = candidate
        candidate.removeAll()
        return confirmed
    }

    mutating func reset() { candidate.removeAll() }
}

struct TripAccumulator: Codable {
    private(set) var summary: TripSummary
    private(set) var last: TripPoint?
    private(set) var stops: [TripStop] = []
    private(set) var events: [DrivingEvent] = []
    private(set) var stationarySince: TripPoint?
    private(set) var lastMoving: Date?

    init(id: UUID = UUID(), startedAt: Date) {
        summary = TripSummary(id: id, startedAt: startedAt, endedAt: startedAt)
    }

    mutating func append(_ point: TripPoint) {
        guard point.timestamp >= summary.startedAt else { return }
        if let last {
            guard point.timestamp > last.timestamp else { return }
            if point.isSegmentStart {
                closeStop(at: last.timestamp)
            } else {
                let elapsed = point.timestamp.timeIntervalSince(last.timestamp)
                if Self.isMoving(from: last, to: point) {
                    summary.distanceMeters += Self.acceptedDistance(from: last, to: point)
                    summary.movingDuration += elapsed
                }
            }
        }
        if point.speedMPS >= 1.5 {
            lastMoving = point.timestamp
            closeStop(at: point.timestamp)
        } else if stationarySince.map({ Geo.distance($0, point) >= 40 }) ?? true {
            stationarySince = point
        }
        if let acceleration = point.accelerationMPS2, !point.isSegmentStart,
           acceleration >= 2.8 || acceleration <= -3.4,
           max(point.speedMPS, last?.speedMPS ?? 0) >= 4 {
            let kind: DrivingEvent.Kind = acceleration > 0 ? .acceleration : .braking
            if events.last.map({ $0.kind != kind || point.timestamp.timeIntervalSince($0.timestamp) >= 5 }) ?? true {
                events.append(DrivingEvent(timestamp: point.timestamp, kind: kind, accelerationMPS2: acceleration,
                                           latitude: point.latitude, longitude: point.longitude, speedMPS: point.speedMPS))
            }
        }
        last = point
        summary.pointCount += 1
        summary.maximumSpeedMPS = max(summary.maximumSpeedMPS, point.speedMPS)
        updateEnd(point.timestamp)
    }

    static func isMoving(from first: TripPoint, to second: TripPoint) -> Bool {
        !second.isSegmentStart && max(first.speedMPS, second.speedMPS) >= 1.1
    }

    static func acceptedDistance(from first: TripPoint, to second: TripPoint) -> Double {
        guard isMoving(from: first, to: second) else { return 0 }
        let distance = Geo.distance(first, second)
        let accuracy = min(first.horizontalAccuracy, second.horizontalAccuracy)
        return distance > max(2, accuracy * 0.35) ? distance : 0
    }

    mutating func finish(at end: Date, interrupted: Bool) {
        var end = max(summary.startedAt, end)
        if let last { end = max(last.timestamp, end) }
        closeStop(at: min(end, last?.timestamp ?? end))
        summary.interrupted = interrupted
        updateEnd(end)
    }

    /// Names the end after the route's destination. A name already known for the endpoint stays.
    mutating func nameDestination(_ name: String?) {
        if summary.endPlaceName == nil, let name { summary.endPlaceName = name }
    }

    /// How a guided trip went against its first arrival estimate.
    mutating func attachRouteReport(_ report: TripRouteReport?) {
        if let report { summary.routeReport = report }
    }

    /// The car's own reading at a fix: idle time builds while the engine turns and the car is still.
    mutating func recordCar(_ snapshot: OBDSnapshot, over elapsed: TimeInterval) {
        summary.carData = true
        if let rpm = snapshot.rpm { summary.maximumRPM = max(summary.maximumRPM ?? 0, rpm) }
        if snapshot.idling, elapsed > 0, elapsed <= 30 { summary.idleDuration = (summary.idleDuration ?? 0) + elapsed }
        else if summary.idleDuration == nil { summary.idleDuration = 0 }
    }

    /// The car connected through the drive.
    mutating func tagVehicle(_ name: String?) {
        if let name { summary.vehicleName = name }
    }

    private mutating func closeStop(at time: Date) {
        defer { stationarySince = nil }
        guard let marker = stationarySince, time.timeIntervalSince(marker.timestamp) >= 15 else { return }
        stops.append(TripStop(startedAt: marker.timestamp, endedAt: time, latitude: marker.latitude, longitude: marker.longitude))
    }

    private mutating func updateEnd(_ end: Date) {
        summary.endedAt = end
        summary.duration = end.timeIntervalSince(summary.startedAt)
        summary.averageSpeedMPS = summary.duration > 0 ? summary.distanceMeters / summary.duration : 0
        summary.movingAverageSpeedMPS = summary.movingDuration > 0 ? summary.distanceMeters / summary.movingDuration : 0
        summary.stopCount = stops.count
        summary.eventCount = events.count
    }
}
