import Foundation
import simd

/// Deterministic SplitMix64 + Xoshiro256** PRNG with Box-Muller Normal, Knuth/Normal Poisson, and Binomial/Lognormal sampling.
public struct SeededRNG: RandomNumberGenerator, Sendable {
    private var s: (UInt64, UInt64, UInt64, UInt64)

    public init(seed: UInt64) {
        var z = seed &+ 0x9E3779B97F4A7C15
        func nextSplitMix() -> UInt64 {
            z = z &+ 0x9E3779B97F4A7C15
            var x = z
            x = (x ^ (x >> 30)) &* 0xBF58476D1CE4E5B9
            x = (x ^ (x >> 27)) &* 0x94D049BB133111EB
            return x ^ (x >> 31)
        }
        self.s = (nextSplitMix(), nextSplitMix(), nextSplitMix(), nextSplitMix())
    }

    public mutating func next() -> UInt64 {
        let result = rotl(s.1 &* 5, 7) &* 9
        let t = s.1 << 17
        s.2 ^= s.0
        s.3 ^= s.1
        s.1 ^= s.2
        s.0 ^= s.3
        s.2 ^= t
        s.3 = rotl(s.3, 45)
        return result
    }

    @inline(__always)
    private func rotl(_ x: UInt64, _ k: Int) -> UInt64 {
        (x << k) | (x >> (64 - k))
    }

    @inlinable
    public mutating func nextUniform() -> Double {
        // 53-bit uniform in [0, 1)
        Double(next() >> 11) * (1.0 / 9007199254740992.0)
    }

    @inlinable
    public mutating func nextNormal() -> Double {
        let u1 = max(nextUniform(), 1e-16)
        let u2 = nextUniform()
        return sqrt(-2.0 * log(u1)) * cos(2.0 * Double.pi * u2)
    }

    @inlinable
    public mutating func nextPoisson(lambda: Double) -> Int {
        if lambda <= 0.0 { return 0 }
        if lambda < 30.0 {
            let l = exp(-lambda)
            var p = 1.0
            var k = 0
            repeat {
                k += 1
                p *= nextUniform()
            } while p > l
            return k - 1
        } else {
            let sample = Int((lambda + sqrt(lambda) * nextNormal()).rounded())
            return max(sample, 0)
        }
    }

    @inlinable
    public mutating func nextBinomial(n: Int, p: Double) -> Int {
        if p <= 0.0 || n <= 0 { return 0 }
        if p >= 1.0 { return n }
        if n < 25 {
            var count = 0
            for _ in 0..<n {
                if nextUniform() < p { count += 1 }
            }
            return count
        }
        let mean = Double(n) * p
        let variance = mean * (1.0 - p)
        if variance > 10.0 {
            let approx = Int((mean + sqrt(variance) * nextNormal()).rounded())
            return min(max(approx, 0), n)
        }
        // Inverse-CDF walk. Mirror p into [0, 0.5] (Binomial(n,p) = n - Binomial(n,1-p)) so the
        // starting probability (1-q)^n cannot underflow when p ~ 1 (saturated highlights), and cap
        // the walk well past the tail so it can never degrade into an n-step loop.
        let flip = p > 0.5
        let q = flip ? 1.0 - p : p
        let qVariance = Double(n) * q * (1.0 - q)
        let kMax = min(n, Int(Double(n) * q + 10.0 * sqrt(qVariance) + 20.0))
        let u = nextUniform()
        var cdf = 0.0
        var prob = pow(1.0 - q, Double(n))
        var k = 0
        while cdf < u && k <= kMax {
            cdf += prob
            if k < n {
                prob = prob * (Double(n - k) / Double(k + 1)) * (q / (1.0 - q))
            }
            k += 1
        }
        let r = min(k - 1, n)
        return flip ? n - r : r
    }

    @inlinable
    public mutating func nextLognormal(mean: Double, std: Double) -> Double {
        if mean <= 0.0 { return 1.0 }
        let sigma2 = log(1.0 + (std * std) / (mean * mean))
        let sigma = sqrt(sigma2)
        let mu = log(mean) - 0.5 * sigma2
        if sigma < 1e-6 { return exp(mu) }
        return exp(mu + sigma * nextNormal())
    }
}

/// Film grain simulation matching `spektrafilm.model.grain`.
public enum Grain {

    public static func layerParticleModel(
        _ density: [Double],
        width: Int,
        height: Int,
        densityMax: Double = 2.2,
        nParticlesPerPixel: Double = 10.0,
        grainUniformity: Double = 0.98,
        seed: UInt64? = nil,
        blurParticle: Double = 0.0
    ) -> [Double] {
        var rng = SeededRNG(seed: seed ?? UInt64.random(in: 0...UInt64.max))
        let odParticle = densityMax / nParticlesPerPixel
        let n = density.count
        var grain = [Double](repeating: 0.0, count: n)

        for i in 0..<n {
            let pDev = min(max(density[i] / densityMax, 1e-6), 1.0 - 1e-6)
            let saturation = 1.0 - pDev * grainUniformity * (1.0 - 1e-6)
            let seeds = rng.nextPoisson(lambda: nParticlesPerPixel / saturation)
            let developed = rng.nextBinomial(n: seeds, p: pDev)
            grain[i] = Double(developed) * odParticle * saturation
        }

        if blurParticle > 0.0 {
            grain = Diffusion.fastGaussianFilter2D(
                grain,
                width: width,
                height: height,
                sigma: blurParticle * sqrt(odParticle)
            )
        }
        return grain
    }

    public static func addMicroStructure(
        _ densityCMY: DoubleImage,
        microStructure: SIMD2<Double>,
        pixelSizeUM: Double,
        seed: UInt64? = nil
    ) -> DoubleImage {
        let blurPx = microStructure.x / pixelSizeUM
        let sigma = microStructure.y * 0.001 / pixelSizeUM
        guard sigma > 0.05 else { return densityCMY }

        var rng = SeededRNG(seed: seed ?? UInt64.random(in: 0...UInt64.max))
        var clumpingData = [Double](repeating: 1.0, count: densityCMY.data.count)
        for i in 0..<clumpingData.count {
            clumpingData[i] = rng.nextLognormal(mean: 1.0, std: sigma)
        }
        var clumping = DoubleImage(width: densityCMY.width, height: densityCMY.height, channels: 3, data: clumpingData)
        if blurPx > 0.4 {
            clumping = Diffusion.fastGaussianFilter(clumping, sigma: blurPx)
        }
        var out = densityCMY.data
        for i in 0..<out.count {
            out[i] *= clumping.data[i]
        }
        return DoubleImage(width: densityCMY.width, height: densityCMY.height, channels: 3, data: out)
    }

    public static func applyGrainToDensity(
        _ densityCMY: DoubleImage,
        pixelSizeUM: Double,
        agxParticleAreaUM2: Double = 0.2,
        agxParticleScale: SIMD3<Double> = SIMD3(1, 0.8, 3),
        densityMin: SIMD3<Double> = SIMD3(0.03, 0.06, 0.04),
        densityMaxCurves: SIMD3<Double> = SIMD3(2.2, 2.2, 2.2),
        grainUniformity: SIMD3<Double> = SIMD3(0.98, 0.98, 0.98),
        grainBlur: Double = 1.0,
        nSubLayers: Int = 1,
        fixedSeed: UInt64? = 0
    ) -> DoubleImage {
        let densityMax = densityMaxCurves + densityMin
        let pixelAreaUM2 = pixelSizeUM * pixelSizeUM
        let particleArea = agxParticleScale * agxParticleAreaUM2
        var nParticles = SIMD3(
            pixelAreaUM2 / particleArea.x,
            pixelAreaUM2 / particleArea.y,
            pixelAreaUM2 / particleArea.z
        )
        if nSubLayers > 1 {
            nParticles /= Double(nSubLayers)
        }

        let n = densityCMY.pixelCount
        var out = [Double](repeating: 0.0, count: n * 3)
        for ch in 0..<3 {
            var chIn = [Double](repeating: 0.0, count: n)
            for p in 0..<n { chIn[p] = densityCMY.data[p * 3 + ch] + densityMin[ch] }
            for sl in 0..<nSubLayers {
                let s = fixedSeed.map { $0 + UInt64(ch) + UInt64(sl * 10) }
                let g = layerParticleModel(
                    chIn,
                    width: densityCMY.width,
                    height: densityCMY.height,
                    densityMax: densityMax[ch],
                    nParticlesPerPixel: nParticles[ch],
                    grainUniformity: grainUniformity[ch],
                    seed: s
                )
                for p in 0..<n { out[p * 3 + ch] += g[p] }
            }
            for p in 0..<n {
                out[p * 3 + ch] = out[p * 3 + ch] / Double(nSubLayers) - densityMin[ch]
            }
        }

        var result = DoubleImage(width: densityCMY.width, height: densityCMY.height, channels: 3, data: out)
        if grainBlur > 0.4 {
            result = Diffusion.fastGaussianFilter(result, sigma: grainBlur)
        }
        return result
    }

    public static func applyGrainToDensityLayers(
        densityCMYLayers: [Double], // [pixel * 9 + sl * 3 + ch]
        width: Int,
        height: Int,
        densityMaxLayers: [[Double]], // [3 sublayers][3 channels]
        pixelSizeUM: Double = 10.0,
        agxParticleAreaUM2: Double = 0.2,
        agxParticleScale: SIMD3<Double> = SIMD3(1, 0.8, 3),
        agxParticleScaleLayers: SIMD3<Double> = SIMD3(3, 1, 0.3),
        densityMin: SIMD3<Double> = SIMD3(0.03, 0.06, 0.04),
        grainUniformity: SIMD3<Double> = SIMD3(0.98, 0.98, 0.98),
        grainBlur: Double = 1.0,
        grainBlurDyeCloudsUM: Double = 1.0,
        grainMicroStructure: SIMD2<Double> = SIMD2(0.1, 30.0),
        fixedSeed: UInt64? = 0
    ) -> DoubleImage {
        let n = width * height
        var dMaxTotal = SIMD3<Double>(0.0, 0.0, 0.0)
        for sl in 0..<3 {
            for ch in 0..<3 { dMaxTotal[ch] += densityMaxLayers[sl][ch] }
        }
        var dMaxFrac = [[Double]](repeating: [Double](repeating: 0.0, count: 3), count: 3)
        var dMinLayers = [[Double]](repeating: [Double](repeating: 0.0, count: 3), count: 3)
        var dMaxLayersAdj = densityMaxLayers
        var nParticles = [[Double]](repeating: [Double](repeating: 0.0, count: 3), count: 3)
        let pixelAreaUM2 = pixelSizeUM * pixelSizeUM

        for sl in 0..<3 {
            for ch in 0..<3 {
                let frac = densityMaxLayers[sl][ch] / dMaxTotal[ch]
                dMaxFrac[sl][ch] = frac
                dMinLayers[sl][ch] = frac * densityMin[ch]
                dMaxLayersAdj[sl][ch] += dMinLayers[sl][ch]
                let area = agxParticleAreaUM2 * agxParticleScale[ch] * agxParticleScaleLayers[sl]
                nParticles[sl][ch] = pixelAreaUM2 * frac / area
            }
        }

        var out = [Double](repeating: 0.0, count: n * 3)
        var slice = [Double](repeating: 0.0, count: n)

        for ch in 0..<3 {
            for sl in 0..<3 {
                let dMinSL = dMinLayers[sl][ch]
                for p in 0..<n {
                    slice[p] = densityCMYLayers[p * 9 + sl * 3 + ch] + dMinSL
                }
                let s = fixedSeed.map { $0 + UInt64(ch) + UInt64(sl * 10) }
                let g = layerParticleModel(
                    slice,
                    width: width,
                    height: height,
                    densityMax: dMaxLayersAdj[sl][ch],
                    nParticlesPerPixel: nParticles[sl][ch],
                    grainUniformity: grainUniformity[ch],
                    seed: s,
                    blurParticle: grainBlurDyeCloudsUM
                )
                for p in 0..<n {
                    out[p * 3 + ch] += g[p]
                }
            }
        }

        var img = DoubleImage(width: width, height: height, channels: 3, data: out)
        img = addMicroStructure(img, microStructure: grainMicroStructure, pixelSizeUM: pixelSizeUM, seed: fixedSeed.map { $0 + 99 })

        for p in 0..<n {
            for ch in 0..<3 {
                img.data[p * 3 + ch] -= densityMin[ch]
            }
        }
        if grainBlur > 0.0 {
            img = Diffusion.fastGaussianFilter(img, sigma: grainBlur)
        }
        return img
    }

    public static func applyGrain(
        _ densityCMY: DoubleImage,
        pixelSizeUM: Double,
        grain: GrainParams,
        densityCurves: [[Double]],
        densityCurvesLayers: [[[Double]]],
        profileType: String,
        bypassGrain: Bool = false,
        fixedSeed: UInt64? = 0
    ) -> DoubleImage {
        if !grain.active || bypassGrain {
            return densityCMY
        }

        if !grain.sublayersActive {
            let densityMax = NanMath.nanMaxAxis0(densityCurves)
            return applyGrainToDensity(
                densityCMY,
                pixelSizeUM: pixelSizeUM,
                agxParticleAreaUM2: grain.agxParticleAreaUM2,
                agxParticleScale: grain.agxParticleScale,
                densityMin: grain.densityMin,
                densityMaxCurves: densityMax,
                grainUniformity: grain.uniformity,
                grainBlur: grain.blur,
                nSubLayers: grain.nSubLayers,
                fixedSeed: fixedSeed
            )
        }

        let layers = DensityCurves.interpDensityCMYLayers(
            densityCMY,
            densityCurves: densityCurves,
            densityCurvesLayers: densityCurvesLayers,
            positiveFilm: profileType == "positive"
        )
        // Compute max per [sl][ch] over exposure axis [k]
        var densityMaxLayers = [[Double]](repeating: [Double](repeating: -Double.infinity, count: 3), count: 3)
        for row in densityCurvesLayers {
            for sl in 0..<3 {
                for ch in 0..<3 {
                    let v = row[sl][ch]
                    if !v.isNaN && v > densityMaxLayers[sl][ch] {
                        densityMaxLayers[sl][ch] = v
                    }
                }
            }
        }

        return applyGrainToDensityLayers(
            densityCMYLayers: layers,
            width: densityCMY.width,
            height: densityCMY.height,
            densityMaxLayers: densityMaxLayers,
            pixelSizeUM: pixelSizeUM,
            agxParticleAreaUM2: grain.agxParticleAreaUM2,
            agxParticleScale: grain.agxParticleScale,
            agxParticleScaleLayers: grain.agxParticleScaleLayers,
            densityMin: grain.densityMin,
            grainUniformity: grain.uniformity,
            grainBlur: grain.blur,
            grainBlurDyeCloudsUM: grain.blurDyeCloudsUM,
            grainMicroStructure: grain.microStructure,
            fixedSeed: fixedSeed
        )
    }
}
