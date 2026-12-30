import Foundation
import simd

/// Deterministic frame-statistics auto-balance (commercial-scanner LATD) and black/white point
/// levels mapping shared by both GPU (`MetalEngine`) and CPU (`SimulationPipeline`) digital-scan paths.
public enum ScannerAutoBalance {
    public static let proxyMaxSide: Int = 256
    public static let midgrayTarget: Double = 0.184
    /// 10%–90% trimmed log-mean rejects small highlights (e.g. 5% speculars), shadows, borders, and dust.
    public static let trimLowFraction: Double = 0.10
    public static let trimHighFraction: Double = 0.90
    /// Partial density correction slope (Hunt, *The Reproduction of Colour*, 6th ed., Ch. 16 §16.3
    /// "Lowering the Level of Correction") preventing subject failure and preserving user exposure control.
    public static let exposureSlope: Double = 0.40
    /// Hard raw exposure correction bounds (±1.0 EV) prior to `exposureSlope * strength` damping.
    public static let minExposureGain: Double = 0.5
    public static let maxExposureGain: Double = 2.0
    /// Color-cast neutralization slope and bounds (±0.62 EV) to prevent monochromatic subject failure.
    public static let colorSlope: Double = 0.60
    public static let minColorGain: Double = 0.65
    public static let maxColorGain: Double = 1.54

    /// Computes multiplicative `(gain, offset)` per RGB channel from a downsampled proxy RGB buffer
    /// representing linear positive signal anchored at 18.4% midgray (`0.184`).
    ///
    /// Uses 10%–90% trimmed geometric (log) mean (LATD — Large Area Transmission Density) with
    /// subject-failure protection (`exposureSlope`, bounded `±1.0 EV` exposure and `±0.62 EV` color).
    /// Returns `offset == 0` so black-point levels remain strictly orthogonal in `applyBlackWhiteLevels`.
    public static func computeGainOffset(
        linearRGBProxy: [Float],
        channelCount: Int = 3,
        strength: Double
    ) -> (gain: SIMD3<Double>, offset: SIMD3<Double>) {
        let clampedStrength = min(max(strength, 0.0), 1.0)
        guard clampedStrength > 0.0, channelCount >= 3, linearRGBProxy.count >= channelCount else {
            return (SIMD3<Double>(repeating: 1.0), SIMD3<Double>(repeating: 0.0))
        }
        let n = linearRGBProxy.count / channelCount
        guard n > 0 else {
            return (SIMD3<Double>(repeating: 1.0), SIMD3<Double>(repeating: 0.0))
        }
        var meanRGB = SIMD3<Double>(repeating: midgrayTarget)
        var vals = [Double]()
        vals.reserveCapacity(n)
        for ch in 0..<3 {
            vals.removeAll(keepingCapacity: true)
            for i in 0..<n {
                let v = Double(linearRGBProxy[i * channelCount + ch])
                if v.isFinite && v > 1e-6 {
                    vals.append(v)
                }
            }
            guard !vals.isEmpty else {
                return (SIMD3<Double>(repeating: 1.0), SIMD3<Double>(repeating: 0.0))
            }
            vals.sort()
            let count = vals.count
            var loIdx = Int(floor(Double(count) * trimLowFraction))
            var hiIdx = Int(ceil(Double(count) * trimHighFraction))
            if hiIdx <= loIdx {
                loIdx = 0
                hiIdx = count
            }
            var logSum = 0.0
            for idx in loIdx..<hiIdx {
                logSum += log(vals[idx])
            }
            meanRGB[ch] = exp(logSum / Double(hiIdx - loIdx))
        }

        let meanY = 0.2126 * meanRGB.x + 0.7152 * meanRGB.y + 0.0722 * meanRGB.z
        guard meanY.isFinite && meanY > 1e-6 else {
            return (SIMD3<Double>(repeating: 1.0), SIMD3<Double>(repeating: 0.0))
        }

        let rawExpGain = min(max(midgrayTarget / meanY, minExposureGain), maxExposureGain)
        let expGain = pow(rawExpGain, exposureSlope * clampedStrength)

        var gain = SIMD3<Double>(repeating: 1.0)
        for ch in 0..<3 {
            let rawColorGain = min(max(meanY / max(meanRGB[ch], 1e-6), minColorGain), maxColorGain)
            let colorGain = pow(rawColorGain, colorSlope * clampedStrength)
            gain[ch] = expGain * colorGain
        }
        return (gain, SIMD3<Double>(repeating: 0.0))
    }

    public static func computeGainOffset(
        linearRGBProxy: [Double],
        channelCount: Int = 3,
        strength: Double
    ) -> (gain: SIMD3<Double>, offset: SIMD3<Double>) {
        computeGainOffset(
            linearRGBProxy: linearRGBProxy.map { Float($0) },
            channelCount: channelCount,
            strength: strength
        )
    }

    /// Resolves effective output tone-curve parameters `(gamma, dMax, strength)` for negative digital scans.
    /// Reversal (positive) film is bypassed: its own characteristic curve is the viewing tone, and scanner software
    /// leaves positives on a neutral (straight) gradation curve by default (FlexColor 4.0 Software Reference, "The Gradations Window").
    public static func resolvedToneCurveParams(
        spec: ScannerProfileSpec,
        toneContrast: Double,
        isPositive: Bool
    ) -> (gamma: Double, dMax: Double, strength: Double) {
        guard !isPositive, spec.outputToneGamma > 0.0 else {
            return (0.0, spec.outputToneDMax, 0.0)
        }
        let c = min(max(toneContrast, 0.0), 3.0)
        guard c > 1e-4 else {
            return (0.0, spec.outputToneDMax, 0.0)
        }
        if c <= 1.0 {
            return (spec.outputToneGamma, spec.outputToneDMax, c)
        }
        let scaledGamma = 1.0 + (spec.outputToneGamma - 1.0) * c
        return (scaledGamma, spec.outputToneDMax, 1.0)
    }

    /// Per-channel RA-4 / commercial-lab logistic reflection-density S-curve anchored strictly at
    /// 18.4% midgray (`f(0.184) == 0.184`). Shared identically with `apply_scanner_tone_curve` in Metal.
    public static func applyToneCurve(
        _ rgb: SIMD3<Double>,
        gamma: Double,
        dMax: Double,
        strength: Double
    ) -> SIMD3<Double> {
        guard gamma > 0.0, strength > 0.0 else { return rgb }
        let dMid = -log10(midgrayTarget)
        let safeDMax = max(dMax, dMid + 0.25)
        let ratioMinusOne = (safeDMax / dMid) - 1.0
        let k = gamma / (dMid * (1.0 - dMid / safeDMax))
        let s = min(max(strength, 0.0), 1.0)
        var out = SIMD3<Double>.zero
        for ch in 0..<3 {
            let v = max(rgb[ch], 0.0)
            let u = log10(max(v, 1e-6) / midgrayTarget)
            let ku = min(max(k * u, -30.0), 30.0)
            let d = safeDMax / (1.0 + ratioMinusOne * exp(ku))
            let curved = pow(10.0, -d)
            out[ch] = v + (curved - v) * s
        }
        return out
    }

    /// Computes the post-tone-curve affine luminance map `y' = scaleM * y + offsetQ` for scanner
    /// Black Point / White Point level correction (`blackCorrection`, `whiteCorrection`, `blackLevel`,
    /// `whiteLevel`) strictly after LATD auto-balance and the output S-curve, mirroring the Print path.
    public static func applyBlackWhiteLevels(
        balanceGain: SIMD3<Double>,
        balanceOffset: SIMD3<Double>,
        scanner: ScannerParams,
        baseDensity: SIMD3<Double>,
        filmBaseBandDensity: SIMD3<Double>,
        filmMaxBandDensity: SIMD3<Double>,
        spec: ScannerProfileSpec,
        invGamma: SIMD3<Double>,
        isPositive: Bool,
        toneGamma: Double = 0.0,
        toneDMax: Double = 2.20,
        toneStrength: Double = 0.0
    ) -> (scaleM: Double, offsetQ: Double) {
        guard scanner.blackCorrection || scanner.whiteCorrection else {
            return (1.0, 0.0)
        }
        let lumaW = SIMD3<Double>(0.2126, 0.7152, 0.0722)
        let dBlackBand = isPositive ? filmMaxBandDensity : filmBaseBandDensity
        let tBlack = SIMD3<Double>(
            pow(10.0, -dBlackBand.x),
            pow(10.0, -dBlackBand.y),
            pow(10.0, -dBlackBand.z)
        )
        let uBlack = transmittanceToUnbalancedLinear(
            tBlack,
            baseDensity: baseDensity,
            spec: spec,
            invGamma: invGamma,
            isPositive: isPositive
        )
        var balBlack = SIMD3<Double>(
            max(uBlack.x * balanceGain.x + balanceOffset.x, 0.0),
            max(uBlack.y * balanceGain.y + balanceOffset.y, 0.0),
            max(uBlack.z * balanceGain.z + balanceOffset.z, 0.0)
        )
        if !isPositive && toneGamma > 0.0 && toneStrength > 0.0 {
            balBlack = applyToneCurve(balBlack, gamma: toneGamma, dMax: toneDMax, strength: toneStrength)
        }
        let yBlack = min(max(simd_dot(balBlack, lumaW), 0.0), 0.15)

        let yWhite: Double
        if isPositive {
            let tWhite = SIMD3<Double>(
                pow(10.0, -filmBaseBandDensity.x),
                pow(10.0, -filmBaseBandDensity.y),
                pow(10.0, -filmBaseBandDensity.z)
            )
            let uWhite = transmittanceToUnbalancedLinear(
                tWhite,
                baseDensity: baseDensity,
                spec: spec,
                invGamma: invGamma,
                isPositive: true
            )
            let balWhite = uWhite * balanceGain + balanceOffset
            yWhite = min(max(simd_dot(balWhite, lumaW), 0.5), 2.0)
        } else {
            // Film D_max highlight end after LATD + output S-curve.
            let tMax = SIMD3<Double>(
                pow(10.0, -filmMaxBandDensity.x),
                pow(10.0, -filmMaxBandDensity.y),
                pow(10.0, -filmMaxBandDensity.z)
            )
            let uMax = transmittanceToUnbalancedLinear(
                tMax,
                baseDensity: baseDensity,
                spec: spec,
                invGamma: invGamma,
                isPositive: false
            )
            var balMax = SIMD3<Double>(
                max(uMax.x * balanceGain.x + balanceOffset.x, 0.0),
                max(uMax.y * balanceGain.y + balanceOffset.y, 0.0),
                max(uMax.z * balanceGain.z + balanceOffset.z, 0.0)
            )
            if toneGamma > 0.0 && toneStrength > 0.0 {
                balMax = applyToneCurve(balMax, gamma: toneGamma, dMax: toneDMax, strength: toneStrength)
            }
            let yMax = simd_dot(balMax, lumaW)
            yWhite = max(min(yMax, 1.0), yBlack + 0.1)
        }

        var wLevel = CCTF.decodeSRGB(scanner.whiteLevel)
        var bLevel = CCTF.decodeSRGB(scanner.blackLevel)
        if scanner.blackCorrection && !scanner.whiteCorrection {
            wLevel = yWhite
        }
        if scanner.whiteCorrection && !scanner.blackCorrection {
            bLevel = yBlack
        }
        let m = (wLevel - bLevel) / (yWhite - yBlack + 1e-10)
        let q = bLevel - m * yBlack
        return (m, q)
    }

    /// Apply after LATD. Positive film uses T = 10^(-D), so a positive key subtracts density.
    static func colorShiftGain(
        enlarger: EnlargerParams, spec: ScannerProfileSpec, invGamma: SIMD3<Double>, isPositive: Bool
    ) -> SIMD3<Double> {
        guard enlarger.yFilterShift != 0 || enlarger.mFilterShift != 0 else {
            return SIMD3(repeating: 1.0)
        }
        let shift = SIMD3(0.0, enlarger.mFilterShift, enlarger.yFilterShift) * 0.01
        let logGain = isPositive ? shift : unmixedDensity(shift, spec: spec) * invGamma
        return SIMD3(pow(10.0, logGain.x), pow(10.0, logGain.y), pow(10.0, logGain.z))
    }

    private static func unmixedDensity(_ d: SIMD3<Double>, spec: ScannerProfileSpec) -> SIMD3<Double> {
        SIMD3(
            simd_dot(spec.fixedUnmixingRow0, d),
            simd_dot(spec.fixedUnmixingRow1, d),
            simd_dot(spec.fixedUnmixingRow2, d)
        )
    }

    /// Computes unbalanced linear positive RGB anchored at 18.4% midgray (`0.184`) from linear transmittance `T`
    /// and the scanner's physical midgray reference density `baseDensity = -log10(T_midgray)` (shared with Metal kernel).
    public static func transmittanceToUnbalancedLinear(
        _ T: SIMD3<Double>,
        baseDensity: SIMD3<Double>,
        spec: ScannerProfileSpec,
        invGamma: SIMD3<Double>,
        isPositive: Bool
    ) -> SIMD3<Double> {
        let tSafe = SIMD3<Double>(max(T.x, 1e-5), max(T.y, 1e-5), max(T.z, 1e-5))
        if isPositive {
            let tRef = SIMD3<Double>(
                max(pow(10.0, -baseDensity.x), 1e-5),
                max(pow(10.0, -baseDensity.y), 1e-5),
                max(pow(10.0, -baseDensity.z), 1e-5)
            )
            let posLin = SIMD3<Double>(
                tSafe.x * (0.184 / tRef.x),
                tSafe.y * (0.184 / tRef.y),
                tSafe.z * (0.184 / tRef.z)
            )
            return SIMD3<Double>(min(max(posLin.x, 0.0), 16.0), min(max(posLin.y, 0.0), 16.0), min(max(posLin.z, 0.0), 16.0))
        }
        let d = SIMD3<Double>(-log10(tSafe.x), -log10(tSafe.y), -log10(tSafe.z)) - baseDensity
        let logE = unmixedDensity(d, spec: spec) * invGamma
        return SIMD3<Double>(
            0.184 * pow(10.0, min(max(logE.x, -6.0), 6.0)),
            0.184 * pow(10.0, min(max(logE.y, -6.0), 6.0)),
            0.184 * pow(10.0, min(max(logE.z, -6.0), 6.0))
        )
    }
}
