import SpektrafilmCore

/// Sections that exist only in the palette, where controls are grouped differently from the iPhone's tabs.
enum PaletteSection {
    case filmFormat, filmExposure, paper, printColor, printExposure, glare, curveMorph, enlargerDiffusion
}

extension EditorViewModel {
    func isModified(_ section: PaletteSection) -> Bool { defaults(of: section) != params }

    func reset(_ section: PaletteSection) { params = defaults(of: section) }

    /// The current settings with those of one section back at their defaults.
    private func defaults(of section: PaletteSection) -> RuntimePhotoParams {
        let base = baselineParamsForCurrentStocks(), enlarger = EnlargerParams(), settings = SettingsParams()
        var result = params
        switch section {
        case .filmFormat:
            result.camera.filmFormatMM = CameraParams().filmFormatMM
            result.io.filmAspectRatio = defaultFilmAspectRatio
        case .filmExposure:
            result.camera.exposureCompensationEV = CameraParams().exposureCompensationEV
            result.filmRender.densityCurveGamma = 1
            result.camera.lensBlurUM = CameraParams().lensBlurUM
            result.settings.rgbToRawMethod = settings.rgbToRawMethod
            result.settings.applyHanatos2025AdaptationWindow = settings.applyHanatos2025AdaptationWindow
            result.settings.applyHanatos2025AdaptationSurface = settings.applyHanatos2025AdaptationSurface
            result.settings.spectralGaussianBlur = settings.spectralGaussianBlur
        case .paper:
            result.enlarger.printExposureCompensation = enlarger.printExposureCompensation
            result.enlarger.normalizePrintExposure = enlarger.normalizePrintExposure
            result.settings.lutResolution = settings.lutResolution
        case .printColor:
            result.printRender.densityCurvesMorph.gammaFactorFast = 1
            result.printRender.densityCurvesMorph.gammaFactorSlow = 1
            // The neutral filters are worked out again only when something here was changed.
            if isPrintFiltrationModified {
                result.enlarger.yFilterShift = 0
                result.enlarger.mFilterShift = 0
                result.settings.neutralPrintFiltersFromDatabase = true
                result = ParamsBuilder.applyDatabaseNeutralPrintFilters(result)
            }
        case .printExposure:
            result.enlarger.printExposure = enlarger.printExposure
            result.printRender.densityCurvesMorph.gammaFactor = 1
            result.enlarger.lensBlurUM = EnlargerParams.referenceLensBlurUM
            result.enlarger.paperBlurUM = EnlargerParams.referencePaperBlurUM
        case .glare:
            result.printRender.glare = base.printRender.glare
        case .curveMorph:
            let morph = params.printRender.densityCurvesMorph
            result.printRender.densityCurvesMorph = base.printRender.densityCurvesMorph
            result.printRender.densityCurvesMorph.gammaFactor = morph.gammaFactor
            result.printRender.densityCurvesMorph.gammaFactorFast = morph.gammaFactorFast
            result.printRender.densityCurvesMorph.gammaFactorSlow = morph.gammaFactorSlow
        case .enlargerDiffusion:
            result.enlarger.diffusionFilter = DiffusionFilterParams()
        }
        return result
    }
}
