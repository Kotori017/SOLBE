import Foundation
import simd

/// Characteristic density curve interpolation matching `spektrafilm.model.density_curves`.
public enum DensityCurves {

    /// Interpolates log10 exposure RGB `[width * height * 3]` to CMY density using `densityCurves` (`[K][3]`)
    /// and `logExposure` (`[K]`), scaled by per-channel `gammaFactor`.
    public static func interpolateExposureToDensity(
        _ logExposureRGB: DoubleImage,
        densityCurves: [[Double]],
        logExposure: [Double],
        gammaFactor: SIMD3<Double> = SIMD3(1.0, 1.0, 1.0)
    ) -> DoubleImage {
        let k = logExposure.count
        var xAxisPerChannel = [[Double]](repeating: [Double](repeating: 0.0, count: k), count: 3)
        var yValsPerChannel = [[Double]](repeating: [Double](repeating: 0.0, count: k), count: 3)
        for c in 0..<3 {
            let invG = 1.0 / gammaFactor[c]
            for i in 0..<k {
                xAxisPerChannel[c][i] = logExposure[i] * invG
                yValsPerChannel[c][i] = densityCurves[i][c]
            }
        }
        let out = FastInterp.interpolate3Channel(
            logExposureRGB.data,
            xAxisPerChannel: xAxisPerChannel,
            yValsPerChannel: yValsPerChannel
        )
        return DoubleImage(width: logExposureRGB.width, height: logExposureRGB.height, channels: 3, data: out)
    }

    /// Interpolates total CMY density into 3 sublayer densities per channel (`[pixel * 9 + sl * 3 + ch]`).
    public static func interpDensityCMYLayers(
        _ densityCMY: DoubleImage,
        densityCurves: [[Double]],
        densityCurvesLayers: [[[Double]]], // [K][3 sublayers][3 channels]
        positiveFilm: Bool = false
    ) -> [Double] {
        let k = densityCurves.count
        let n = densityCMY.pixelCount
        var outLayers = [Double](repeating: 0.0, count: n * 9)

        for ch in 0..<3 {
            var xp = [Double](repeating: 0.0, count: k)
            for i in 0..<k {
                xp[i] = positiveFilm ? -densityCurves[i][ch] : densityCurves[i][ch]
            }
            var ySub = [[Double]](repeating: [Double](repeating: 0.0, count: k), count: 3)
            for sl in 0..<3 {
                for i in 0..<k {
                    ySub[sl][i] = densityCurvesLayers[i][sl][ch]
                }
            }
            for p in 0..<n {
                let dVal = positiveFilm ? -densityCMY.data[p * 3 + ch] : densityCMY.data[p * 3 + ch]
                for sl in 0..<3 {
                    outLayers[p * 9 + sl * 3 + ch] = FastInterp.interp1D(dVal, xp: xp, fp: ySub[sl])
                }
            }
        }
        return outLayers
    }
}
