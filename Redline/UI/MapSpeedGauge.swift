import AVFAudio
import SwiftUI

struct MapSpeedGauge: View {
    let speedMPS: Double?
    /// The smaller readout shown while a route is driven: the same needle and digits in less room.
    var compact = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.cockpit) private var palette
    private var mph: Double? { MapHUDPolicy.speedMPH(speedMPS) }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Arc().stroke(palette.inkSoft.opacity(0.55), style: StrokeStyle(lineWidth: compact ? 1.5 : 2, lineCap: .round))
                Needle(degrees: MapHUDPolicy.needleDegrees(mph: mph ?? 0))
                    .stroke(palette.signal, style: StrokeStyle(lineWidth: compact ? 2 : 2.5, lineCap: .round))
                Circle().fill(palette.ink).frame(width: compact ? 4 : 5, height: compact ? 4 : 5).offset(y: compact ? 9 : 13)
            }
            .frame(width: compact ? 48 : 64, height: compact ? 26 : 34)
            .accessibilityHidden(true)
            .accessibilityIdentifier("navigation.speedArc")
            Text(mph.map { $0.formatted(.number.precision(.fractionLength(0))) } ?? TelemetryFormat.blank)
                .font(.system(compact ? .subheadline : .headline, design: .monospaced, weight: .semibold))
                .contentTransition(reduceMotion ? .identity : .numericText())
                .fixedSize(horizontal: true, vertical: true)
                .foregroundStyle(mph == nil ? palette.inkSoft : palette.ink)
            Text("mph").font(.caption2).foregroundStyle(palette.inkSoft)
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: mph)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Current speed")
        .accessibilityValue(mph.map { "\($0.formatted(.number.precision(.fractionLength(0)))) miles per hour" } ?? "Waiting for GPS")
        .accessibilityIdentifier("navigation.speed")
    }

    private struct Arc: Shape {
        func path(in rect: CGRect) -> Path {
            let center = CGPoint(x: rect.midX, y: rect.maxY - 4)
            let radius = rect.width / 2 - 7
            var path = Path()
            path.addArc(center: center, radius: radius, startAngle: .degrees(180), endAngle: .degrees(360), clockwise: false)
            for mark in 0...4 {
                let angle = CGFloat(180 + mark * 45) * .pi / 180
                path.move(to: CGPoint(x: center.x + cos(angle) * (radius - 4), y: center.y + sin(angle) * (radius - 4)))
                path.addLine(to: CGPoint(x: center.x + cos(angle) * radius, y: center.y + sin(angle) * radius))
            }
            return path
        }
    }
    private struct Needle: Shape {
        var degrees: Double
        var animatableData: Double { get { degrees } set { degrees = newValue } }
        func path(in rect: CGRect) -> Path {
            let center = CGPoint(x: rect.midX, y: rect.maxY - 4)
            // CGFloat, so cos and sin resolve to one overload on every Xcode.
            let angle = CGFloat(degrees) * .pi / 180
            let radius = rect.width / 2 - 12
            var path = Path()
            path.move(to: center)
            path.addLine(to: CGPoint(x: center.x + cos(angle) * radius, y: center.y + sin(angle) * radius))
            return path
        }
    }
}

/// Whether the phone is in a car right now. Reads the current public audio route without
/// activating or reconfiguring an audio session. A remembered car alone never proves a present connection.
@MainActor
enum MapVehicleConnection {
    static func isConnected(carName: String?) -> Bool {
        #if DEBUG && targetEnvironment(simulator)
        // A test-only connection state exercises layout; needle and digits still use actual supplied fixes.
        if ProcessInfo.processInfo.arguments.contains("-RedlineConnectedHUDTest") { return true }
        #endif
        if carName != nil { return true }
        return AVAudioSession.sharedInstance().currentRoute.outputs.contains { $0.portType == .carAudio }
    }
}
