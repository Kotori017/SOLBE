import Foundation
import Observation
#if canImport(UIKit)
import UIKit
#endif

/// High-frequency preview render outputs isolated from `EditorViewModel` so root/toolbar/control views
/// don't re-evaluate on every slider render frame.
@MainActor
@Observable
final class EditorRenderState {
    var renderedUIImage: UIImage? {
        didSet {
            let nowHasImage = (renderedUIImage != nil)
            if hasRenderedImage != nowHasImage {
                hasRenderedImage = nowHasImage
            }
        }
    }
    private(set) var hasRenderedImage: Bool = false
    var histogram: RGBHistogramData = .empty
    var isApplyingLens: Bool = false
    var isRendering: Bool = false
    var renderTimingLabel: String?
    var resolvedFocusDistanceMeters: Float?
}
