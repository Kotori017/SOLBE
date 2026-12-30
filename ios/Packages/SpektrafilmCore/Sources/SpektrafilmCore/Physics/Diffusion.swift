import Accelerate
import Foundation
import simd

/// Spatial diffusion, Gaussian/exponential filtering, highlight boost, halation, unsharp mask, and optical diffusion filters.
/// Ports `spektrafilm.model.diffusion`, `spektrafilm.utils.fast_gaussian_filter`, and `spektrafilm.utils.numba_boost_hightlights`.
public enum Diffusion {

    // MARK: - Highlight Boost (numba_boost_hightlights.py)

    public static func boostHighlights(
        _ image: DoubleImage,
        boostEV: Double = 0.0,
        boostRange: Double = 0.1,
        protectEV: Double = 0.0,
        midgray: Double = 0.184
    ) -> DoubleImage {
        if boostEV == 0.0 { return image }
        var maxRaw = -Double.infinity
        for v in image.data {
            if v > maxRaw { maxRaw = v }
        }
        if maxRaw <= 0.0 || !maxRaw.isFinite {
            return DoubleImage(width: image.width, height: image.height, channels: image.channels, repeating: 0.0)
        }
        let rawX0 = min(max(midgray * pow(2.0, protectEV), 0.0), maxRaw)
        if rawX0 == maxRaw {
            return image
        }
        let a = pow(28.0, 1.0 - boostRange)
        let x0 = rawX0 / maxRaw
        let denom = exp(a * (1.0 - x0)) - a * (1.0 - x0) - 1.0
        guard denom > 0.0 else { return image }

        let k = (pow(2.0, boostEV) - 1.0) / denom
        let invMaxRaw = 1.0 / maxRaw
        let boostScale = k * maxRaw

        var out = image.data
        for i in 0..<out.count {
            let xv = out[i]
            if xv > rawX0 {
                let dx = (xv - rawX0) * invMaxRaw
                out[i] = xv + boostScale * (exp(a * dx) - a * dx - 1.0)
            }
        }
        return DoubleImage(width: image.width, height: image.height, channels: image.channels, data: out)
    }

    // MARK: - Fast Gaussian Filter (FIR + Young-van Vliet IIR)

    private static let smallSigmaMax = 14.0001

    @inline(__always)
    private static func reflectIndex(_ i: Int, _ n: Int) -> Int {
        if i >= 0 && i < n { return i }
        if i >= -n && i < 0 { return -i - 1 }
        if i >= n && i < 2 * n { return 2 * n - 1 - i }
        let period = 2 * n
        var r = i % period
        if r < 0 { r += period }
        if r >= n { r = period - 1 - r }
        return r
    }

    private static func gaussianKernel1D(sigma: Double, truncate: Double) -> ([Double], Int) {
        let radius = Int(truncate * sigma + 0.5)
        let size = 2 * radius + 1
        var kernel = [Double](repeating: 0.0, count: size)
        var total = 0.0
        for i in 0..<size {
            let x = Double(i - radius)
            let val = exp(-0.5 * (x / sigma) * (x / sigma))
            kernel[i] = val
            total += val
        }
        for i in 0..<size { kernel[i] /= total }
        return (kernel, radius)
    }

    private static func gaussianFilter2DSmall(_ plane: [Double], width w: Int, height h: Int, sigma: Double, truncate: Double) -> [Double] {
        if sigma <= 0.0 { return plane }
        let (kernel, radius) = gaussianKernel1D(sigma: sigma, truncate: truncate)
        if radius == 0 { return plane }
        let kLen = vDSP_Length(kernel.count)

        // Horizontal pass using vDSP_convD on reflect-padded rows
        var tmp = [Double](repeating: 0.0, count: h * w)
        var paddedRow = [Double](repeating: 0.0, count: w + 2 * radius)

        for y in 0..<h {
            let rowOff = y * w
            for j in 0..<radius {
                paddedRow[j] = plane[rowOff + reflectIndex(j - radius, w)]
            }
            for j in 0..<w {
                paddedRow[radius + j] = plane[rowOff + j]
            }
            for j in 0..<radius {
                paddedRow[radius + w + j] = plane[rowOff + reflectIndex(w + j, w)]
            }
            paddedRow.withUnsafeBufferPointer { padPtr in
                kernel.withUnsafeBufferPointer { kerPtr in
                    tmp.withUnsafeMutableBufferPointer { dstPtr in
                        vDSP_convD(padPtr.baseAddress!, 1, kerPtr.baseAddress!, 1, dstPtr.baseAddress! + rowOff, 1, vDSP_Length(w), kLen)
                    }
                }
            }
        }

        // Transpose tmp [h x w] -> [w x h] so vertical pass is also contiguous vDSP_convD
        var transposed = [Double](repeating: 0.0, count: w * h)
        vDSP_mtransD(tmp, 1, &transposed, 1, vDSP_Length(w), vDSP_Length(h))

        var outTransposed = [Double](repeating: 0.0, count: w * h)
        var paddedCol = [Double](repeating: 0.0, count: h + 2 * radius)
        for x in 0..<w {
            let colOff = x * h
            for i in 0..<radius {
                paddedCol[i] = transposed[colOff + reflectIndex(i - radius, h)]
            }
            for i in 0..<h {
                paddedCol[radius + i] = transposed[colOff + i]
            }
            for i in 0..<radius {
                paddedCol[radius + h + i] = transposed[colOff + reflectIndex(h + i, h)]
            }
            paddedCol.withUnsafeBufferPointer { padPtr in
                kernel.withUnsafeBufferPointer { kerPtr in
                    outTransposed.withUnsafeMutableBufferPointer { dstPtr in
                        vDSP_convD(padPtr.baseAddress!, 1, kerPtr.baseAddress!, 1, dstPtr.baseAddress! + colOff, 1, vDSP_Length(h), kLen)
                    }
                }
            }
        }

        var output = [Double](repeating: 0.0, count: h * w)
        vDSP_mtransD(outTransposed, 1, &output, 1, vDSP_Length(h), vDSP_Length(w))
        return output
    }

    private static func yvvCoeffs(sigma: Double) -> (B: Double, B1: Double, B2: Double, B3: Double) {
        let q: Double
        if sigma >= 2.5 {
            q = 0.98711 * sigma - 0.96330
        } else {
            q = 3.97156 - 4.14554 * sqrt(1.0 - 0.26891 * sigma)
        }
        let q2 = q * q
        let q3 = q2 * q
        let b0 = 1.57825 + 2.44413 * q + 1.4281 * q2 + 0.422205 * q3
        let b1 = 2.44413 * q + 2.85619 * q2 + 1.26661 * q3
        let b2 = -(1.4281 * q2 + 1.26661 * q3)
        let b3 = 0.422205 * q3
        let B = 1.0 - (b1 + b2 + b3) / b0
        return (B, b1 / b0, b2 / b0, b3 / b0)
    }

    private static func iir1DHorizontal(_ src: [Double], dst: inout [Double], width m: Int, height n: Int, B: Double, B1: Double, B2: Double, B3: Double) {
        for i in 0..<n {
            let off = i * m
            let x0 = src[off]
            var w1 = x0, w2 = x0, w3 = x0
            for j in 0..<m {
                let w = B * src[off + j] + B1 * w1 + B2 * w2 + B3 * w3
                dst[off + j] = w
                w3 = w2; w2 = w1; w1 = w
            }
            let xn = dst[off + m - 1]
            var y1 = xn, y2 = xn, y3 = xn
            for j in stride(from: m - 1, through: 0, by: -1) {
                let y = B * dst[off + j] + B1 * y1 + B2 * y2 + B3 * y3
                dst[off + j] = y
                y3 = y2; y2 = y1; y1 = y
            }
        }
    }

    private static func gaussianFilter2DLarge(_ plane: [Double], width w: Int, height h: Int, sigma: Double) -> [Double] {
        if sigma <= 0.0 { return plane }
        if sigma < 0.5 { return gaussianFilter2DSmall(plane, width: w, height: h, sigma: sigma, truncate: 3.0) }
        let (B, B1, B2, B3) = yvvCoeffs(sigma: sigma)
        var tmp = [Double](repeating: 0.0, count: h * w)
        iir1DHorizontal(plane, dst: &tmp, width: w, height: h, B: B, B1: B1, B2: B2, B3: B3)
        var transposed = [Double](repeating: 0.0, count: w * h)
        vDSP_mtransD(tmp, 1, &transposed, 1, vDSP_Length(w), vDSP_Length(h))
        var outTransposed = [Double](repeating: 0.0, count: w * h)
        iir1DHorizontal(transposed, dst: &outTransposed, width: h, height: w, B: B, B1: B1, B2: B2, B3: B3)
        var output = [Double](repeating: 0.0, count: h * w)
        vDSP_mtransD(outTransposed, 1, &output, 1, vDSP_Length(h), vDSP_Length(w))
        return output
    }

    public static func fastGaussianFilter2D(_ plane: [Double], width: Int, height: Int, sigma: Double, truncate: Double = 3.0) -> [Double] {
        if sigma <= 0.0 || width <= 0 || height <= 0 { return plane }
        if sigma > smallSigmaMax {
            return gaussianFilter2DLarge(plane, width: width, height: height, sigma: sigma)
        }
        return gaussianFilter2DSmall(plane, width: width, height: height, sigma: sigma, truncate: truncate)
    }

    public static func fastGaussianFilter(_ image: DoubleImage, sigma: SIMD3<Double>, truncate: Double = 3.0) -> DoubleImage {
        if sigma.x <= 0.0 && sigma.y <= 0.0 && sigma.z <= 0.0 { return image }
        let w = image.width
        let h = image.height
        let n = w * h
        let chCount = image.channels
        var out = image.data

        for ch in 0..<chCount {
            let s = ch < 3 ? sigma[ch] : sigma[0]
            if s <= 0.0 { continue }
            var plane = [Double](repeating: 0.0, count: n)
            for p in 0..<n { plane[p] = image.data[p * chCount + ch] }
            let filtered = fastGaussianFilter2D(plane, width: w, height: h, sigma: s, truncate: truncate)
            for p in 0..<n { out[p * chCount + ch] = filtered[p] }
        }
        return DoubleImage(width: w, height: h, channels: chCount, data: out)
    }

    public static func fastGaussianFilter(_ image: DoubleImage, sigma: Double, truncate: Double = 3.0) -> DoubleImage {
        fastGaussianFilter(image, sigma: SIMD3(sigma, sigma, sigma), truncate: truncate)
    }

    // MARK: - Fast Exponential Filter (Gaussian Mixture)

    private static let exponentialFits3: [(amplitude: Double, sigmaRatio: Double)] = [
        (0.1633, 0.5360),
        (0.6496, 1.5236),
        (0.1870, 2.7684),
    ]

    public static func fastExponentialFilter(_ image: DoubleImage, decayConstant: SIMD3<Double>, truncate: Double = 3.0) -> DoubleImage {
        var acc = [Double](repeating: 0.0, count: image.data.count)
        for (amp, ratio) in exponentialFits3 {
            let comp = fastGaussianFilter(image, sigma: decayConstant * ratio, truncate: truncate)
            for i in 0..<acc.count {
                acc[i] += amp * comp.data[i]
            }
        }
        return DoubleImage(width: image.width, height: image.height, channels: image.channels, data: acc)
    }

    // MARK: - Unsharp Mask & Blur Wrappers

    public static func applyUnsharpMask(_ image: DoubleImage, sigma: Double = 0.0, amount: Double = 0.0) -> DoubleImage {
        if sigma <= 0.0 || amount == 0.0 { return image }
        let blurred = fastGaussianFilter(image, sigma: sigma)
        var out = [Double](repeating: 0.0, count: image.data.count)
        for i in 0..<out.count {
            out[i] = image.data[i] + amount * (image.data[i] - blurred.data[i])
        }
        return DoubleImage(width: image.width, height: image.height, channels: image.channels, data: out)
    }

    public static func applyGaussianBlur(_ image: DoubleImage, sigma: Double) -> DoubleImage {
        sigma > 0.0 ? fastGaussianFilter(image, sigma: sigma) : image
    }

    public static func applyGaussianBlurUM(_ image: DoubleImage, sigmaUM: Double, pixelSizeUM: Double) -> DoubleImage {
        if sigmaUM <= 0.0 { return image }
        let sigma = sigmaUM / pixelSizeUM
        return sigma > 0.0 ? fastGaussianFilter(image, sigma: sigma) : image
    }

    // MARK: - Halation & In-Emulsion Scatter

    public static func applyHalationUM(_ image: DoubleImage, halation: HalationParams, pixelSizeUM: Double) -> DoubleImage {
        guard halation.active else { return image }
        var raw = image

        // 1. Scatter pass
        let sAmount = halation.scatterAmount
        let sScale = halation.scatterSpatialScale
        let ws = halation.scatterTailWeight
        let sigmaCPx = halation.scatterCoreUM * sScale / pixelSizeUM
        let lambdaTPx = halation.scatterTailUM * sScale / pixelSizeUM

        if sAmount > 0.0 && (sigmaCPx.x > 0.0 || sigmaCPx.y > 0.0 || sigmaCPx.z > 0.0 ||
                             lambdaTPx.x > 0.0 || lambdaTPx.y > 0.0 || lambdaTPx.z > 0.0) {
            let clampedSigmaC = SIMD3(max(sigmaCPx.x, 1e-6), max(sigmaCPx.y, 1e-6), max(sigmaCPx.z, 1e-6))
            let clampedLambdaT = SIMD3(max(lambdaTPx.x, 1e-6), max(lambdaTPx.y, 1e-6), max(lambdaTPx.z, 1e-6))
            let core = fastGaussianFilter(raw, sigma: clampedSigmaC)
            let tail = fastExponentialFilter(raw, decayConstant: clampedLambdaT)

            var out = [Double](repeating: 0.0, count: raw.data.count)
            let n = raw.pixelCount
            for p in 0..<n {
                let idx = p * 3
                for c in 0..<3 {
                    let scattered = (1.0 - ws[c]) * core.data[idx + c] + ws[c] * tail.data[idx + c]
                    out[idx + c] = (1.0 - sAmount) * raw.data[idx + c] + sAmount * scattered
                }
            }
            raw = DoubleImage(width: raw.width, height: raw.height, channels: 3, data: out)
        }

        // 2. Halation back-reflection N-bounce pass
        let hAmount = halation.halationAmount
        let hScale = halation.halationSpatialScale
        let aTot = halation.halationStrength * hAmount
        let sigmaHPx = halation.halationFirstSigmaUM * hScale / pixelSizeUM
        let nBounces = halation.halationNBounces
        let rho = halation.halationBounceDecay

        if nBounces >= 1 &&
           (aTot.x > 0.0 || aTot.y > 0.0 || aTot.z > 0.0) &&
           (sigmaHPx.x > 0.0 || sigmaHPx.y > 0.0 || sigmaHPx.z > 0.0) {
            var decay = (1...nBounces).map { pow(rho, Double($0 - 1)) }
            let decaySum = decay.reduce(0.0, +)
            for i in 0..<decay.count { decay[i] /= decaySum }

            var halationBlur = [Double](repeating: 0.0, count: raw.data.count)
            for k in 1...nBounces {
                let wk = decay[k - 1]
                let sk = sqrt(Double(k))
                let sigmaK = SIMD3(
                    max(sigmaHPx.x * sk, 1e-6),
                    max(sigmaHPx.y * sk, 1e-6),
                    max(sigmaHPx.z * sk, 1e-6)
                )
                let blurred = fastGaussianFilter(raw, sigma: sigmaK)
                for i in 0..<halationBlur.count {
                    halationBlur[i] += wk * blurred.data[i]
                }
            }

            var out = raw.data
            let n = raw.pixelCount
            for p in 0..<n {
                let idx = p * 3
                for c in 0..<3 {
                    var val = out[idx + c] + aTot[c] * halationBlur[idx + c]
                    if halation.halationRenormalize {
                        val /= (1.0 + aTot[c])
                    }
                    out[idx + c] = val
                }
            }
            raw = DoubleImage(width: raw.width, height: raw.height, channels: 3, data: out)
        }

        return raw
    }

    // MARK: - Optical Diffusion Filters (Glimmerglass, Black Pro-Mist, Pro-Mist, CineBloom)

    private struct GroupConfig {
        var lambdaUM: Double
        var spread: Double
        var nComponents: Int
        var alpha: Double
    }

    private struct FamilyShape {
        var core: GroupConfig
        var halo: GroupConfig
        var bloom: GroupConfig
        var wC: Double
        var wH: Double
        var wB: Double
        var haloWarmthBase: Double
    }

    private static let diffusionFilterShapes: [String: FamilyShape] = [
        "glimmerglass": FamilyShape(
            core: GroupConfig(lambdaUM: 10.0, spread: 1.5, nComponents: 2, alpha: 3.0),
            halo: GroupConfig(lambdaUM: 50.0, spread: 2.0, nComponents: 3, alpha: 3.0),
            bloom: GroupConfig(lambdaUM: 260.0, spread: 2.5, nComponents: 4, alpha: 3.2),
            wC: 0.60, wH: 0.30, wB: 0.10, haloWarmthBase: 0.0
        ),
        "black_pro_mist": FamilyShape(
            core: GroupConfig(lambdaUM: 16.0, spread: 1.5, nComponents: 2, alpha: 3.0),
            halo: GroupConfig(lambdaUM: 95.0, spread: 2.0, nComponents: 3, alpha: 3.0),
            bloom: GroupConfig(lambdaUM: 380.0, spread: 2.5, nComponents: 4, alpha: 3.5),
            wC: 0.40, wH: 0.47, wB: 0.13, haloWarmthBase: 0.65
        ),
        "pro_mist": FamilyShape(
            core: GroupConfig(lambdaUM: 14.0, spread: 1.5, nComponents: 2, alpha: 3.0),
            halo: GroupConfig(lambdaUM: 150.0, spread: 2.0, nComponents: 3, alpha: 3.0),
            bloom: GroupConfig(lambdaUM: 650.0, spread: 2.5, nComponents: 4, alpha: 2.9),
            wC: 0.28, wH: 0.42, wB: 0.30, haloWarmthBase: 0.40
        ),
        "cinebloom": FamilyShape(
            core: GroupConfig(lambdaUM: 20.0, spread: 1.5, nComponents: 2, alpha: 3.0),
            halo: GroupConfig(lambdaUM: 200.0, spread: 2.0, nComponents: 3, alpha: 3.0),
            bloom: GroupConfig(lambdaUM: 1000.0, spread: 2.5, nComponents: 4, alpha: 2.5),
            wC: 0.22, wH: 0.30, wB: 0.48, haloWarmthBase: 0.85
        ),
    ]

    private static let diffusionFamilyGain: [String: Double] = [
        "glimmerglass": 0.65,
        "black_pro_mist": 0.75,
        "pro_mist": 1.05,
        "cinebloom": 1.00,
    ]

    private static let strengthBreakpointsLog2 = [0.125, 0.25, 0.5, 1.0, 2.0].map { log2($0) }
    private static let strengthTotalFractions = [0.10, 0.20, 0.35, 0.55, 0.75]
    private static let haloChannelWarmthAxis = SIMD3(1.30, 0.15, -1.45)

    private static func strengthToScatter(_ strength: Double, family: String) -> Double {
        if strength <= 0.0 { return 0.0 }
        let logS = log2(max(strength, 1e-6))
        let baseTotal = FastInterp.interp1D(logS, xp: strengthBreakpointsLog2, fp: strengthTotalFractions)
        let gain = diffusionFamilyGain[family] ?? 1.0
        return min(max(baseTotal * gain, 0.0), 0.99)
    }

    private static func expandGroup(_ cfg: GroupConfig, isBloom: Bool) -> ([Double], [Double]) {
        let n = max(cfg.nComponents, 1)
        if n == 1 || cfg.spread <= 1.0 {
            return ([cfg.lambdaUM], [1.0])
        }
        let logLo = log(cfg.lambdaUM / cfg.spread)
        let logHi = log(cfg.lambdaUM * cfg.spread)
        let lambdas = (0..<n).map { exp(logLo + Double($0) * (logHi - logLo) / Double(n - 1)) }
        var weights: [Double]
        if isBloom {
            weights = lambdas.map { pow($0, 2.0 - cfg.alpha) }
        } else {
            weights = [Double](repeating: 1.0, count: n)
        }
        let sum = weights.reduce(0.0, +)
        weights = weights.map { $0 / sum }
        return (lambdas, weights)
    }

    private static func haloChannelWeights(_ weights: [Double], warmth: Double) -> [[Double]] {
        let n = weights.count
        if n < 2 {
            return [weights, weights, weights]
        }
        let w = min(max(warmth, -1.5), 1.5)
        var g = (0..<n).map { -1.0 + 2.0 * Double($0) / Double(n - 1) }
        let wSum = weights.reduce(0.0, +)
        let avg = zip(g, weights).reduce(0.0) { $0 + $1.0 * $1.1 } / wSum
        g = g.map { $0 - avg }

        var out: [[Double]] = []
        for c in 0..<3 {
            let axis = haloChannelWarmthAxis[c]
            let raw = (0..<n).map { max(weights[$0] * (1.0 + w * axis * g[$0]), 0.0) }
            let s = raw.reduce(0.0, +)
            if s > 0.0 {
                out.append(raw.map { $0 * (wSum / s) })
            } else {
                out.append(weights)
            }
        }
        return out
    }

    private static func resolveShape(_ params: DiffusionFilterParams) -> FamilyShape? {
        guard var base = diffusionFilterShapes[params.filterFamily] else { return nil }
        let wc = base.wC * max(params.coreIntensity, 0.0)
        let wh = base.wH * max(params.haloIntensity, 0.0)
        let wb = base.wB * max(params.bloomIntensity, 0.0)
        let total = wc + wh + wb
        if total > 0.0 {
            base.wC = wc / total
            base.wH = wh / total
            base.wB = wb / total
        }
        base.core.lambdaUM *= max(params.coreSize, 1e-6)
        base.halo.lambdaUM *= max(params.haloSize, 1e-6)
        base.bloom.lambdaUM *= max(params.bloomSize, 1e-6)
        return base
    }

    public struct DiffusionFilterComponent: Sendable {
        public let lambdaPx: Double
        public let weight: SIMD3<Double>
    }

    public struct ResolvedDiffusionFilterComponents: Sendable {
        public let scatterFraction: Double
        public let items: [DiffusionFilterComponent]
    }

    public static func resolveDiffusionFilterComponents(
        for params: DiffusionFilterParams,
        pixelSizeUM: Double
    ) -> ResolvedDiffusionFilterComponents? {
        guard params.active,
              params.strength > 0.0,
              params.spatialScale > 0.0,
              let shape = resolveShape(params) else {
            return nil
        }
        let ps = strengthToScatter(params.strength, family: params.filterFamily)
        guard ps > 0.0 else { return nil }

        let scale = max(params.spatialScale, 1e-6) / pixelSizeUM
        let (coreL, coreW) = expandGroup(shape.core, isBloom: false)
        let (haloL, haloW) = expandGroup(shape.halo, isBloom: false)
        let (bloomL, bloomW) = expandGroup(shape.bloom, isBloom: true)
        let haloChW = haloChannelWeights(haloW, warmth: shape.haloWarmthBase + params.haloWarmth)

        var items: [DiffusionFilterComponent] = []
        for (l, w) in zip(coreL, coreW) where shape.wC * w > 0.0 {
            items.append(DiffusionFilterComponent(lambdaPx: max(l * scale, 1e-6), weight: SIMD3(repeating: shape.wC * w)))
        }
        for k in 0..<haloL.count {
            let wVec = SIMD3(haloChW[0][k], haloChW[1][k], haloChW[2][k]) * shape.wH
            if max(wVec.x, max(wVec.y, wVec.z)) > 0.0 {
                items.append(DiffusionFilterComponent(lambdaPx: max(haloL[k] * scale, 1e-6), weight: wVec))
            }
        }
        for (l, w) in zip(bloomL, bloomW) where shape.wB * w > 0.0 {
            items.append(DiffusionFilterComponent(lambdaPx: max(l * scale, 1e-6), weight: SIMD3(repeating: shape.wB * w)))
        }
        return ResolvedDiffusionFilterComponents(scatterFraction: ps, items: items)
    }

    public static func applyDiffusionFilterUM(
        _ image: DoubleImage,
        diffusionFilter: DiffusionFilterParams,
        pixelSizeUM: Double
    ) -> DoubleImage {
        guard diffusionFilter.active,
              diffusionFilter.strength > 0.0,
              diffusionFilter.spatialScale > 0.0,
              let shape = resolveShape(diffusionFilter) else {
            return image
        }
        let ps = strengthToScatter(diffusionFilter.strength, family: diffusionFilter.filterFamily)
        guard ps > 0.0 else { return image }

        let bloomMaxLambdaPx = (shape.bloom.lambdaUM * shape.bloom.spread) * diffusionFilter.spatialScale / pixelSizeUM
        let maxHalf = max(min(image.height, image.width) / 2 - 1, 1)
        let radius = min(Int(ceil(max(8.0 * bloomMaxLambdaPx, 5.0))), maxHalf)
        let kSize = 2 * radius + 1

        let (coreLambdas, coreWeights) = expandGroup(shape.core, isBloom: false)
        let (haloLambdas, haloWeights) = expandGroup(shape.halo, isBloom: false)
        let (bloomLambdas, bloomWeights) = expandGroup(shape.bloom, isBloom: true)
        let effectiveWarmth = shape.haloWarmthBase + diffusionFilter.haloWarmth
        let haloPerCh = haloChannelWeights(haloWeights, warmth: effectiveWarmth)

        let scale = max(diffusionFilter.spatialScale, 1e-6) / pixelSizeUM
        let corePx = coreLambdas.map { max($0 * scale, 1e-6) }
        let haloPx = haloLambdas.map { max($0 * scale, 1e-6) }
        let bloomPx = bloomLambdas.map { max($0 * scale, 1e-6) }

        // Build per-channel 2D PSFs [3][kSize * kSize]
        var psfChannels = [[Double]](repeating: [Double](repeating: 0.0, count: kSize * kSize), count: 3)
        for dy in -radius...radius {
            let r2 = Double(dy * dy)
            let rowOff = (dy + radius) * kSize
            for dx in -radius...radius {
                let r = sqrt(r2 + Double(dx * dx))
                let idx = rowOff + (dx + radius)
                var coreVal = 0.0
                for (wk, lk) in zip(coreWeights, corePx) {
                    coreVal += wk * exp(-r / lk) / (2.0 * Double.pi * lk * lk)
                }
                var bloomVal = 0.0
                for (wk, lk) in zip(bloomWeights, bloomPx) {
                    bloomVal += wk * exp(-r / lk) / (2.0 * Double.pi * lk * lk)
                }
                let shared = shape.wC * coreVal + shape.wB * bloomVal
                for c in 0..<3 {
                    var haloVal = 0.0
                    for (wk, lk) in zip(haloPerCh[c], haloPx) {
                        haloVal += wk * exp(-r / lk) / (2.0 * Double.pi * lk * lk)
                    }
                    psfChannels[c][idx] = shared + shape.wH * haloVal
                }
            }
        }
        for c in 0..<3 {
            let sum = psfChannels[c].reduce(0.0, +)
            if sum > 0.0 {
                for i in 0..<psfChannels[c].count { psfChannels[c][i] /= sum }
            }
        }

        // 2D FFT convolution on reflect-padded plane per channel
        let w = image.width
        let h = image.height
        let pw = w + 2 * radius
        let ph = h + 2 * radius

        let linW = pw + kSize - 1
        let linH = ph + kSize - 1
        let log2W = vDSP_Length(ceil(log2(Double(linW))))
        let log2H = vDSP_Length(ceil(log2(Double(linH))))
        let fftW = 1 << Int(log2W)
        let fftH = 1 << Int(log2H)
        let fftCount = fftW * fftH
        let invScale = 1.0 / Double(fftCount)

        guard let fftSetup = vDSP_create_fftsetupD(max(log2W, log2H), FFTRadix(kFFTRadix2)) else {
            return image
        }
        defer { vDSP_destroy_fftsetupD(fftSetup) }

        var imgReal = [Double](repeating: 0.0, count: fftCount)
        var imgImag = [Double](repeating: 0.0, count: fftCount)
        var kerReal = [Double](repeating: 0.0, count: fftCount)
        var kerImag = [Double](repeating: 0.0, count: fftCount)

        var out = image.data
        for c in 0..<3 {
            imgReal.withUnsafeMutableBufferPointer { $0.initialize(repeating: 0.0) }
            imgImag.withUnsafeMutableBufferPointer { $0.initialize(repeating: 0.0) }
            kerReal.withUnsafeMutableBufferPointer { $0.initialize(repeating: 0.0) }
            kerImag.withUnsafeMutableBufferPointer { $0.initialize(repeating: 0.0) }

            // Fill reflect-padded channel
            for py in 0..<ph {
                let sy = reflectIndex(py - radius, h)
                let dstRow = py * fftW
                for px in 0..<pw {
                    let sx = reflectIndex(px - radius, w)
                    imgReal[dstRow + px] = image.data[(sy * w + sx) * 3 + c]
                }
            }
            // Fill kernel
            for ky in 0..<kSize {
                let dstRow = ky * fftW
                let srcRow = ky * kSize
                for kx in 0..<kSize {
                    kerReal[dstRow + kx] = psfChannels[c][srcRow + kx]
                }
            }

            imgReal.withUnsafeMutableBufferPointer { irPtr in
                imgImag.withUnsafeMutableBufferPointer { iiPtr in
                    kerReal.withUnsafeMutableBufferPointer { krPtr in
                        kerImag.withUnsafeMutableBufferPointer { kiPtr in
                            var imgSplit = DSPDoubleSplitComplex(realp: irPtr.baseAddress!, imagp: iiPtr.baseAddress!)
                            var kerSplit = DSPDoubleSplitComplex(realp: krPtr.baseAddress!, imagp: kiPtr.baseAddress!)
                            vDSP_fft2d_zipD(fftSetup, &imgSplit, 1, 0, log2W, log2H, FFTDirection(kFFTDirection_Forward))
                            vDSP_fft2d_zipD(fftSetup, &kerSplit, 1, 0, log2W, log2H, FFTDirection(kFFTDirection_Forward))
                            vDSP_zvmulD(&imgSplit, 1, &kerSplit, 1, &imgSplit, 1, vDSP_Length(fftCount), 1)
                            vDSP_fft2d_zipD(fftSetup, &imgSplit, 1, 0, log2W, log2H, FFTDirection(kFFTDirection_Inverse))
                        }
                    }
                }
            }

            // Linear convolution centered crop: offset (2*radius, 2*radius)
            let offset = 2 * radius
            for y in 0..<h {
                let srcRow = (y + offset) * fftW + offset
                for x in 0..<w {
                    let blurredVal = imgReal[srcRow + x] * invScale
                    let idx = (y * w + x) * 3 + c
                    out[idx] = (1.0 - ps) * image.data[idx] + ps * blurredVal
                }
            }
        }

        return DoubleImage(width: w, height: h, channels: 3, data: out)
    }
}
