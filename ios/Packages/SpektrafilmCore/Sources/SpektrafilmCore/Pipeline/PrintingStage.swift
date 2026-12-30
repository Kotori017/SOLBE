import Foundation

public final class PrintingStage {
    private let film: Profile
    private let filmRender: FilmRenderingParams
    private let printProfile: Profile
    private let printRender: PrintRenderingParams
    private let enlarger: EnlargerParams
    private let settings: SettingsParams
    private let lutService: SpectralLUTService
    private let enlargerService: EnlargerService
    private let resizeService: ResizingService
    private let colorReferenceService: ColorReferenceService

    public init(
        film: Profile,
        filmRender: FilmRenderingParams,
        printProfile: Profile,
        printRender: PrintRenderingParams,
        enlarger: EnlargerParams,
        settings: SettingsParams,
        lutService: SpectralLUTService,
        enlargerService: EnlargerService,
        resizeService: ResizingService,
        colorReferenceService: ColorReferenceService
    ) {
        self.film = film
        self.filmRender = filmRender
        self.printProfile = printProfile
        self.printRender = printRender
        self.enlarger = enlarger
        self.settings = settings
        self.lutService = lutService
        self.enlargerService = enlargerService
        self.resizeService = resizeService
        self.colorReferenceService = colorReferenceService
    }

    public func expose(_ cmyFilmDensity: DoubleImage) -> DoubleImage {
        let dMin = filmRender.grain.densityMin
        let dMax = NanMath.nanMaxAxis0(film.data.densityCurves)

        let cmyBlack = DoubleImage(width: 1, height: 1, channels: 3, data: [-dMin.x, -dMin.y, -dMin.z])
        let cmyWhite = DoubleImage(width: 1, height: 1, channels: 3, data: [dMax.x, dMax.y, dMax.z])
        colorReferenceService.logRawPrintBlack = filmCMYToPrintLogRaw(cmyBlack)
        colorReferenceService.logRawPrintWhite = filmCMYToPrintLogRaw(cmyWhite)

        let logRawPrint = lutService.spectralComputeEnlarger(
            cmyFilmDensity,
            dataMin: -dMin,
            dataMax: dMax,
            useLUT: settings.useEnlargerLUT,
            spectralCalculation: filmCMYToPrintLogRaw
        )

        let scale = enlarger.printExposure * colorReferenceService.blackWhitePrintingExposureCorrection()
        var raw = DoubleImage(
            width: logRawPrint.width,
            height: logRawPrint.height,
            channels: 3,
            data: logRawPrint.data.map { pow(10.0, $0) * scale }
        )
        raw = Diffusion.applyDiffusionFilterUM(
            raw,
            diffusionFilter: enlarger.diffusionFilter,
            pixelSizeUM: resizeService.pixelSizeUM
        )
        let effPrintBlurUM = enlarger.effectiveFilmPlaneBlurUM(filmFormatMM: resizeService.filmFormatMM)
        if effPrintBlurUM > 0.0 {
            raw = Diffusion.applyGaussianBlurUM(raw, sigmaUM: effPrintBlurUM, pixelSizeUM: resizeService.pixelSizeUM)
        }
        let logOut = raw.data.map { log10(max($0, 0.0) + 1e-10) }
        return DoubleImage(width: raw.width, height: raw.height, channels: 3, data: logOut)
    }

    public func develop(_ logRaw: DoubleImage) -> DoubleImage {
        Develop.developPrintMorph(
            logRaw: logRaw,
            logExposure: printProfile.data.logExposure,
            densityCurvesModel: printProfile.data.densityCurvesModel,
            densityCurvesMorph: printRender.densityCurvesMorph,
            profileType: printProfile.info.type
        )
    }

    public func filmCMYToPrintLogRaw(_ cmyFilmDensity: DoubleImage) -> DoubleImage {
        let sensitivity = printProfile.data.logSensitivity.map { row in
            row.map { val -> Double in
                let s = pow(10.0, val)
                return s.isNaN ? 0.0 : s
            }
        }
        let wlCount = sensitivity.count
        let enlargerSource = Illuminants.standardIlluminant(enlarger.illuminant)
        let printIlluminant = enlargerService.enlargerFilteredIlluminant(enlargerSource)

        let factorMidgray = exposureFactorMidgray(sensitivity: sensitivity, printIlluminant: printIlluminant)
        let rawPreflash = computeRawPreflash(lightSource: enlargerSource, sensitivity: sensitivity)

        // Precompute light[wl] * sensitivity[wl][c] outside pixel loop? No, density depends on pixel!
        // Compute densitySpectral per pixel and integrate over wl.
        let n = cmyFilmDensity.pixelCount
        let cd = film.data.channelDensity
        let bd = film.data.baseDensity
        var out = [Double](repeating: 0.0, count: n * 3)

        for p in 0..<n {
            let base = p * 3
            let c = cmyFilmDensity.data[base]
            let m = cmyFilmDensity.data[base + 1]
            let y = cmyFilmDensity.data[base + 2]
            var r0 = 0.0, r1 = 0.0, r2 = 0.0
            for wl in 0..<wlCount {
                let d = c * cd[wl][0] + m * cd[wl][1] + y * cd[wl][2] + bd[wl]
                let light = pow(10.0, -d) * printIlluminant[wl]
                if !light.isNaN {
                    let s = sensitivity[wl]
                    r0 += light * s[0]
                    r1 += light * s[1]
                    r2 += light * s[2]
                }
            }
            r0 = r0 * factorMidgray.x + rawPreflash.x
            r1 = r1 * factorMidgray.y + rawPreflash.y
            r2 = r2 * factorMidgray.z + rawPreflash.z
            out[base]     = log10(max(r0, 0.0) + 1e-10)
            out[base + 1] = log10(max(r1, 0.0) + 1e-10)
            out[base + 2] = log10(max(r2, 0.0) + 1e-10)
        }
        return DoubleImage(width: cmyFilmDensity.width, height: cmyFilmDensity.height, channels: 3, data: out)
    }

    private func computeRawPreflash(lightSource: [Double], sensitivity: [[Double]]) -> SIMD3<Double> {
        guard enlarger.preflashExposure > 0.0 else { return SIMD3(0.0, 0.0, 0.0) }
        let preflashIllu = enlargerService.preflashFilteredIlluminant(lightSource)
        let bd = film.data.baseDensity
        var raw = SIMD3<Double>(0.0, 0.0, 0.0)
        for wl in 0..<sensitivity.count {
            let light = pow(10.0, -bd[wl]) * preflashIllu[wl]
            if !light.isNaN {
                raw.x += light * sensitivity[wl][0]
                raw.y += light * sensitivity[wl][1]
                raw.z += light * sensitivity[wl][2]
            }
        }
        return raw * enlarger.preflashExposure
    }

    private func exposureFactorMidgray(sensitivity: [[Double]], printIlluminant: [Double]) -> SIMD3<Double> {
        guard let midgray = enlargerService.densitySpectralMidgray else {
            return SIMD3(1.0, 1.0, 1.0)
        }
        let factorMidgray = Self.exposureFactor(sensitivity: sensitivity, printIlluminant: printIlluminant, densitySpectralMidgray: midgray)
        let factorMidgrayComp: Double
        if let comp = enlargerService.densitySpectralMidgrayComp {
            factorMidgrayComp = Self.exposureFactor(sensitivity: sensitivity, printIlluminant: printIlluminant, densitySpectralMidgray: comp)
        } else {
            factorMidgrayComp = 1.0
        }

        let val: Double
        if enlarger.printExposureCompensation && !enlarger.normalizePrintExposure {
            val = factorMidgrayComp / factorMidgray
        } else if enlarger.normalizePrintExposure && enlarger.printExposureCompensation {
            val = factorMidgrayComp
        } else if enlarger.normalizePrintExposure && !enlarger.printExposureCompensation {
            val = factorMidgray
        } else {
            val = 1.0
        }
        return SIMD3(repeating: val)
    }

    private static func exposureFactor(sensitivity: [[Double]], printIlluminant: [Double], densitySpectralMidgray: [Double]) -> Double {
        var raw = SIMD3<Double>(0.0, 0.0, 0.0)
        for wl in 0..<sensitivity.count {
            let light = pow(10.0, -densitySpectralMidgray[wl]) * printIlluminant[wl]
            if !light.isNaN {
                raw.x += light * sensitivity[wl][0]
                raw.y += light * sensitivity[wl][1]
                raw.z += light * sensitivity[wl][2]
            }
        }
        raw = SIMD3(max(raw.x, 1e-10), max(raw.y, 1e-10), max(raw.z, 1e-10))
        let geomean = exp((log(raw.x) + log(raw.y) + log(raw.z)) / 3.0)
        return 1.0 / geomean
    }
}
