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
                // Real Liquid Glass with a dark tint, so the map refracts through it like the system banners.
                // The tint keeps white words readable over a bright map without turning the glass solid.
                content
                    .clipShape(shape)
                    .glassEffect(.regular.tint(Color.black.opacity(0.42)), in: shape)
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
        let height = measured > 0 ? measured : CGFloat(steps.count) * 78 + 64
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
        VStack(alignment: .leading, spacing: 6) {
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
            .gesture(SheetPan(listScrolls: false, changed: { _ in }, ended: { travel, speed in
                if travel + SheetPhysics.projection(of: speed) <= -50 { close() }
            }))
            // The banner is the key that opens and closes the list for VoiceOver.
            .accessibilityHidden(true)
    }
}

private struct TurnRow: View {
    let step: TurnStep
    let night: CockpitPalette
    @Environment(\.dynamicTypeSize) private var typeSize
    /// The arrow grows with the words beside it.
    @ScaledMetric(relativeTo: .title3) private var glyph: CGFloat = 24
    @ScaledMetric(relativeTo: .body) private var shield: CGFloat = 21

    var body: some View {
        let distance = NavigationFormat.distance(step.meters)
        let signage = RoadSignage.read(step.instruction)
        // Each turn on its own card, as a road sign reads: the arrow, how far, then the shield and where it goes.
        return HStack(alignment: .center, spacing: 14) {
            ManeuverGlyph(symbol: step.symbol, size: glyph, weight: .bold)
                .foregroundStyle(night.ink)
                .frame(minWidth: 34)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(distance)
                        .font(Font.title3.weight(.bold).monospacedDigit())
                        .foregroundStyle(night.ink)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if let exit = signage.exit {
                        ExitTag(text: exit, compact: true)
                    }
                }
                SignageLine(signage: signage, instruction: step.instruction,
                            font: .body.weight(step.current ? .semibold : .medium),
                            shieldHeight: shield, lineLimit: typeSize.isAccessibilitySize ? nil : 2)
                    .foregroundStyle(step.current ? night.ink : night.ink.opacity(0.86))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
        .frame(minHeight: 56)
        .background(Color.white.opacity(step.current ? 0.15 : 0.07),
                    in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(step.current ? "Current turn" : "Upcoming"), \(step.instruction), \(distance)")
        .accessibilityIdentifier("navigation.routeStep.\(step.id)")
    }
}
