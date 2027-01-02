import SwiftUI

#if canImport(UIKit)
import UIKit
#else
import CoreGraphics

/// The part of `UIImage` the shared code uses, backed directly by a `CGImage` so the preview keeps its
/// colour space and pixel size on the Mac.
final class UIImage: @unchecked Sendable {
    let cgImage: CGImage?
    let size: CGSize

    init(cgImage: CGImage) {
        self.cgImage = cgImage
        self.size = CGSize(width: cgImage.width, height: cgImage.height)
    }
}

extension Image {
    init(uiImage: UIImage) {
        if let cgImage = uiImage.cgImage {
            self.init(decorative: cgImage, scale: 1)
        } else {
            self.init(systemName: "photo")
        }
    }
}
#endif
