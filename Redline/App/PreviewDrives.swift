#if DEBUG && targetEnvironment(simulator)
import Foundation

@MainActor
enum PreviewDrives {
    static func seed(_ store: TripStore) throws {
        if ProcessInfo.processInfo.arguments.contains("-RedlineAtlasFixture") {
            try seedAtlas(store)
            return
        }
        let route: [(Double, Double)] = [
            (41.88188, -87.62793), (41.88237, -87.62794), (41.88330, -87.62794), (41.88442, -87.62794),
            (41.88563, -87.62794), (41.88660, -87.62795), (41.88772, -87.62795), (41.88870, -87.62796),
            (41.88870, -87.62796), (41.88870, -87.62796), (41.88870, -87.62796), (41.88870, -87.62910),
            (41.88871, -87.63018), (41.88872, -87.63115), (41.88872, -87.63209), (41.88872, -87.63305),
            (41.88976, -87.63305), (41.89074, -87.63306), (41.89191, -87.63306), (41.89302, -87.63306),
            (41.89303, -87.63184), (41.89303, -87.63074), (41.89303, -87.62981), (41.89303, -87.62853),
            (41.89303, -87.62715), (41.89303, -87.62622), (41.89303, -87.62472), (41.89303, -87.62472)
        ]
        let now = Date()
        for (tripIndex, age) in [1800.0, 5100, 86400, 172800, 432000, 1209600].enumerated() {
            let start = now.addingTimeInterval(-age)
            var state = TripAccumulator(startedAt: start)
            var points: [TripPoint] = []
            let longitudeShift = Double(tripIndex) * 0.0013
            for (index, coordinate) in route.enumerated() {
                let point = TripPoint(timestamp: start.addingTimeInterval(Double(index) * 11), latitude: coordinate.0,
                                      longitude: coordinate.1 - longitudeShift, speedMPS: [0, 8, 9, 10, 27].contains(index) ? 0 : Double(7 + index % 12),
                                      altitude: 183, horizontalAccuracy: 5, heading: index < 8 ? 0 : 270,
                                      verticalAccuracy: 4, accelerationMPS2: index == 2 ? 3.6 : index == 8 ? -4.1 : nil,
                                      isSegmentStart: index == 0)
                points.append(point)
                state.append(point)
            }
            state.finish(at: state.last?.timestamp ?? start, interrupted: tripIndex == 3)
            try store.saveRecording(state, newPoints: points, automatic: true, finished: true)
            try store.rename(state.summary.id, to: ["Chicago River Loop", "Morning commute", "West Loop", "After work", "Saturday drive", "River North"][tripIndex])
            let namedFixture = ProcessInfo.processInfo.arguments.contains("-RedlineEndpointNameFixture")
            try store.cacheAddresses(state.summary.id, start: "Union Station, Chicago", end: "Navy Pier, Chicago",
                                     startName: namedFixture ? "Fixture start place" : nil, endName: namedFixture ? "Fixture destination" : nil)
        }
    }

    /// Public synthetic civic coordinates only. A real recorded departure separates two shop dwells.
    private static func seedAtlas(_ store: TripStore) throws {
        let start = Date().addingTimeInterval(-1800)
        var state = TripAccumulator(startedAt: start)
        var points: [TripPoint] = []
        for seconds in stride(from: 0, through: 720, by: 30) {
            let away = seconds > 300 && seconds < 420
            let point = TripPoint(timestamp: start.addingTimeInterval(Double(seconds)),
                                  latitude: 41.88188 + (away ? 240 / 111_195 : 0), longitude: -87.62793,
                                  speedMPS: away ? 8 : 0, altitude: 180, horizontalAccuracy: 5,
                                  heading: 0, verticalAccuracy: 4, accelerationMPS2: nil, isSegmentStart: seconds == 0)
            points.append(point)
            state.append(point)
        }
        state.finish(at: start.addingTimeInterval(720), interrupted: false)
        try store.saveRecording(state, newPoints: points, automatic: false, finished: true)
        try store.rename(state.summary.id, to: "Synthetic shop visits")
        try store.cacheAddresses(state.summary.id, start: "Local market, Chicago", end: "Local market, Chicago")
    }
}
#endif
