import SwiftUI

// Cockpit design system: palette, type, surfaces, readouts and controls.
// White-faced instruments by day, black-faced at night. Red is reserved for
// the needle, the redline zone, recording state and the primary action.

// MARK: Palette

struct CockpitPalette: Equatable {
    /// Page colour behind every surface.
    let backdrop: Color
    /// Top of the primary instrument face.
    let face: Color
    /// Bottom of the primary instrument face.
    let faceEdge: Color
    /// Secondary panels.
    let surface: Color
    /// Recessed tiles that sit inside a face or panel.
    let well: Color
    /// Outlines and separators.
    let hairline: Color
    /// Telemetry values.
    let ink: Color
    /// Labels, units and supporting text.
    let inkSoft: Color
    /// Inactive scale marks.
    let inkFaint: Color
    /// Unfilled gauge track.
    let track: Color
    /// The red line: needle, redline zone, recording state.
    let signal: Color
    /// Filled primary action. White text stays above 4.5:1 on it.
    let signalFill: Color
    /// Text and icons on `signalFill`.
    let onSignal: Color
    /// Lift under raised surfaces. Clear at night.
    let shadow: Color

    init(scheme: ColorScheme, contrast: ColorSchemeContrast) {
        let strong = contrast == .increased
        signalFill = Color(red: 0.85, green: 0.15, blue: 0.13)
        onSignal = .white
        if scheme == .dark {
            backdrop = Color(red: 0.035, green: 0.037, blue: 0.043)
            face = Color(red: 0.106, green: 0.110, blue: 0.124)
            faceEdge = Color(red: 0.063, green: 0.066, blue: 0.076)
            surface = Color(red: 0.082, green: 0.086, blue: 0.097)
            well = Color(red: 0.145, green: 0.150, blue: 0.167)
            hairline = Color.white.opacity(strong ? 0.26 : 0.10)
            ink = Color(red: 0.96, green: 0.96, blue: 0.95)
            inkSoft = Color.white.opacity(strong ? 0.84 : 0.66)
            inkFaint = Color.white.opacity(strong ? 0.45 : 0.26)
            track = Color.white.opacity(strong ? 0.20 : 0.11)
            signal = Color(red: 1.0, green: 0.33, blue: 0.29)
            shadow = .clear
        } else {
            backdrop = Color(red: 0.925, green: 0.929, blue: 0.937)
            face = Color(red: 0.996, green: 0.996, blue: 0.992)
            faceEdge = Color(red: 0.961, green: 0.961, blue: 0.957)
            surface = Color(red: 0.988, green: 0.988, blue: 0.984)
            well = Color(red: 0.937, green: 0.940, blue: 0.948)
            hairline = Color.black.opacity(strong ? 0.30 : 0.09)
            ink = Color(red: 0.07, green: 0.075, blue: 0.09)
            inkSoft = Color.black.opacity(strong ? 0.80 : 0.62)
            inkFaint = Color.black.opacity(strong ? 0.42 : 0.24)
            track = Color.black.opacity(strong ? 0.18 : 0.09)
            signal = Color(red: 0.80, green: 0.10, blue: 0.09)
            shadow = Color.black.opacity(0.08)
        }
    }
}

extension EnvironmentValues {
    /// The cockpit palette for the current appearance and contrast setting.
    var cockpit: CockpitPalette {
        CockpitPalette(scheme: colorScheme, contrast: colorSchemeContrast)
    }
}

// MARK: Type

/// One face: SF Pro, with fixed-width digits for anything measured so figures hold still as they
/// change. Readouts mix figures with words and units ("4 min 57 s", "Nov 30 at 6:27 AM"), and a
/// monospaced face set those with wide gaps. SF Mono stays on the dial numerals and the speed digits.
enum CockpitType {
    static let label = Font.footnote.weight(.medium)
    static let heading = Font.headline
    static let status = Font.subheadline.weight(.semibold)

    static func value(_ style: Font.TextStyle) -> Font {
        Font.system(style, weight: .semibold).monospacedDigit()
    }

    static func unit(_ style: Font.TextStyle = .caption2) -> Font {
        Font.system(style, weight: .semibold).monospacedDigit()
    }
}

extension TelemetryFormat {
    /// Shown in place of a value that has no current reading.
    static let blank = "··"

    /// A time span for a readout, with its units: 42 s, 4 min 57 s, 1 h 4 min. A bare 04:57 does not
    /// say whether it is hours or minutes. The replay clock keeps its running MM:SS.
    static func span(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds < Double(Int.max) else { return blank }
        let time = Int(max(0, seconds))
        let hours = time / 3_600
        let minutes = time / 60 % 60
        if hours > 0 { return "\(hours) h \(minutes) min" }
        if minutes > 0 { return "\(minutes) min \(String(format: "%02d", time % 60)) s" }
        return "\(time) s"
    }

    /// The same span in words, for VoiceOver.
    static func spokenSpan(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds < Double(Int.max) else { return "Unavailable" }
        let time = Int(max(0, seconds))
        let hours = time / 3_600
        let minutes = time / 60 % 60
        if hours > 0 { return "\(hours) hours \(minutes) minutes" }
        if minutes > 0 { return "\(minutes) minutes \(time % 60) seconds" }
        return "\(time) seconds"
    }

    /// Three digit bearing, such as 045.
    static func bearing(_ degrees: Double) -> String {
        guard degrees.isFinite else { return blank }
        let whole = Int(degrees.rounded())
        return String(format: "%03d", ((whole % 360) + 360) % 360)
    }

    /// Eight point compass name for a bearing.
    static func compass(_ degrees: Double) -> String {
        guard degrees.isFinite else { return "" }
        let points = ["N", "NE", "E", "SE", "S", "SW", "W", "NW"]
        let index = Int((degrees / 45).rounded())
        return points[((index % 8) + 8) % 8]
    }

    /// Signed longitudinal acceleration in g. Positive speeds up, negative brakes.
    static func gForce(_ metersPerSecondSquared: Double) -> String {
        guard metersPerSecondSquared.isFinite else { return blank }
        let g = metersPerSecondSquared / 9.806_65
        let magnitude = abs(g).formatted(.number.precision(.fractionLength(2)))
        if g >= 0.005 { return "+" + magnitude }
        if g <= -0.005 { return "-" + magnitude }
        return magnitude
    }
}

// MARK: Surfaces

/// Scrolling page on the cockpit backdrop.
struct CockpitPage<Content: View>: View {
    private let content: Content
    @Environment(\.cockpit) private var palette

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                content
            }
            .frame(maxWidth: 680)
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity)
        }
        .background(palette.backdrop)
    }
}

/// A raised instrument surface. `.face` carries the primary instrument,
/// `.panel` carries supporting readouts.
struct InstrumentSurface<Content: View>: View {
    enum Kind { case face, panel }

    private let kind: Kind
    private let padding: CGFloat
    private let content: Content
    @Environment(\.cockpit) private var palette

    init(_ kind: Kind = .panel, padding: CGFloat = 18, @ViewBuilder content: () -> Content) {
        self.kind = kind
        self.padding = padding
        self.content = content()
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: kind == .face ? 30 : 22, style: .continuous)
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(padding)
            .background {
                shape
                    .fill(LinearGradient(colors: fill, startPoint: .top, endPoint: .bottom))
                    .shadow(color: palette.shadow, radius: kind == .face ? 18 : 10, x: 0, y: kind == .face ? 10 : 5)
            }
            .overlay {
                shape
                    .strokeBorder(palette.hairline, lineWidth: 1)
                    .allowsHitTesting(false)
            }
    }

    private var fill: [Color] {
        switch kind {
        case .face: [palette.face, palette.faceEdge]
        case .panel: [palette.surface, palette.surface]
        }
    }
}

/// Opaque floating surface for controls that sit on top of a map or image.
/// Opaque on purpose: it stays legible over satellite imagery.
struct FloatingSurface: ViewModifier {
    var cornerRadius: CGFloat = 18
    @Environment(\.cockpit) private var palette

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background(palette.face, in: shape)
            .overlay {
                shape
                    .strokeBorder(palette.hairline, lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .shadow(color: Color.black.opacity(0.18), radius: 10, x: 0, y: 4)
    }
}

extension View {
    func floatingSurface(cornerRadius: CGFloat = 18) -> some View {
        modifier(FloatingSurface(cornerRadius: cornerRadius))
    }
}

/// A recessed tile for one compact readout.
struct InstrumentWell<Content: View>: View {
    private let content: Content
    @Environment(\.cockpit) private var palette

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(palette.well, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

/// Hairline separator inside a surface.
struct InstrumentRule: View {
    @Environment(\.cockpit) private var palette

    var body: some View {
        Rectangle()
            .fill(palette.hairline)
            .frame(height: 1)
            .accessibilityHidden(true)
    }
}

/// Section title with an optional trailing detail.
struct InstrumentHeader: View {
    private let title: String
    private let detail: String?
    @Environment(\.cockpit) private var palette
    @Environment(\.dynamicTypeSize) private var typeSize

    init(title: String, detail: String? = nil) {
        self.title = title
        self.detail = detail
    }

    var body: some View {
        // Side by side at ordinary sizes, stacked when the type is very large.
        let stacked = typeSize.isAccessibilitySize
        let layout = stacked
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
        layout {
            Text(title)
                .font(CockpitType.heading)
                .foregroundStyle(palette.ink)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            if !stacked { Spacer(minLength: 8) }
            if let detail {
                Text(detail)
                    .font(CockpitType.label)
                    .monospacedDigit()
                    .foregroundStyle(palette.inkSoft)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: Readouts

/// A labelled telemetry value. Words in SF Pro, the measurement in SF Mono.
struct InstrumentReadout: View {
    enum Scale { case primary, standard, compact }

    private let title: String
    private let value: String
    private let unit: String?
    private let scale: Scale
    private let spoken: String?
    @Environment(\.cockpit) private var palette
    @Environment(\.dynamicTypeSize) private var typeSize

    /// - Parameter spoken: VoiceOver value when the printed value is a placeholder or shorthand.
    init(title: String, value: String, unit: String? = nil, scale: Scale = .standard, spoken: String? = nil) {
        self.title = title
        self.value = value
        self.unit = unit
        self.scale = scale
        self.spoken = spoken
    }

    var body: some View {
        // Very large type: the title may wrap and the unit drops under the value.
        let roomy = typeSize.isAccessibilitySize
        let reading = roomy
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 4))
        VStack(alignment: .leading, spacing: scale == .compact ? 3 : 5) {
            Text(title)
                .font(scale == .compact ? Font.caption.weight(.medium) : CockpitType.label)
                .foregroundStyle(palette.inkSoft)
                .lineLimit(roomy ? 3 : 1)
                .minimumScaleFactor(roomy ? 1 : 0.8)
                .fixedSize(horizontal: false, vertical: true)
            reading {
                Text(value)
                    .font(valueFont)
                    .foregroundStyle(palette.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                if let unit, !unit.isEmpty {
                    Text(unit)
                        .font(CockpitType.unit(scale == .primary ? .caption : .caption2))
                        .foregroundStyle(palette.inkSoft)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(spoken ?? [value, unit ?? ""].filter { !$0.isEmpty }.joined(separator: " "))
    }

    private var valueFont: Font {
        switch scale {
        case .primary: CockpitType.value(.title)
        case .standard: CockpitType.value(.title3)
        case .compact: CockpitType.value(.headline)
        }
    }
}

/// Small capsule for a mode or source name.
struct InstrumentTag: View {
    private let text: String
    @Environment(\.cockpit) private var palette

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .foregroundStyle(palette.inkSoft)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(palette.well, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
    }
}

/// State lamp. Lit red while active, a quiet ring otherwise.
struct StatusBeacon: View {
    private let active: Bool
    @Environment(\.cockpit) private var palette

    init(active: Bool) {
        self.active = active
    }

    var body: some View {
        ZStack {
            Circle()
                .fill(active ? palette.signal.opacity(0.24) : Color.clear)
            Circle()
                .strokeBorder(active ? Color.clear : palette.inkFaint, lineWidth: 1.5)
                .padding(2)
            Circle()
                .fill(active ? palette.signal : Color.clear)
                .padding(3.5)
        }
        .frame(width: 15, height: 15)
        .accessibilityHidden(true)
    }
}

// MARK: Controls

/// Label for a key on a control deck: symbol over a short caption.
/// Works as the label of a `Button` or a `Menu`.
struct DeckKey: View {
    enum Tone { case plain, signal }

    private let title: String
    private let symbol: String
    private let tone: Tone
    @Environment(\.cockpit) private var palette

    init(_ title: String, symbol: String, tone: Tone = .plain) {
        self.title = title
        self.symbol = symbol
        self.tone = tone
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        VStack(spacing: 4) {
            Image(systemName: symbol)
                .font(.body.weight(.semibold))
            Text(title)
                .font(.caption.weight(.semibold))
                .lineLimit(2)
                .minimumScaleFactor(0.7)
        }
        .foregroundStyle(tone == .signal ? palette.signal : palette.ink)
        .multilineTextAlignment(.center)
        .padding(.horizontal, 4)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, minHeight: 54)
        .background(palette.well, in: shape)
        .overlay {
            shape
                .strokeBorder(tone == .signal ? palette.signal.opacity(0.6) : Color.clear, lineWidth: 1.5)
                .allowsHitTesting(false)
        }
        .contentShape(Rectangle())
    }
}

/// Selector for a few exclusive modes. The chosen mode is an inked key in a recessed track.
/// Each option is a button named by its title and carries the selected trait.
struct CockpitSegments<Option: Hashable>: View {
    private let title: String
    private let options: [Option]
    private let name: (Option) -> String
    @Binding private var selection: Option
    @Environment(\.cockpit) private var palette

    init(_ title: String, selection: Binding<Option>, options: [Option], name: @escaping (Option) -> String) {
        self.title = title
        self._selection = selection
        self.options = options
        self.name = name
    }

    var body: some View {
        HStack(spacing: 3) {
            ForEach(options, id: \.self) { option in
                segment(option)
            }
        }
        .padding(3)
        .background(palette.well, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .strokeBorder(palette.hairline, lineWidth: 1)
                .allowsHitTesting(false)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }

    private func segment(_ option: Option) -> some View {
        let chosen = option == selection
        return Button { selection = option } label: {
            Text(name(option))
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .foregroundStyle(chosen ? palette.backdrop : palette.inkSoft)
                .padding(.horizontal, 4)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(chosen ? palette.ink : Color.clear,
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

/// Numbered step in a setup sequence: the number in SF Mono, then a short title and its detail.
struct InstrumentStep: View {
    private let number: Int
    private let title: String
    private let detail: String
    @Environment(\.cockpit) private var palette

    init(_ number: Int, title: String, detail: String) {
        self.number = number
        self.title = title
        self.detail = detail
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Text(number.formatted())
                .font(CockpitType.value(.subheadline))
                .foregroundStyle(palette.ink)
                .frame(minWidth: 30, minHeight: 30)
                .background(palette.well, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(palette.inkSoft)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 3)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Step \(number), \(title)")
        .accessibilityValue(detail)
    }
}

/// Full width cockpit control.
/// `.engage` is the filled primary action, `.halt` ends something in progress,
/// `.quiet` is a secondary action.
struct CockpitButtonStyle: ButtonStyle {
    enum Role { case engage, halt, quiet }

    var role: Role = .engage

    func makeBody(configuration: Configuration) -> some View {
        CockpitButtonBody(role: role, configuration: configuration)
    }
}

private struct CockpitButtonBody: View {
    let role: CockpitButtonStyle.Role
    let configuration: ButtonStyleConfiguration
    @Environment(\.cockpit) private var palette
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: role == .quiet ? 15 : 18, style: .continuous)
        configuration.label
            .font(role == .quiet ? Font.subheadline.weight(.semibold) : Font.headline)
            .foregroundStyle(foreground)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: role == .quiet ? 48 : 56)
            .padding(.horizontal, 18)
            .background { shape.fill(fill) }
            .overlay {
                shape
                    .strokeBorder(border, lineWidth: role == .halt ? 1.5 : 1)
                    .allowsHitTesting(false)
            }
            .contentShape(shape)
            .opacity(isEnabled ? (configuration.isPressed ? 0.78 : 1) : 0.45)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.985 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
    }

    private var foreground: Color {
        switch role {
        case .engage: palette.onSignal
        case .halt: palette.signal
        case .quiet: palette.ink
        }
    }

    private var fill: Color {
        switch role {
        case .engage: palette.signalFill
        case .halt: palette.surface
        case .quiet: palette.well
        }
    }

    private var border: Color {
        switch role {
        case .engage: Color.clear
        case .halt: palette.signal
        case .quiet: palette.hairline
        }
    }
}
