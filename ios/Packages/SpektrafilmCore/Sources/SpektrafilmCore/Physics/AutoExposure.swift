import Foundation
import simd

/// Autoexposure metering matching `spektrafilm.utils.autoexposure`.
public enum AutoExposure {
    public static func measureAutoExposureEV(image: ImageBuffer, params: RuntimePhotoParams) -> Double {
        guard image.width > 0, image.height > 0, image.channels >= 3 else { return 0 }
        return measureAutoExposureEV(
            image: makeAutoExposureProxy(image: image, maxSize: 256),
            colorSpace: params.io.inputColorSpace,
            applyCCTFDecoding: params.io.inputCCTFDecoding,
            method: params.camera.autoExposureMethod
        )
    }

    private static func makeAutoExposureProxy(image: ImageBuffer, maxSize: Int) -> DoubleImage {
        let maxDim = max(image.width, image.height)
        if maxDim <= maxSize, image.channels == 3 {
            return DoubleImage(imageBuffer: image)
        }
        let scale = min(1, Double(maxSize) / Double(maxDim))
        let newW = max(1, Int((Double(image.width) * scale).rounded()))
        let newH = max(1, Int((Double(image.height) * scale).rounded()))
        var out = [Double](repeating: 0.0, count: newW * newH * 3)
        for y in 0..<newH {
            let sy = min(image.height - 1, max(0, Int(((Double(y) + 0.5) / scale).rounded(.down))))
            for x in 0..<newW {
                let sx = min(image.width - 1, max(0, Int(((Double(x) + 0.5) / scale).rounded(.down))))
                let sIdx = (sy * image.width + sx) * image.channels
                let dIdx = (y * newW + x) * 3
                out[dIdx] = Double(image.data[sIdx])
                out[dIdx + 1] = Double(image.data[sIdx + 1])
                out[dIdx + 2] = Double(image.data[sIdx + 2])
            }
        }
        return DoubleImage(width: newW, height: newH, channels: 3, data: out)
    }

    private static func normalizedCoords(width: Int, height: Int) -> (xs: [Double], ys: [Double]) {
        let maxDim = Double(max(height, width))
        let normH = Double(height) / maxDim
        let normW = Double(width) / maxDim
        let xs = (0..<width).map { (Double($0) / Double(width) - 0.5) * normW }
        let ys = (0..<height).map { (Double($0) / Double(height) - 0.5) * normH }
        return (xs, ys)
    }

    public static func measureAutoExposureEV(
        image: DoubleImage,
        colorSpace: String = "sRGB",
        applyCCTFDecoding: Bool = true,
        method: String = "center_weighted"
    ) -> Double {
        let w = image.width
        let h = image.height
        let n = image.pixelCount
        guard w > 0, h > 0, n > 0 else { return 0.0 }

        let rgbToXYZ = ColorSpace.rgbToXYZMatrix(colorSpace: colorSpace)
        let rowY = rgbToXYZ.r1

        var yBuf = [Double](repeating: 0.0, count: n)
        for p in 0..<n {
            let idx = p * 3
            var r = image.data[idx]
            var g = image.data[idx + 1]
            var b = image.data[idx + 2]
            if applyCCTFDecoding {
                (r, g, b) = CCTF.decodeRGB(r, g, b, colorSpace: colorSpace)
            }
            yBuf[p] = simd_dot(rowY, SIMD3(r, g, b))
        }

        let exposure: Double
        switch method {
        case "average":
            var sum = 0.0
            for v in yBuf { sum += v }
            exposure = (sum / Double(n)) / 0.184

        case "median":
            let sorted = yBuf.sorted()
            let med: Double
            if n % 2 == 1 {
                med = sorted[n / 2]
            } else {
                med = 0.5 * (sorted[n / 2 - 1] + sorted[n / 2])
            }
            exposure = med / 0.184

        case "center_weighted":
            let (xs, ys) = normalizedCoords(width: w, height: h)
            let twoSigma2 = 2.0 * 0.2 * 0.2
            var weightedSum = 0.0
            var weightTotal = 0.0
            for row in 0..<h {
                let y2 = ys[row] * ys[row]
                let rowOff = row * w
                for col in 0..<w {
                    let wt = exp(-(xs[col] * xs[col] + y2) / twoSigma2)
                    weightedSum += yBuf[rowOff + col] * wt
                    weightTotal += wt
                }
            }
            exposure = (weightedSum / weightTotal) / 0.184

        case "partial":
            let (xs, ys) = normalizedCoords(width: w, height: h)
            var sum = 0.0
            var count = 0
            var totalSum = 0.0
            for row in 0..<h {
                let y2 = ys[row] * ys[row]
                let rowOff = row * w
                for col in 0..<w {
                    let yVal = yBuf[rowOff + col]
                    totalSum += yVal
                    if sqrt(xs[col] * xs[col] + y2) < 0.15 {
                        sum += yVal
                        count += 1
                    }
                }
            }
            let meanVal = count > 0 ? (sum / Double(count)) : (totalSum / Double(n))
            exposure = meanVal / 0.184

        case "matrix":
            let nRows = 5, nCols = 5
            let cellH = h / nRows
            let cellW = w / nCols
            var zoneMeans: [Double] = []
            var zoneWeights: [Double] = []
            let invSqrt2 = 1.0 / sqrt(2.0)
            for r in 0..<nRows {
                let rStart = r * cellH
                let rEnd = (r + 1) * cellH
                for c in 0..<nCols {
                    let cStart = c * cellW
                    let cEnd = (c + 1) * cellW
                    let count = (rEnd - rStart) * (cEnd - cStart)
                    if count == 0 { continue }
                    var sum = 0.0
                    for rr in rStart..<rEnd {
                        let off = rr * w
                        for cc in cStart..<cEnd {
                            sum += yBuf[off + cc]
                        }
                    }
                    zoneMeans.append(sum / Double(count))
                    let dy = (Double(r) - 2.0) / 2.0
                    let dx = (Double(c) - 2.0) / 2.0
                    let dist = sqrt(dx * dx + dy * dy) * invSqrt2
                    zoneWeights.append(0.5 * (1.0 + cos(Double.pi * dist)))
                }
            }
            let wSum = zoneWeights.reduce(0.0, +)
            var dot = 0.0
            if wSum > 0.0 {
                for i in 0..<zoneMeans.count {
                    dot += (zoneWeights[i] / wSum) * zoneMeans[i]
                }
            }
            exposure = dot / 0.184

        case "multi_zone":
            let (xs, ys) = normalizedCoords(width: w, height: h)
            let bounds: [(Double, Double, Double)] = [
                (0.00, 0.05, 0.50),
                (0.05, 0.25, 0.30),
                (0.25, 0.50, 0.20),
            ]
            var ringSums = [0.0, 0.0, 0.0]
            var ringCounts = [0, 0, 0]
            var totalSum = 0.0
            for row in 0..<h {
                let y2 = ys[row] * ys[row]
                let rowOff = row * w
                for col in 0..<w {
                    let r = sqrt(xs[col] * xs[col] + y2)
                    let yVal = yBuf[rowOff + col]
                    totalSum += yVal
                    for b in 0..<3 {
                        if r >= bounds[b].0 && r < bounds[b].1 {
                            ringSums[b] += yVal
                            ringCounts[b] += 1
                        }
                    }
                }
            }
            var weightedSum = 0.0
            var weightTotal = 0.0
            for b in 0..<3 where ringCounts[b] > 0 {
                weightedSum += bounds[b].2 * (ringSums[b] / Double(ringCounts[b]))
                weightTotal += bounds[b].2
            }
            let val = weightTotal > 0.0 ? (weightedSum / weightTotal) : (totalSum / Double(n))
            exposure = val / 0.184

        case "highlight_weighted":
            var sumYW = 0.0
            var totalW = 0.0
            var sumY = 0.0
            for v in yBuf {
                let w2 = v * v
                sumYW += v * w2
                totalW += w2
                sumY += v
            }
            let val = totalW < 1e-12 ? (sumY / Double(n)) : (sumYW / totalW)
            exposure = val / 0.184

        default:
            exposure = 1.0
        }

        let ev = -log2(exposure)
        if ev.isInfinite || ev.isNaN {
            return 0.0
        }
        return ev
    }
}
