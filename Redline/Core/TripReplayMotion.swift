import Foundation

/// Where the replay marker is at any moment of a recorded trip, by elapsed trip time.
///
/// Display only. The recorded points, the route drawing, charts and exports are never changed. Between two
/// recorded points of one segment the marker moves along the straight line the route is drawn with, at the
/// pace the timestamps give. Across a segment break, a long stretch without fixes or an implausible jump it
/// stays on the last point and steps at the next point's time, so no path is drawn where none was recorded.
struct TripReplayTimeline {
    struct Frame: Equatable {
        let latitude: Double
        let longitude: Double
        /// The recorded point the readout shows: nearest in time while the marker moves between two
        /// points, and the point the marker waits on while it holds across a gap.
        let sampleIndex: Int
    }

    /// The longest time between two points that is shown as motion. Longer stretches hold, then step.
    static let maximumInterpolationGap: TimeInterval = 20

    /// Seconds from the first point to the last.
    let duration: TimeInterval
    /// Seconds from the first point, never decreasing. An out-of-order timestamp is held at the one before.
    private let offsets: [TimeInterval]
    private let latitudes: [Double]
    private let longitudes: [Double]
    /// `moves[i]` is true when the marker travels from point `i` to point `i + 1`.
    private let moves: [Bool]

    init(points: [TripPoint]) {
        var offsets: [TimeInterval] = []
        var latitudes: [Double] = []
        var longitudes: [Double] = []
        var moves: [Bool] = []
        offsets.reserveCapacity(points.count)
        latitudes.reserveCapacity(points.count)
        longitudes.reserveCapacity(points.count)
        moves.reserveCapacity(points.count)
        let start = points.first?.timestamp
        for (index, point) in points.enumerated() {
            let raw = start.map { point.timestamp.timeIntervalSince($0) } ?? 0
            let offset = max(offsets.last ?? 0, raw.isFinite ? raw : 0)
            if index > 0 {
                let elapsed = offset - offsets[index - 1]
                let distance = Geo.distance(latitudes[index - 1], longitudes[index - 1], point.latitude, point.longitude)
                moves.append(!point.isSegmentStart && elapsed > 0 && elapsed <= Self.maximumInterpolationGap
                             && distance / elapsed <= TelemetryFilter.maximumPlausibleSpeed)
            }
            offsets.append(offset)
            latitudes.append(point.latitude)
            longitudes.append(point.longitude)
        }
        moves.append(false)
        self.offsets = offsets
        self.latitudes = latitudes
        self.longitudes = longitudes
        self.moves = moves
        duration = offsets.last ?? 0
    }

    var count: Int { offsets.count }

    /// Seconds from the first point to point `index`.
    func offset(of index: Int) -> TimeInterval {
        offsets[min(max(0, index), offsets.count - 1)]
    }

    /// The last point at or before `offset`. `hint`, the index found for the previous frame, makes a
    /// frame during playback a constant-time step; anything else is a binary search.
    func index(at offset: TimeInterval, hint: Int? = nil) -> Int? {
        guard !offsets.isEmpty else { return nil }
        let target = offset.isFinite ? offset : 0
        if let hint, offsets.indices.contains(hint), offsets[hint] <= target {
            var index = hint
            // Playback moves forward by at most a few points a frame.
            for _ in 0..<4 {
                guard index + 1 < offsets.count, offsets[index + 1] <= target else { return index }
                index += 1
            }
            if index + 1 == offsets.count || offsets[index + 1] > target { return index }
        }
        guard offsets[0] <= target else { return 0 }
        var low = 0
        var high = offsets.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if offsets[middle] <= target { low = middle } else { high = middle - 1 }
        }
        return low
    }

    /// The marker at `offset` seconds into the trip. `hint` is read and updated as in `index(at:hint:)`.
    func frame(at offset: TimeInterval, hint: inout Int?) -> Frame? {
        guard let index = index(at: offset, hint: hint) else { return nil }
        hint = index
        let target = min(max(offset.isFinite ? offset : 0, 0), duration)
        let next = index + 1
        guard next < offsets.count, moves[index] else {
            return Frame(latitude: latitudes[index], longitude: longitudes[index], sampleIndex: index)
        }
        let span = offsets[next] - offsets[index]
        let progress = min(1, max(0, (target - offsets[index]) / span))
        // The longitude takes the short way across the antimeridian.
        var east = longitudes[next] - longitudes[index]
        if east > 180 { east -= 360 } else if east < -180 { east += 360 }
        var longitude = longitudes[index] + east * progress
        if longitude > 180 { longitude -= 360 } else if longitude < -180 { longitude += 360 }
        let latitude = latitudes[index] + (latitudes[next] - latitudes[index]) * progress
        let nearest = target - offsets[index] < offsets[next] - target ? index : next
        return Frame(latitude: latitude, longitude: longitude, sampleIndex: nearest)
    }

    func frame(at offset: TimeInterval) -> Frame? {
        var hint: Int?
        return frame(at: offset, hint: &hint)
    }
}

/// The replay clock as plain numbers: where playback was anchored and how fast it runs since then. The
/// offset at any moment is computed from the anchor, so the map's frame tick and the readout always agree,
/// and pausing, seeking or changing speed re-anchors without a jump.
struct TripReplayPlayback: Equatable {
    /// Trip seconds at the anchor.
    private(set) var anchorOffset: TimeInterval = 0
    /// Monotonic clock seconds at the anchor while playing; nil while paused.
    private(set) var anchorTime: TimeInterval?
    private(set) var rate: Double = 1

    var isPlaying: Bool { anchorTime != nil }

    init(offset: TimeInterval = 0, rate: Double = 1) {
        anchorOffset = offset.isFinite ? max(0, offset) : 0
        self.rate = Self.valid(rate)
    }

    /// Trip seconds shown at monotonic `time`, held within the trip.
    func offset(at time: TimeInterval, duration: TimeInterval) -> TimeInterval {
        let end = max(0, duration)
        guard let anchorTime, time.isFinite else { return min(end, anchorOffset) }
        return min(end, max(0, anchorOffset + max(0, time - anchorTime) * rate))
    }

    /// Monotonic time at which playback reaches the end of the trip, or nil while paused.
    func endTime(duration: TimeInterval) -> TimeInterval? {
        guard let anchorTime else { return nil }
        return anchorTime + max(0, duration - anchorOffset) / rate
    }

    /// Starts playback. From the very end it starts again at the beginning.
    mutating func play(at time: TimeInterval, duration: TimeInterval) {
        guard !isPlaying, duration > 0 else { return }
        if anchorOffset >= duration { anchorOffset = 0 }
        anchorTime = time
    }

    mutating func pause(at time: TimeInterval, duration: TimeInterval) {
        guard isPlaying else { return }
        anchorOffset = offset(at: time, duration: duration)
        anchorTime = nil
    }

    /// Moves to `offset` and pauses, as a scrub or a tap on the route does.
    mutating func seek(to offset: TimeInterval, duration: TimeInterval) {
        anchorOffset = min(max(0, duration), offset.isFinite ? max(0, offset) : 0)
        anchorTime = nil
    }

    /// Changes speed from the current place, without a jump.
    mutating func setRate(_ newRate: Double, at time: TimeInterval, duration: TimeInterval) {
        let valid = Self.valid(newRate)
        guard valid != rate else { return }
        if isPlaying {
            anchorOffset = offset(at: time, duration: duration)
            anchorTime = time
        }
        rate = valid
    }

    private static func valid(_ rate: Double) -> Double {
        rate.isFinite && rate > 0 ? min(rate, 100) : 1
    }
}
