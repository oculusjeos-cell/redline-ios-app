import SwiftUI

/// The lanes before the turn, left to right: the ones that take it bright, the rest faint.
struct LaneRow: View {
    let lanes: [NavigationLane]
    let night: CockpitPalette

    var body: some View {
        HStack(spacing: 3) {
            ForEach(lanes) { lane in
                Image(systemName: lane.symbol)
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(lane.recommended ? night.ink : night.ink.opacity(0.32))
                    .frame(width: 28, height: 30)
                    .background(lane.recommended ? night.ink.opacity(0.16) : Color.clear,
                                in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
        }
        .padding(.top, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Lanes")
        .accessibilityValue(LaneGuidance.spoken(lanes))
        .accessibilityIdentifier("navigation.lanes")
    }
}
