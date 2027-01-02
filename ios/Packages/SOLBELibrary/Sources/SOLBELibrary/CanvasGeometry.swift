#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation

/// Where the photo sits in the canvas. `zoom` is relative to the fitted size, `offset` is the
/// distance of the photo's centre from the canvas centre, y pointing down.
public enum CanvasGeometry {
    public static func fittedSize(image: CGSize, in view: CGSize) -> CGSize {
        guard image.width > 0, image.height > 0, view.width > 0, view.height > 0 else { return .zero }
        let scale = min(view.width / image.width, view.height / image.height)
        return CGSize(width: image.width * scale, height: image.height * scale)
    }

    /// The zoom at which one image pixel covers one screen pixel.
    public static func actualSizeZoom(image: CGSize, in view: CGSize, displayScale: CGFloat) -> CGFloat {
        let fitted = fittedSize(image: image, in: view)
        guard fitted.width > 0, displayScale > 0 else { return 1 }
        return image.width / (fitted.width * displayScale)
    }

    public static func clampedOffset(_ offset: CGSize, image: CGSize, in view: CGSize, zoom: CGFloat) -> CGSize {
        let fitted = fittedSize(image: image, in: view)
        let maxX = max(0, (fitted.width * zoom - view.width) / 2)
        let maxY = max(0, (fitted.height * zoom - view.height) / 2)
        return CGSize(width: min(max(offset.width, -maxX), maxX), height: min(max(offset.height, -maxY), maxY))
    }

    /// The offset that keeps the photo point under `anchor` in place while zooming.
    public static func offset(
        zoomingFrom old: CGFloat, to new: CGFloat, anchor: CGPoint, offset: CGSize, image: CGSize, in view: CGSize
    ) -> CGSize {
        guard old > 0 else { return .zero }
        let dx = anchor.x - view.width / 2
        let dy = anchor.y - view.height / 2
        let ratio = new / old
        let moved = CGSize(width: dx - (dx - offset.width) * ratio, height: dy - (dy - offset.height) * ratio)
        return clampedOffset(moved, image: image, in: view, zoom: new)
    }

    /// Photo position (0...1) under a canvas point, or nil outside the photo.
    public static func normalizedPoint(
        at point: CGPoint, image: CGSize, in view: CGSize, zoom: CGFloat, offset: CGSize
    ) -> CGPoint? {
        let fitted = fittedSize(image: image, in: view)
        guard fitted.width > 0, fitted.height > 0, zoom > 0 else { return nil }
        let u = (point.x - view.width / 2 - offset.width) / (fitted.width * zoom) + 0.5
        let v = (point.y - view.height / 2 - offset.height) / (fitted.height * zoom) + 0.5
        guard (0...1).contains(u), (0...1).contains(v) else { return nil }
        return CGPoint(x: u, y: v)
    }

    public static func viewPoint(
        for normalized: CGPoint, image: CGSize, in view: CGSize, zoom: CGFloat, offset: CGSize
    ) -> CGPoint {
        let fitted = fittedSize(image: image, in: view)
        return CGPoint(
            x: (normalized.x - 0.5) * fitted.width * zoom + view.width / 2 + offset.width,
            y: (normalized.y - 0.5) * fitted.height * zoom + view.height / 2 + offset.height
        )
    }
}
