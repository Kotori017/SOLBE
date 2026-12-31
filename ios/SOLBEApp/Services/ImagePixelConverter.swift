import CoreGraphics
import Foundation
import SpektrafilmCore
#if canImport(UIKit)
import UIKit
#endif

internal enum ImagePixelConverter {
    @inline(__always)
    static func clampToByte(_ v: Float) -> UInt8 {
        guard v.isFinite else { return 0 }
        let c = min(max(v, 0.0), 1.0)
        return UInt8(c * 255.0 + 0.5)
    }

    /// Converts a decoded or bokeh-processed `ImageBuffer` directly into display-encoded `targetColorSpace`
    /// (`sRGB` or `Display P3`) when Spektrafilm simulation is bypassed (`None`).
    static func convertBufferForBypassDisplay(
        buffer: ImageBuffer,
        sourceColorSpace: String,
        isSourceCCTFEncoded: Bool,
        targetColorSpace: String
    ) -> ImageBuffer {
        guard !buffer.isEmpty, buffer.channels >= 3 else { return buffer }
        let width = buffer.width
        let height = buffer.height
        let count = width * height
        let channels = buffer.channels

        let needsSpaceConvert = (sourceColorSpace != targetColorSpace)
        let mat = needsSpaceConvert
            ? ColorSpace.rgbToRGBMatrix(from: sourceColorSpace, to: targetColorSpace)
            : Mat3x3.identity
        let m00 = Float(mat.r0.x), m01 = Float(mat.r0.y), m02 = Float(mat.r0.z)
        let m10 = Float(mat.r1.x), m11 = Float(mat.r1.y), m12 = Float(mat.r1.z)
        let m20 = Float(mat.r2.x), m21 = Float(mat.r2.y), m22 = Float(mat.r2.z)
        let srcCCTF = FastCCTFKind(colorSpaceName: sourceColorSpace)
        let dstCCTF = FastCCTFKind(colorSpaceName: targetColorSpace)

        let out = [Float](unsafeUninitializedCapacity: count * 3) { dst, initializedCount in
            guard let rawDst = dst.baseAddress else {
                initializedCount = 0
                return
            }
            nonisolated(unsafe) let dBase = rawDst
            buffer.data.withUnsafeBufferPointer { src in
                guard let rawSrc = src.baseAddress else { return }
                nonisolated(unsafe) let sBase = rawSrc
                DispatchQueue.concurrentPerform(iterations: height) { y in
                    let rowPixelOffset = y * width
                    for x in 0..<width {
                        let i = rowPixelOffset + x
                        let si = i * channels
                        let di = i * 3
                        var r = sBase[si]
                        var g = sBase[si + 1]
                        var b = sBase[si + 2]
                        if isSourceCCTFEncoded {
                            if needsSpaceConvert {
                                r = srcCCTF.decode(r)
                                g = srcCCTF.decode(g)
                                b = srcCCTF.decode(b)
                                let lr = m00 * r + m01 * g + m02 * b
                                let lg = m10 * r + m11 * g + m12 * b
                                let lb = m20 * r + m21 * g + m22 * b
                                r = dstCCTF.encode(lr)
                                g = dstCCTF.encode(lg)
                                b = dstCCTF.encode(lb)
                            }
                        } else {
                            if needsSpaceConvert {
                                let lr = m00 * r + m01 * g + m02 * b
                                let lg = m10 * r + m11 * g + m12 * b
                                let lb = m20 * r + m21 * g + m22 * b
                                r = dstCCTF.encode(lr)
                                g = dstCCTF.encode(lg)
                                b = dstCCTF.encode(lb)
                            } else {
                                r = dstCCTF.encode(r)
                                g = dstCCTF.encode(g)
                                b = dstCCTF.encode(b)
                            }
                        }
                        dBase[di]     = r.isFinite ? min(max(r, 0.0), 1.0) : 0.0
                        dBase[di + 1] = g.isFinite ? min(max(g, 0.0), 1.0) : 0.0
                        dBase[di + 2] = b.isFinite ? min(max(b, 0.0), 1.0) : 0.0
                    }
                }
            }
            initializedCount = count * 3
        }
        return ImageBuffer(width: width, height: height, channels: 3, data: out)
    }

    static func makePreviewUIImage(
        from buffer: ImageBuffer,
        colorSpaceName: String,
        isCCTFEncoded: Bool
    ) -> UIImage? {
        guard !buffer.isEmpty, buffer.channels >= 3 else { return nil }
        let width = buffer.width
        let height = buffer.height
        let channels = buffer.channels

        let displayTargetName: String
        let cgColorSpace: CGColorSpace
        if colorSpaceName == "sRGB" {
            displayTargetName = "sRGB"
            cgColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        } else {
            displayTargetName = "Display P3"
            cgColorSpace = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpace(name: CGColorSpace.sRGB)!
        }

        let needsSpaceConvert = (colorSpaceName != displayTargetName)
        let mat = needsSpaceConvert
            ? ColorSpace.rgbToRGBMatrix(from: colorSpaceName, to: displayTargetName)
            : Mat3x3.identity

        let m00 = Float(mat.r0.x), m01 = Float(mat.r0.y), m02 = Float(mat.r0.z)
        let m10 = Float(mat.r1.x), m11 = Float(mat.r1.y), m12 = Float(mat.r1.z)
        let m20 = Float(mat.r2.x), m21 = Float(mat.r2.y), m22 = Float(mat.r2.z)
        let srcCCTF = FastCCTFKind(colorSpaceName: colorSpaceName)

        let bytesPerRow = width * 4
        guard let outData = NSMutableData(length: height * bytesPerRow) else { return nil }
        nonisolated(unsafe) let dBase = outData.mutableBytes.assumingMemoryBound(to: UInt8.self)

        buffer.data.withUnsafeBufferPointer { src in
            guard let rawSrc = src.baseAddress else { return }
            nonisolated(unsafe) let sBase = rawSrc
            DispatchQueue.concurrentPerform(iterations: height) { y in
                let rowPixelOffset = y * width
                if needsSpaceConvert {
                    if isCCTFEncoded {
                        for x in 0..<width {
                            let i = rowPixelOffset + x
                            let sIdx = i * channels
                            let dIdx = i * 4
                            let r = srcCCTF.decode(sBase[sIdx])
                            let g = srcCCTF.decode(sBase[sIdx + 1])
                            let b = srcCCTF.decode(sBase[sIdx + 2])
                            dBase[dIdx]     = clampToByte(FastCCTFKind.encodeSRGB(m00 * r + m01 * g + m02 * b))
                            dBase[dIdx + 1] = clampToByte(FastCCTFKind.encodeSRGB(m10 * r + m11 * g + m12 * b))
                            dBase[dIdx + 2] = clampToByte(FastCCTFKind.encodeSRGB(m20 * r + m21 * g + m22 * b))
                            dBase[dIdx + 3] = 255
                        }
                    } else {
                        for x in 0..<width {
                            let i = rowPixelOffset + x
                            let sIdx = i * channels
                            let dIdx = i * 4
                            let r = sBase[sIdx]
                            let g = sBase[sIdx + 1]
                            let b = sBase[sIdx + 2]
                            dBase[dIdx]     = clampToByte(FastCCTFKind.encodeSRGB(m00 * r + m01 * g + m02 * b))
                            dBase[dIdx + 1] = clampToByte(FastCCTFKind.encodeSRGB(m10 * r + m11 * g + m12 * b))
                            dBase[dIdx + 2] = clampToByte(FastCCTFKind.encodeSRGB(m20 * r + m21 * g + m22 * b))
                            dBase[dIdx + 3] = 255
                        }
                    }
                } else if !isCCTFEncoded {
                    for x in 0..<width {
                        let i = rowPixelOffset + x
                        let sIdx = i * channels
                        let dIdx = i * 4
                        dBase[dIdx]     = clampToByte(FastCCTFKind.encodeSRGB(sBase[sIdx]))
                        dBase[dIdx + 1] = clampToByte(FastCCTFKind.encodeSRGB(sBase[sIdx + 1]))
                        dBase[dIdx + 2] = clampToByte(FastCCTFKind.encodeSRGB(sBase[sIdx + 2]))
                        dBase[dIdx + 3] = 255
                    }
                } else {
                    for x in 0..<width {
                        let i = rowPixelOffset + x
                        let sIdx = i * channels
                        let dIdx = i * 4
                        dBase[dIdx]     = clampToByte(sBase[sIdx])
                        dBase[dIdx + 1] = clampToByte(sBase[sIdx + 1])
                        dBase[dIdx + 2] = clampToByte(sBase[sIdx + 2])
                        dBase[dIdx + 3] = 255
                    }
                }
            }
        }

        guard let provider = CGDataProvider(data: outData as CFData) else { return nil }
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue)
            .union(.byteOrder32Big)
        guard let cgImage = CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: bytesPerRow,
            space: cgColorSpace,
            bitmapInfo: bitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        ) else {
            return nil
        }
        return UIImage(cgImage: cgImage)
    }

    static func computeHistogram(
        from buffer: ImageBuffer,
        colorSpaceName: String,
        isCCTFEncoded: Bool
    ) -> RGBHistogramData {
        guard !buffer.isEmpty, buffer.channels >= 3 else { return .empty }
        var rBins = [Int](repeating: 0, count: 256)
        var gBins = [Int](repeating: 0, count: 256)
        var bBins = [Int](repeating: 0, count: 256)

        let count = buffer.pixelCount
        let channels = buffer.channels
        let step = max(1, count / 120_000)
        let cctf = FastCCTFKind(colorSpaceName: colorSpaceName)

        buffer.data.withUnsafeBufferPointer { src in
            guard let s = src.baseAddress else { return }
            var i = 0
            while i < count {
                let idx = i * channels
                var r = s[idx]
                var g = s[idx + 1]
                var b = s[idx + 2]
                if !isCCTFEncoded {
                    r = cctf.encode(r)
                    g = cctf.encode(g)
                    b = cctf.encode(b)
                }
                rBins[Int(clampToByte(r))] += 1
                gBins[Int(clampToByte(g))] += 1
                bBins[Int(clampToByte(b))] += 1
                i += step
            }
        }

        let maxCount = max(1, max(rBins.max() ?? 1, max(gBins.max() ?? 1, bBins.max() ?? 1)))
        let inv = 1.0 / Float(maxCount)
        return RGBHistogramData(
            red: rBins.map { Float($0) * inv },
            green: gBins.map { Float($0) * inv },
            blue: bBins.map { Float($0) * inv }
        )
    }

    static func computeHistogram(from cgImage: CGImage) -> RGBHistogramData {
        guard let cfData = cgImage.dataProvider?.data,
              let ptr = CFDataGetBytePtr(cfData) else {
            return .empty
        }
        let byteLen = CFDataGetLength(cfData)
        let bpp = cgImage.bitsPerPixel / 8
        guard bpp >= 3 else { return .empty }
        let pixelCount = byteLen / bpp
        guard pixelCount > 0 else { return .empty }

        var rBins = [Int](repeating: 0, count: 256)
        var gBins = [Int](repeating: 0, count: 256)
        var bBins = [Int](repeating: 0, count: 256)
        let step = max(1, pixelCount / 120_000)

        var i = 0
        while i < pixelCount {
            let off = i * bpp
            rBins[Int(ptr[off])] += 1
            gBins[Int(ptr[off + 1])] += 1
            bBins[Int(ptr[off + 2])] += 1
            i += step
        }

        let maxCount = max(1, max(rBins.max() ?? 1, max(gBins.max() ?? 1, bBins.max() ?? 1)))
        let inv = 1.0 / Float(maxCount)
        return RGBHistogramData(
            red: rBins.map { Float($0) * inv },
            green: gBins.map { Float($0) * inv },
            blue: bBins.map { Float($0) * inv }
        )
    }
}

internal enum FastCCTFKind {
    case srgb
    case proPhoto
    case bt2020
    case linear

    init(colorSpaceName: String) {
        switch colorSpaceName {
        case "sRGB", "Display P3":
            self = .srgb
        case "ProPhoto RGB":
            self = .proPhoto
        case "ITU-R BT.2020":
            self = .bt2020
        case "ACES2065-1", "ACEScg":
            self = .linear
        default:
            self = .srgb
        }
    }

    @inline(__always)
    private static func spowf(_ a: Float, _ p: Float) -> Float {
        if a == 0 { return 0 }
        return a > 0 ? powf(a, p) : -powf(-a, p)
    }

    @inline(__always)
    static func encodeSRGB(_ x: Float) -> Float {
        if x <= 0.0031308 {
            return x * 12.92
        }
        return 1.055 * spowf(x, 1.0 / 2.4) - 0.055
    }

    @inline(__always)
    func encode(_ x: Float) -> Float {
        switch self {
        case .srgb:
            return Self.encodeSRGB(x)
        case .proPhoto:
            return x < 0.001953125 ? x * 16.0 : Self.spowf(x, 1.0 / 1.8)
        case .bt2020:
            return x < 0.018 ? x * 4.5 : 1.099 * Self.spowf(x, 0.45) - 0.099
        case .linear:
            return x
        }
    }

    @inline(__always)
    func decode(_ x: Float) -> Float {
        switch self {
        case .srgb:
            return x <= 0.040449936 ? x / 12.92 : Self.spowf((x + 0.055) / 1.055, 2.4)
        case .proPhoto:
            return x < 0.03125 ? x / 16.0 : Self.spowf(x, 1.8)
        case .bt2020:
            return x < 0.081242858 ? x / 4.5 : Self.spowf((x + 0.099) / 1.099, 1.0 / 0.45)
        case .linear:
            return x
        }
    }
}
