import Foundation

public enum ScannerModel: String, Codable, Sendable, Equatable, CaseIterable, Identifiable {
    case hs1800 = "hs1800"
    case sp3000 = "sp3000"
    case flextightX5 = "flextight_x5"
    case drum = "drum"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .hs1800: return "Noritsu HS-1800"
        case .sp3000: return "Fujifilm SP-3000"
        case .flextightX5: return "Hasselblad Flextight X5"
        case .drum: return "Drum Scanner"
        }
    }
}

/// Physical scanner profile specifications for digital scanning mode.
///
/// Estimation rule for `lensBlurUM`:
/// - For scanners with published USAF-1951 resolution `f` (lp/mm), total Gaussian PSF is derived
///   from MTF(f) = exp(-2π² σ_total² f²) = 0.18 (σ_total = 294.7 / f µm), and CCD aperture
///   `σ_ap = p / √12` (or circular drum `d / 4`) is subtracted in quadrature:
///     `lensBlurUM = sqrt(max(σ_total² - σ_ap², 0))`
/// - Exception: SP-3000 has no published USAF MTF; its value is inverse-fitted from
///   `sp3000_compare.md` (`0.70 px × 6.84 µm = 4.79 µm` total, minus `σ_ap = 1.97 µm` -> `4.36 µm`).
///
public struct ScannerProfileSpec: Sendable {
    // Unmixed and balanced channels use linear sRGB/D65 (the NR and USM luminance basis).
    static let workingColorSpace = "sRGB"

    public let model: ScannerModel
    public let nativePitch135UM: Double
    public let isCircularAperture: Bool
    public let lensBlurUM: Double
    public let spectralBandsNM: (r: SIMD2<Double>, g: SIMD2<Double>, b: SIMD2<Double>)
    /// Fixed per-scanner 3×3 unmixing matrix rows (row-normalized to preserve neutral gray; estimated from representative C-41 dye cross-talk, confidence: 低).
    public let fixedUnmixingRow0: SIMD3<Double>
    public let fixedUnmixingRow1: SIMD3<Double>
    public let fixedUnmixingRow2: SIMD3<Double>
    /// Nominal negative characteristic-curve gamma assumed by the scanner inversion stage (C-41 ≈ 0.62; confidence: 中).
    public let nominalNegativeGamma: Double
    /// Output-referred negative S-curve midtone slope (print/lab emulation anchored at 18.4% midgray; 0 disables).
    /// Grounded in RA-4 print sensitometry (`γ_neg × γ_paper ≈ 1.3–1.55`) and Bartleson-Breneman / Hunt surround gamma.
    public let outputToneGamma: Double
    /// Asymptotic shadow reflection density ceiling `D_max` (OD) of the logistic output S-curve (RA-4 paper ≈ 2.1–2.3 OD).
    public let outputToneDMax: Double
    public let autoBalanceStrength: Double
    public let chromaNREnabled: Bool
    public let chromaNRAmount: Double
    public let chromaNRSigmaUM: Double
    public let unsharpMaskEnabled: Bool
    public let unsharpMaskSigmaUM: Double
    public let unsharpMaskAmount: Double
    public let sourceNote: String
    public let confidenceNote: String

    public func nativePitchUM(forFilmFormatMM formatMM: Double) -> Double {
        guard nativePitch135UM > 0.0 else { return 0.0 }
        guard formatMM > 35 else { return nativePitch135UM }
        switch model {
        // Estimate 120 carrier pitch from 56 mm across the frame, not the film roll length.
        case .hs1800: return 56_000 / 4824.0 // Noritsu HS-1800 brochure, 6×4.5 (4824×3533).
        case .sp3000: return 56_000 / 3637.0 // Brighton Film Lab SP-3000 FAQ, 6×6 large.
        case .flextightX5:
            // Flextight X1/X5 manual, original holders: 60×60–70 and 4×5 inch.
            return 25_400 / (formatMM >= 120 ? 2040.0 : 3200.0)
        case .drum: return nativePitch135UM
        }
    }

    public func apertureSigmaUM(forFilmFormatMM formatMM: Double) -> Double {
        let p = nativePitchUM(forFilmFormatMM: formatMM)
        guard p > 0.0 else { return 0.0 }
        return isCircularAperture ? (p / 4.0) : (p / sqrt(12.0))
    }

    public func effectiveOpticalBlurUM(lensBlurOverrideUM: Double, filmFormatMM: Double) -> Double {
        let lens = max(lensBlurOverrideUM, 0.0)
        // Square CCD apertures are integrated by ScannerSamplingAxis. Approximate the drum
        // spot by a Gaussian with the same second moment before point sampling.
        let ap = isCircularAperture ? apertureSigmaUM(forFilmFormatMM: filmFormatMM) : 0
        return sqrt(lens * lens + ap * ap)
    }

    /// Evaluates normalized Gaussian spectral band weights for R/G/B scanner channels across `wavelengths`.
    public func spectralWeights(wavelengths: [Double]) -> (weights: [[Double]], invNorm: SIMD3<Double>) {
        let bands = [spectralBandsNM.r, spectralBandsNM.g, spectralBandsNM.b]
        var wMat = [[Double]](repeating: [0.0, 0.0, 0.0], count: wavelengths.count)
        var norms = SIMD3<Double>.zero
        for (i, wl) in wavelengths.enumerated() {
            for ch in 0..<3 {
                let sigma = max(bands[ch].y / 2.354820045, 1.0)
                let z = (wl - bands[ch].x) / sigma
                let val = exp(-0.5 * z * z)
                wMat[i][ch] = val
                norms[ch] += val
            }
        }
        let invNorm = SIMD3<Double>(
            norms.x > 0.0 ? (1.0 / norms.x) : 1.0,
            norms.y > 0.0 ? (1.0 / norms.y) : 1.0,
            norms.z > 0.0 ? (1.0 / norms.z) : 1.0
        )
        return (wMat, invNorm)
    }

    /// Integrates spectral `baseDensity(λ)` (including the orange mask) through each scanner channel's band:
    /// `D_base,c = -log10(Σ_λ 10^(-baseDensity(λ)) · w_c(λ) / Σ_λ w_c(λ))`.
    public func spectralBaseDensity(baseDensity: [Double], wavelengths: [Double]) -> SIMD3<Double> {
        let wlCount = min(baseDensity.count, wavelengths.count)
        guard wlCount > 0 else { return .zero }
        let (wMat, invNorm) = spectralWeights(wavelengths: wavelengths)
        var acc = SIMD3<Double>.zero
        for i in 0..<wlCount {
            let bd = baseDensity[i]
            if bd.isNaN { continue }
            let t = pow(10.0, -bd)
            if t.isFinite {
                acc.x += t * wMat[i][0]
                acc.y += t * wMat[i][1]
                acc.z += t * wMat[i][2]
            }
        }
        return SIMD3<Double>(
            -log10(max(acc.x * invNorm.x, 1e-6)),
            -log10(max(acc.y * invNorm.y, 1e-6)),
            -log10(max(acc.z * invNorm.z, 1e-6))
        )
    }

    func endpointDensities(film: Profile) -> (base: SIMD3<Double>, maximum: SIMD3<Double>) {
        let wavelengths = SpectralTables.shared.wavelengths
        let base = film.data.baseDensity
        let dye = NanMath.nanMaxAxis0(film.data.densityCurves)
        let maximum = zip(base, film.data.channelDensity).map { d, row in
            d + dye.x * row[0] + dye.y * row[1] + dye.z * row[2]
        }
        return (spectralBaseDensity(baseDensity: base, wavelengths: wavelengths),
                spectralBaseDensity(baseDensity: maximum, wavelengths: wavelengths))
    }

    /// Computes the scanner's physical reference density `-log10(T_midgray)` from the film's
    /// 18.4% midgray spectral density `D_midgray(λ)` integrated through this scanner's RGB bands.
    public func spectralMidgrayReferenceDensity(midgraySpectralDensity: [Double], wavelengths: [Double]) -> SIMD3<Double> {
        spectralBaseDensity(baseDensity: midgraySpectralDensity, wavelengths: wavelengths)
    }

    public static func spec(for model: ScannerModel) -> ScannerProfileSpec {
        switch model {
        case .hs1800:
            return ScannerProfileSpec(
                model: .hs1800,
                nativePitch135UM: 5.32,
                isCircularAperture: false,
                lensBlurUM: 2.86,
                spectralBandsNM: (SIMD2(645.0, 20.0), SIMD2(540.0, 20.0), SIMD2(450.0, 20.0)),
                fixedUnmixingRow0: SIMD3( 1.028, -0.028,  0.000),
                fixedUnmixingRow1: SIMD3(-0.022,  1.050, -0.028),
                fixedUnmixingRow2: SIMD3( 0.000, -0.032,  1.032),
                nominalNegativeGamma: 0.62,
                outputToneGamma: 1.40,
                outputToneDMax: 2.20,
                autoBalanceStrength: 0.65,
                chromaNREnabled: false,
                chromaNRAmount: 0.0,
                chromaNRSigmaUM: 12.0,
                unsharpMaskEnabled: false,
                unsharpMaskSigmaUM: 4.0,
                unsharpMaskAmount: 0.0,
                sourceNote: "HS-1800 Brochure; FilmScanner.info (USAF 4600 ppi); EZ Controller DSA",
                confidenceNote: "Pitch: 高, USAF解像力: 高, lensBlurUM(MTF 0.18規則): 低, LED波長: 低, NR/USM既定OFF: 高"
            )
        case .sp3000:
            return ScannerProfileSpec(
                model: .sp3000,
                nativePitch135UM: 6.84,
                isCircularAperture: false,
                lensBlurUM: 4.36,
                spectralBandsNM: (SIMD2(645.0, 20.0), SIMD2(540.0, 20.0), SIMD2(450.0, 20.0)),
                fixedUnmixingRow0: SIMD3( 1.028, -0.028,  0.000),
                fixedUnmixingRow1: SIMD3(-0.022,  1.050, -0.028),
                fixedUnmixingRow2: SIMD3( 0.000, -0.032,  1.032),
                nominalNegativeGamma: 0.62,
                outputToneGamma: 1.55,
                outputToneDMax: 2.25,
                autoBalanceStrength: 0.85,
                chromaNREnabled: true,
                chromaNRAmount: 0.85,
                chromaNRSigmaUM: 17.0,
                unsharpMaskEnabled: true,
                unsharpMaskSigmaUM: 6.0,
                unsharpMaskAmount: 0.45,
                sourceNote: "SP-3000 Manual (manualshive p.35); FDi V4.5 EXIF 5108×3507; sp3000_compare.md",
                confidenceNote: "Pitch: 高, Grain Control存在: 中(FDi常時ON未確認), 強さ・波長・lensBlurUM(逆算): 低"
            )
        case .flextightX5:
            return ScannerProfileSpec(
                model: .flextightX5,
                nativePitch135UM: 35_000 / 8000.0, // X5 long edge, 8000 samples on the simulated 35 mm frame.
                isCircularAperture: false,
                lensBlurUM: 1.90,
                spectralBandsNM: (SIMD2(615.0, 70.0), SIMD2(535.0, 65.0), SIMD2(455.0, 60.0)),
                fixedUnmixingRow0: SIMD3( 1.075, -0.075,  0.000),
                fixedUnmixingRow1: SIMD3(-0.060,  1.150, -0.090),
                fixedUnmixingRow2: SIMD3( 0.000, -0.110,  1.110),
                nominalNegativeGamma: 0.62,
                outputToneGamma: 1.25,
                outputToneDMax: 2.35,
                autoBalanceStrength: 0.35,
                chromaNREnabled: false,
                chromaNRAmount: 0.0,
                chromaNRSigmaUM: 8.0,
                unsharpMaskEnabled: false,
                unsharpMaskSigmaUM: 3.0,
                unsharpMaskAmount: 0.0,
                sourceNote: "X1/X5 Brochure; FilmScanner.info X5 (USAF 6900 ppi); flexdrum RE",
                confidenceNote: "Pitch: 高, USAF解像力: 高, KLI-8023: 中, lensBlurUM(MTF 0.18規則): 低, 分光波長: 低"
            )
        case .drum:
            return ScannerProfileSpec(
                model: .drum,
                nativePitch135UM: 10.0,
                isCircularAperture: true,
                lensBlurUM: 1.07,
                spectralBandsNM: (SIMD2(625.0, 60.0), SIMD2(535.0, 55.0), SIMD2(455.0, 50.0)),
                fixedUnmixingRow0: SIMD3( 1.062, -0.062,  0.000),
                fixedUnmixingRow1: SIMD3(-0.050,  1.125, -0.075),
                fixedUnmixingRow2: SIMD3( 0.000, -0.090,  1.090),
                nominalNegativeGamma: 0.62,
                outputToneGamma: 1.20,
                outputToneDMax: 2.45,
                autoBalanceStrength: 0.0,
                chromaNREnabled: false,
                chromaNRAmount: 0.0,
                chromaNRSigmaUM: 6.0,
                unsharpMaskEnabled: false,
                unsharpMaskSigmaUM: 2.5,
                unsharpMaskAmount: 0.0,
                sourceNote: "Tango XL / Aztek Premier specs; drumscanning.co.uk (10 µm aperture)",
                confidenceNote: "開口径10µm: 高, 色NRなし: 高, lensBlurUM(MTF 0.18規則): 低, PMT分光波長: 低"
            )
        }
    }
}

public struct ScannerParams: Codable, Sendable, Equatable {
    public struct Optics: Codable, Sendable, Equatable {
        public var lensBlurUM: Double
        public var chromaNREnabled: Bool
        public var chromaNRAmount: Double
        public var chromaNRSigmaUM: Double
        public var unsharpMaskEnabled: Bool
        public var unsharpMaskSigmaUM: Double
        public var unsharpMaskAmount: Double
        /// Lab scanners set black/white points automatically on digital scans; the print path leaves them off.
        public var whiteCorrection: Bool
        public var blackCorrection: Bool

        public init(
            lensBlurUM: Double,
            chromaNREnabled: Bool,
            chromaNRAmount: Double,
            chromaNRSigmaUM: Double,
            unsharpMaskEnabled: Bool,
            unsharpMaskSigmaUM: Double,
            unsharpMaskAmount: Double,
            whiteCorrection: Bool,
            blackCorrection: Bool
        ) {
            self.lensBlurUM = lensBlurUM
            self.chromaNREnabled = chromaNREnabled
            self.chromaNRAmount = chromaNRAmount
            self.chromaNRSigmaUM = chromaNRSigmaUM
            self.unsharpMaskEnabled = unsharpMaskEnabled
            self.unsharpMaskSigmaUM = unsharpMaskSigmaUM
            self.unsharpMaskAmount = unsharpMaskAmount
            self.whiteCorrection = whiteCorrection
            self.blackCorrection = blackCorrection
        }

        enum CodingKeys: String, CodingKey {
            case lensBlurUM, chromaNREnabled, chromaNRAmount, chromaNRSigmaUM
            case unsharpMaskEnabled, unsharpMaskSigmaUM, unsharpMaskAmount
            case whiteCorrection, blackCorrection
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            lensBlurUM = try c.decode(Double.self, forKey: .lensBlurUM)
            chromaNREnabled = try c.decode(Bool.self, forKey: .chromaNREnabled)
            chromaNRAmount = try c.decode(Double.self, forKey: .chromaNRAmount)
            chromaNRSigmaUM = try c.decode(Double.self, forKey: .chromaNRSigmaUM)
            unsharpMaskEnabled = try c.decode(Bool.self, forKey: .unsharpMaskEnabled)
            unsharpMaskSigmaUM = try c.decode(Double.self, forKey: .unsharpMaskSigmaUM)
            unsharpMaskAmount = try c.decode(Double.self, forKey: .unsharpMaskAmount)
            whiteCorrection = try c.decodeIfPresent(Bool.self, forKey: .whiteCorrection) ?? false
            blackCorrection = try c.decodeIfPresent(Bool.self, forKey: .blackCorrection) ?? false
        }
    }

    public var optics: Optics {
        get {
            Optics(
                lensBlurUM: lensBlurUM,
                chromaNREnabled: chromaNREnabled,
                chromaNRAmount: chromaNRAmount,
                chromaNRSigmaUM: chromaNRSigmaUM,
                unsharpMaskEnabled: unsharpMaskEnabled,
                unsharpMaskSigmaUM: unsharpMaskSigmaUM,
                unsharpMaskAmount: unsharpMaskAmount,
                whiteCorrection: whiteCorrection,
                blackCorrection: blackCorrection
            )
        }
        set {
            lensBlurUM = newValue.lensBlurUM
            chromaNREnabled = newValue.chromaNREnabled
            chromaNRAmount = newValue.chromaNRAmount
            chromaNRSigmaUM = newValue.chromaNRSigmaUM
            unsharpMaskEnabled = newValue.unsharpMaskEnabled
            unsharpMaskSigmaUM = newValue.unsharpMaskSigmaUM
            unsharpMaskAmount = newValue.unsharpMaskAmount
            whiteCorrection = newValue.whiteCorrection
            blackCorrection = newValue.blackCorrection
        }
    }

    public var isBypassed: Bool { optics == ScannerParams().optics }

    public var scannerModel: ScannerModel
    public var lensBlurUM: Double
    public var whiteCorrection: Bool
    public var blackCorrection: Bool
    public var whiteLevel: Double
    public var blackLevel: Double
    /// Relative output tone-curve contrast strength (`0.0` = flat linear, `1.0` = scanner lab default, `1.5` = high contrast).
    public var toneContrast: Double
    public var chromaNREnabled: Bool
    public var chromaNRAmount: Double
    public var chromaNRSigmaUM: Double
    public var unsharpMaskEnabled: Bool
    public var unsharpMaskSigmaUM: Double
    public var unsharpMaskAmount: Double

    enum CodingKeys: String, CodingKey {
        case scannerModel = "scanner_model"
        case lensBlurUM = "lens_blur_um"
        case whiteCorrection = "white_correction"
        case blackCorrection = "black_correction"
        case whiteLevel = "white_level"
        case blackLevel = "black_level"
        case toneContrast = "tone_contrast"
        case chromaNREnabled = "chroma_nr_enabled"
        case chromaNRAmount = "chroma_nr_amount"
        case chromaNRSigmaUM = "chroma_nr_sigma_um"
        case unsharpMaskEnabled = "unsharp_mask_enabled"
        case unsharpMaskSigmaUM = "unsharp_mask_sigma_um"
        case unsharpMaskAmount = "unsharp_mask_amount"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let def = ScannerParams()
        let model = try c.decodeIfPresent(String.self, forKey: .scannerModel)
        self.scannerModel = model.flatMap(ScannerModel.init(rawValue:)) ?? .hs1800
        self.lensBlurUM = max(try c.decodeIfPresent(Double.self, forKey: .lensBlurUM) ?? def.lensBlurUM, 0.0)
        self.whiteCorrection = try c.decodeIfPresent(Bool.self, forKey: .whiteCorrection) ?? def.whiteCorrection
        self.blackCorrection = try c.decodeIfPresent(Bool.self, forKey: .blackCorrection) ?? def.blackCorrection
        self.whiteLevel = try c.decodeIfPresent(Double.self, forKey: .whiteLevel) ?? def.whiteLevel
        self.blackLevel = try c.decodeIfPresent(Double.self, forKey: .blackLevel) ?? def.blackLevel
        self.toneContrast = min(max(try c.decodeIfPresent(Double.self, forKey: .toneContrast) ?? def.toneContrast, 0.0), 3.0)
        self.chromaNREnabled = try c.decodeIfPresent(Bool.self, forKey: .chromaNREnabled) ?? false
        self.chromaNRAmount = max(try c.decodeIfPresent(Double.self, forKey: .chromaNRAmount) ?? 0.0, 0.0)
        self.chromaNRSigmaUM = max(try c.decodeIfPresent(Double.self, forKey: .chromaNRSigmaUM) ?? def.chromaNRSigmaUM, 0.0)
        self.unsharpMaskEnabled = try c.decodeIfPresent(Bool.self, forKey: .unsharpMaskEnabled) ?? def.unsharpMaskEnabled
        self.unsharpMaskSigmaUM = max(try c.decodeIfPresent(Double.self, forKey: .unsharpMaskSigmaUM) ?? def.unsharpMaskSigmaUM, 0.0)
        self.unsharpMaskAmount = max(try c.decodeIfPresent(Double.self, forKey: .unsharpMaskAmount) ?? def.unsharpMaskAmount, 0.0)
    }

    public mutating func applyProfileDefaults(for model: ScannerModel) {
        let s = ScannerProfileSpec.spec(for: model)
        scannerModel = model
        lensBlurUM = s.lensBlurUM
        chromaNREnabled = s.chromaNREnabled
        chromaNRAmount = s.chromaNRAmount
        chromaNRSigmaUM = s.chromaNRSigmaUM
        unsharpMaskEnabled = s.unsharpMaskEnabled
        unsharpMaskSigmaUM = s.unsharpMaskSigmaUM
        unsharpMaskAmount = s.unsharpMaskAmount
        whiteCorrection = true
        blackCorrection = true
    }

    /// Neutral optics represent the print path without a scanner.
    public init(
        scannerModel: ScannerModel = .hs1800,
        lensBlurUM: Double = 0.0,
        whiteCorrection: Bool = false,
        blackCorrection: Bool = false,
        whiteLevel: Double = 0.98,
        blackLevel: Double = 0.01,
        toneContrast: Double = 1.0,
        chromaNREnabled: Bool = false,
        chromaNRAmount: Double = 0.0,
        chromaNRSigmaUM: Double = ScannerProfileSpec.spec(for: .hs1800).chromaNRSigmaUM,
        unsharpMaskEnabled: Bool = false,
        unsharpMaskSigmaUM: Double = ScannerProfileSpec.spec(for: .hs1800).unsharpMaskSigmaUM,
        unsharpMaskAmount: Double = 0.0
    ) {
        self.scannerModel = scannerModel
        self.lensBlurUM = max(lensBlurUM, 0.0)
        self.whiteCorrection = whiteCorrection
        self.blackCorrection = blackCorrection
        self.whiteLevel = whiteLevel
        self.blackLevel = blackLevel
        self.toneContrast = min(max(toneContrast, 0.0), 3.0)
        self.chromaNREnabled = chromaNREnabled
        self.chromaNRAmount = max(chromaNRAmount, 0.0)
        self.chromaNRSigmaUM = max(chromaNRSigmaUM, 0.0)
        self.unsharpMaskEnabled = unsharpMaskEnabled
        self.unsharpMaskSigmaUM = max(unsharpMaskSigmaUM, 0.0)
        self.unsharpMaskAmount = max(unsharpMaskAmount, 0.0)
    }
}
