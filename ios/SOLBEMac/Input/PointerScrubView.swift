import AppKit
import SOLBELibrary

/// Mouse handling shared by the sliders and the pads. Pressing brings the knob to the pointer; while dragging
/// the knob moves finely or quickly with the speed of the hand, and the pointer stays on it.
final class PointerScrubView: NSView {
    /// Off in the smoke test, which must not move the user's pointer.
    static var movesPointer = true
    private static let grabDistance: CGFloat = 7

    var isScrubEnabled = true
    /// The knob, and the nearest place to a point where it can be, in this view's coordinates.
    var knob: (CGRect) -> CGPoint = { CGPoint(x: $0.midX, y: $0.midY) }
    var confine: (CGPoint, CGRect) -> CGPoint = { point, _ in point }
    /// Presses elsewhere do nothing.
    var accepts: (CGPoint, CGRect) -> Bool = { _, _ in true }
    /// Height at the top that holds the name and the number, where pressing does not move the knob.
    var labelHeight: CGFloat = 0
    var onBegin: () -> Void = {}
    var onMove: (CGSize) -> Void = { _ in }
    var onEnd: () -> Void = {}
    var onReset: () -> Void = {}
    var onEditValue: (() -> Void)?
    var onNudge: ((Double, Bool) -> Void)?

    private(set) var isScrubbing = false
    private var isPressed = false
    private var pressPoint = CGPoint.zero
    private var knobPoint = CGPoint.zero
    private var response = ScrubResponse()
    private var holdsPointer = false

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self))
    }

    override func mouseEntered(with event: NSEvent) {
        if onNudge != nil { SliderUnderPointer.view = self }
    }

    override func mouseExited(with event: NSEvent) {
        if SliderUnderPointer.view === self, !isScrubbing { SliderUnderPointer.view = nil }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        // The pointer must never stay held when the controls disappear during a drag.
        if newWindow == nil { finish() }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(nil)
        press(at: convert(event.locationInWindow, from: nil), clickCount: event.clickCount)
    }

    override func mouseDragged(with event: NSEvent) {
        drag(dx: event.deltaX, dy: event.deltaY, time: event.timestamp)
    }

    override func mouseUp(with event: NSEvent) {
        let wasDragged = holdsPointer
        finish()
        guard isScrubEnabled, isPressed, !wasDragged else { return }
        if pressPoint.y < labelHeight, pressPoint.x > bounds.width - 80, let onEditValue {
            if event.clickCount == 1 { onEditValue() }
        } else if event.clickCount == 2 {
            onReset()
        }
    }

    func press(at point: CGPoint, clickCount: Int = 1) {
        pressPoint = point
        response = ScrubResponse()
        isPressed = accepts(point, bounds)
        guard isScrubEnabled, isPressed, clickCount == 1, point.y >= labelHeight else { return }
        begin()
        // A press on the knob itself takes hold of it without changing the value.
        guard hypot(point.x - knobPoint.x, point.y - knobPoint.y) > Self.grabDistance else { return }
        move(to: point)
    }

    func drag(dx: CGFloat, dy: CGFloat, time: TimeInterval) {
        guard isPressed else { return }
        guard isScrubEnabled else { return finish() }
        if !isScrubbing {
            guard dx != 0 || dy != 0 else { return }
            begin()
        }
        if !holdsPointer {
            holdsPointer = true
            if Self.movesPointer { CGAssociateMouseAndMouseCursorPosition(0) }
        }
        let movement = response.movement(dx: dx, dy: dy, time: time)
        move(to: CGPoint(x: knobPoint.x + movement.width, y: knobPoint.y + movement.height))
        putPointerOnKnob()
    }

    func finish() {
        if holdsPointer {
            holdsPointer = false
            if Self.movesPointer { CGAssociateMouseAndMouseCursorPosition(1) }
        }
        if isScrubbing {
            isScrubbing = false
            onEnd()
        }
    }

    private func begin() {
        isScrubbing = true
        knobPoint = knob(bounds)
        onBegin()
    }

    private func move(to point: CGPoint) {
        let target = confine(point, bounds)
        let delta = CGSize(width: target.x - knobPoint.x, height: target.y - knobPoint.y)
        knobPoint = target
        if delta != .zero { onMove(delta) }
    }

    private func putPointerOnKnob() {
        guard Self.movesPointer, let window, let primary = NSScreen.screens.first else { return }
        let onScreen = window.convertPoint(toScreen: convert(knobPoint, to: nil))
        CGWarpMouseCursorPosition(CGPoint(x: onScreen.x, y: primary.frame.maxY - onScreen.y))
    }
}

/// The slider under the pointer, for nudging with the arrow keys.
@MainActor
enum SliderUnderPointer {
    fileprivate(set) static weak var view: PointerScrubView?

    /// Returns false when no slider is under the pointer.
    static func nudge(_ direction: Double, isLarge: Bool) -> Bool {
        guard let view, let onNudge = view.onNudge, view.isScrubEnabled, view.window?.isKeyWindow == true else { return false }
        onNudge(direction, isLarge)
        return true
    }
}
