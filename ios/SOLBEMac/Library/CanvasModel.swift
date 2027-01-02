import Observation
import SOLBELibrary
import SwiftUI

/// Zoom, pan and "show original" state of the photo canvas.
@MainActor
@Observable
final class CanvasModel {
    private(set) var zoom: CGFloat = 1
    private(set) var offset: CGSize = .zero
    private(set) var viewSize: CGSize = .zero
    private(set) var displayScale: CGFloat = 2
    /// Size in points-independent photo pixels of the full-resolution frame being shown.
    private(set) var photoSize: CGSize = .zero
    var isHoldingOriginal = false
    var isOriginalPinned = false
    /// Photo position (0...1) under the pointer.
    var pointer: CGPoint?

    @ObservationIgnored private var previewRequest: Task<Void, Never>?
    /// Largest preview asked for since this photo was opened; zooming out keeps it.
    @ObservationIgnored private var requestedZoom: CGFloat = 1

    var showsOriginal: Bool { isHoldingOriginal != isOriginalPinned }
    var isZoomed: Bool { zoom > 1.01 }
    var fittedSize: CGSize { CanvasGeometry.fittedSize(image: photoSize, in: viewSize) }
    var actualSizeZoom: CGFloat {
        CanvasGeometry.actualSizeZoom(image: photoSize, in: viewSize, displayScale: displayScale)
    }
    var maxZoom: CGFloat { max(8, actualSizeZoom * 4) }
    /// Screen pixels per photo pixel, in percent.
    var percent: Int { Int((zoom / max(actualSizeZoom, 0.0001) * 100).rounded()) }

    func resetForNewPhoto() {
        zoom = 1
        offset = .zero
        requestedZoom = 1
        isHoldingOriginal = false
        isOriginalPinned = false
        pointer = nil
        previewRequest?.cancel()
    }

    func layout(viewSize: CGSize, photoSize: CGSize, displayScale: CGFloat, editor: EditorViewModel) {
        self.viewSize = viewSize
        self.photoSize = photoSize
        self.displayScale = displayScale
        zoom = min(zoom, maxZoom)
        offset = CanvasGeometry.clampedOffset(offset, image: photoSize, in: viewSize, zoom: zoom)
        requestPreview(editor: editor)
    }

    func setZoom(_ value: CGFloat, anchor: CGPoint? = nil, editor: EditorViewModel) {
        let target = min(max(value, 1), maxZoom)
        let anchor = anchor ?? CGPoint(x: viewSize.width / 2, y: viewSize.height / 2)
        offset = CanvasGeometry.offset(zoomingFrom: zoom, to: target, anchor: anchor, offset: offset,
                                       image: photoSize, in: viewSize)
        zoom = target
        requestPreview(editor: editor)
    }

    /// Switches between the whole photo and 100%.
    func toggleActualSize(anchor: CGPoint? = nil, editor: EditorViewModel) {
        setZoom(isZoomed ? 1 : max(actualSizeZoom, 1), anchor: anchor, editor: editor)
    }

    func pan(by delta: CGSize) {
        offset = CanvasGeometry.clampedOffset(
            CGSize(width: offset.width + delta.width, height: offset.height + delta.height),
            image: photoSize, in: viewSize, zoom: zoom
        )
    }

    /// Asks for a preview sharp enough for the current zoom once zooming pauses.
    private func requestPreview(editor: EditorViewModel) {
        requestedZoom = max(requestedZoom, zoom)
        previewRequest?.cancel()
        previewRequest = Task { [weak self, weak editor] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, let self, let editor, self.fittedSize.width > 0 else { return }
            let fitted = self.fittedSize
            editor.updatePreviewCanvas(
                size: CGSize(width: fitted.width * self.requestedZoom, height: fitted.height * self.requestedZoom),
                displayScale: self.displayScale
            )
        }
    }
}
