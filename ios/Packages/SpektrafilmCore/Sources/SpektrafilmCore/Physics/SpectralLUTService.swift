import CoreFoundation

/// Spectral 2D/3D LUT caching & computation matching `spektrafilm.runtime.services.spectral_lut_compute`.
public final class SpectralLUTService {
    public let lutResolution: Int
    public var timings: [String: Double] = [:]
    public var hanatos2025Adaptation: Hanatos2025SensitivityAdaptation?
    public var inputGamutCompress: InputGamutCompressSpec = InputGamutCompressSpec()

    public var filmingTCLutMemory: SpectralUpsampling.TCLookupTable?
    public var enlargerLutMemory: FastInterpLUT.PreparedPchipLUT3D?
    public var scannerLutMemory: FastInterpLUT.PreparedPchipLUT3D?

    private var cachedFilmSensitivity: [[Double]]?
    private var cachedFilmingAdaptation: Hanatos2025SensitivityAdaptation?
    private var cachedInputGamutCompress: InputGamutCompressSpec?
    private var enlargerTestResultsMemory: [Double]?
    private var scannerTestResultsMemory: [Double]?
    private var enlargerBoundsMemory: (SIMD3<Double>, SIMD3<Double>)?
    private var scannerBoundsMemory: (SIMD3<Double>, SIMD3<Double>)?

    private let cmyTestImage = DoubleImage(
        width: 2,
        height: 2,
        channels: 3,
        data: [
            0.1, 0.2, 0.3, 0.4, 0.5, 0.6,
            0.7, 0.8, 0.9, 1.0, 1.1, 1.2,
        ]
    )

    public init(lutResolution: Int = 17) {
        self.lutResolution = lutResolution
    }

    public func setHanatos2025Adaptation(_ adaptation: Hanatos2025SensitivityAdaptation) {
        self.hanatos2025Adaptation = adaptation
        if cachedFilmingAdaptation != adaptation {
            filmingTCLutMemory = nil
            cachedFilmSensitivity = nil
            cachedFilmingAdaptation = nil
        }
    }

    public func setInputGamutCompress(_ spec: InputGamutCompressSpec) {
        if spec != inputGamutCompress {
            inputGamutCompress = spec
            filmingTCLutMemory = nil
            cachedFilmSensitivity = nil
            cachedFilmingAdaptation = nil
            cachedInputGamutCompress = nil
        }
    }

    public func getFilmingTCLut(sensitivity: [[Double]]) -> SpectralUpsampling.TCLookupTable {
        let t0 = CFAbsoluteTimeGetCurrent()
        defer { timings["SpectralLUTService.get_filming_tc_lut"] = CFAbsoluteTimeGetCurrent() - t0 }

        if let cached = filmingTCLutMemory,
           cachedFilmSensitivity == sensitivity,
           cachedFilmingAdaptation == hanatos2025Adaptation,
           cachedInputGamutCompress == inputGamutCompress {
            return cached
        }
        let adaptation = hanatos2025Adaptation ?? Hanatos2025SensitivityAdaptation(applyWindow: false, applySurface: false)
        let lut = SpectralUpsampling.computeHanatos2025TCLut(
            sensitivity: sensitivity,
            adaptation: adaptation,
            gamutCompress: inputGamutCompress
        )
        cachedFilmSensitivity = sensitivity
        cachedFilmingAdaptation = adaptation
        cachedInputGamutCompress = inputGamutCompress
        filmingTCLutMemory = lut
        return lut
    }

    public func buildLUT3D(
        steps: Int,
        xmin: SIMD3<Double>,
        xmax: SIMD3<Double>,
        spectralCalculation: (DoubleImage) -> DoubleImage
    ) -> [Double] {
        var grid = [Double](repeating: 0.0, count: steps * steps * steps * 3)
        let denom = Double(max(steps - 1, 1))
        for i in 0..<steps {
            let xr = xmin.x + (xmax.x - xmin.x) * Double(i) / denom
            for j in 0..<steps {
                let xg = xmin.y + (xmax.y - xmin.y) * Double(j) / denom
                for k in 0..<steps {
                    let xb = xmin.z + (xmax.z - xmin.z) * Double(k) / denom
                    let base = ((i * steps + j) * steps + k) * 3
                    grid[base] = xr
                    grid[base + 1] = xg
                    grid[base + 2] = xb
                }
            }
        }
        let gridImg = DoubleImage(width: steps, height: steps * steps, channels: 3, data: grid)
        return spectralCalculation(gridImg).data
    }

    private func normalizeForLUT(_ data: [Double], xmin: SIMD3<Double>, xmax: SIMD3<Double>) -> [Double] {
        let range = xmax - xmin
        let invRange = SIMD3(1.0 / range.x, 1.0 / range.y, 1.0 / range.z)
        var out = [Double](repeating: 0.0, count: data.count)
        let n = data.count / 3
        for p in 0..<n {
            let idx = p * 3
            out[idx] = (data[idx] - xmin.x) * invRange.x
            out[idx + 1] = (data[idx + 1] - xmin.y) * invRange.y
            out[idx + 2] = (data[idx + 2] - xmin.z) * invRange.z
        }
        return out
    }

    public func spectralComputeEnlarger(
        _ cmyData: DoubleImage,
        dataMin: SIMD3<Double>,
        dataMax: SIMD3<Double>,
        useLUT: Bool,
        spectralCalculation: (DoubleImage) -> DoubleImage
    ) -> DoubleImage {
        let t0 = CFAbsoluteTimeGetCurrent()
        defer { timings["SpectralLUTService.spectral_compute_enlarger"] = CFAbsoluteTimeGetCurrent() - t0 }

        guard useLUT else {
            return spectralCalculation(cmyData)
        }
        let testResults = spectralCalculation(cmyTestImage).data
        let prepared: FastInterpLUT.PreparedPchipLUT3D
        if let cached = enlargerLutMemory,
           enlargerTestResultsMemory == testResults,
           enlargerBoundsMemory?.0 == dataMin,
           enlargerBoundsMemory?.1 == dataMax {
            prepared = cached
        } else {
            let rawLut = buildLUT3D(steps: lutResolution, xmin: dataMin, xmax: dataMax, spectralCalculation: spectralCalculation)
            prepared = FastInterpLUT.preparePchipLUT3D(lut: rawLut, size: lutResolution)
            enlargerLutMemory = prepared
            enlargerTestResultsMemory = testResults
            enlargerBoundsMemory = (dataMin, dataMax)
        }
        let norm = normalizeForLUT(cmyData.data, xmin: dataMin, xmax: dataMax)
        let result = FastInterpLUT.applyPchipLUT3D(prepared, normalizedImage: norm)
        return DoubleImage(width: cmyData.width, height: cmyData.height, channels: 3, data: result)
    }

    public func spectralComputeScanner(
        _ cmyData: DoubleImage,
        dataMin: SIMD3<Double>,
        dataMax: SIMD3<Double>,
        useLUT: Bool,
        spectralCalculation: (DoubleImage) -> DoubleImage
    ) -> DoubleImage {
        let t0 = CFAbsoluteTimeGetCurrent()
        defer { timings["SpectralLUTService.spectral_compute_scanner"] = CFAbsoluteTimeGetCurrent() - t0 }

        guard useLUT else {
            return spectralCalculation(cmyData)
        }
        let testResults = spectralCalculation(cmyTestImage).data
        let prepared: FastInterpLUT.PreparedPchipLUT3D
        if let cached = scannerLutMemory,
           scannerTestResultsMemory == testResults,
           scannerBoundsMemory?.0 == dataMin,
           scannerBoundsMemory?.1 == dataMax {
            prepared = cached
        } else {
            let rawLut = buildLUT3D(steps: lutResolution, xmin: dataMin, xmax: dataMax, spectralCalculation: spectralCalculation)
            prepared = FastInterpLUT.preparePchipLUT3D(lut: rawLut, size: lutResolution)
            scannerLutMemory = prepared
            scannerTestResultsMemory = testResults
            scannerBoundsMemory = (dataMin, dataMax)
        }
        let norm = normalizeForLUT(cmyData.data, xmin: dataMin, xmax: dataMax)
        let result = FastInterpLUT.applyPchipLUT3D(prepared, normalizedImage: norm)
        return DoubleImage(width: cmyData.width, height: cmyData.height, channels: 3, data: result)
    }
}
