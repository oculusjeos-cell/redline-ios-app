import SwiftUI
import UIKit

// One set of rules for every surface in the app that a finger drags open and shut: the Map tab's drawer
// and place panel, the Trips logbook, the trip bar's keys and the turn list. Before this file each of them
// had its own drag with its own start distance, thresholds and spring, so they all felt a little different
// and most felt jumpy:
// - The panel snapped back to where it was for a frame when the finger lifted, then sprang to its stop,
//   because the drag offset reset on its own, outside the spring that moved the stop.
// - The spring started from a standstill, so a quick flick stopped dead under the finger and only then
//   moved off again.
// - Where it landed hung on direction alone: any short nudge past a few points moved a whole stop.
// - Separate drags sat on the handle, the header, the search row and the list, racing each other and the
//   list's own scroll, so a scroll could move the sheet and a drag could land as a tap.
// Now one UIKit pan, as Apple's own sheets use, drives each surface. It takes the first touch, locks to
// vertical, hands over to the list when the sheet is fully open, carries the finger's speed into the
// spring and lands on the stop the throw would reach.

/// Pure maths for where a dragged sheet goes. Heights are how much of the sheet shows: bigger is more open.
enum SheetPhysics {
    /// UIScrollView's normal deceleration, the curve a thrown list slows on.
    static let deceleration: CGFloat = 0.998

    /// How much farther a throw at `velocity` (points per second) carries before it comes to rest.
    static func projection(of velocity: CGFloat) -> CGFloat {
        (velocity / 1000) * deceleration / (1 - deceleration)
    }

    /// Past an end the sheet follows the finger less and less, the way a list stretches past its edge.
    static func rubberBand(_ value: CGFloat, lower: CGFloat, upper: CGFloat, dimension: CGFloat = 400) -> CGFloat {
        func stretch(_ overshoot: CGFloat) -> CGFloat {
            (1 - 1 / (overshoot * 0.55 / dimension + 1)) * dimension
        }
        if value < lower { return lower - stretch(lower - value) }
        if value > upper { return upper + stretch(value - upper) }
        return value
    }

    /// The stop a released sheet lands on. `height` is how much shows when the finger lifts, `velocity` how
    /// fast it was opening (points per second, negative while closing). It is the stop nearest to where the
    /// throw would carry it. A clear flick always moves at least one stop the way it was thrown, and a
    /// lift with no speed stays on the stop nearest the finger, so a wobble never moves the sheet.
    static func landing(height: CGFloat, velocity: CGFloat, stops: [CGFloat]) -> Int {
        guard !stops.isEmpty else { return 0 }
        func nearest(_ value: CGFloat) -> Int {
            stops.indices.min { abs(stops[$0] - value) < abs(stops[$1] - value) }!
        }
        let reached = nearest(height)
        var target = nearest(height + projection(of: velocity))
        if target == reached, abs(velocity) >= flick {
            let next = velocity > 0 ? stops.indices.filter { stops[$0] > height + 1 }.min { stops[$0] < stops[$1] }
                                    : stops.indices.filter { stops[$0] < height - 1 }.max { stops[$0] < stops[$1] }
            target = next ?? target
        }
        return target
    }

    /// Speed, in points per second, above which a lift counts as a flick.
    static let flick: CGFloat = 500

    /// The spring that lands the sheet, starting at the finger's speed so the sheet carries on from the hand
    /// instead of stopping and starting again. Critically damped: it never bounces.
    static func spring(from height: CGFloat, to target: CGFloat, velocity: CGFloat) -> Animation {
        let distance = target - height
        let relative = abs(distance) > 1 ? velocity / distance : 0
        return .interpolatingSpring(duration: 0.42, bounce: 0, initialVelocity: min(18, max(-6, relative)))
    }

    /// The spring for a tap on a handle or a move the app makes: the same feel with no speed to carry.
    static let settle = Animation.interpolatingSpring(duration: 0.42, bounce: 0)
}

/// A pan that drives a sheet. It reports how far the sheet itself should move: when the sheet is fully
/// open and a list inside it can scroll, the list takes the drag and the sheet waits until the list is
/// back at its top and the finger pulls down, then the sheet takes over in the same drag. Taps on keys
/// inside still work, and a drag that moves the sheet cancels the tap under the finger.
struct SheetPan: UIGestureRecognizerRepresentable {
    /// The sheet is at its highest stop, so a list inside it scrolls instead of the sheet rising.
    var listScrolls: Bool
    /// Only drags that start mostly vertical move the sheet, so sideways rows keep their own swipe.
    var began: () -> Void = {}
    /// The sheet's travel since the drag began, in points; positive is down.
    var changed: (CGFloat) -> Void
    /// The drag ended. Travel as in `changed`, and the downward speed in points per second. Not called when
    /// the list had the whole drag and the sheet never moved.
    var ended: (CGFloat, CGFloat) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.delegate = context.coordinator
        pan.maximumNumberOfTouches = 1
        context.coordinator.listScrolls = listScrolls
        return pan
    }

    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
        context.coordinator.listScrolls = listScrolls
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        let state = context.coordinator
        // Window coordinates, never the view the pan sits on: a Liquid Glass panel is its own view that
        // moves and resizes with the drag, and measured in it the finger's travel shrank as the panel
        // followed, so the panel lagged, fought the finger and could fling itself shut on release.
        let y = recognizer.translation(in: nil).y
        switch recognizer.state {
        case .began:
            state.begin(at: y, touch: recognizer.location(in: nil))
            began()
        case .changed:
            if state.take(to: y) {
                // The panel tracks the finger exactly: no animation, implicit or inherited, may smooth it.
                var still = Transaction()
                still.disablesAnimations = true
                withTransaction(still) { changed(state.sheetTravel) }
            }
        case .ended, .cancelled, .failed:
            _ = state.take(to: y)
            let velocity = recognizer.state == .ended ? recognizer.velocity(in: nil).y : 0
            if state.sheetMoved { ended(state.sheetTravel, state.sheetHasDrag ? velocity : 0) }
            state.finish()
        default:
            break
        }
    }

    @MainActor final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var listScrolls = false
        private var lists: [WeakScroll] = []
        private weak var list: UIScrollView?
        private var lastY: CGFloat = 0
        private(set) var sheetTravel: CGFloat = 0
        private(set) var sheetMoved = false
        /// The sheet, not the list, has the drag right now.
        private(set) var sheetHasDrag = false

        private var touch: CGPoint = .zero

        func begin(at y: CGFloat, touch: CGPoint) {
            // The translation already holds the few points UIKit waits for before it calls this a pan. They
            // are left out, so the sheet does not jump by them on the first frame.
            lastY = y
            self.touch = touch
            sheetTravel = 0
            sheetMoved = false
            sheetHasDrag = false
            list = nil
        }

        /// The vertical list under the finger that shares this drag, if any.
        private func resolveList() -> UIScrollView? {
            if let list { return list }
            list = lists.compactMap(\.view).first { scroll in
                guard scroll.window != nil, scroll.isScrollEnabled else { return false }
                let vertical = scroll.contentSize.height > scroll.bounds.height + 1 || scroll.alwaysBounceVertical
                let sideways = scroll.contentSize.width > scroll.bounds.width + 1 && !vertical
                return !sideways && scroll.convert(scroll.bounds, to: nil).contains(touch)
            }
            return list
        }

        /// Splits the finger's latest move between the sheet and the list. True when the sheet moved.
        func take(to y: CGFloat) -> Bool {
            let step = y - lastY
            lastY = y
            guard step != 0 else { return false }
            let shared = resolveList()
            guard let list = shared, listScrolls else {
                // No list to share with, or the sheet is below its top stop: the sheet has every point, and
                // a list under the finger stays at its top instead of scrolling while the sheet moves.
                pin(shared)
                return move(step)
            }
            let atTop = list.contentOffset.y <= -list.adjustedContentInset.top + 0.5
            // Pulled down from the top stop: the sheet follows once the list is at its top. Back up, the sheet
            // returns to its stop first and then the list scrolls again, all in one drag.
            if sheetTravel > 0 || (step > 0 && atTop) {
                pin(list)
                let next = max(0, sheetTravel + step)
                let moved = next != sheetTravel
                sheetHasDrag = next > 0
                if moved { sheetTravel = next; sheetMoved = true }
                return moved
            }
            sheetHasDrag = false
            return false
        }

        private func move(_ step: CGFloat) -> Bool {
            sheetTravel += step
            sheetMoved = true
            sheetHasDrag = true
            return true
        }

        private func pin(_ scroll: UIScrollView?) {
            guard let scroll else { return }
            let top = -scroll.adjustedContentInset.top
            if scroll.contentOffset.y != top { scroll.contentOffset.y = top }
        }

        func finish() {
            list = nil
            lists.removeAll()
        }

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer else { return true }
            let velocity = pan.velocity(in: pan.view)
            let travel = pan.translation(in: pan.view)
            let dy = abs(velocity.y) + abs(travel.y), dx = abs(velocity.x) + abs(travel.x)
            return dy > dx
        }

        func gestureRecognizer(_ recognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            // Lists share the drag so they can hand it back and forth. Everything else, a key's tap or the
            // map's pan, waits for the sheet.
            if let scroll = other.view as? UIScrollView, other === scroll.panGestureRecognizer {
                if !lists.contains(where: { $0.view === scroll }) { lists.append(WeakScroll(view: scroll)) }
                return true
            }
            return false
        }
    }

    private struct WeakScroll { weak var view: UIScrollView? }
}
