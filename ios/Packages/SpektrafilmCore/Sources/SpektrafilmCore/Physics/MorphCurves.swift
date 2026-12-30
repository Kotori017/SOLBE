import Foundation

/// Coupled-gamma print density-curve morph matching `spektrafilm.utils.morph_curves`.
public enum MorphCurves {

    public static let sigmaFloor: Double = 0.05
    private static let gumbelLocation: Double = -log(log(2.0))
    private static let gumbelWidth: Double = 0.5 * log(2.0) * sqrt(2.0 * Double.pi)
    private static let invSqrt2: Double = 1.0 / sqrt(2.0)

    private static func normCDF(_ z: Double) -> Double {
        0.5 * erfc(-z * invSqrt2)
    }

    private static func gumbelMatchedCDF(_ z: Double) -> Double {
        exp(-exp(-(z / gumbelWidth + gumbelLocation)))
    }

    private static func layerCDF(_ z: Double, profileType: String, gumbelMix: Double) -> Double {
        let sz = profileType == "positive" ? -z : z
        let cdf = normCDF(sz)
        if gumbelMix > 0.0 {
            return (1.0 - gumbelMix) * cdf + gumbelMix * gumbelMatchedCDF(sz)
        }
        return cdf
    }

    private static func evaluateChannelDensity(
        logExposure: [Double],
        centers: [Double],
        amplitudes: [Double],
        sigmas: [Double],
        profileType: String,
        gumbelMixPerLayer: [Double]? = nil
    ) -> [Double] {
        let mix = gumbelMixPerLayer ?? [Double](repeating: 0.0, count: centers.count)
        var total = [Double](repeating: 0.0, count: logExposure.count)
        for i in 0..<centers.count {
            let c = centers[i]
            let a = amplitudes[i]
            let s = sigmas[i]
            let g = mix[i]
            for xIdx in 0..<logExposure.count {
                let z = (logExposure[xIdx] - c) / s
                total[xIdx] += a * layerCDF(z, profileType: profileType, gumbelMix: g)
            }
        }
        return total
    }

    private static func evaluateFittedDensity(
        logExposure: [Double],
        model: DensityCurvesModel,
        profileType: String
    ) -> [[Double]] {
        let nPoints = logExposure.count
        let nCh = model.nChannels
        var out = [[Double]](repeating: [Double](repeating: 0.0, count: nCh), count: nPoints)
        for ch in 0..<nCh {
            let col = evaluateChannelDensity(
                logExposure: logExposure,
                centers: model.centers[ch],
                amplitudes: model.amplitudes[ch],
                sigmas: model.sigmas[ch],
                profileType: profileType
            )
            for i in 0..<nPoints {
                out[i][ch] = col[i]
            }
        }
        return out
    }

    private static func speedLayerIndices(_ centers: [Double]) -> (fast: Int, mid: Int, slow: Int) {
        let order = centers.enumerated().sorted { $0.element < $1.element }.map(\.offset)
        let n = order.count
        return (order[0], order[n / 2], order[n - 1])
    }

    /// Brent's root-finding algorithm matching `scipy.optimize.brentq`.
    private static func brentq(_ f: (Double) -> Double, a a0: Double, b b0: Double, xtol: Double = 1e-10, rtol: Double = 8.881784197001252e-16, maxIter: Int = 100) -> Double {
        var a = a0, b = b0
        var fa = f(a), fb = f(b)
        if fa == 0.0 { return a }
        if fb == 0.0 { return b }
        var c = a, fc = fa
        var d = b - a, e = d

        for _ in 0..<maxIter {
            if (fb > 0.0 && fc > 0.0) || (fb < 0.0 && fc < 0.0) {
                c = a; fc = fa
                d = b - a; e = d
            }
            if abs(fc) < abs(fb) {
                a = b; b = c; c = a
                fa = fb; fb = fc; fc = fa
            }
            let tol = 2.0 * rtol * abs(b) + 0.5 * xtol
            let xm = 0.5 * (c - b)
            if abs(xm) <= tol || fb == 0.0 {
                return b
            }
            if abs(e) >= tol && abs(fa) > abs(fb) {
                let s = fb / fa
                var p: Double, q: Double
                if a == c {
                    p = 2.0 * xm * s
                    q = 1.0 - s
                } else {
                    q = fa / fc
                    let r = fb / fc
                    p = s * (2.0 * xm * q * (q - r) - (b - a) * (r - 1.0))
                    q = (q - 1.0) * (r - 1.0) * (s - 1.0)
                }
                if p > 0.0 { q = -q }
                p = abs(p)
                if 2.0 * p < min(3.0 * xm * q - abs(tol * q), abs(e * q)) {
                    e = d
                    d = p / q
                } else {
                    d = xm
                    e = d
                }
            } else {
                d = xm
                e = d
            }
            a = b
            fa = fb
            b += abs(d) > tol ? d : (xm > 0.0 ? tol : -tol)
            fb = f(b)
        }
        return b
    }

    private static func developerExhaustionCenterOffset(
        centers: [Double],
        amplitudes: [Double],
        sigmas: [Double],
        profileType: String,
        gumbelMixPerLayer: [Double]
    ) -> Double {
        if gumbelMixPerLayer.allSatisfy({ abs($0) <= 1e-8 }) {
            return 0.0
        }
        let zeroExp = [0.0]
        let targetD0 = evaluateChannelDensity(
            logExposure: zeroExp,
            centers: centers,
            amplitudes: amplitudes,
            sigmas: sigmas,
            profileType: profileType
        )[0]

        func residual(_ offset: Double) -> Double {
            let shifted = centers.map { $0 + offset }
            let d0 = evaluateChannelDensity(
                logExposure: zeroExp,
                centers: shifted,
                amplitudes: amplitudes,
                sigmas: sigmas,
                profileType: profileType,
                gumbelMixPerLayer: gumbelMixPerLayer
            )[0]
            return d0 - targetD0
        }

        if abs(residual(0.0)) <= 1e-12 { return 0.0 }
        var lo = -0.25
        var hi = 0.25
        var rLo = residual(lo)
        var rHi = residual(hi)
        for _ in 0..<12 {
            if rLo == 0.0 { return lo }
            if rHi == 0.0 { return hi }
            if rLo * rHi < 0.0 {
                return brentq(residual, a: lo, b: hi, xtol: 1e-10)
            }
            lo *= 2.0
            hi *= 2.0
            rLo = residual(lo)
            rHi = residual(hi)
        }
        return 0.0
    }

    public static func applyPrintCurvesMorph(
        logExposure: [Double],
        densityCurvesModel model: DensityCurvesModel,
        morphParams: PrintCurvesMorphParams,
        profileType: String = "positive"
    ) -> [[Double]] {
        // Paper contrast and the fast/slow layer gammas are paper properties and apply without Curve Morph.
        let layerGammaEdited = morphParams.gammaFactorFast != 1.0 || morphParams.gammaFactorSlow != 1.0
        guard morphParams.active || layerGammaEdited else {
            // Scale log exposure about midgray independently of layer edits.
            let gamma = morphParams.gammaFactor
            let exposure = gamma == 1 ? logExposure : logExposure.map { $0 * gamma }
            return evaluateFittedDensity(logExposure: exposure, model: model, profileType: profileType)
        }
        let nCh = model.nChannels
        let nPoints = logExposure.count
        var morphed = [[Double]](repeating: [Double](repeating: 0.0, count: nCh), count: nPoints)

        let channelGammas = [morphParams.gammaFactorRed, morphParams.gammaFactorGreen, morphParams.gammaFactorBlue]
        for ch in 0..<nCh {
            var centers = model.centers[ch]
            let amplitudes = model.amplitudes[ch]
            var sigmas = model.sigmas[ch]

            let (iFast, iMid, iSlow) = speedLayerIndices(centers)
            let gBase = morphParams.gammaFactor * channelGammas[ch]
            let gFast = gBase * morphParams.gammaFactorFast
            let gMid = gBase * morphParams.gammaFactorSlow
            let gSlow = gBase * morphParams.gammaFactorSlow

            sigmas[iFast] = max(sigmas[iFast] / gFast, sigmaFloor)
            centers[iFast] = centers[iFast] / gFast
            sigmas[iMid] = max(sigmas[iMid] / gMid, sigmaFloor)
            centers[iMid] = centers[iMid] / gMid
            sigmas[iSlow] = max(sigmas[iSlow] / gSlow, sigmaFloor)
            centers[iSlow] = centers[iSlow] / gSlow

            let gumbelMix = [Double](repeating: morphParams.developerExhaustion, count: centers.count)
            let offset = developerExhaustionCenterOffset(
                centers: centers,
                amplitudes: amplitudes,
                sigmas: sigmas,
                profileType: profileType,
                gumbelMixPerLayer: gumbelMix
            )
            centers = centers.map { $0 + offset }

            let col = evaluateChannelDensity(
                logExposure: logExposure,
                centers: centers,
                amplitudes: amplitudes,
                sigmas: sigmas,
                profileType: profileType,
                gumbelMixPerLayer: gumbelMix
            )
            for i in 0..<nPoints {
                morphed[i][ch] = col[i]
            }
        }
        return morphed
    }
}
