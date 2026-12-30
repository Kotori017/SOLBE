import CoreFoundation
import CoreGraphics
import Foundation
import ImageIO
import Metal
import UniformTypeIdentifiers

extension LensEmulationEngine {
    /// Encodes the `.rg16Float` (signed CoC mm, depth m) map as a 16-bit grayscale PNG of inverse depth
    /// (white = near, black = far; 1st..99th percentile stretched). Box-averaged by an integer factor so the
    /// long edge stays within `maxLongEdge`; the near/far distances of the stretch go into the PNG description.
    nonisolated static func encodeDepthMapPNG(fromCoCDepth texture: MTLTexture, maxLongEdge: Int = 4032) throws -> Data {
        let w = texture.width
        let h = texture.height
        guard w > 0, h > 0 else {
            throw LensEmulationError.allocationFailed("empty depth texture")
        }
        let factor = max(1, Int((Double(max(w, h)) / Double(maxLongEdge)).rounded(.up)))
        let ow = max(1, w / factor)
        let oh = max(1, h / factor)

        // Inverse depth (1/m), box-averaged; read `factor` rows at a time to avoid a full-size CPU copy.
        var inv = [Float](repeating: 0, count: ow * oh)
        var strip = [Float16](repeating: 0, count: w * 2 * factor)
        for oy in 0..<oh {
            strip.withUnsafeMutableBytes { raw in
                texture.getBytes(
                    raw.baseAddress!,
                    bytesPerRow: w * 2 * MemoryLayout<Float16>.stride,
                    from: MTLRegionMake2D(0, oy * factor, w, factor),
                    mipmapLevel: 0
                )
            }
            for ox in 0..<ow {
                var sum: Float = 0
                var n: Float = 0
                for dy in 0..<factor {
                    let rowBase = dy * w
                    for dx in 0..<factor {
                        let d = Float(strip[(rowBase + ox * factor + dx) * 2 + 1])
                        if d.isFinite && d > 0.02 {
                            sum += 1 / d
                            n += 1
                        }
                    }
                }
                inv[oy * ow + ox] = n > 0 ? sum / n : 0
            }
        }

        let step = max(1, inv.count / 65_536)
        var samples: [Float] = []
        samples.reserveCapacity(inv.count / step + 1)
        var i = 0
        while i < inv.count {
            if inv[i] > 0 { samples.append(inv[i]) }
            i += step
        }
        samples.sort()
        var lo: Float = 0.05
        var hi: Float = 4
        if samples.count >= 10 {
            lo = samples[Int(Double(samples.count - 1) * 0.01)]
            hi = max(samples[Int(Double(samples.count - 1) * 0.99)], lo * 1.05 + 1e-4)
        }
        let scale = 65_535 / (hi - lo)
        var pixels = [UInt16](repeating: 0, count: ow * oh)
        for k in 0..<pixels.count {
            let v = (inv[k] - lo) * scale
            pixels[k] = UInt16(min(max(v, 0), 65_535).rounded()).bigEndian
        }

        guard let provider = CGDataProvider(data: Data(bytes: pixels, count: pixels.count * 2) as CFData),
              let gray = CGColorSpace(name: CGColorSpace.genericGrayGamma2_2),
              let image = CGImage(
                width: ow,
                height: oh,
                bitsPerComponent: 16,
                bitsPerPixel: 16,
                bytesPerRow: ow * 2,
                space: gray,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue | CGBitmapInfo.byteOrder16Big.rawValue),
                provider: provider,
                decode: nil,
                shouldInterpolate: false,
                intent: .defaultIntent
              ) else {
            throw LensEmulationError.allocationFailed("depth map image \(ow)x\(oh)")
        }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else {
            throw LensEmulationError.allocationFailed("depth map PNG encoder")
        }
        let description = String(
            format: "SOLBE depth map: inverse depth, white = near (%.2f m), black = far (%.2f m)",
            1 / hi, 1 / lo
        )
        let props: [CFString: Any] = [
            kCGImagePropertyPNGDictionary: [kCGImagePropertyPNGDescription: description]
        ]
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            throw LensEmulationError.allocationFailed("depth map PNG encode")
        }
        return out as Data
    }
}
