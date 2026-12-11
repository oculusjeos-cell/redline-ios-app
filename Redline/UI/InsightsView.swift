import Charts
import SwiftUI

struct InsightsView: View {
    @Environment(TripStore.self) private var store
    @Environment(Garage.self) private var garage
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.cockpit) private var palette
    @ScaledMetric(relativeTo: .largeTitle) private var heroSize = 58.0
    @State private var period: Period = .week
    @State private var metric: ChartMetric = .distance
    @State private var selectedDate: Date?

    var body: some View {
        let calendar = Calendar.current
        let now = Date.now
        let interval = period.interval(now: now, calendar: calendar, earliest: store.trips.map(\.startedAt).min())
        let trips = store.trips.filter { $0.startedAt >= interval.start && $0.startedAt < interval.end }
        let buckets = makeBuckets(trips: trips, interval: interval, calendar: calendar)
        let selected = selectedDate.flatMap { date in
            buckets.first { calendar.isDate($0.start, equalTo: date, toGranularity: period.unit) }
        }

        CockpitPage {
            periodPicker
            totals(trips)
            if !trips.isEmpty { comparisons(trips) }
            InstrumentSurface {
                VStack(alignment: .leading, spacing: 16) {
                    InstrumentHeader(title: metric.heading, detail: metric.unit)
                    CockpitSegments("Chart metric", selection: $metric, options: ChartMetric.allCases) { $0.rawValue }
                        .accessibilityIdentifier("stats.metric")

                    if trips.isEmpty {
                        ContentUnavailableView("No trips in this period", systemImage: "chart.bar.xaxis",
                                               description: nil)
                            .frame(minHeight: 172)
                    } else {
                        chart(buckets, selected: selected, interval: interval)
                        if let selected {
                            Text("\(selected.start.formatted(period.labelStyle)) · \(metric.description(selected))")
                                .font(CockpitType.value(.footnote))
                                .foregroundStyle(palette.ink)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            if !store.trips.isEmpty { records }
        }
        .navigationTitle("Stats")
        .onChange(of: period) { selectedDate = nil }
        .onChange(of: metric) { selectedDate = nil }
    }

    private var periodPicker: some View {
        Group {
            if typeSize.isAccessibilitySize {
                // Five names do not fit across at very large type, so the period becomes a menu.
                InstrumentSurface(padding: 12) {
                    Picker("Period", selection: $period) {
                        ForEach(Period.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.menu)
                    .accessibilityIdentifier("stats.period")
                }
            } else {
                CockpitSegments("Period", selection: $period, options: Period.allCases) { $0.rawValue }
                    .accessibilityIdentifier("stats.period")
            }
        }
    }

    /// Fuel for the period's drives, at the car's MPG and the gas price last seen. None for an electric car.
    private func fuelItem(_ trips: [TripSummary]) -> [ScoreRow.Item] {
        let costs = trips.compactMap { FuelCost.dollars(for: $0, cars: garage.cars) }
        guard !costs.isEmpty else { return [] }
        let total = costs.reduce(0, +)
        return [.init(id: "fuel", value: FuelCost.text(total), caption: "Fuel", identifier: "stats.fuel",
                      spoken: "about \(FuelCost.text(total)) in fuel")]
    }

    /// The period's distance as one big scoreboard figure, like a trip computer's odometer, with the
    /// drives, time and speeds on one row under it.
    private func totals(_ trips: [TripSummary]) -> some View {
        let meters = trips.reduce(0) { $0 + $1.distanceMeters }
        let moving = trips.reduce(0) { $0 + $1.movingDuration }
        let duration = trips.reduce(0) { $0 + $1.duration }
        let maximum = trips.map(\.maximumSpeedMPS).max() ?? 0
        let average = duration > 0 ? meters / duration : 0

        return InstrumentSurface(.face) {
            VStack(spacing: 14) {
                VStack(spacing: 2) {
                    ScoreCaption(period == .lifetime ? "You've driven" : "\(period.heading), you drove")
                    Text(TelemetryFormat.distance(meters))
                        .font(ScoreType.hero(min(heroSize * 1.45, 110)))
                        .tracking(-1.5)
                        .foregroundStyle(palette.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.4)
                        .contentTransition(.numericText())
                    Text("MILES")
                        .font(.caption.weight(.bold))
                        .tracking(1.6)
                        .foregroundStyle(palette.inkSoft)
                }
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Total distance, \(TelemetryFormat.distance(meters)) miles")
                InstrumentRule()
                ScoreRow(items: [
                    .init(id: "trips", value: trips.count.formatted(), caption: trips.count == 1 ? "Drive" : "Drives"),
                    .init(id: "movingTime", value: TelemetryFormat.duration(moving), caption: "Moving time",
                          identifier: "stats.movingTime"),
                    .init(id: "top", value: TelemetryFormat.speed(maximum), caption: "Top mph",
                          spoken: "\(TelemetryFormat.speed(maximum)) miles per hour"),
                    .init(id: "average", value: TelemetryFormat.speed(average), caption: "Avg mph",
                          spoken: "\(TelemetryFormat.speed(average)) miles per hour"),
                ] + fuelItem(trips))
            }
        }
    }

    /// Two playful ways to see the distance: laps of a 2.5 mile speedway oval and the trip around the Earth.
    private func comparisons(_ trips: [TripSummary]) -> some View {
        let miles = TelemetryFormat.miles(trips.reduce(0) { $0 + $1.distanceMeters })
        let laps = miles / 2.5
        let earth = miles / 24_901 * 100
        let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: typeSize.isAccessibilitySize ? 1 : 2)
        return LazyVGrid(columns: columns, spacing: 10) {
            ComparisonCard(value: laps < 10 ? laps.formatted(.number.precision(.fractionLength(1))) : Int(laps).formatted(),
                           unit: "×", caption: "Speedway laps") {
                OvalLapArt(fraction: laps.truncatingRemainder(dividingBy: 1))
            }
            ComparisonCard(value: earth.formatted(.number.precision(.fractionLength(earth < 10 ? 1 : 0))),
                           unit: "%", caption: "Around Earth") {
                GlobeRingArt(fraction: earth / 100)
            }
        }
    }

    /// Bests across every trip, whatever the period: top speed between laurels, then the rest in pairs.
    private var records: some View {
        let records = DrivingRecords(store.trips)
        let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: typeSize.isAccessibilitySize ? 1 : 2)
        func when(_ best: DrivingRecords.Best) -> String {
            [best.date.formatted(.dateTime.month(.abbreviated).day()), best.place].compactMap { $0 }.joined(separator: " · ")
        }
        return VStack(alignment: .leading, spacing: 10) {
            Label("Records", systemImage: "trophy.fill")
                .font(.title3.weight(.bold))
                .foregroundStyle(palette.ink)
                .labelStyle(RecordsLabelStyle(tint: palette.signal))
                .padding(.top, 6)
                .accessibilityAddTraits(.isHeader)
            if let top = records.topSpeed {
                RecordCard(caption: "Top speed", value: TelemetryFormat.speed(top.value), unit: "mph",
                           detail: when(top), laurels: true)
                    .accessibilityIdentifier("stats.record.topSpeed")
            }
            LazyVGrid(columns: columns, spacing: 10) {
                if let longest = records.longestDrive {
                    RecordCard(caption: "Longest drive", value: TelemetryFormat.distance(longest.value), unit: "mi",
                               detail: when(longest), large: false)
                }
                if let time = records.longestTime {
                    RecordCard(caption: "Longest time", value: TelemetryFormat.duration(time.value), unit: "",
                               detail: time.date.formatted(.dateTime.month(.abbreviated).day()), large: false)
                }
                if let day = records.bestDay {
                    RecordCard(caption: "Best day", value: TelemetryFormat.distance(day.value), unit: "mi",
                               detail: day.date.formatted(.dateTime.month(.abbreviated).day()), large: false)
                }
                if records.longestStreak > 0 {
                    RecordCard(caption: "Streak", value: records.longestStreak.formatted(),
                               unit: records.longestStreak == 1 ? "day" : "days",
                               detail: nil, large: false)
                }
            }
        }
    }

    private func chart(_ buckets: [Bucket], selected: Bucket?, interval: DateInterval) -> some View {
        Chart {
            ForEach(buckets) { bucket in
                BarMark(x: .value("Period", bucket.start, unit: period.unit),
                        y: .value(metric.unit, metric.value(bucket)))
                    .foregroundStyle(barColor(bucket, selected: selected))
                    .cornerRadius(3)
                    .accessibilityLabel(bucket.start.formatted(period.labelStyle))
                    .accessibilityValue(metric.description(bucket))
            }
        }
        .chartXScale(domain: interval.start...interval.end)
        .chartXAxis { AxisMarks(values: .automatic(desiredCount: 5)) }
        .chartYAxis { AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) }
        .chartXSelection(value: $selectedDate)
        .frame(height: 186)
        .accessibilityIdentifier("stats.chart")
    }

    /// Ink bars. The bar under the finger turns red and the rest step back.
    private func barColor(_ bucket: Bucket, selected: Bucket?) -> Color {
        guard let selected else { return palette.ink }
        return selected.id == bucket.id ? palette.signal : palette.inkFaint
    }

    private func makeBuckets(trips: [TripSummary], interval: DateInterval, calendar: Calendar) -> [Bucket] {
        let grouped = Dictionary(grouping: trips) {
            calendar.dateInterval(of: period.unit, for: $0.startedAt)?.start ?? interval.start
        }
        var starts: [Date] = []
        var time = interval.start
        while time < interval.end {
            starts.append(time)
            guard let next = calendar.date(byAdding: period.unit, value: 1, to: time), next > time else { break }
            time = next
        }
        return starts.map { start in
            let trips = grouped[start] ?? []
            return Bucket(start: start, trips: trips.count,
                          distance: trips.reduce(0) { $0 + $1.distanceMeters },
                          movingTime: trips.reduce(0) { $0 + $1.movingDuration })
        }
    }

    struct Bucket: Identifiable {
        let start: Date
        let trips: Int
        let distance: Double
        let movingTime: TimeInterval

        var id: Date { start }
    }

    enum Period: String, CaseIterable, Identifiable {
        case today = "Today", week = "Week", month = "Month", year = "Year", lifetime = "Lifetime"

        var id: Self { self }

        var heading: String {
            switch self {
            case .today: "Today"
            case .week: "This week"
            case .month: "This month"
            case .year: "This year"
            case .lifetime: "Lifetime"
            }
        }

        var unit: Calendar.Component {
            switch self {
            case .today: .hour
            case .week, .month: .day
            case .year: .month
            case .lifetime: .year
            }
        }

        var labelStyle: Date.FormatStyle {
            switch self {
            case .today: .dateTime.hour().minute()
            case .week, .month: .dateTime.month(.abbreviated).day()
            case .year: .dateTime.month(.abbreviated).year()
            case .lifetime: .dateTime.year()
            }
        }

        func interval(now: Date, calendar: Calendar, earliest: Date?) -> DateInterval {
            let component: Calendar.Component
            switch self {
            case .today: component = .day
            case .week: component = .weekOfYear
            case .month: component = .month
            case .year, .lifetime: component = .year
            }
            let current = calendar.dateInterval(of: component, for: now) ?? DateInterval(start: now, duration: 86_400)
            if self == .lifetime, let earliest, let past = calendar.dateInterval(of: .year, for: earliest) {
                return DateInterval(start: min(past.start, current.start), end: current.end)
            }
            return current
        }
    }

    enum ChartMetric: String, CaseIterable, Identifiable {
        case distance = "Distance", trips = "Trips", time = "Time"

        var id: Self { self }

        var unit: String {
            switch self {
            case .distance: "Miles"
            case .trips: "Trips"
            case .time: "Minutes"
            }
        }

        var heading: String {
            switch self {
            case .distance: "Distance traveled"
            case .trips: "Trips recorded"
            case .time: "Time in motion"
            }
        }

        func value(_ bucket: Bucket) -> Double {
            switch self {
            case .distance: TelemetryFormat.miles(bucket.distance)
            case .trips: Double(bucket.trips)
            case .time: bucket.movingTime / 60
            }
        }

        func description(_ bucket: Bucket) -> String {
            switch self {
            case .distance: "\(TelemetryFormat.distance(bucket.distance)) miles"
            case .trips: bucket.trips == 1 ? "1 trip" : "\(bucket.trips) trips"
            case .time: TelemetryFormat.duration(bucket.movingTime)
            }
        }
    }
}

/// The Records heading: a red trophy beside bold words.
private struct RecordsLabelStyle: LabelStyle {
    let tint: Color
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 8) {
            configuration.icon.foregroundStyle(tint)
            configuration.title
        }
    }
}
