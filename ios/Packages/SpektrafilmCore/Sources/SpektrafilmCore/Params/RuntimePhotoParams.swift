import Foundation

public struct InputGamutCompressSpec: Codable, Sendable, Equatable {
    public var active: Bool
    public var algorithm: String // "xy" or "oklch"
    public var knee: SIMD3<Double> // (threshold, limit, power)

    public init(
        active: Bool = true,
        algorithm: String = "xy",
        knee: SIMD3<Double> = SIMD3(0.0, 1.0, 6.0)
    ) {
        self.active = active
        self.algorithm = algorithm
        self.knee = knee
    }
}

public struct OutputGamutCompressSpec: Codable, Sendable, Equatable {
    public var algorithm: String // "off", "aces_rgc", "oklch", "oklrab", "jzazbz", "cam16ucs"
    public var knee: SIMD3<Double> // (threshold, limit, power)
    public var lightnessCompression: SIMD3<Double>? // (threshold, limit, power) or nil

    public var active: Bool { algorithm != "off" }

    enum CodingKeys: String, CodingKey {
        case algorithm
        case knee
        case lightnessCompression = "lightness_compression"
    }

    public init(
        algorithm: String = "oklch",
        knee: SIMD3<Double> = SIMD3(0.0, 1.0, 6.0),
        lightnessCompression: SIMD3<Double>? = SIMD3(0.7, 1.0, 2.2)
    ) {
        self.algorithm = algorithm
        self.knee = knee
        self.lightnessCompression = lightnessCompression
    }
}

public struct PrintCurvesMorphParams: Codable, Sendable, Equatable {
    public var active: Bool
    public var gammaFactor: Double
    public var gammaFactorFast: Double
    public var gammaFactorSlow: Double
    public var gammaFactorRed: Double
    public var gammaFactorGreen: Double
    public var gammaFactorBlue: Double
    public var developerExhaustion: Double

    enum CodingKeys: String, CodingKey {
        case active
        case gammaFactor = "gamma_factor"
        case gammaFactorFast = "gamma_factor_fast"
        case gammaFactorSlow = "gamma_factor_slow"
        case gammaFactorRed = "gamma_factor_red"
        case gammaFactorGreen = "gamma_factor_green"
        case gammaFactorBlue = "gamma_factor_blue"
        case developerExhaustion = "developer_exhaustion"
    }

    public init(
        active: Bool = false,
        gammaFactor: Double = 1.0,
        gammaFactorFast: Double = 1.0,
        gammaFactorSlow: Double = 1.0,
        gammaFactorRed: Double = 1.0,
        gammaFactorGreen: Double = 1.0,
        gammaFactorBlue: Double = 1.0,
        developerExhaustion: Double = 0.0
    ) {
        self.active = active
        self.gammaFactor = gammaFactor
        self.gammaFactorFast = gammaFactorFast
        self.gammaFactorSlow = gammaFactorSlow
        self.gammaFactorRed = gammaFactorRed
        self.gammaFactorGreen = gammaFactorGreen
        self.gammaFactorBlue = gammaFactorBlue
        self.developerExhaustion = developerExhaustion
    }
}

public struct DiffusionFilterParams: Codable, Sendable, Equatable {
    public var active: Bool
    public var filterFamily: String
    public var strength: Double
    public var spatialScale: Double
    public var haloWarmth: Double
    public var coreIntensity: Double
    public var coreSize: Double
    public var haloIntensity: Double
    public var haloSize: Double
    public var bloomIntensity: Double
    public var bloomSize: Double

    enum CodingKeys: String, CodingKey {
        case active
        case filterFamily = "filter_family"
        case strength
        case spatialScale = "spatial_scale"
        case haloWarmth = "halo_warmth"
        case coreIntensity = "core_intensity"
        case coreSize = "core_size"
        case haloIntensity = "halo_intensity"
        case haloSize = "halo_size"
        case bloomIntensity = "bloom_intensity"
        case bloomSize = "bloom_size"
    }

    public init(
        active: Bool = false,
        filterFamily: String = "glimmerglass",
        strength: Double = 0.5,
        spatialScale: Double = 1.0,
        haloWarmth: Double = 0.0,
        coreIntensity: Double = 1.0,
        coreSize: Double = 1.0,
        haloIntensity: Double = 1.0,
        haloSize: Double = 1.0,
        bloomIntensity: Double = 1.0,
        bloomSize: Double = 1.0
    ) {
        self.active = active
        self.filterFamily = filterFamily
        self.strength = strength
        self.spatialScale = spatialScale
        self.haloWarmth = haloWarmth
        self.coreIntensity = coreIntensity
        self.coreSize = coreSize
        self.haloIntensity = haloIntensity
        self.haloSize = haloSize
        self.bloomIntensity = bloomIntensity
        self.bloomSize = bloomSize
    }
}

public struct CameraParams: Codable, Sendable, Equatable {
    public var exposureCompensationEV: Double
    public var autoExposure: Bool
    public var autoExposureMethod: String
    public var lensBlurUM: Double
    public var filmFormatMM: Double
    public var filterUV: SIMD3<Double>
    public var filterIR: SIMD3<Double>
    public var diffusionFilter: DiffusionFilterParams

    enum CodingKeys: String, CodingKey {
        case exposureCompensationEV = "exposure_compensation_ev"
        case autoExposure = "auto_exposure"
        case autoExposureMethod = "auto_exposure_method"
        case lensBlurUM = "lens_blur_um"
        case filmFormatMM = "film_format_mm"
        case filterUV = "filter_uv"
        case filterIR = "filter_ir"
        case diffusionFilter = "diffusion_filter"
    }

    public init(
        exposureCompensationEV: Double = 0.0,
        autoExposure: Bool = true,
        autoExposureMethod: String = "center_weighted",
        lensBlurUM: Double = 0.0,
        filmFormatMM: Double = 35.0,
        filterUV: SIMD3<Double> = SIMD3(0.0, 410.0, 8.0),
        filterIR: SIMD3<Double> = SIMD3(0.0, 675.0, 15.0),
        diffusionFilter: DiffusionFilterParams = DiffusionFilterParams()
    ) {
        self.exposureCompensationEV = exposureCompensationEV
        self.autoExposure = autoExposure
        self.autoExposureMethod = autoExposureMethod
        self.lensBlurUM = lensBlurUM
        self.filmFormatMM = filmFormatMM
        self.filterUV = filterUV
        self.filterIR = filterIR
        self.diffusionFilter = diffusionFilter
    }
}

public struct EnlargerParams: Codable, Sendable, Equatable {
    // Film σ at f/8, 550 nm, 152.4/35×: 2.27 µm diffraction plus ~2.3 µm residual in quadrature
    // (APO-Rodagon 50/2.8, 10× f/5.6, MTF ≈ 0.4 at 80 lp/mm, Photo.net thread 1606).
    public static let referenceLensBlurUM = 3.2
    // Paper σ from exposure MTF ≈ 0.39 at 100 cy/mm (Engeldrum, PICS 2003, Fig. 3, generic paper proxy).
    public static let referencePaperBlurUM = 2.2

    public var illuminant: String
    public var printExposure: Double
    public var printExposureCompensation: Bool
    public var normalizePrintExposure: Bool
    public var yFilterShift: Double
    public var mFilterShift: Double
    public var yFilterNeutral: Double
    public var mFilterNeutral: Double
    public var cFilterNeutral: Double
    /// Enlarger lens blur σ on the film plane (µm), applied once on linear print exposure.
    public var lensBlurUM: Double
    /// Print-paper turbidity blur σ on the paper plane (µm), projected to the film plane via enlargement magnification `M = printLongEdgeMM / filmFormatMM`.
    public var paperBlurUM: Double
    /// Print paper long edge (mm) used to compute enlargement magnification `M` (default 152.4 mm = 4×6 in).
    public var printLongEdgeMM: Double
    public var diffusionFilter: DiffusionFilterParams
    public var preflashExposure: Double
    public var preflashYFilterShift: Double
    public var preflashMFilterShift: Double

    /// Combined film-plane Gaussian blur σ (µm): `sqrt(lensBlurUM^2 + (paperBlurUM / M)^2)`.
    public func effectiveFilmPlaneBlurUM(filmFormatMM: Double) -> Double {
        let lens = max(lensBlurUM, 0.0)
        let paper = max(paperBlurUM, 0.0)
        guard paper > 0.0 else { return lens }
        let mag = max(printLongEdgeMM / max(filmFormatMM, 1e-6), 1e-6)
        let paperOnFilm = paper / mag
        return sqrt(lens * lens + paperOnFilm * paperOnFilm)
    }

    enum CodingKeys: String, CodingKey {
        case illuminant
        case printExposure = "print_exposure"
        case printExposureCompensation = "print_exposure_compensation"
        case normalizePrintExposure = "normalize_print_exposure"
        case yFilterShift = "y_filter_shift"
        case mFilterShift = "m_filter_shift"
        case yFilterNeutral = "y_filter_neutral"
        case mFilterNeutral = "m_filter_neutral"
        case cFilterNeutral = "c_filter_neutral"
        case lensBlurUM = "lens_blur_um"
        case paperBlurUM = "paper_blur_um"
        case printLongEdgeMM = "print_long_edge_mm"
        case diffusionFilter = "diffusion_filter"
        case preflashExposure = "preflash_exposure"
        case preflashYFilterShift = "preflash_y_filter_shift"
        case preflashMFilterShift = "preflash_m_filter_shift"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let def = EnlargerParams()
        self.illuminant = try c.decodeIfPresent(String.self, forKey: .illuminant) ?? def.illuminant
        self.printExposure = try c.decodeIfPresent(Double.self, forKey: .printExposure) ?? def.printExposure
        self.printExposureCompensation = try c.decodeIfPresent(Bool.self, forKey: .printExposureCompensation) ?? def.printExposureCompensation
        self.normalizePrintExposure = try c.decodeIfPresent(Bool.self, forKey: .normalizePrintExposure) ?? def.normalizePrintExposure
        self.yFilterShift = try c.decodeIfPresent(Double.self, forKey: .yFilterShift) ?? def.yFilterShift
        self.mFilterShift = try c.decodeIfPresent(Double.self, forKey: .mFilterShift) ?? def.mFilterShift
        self.yFilterNeutral = try c.decodeIfPresent(Double.self, forKey: .yFilterNeutral) ?? def.yFilterNeutral
        self.mFilterNeutral = try c.decodeIfPresent(Double.self, forKey: .mFilterNeutral) ?? def.mFilterNeutral
        self.cFilterNeutral = try c.decodeIfPresent(Double.self, forKey: .cFilterNeutral) ?? def.cFilterNeutral
        self.lensBlurUM = max(try c.decodeIfPresent(Double.self, forKey: .lensBlurUM) ?? def.lensBlurUM, 0.0)
        self.paperBlurUM = max(try c.decodeIfPresent(Double.self, forKey: .paperBlurUM) ?? def.paperBlurUM, 0.0)
        self.printLongEdgeMM = max(try c.decodeIfPresent(Double.self, forKey: .printLongEdgeMM) ?? def.printLongEdgeMM, 1.0)
        self.diffusionFilter = try c.decodeIfPresent(DiffusionFilterParams.self, forKey: .diffusionFilter) ?? def.diffusionFilter
        self.preflashExposure = try c.decodeIfPresent(Double.self, forKey: .preflashExposure) ?? def.preflashExposure
        self.preflashYFilterShift = try c.decodeIfPresent(Double.self, forKey: .preflashYFilterShift) ?? def.preflashYFilterShift
        self.preflashMFilterShift = try c.decodeIfPresent(Double.self, forKey: .preflashMFilterShift) ?? def.preflashMFilterShift
    }

    public init(
        illuminant: String = "TH-KG3",
        printExposure: Double = 1.0,
        printExposureCompensation: Bool = true,
        normalizePrintExposure: Bool = true,
        yFilterShift: Double = 0.0,
        mFilterShift: Double = 0.0,
        yFilterNeutral: Double = 55.0,
        mFilterNeutral: Double = 65.0,
        cFilterNeutral: Double = 0.0,
        lensBlurUM: Double = EnlargerParams.referenceLensBlurUM,
        paperBlurUM: Double = EnlargerParams.referencePaperBlurUM,
        printLongEdgeMM: Double = 152.4,
        diffusionFilter: DiffusionFilterParams = DiffusionFilterParams(),
        preflashExposure: Double = 0.0,
        preflashYFilterShift: Double = 0.0,
        preflashMFilterShift: Double = 0.0
    ) {
        self.illuminant = illuminant
        self.printExposure = printExposure
        self.printExposureCompensation = printExposureCompensation
        self.normalizePrintExposure = normalizePrintExposure
        self.yFilterShift = yFilterShift
        self.mFilterShift = mFilterShift
        self.yFilterNeutral = yFilterNeutral
        self.mFilterNeutral = mFilterNeutral
        self.cFilterNeutral = cFilterNeutral
        self.lensBlurUM = max(lensBlurUM, 0.0)
        self.paperBlurUM = max(paperBlurUM, 0.0)
        self.printLongEdgeMM = max(printLongEdgeMM, 1.0)
        self.diffusionFilter = diffusionFilter
        self.preflashExposure = preflashExposure
        self.preflashYFilterShift = preflashYFilterShift
        self.preflashMFilterShift = preflashMFilterShift
    }
}

public enum FilmAspectRatio: String, CaseIterable, Codable, Hashable, Sendable {
    case square = "1:1"
    case sixSeven = "6:7"
    case threeFour = "3:4"
    case twoThree = "2:3"
    case sixteenNine = "16:9"

    private var shortToLong: Double {
        switch self {
        case .square: 1
        case .sixSeven: 6.0 / 7.0
        case .threeFour: 3.0 / 4.0
        case .twoThree: 2.0 / 3.0
        case .sixteenNine: 9.0 / 16.0
        }
    }

    public static func closest(width: Int, height: Int) -> Self? {
        guard width > 0, height > 0 else { return nil }
        let ratio = Double(min(width, height)) / Double(max(width, height))
        return allCases.min { abs($0.shortToLong - ratio) < abs($1.shortToLong - ratio) }
    }

    public func cropRect(width: Int, height: Int) -> (x: Int, y: Int, width: Int, height: Int) {
        guard width > 0, height > 0 else { return (0, 0, width, height) }
        let short = Double(min(width, height))
        let long = Double(max(width, height))
        let cropShort = min(Int(short), max(1, Int((long * shortToLong).rounded())))
        let cropLong = min(Int(long), Int((short / shortToLong).rounded()))
        let cropWidth = width >= height ? cropLong : cropShort
        let cropHeight = width >= height ? cropShort : cropLong
        return ((width - cropWidth) / 2, (height - cropHeight) / 2, cropWidth, cropHeight)
    }
}

public struct IOParams: Codable, Sendable, Equatable {
    public var inputColorSpace: String
    public var inputCCTFDecoding: Bool
    public var outputColorSpace: String
    public var outputCCTFEncoding: Bool
    public var inputGamutCompress: InputGamutCompressSpec
    public var outputGamutCompress: OutputGamutCompressSpec
    public var crop: Bool
    public var cropCenter: SIMD2<Double>
    public var cropSize: SIMD2<Double>
    public var filmAspectRatio: FilmAspectRatio?
    public var upscaleFactor: Double
    public var scanFilm: Bool

    enum CodingKeys: String, CodingKey {
        case inputColorSpace = "input_color_space"
        case inputCCTFDecoding = "input_cctf_decoding"
        case outputColorSpace = "output_color_space"
        case outputCCTFEncoding = "output_cctf_encoding"
        case inputGamutCompress = "input_gamut_compress"
        case outputGamutCompress = "output_gamut_compress"
        case crop
        case cropCenter = "crop_center"
        case cropSize = "crop_size"
        case filmAspectRatio = "film_aspect_ratio"
        case upscaleFactor = "upscale_factor"
        case scanFilm = "scan_film"
    }

    public init(
        inputColorSpace: String = "ProPhoto RGB",
        inputCCTFDecoding: Bool = false,
        outputColorSpace: String = "sRGB",
        outputCCTFEncoding: Bool = true,
        inputGamutCompress: InputGamutCompressSpec = InputGamutCompressSpec(),
        outputGamutCompress: OutputGamutCompressSpec = OutputGamutCompressSpec(),
        crop: Bool = false,
        cropCenter: SIMD2<Double> = SIMD2(0.5, 0.5),
        cropSize: SIMD2<Double> = SIMD2(0.1, 0.1),
        filmAspectRatio: FilmAspectRatio? = nil,
        upscaleFactor: Double = 1.0,
        scanFilm: Bool = false
    ) {
        self.inputColorSpace = inputColorSpace
        self.inputCCTFDecoding = inputCCTFDecoding
        self.outputColorSpace = outputColorSpace
        self.outputCCTFEncoding = outputCCTFEncoding
        self.inputGamutCompress = inputGamutCompress
        self.outputGamutCompress = outputGamutCompress
        self.crop = crop
        self.cropCenter = cropCenter
        self.cropSize = cropSize
        self.filmAspectRatio = filmAspectRatio
        self.upscaleFactor = upscaleFactor
        self.scanFilm = scanFilm
    }

    public func filmFrameDimensions(width: Int, height: Int) -> (width: Int, height: Int) {
        guard let filmAspectRatio else { return (width, height) }
        let rect = filmAspectRatio.cropRect(width: width, height: height)
        return (rect.width, rect.height)
    }
}

public struct DebugParams: Codable, Sendable, Equatable {
    public var deactivateSpatialEffects: Bool
    public var deactivateStochasticEffects: Bool
    public var printTimings: Bool
    public var lutMode: Bool

    enum CodingKeys: String, CodingKey {
        case deactivateSpatialEffects = "deactivate_spatial_effects"
        case deactivateStochasticEffects = "deactivate_stochastic_effects"
        case printTimings = "print_timings"
        case lutMode = "lut_mode"
    }

    public init(
        deactivateSpatialEffects: Bool = false,
        deactivateStochasticEffects: Bool = false,
        printTimings: Bool = false,
        lutMode: Bool = false
    ) {
        self.deactivateSpatialEffects = deactivateSpatialEffects
        self.deactivateStochasticEffects = deactivateStochasticEffects
        self.printTimings = printTimings
        self.lutMode = lutMode
    }
}

public struct TapsParams: Codable, Sendable, Equatable {
    public var inject: String?
    public var collect: String?

    public init(inject: String? = nil, collect: String? = nil) {
        self.inject = inject
        self.collect = collect
    }
}

public struct SettingsParams: Codable, Sendable, Equatable {
    public var rgbToRawMethod: String
    public var applyHanatos2025AdaptationWindow: Bool
    public var applyHanatos2025AdaptationSurface: Bool
    public var spectralGaussianBlur: Double
    public var useEnlargerLUT: Bool
    public var useScannerLUT: Bool
    public var lutResolution: Int
    public var useFastStats: Bool
    public var previewMaxSize: Int
    public var previewMode: Bool
    public var useDyeCloudPreviewProxy: Bool
    public var neutralPrintFiltersFromDatabase: Bool

    enum CodingKeys: String, CodingKey {
        case rgbToRawMethod = "rgb_to_raw_method"
        case applyHanatos2025AdaptationWindow = "apply_hanatos2025_adaptation_window"
        case applyHanatos2025AdaptationSurface = "apply_hanatos2025_adaptation_surface"
        case spectralGaussianBlur = "spectral_gaussian_blur"
        case useEnlargerLUT = "use_enlarger_lut"
        case useScannerLUT = "use_scanner_lut"
        case lutResolution = "lut_resolution"
        case useFastStats = "use_fast_stats"
        case previewMaxSize = "preview_max_size"
        case previewMode = "preview_mode"
        // This encoded key is part of the V1 comparison settings digest.
        case useDyeCloudPreviewProxy = "use_legacy_preview_for_dye_cloud"
        case neutralPrintFiltersFromDatabase = "neutral_print_filters_from_database"
    }

    public init(
        rgbToRawMethod: String = "hanatos2025",
        applyHanatos2025AdaptationWindow: Bool = true,
        applyHanatos2025AdaptationSurface: Bool = true,
        spectralGaussianBlur: Double = 0.0,
        useEnlargerLUT: Bool = false,
        useScannerLUT: Bool = false,
        lutResolution: Int = 17,
        useFastStats: Bool = false,
        previewMaxSize: Int = 640,
        previewMode: Bool = false,
        useDyeCloudPreviewProxy: Bool = false,
        neutralPrintFiltersFromDatabase: Bool = true
    ) {
        self.rgbToRawMethod = rgbToRawMethod
        self.applyHanatos2025AdaptationWindow = applyHanatos2025AdaptationWindow
        self.applyHanatos2025AdaptationSurface = applyHanatos2025AdaptationSurface
        self.spectralGaussianBlur = spectralGaussianBlur
        self.useEnlargerLUT = useEnlargerLUT
        self.useScannerLUT = useScannerLUT
        self.lutResolution = lutResolution
        self.useFastStats = useFastStats
        self.previewMaxSize = previewMaxSize
        self.previewMode = previewMode
        self.useDyeCloudPreviewProxy = useDyeCloudPreviewProxy
        self.neutralPrintFiltersFromDatabase = neutralPrintFiltersFromDatabase
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.rgbToRawMethod = try values.decode(String.self, forKey: .rgbToRawMethod)
        self.applyHanatos2025AdaptationWindow = try values.decode(Bool.self, forKey: .applyHanatos2025AdaptationWindow)
        self.applyHanatos2025AdaptationSurface = try values.decodeIfPresent(
            Bool.self, forKey: .applyHanatos2025AdaptationSurface
        ) ?? SettingsParams().applyHanatos2025AdaptationSurface
        self.spectralGaussianBlur = try values.decode(Double.self, forKey: .spectralGaussianBlur)
        self.useEnlargerLUT = try values.decode(Bool.self, forKey: .useEnlargerLUT)
        self.useScannerLUT = try values.decode(Bool.self, forKey: .useScannerLUT)
        self.lutResolution = try values.decode(Int.self, forKey: .lutResolution)
        self.useFastStats = try values.decode(Bool.self, forKey: .useFastStats)
        self.previewMaxSize = try values.decode(Int.self, forKey: .previewMaxSize)
        self.previewMode = try values.decode(Bool.self, forKey: .previewMode)
        self.useDyeCloudPreviewProxy = try values.decodeIfPresent(
            Bool.self, forKey: .useDyeCloudPreviewProxy
        ) ?? false
        self.neutralPrintFiltersFromDatabase = try values.decode(Bool.self, forKey: .neutralPrintFiltersFromDatabase)
    }
}

/// Complete runtime configuration matching `spektrafilm.runtime.params_schema.RuntimePhotoParams`.
public struct RuntimePhotoParams: Codable, Sendable, Equatable {
    public var defaultScannerOptics: ScannerParams.Optics {
        if !io.scanFilm && scanner.isBypassed { return scanner.optics }
        var defaults = ScannerParams()
        defaults.applyProfileDefaults(for: scanner.scannerModel)
        return defaults.optics
    }

    public mutating func setDigitalScan(_ enabled: Bool) {
        guard enabled != io.scanFilm else { return }
        if enabled {
            scanner.applyProfileDefaults(for: scanner.scannerModel)
        } else {
            scanner.optics = ScannerParams().optics
        }
        io.scanFilm = enabled
    }

    public var film: Profile
    public var print: Profile
    public var filmRender: FilmRenderingParams
    public var printRender: PrintRenderingParams
    public var camera: CameraParams
    public var enlarger: EnlargerParams
    public var scanner: ScannerParams
    public var io: IOParams
    public var debug: DebugParams
    public var settings: SettingsParams
    public var taps: TapsParams

    enum CodingKeys: String, CodingKey {
        case film
        case print
        case filmRender = "film_render"
        case printRender = "print_render"
        case camera
        case enlarger
        case scanner
        case io
        case debug
        case settings
        case taps
    }

    public init(
        film: Profile,
        print: Profile,
        filmRender: FilmRenderingParams = FilmRenderingParams(),
        printRender: PrintRenderingParams = PrintRenderingParams(),
        camera: CameraParams = CameraParams(),
        enlarger: EnlargerParams = EnlargerParams(),
        scanner: ScannerParams = ScannerParams(),
        io: IOParams = IOParams(),
        debug: DebugParams = DebugParams(),
        settings: SettingsParams = SettingsParams(),
        taps: TapsParams = TapsParams()
    ) {
        self.film = film
        self.print = print
        self.filmRender = filmRender
        self.printRender = printRender
        self.camera = camera
        self.enlarger = enlarger
        self.scanner = scanner
        self.io = io
        self.debug = debug
        self.settings = settings
        self.taps = taps
    }
}
