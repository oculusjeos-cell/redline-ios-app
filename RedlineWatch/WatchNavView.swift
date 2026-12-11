import SwiftUI

/// The wrist view: the next turn as big as the screen allows, its distance, the road, and arrival.
/// One glance, no reading. Pause and End are one swipe down.
struct WatchNavView: View {
    @Environment(WatchModel.self) private var model
    @Environment(\.isLuminanceReduced) private var dimmed
    @Environment(\.scenePhase) private var phase

    var body: some View {
        Group {
            if model.state.isActive {
                TabView {
                    guidance
                    controls
                }
                .tabViewStyle(.verticalPage)
            } else {
                idle
            }
        }
        .onChange(of: phase) { _, phase in
            if phase == .active { model.refresh() }
        }
    }

    // MARK: Guidance

    private var guidance: some View {
        let state = model.state
        let symbol = model.turn?.symbol ?? state.symbol
        let instruction = model.turn?.instruction ?? state.instruction
        return VStack(spacing: 2) {
            HStack(alignment: .top) {
                ManeuverGlyph(symbol: symbol, size: 54, weight: .bold)
                    .foregroundStyle(dimmed ? Color.white.opacity(0.7) : Color.white)
                    .accessibilityLabel(ManeuverArt(symbol: symbol)?.spoken ?? instruction)
                Spacer(minLength: 0)
                VStack(alignment: .trailing, spacing: 4) {
                    if let limit = state.speedLimitMPH { WatchLimitSign(mph: limit) }
                    if let then = state.thenSymbol, state.phase == .guiding {
                        HStack(spacing: 2) {
                            Text("Then").font(.system(size: 11, weight: .semibold))
                            ManeuverGlyph(symbol: then, size: 12, weight: .bold)
                        }
                        .foregroundStyle(.secondary)
                    }
                }
            }
            Text(distanceText)
                .font(.system(size: 40, weight: .heavy, design: .rounded))
                .monospacedDigit()
                .minimumScaleFactor(0.6)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentTransition(.numericText())
                .animation(.snappy, value: distanceText)
            Text(instruction)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, alignment: .leading)
            Spacer(minLength: 0)
            footer
        }
        .padding(.horizontal, 4)
    }

    private var distanceText: String {
        switch model.state.phase {
        case .paused: return "Paused"
        case .rerouting: return "Rerouting"
        case .arrived: return "Arrived"
        default: return model.meters.map(WatchFormat.distance) ?? "--"
        }
    }

    private var footer: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if let arrival = model.state.arrival {
                Text(arrival, format: .dateTime.hour().minute())
                    .font(.system(size: 17, weight: .bold, design: .rounded))
                    .foregroundStyle(Color.green)
            }
            if let left = model.state.metersRemaining, model.state.phase != .arrived {
                Text(WatchFormat.distance(left))
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if model.phoneQuiet {
                Image(systemName: "iphone.slash")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.orange)
                    .accessibilityLabel("iPhone not updating")
            }
        }
        .monospacedDigit()
    }

    // MARK: Controls

    private var controls: some View {
        VStack(spacing: 10) {
            if model.state.phase == .paused {
                Button { model.send("resume") } label: {
                    Label("Resume", systemImage: "play.fill").frame(maxWidth: .infinity)
                }
                .tint(.green)
            } else if model.state.phase != .arrived {
                Button { model.send("pause") } label: {
                    Label("Pause", systemImage: "pause.fill").frame(maxWidth: .infinity)
                }
            }
            Button(role: .destructive) { model.send("end") } label: {
                Image(systemName: "stop.fill").font(.title2).frame(maxWidth: .infinity)
            }
            .tint(.red)
            .accessibilityLabel("End")
        }
        .font(.headline)
        .disabled(!model.isReachable)
        .padding(.horizontal, 4)
    }

    // MARK: Idle

    private var idle: some View {
        VStack(spacing: 8) {
            Image(systemName: "car.fill")
                .font(.system(size: 34, weight: .semibold))
                .foregroundStyle(Color.accentColor)
            Text("No route")
                .font(.system(size: 17, weight: .semibold, design: .rounded))
                .foregroundStyle(.secondary)
        }
    }
}

/// A US speed limit sign, small enough for the corner of the wrist view.
struct WatchLimitSign: View {
    let mph: Int

    var body: some View {
        VStack(spacing: -1) {
            Text("LIMIT").font(.system(size: 7, weight: .heavy))
            Text("\(mph)").font(.system(size: 17, weight: .heavy, design: .rounded)).monospacedDigit()
        }
        .foregroundStyle(.black)
        .frame(width: 32, height: 38)
        .background(.white, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 3.5, style: .continuous).strokeBorder(.black, lineWidth: 1.2).padding(2))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Speed limit \(mph)")
    }
}
