import SwiftUI

// The turn arrows, drawn here so that every maneuver has its own shape: a gentle bend is a curved arrow,
// a fork shows both branches, an exit shows the road it leaves. No maneuver is a plain diagonal arrow.
// The app and the Live Activity extension both compile this file, so it uses SwiftUI and nothing of the app's.

/// What a maneuver symbol draws as. The raw value is the symbol name a route step and a Live Activity state carry;
/// names ending in `.left` or `.right` say the side.
enum ManeuverArt: String, CaseIterable, Hashable {
    case straight = "arrow.up"
    /// A gentle bend: slight turns, bear, keep and curves in the road.
    case slightLeft = "arrow.up.left"
    case slightRight = "arrow.up.right"
    case turnLeft = "arrow.turn.up.left"
    case turnRight = "arrow.turn.up.right"
    case sharpLeft = "maneuver.sharp.left"
    case sharpRight = "maneuver.sharp.right"
    /// A fork: the branch taken, with the other branch behind it.
    case forkLeft = "maneuver.fork.left"
    case forkRight = "maneuver.fork.right"
    /// An exit or a ramp: the way off, with the road it leaves behind it.
    case exitLeft = "maneuver.exit.left"
    case exitRight = "maneuver.exit.right"
    /// Joining a road on that side.
    case mergeLeft = "maneuver.merge.left"
    case mergeRight = "maneuver.merge.right"
    case uTurn = "arrow.uturn.up"
    case roundabout = "arrow.triangle.turn.up.right.circle"

    /// Other names for the same drawings. A merge with no side is drawn joining from an entrance on the right.
    static let aliases: [String: ManeuverArt] = [
        "maneuver.merge": .mergeLeft,
        "arrow.uturn.left": .uTurn,
        "arrow.uturn.right": .uTurn,
    ]

    /// Symbols that are a state of guidance, not a maneuver. These alone come from the system symbol set.
    static let stateSymbols: Set<String> = [
        "flag.checkered", "mappin.and.ellipse", "pause.circle", "pause.fill",
        "location.slash", "location.magnifyingglass", "arrow.triangle.2.circlepath",
    ]

    var symbol: String { rawValue }

    /// The drawing for a symbol name, or nil when the name is not a maneuver.
    init?(symbol: String) {
        if let art = ManeuverArt(rawValue: symbol) {
            self = art
        } else if let art = Self.aliases[symbol] {
            self = art
        } else {
            return nil
        }
    }

    /// The maneuver in a word or two, for VoiceOver.
    var spoken: String {
        switch self {
        case .straight: "Straight ahead"
        case .slightLeft: "Keep left"
        case .slightRight: "Keep right"
        case .turnLeft: "Turn left"
        case .turnRight: "Turn right"
        case .sharpLeft: "Sharp left"
        case .sharpRight: "Sharp right"
        case .forkLeft: "Left fork"
        case .forkRight: "Right fork"
        case .exitLeft: "Exit left"
        case .exitRight: "Exit right"
        case .mergeLeft, .mergeRight: "Merge"
        case .uTurn: "U-turn"
        case .roundabout: "Roundabout"
        }
    }
}

/// How a symbol name is shown: a drawn maneuver, or one of the few state symbols from the system set.
/// A name that is neither is drawn as the straight arrow, so nothing unknown reaches the screen.
enum ManeuverMark: Equatable {
    case art(ManeuverArt)
    case system(String)

    init(symbol: String) {
        if let art = ManeuverArt(symbol: symbol) {
            self = .art(art)
        } else if ManeuverArt.stateSymbols.contains(symbol) {
            self = .system(symbol)
        } else {
            self = .art(.straight)
        }
    }
}

/// A maneuver symbol at a point size, weighted like a system symbol of that size and filled with the
/// foreground style around it.
struct ManeuverGlyph: View {
    let symbol: String
    /// The point size a system symbol would be given in this place.
    let size: CGFloat
    var weight: Font.Weight = .semibold

    var body: some View {
        switch ManeuverMark(symbol: symbol) {
        case let .art(art):
            ManeuverDrawing(art: art, size: size, weight: weight)
        case let .system(name):
            Image(systemName: name)
                .font(.system(size: size, weight: weight))
        }
    }
}

private struct ManeuverDrawing: View {
    let art: ManeuverArt
    let size: CGFloat
    let weight: Font.Weight

    /// Line width on the drawing grid for a font weight.
    private var line: CGFloat {
        if weight == .bold || weight == .heavy || weight == .black { return 2.55 }
        if weight == .semibold { return 2.2 }
        return 1.8
    }

    var body: some View {
        let side = size * 1.1
        let style = StrokeStyle(lineWidth: side * line / ManeuverStrokes.grid, lineCap: .round, lineJoin: .round)
        // The drawing is a mask over one fill, so the road not taken is fainter without ever darkening
        // the arrow where the two cross, whatever the foreground style is.
        return Rectangle()
            .mask {
                ZStack {
                    ManeuverStrokes(art: art, dim: true).stroke(style: style).opacity(0.4)
                    ManeuverStrokes(art: art, dim: false).stroke(style: style)
                }
                .foregroundStyle(Color.black)
            }
            .frame(width: side, height: side)
    }
}

/// The lines of one drawing, either the faint ones (the road not taken) or the full ones.
private struct ManeuverStrokes: Shape {
    /// The drawings are laid out on a square of this many units, y downwards.
    static let grid: CGFloat = 20
    /// Length of each side of an arrowhead, and its angle from the line, in radians.
    static let head: CGFloat = 5
    static let headAngle: CGFloat = 43 * .pi / 180

    enum Step {
        case move(CGFloat, CGFloat)
        case line(CGFloat, CGFloat)
        /// First control point, second control point, end.
        case curve(CGFloat, CGFloat, CGFloat, CGFloat, CGFloat, CGFloat)
    }

    struct Stroke {
        let dim: Bool
        /// The stroke ends in an arrowhead.
        let head: Bool
        let path: [Step]
    }

    enum Form {
        case straight, slight, turn, sharp, fork, exit, merge, uturn, roundabout
    }

    let art: ManeuverArt
    let dim: Bool

    /// The table holds the right-hand forms, the merge that joins the road on the right, and the U-turn to the left.
    private var form: Form {
        switch art {
        case .straight: .straight
        case .slightLeft, .slightRight: .slight
        case .turnLeft, .turnRight: .turn
        case .sharpLeft, .sharpRight: .sharp
        case .forkLeft, .forkRight: .fork
        case .exitLeft, .exitRight: .exit
        case .mergeLeft, .mergeRight: .merge
        case .uTurn: .uturn
        case .roundabout: .roundabout
        }
    }

    /// The left-hand forms are the mirror image of the table's.
    private var mirrored: Bool {
        switch art {
        case .slightLeft, .turnLeft, .sharpLeft, .forkLeft, .exitLeft, .mergeLeft: true
        default: false
        }
    }

    private static func strokes(_ form: Form) -> [Stroke] {
        switch form {
        case .straight: return [
            Stroke(dim: false, head: true, path: [.move(10, 17.6), .line(10, 2.6)]),
        ]
        case .slight: return [
            Stroke(dim: false, head: true, path: [.move(7.2, 17.6), .line(7.2, 12.5), .curve(7.2, 9, 10.2, 7, 13.4, 3.4)]),
        ]
        case .turn: return [
            Stroke(dim: false, head: true, path: [.move(5.6, 17.6), .line(5.6, 9.6), .curve(5.6, 7.39, 7.39, 5.6, 9.6, 5.6), .line(16.6, 5.6)]),
        ]
        case .sharp: return [
            Stroke(dim: false, head: true, path: [.move(5, 17.6), .line(5, 3.4), .line(16, 11.8)]),
        ]
        case .fork: return [
            Stroke(dim: true, head: false, path: [.move(10, 12.6), .curve(10, 10.26, 8.6, 8.35, 6.89, 5.77)]),
            Stroke(dim: false, head: true, path: [.move(10, 17.6), .line(10, 12.6), .curve(10, 9.6, 12.3, 7.3, 14.6, 3.4)]),
        ]
        case .exit: return [
            Stroke(dim: true, head: false, path: [.move(7.6, 12.8), .line(7.6, 2.6)]),
            Stroke(dim: false, head: true, path: [.move(7.6, 17.6), .line(7.6, 12.8), .curve(7.6, 9.8, 11.6, 7.2, 15, 5)]),
        ]
        case .merge: return [
            Stroke(dim: true, head: false, path: [.move(13.4, 17.6), .line(13.4, 9.2)]),
            Stroke(dim: false, head: true, path: [.move(8, 17.6), .curve(8, 13.4, 13.4, 13.6, 13.4, 9.2), .line(13.4, 2.6)]),
        ]
        case .uturn: return [
            Stroke(dim: false, head: true, path: [.move(15.4, 17.6), .line(15.4, 7), .curve(15.4, 4.85, 13.65, 3.1, 11.5, 3.1), .curve(9.35, 3.1, 7.6, 4.85, 7.6, 7), .line(7.6, 13.4)]),
        ]
        case .roundabout: return [
            Stroke(dim: false, head: false, path: [.move(10, 9), .curve(11.66, 9, 13, 10.34, 13, 12), .curve(13, 13.66, 11.66, 15, 10, 15), .curve(8.34, 15, 7, 13.66, 7, 12), .curve(7, 10.34, 8.34, 9, 10, 9)]),
            Stroke(dim: false, head: false, path: [.move(10, 18.4), .line(10, 15)]),
            Stroke(dim: false, head: true, path: [.move(10, 9), .line(10, 2.4)]),
        ]
        }
    }

    func path(in rect: CGRect) -> Path {
        let mirrored = self.mirrored
        let unit = min(rect.width, rect.height) / Self.grid
        let left = rect.midX - unit * Self.grid / 2
        let top = rect.midY - unit * Self.grid / 2
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: left + (mirrored ? Self.grid - x : x) * unit, y: top + y * unit)
        }
        var path = Path()
        for stroke in Self.strokes(form) where stroke.dim == dim {
            var end = CGPoint.zero
            // Where the last piece of the stroke came from: that gives the arrowhead its direction.
            var from = CGPoint.zero
            for step in stroke.path {
                switch step {
                case let .move(x, y):
                    end = point(x, y)
                    from = end
                    path.move(to: end)
                case let .line(x, y):
                    from = end
                    end = point(x, y)
                    path.addLine(to: end)
                case let .curve(ax, ay, bx, by, x, y):
                    from = point(bx, by)
                    end = point(x, y)
                    path.addCurve(to: end, control1: point(ax, ay), control2: from)
                }
            }
            guard stroke.head else { continue }
            let dx = end.x - from.x
            let dy = end.y - from.y
            let length = (dx * dx + dy * dy).squareRoot()
            guard length > 0 else { continue }
            let backX = -dx / length
            let backY = -dy / length
            let reach = Self.head * unit
            let sine = sin(Self.headAngle)
            let cosine = cos(Self.headAngle)
            path.move(to: CGPoint(x: end.x + reach * (backX * cosine - backY * sine),
                                  y: end.y + reach * (backX * sine + backY * cosine)))
            path.addLine(to: end)
            path.addLine(to: CGPoint(x: end.x + reach * (backX * cosine + backY * sine),
                                     y: end.y + reach * (backY * cosine - backX * sine)))
        }
        return path
    }
}
