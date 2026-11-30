import Charts
import SwiftUI

struct InsightsView: View {
    @Environment(TripStore.self) private var store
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
            InstrumentSurface {
                VStack(alignment: .leading, spacing: 16) {
                    InstrumentHeader(title: metric.heading, detail: metric.unit)
                    CockpitSegments("Chart metric", selection: $metric, options: ChartMetric.allCases) { $0.rawValue }
                        .accessibilityIdentifier("stats.metric")

                    if trips.isEmpty {
                        ContentUnavailableView("No trips in this period", systemImage: "chart.bar.xaxis",
                                               description: Text("Recorded trips will appear here."))
                            .frame(minHeight: 172)
                    } else {
                        chart(buckets, selected: selected, interval: interval)
                        if let selected {
                            Text("\(selected.start.formatted(period.labelStyle)) · \(metric.description(selected))")
                                .font(CockpitType.value(.footnote))
                                .foregroundStyle(palette.ink)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Text("Grouped by trip departure time. Touch a bar to read it.")
                            .font(.footnote)
                            .foregroundStyle(palette.inkSoft)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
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

    private func totals(_ trips: [TripSummary]) -> some View {
        let meters = trips.reduce(0) { $0 + $1.distanceMeters }
        let moving = trips.reduce(0) { $0 + $1.movingDuration }
        let duration = trips.reduce(0) { $0 + $1.duration }
        let maximum = trips.map(\.maximumSpeedMPS).max() ?? 0

        let average = duration > 0 ? meters / duration : 0

        return InstrumentSurface(.face) {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 0) {
                    InstrumentHeader(title: period.heading, detail: "Distance")
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(TelemetryFormat.distance(meters))
                            .font(Font.system(size: min(heroSize, 92), weight: .medium).monospacedDigit())
                            .tracking(-1)
                            .foregroundStyle(palette.ink)
                            .lineLimit(1)
                            .minimumScaleFactor(0.4)
                        Text("mi")
                            .font(CockpitType.unit(.headline))
                            .foregroundStyle(palette.inkSoft)
                            .lineLimit(1)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Total distance, \(TelemetryFormat.distance(meters)) miles")
                }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8, alignment: .topLeading),
                                         count: typeSize.isAccessibilitySize ? 1 : 2),
                          alignment: .leading, spacing: 8) {
                    InstrumentWell {
                        InstrumentReadout(title: "Trips", value: trips.count.formatted(), scale: .compact)
                    }
                    InstrumentWell {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Moving time")
                                .font(.caption.weight(.medium)).foregroundStyle(palette.inkSoft)
                            Text(TelemetryFormat.duration(moving))
                                .font(.headline.monospacedDigit()).foregroundStyle(palette.ink)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Moving time")
                        .accessibilityValue(TelemetryFormat.duration(moving))
                        .accessibilityIdentifier("stats.movingTime")
                    }
                    InstrumentWell {
                        InstrumentReadout(title: "Top speed", value: TelemetryFormat.speed(maximum), unit: "mph", scale: .compact,
                                          spoken: "\(TelemetryFormat.speed(maximum)) miles per hour")
                    }
                    InstrumentWell {
                        InstrumentReadout(title: "Average speed", value: TelemetryFormat.speed(average), unit: "mph", scale: .compact,
                                          spoken: "\(TelemetryFormat.speed(average)) miles per hour")
                    }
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
