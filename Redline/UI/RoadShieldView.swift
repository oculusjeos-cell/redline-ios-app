import SwiftUI

/// A route marker drawn like the sign on the road: the red and blue Interstate shield, the white US route
/// shield, a white state route box and the blue and yellow county pentagon. Drawn in code, so it is sharp at
/// any size and needs no artwork.
struct RoadShieldView: View {
    let shield: RoadShield
    /// The sign's height in points. Its width follows the number of digits.
    var height: CGFloat = 22

    private var width: CGFloat {
        let digits = shield.number.count
        switch shield.kind {
        case .interstate, .us: return height * (digits <= 2 ? 1.0 : 1.22)
        case .state: return height * (digits <= 2 ? 1.12 : 1.0 + 0.3 * CGFloat(digits - 1))
        case .county: return height * (digits <= 2 ? 1.0 : 1.2)
        }
    }

    var body: some View {
        ZStack {
            switch shield.kind {
            case .interstate:
                InterstateShape()
                    .fill(Self.interstateBlue)
                InterstateShape()
                    .fill(Self.interstateRed)
                    .mask(alignment: .top) { Rectangle().frame(height: height * 0.27) }
                InterstateShape()
                    .stroke(Color.white, lineWidth: max(1, height * 0.07))
                    .padding(height * 0.035)
                number(Color.white, top: height * 0.16)
            case .us:
                USShape().fill(Color.white)
                USShape().stroke(Color.black, lineWidth: max(1, height * 0.08)).padding(height * 0.09)
                number(Color.black, top: 0)
            case .state:
                RoundedRectangle(cornerRadius: height * 0.18, style: .continuous).fill(Color.white)
                RoundedRectangle(cornerRadius: height * 0.12, style: .continuous)
                    .stroke(Color.black, lineWidth: max(1, height * 0.07))
                    .padding(height * 0.08)
                number(Color.black, top: 0)
            case .county:
                CountyShape().fill(Self.countyBlue)
                CountyShape().stroke(Self.countyYellow, lineWidth: max(1, height * 0.07)).padding(height * 0.06)
                number(Self.countyYellow, top: height * 0.02)
            }
        }
        .frame(width: width, height: height)
        .shadow(color: .black.opacity(0.25), radius: 0.5, y: 0.5)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(shield.spoken)
    }

    private func number(_ color: Color, top: CGFloat) -> some View {
        Text(shield.number)
            .font(.system(size: height * (shield.number.count >= 3 ? 0.5 : 0.56), weight: .bold).width(.condensed))
            .monospacedDigit()
            .foregroundStyle(color)
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .padding(.horizontal, height * 0.12)
            .padding(.top, top)
    }

    static let interstateBlue = Color(red: 0.0, green: 0.25, blue: 0.62)
    static let interstateRed = Color(red: 0.75, green: 0.06, blue: 0.13)
    static let countyBlue = Color(red: 0.0, green: 0.31, blue: 0.62)
    static let countyYellow = Color(red: 1.0, green: 0.8, blue: 0.0)
}

/// The Interstate outline: a crown across the top, straight sides and a rounded point at the foot.
private struct InterstateShape: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        let w = r.width, h = r.height, x = r.minX, y = r.minY
        p.move(to: CGPoint(x: x + w * 0.06, y: y + h * 0.04))
        p.addQuadCurve(to: CGPoint(x: x + w * 0.5, y: y + h * 0.08), control: CGPoint(x: x + w * 0.28, y: y + h * 0.13))
        p.addQuadCurve(to: CGPoint(x: x + w * 0.94, y: y + h * 0.04), control: CGPoint(x: x + w * 0.72, y: y + h * 0.13))
        p.addCurve(to: CGPoint(x: x + w * 0.5, y: y + h), control1: CGPoint(x: x + w * 1.06, y: y + h * 0.55),
                   control2: CGPoint(x: x + w * 0.72, y: y + h * 0.86))
        p.addCurve(to: CGPoint(x: x + w * 0.06, y: y + h * 0.04), control1: CGPoint(x: x + w * 0.28, y: y + h * 0.86),
                   control2: CGPoint(x: x - w * 0.06, y: y + h * 0.55))
        p.closeSubpath()
        return p
    }
}

/// The US route outline: square shoulders with small notches and sides that curve into a point.
private struct USShape: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        let w = r.width, h = r.height, x = r.minX, y = r.minY
        p.move(to: CGPoint(x: x + w * 0.1, y: y))
        p.addLine(to: CGPoint(x: x + w * 0.9, y: y))
        p.addQuadCurve(to: CGPoint(x: x + w, y: y + h * 0.12), control: CGPoint(x: x + w * 0.9, y: y + h * 0.12))
        p.addCurve(to: CGPoint(x: x + w * 0.5, y: y + h), control1: CGPoint(x: x + w * 1.02, y: y + h * 0.6),
                   control2: CGPoint(x: x + w * 0.62, y: y + h * 0.8))
        p.addCurve(to: CGPoint(x: x, y: y + h * 0.12), control1: CGPoint(x: x + w * 0.38, y: y + h * 0.8),
                   control2: CGPoint(x: x - w * 0.02, y: y + h * 0.6))
        p.addQuadCurve(to: CGPoint(x: x + w * 0.1, y: y), control: CGPoint(x: x + w * 0.1, y: y + h * 0.12))
        p.closeSubpath()
        return p
    }
}

/// The county route pentagon: a wide top, then sides that close in to a narrower foot.
private struct CountyShape: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        let w = r.width, h = r.height, x = r.minX, y = r.minY
        p.move(to: CGPoint(x: x + w * 0.04, y: y + h * 0.1))
        p.addLine(to: CGPoint(x: x + w * 0.5, y: y))
        p.addLine(to: CGPoint(x: x + w * 0.96, y: y + h * 0.1))
        p.addLine(to: CGPoint(x: x + w * 0.96, y: y + h * 0.58))
        p.addLine(to: CGPoint(x: x + w * 0.78, y: y + h))
        p.addLine(to: CGPoint(x: x + w * 0.22, y: y + h))
        p.addLine(to: CGPoint(x: x + w * 0.04, y: y + h * 0.58))
        p.closeSubpath()
        return p
    }
}

/// The green exit tab from the top of a freeway sign: "Exit 56". A roundabout's "1st Exit" shows the same way.
struct ExitTag: View {
    let text: String
    var compact = false

    var body: some View {
        Text(text)
            .font((compact ? Font.caption : Font.footnote).weight(.bold))
            .monospacedDigit()
            .foregroundStyle(Color.white)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, compact ? 6 : 8)
            .padding(.vertical, compact ? 2 : 3)
            .background(Self.signGreen, in: RoundedRectangle(cornerRadius: compact ? 5 : 6, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: compact ? 5 : 6, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.85), lineWidth: 1)
            }
            .accessibilityLabel(text)
    }

    static let signGreen = Color(red: 0.0, green: 0.42, blue: 0.25)
}

/// The shields of a turn followed by its short words: [85] "to Niceville". With no shield it is just the words.
struct SignageLine: View {
    let signage: RoadSignage
    let instruction: String
    var font: Font = .headline
    var shieldHeight: CGFloat = 22
    var lineLimit: Int? = 2

    var body: some View {
        HStack(alignment: .center, spacing: 6) {
            ForEach(signage.shields) { shield in
                RoadShieldView(shield: shield, height: shieldHeight)
            }
            let words = signage.line(for: instruction)
            if !words.isEmpty {
                Text(words)
                    .font(font)
                    .lineLimit(lineLimit)
                    .minimumScaleFactor(0.75)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
            }
        }
    }
}
