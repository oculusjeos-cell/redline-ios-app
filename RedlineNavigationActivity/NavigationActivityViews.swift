import ActivityKit
import SwiftUI
import WidgetKit

// Guidance outside the app: the Dynamic Island and the Lock Screen while Redline is in the background.
// The next turn sits on the left, its arrow and then the distance to it, and the arrival time on the right.
// Miles left and time left are trip details: they show on the expanded island and on the Lock Screen.
// This target sees only `NavigationActivityAttributes` and the turn arrows of `ManeuverGlyph`; it formats its own
// figures and carries its own colours.
//
// iOS hosts Live Activity views in a WidgetKit extension, so this is one. It declares the navigation
// activity and nothing else: no Home Screen or Lock Screen widget, so nothing is added to the widget gallery.
// Keep it that way: never add a StaticConfiguration or AppIntentConfiguration here.

@main
struct NavigationActivityBundle: WidgetBundle {
    var body: some Widget {
        NavigationLiveActivity()
    }
}

struct NavigationLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: NavigationActivityAttributes.self) { context in
            RouteActivityContent(figures: RouteFigures(context.state),
                                 destination: context.attributes.destination,
                                 stale: context.isStale)
                .activityBackgroundTint(RouteInk.plate)
                .activitySystemActionForegroundColor(Color.white)
        } dynamicIsland: { context in
            let figures = RouteFigures(context.state)
            let stale = context.isStale
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    ExpandedManeuver(figures: figures)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    ExpandedArrival(figures: figures, stale: stale)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    ExpandedSummary(figures: figures, destination: context.attributes.destination, stale: stale)
                }
            } compactLeading: {
                CompactManeuver(figures: figures, stale: stale)
            } compactTrailing: {
                CompactArrival(figures: figures, stale: stale)
            } minimal: {
                MinimalManeuver(figures: figures, stale: stale)
            }
            .keylineTint(RouteInk.signal)
        }
        // The Smart Stack on Apple Watch shows the route too, even without the watch app open.
        .supplementalActivityFamilies([.small])
    }
}

/// The Lock Screen route on iPhone, or the small one for the Apple Watch Smart Stack.
private struct RouteActivityContent: View {
    let figures: RouteFigures
    let destination: String
    let stale: Bool
    @Environment(\.activityFamily) private var family

    var body: some View {
        if family == .small {
            HStack(spacing: 8) {
                ManeuverGlyph(symbol: figures.symbol, size: 30, weight: .bold)
                    .foregroundStyle(Color.white)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 0) {
                    Text(figures.step?.text ?? figures.instruction)
                        .font(.system(size: 22, weight: .heavy, design: .rounded))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                    Text(figures.arrived ? destination : figures.arrival)
                        .font(.system(size: 14, weight: .semibold, design: .rounded))
                        .foregroundStyle(RouteInk.signal)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .foregroundStyle(Color.white)
            .opacity(stale ? 0.6 : 1)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(figures.turnSpoken)
        } else {
            LockScreenRoute(figures: figures, destination: destination, stale: stale)
        }
    }
}

// MARK: Figures

/// Everything the presentations print, worked out once from one update.
private struct RouteFigures {
    let arrived: Bool
    /// Miles or feet left on the route.
    let left: RouteFormat.Distance
    /// Distance to the next turn, when the route knows it.
    let step: RouteFormat.Distance?
    let instruction: String
    let symbol: String
    /// Arrival as a bare clock, "8:42", for the compact island.
    let clock: String
    /// Arrival as the device writes a time, "8:42 PM".
    let arrival: String
    /// Time left, "14 min".
    let remaining: String
    /// The next turn read aloud: the instruction, then how far away it is when the route knows.
    var turnSpoken: String { step.map { "\(instruction), in \($0.spoken)" } ?? instruction }

    init(_ state: NavigationActivityAttributes.ContentState) {
        // The last update of a route carries no distance: that is the arrival.
        let done = !(state.metersRemaining > 0)
        arrived = done
        left = RouteFormat.distance(state.metersRemaining)
        step = done ? nil : state.maneuverMeters.map { RouteFormat.distance($0) }
        let words = state.instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        instruction = done ? "Arrived" : (words.isEmpty ? "Continue on the route" : words)
        symbol = done ? "flag.checkered" : (state.symbol.isEmpty ? "arrow.up" : state.symbol)
        clock = RouteFormat.clock(state.arrival)
        arrival = state.arrival.formatted(date: .omitted, time: .shortened)
        remaining = RouteFormat.remaining(until: state.arrival)
    }
}

private enum RouteFormat {
    struct Distance {
        let value: String
        let unit: String
        let spoken: String
        var text: String { "\(value) \(unit)" }
    }

    /// Feet for the last stretch, then miles: one decimal below 100 miles, whole miles from there.
    static func distance(_ meters: Double) -> Distance {
        let length = meters.isFinite ? max(0, meters) : 0
        if length < 245 {
            let feet = (length / 0.3048).formatted(.number.precision(.fractionLength(0)).grouping(.never))
            return Distance(value: feet, unit: "ft", spoken: "\(feet) feet")
        }
        let miles = length / 1_609.344
        let value = miles.formatted(.number.precision(.fractionLength(miles < 100 ? 1 : 0)).grouping(.never))
        return Distance(value: value, unit: "mi", spoken: "\(value) miles")
    }

    /// Hour and minute without AM or PM, so the time fits beside the camera.
    static func clock(_ date: Date) -> String {
        date.formatted(Date.FormatStyle().hour(.defaultDigits(amPM: .omitted)).minute())
    }

    static func remaining(until arrival: Date, from now: Date = Date()) -> String {
        let seconds = min(max(0, arrival.timeIntervalSince(now)), 360_000)
        let minutes = max(1, Int((seconds / 60).rounded(.up)))
        if minutes < 60 { return "\(minutes) min" }
        return minutes % 60 == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(minutes % 60) min"
    }
}

/// The island is always black, so these do not follow the system appearance.
private enum RouteInk {
    static let signal = Color(red: 1.0, green: 0.33, blue: 0.29)
    static let signalFill = Color(red: 0.85, green: 0.15, blue: 0.13)
    static let soft = Color.white.opacity(0.64)
    static let plate = Color(red: 0.07, green: 0.07, blue: 0.08)
    /// Figures from an update that is past its date are shown, but quieter.
    static func strength(stale: Bool) -> Double { stale ? 0.5 : 1 }
}

// MARK: Compact and minimal

/// The next turn beside the camera: its arrow, then how far away it is. "Turn right in 1.3 mi" reads as
/// the right arrow followed by "1.3 mi". With no distance (paused, rerouting, arrived) the glyph stands alone.
private struct CompactManeuver: View {
    let figures: RouteFigures
    let stale: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 3) {
            ManeuverGlyph(symbol: figures.symbol, size: 14)
                .foregroundStyle(RouteInk.signal)
            if let step = figures.step {
                HStack(alignment: .firstTextBaseline, spacing: 2) {
                    Text(step.value)
                        .font(.system(size: 15, weight: .semibold))
                        .monospacedDigit()
                    Text(step.unit)
                        .font(.system(size: 11, weight: .semibold))
                }
                .foregroundStyle(Color.white)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .opacity(RouteInk.strength(stale: stale))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(figures.turnSpoken)
    }
}

private struct CompactArrival: View {
    let figures: RouteFigures
    let stale: Bool

    var body: some View {
        if figures.arrived {
            Text("Arrived")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.white)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        } else {
            Text(figures.clock)
                .font(.system(size: 15, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(Color.white)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .opacity(RouteInk.strength(stale: stale))
                .accessibilityLabel("Arriving at \(figures.arrival)")
        }
    }
}

/// One figure when the island is shared with another app: the next turn's arrow, with its distance under it.
private struct MinimalManeuver: View {
    let figures: RouteFigures
    let stale: Bool

    var body: some View {
        VStack(spacing: 0) {
            ManeuverGlyph(symbol: figures.symbol, size: figures.step == nil ? 13 : 11)
                .foregroundStyle(RouteInk.signal)
            if let step = figures.step {
                HStack(alignment: .firstTextBaseline, spacing: 1) {
                    Text(step.value)
                        .font(.system(size: 10, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(Color.white)
                    Text(step.unit)
                        .font(.system(size: 7, weight: .semibold))
                        .foregroundStyle(RouteInk.soft)
                }
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .opacity(RouteInk.strength(stale: stale))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(figures.turnSpoken)
    }
}

// MARK: Expanded

/// The next turn: its arrow and how far away it is.
private struct ExpandedManeuver: View {
    let figures: RouteFigures

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            ManeuverGlyph(symbol: figures.symbol, size: 26)
                .foregroundStyle(RouteInk.signal)
                .accessibilityHidden(true)
            if let step = figures.step {
                Text(step.text)
                    .font(.system(size: 17, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(Color.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .accessibilityLabel("In \(step.spoken)")
            }
        }
        .padding(.leading, 4)
    }
}

private struct ExpandedArrival: View {
    let figures: RouteFigures
    let stale: Bool

    var body: some View {
        if !figures.arrived {
            VStack(alignment: .trailing, spacing: 0) {
                Text(figures.arrival)
                    .font(.system(size: 17, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(Color.white)
                Text("arrival")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(RouteInk.soft)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .opacity(RouteInk.strength(stale: stale))
            .padding(.trailing, 4)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Arriving at \(figures.arrival)")
        }
    }
}

/// The instruction in words, then miles left on the left and time left on the right.
private struct ExpandedSummary: View {
    let figures: RouteFigures
    let destination: String
    let stale: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(figures.instruction)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Color.white)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            if figures.arrived {
                Text(destination)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(RouteInk.soft)
                    .lineLimit(1)
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("\(figures.left.text) left")
                        .foregroundStyle(RouteInk.signal)
                        .accessibilityLabel("\(figures.left.spoken) left")
                    Spacer(minLength: 8)
                    Text(figures.remaining)
                        .foregroundStyle(RouteInk.soft)
                        .accessibilityLabel("\(figures.remaining) left")
                }
                .font(.system(size: 14, weight: .semibold))
                .monospacedDigit()
                .lineLimit(1)
                .opacity(RouteInk.strength(stale: stale))
            }
        }
        .padding(.horizontal, 4)
        .padding(.bottom, 2)
    }
}

// MARK: Lock Screen

/// The same route as a banner: turn on top, then miles left, time left and arrival from left to right.
private struct LockScreenRoute: View {
    let figures: RouteFigures
    let destination: String
    let stale: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 12) {
                ManeuverGlyph(symbol: figures.symbol, size: 22, weight: .bold)
                    .foregroundStyle(Color.white)
                    .frame(width: 44, height: 44)
                    .background(RouteInk.signalFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    if let step = figures.step {
                        Text(step.text)
                            .font(.title3.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(Color.white)
                            .lineLimit(1)
                            .accessibilityLabel("In \(step.spoken)")
                    }
                    Text(figures.instruction)
                        .font(figures.step == nil ? Font.headline : Font.subheadline.weight(.medium))
                        .foregroundStyle(figures.step == nil ? Color.white : RouteInk.soft)
                        .lineLimit(2)
                    if figures.arrived {
                        Text(destination)
                            .font(.subheadline)
                            .foregroundStyle(RouteInk.soft)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            if !figures.arrived {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    figure(figures.left.text, caption: "left", spoken: "\(figures.left.spoken) left", alignment: .leading)
                    Spacer(minLength: 0)
                    figure(figures.remaining, caption: "remaining", spoken: "\(figures.remaining) left", alignment: .center)
                    Spacer(minLength: 0)
                    figure(figures.arrival, caption: "arrival", spoken: "Arriving at \(figures.arrival)", alignment: .trailing)
                }
                .opacity(RouteInk.strength(stale: stale))
            }
        }
        .padding(16)
        // The banner has a fixed height, so very large type would be cut off rather than wrap.
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
    }

    private func figure(_ value: String, caption: String, spoken: String, alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 1) {
            Text(value)
                .font(.headline)
                .monospacedDigit()
                .foregroundStyle(Color.white)
            Text(caption)
                .font(.caption)
                .foregroundStyle(RouteInk.soft)
        }
        .lineLimit(1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
    }
}
