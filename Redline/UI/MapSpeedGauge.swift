import AVFAudio
import SwiftUI

struct MapSpeedGauge: View {
    let speedMPS: Double?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.cockpit) private var palette
    private var mph: Double? { MapHUDPolicy.speedMPH(speedMPS) }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Arc().stroke(palette.inkSoft.opacity(0.55), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                Needle(degrees: MapHUDPolicy.needleDegrees(mph: mph ?? 0))
                    .stroke(palette.signal, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                Circle().fill(palette.ink).frame(width: 5, height: 5).offset(y: 13)
            }
            .frame(width: 64, height: 34)
            .accessibilityHidden(true)
            .accessibilityIdentifier("navigation.speedArc")
            Text(mph.map { $0.formatted(.number.precision(.fractionLength(0))) } ?? TelemetryFormat.blank)
                .font(.system(.headline, design: .monospaced, weight: .semibold))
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

/// Read the current public audio route without activating or reconfiguring an audio session.
/// A configured name or persisted connect event alone never proves a present car connection.
@MainActor
enum MapVehicleConnection {
    static func isConnected(_ vehicle: VehicleAutomation) -> Bool {
        #if DEBUG && targetEnvironment(simulator)
        // A test-only connection state exercises layout; needle and digits still use actual supplied fixes.
        if ProcessInfo.processInfo.arguments.contains("-RedlineConnectedHUDTest") { return true }
        #endif
        let ports = AVAudioSession.sharedInstance().currentRoute.outputs
        if ports.contains(where: { $0.portType == .carAudio }) { return true }
        guard vehicle.enabled, vehicle.mode == .bluetoothAudio || vehicle.mode == .bluetoothAndFocus else { return false }
        return ports.contains {
            [.bluetoothA2DP, .bluetoothHFP, .bluetoothLE].contains($0.portType) &&
                $0.portName.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(vehicle.name) == .orderedSame
        }
    }
}
