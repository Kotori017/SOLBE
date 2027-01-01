import CoreGraphics
import Observation
import SOLBELibrary
import SwiftUI

/// One of the scopes above the controls.
struct ScopeSlot: Codable, Equatable, Identifiable {
    static let heights: ClosedRange<CGFloat> = 70...420

    var id = UUID()
    var options: ScopeOptions
    var height: CGFloat

    init(_ kind: ScopeKind) {
        options = ScopeOptions(kind: kind)
        height = kind == .vectorscope || kind == .chromaticity ? 200 : 100
    }
}

/// Measures the rendered preview for the open scopes, one measurement at a time; the newest request wins.
@MainActor
@Observable
final class ScopeModel {
    struct Result {
        let options: ScopeOptions
        let trace: ScopeTrace
        let picture: CGImage?
    }

    private struct Request {
        let session: Int
        let image: CGImage?
        let options: [ScopeOptions]
    }

    /// Sampled pixels of the measured preview, for the pointer's colour.
    private(set) var frame: ScopeFrame?
    private(set) var results: [Result] = []

    @ObservationIgnored private var measuredImage: CGImage?
    @ObservationIgnored private var pending: Request?
    @ObservationIgnored private var isMeasuring = false
    /// Changes whenever the photo goes away, so a late result never shows under the next one.
    @ObservationIgnored private var session = 0

    func measure(_ image: CGImage?, options: [ScopeOptions]) {
        if image == nil { session += 1; clear() }
        pending = Request(session: session, image: image, options: options)
        guard !isMeasuring else { return }
        isMeasuring = true
        Task {
            while let request = pending {
                pending = nil
                guard let image = request.image else { continue }
                let known = image === measuredImage ? frame : nil
                let measured = await Task.detached(priority: .userInitiated) { () -> (ScopeFrame, [Result])? in
                    guard let frame = known ?? Self.sample(image) else { return nil }
                    return (frame, request.options.map { options in
                        let trace = Scopes.trace(frame, options)
                        return Result(options: options, trace: trace, picture: Self.picture(trace))
                    })
                }.value
                guard request.session == session else { continue }
                guard let measured else { clear(); continue }
                measuredImage = image
                frame = measured.0
                results = measured.1
            }
            isMeasuring = false
        }
    }

    private func clear() {
        measuredImage = nil
        frame = nil
        results = []
    }

    /// The preview is 8-bit sRGB or Display P3 already; this only picks pixels, without blending them.
    nonisolated static func sample(_ image: CGImage) -> ScopeFrame? {
        let scale = min(1, 1280 / Double(max(image.width, image.height)))
        let width = max(1, Int(Double(image.width) * scale)), height = max(1, Int(Double(image.height) * scale))
        let isSRGB = image.colorSpace?.name == CGColorSpace.sRGB
        guard let space = CGColorSpace(name: isSRGB ? CGColorSpace.sRGB : CGColorSpace.displayP3) else { return nil }
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let isDrawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            ) else { return false }
            context.interpolationQuality = .none
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return isDrawn ? ScopeFrame(width: width, height: height, pixels: pixels, space: isSRGB ? .sRGB : .displayP3) : nil
    }

    nonisolated private static func picture(_ trace: ScopeTrace) -> CGImage? {
        guard !trace.pixels.isEmpty, let provider = CGDataProvider(data: Data(trace.pixels) as CFData),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGImage(width: trace.width, height: trace.height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: trace.width * 4, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
