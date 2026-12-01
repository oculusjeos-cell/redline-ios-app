import SwiftUI

/// The glass under the turn banner and its turn list. It is dark over any map style, so the next turn
/// reads the same by day, at night and on satellite, and the map still shows through it. Real system
/// Liquid Glass on current OS versions; the older supported OS gets a dark material.
struct TurnGlass: ViewModifier {
    let cornerRadius: CGFloat

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        Group {
            if #available(iOS 26, *) {
                // The glass can come up nearly white over a bright map. This much black under the words holds
                // the white ones past 6 to 1 there and the quiet ones near 4.5, and the map still shows through.
                content
                    .background(Color.black.opacity(0.66), in: shape)
                    .clipShape(shape)
                    .glassEffect(.regular, in: shape)
            } else {
                content
                    .background(Color.black.opacity(0.45), in: shape)
                    .background(.ultraThinMaterial, in: shape)
                    .clipShape(shape)
                    .overlay { shape.strokeBorder(Color.white.opacity(0.16), lineWidth: 1).allowsHitTesting(false) }
                    .shadow(color: Color.black.opacity(0.28), radius: 12, x: 0, y: 5)
            }
        }
        // White text sits on this panel whatever the app's appearance, so its glass is the dark one.
        .environment(\.colorScheme, .dark)
    }
}

/// One step of the turn list.
struct TurnStep: Identifiable {
    /// The step's place in the route, so its identifier stays put as the steps before it are passed.
    let id: Int
    let symbol: String
    let instruction: String
    /// Metres from the car to the step.
    let meters: Double
    let current: Bool
}

/// The turns ahead, under the turn banner and on the same glass: the current step first and marked, each
/// with its distance, then the destination. Steps already driven are left out.
struct TurnList: View {
    let steps: [TurnStep]
    let destination: String?
    /// Arrival, time left and distance left as shown under the destination.
    let detail: String
    /// The same three in words, with their names.
    let spokenDetail: String
    let paused: Bool
    /// Tallest the scrolling steps may stand.
    let cap: CGFloat
    let close: () -> Void
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var measured: CGFloat = 0

    private var night: CockpitPalette { CockpitPalette(scheme: .dark, contrast: contrast) }

    var body: some View {
        // A first guess, so the panel opens at about its size before the rows are measured.
        let height = measured > 0 ? measured : CGFloat(steps.count) * 54 + 64
        return VStack(spacing: 0) {
            Rectangle().fill(Color.white.opacity(0.14)).frame(height: 1)
            ScrollView {
                rows.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { measured = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: min(cap, max(44, height)))
            grabber
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("navigation.turnList")
    }

    // A plain stack, not a lazy one: every step is in the list even before it scrolls into view.
    private var rows: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(steps) { step in
                TurnRow(step: step, night: night)
            }
            if steps.isEmpty {
                Text("No turns left")
                    .font(.subheadline)
                    .foregroundStyle(night.inkSoft)
                    .padding(.horizontal, 10)
                    .frame(minHeight: 44)
            }
            arrival
            if paused {
                Text("Guidance paused. Resume from the map when ready.")
                    .font(.footnote)
                    .foregroundStyle(night.inkSoft)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 6)
            }
        }
        .padding(.horizontal, 6)
        .padding(.top, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Where the route ends, and when.
    private var arrival: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: "mappin.and.ellipse")
                .font(.body.weight(.semibold))
                .foregroundStyle(night.inkSoft)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(destination ?? "Destination")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(night.ink)
                    .fixedSize(horizontal: false, vertical: true)
                Text(detail)
                    .font(Font.footnote.monospacedDigit())
                    .foregroundStyle(night.inkSoft)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .frame(minHeight: 44)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([destination ?? "Destination", spokenDetail].joined(separator: ", "))
        .accessibilityIdentifier("navigation.itinerarySummary")
    }

    /// The handle at the foot of the list: a tap or a swipe up closes it.
    private var grabber: some View {
        Capsule()
            .fill(Color.white.opacity(0.4))
            .frame(width: 36, height: 5)
            .frame(maxWidth: .infinity, minHeight: 28)
            .contentShape(Rectangle())
            .onTapGesture(perform: close)
            .gesture(DragGesture(minimumDistance: 12).onEnded { value in
                if value.translation.height < -14 { close() }
            })
            // The banner is the key that opens and closes the list for VoiceOver.
            .accessibilityHidden(true)
    }
}

private struct TurnRow: View {
    let step: TurnStep
    let night: CockpitPalette
    @Environment(\.dynamicTypeSize) private var typeSize
    /// The arrow grows with the words beside it.
    @ScaledMetric(relativeTo: .body) private var glyph: CGFloat = 17

    var body: some View {
        let distance = NavigationFormat.distance(step.meters)
        return HStack(alignment: .center, spacing: 12) {
            ManeuverGlyph(symbol: step.symbol, size: glyph)
                .foregroundStyle(step.current ? night.ink : night.inkSoft)
                .frame(minWidth: 28)
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 2) {
                    words
                    figure(distance)
                }
                Spacer(minLength: 0)
            } else {
                words.frame(maxWidth: .infinity, alignment: .leading)
                figure(distance)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .frame(minHeight: 44)
        .background(step.current ? Color.white.opacity(0.13) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(step.current ? "Current turn" : "Upcoming"), \(step.instruction), \(distance)")
        .accessibilityIdentifier("navigation.routeStep.\(step.id)")
    }

    private var words: some View {
        Text(step.instruction)
            .font(.subheadline.weight(step.current ? .semibold : .regular))
            .foregroundStyle(night.ink)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func figure(_ distance: String) -> some View {
        Text(distance)
            .font(Font.subheadline.monospacedDigit())
            // The current step's row is lighter than the glass, so its distance takes the full ink.
            .foregroundStyle(step.current ? night.ink : night.inkSoft)
            .lineLimit(1)
            .fixedSize()
    }
}
