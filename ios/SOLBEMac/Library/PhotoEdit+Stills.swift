import SpektrafilmCore
import SwiftUI

/// The groups of settings a still can bring to a photo.
enum StillItem: String, CaseIterable, Identifiable {
    case film, color, lens, whiteBalance, exposure, grain, effects, sharpness

    static let standard: Set<StillItem> = [.film, .color, .lens, .grain, .effects, .sharpness]

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .film: return "Film, Paper & Scanner"
        case .color: return "Color & Gamma"
        case .lens: return "Lens"
        case .whiteBalance: return "White Balance"
        case .exposure: return "Exposure & Levels"
        case .grain: return "Grain & Film Format"
        case .effects: return "Halation, Diffusion & Glare"
        case .sharpness: return "Sharpness & Noise"
        }
    }
}

extension PhotoEdit {
    /// This photo's edit with the chosen groups of `still`. The focus point, frame shape and RAW decoder stay.
    ///
    /// Some defaults depend on the film and the scanner. What is at its default follows the new film or scanner,
    /// whichever edit it comes from; only what was changed by hand is carried over.
    func applying(_ still: PhotoEdit, items: Set<StillItem>) throws -> PhotoEdit {
        let look = items.contains(.film) ? still : self
        let mine = try defaultsForStocks(), theirs = try still.defaultsForStocks(), new = try look.defaultsForStocks()
        var result = self
        result.filmStock = look.filmStock
        result.printStock = look.printStock
        result.bypassesFilm = look.bypassesFilm
        result.params.io.scanFilm = look.params.io.scanFilm
        result.params.scanner.scannerModel = look.params.scanner.scannerModel

        func take<T: Equatable>(_ item: StillItem, _ path: WritableKeyPath<RuntimePhotoParams, T>) {
            let isTaken = items.contains(item)
            let value = (isTaken ? still : self).params[keyPath: path]
            let isDefault = value == (isTaken ? theirs : mine)[keyPath: path]
            result.params[keyPath: path] = isDefault ? new[keyPath: path] : value
        }

        // Color
        take(.color, \.filmRender.densityCurveGamma)
        take(.color, \.filmRender.dirCouplers.active)
        take(.color, \.filmRender.dirCouplers.amount)
        take(.color, \.filmRender.dirCouplers.inhibitionSamelayer)
        take(.color, \.filmRender.dirCouplers.inhibitionInterlayer)
        take(.color, \.filmRender.dirCouplers.gammaSamelayerRGB)
        take(.color, \.filmRender.dirCouplers.gammaInterlayerRToGB)
        take(.color, \.filmRender.dirCouplers.gammaInterlayerGToRB)
        take(.color, \.filmRender.dirCouplers.gammaInterlayerBToRG)
        take(.color, \.filmRender.dirCouplers.diffusionSizeUM)
        take(.color, \.filmRender.dirCouplers.diffusionTailUM)
        take(.color, \.filmRender.dirCouplers.diffusionTailWeight)
        take(.color, \.printRender.densityCurvesMorph)
        take(.color, \.enlarger.yFilterShift)
        take(.color, \.enlarger.mFilterShift)
        take(.color, \.enlarger.preflashExposure)
        take(.color, \.enlarger.preflashYFilterShift)
        take(.color, \.enlarger.preflashMFilterShift)
        take(.color, \.scanner.toneContrast)
        take(.color, \.scanner.negativeGammaRatio)
        take(.color, \.camera.filterUV)
        take(.color, \.camera.filterIR)
        take(.color, \.io.inputGamutCompress)
        take(.color, \.io.outputGamutCompress)
        take(.color, \.settings.rgbToRawMethod)
        take(.color, \.settings.applyHanatos2025AdaptationWindow)
        take(.color, \.settings.applyHanatos2025AdaptationSurface)
        take(.color, \.settings.spectralGaussianBlur)

        // Exposure
        take(.exposure, \.camera.exposureCompensationEV)
        take(.exposure, \.camera.autoExposure)
        take(.exposure, \.camera.autoExposureMethod)
        take(.exposure, \.enlarger.printExposure)
        take(.exposure, \.enlarger.printExposureCompensation)
        take(.exposure, \.enlarger.normalizePrintExposure)
        take(.exposure, \.scanner.autoLevels)
        take(.exposure, \.scanner.whiteLevelShift)
        take(.exposure, \.scanner.blackLevelShift)

        // Grain
        take(.grain, \.filmRender.grain)
        take(.grain, \.camera.filmFormatMM)

        // Halation, diffusion and glare
        take(.effects, \.filmRender.halation.active)
        take(.effects, \.filmRender.halation.scatterAmount)
        take(.effects, \.filmRender.halation.scatterSpatialScale)
        take(.effects, \.filmRender.halation.halationAmount)
        take(.effects, \.filmRender.halation.halationSpatialScale)
        take(.effects, \.filmRender.halation.scatterCoreUM)
        take(.effects, \.filmRender.halation.scatterTailUM)
        take(.effects, \.filmRender.halation.scatterTailWeight)
        take(.effects, \.filmRender.halation.boostEV)
        take(.effects, \.filmRender.halation.boostRange)
        take(.effects, \.filmRender.halation.protectEV)
        take(.effects, \.filmRender.halation.halationStrength)
        take(.effects, \.filmRender.halation.halationFirstSigmaUM)
        take(.effects, \.filmRender.halation.halationNBounces)
        take(.effects, \.filmRender.halation.halationBounceDecay)
        take(.effects, \.filmRender.halation.halationRenormalize)
        take(.effects, \.filmRender.glare)
        take(.effects, \.printRender.glare)
        take(.effects, \.camera.diffusionFilter)
        take(.effects, \.enlarger.diffusionFilter)

        // Sharpness
        take(.sharpness, \.scanner.lensBlurUM)
        take(.sharpness, \.scanner.chromaNREnabled)
        take(.sharpness, \.scanner.chromaNRAmount)
        take(.sharpness, \.scanner.chromaNRSigmaUM)
        take(.sharpness, \.scanner.unsharpMaskEnabled)
        take(.sharpness, \.scanner.unsharpMaskSigmaUM)
        take(.sharpness, \.scanner.unsharpMaskAmount)
        take(.sharpness, \.camera.lensBlurUM)
        take(.sharpness, \.enlarger.lensBlurUM)
        take(.sharpness, \.enlarger.paperBlurUM)

        // The neutral filters of the enlarger belong to the film, the paper and the lamp together.
        let color = items.contains(.color) ? still : self
        result.params.enlarger.illuminant = color.params.enlarger.illuminant
        result.params.enlarger.cFilterNeutral = color.params.enlarger.cFilterNeutral
        result.params.enlarger.mFilterNeutral = color.params.enlarger.mFilterNeutral
        result.params.enlarger.yFilterNeutral = color.params.enlarger.yFilterNeutral
        result.params.settings.neutralPrintFiltersFromDatabase = color.params.settings.neutralPrintFiltersFromDatabase
        let neutral = ParamsBuilder.applyDatabaseNeutralPrintFilters(try result.resolvedParams(live: result.params)).enlarger
        result.params.enlarger.cFilterNeutral = neutral.cFilterNeutral
        result.params.enlarger.mFilterNeutral = neutral.mFilterNeutral
        result.params.enlarger.yFilterNeutral = neutral.yFilterNeutral

        // RAW
        if items.contains(.color) {
            result.raw.saturation = still.raw.saturation
            result.raw.vibrance = still.raw.vibrance
            result.raw.isGamutMappingEnabled = still.raw.isGamutMappingEnabled
        }
        if items.contains(.whiteBalance) {
            result.raw.temperature = still.raw.temperature
            result.raw.tint = still.raw.tint
        }
        if items.contains(.exposure) {
            result.raw.exposureEV = still.raw.exposureEV
            result.raw.localToneMapAmount = still.raw.localToneMapAmount
            result.raw.boostAmount = still.raw.boostAmount
            result.raw.boostShadowAmount = still.raw.boostShadowAmount
            result.raw.extendedDynamicRangeAmount = still.raw.extendedDynamicRangeAmount
            result.bypassTone = still.bypassTone
        }
        if items.contains(.sharpness) { result.raw.noiseReduction = still.raw.noiseReduction }

        if items.contains(.lens) {
            result.lens = still.lens
            result.lens.focusPoint = lens.focusPoint
            result.lens.exportDepthVariant = lens.exportDepthVariant
        }
        return result
    }

    /// Settings as they are right after picking this edit's film, paper and scanner.
    private func defaultsForStocks() throws -> RuntimePhotoParams {
        var base = RuntimePhotoParams(
            film: try ProfileRepository.shared.profile(named: filmStock),
            print: try ProfileRepository.shared.profile(named: printStock)
        )
        base.io.scanFilm = params.io.scanFilm
        base.scanner.scannerModel = params.scanner.scannerModel
        base.scanner.optics = params.defaultScannerOptics
        base.enlarger.illuminant = params.enlarger.illuminant
        return ParamsBuilder.digestParams(base, applyStocksSpecifics: true)
    }
}
