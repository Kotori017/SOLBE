import Foundation
import simd

/// Film & print development matching `spektrafilm.model.develop` and `density_to_light` from `conversions.py`.
public enum Develop {

    /// Computes spectral density `[pixelCount * wlCount]` from `densityCMY` (`[pixelCount * 3]`),
    /// `channelDensity` (`[wlCount][3]`), and optional `baseDensity` (`[wlCount]`).
    public static func computeDensitySpectral(
        channelDensity: [[Double]],
        densityCMY: DoubleImage,
        baseDensity: [Double]? = nil
    ) -> [Double] {
        let wlCount = channelDensity.count
        let n = densityCMY.pixelCount
        var spectral = [Double](repeating: 0.0, count: n * wlCount)

        for p in 0..<n {
            let pBase = p * 3
            let c = densityCMY.data[pBase]
            let m = densityCMY.data[pBase + 1]
            let y = densityCMY.data[pBase + 2]
            let outBase = p * wlCount
            for wl in 0..<wlCount {
                let cd = channelDensity[wl]
                var val = c * cd[0] + m * cd[1] + y * cd[2]
                if let bd = baseDensity {
                    val += bd[wl]
                }
                spectral[outBase + wl] = val
            }
        }
        return spectral
    }

    /// `transmitted = 10^(-density) * light`, replacing any NaN with 0 (`conversions.density_to_light`).
    public static func densityToLight(spectralDensity: [Double], light: [Double], wavelengthCount wlCount: Int) -> [Double] {
        let n = spectralDensity.count / wlCount
        var transmitted = [Double](repeating: 0.0, count: spectralDensity.count)
        for p in 0..<n {
            let base = p * wlCount
            for wl in 0..<wlCount {
                let d = spectralDensity[base + wl]
                let t = pow(10.0, -d) * light[wl]
                transmitted[base + wl] = t.isNaN ? 0.0 : t
            }
        }
        return transmitted
    }

    public static func developSimple(
        logRaw: DoubleImage,
        logExposure: [Double],
        densityCurves: [[Double]],
        gammaFactor: Double = 1.0
    ) -> DoubleImage {
        DensityCurves.interpolateExposureToDensity(
            logRaw,
            densityCurves: densityCurves,
            logExposure: logExposure,
            gammaFactor: SIMD3(repeating: gammaFactor)
        )
    }

    public static func develop(
        logRaw: DoubleImage,
        pixelSizeUM: Double,
        logExposure: [Double],
        densityCurves: [[Double]],
        densityCurvesLayers: [[[Double]]],
        dirCouplers: DirCouplersParams,
        grain: GrainParams,
        profileType: String,
        gammaFactor: Double = 1.0,
        bypassGrain: Bool = false,
        fixedGrainSeed: UInt64? = 0
    ) -> DoubleImage {
        let minCol = NanMath.nanMinAxis0(densityCurves)
        let normalizedCurves = densityCurves.map { row in
            [row[0] - minCol.x, row[1] - minCol.y, row[2] - minCol.z]
        }

        var densityCMY = developSimple(
            logRaw: logRaw,
            logExposure: logExposure,
            densityCurves: normalizedCurves,
            gammaFactor: gammaFactor
        )

        densityCMY = Couplers.applyDensityCorrectionDirCouplers(
            densityCMY: densityCMY,
            logRaw: logRaw,
            pixelSizeUM: pixelSizeUM,
            logExposure: logExposure,
            densityCurves: normalizedCurves,
            dirCouplers: dirCouplers,
            profileType: profileType,
            gammaFactor: gammaFactor
        )

        return Grain.applyGrain(
            densityCMY,
            pixelSizeUM: pixelSizeUM,
            grain: grain,
            densityCurves: normalizedCurves,
            densityCurvesLayers: densityCurvesLayers,
            profileType: profileType,
            bypassGrain: bypassGrain,
            fixedSeed: fixedGrainSeed
        )
    }

    public static func developPrintMorph(
        logRaw: DoubleImage,
        logExposure: [Double],
        densityCurvesModel: DensityCurvesModel,
        densityCurvesMorph: PrintCurvesMorphParams,
        profileType: String = "negative"
    ) -> DoubleImage {
        let morphedCurves = MorphCurves.applyPrintCurvesMorph(
            logExposure: logExposure,
            densityCurvesModel: densityCurvesModel,
            morphParams: densityCurvesMorph,
            profileType: profileType
        )
        return DensityCurves.interpolateExposureToDensity(
            logRaw,
            densityCurves: morphedCurves,
            logExposure: logExposure,
            gammaFactor: SIMD3(1.0, 1.0, 1.0)
        )
    }
}
