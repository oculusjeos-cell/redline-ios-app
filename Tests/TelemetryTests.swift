import Foundation
import XCTest
@testable import Redline

final class TelemetryTests: XCTestCase {
    private let epoch = Date(timeIntervalSinceReferenceDate: 100_000)

    private func fix(_ seconds: Double, _ meters: Double, _ speed: Double, accuracy: Double = 4) -> GPSFix {
        GPSFix(timestamp: epoch.addingTimeInterval(seconds), latitude: 41.8 + meters / 111_195, longitude: -87.6,
               altitude: 180, horizontalAccuracy: accuracy, verticalAccuracy: 5, speed: speed, speedAccuracy: 1, heading: 0)
    }

    func testRejectsBadFixesAndSplitsGaps() throws {
        var filter = TelemetryFilter()
        XCTAssertTrue(try XCTUnwrap(filter.ingest(fix(0, 0, 10))).isSegmentStart)
        XCTAssertNil(filter.ingest(fix(1, 400, 10)))
        XCTAssertNil(filter.ingest(fix(1, 10, 10, accuracy: 125)))
        XCTAssertNil(filter.ingest(fix(1, 10, 65)))
        XCTAssertNil(filter.ingest(fix(0, 0, 10)))
        XCTAssertEqual(try XCTUnwrap(filter.ingest(fix(1, 10, 14))).accelerationMPS2, 4)
        XCTAssertEqual(try XCTUnwrap(filter.ingest(fix(2, 20, 190))).speedMPS, 10, accuracy: 0.1)
        XCTAssertTrue(try XCTUnwrap(filter.ingest(fix(81, 600, 12))).isSegmentStart)
        var recovered = TelemetryFilter(last: filter.last, markNextSegment: true)
        XCTAssertTrue(try XCTUnwrap(recovered.ingest(fix(83, 620, 12))).isSegmentStart)
        XCTAssertFalse(try XCTUnwrap(recovered.ingest(fix(85, 645, 12))).isSegmentStart)
    }

    func testDriveConfirmationRequiresSustainedMotionAndRejectsPedestrians() throws {
        var filter = TelemetryFilter()
        var detector = DriveStartDetector()
        for i in 0...2 {
            let point = try XCTUnwrap(filter.ingest(fix(Double(i) * 3, Double(i) * 33, 11)))
            XCTAssertNil(detector.consider(point, automotive: false, pedestrian: true))
        }
        for i in 3...5 {
            let point = try XCTUnwrap(filter.ingest(fix(Double(i) * 3, Double(i) * 33, 11)))
            let result = detector.consider(point, automotive: false, pedestrian: false)
            if i == 5 {
                XCTAssertEqual(result?.count, 3)
                XCTAssertEqual(result?.first?.timestamp, epoch.addingTimeInterval(9))
                XCTAssertEqual(result?.first?.isSegmentStart, true)
            } else { XCTAssertNil(result) }
        }
    }

    func testAccumulatesStopAndEventsWithoutBridgingGPSGap() throws {
        var filter = TelemetryFilter()
        var trip = TripAccumulator(startedAt: epoch)
        for fix in [fix(0, 0, 2), fix(1, 5, 6), fix(2, 8, 0), fix(20, 8, 0), fix(22, 24, 8), fix(200, 500, 9)] {
            trip.append(try XCTUnwrap(filter.ingest(fix)))
        }
        trip.finish(at: epoch.addingTimeInterval(200), interrupted: true)
        XCTAssertEqual(trip.summary.distanceMeters, 24, accuracy: 0.25)
        XCTAssertEqual(trip.summary.movingDuration, 4, accuracy: 0.01)
        XCTAssertEqual(trip.summary.movingAverageSpeedMPS, 6, accuracy: 0.1)
        XCTAssertEqual(trip.summary.maximumSpeedMPS, 9)
        XCTAssertEqual(trip.stops.first?.duration, 20)
        XCTAssertEqual(trip.events.map(\.kind), [.acceleration, .braking, .acceleration])
        XCTAssertTrue(trip.summary.interrupted)
    }

    // MARK: Trip replay

    private static let metersPerDegreeEast = 111_195 * cos(41.8 * .pi / 180)

    /// A synthetic recorded point `meters` east of a fixed place, `seconds` after `epoch`.
    private func point(_ seconds: Double, east meters: Double, latitude: Double = 41.8, longitude: Double? = nil,
                       segmentStart: Bool = false) -> TripPoint {
        TripPoint(timestamp: epoch.addingTimeInterval(seconds), latitude: latitude,
                  longitude: longitude ?? -87.6 + meters / Self.metersPerDegreeEast, speedMPS: 20, altitude: 180,
                  horizontalAccuracy: 5, heading: 90, verticalAccuracy: 4, accelerationMPS2: nil,
                  isSegmentStart: segmentStart)
    }

    private func east(of frame: TripReplayTimeline.Frame?) -> Double {
        ((frame?.longitude ?? .nan) + 87.6) * Self.metersPerDegreeEast
    }

    func testReplayMovesBetweenPointsAtTheRecordedPace() throws {
        let timeline = TripReplayTimeline(points: [point(0, east: 0), point(2, east: 40), point(3, east: 60)])
        XCTAssertEqual(timeline.duration, 3)
        XCTAssertEqual(east(of: timeline.frame(at: 0.5)), 10, accuracy: 0.01)
        XCTAssertEqual(east(of: timeline.frame(at: 1)), 20, accuracy: 0.01)
        XCTAssertEqual(east(of: timeline.frame(at: 2.5)), 50, accuracy: 0.01)
        // The readout names the recorded point nearest in time.
        XCTAssertEqual(timeline.frame(at: 0.5)?.sampleIndex, 0)
        XCTAssertEqual(timeline.frame(at: 1.6)?.sampleIndex, 1)
        XCTAssertEqual(timeline.frame(at: 2.4)?.sampleIndex, 1)
        XCTAssertEqual(timeline.frame(at: 2.6)?.sampleIndex, 2)
        // Before the start and after the end the marker rests on the first and the last point.
        XCTAssertEqual(east(of: timeline.frame(at: -4)), 0, accuracy: 0.01)
        XCTAssertEqual(east(of: timeline.frame(at: 40)), 60, accuracy: 0.01)
        XCTAssertEqual(timeline.frame(at: 40)?.sampleIndex, 2)
        XCTAssertEqual(east(of: timeline.frame(at: .nan)), 0, accuracy: 0.01)
        XCTAssertNil(TripReplayTimeline(points: []).frame(at: 0))
        XCTAssertEqual(TripReplayTimeline(points: [point(0, east: 5)]).frame(at: 3)?.sampleIndex, 0)
    }

    func testReplayHoldsThenStepsAcrossBreaksLongGapsAndImplausibleJumps() throws {
        let timeline = TripReplayTimeline(points: [
            point(0, east: 0),
            point(1, east: 20),
            point(2, east: 40, segmentStart: true),  // a recording break
            point(30, east: 60),                     // 28 s with no fix
            point(31, east: 5_000),                  // 4.9 km in a second
            point(32, east: 5_020),
        ])
        for (offset, place, sample) in [(1.0, 20.0, 1), (1.5, 20, 1), (1.99, 20, 1), (2, 40, 2), (16, 40, 2),
                                        (29.9, 40, 2), (30, 60, 3), (30.5, 60, 3), (31, 5_000, 4)] {
            let frame = timeline.frame(at: offset)
            XCTAssertEqual(east(of: frame), place, accuracy: 0.01, "At \(offset) s")
            XCTAssertEqual(frame?.sampleIndex, sample, "At \(offset) s")
        }
        // A plausible stretch after the jump moves again.
        XCTAssertEqual(east(of: timeline.frame(at: 31.5)), 5_010, accuracy: 0.01)
        // Exactly 20 s between fixes still moves; just over it holds.
        let edge = TripReplayTimeline(points: [point(0, east: 0), point(20, east: 400), point(40.5, east: 800)])
        XCTAssertEqual(east(of: edge.frame(at: 10)), 200, accuracy: 0.01)
        XCTAssertEqual(east(of: edge.frame(at: 30)), 400, accuracy: 0.01)
    }

    func testReplayKeepsDuplicateAndOutOfOrderTimestampsMonotonic() throws {
        let timeline = TripReplayTimeline(points: [
            point(0, east: 0), point(2, east: 40), point(2, east: 40), point(1, east: 45), point(4, east: 80),
        ])
        XCTAssertEqual(timeline.count, 5)
        XCTAssertEqual(timeline.duration, 4)
        XCTAssertEqual(timeline.offset(of: 3), 2, "An earlier timestamp is held at the one before it")
        XCTAssertEqual(timeline.offset(of: 99), 4)
        XCTAssertEqual(east(of: timeline.frame(at: 1)), 20, accuracy: 0.01)
        XCTAssertEqual(east(of: timeline.frame(at: 3)), 62.5, accuracy: 0.01)
        var previous = -Double.infinity
        for step in 0...400 {
            let offset = Double(step) / 100
            XCTAssertGreaterThanOrEqual(timeline.offset(of: timeline.index(at: offset) ?? 0), previous - 1e-9)
            previous = timeline.offset(of: timeline.index(at: offset) ?? 0)
            XCTAssertTrue(east(of: timeline.frame(at: offset)).isFinite)
        }
    }

    func testReplayCrossesTheAntimeridianTheShortWay() throws {
        // About 56 m in a second at 60° north, so the step is a plausible one and is shown as motion.
        let timeline = TripReplayTimeline(points: [
            point(0, east: 0, latitude: 60, longitude: 179.9995), point(1, east: 0, latitude: 60, longitude: -179.9995),
        ])
        let quarter = try XCTUnwrap(timeline.frame(at: 0.25))
        XCTAssertEqual(quarter.longitude, 179.99975, accuracy: 1e-9)
        let threeQuarters = try XCTUnwrap(timeline.frame(at: 0.75))
        XCTAssertEqual(threeQuarters.longitude, -179.99975, accuracy: 1e-9)
        let middle = try XCTUnwrap(timeline.frame(at: 0.5))
        XCTAssertEqual(abs(middle.longitude), 180, accuracy: 1e-9)
    }

    func testReplayHintedLookupMatchesBinarySearchForPlaySeekAndRate() throws {
        // A deterministic trip: irregular 0.2 to 3 s steps, with breaks and gaps.
        var seed: UInt64 = 0x5EED
        func random() -> Double {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(seed >> 11) / Double(1 << 53)
        }
        var points: [TripPoint] = []
        var time = 0.0
        var meters = 0.0
        for index in 0..<2_000 {
            let gap = index % 211 == 0 ? 45 : 0.2 + random() * 2.8
            time += gap
            meters += gap * 18
            points.append(point(time, east: meters, segmentStart: index % 503 == 0))
        }
        let timeline = TripReplayTimeline(points: points)
        var hint: Int?
        var offset = 0.0
        var checked = 0
        // 60 Hz at 1x, 10x and 100x, then scrubs backwards and forwards.
        for (rate, frames) in [(1.0, 600), (10, 600), (100, 600)] {
            for _ in 0..<frames {
                offset = min(timeline.duration, offset + rate / 60)
                let hinted = timeline.frame(at: offset, hint: &hint)
                XCTAssertEqual(hinted, timeline.frame(at: offset))
                XCTAssertEqual(hint, timeline.index(at: offset))
                checked += 1
            }
        }
        for target in [10.0, timeline.duration, 0, timeline.duration / 2, timeline.duration / 3, -5, 1e9] {
            let hinted = timeline.frame(at: target, hint: &hint)
            XCTAssertEqual(hinted, timeline.frame(at: target))
            checked += 1
        }
        XCTAssertEqual(checked, 1_807)
    }

    func testReplayPlaybackClockSeeksPausesAndChangesSpeedWithoutJumps() {
        let duration = 100.0
        var playback = TripReplayPlayback()
        XCTAssertFalse(playback.isPlaying)
        XCTAssertNil(playback.endTime(duration: duration))
        playback.play(at: 10, duration: duration)
        XCTAssertTrue(playback.isPlaying)
        XCTAssertEqual(playback.offset(at: 15, duration: duration), 5)
        XCTAssertEqual(playback.offset(at: 9, duration: duration), 0, "A clock read before the anchor holds")

        playback.setRate(2, at: 15, duration: duration)
        XCTAssertEqual(playback.offset(at: 15, duration: duration), 5, "A speed change keeps the place")
        XCTAssertEqual(playback.offset(at: 20, duration: duration), 15)
        XCTAssertEqual(playback.endTime(duration: duration), 15 + 95 / 2.0)

        playback.pause(at: 20, duration: duration)
        XCTAssertFalse(playback.isPlaying)
        XCTAssertEqual(playback.offset(at: 1_000, duration: duration), 15, "Paused time does not run")
        playback.setRate(5, at: 30, duration: duration)
        XCTAssertEqual(playback.offset(at: 40, duration: duration), 15, "A speed change while paused keeps the place")

        playback.seek(to: 50, duration: duration)
        XCTAssertEqual(playback.offset(at: 0, duration: duration), 50)
        playback.play(at: 30, duration: duration)
        XCTAssertEqual(playback.endTime(duration: duration), 40)
        XCTAssertEqual(playback.offset(at: 200, duration: duration), 100, "Playback stops at the end of the trip")

        // A seek while playing pauses at the new place.
        playback.seek(to: 20, duration: duration)
        XCTAssertFalse(playback.isPlaying)
        XCTAssertEqual(playback.offset(at: 500, duration: duration), 20)

        // Play from the very end starts again at the beginning.
        playback.seek(to: 500, duration: duration)
        XCTAssertEqual(playback.offset(at: 0, duration: duration), 100)
        playback.play(at: 300, duration: duration)
        XCTAssertEqual(playback.offset(at: 300, duration: duration), 0)

        // Bad input never yields a bad clock.
        playback.seek(to: -.infinity, duration: duration)
        XCTAssertEqual(playback.offset(at: 0, duration: duration), 0)
        XCTAssertEqual(TripReplayPlayback(offset: -3, rate: .nan).rate, 1)
        XCTAssertEqual(TripReplayPlayback(rate: 1_000).rate, 100)
        var empty = TripReplayPlayback()
        empty.play(at: 0, duration: 0)
        XCTAssertFalse(empty.isPlaying, "A trip with no duration does not play")
    }

    /// Smoothness and workload of the 1.3.0 replay model and the current one on the same synthetic trip,
    /// at 60 display frames a second. The metrics are attached; the assertions hold the shape of the gain.
    func testReplaySmoothnessAndWorkloadAgainstThe130Model() throws {
        // 1 Hz fixes at 20 m/s for a minute, a 30 s recording break, then another minute.
        var points = (0...59).map { point(Double($0), east: Double($0) * 20) }
        points += (0...60).map { point(90 + Double($0), east: 1_400 + Double($0) * 20, segmentStart: $0 == 0) }
        let timeline = TripReplayTimeline(points: points)
        let duration = timeline.duration
        let first = points[0].timestamp
        let breakStart = 59.0
        let breakEnd = 90.0

        // 1.3.0: the offset advanced on a 100 ms timer, and every view update searched for the nearest
        // recorded point twice (the map and the readout) and redrew the whole replay view.
        var comparisons = 0
        func nearest(_ offset: TimeInterval) -> Int {
            let target = first.addingTimeInterval(offset)
            var low = 0
            var high = points.count - 1
            while low < high {
                comparisons += 1
                let middle = (low + high) / 2
                if points[middle].timestamp < target { low = middle + 1 } else { high = middle }
            }
            if low > 0, abs(points[low - 1].timestamp.timeIntervalSince(target)) < abs(points[low].timestamp.timeIntervalSince(target)) {
                return low - 1
            }
            return low
        }
        struct Metrics {
            var frames = 0
            var maxStep = 0.0
            var positions = 0
            var viewUpdates = 0
            var lookups = 0
            var pathInsideBreak = 0
        }
        func eastOf(_ index: Int) -> Double { (points[index].longitude + 87.6) * Self.metersPerDegreeEast }

        var old = Metrics()
        var oldOffset = 0.0
        var oldIndex = nearest(0)
        var lastPlace = eastOf(oldIndex)
        var nextTimer = 0.1
        var frame = 0
        while oldOffset < duration {
            frame += 1
            let clock = Double(frame) / 60
            if clock >= nextTimer {
                nextTimer += 0.1
                oldOffset = min(duration, clock)
                oldIndex = nearest(oldOffset)
                _ = nearest(oldOffset)
                old.viewUpdates += 1
                old.lookups += 2
            }
            let place = eastOf(oldIndex)
            let crossesBreak = oldOffset > breakStart && oldOffset <= breakEnd + 1
            if place != lastPlace {
                old.positions += 1
                if !crossesBreak { old.maxStep = max(old.maxStep, abs(place - lastPlace)) }
            }
            lastPlace = place
            old.frames += 1
        }
        let oldComparisons = comparisons

        var new = Metrics()
        var hint: Int?
        lastPlace = 0
        frame = 0
        var newOffset = 0.0
        var lastReadout = -1.0
        while newOffset < duration {
            frame += 1
            let clock = Double(frame) / 60
            newOffset = min(duration, clock)
            let found = timeline.frame(at: newOffset, hint: &hint)
            let current = try XCTUnwrap(found)
            new.lookups += 1
            // The readout refreshes four times a second; the map moves the marker on every frame.
            if clock - lastReadout >= 0.25 {
                lastReadout = clock
                new.viewUpdates += 1
            }
            let place = east(of: current)
            if newOffset > breakStart, newOffset < breakEnd, abs(place - 59 * 20) > 0.001 { new.pathInsideBreak += 1 }
            let crossesBreak = newOffset >= breakEnd && newOffset < breakEnd + 1 / 30
            if abs(place - lastPlace) > 0.0001 {
                new.positions += 1
                if !crossesBreak { new.maxStep = max(new.maxStep, abs(place - lastPlace)) }
            }
            lastPlace = place
            new.frames += 1
        }

        let movingSeconds = duration - (breakEnd - breakStart)
        let report = [
            "Synthetic trip: 121 points, 1 Hz at 20 m/s, a 30 s break, \(Int(duration)) s, 60 display frames a second.",
            "Model-level comparison, not a device rendering measurement.",
            String(format: "1.3.0: largest marker step between frames %.2f m, %.1f marker positions per moving second, "
                   + "%d replay view updates, %d nearest-point searches, %d comparisons",
                   old.maxStep, Double(old.positions) / movingSeconds, old.viewUpdates, old.lookups, oldComparisons),
            String(format: "now:   largest marker step between frames %.2f m, %.1f marker positions per moving second, "
                   + "%d readout updates, %d hinted lookups, %d frames drawn inside the break off the last point",
                   new.maxStep, Double(new.positions) / movingSeconds, new.viewUpdates, new.lookups, new.pathInsideBreak),
        ].joined(separator: "\n")
        let attachment = XCTAttachment(string: report)
        attachment.name = "Replay smoothness and workload"
        attachment.lifetime = .keepAlways
        add(attachment)

        XCTAssertGreaterThanOrEqual(old.maxStep, 19.9, "The 1.3.0 marker jumped a whole recorded point")
        XCTAssertLessThanOrEqual(new.maxStep, 20.0 / 60 + 0.01, "The marker moves at most one frame of travel")
        XCTAssertGreaterThan(Double(new.positions) / movingSeconds, 55)
        XCTAssertLessThanOrEqual(Double(old.positions) / movingSeconds, 1.1)
        XCTAssertEqual(new.pathInsideBreak, 0, "No path is drawn across the recording break")
        XCTAssertLessThan(new.viewUpdates * 2, old.viewUpdates, "The replay view updates less than half as often")
    }

    @MainActor
    func testTripEndpointsShowASavedPlaceNameOverItsAddressOrTheAddressAlone() {
        // Synthetic labels only.
        let named = TripDetailView.endpointLines(name: "Test Market", address: "12 Sample St, Springfield")
        XCTAssertEqual(named.primary, "Test Market")
        XCTAssertEqual(named.secondary, "12 Sample St, Springfield")
        let plain = TripDetailView.endpointLines(name: nil, address: "12 Sample St, Springfield")
        XCTAssertEqual(plain.primary, "12 Sample St, Springfield")
        XCTAssertNil(plain.secondary)
        // A name that repeats the street line, or is blank, falls back to the address alone.
        XCTAssertNil(TripDetailView.endpointLines(name: "12 sample st", address: "12 Sample St, Springfield").secondary)
        XCTAssertNil(TripDetailView.endpointLines(name: "  ", address: "12 Sample St").secondary)
        // A name with no address still shows; nothing at all shows nothing.
        let nameOnly = TripDetailView.endpointLines(name: "Test Market", address: "  ")
        XCTAssertEqual(nameOnly.primary, "Test Market")
        XCTAssertNil(nameOnly.secondary)
        let empty = TripDetailView.endpointLines(name: nil, address: nil)
        XCTAssertNil(empty.primary)
        XCTAssertNil(empty.secondary)
    }
}
