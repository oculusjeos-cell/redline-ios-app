import SwiftUI

/// Bests across every trip, for the Stats records. Pure, so it is tested without a store.
struct DrivingRecords: Equatable {
    struct Best: Equatable {
        let value: Double
        let date: Date
        let place: String?
    }

    var topSpeed: Best?
    var longestDrive: Best?
    var longestTime: Best?
    var bestDay: Best?
    /// Most days in a row with a drive, and the run that is still going (today or yesterday).
    var longestStreak = 0
    var currentStreak = 0

    init(_ trips: [TripSummary], now: Date = .now, calendar: Calendar = .current) {
        func place(_ trip: TripSummary) -> String? {
            if let name = trip.endPlaceName, !name.isEmpty { return name }
            let parts = trip.endAddress?.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } ?? []
            // "123 Main St, Destin, FL 32541": the town reads best on a card.
            return parts.count >= 2 ? parts[1] : parts.first
        }
        if let trip = trips.filter({ $0.maximumSpeedMPS > 0 }).max(by: { $0.maximumSpeedMPS < $1.maximumSpeedMPS }) {
            topSpeed = Best(value: trip.maximumSpeedMPS, date: trip.startedAt, place: place(trip))
        }
        if let trip = trips.filter({ $0.distanceMeters > 0 }).max(by: { $0.distanceMeters < $1.distanceMeters }) {
            longestDrive = Best(value: trip.distanceMeters, date: trip.startedAt, place: place(trip))
        }
        if let trip = trips.filter({ $0.duration > 0 }).max(by: { $0.duration < $1.duration }) {
            longestTime = Best(value: trip.duration, date: trip.startedAt, place: place(trip))
        }
        let days = Dictionary(grouping: trips) { calendar.startOfDay(for: $0.startedAt) }
        if let day = days.max(by: { $0.value.reduce(0) { $0 + $1.distanceMeters } < $1.value.reduce(0) { $0 + $1.distanceMeters } }) {
            let meters = day.value.reduce(0) { $0 + $1.distanceMeters }
            if meters > 0 { bestDay = Best(value: meters, date: day.key, place: nil) }
        }
        let sorted = days.keys.sorted()
        var run = 0
        var previous: Date?
        for day in sorted {
            if let previous, calendar.dateComponents([.day], from: previous, to: day).day == 1 { run += 1 } else { run = 1 }
            longestStreak = max(longestStreak, run)
            previous = day
        }
        if let last = sorted.last {
            let gap = calendar.dateComponents([.day], from: last, to: calendar.startOfDay(for: now)).day ?? 99
            currentStreak = gap <= 1 ? run : 0
        }
    }
}

/// Big rounded figures, like a scoreboard: the one style every hero number on Stats and Trips shares.
enum ScoreType {
    static func hero(_ size: CGFloat) -> Font { .system(size: size, weight: .heavy, design: .rounded).monospacedDigit() }
    static func card(_ size: CGFloat) -> Font { .system(size: size, weight: .bold, design: .rounded).monospacedDigit() }
    static let caption = Font.caption.weight(.semibold)
}

/// A small spaced capital caption: "YOU'VE DRIVEN", "TOP SPEED".
struct ScoreCaption: View {
    let text: String
    @Environment(\.cockpit) private var palette
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text.uppercased())
            .font(ScoreType.caption)
            .tracking(1.6)
            .foregroundStyle(palette.inkSoft)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
    }
}

/// A card with a drawing on top and a figure under it, for the fun comparisons.
struct ComparisonCard<Art: View>: View {
    let value: String
    let unit: String
    let caption: String
    @ViewBuilder let art: () -> Art
    @Environment(\.cockpit) private var palette

    var body: some View {
        InstrumentSurface(padding: 14) {
            VStack(spacing: 10) {
                art().frame(height: 54)
                HStack(alignment: .firstTextBaseline, spacing: 2) {
                    Text(value).font(ScoreType.card(28)).foregroundStyle(palette.ink)
                    Text(unit).font(.subheadline.weight(.bold)).foregroundStyle(palette.inkSoft)
                }
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                ScoreCaption(caption)
            }
            .frame(maxWidth: .infinity)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(value)\(unit) \(caption)")
    }
}

/// An oval track with the part driven of the next lap in red.
struct OvalLapArt: View {
    let fraction: Double
    @Environment(\.cockpit) private var palette
    var body: some View {
        ZStack {
            Capsule().stroke(palette.track, lineWidth: 6)
            Capsule().trim(from: 0, to: max(0.02, min(1, fraction)))
                .stroke(palette.signal, style: StrokeStyle(lineWidth: 6, lineCap: .round))
        }
        .frame(width: 96, height: 44)
    }
}

/// A globe with a ring that fills as the distance goes around the Earth.
struct GlobeRingArt: View {
    let fraction: Double
    @Environment(\.cockpit) private var palette
    var body: some View {
        ZStack {
            Circle().stroke(palette.track, lineWidth: 5)
            Circle().trim(from: 0, to: max(0.02, min(1, fraction)))
                .stroke(palette.signal, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Image(systemName: "globe.americas.fill")
                .font(.system(size: 24))
                .foregroundStyle(Color(red: 0.28, green: 0.55, blue: 0.95))
        }
        .frame(width: 50, height: 50)
    }
}

/// One record: a caption, a big figure between laurels, and when and where.
struct RecordCard: View {
    let caption: String
    let value: String
    let unit: String
    let detail: String?
    var laurels = false
    var large = true
    @Environment(\.cockpit) private var palette

    var body: some View {
        InstrumentSurface(padding: large ? 18 : 14) {
            VStack(spacing: 6) {
                ScoreCaption(caption)
                HStack(spacing: 10) {
                    if laurels { laurel(flipped: false) }
                    Text(value)
                        .font(large ? ScoreType.hero(58) : ScoreType.card(30))
                        .foregroundStyle(palette.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                    if laurels { laurel(flipped: true) }
                }
                if !unit.isEmpty {
                    Text(unit.uppercased())
                        .font(.caption.weight(.bold))
                        .tracking(1.2)
                        .foregroundStyle(palette.inkSoft)
                }
                if let detail {
                    Text(detail)
                        .font(.footnote)
                        .foregroundStyle(palette.inkSoft)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
            }
            .frame(maxWidth: .infinity)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(caption)
        .accessibilityValue([value, unit, detail].compactMap { $0 }.joined(separator: " "))
    }

    private func laurel(flipped: Bool) -> some View {
        Image(systemName: flipped ? "laurel.trailing" : "laurel.leading")
            .font(.system(size: large ? 34 : 22, weight: .regular))
            .foregroundStyle(palette.inkFaint)
            .accessibilityHidden(true)
    }
}

/// A row of small figures with a caption under each, as on a scoreboard.
struct ScoreRow: View {
    struct Item: Identifiable {
        let id: String
        let value: String
        let caption: String
        var identifier: String? = nil
        var spoken: String? = nil
    }
    let items: [Item]
    @Environment(\.cockpit) private var palette
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 8))
        layout {
            ForEach(items) { item in
                VStack(alignment: typeSize.isAccessibilitySize ? .leading : .center, spacing: 2) {
                    Text(item.value)
                        .font(ScoreType.card(20))
                        .foregroundStyle(palette.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                    Text(item.caption)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(palette.inkSoft)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .frame(maxWidth: .infinity, alignment: typeSize.isAccessibilitySize ? .leading : .center)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(item.caption)
                .accessibilityValue(item.spoken ?? item.value)
                .accessibilityIdentifier(item.identifier ?? "stats.\(item.id)")
            }
        }
    }
}
