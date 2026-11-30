import SwiftUI

// Drawn instruments for the cockpit. They take plain numbers and a palette,
// so any screen can reuse them without knowing where the data comes from.

/// Shared geometry for a 240 degree dial that opens at the bottom.
/// The gauge and anything laid over it resolve the same centre and radius.
struct DialGeometry {
    static let startDegrees = 150.0
    static let sweepDegrees = 240.0
    /// Room outside the track for the needle tip and the peak marker.
    static let margin: CGFloat = 18

    let center: CGPoint
    let radius: CGFloat

    init(size: CGSize) {
        let fitted = min(size.width / 2 - Self.margin, (size.height - Self.margin * 2) / 1.5)
        let radius = max(40, fitted)
        self.radius = radius
        center = CGPoint(x: size.width / 2, y: Self.margin + radius)
    }

    func radians(_ fraction: Double) -> Double {
        (Self.startDegrees + Self.sweepDegrees * fraction) * .pi / 180
    }

    func point(_ fraction: Double, radius: CGFloat) -> CGPoint {
        let angle = radians(fraction)
        return CGPoint(x: center.x + CGFloat(cos(angle)) * radius,
                       y: center.y + CGFloat(sin(angle)) * radius)
    }

    func arc(from start: Double, to end: Double, radius: CGFloat) -> Path {
        Path { path in
            path.addArc(center: center, radius: radius,
                        startAngle: .degrees(Self.startDegrees + Self.sweepDegrees * start),
                        endAngle: .degrees(Self.startDegrees + Self.sweepDegrees * end),
                        clockwise: false)
        }
    }
}

/// Arc gauge with a graduated scale, a redline zone, a needle and an optional peak marker.
/// The sweep is ink until it crosses the redline, then it turns red.
struct SpeedGauge: View, Animatable {
    /// Current reading as a share of full scale, 0 to 1.
    var fraction: Double
    /// Peak reading as a share of full scale. Draws a small marker outside the track.
    var peak: Double?
    /// Value at the end of the scale.
    let fullScale: Int
    /// Spacing of the numbered graduations.
    let majorStep: Int
    /// Share of full scale where the red zone begins.
    let redlineFrom: Double
    let palette: CockpitPalette

    var animatableData: Double {
        get { fraction }
        set { fraction = newValue }
    }

    var body: some View {
        Canvas { context, size in
            guard fullScale > 0, majorStep > 0 else { return }
            let dial = DialGeometry(size: size)
            let radius = dial.radius
            let band = max(8, radius * 0.085)
            let level = min(1, max(0, fraction))
            let redline = min(1, max(0, redlineFrom))
            let flat = StrokeStyle(lineWidth: band, lineCap: .butt)

            // Track, then the sweep on top of it.
            context.stroke(dial.arc(from: 0, to: 1, radius: radius), with: .color(palette.track), style: flat)
            let cruising = min(level, redline)
            if cruising > 0.001 {
                context.stroke(dial.arc(from: 0, to: cruising, radius: radius), with: .color(palette.ink), style: flat)
            }
            if level > redline {
                context.stroke(dial.arc(from: redline, to: level, radius: radius), with: .color(palette.signal), style: flat)
            }

            // Redline band between the track and the scale.
            let scaleEdge = radius - band / 2 - 7
            if redline < 1 {
                context.stroke(dial.arc(from: redline, to: 1, radius: scaleEdge + 3),
                               with: .color(palette.signal), lineWidth: 2)
            }

            // Graduations every 5, longer every 10, numbered every major step.
            let minorStep = 5
            for index in 0...(fullScale / minorStep) {
                let value = index * minorStep
                let position = Double(value) / Double(fullScale)
                let major = value % majorStep == 0
                let medium = value % 10 == 0
                let length: CGFloat = major ? 13 : (medium ? 8 : 5)
                let hot = position >= redline - 0.0001
                let passed = level > 0.001 && position <= level + 0.0001
                let color: Color = hot ? palette.signal
                    : (passed ? palette.ink : (major ? palette.inkSoft : palette.inkFaint))
                var tick = Path()
                tick.move(to: dial.point(position, radius: scaleEdge))
                tick.addLine(to: dial.point(position, radius: scaleEdge - length))
                context.stroke(tick, with: .color(color),
                               style: StrokeStyle(lineWidth: major ? 2 : 1.25, lineCap: .butt))
            }

            let numeralSize = max(10, radius * 0.082)
            let numeralRadius = scaleEdge - 13 - numeralSize
            for value in stride(from: 0, through: fullScale, by: majorStep) {
                let position = Double(value) / Double(fullScale)
                let hot = position >= redline - 0.0001
                context.draw(
                    Text(String(value))
                        .font(.system(size: numeralSize, weight: .semibold, design: .monospaced))
                        .foregroundStyle(hot ? palette.signal : palette.inkSoft),
                    at: dial.point(position, radius: numeralRadius))
            }

            // Peak marker: a small pointer resting outside the track.
            if let peak, peak > 0.001 {
                let mark = min(1, peak)
                let angle = dial.radians(mark)
                let across = CGPoint(x: -CGFloat(sin(angle)) * 4.5, y: CGFloat(cos(angle)) * 4.5)
                let tip = dial.point(mark, radius: radius + band / 2 + 2)
                let base = dial.point(mark, radius: radius + band / 2 + 10)
                var pointer = Path()
                pointer.move(to: tip)
                pointer.addLine(to: CGPoint(x: base.x + across.x, y: base.y + across.y))
                pointer.addLine(to: CGPoint(x: base.x - across.x, y: base.y - across.y))
                pointer.closeSubpath()
                context.fill(pointer, with: .color(palette.inkSoft))
            }

            // Needle, with a face coloured sleeve so it reads over the scale.
            var needle = Path()
            needle.move(to: dial.point(level, radius: radius + band / 2 + 4))
            needle.addLine(to: dial.point(level, radius: scaleEdge - 20))
            context.stroke(needle, with: .color(palette.face), style: StrokeStyle(lineWidth: 8, lineCap: .round))
            context.stroke(needle, with: .color(palette.signal), style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
        }
    }
}
