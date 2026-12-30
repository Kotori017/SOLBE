import Foundation

/// Crop & resize operations matching `spektrafilm.runtime.services.resize` and `crop_resize.py`.
public final class ResizingService {
    private let io: IOParams
    public let filmFormatMM: Double
    public private(set) var pixelSizeUM: Double = 10.0

    public init(io: IOParams, filmFormatMM: Double) {
        self.io = io
        self.filmFormatMM = filmFormatMM
    }

    public func cropAndRescale(_ image: DoubleImage) -> DoubleImage {
        let maxSide = Double(max(image.height, image.width))
        pixelSizeUM = filmFormatMM * 1000.0 / max(maxSide, 1.0)

        var current = image
        if io.crop {
            current = Self.cropImage(current, center: io.cropCenter, size: io.cropSize)
        }
        if io.upscaleFactor != 1.0 && io.upscaleFactor > 0.0 {
            pixelSizeUM /= io.upscaleFactor
            current = Self.rescaleBicubic(current, scaleFactor: io.upscaleFactor)
        }
        return current
    }

    public func smallPreview(_ image: DoubleImage, maxSize: Int = 256) -> DoubleImage {
        let maxSide = max(image.height, image.width)
        guard maxSide > maxSize else { return image }
        let scale = Double(maxSize) / Double(maxSide)
        return Self.rescaleNearest(image, scaleFactor: scale)
    }

    public static func cropImage(
        _ image: DoubleImage,
        center: SIMD2<Double> = SIMD2(0.5, 0.5),
        size: SIMD2<Double> = SIMD2(0.1, 0.1)
    ) -> DoubleImage {
        let h = image.height
        let w = image.width
        let maxDim = Double(max(h, w))
        // center is (x, y) -> flip to (row, col)
        let cnY = (Double(h) * center.y).rounded()
        let cnX = (Double(w) * center.x).rounded()
        let szY = Int((maxDim * size.y).rounded())
        let szX = Int((maxDim * size.x).rounded())
        var y0 = Int((cnY - Double(szY) * 0.5).rounded())
        var x0 = Int((cnX - Double(szX) * 0.5).rounded())
        y0 = max(0, min(y0, max(0, h - szY)))
        x0 = max(0, min(x0, max(0, w - szX)))
        let outH = min(max(szY, 1), h - y0)
        let outW = min(max(szX, 1), w - x0)

        var out = [Double](repeating: 0.0, count: outH * outW * 3)
        for row in 0..<outH {
            let srcOff = ((y0 + row) * w + x0) * 3
            let dstOff = row * outW * 3
            for i in 0..<(outW * 3) {
                out[dstOff + i] = image.data[srcOff + i]
            }
        }
        return DoubleImage(width: outW, height: outH, channels: 3, data: out)
    }

    public static func rescaleNearest(_ image: DoubleImage, scaleFactor: Double) -> DoubleImage {
        let newW = max(1, Int((Double(image.width) * scaleFactor).rounded()))
        let newH = max(1, Int((Double(image.height) * scaleFactor).rounded()))
        var out = [Double](repeating: 0.0, count: newW * newH * 3)
        for y in 0..<newH {
            let sy = min(image.height - 1, max(0, Int(((Double(y) + 0.5) / scaleFactor).rounded(.down))))
            for x in 0..<newW {
                let sx = min(image.width - 1, max(0, Int(((Double(x) + 0.5) / scaleFactor).rounded(.down))))
                let sIdx = (sy * image.width + sx) * 3
                let dIdx = (y * newW + x) * 3
                out[dIdx] = image.data[sIdx]
                out[dIdx + 1] = image.data[sIdx + 1]
                out[dIdx + 2] = image.data[sIdx + 2]
            }
        }
        return DoubleImage(width: newW, height: newH, channels: 3, data: out)
    }

    private static func catmullRomWeight(_ t: Double) -> Double {
        let x = abs(t)
        if x <= 1.0 {
            return 1.5 * x * x * x - 2.5 * x * x + 1.0
        } else if x < 2.0 {
            return -0.5 * x * x * x + 2.5 * x * x - 4.0 * x + 2.0
        }
        return 0.0
    }

    public static func rescaleBicubic(_ image: DoubleImage, scaleFactor: Double) -> DoubleImage {
        let newW = max(1, Int((Double(image.width) * scaleFactor).rounded()))
        let newH = max(1, Int((Double(image.height) * scaleFactor).rounded()))
        var out = [Double](repeating: 0.0, count: newW * newH * 3)
        let w = image.width
        let h = image.height

        for y in 0..<newH {
            let fy = (Double(y) + 0.5) * Double(h) / Double(newH) - 0.5
            let iy = Int(floor(fy))
            let ty = fy - Double(iy)
            for x in 0..<newW {
                let fx = (Double(x) + 0.5) * Double(w) / Double(newW) - 0.5
                let ix = Int(floor(fx))
                let tx = fx - Double(ix)

                var acc = SIMD3<Double>(0.0, 0.0, 0.0)
                var wSum = 0.0
                for dy in -1...2 {
                    let sy = min(max(iy + dy, 0), h - 1)
                    let wy = catmullRomWeight(ty - Double(dy))
                    for dx in -1...2 {
                        let sx = min(max(ix + dx, 0), w - 1)
                        let wx = catmullRomWeight(tx - Double(dx))
                        let wt = wx * wy
                        wSum += wt
                        let sIdx = (sy * w + sx) * 3
                        acc.x += wt * image.data[sIdx]
                        acc.y += wt * image.data[sIdx + 1]
                        acc.z += wt * image.data[sIdx + 2]
                    }
                }
                if wSum != 0.0 { acc /= wSum }
                let dIdx = (y * newW + x) * 3
                out[dIdx] = acc.x
                out[dIdx + 1] = acc.y
                out[dIdx + 2] = acc.z
            }
        }
        return DoubleImage(width: newW, height: newH, channels: 3, data: out)
    }
}
