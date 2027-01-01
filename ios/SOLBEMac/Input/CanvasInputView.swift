import AppKit
import SOLBELibrary
import SwiftUI

/// Mouse and trackpad input of the photo canvas.
struct CanvasInputView: NSViewRepresentable {
    var canvas: CanvasModel
    var editor: EditorViewModel
    /// Set while a click chooses the focus point.
    var onPick: ((CGPoint) -> Void)?

    func makeNSView(context: Context) -> CanvasInputNSView { CanvasInputNSView() }

    func updateNSView(_ view: CanvasInputNSView, context: Context) {
        view.canvas = canvas
        view.editor = editor
        view.onPick = onPick
        view.cursor = onPick != nil ? .crosshair : (canvas.isZoomed ? .openHand : .arrow)
    }
}

final class CanvasInputNSView: NSView {
    var canvas: CanvasModel?
    weak var editor: EditorViewModel?
    var onPick: ((CGPoint) -> Void)?
    var cursor: NSCursor = .arrow {
        didSet { if cursor !== oldValue { window?.invalidateCursorRects(for: self) } }
    }

    private var downPoint = CGPoint.zero
    private var lastPoint = CGPoint.zero
    private var isPanning = false
    private var holdTimer: Timer?

    override var isFlipped: Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: cursor) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { false }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard trackingAreas.isEmpty else { return }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow,
                                                              .inVisibleRect], owner: self))
    }

    override func mouseMoved(with event: NSEvent) { trackPointer(event) }
    override func mouseExited(with event: NSEvent) { canvas?.pointer = nil }

    private func trackPointer(_ event: NSEvent) {
        guard let canvas else { return }
        canvas.pointer = CanvasGeometry.normalizedPoint(at: point(event), image: canvas.photoSize, in: canvas.viewSize,
                                                        zoom: canvas.zoom, offset: canvas.offset)
    }

    private func point(_ event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }

    override func scrollWheel(with event: NSEvent) {
        guard let canvas, let editor else { return }
        if event.modifierFlags.contains(.command) {
            let step = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY * 0.01 : event.scrollingDeltaY * 0.1
            canvas.setZoom(canvas.zoom * exp(step), anchor: point(event), editor: editor)
        } else if canvas.isZoomed {
            let gain: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 12
            canvas.pan(by: CGSize(width: event.scrollingDeltaX * gain, height: event.scrollingDeltaY * gain))
        }
    }

    override func magnify(with event: NSEvent) {
        guard let canvas, let editor else { return }
        endHold()
        canvas.setZoom(canvas.zoom * (1 + event.magnification), anchor: point(event), editor: editor)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(nil)
        downPoint = point(event)
        lastPoint = downPoint
        isPanning = false
        endHold()
        guard onPick == nil, event.clickCount == 1 else { return }
        // Press and hold shows the original, as on the iPhone.
        let timer = Timer(timeInterval: 0.22, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.canvas?.isHoldingOriginal = true }
        }
        RunLoop.main.add(timer, forMode: .common)
        holdTimer = timer
    }

    override func mouseDragged(with event: NSEvent) {
        guard let canvas else { return }
        let now = point(event)
        if !isPanning {
            guard hypot(now.x - downPoint.x, now.y - downPoint.y) > 4, !canvas.isHoldingOriginal else { return }
            endHold()
            isPanning = true
        }
        canvas.pan(by: CGSize(width: now.x - lastPoint.x, height: now.y - lastPoint.y))
        lastPoint = now
    }

    override func mouseUp(with event: NSEvent) {
        let wasHolding = canvas?.isHoldingOriginal == true
        endHold()
        guard !isPanning, !wasHolding, let canvas, let editor else { return }
        if let onPick {
            onPick(point(event))
        } else if event.clickCount == 2 {
            canvas.toggleActualSize(anchor: point(event), editor: editor)
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil { endHold(); canvas?.pointer = nil }
    }

    private func endHold() {
        holdTimer?.invalidate()
        holdTimer = nil
        if canvas?.isHoldingOriginal == true { canvas?.isHoldingOriginal = false }
    }
}
