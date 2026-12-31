import CoreGraphics
import Foundation
import ImageIO
import Metal
import OpticalBokehKit
import os
import Photos
import PhotosUI
import SpektrafilmCore
import SwiftUI
import UniformTypeIdentifiers

extension EditorViewModel {
    // MARK: - Section & Tab Modification Tracking + Per-Section Reset

    /// Stock-aware default baseline for the currently selected film/print/enlarger illuminant.
    internal func baselineParamsForCurrentStocks() -> RuntimePhotoParams {
        let key = "\(params.film.info.stock)|\(params.print.info.stock)|\(params.film.isPositive)|\(params.enlarger.illuminant)"
        if cachedBaselineStockKey == key, let cached = cachedBaselineParams {
            return cached
        }
        var base = RuntimePhotoParams(film: params.film, print: params.print)
        base.setDigitalScan(params.film.isPositive)
        base.enlarger.illuminant = params.enlarger.illuminant
        base = ParamsBuilder.digestParams(base, applyStocksSpecifics: true)
        cachedBaselineStockKey = key
        cachedBaselineParams = base
        return base
    }

    // ProRAW sections
    var isProRAWToneAndWhiteBalanceModified: Bool {
        if params.camera.autoExposure { return true }
        let def = activeProRAWDefaults
        let proRAWParams = activeProRAWParams
        return proRAWParams.localToneMapAmount != def.localToneMapAmount
            || proRAWParams.boostAmount != def.boostAmount
            || proRAWParams.boostShadowAmount != def.boostShadowAmount
            || proRAWParams.extendedDynamicRangeAmount != def.extendedDynamicRangeAmount
            || proRAWParams.exposureEV != def.exposureEV
            || proRAWParams.temperature != nil
            || proRAWParams.tint != nil
            || proRAWParams.saturation != def.saturation
            || proRAWParams.vibrance != def.vibrance
    }

    var isProRAWSensorModified: Bool {
        guard sourceKind.isRAW else { return false }
        let def = activeProRAWDefaults
        let proRAWParams = activeProRAWParams
        return proRAWParams.isGamutMappingEnabled != def.isGamutMappingEnabled
            || proRAWParams.noiseReduction != def.noiseReduction
    }

    func resetProRAWToneAndWhiteBalanceSection() {
        let def = activeProRAWDefaults
        var updated = activeProRAWParams
        updated.localToneMapAmount = def.localToneMapAmount
        updated.boostAmount = def.boostAmount
        updated.boostShadowAmount = def.boostShadowAmount
        updated.extendedDynamicRangeAmount = def.extendedDynamicRangeAmount
        updated.exposureEV = def.exposureEV
        updated.temperature = nil
        updated.tint = nil
        updated.saturation = def.saturation
        updated.vibrance = def.vibrance
        var camera = params.camera
        camera.autoExposure = false
        updateRAWExposureControls(decodeParams: updated, camera: camera, forBypass: bypassFilmSimulation)
    }

    func resetProRAWSensorSection() {
        let def = activeProRAWDefaults
        var updated = activeProRAWParams
        updated.isGamutMappingEnabled = def.isGamutMappingEnabled
        updated.noiseReduction = def.noiseReduction
        activeProRAWParams = updated
    }

    // Film sections
    var isFilmExposureModified: Bool {
        let defCam = CameraParams()
        return params.camera.exposureCompensationEV != defCam.exposureCompensationEV
            || params.camera.filmFormatMM != defCam.filmFormatMM
            || params.io.filmAspectRatio != defaultFilmAspectRatio
            || params.filmRender.densityCurveGamma != 1.0
    }

    var isFilmOpticsModified: Bool {
        let defCam = CameraParams()
        let defSettings = SettingsParams()
        return params.camera.lensBlurUM != defCam.lensBlurUM
            || params.settings.rgbToRawMethod != defSettings.rgbToRawMethod
            || params.settings.applyHanatos2025AdaptationWindow != defSettings.applyHanatos2025AdaptationWindow
            || params.settings.applyHanatos2025AdaptationSurface != defSettings.applyHanatos2025AdaptationSurface
            || params.settings.spectralGaussianBlur != defSettings.spectralGaussianBlur
    }

    func resetFilmExposureSection() {
        let defCam = CameraParams()
        var updated = params
        updated.camera.exposureCompensationEV = defCam.exposureCompensationEV
        updated.camera.filmFormatMM = defCam.filmFormatMM
        updated.io.filmAspectRatio = defaultFilmAspectRatio
        updated.filmRender.densityCurveGamma = 1.0
        params = updated
    }

    func resetFilmOpticsSection() {
        let defCam = CameraParams()
        let defSettings = SettingsParams()
        var updated = params
        updated.camera.lensBlurUM = defCam.lensBlurUM
        updated.settings.rgbToRawMethod = defSettings.rgbToRawMethod
        updated.settings.applyHanatos2025AdaptationWindow = defSettings.applyHanatos2025AdaptationWindow
        updated.settings.applyHanatos2025AdaptationSurface = defSettings.applyHanatos2025AdaptationSurface
        updated.settings.spectralGaussianBlur = defSettings.spectralGaussianBlur
        params = updated
    }

    // Effects sections
    var isGrainModified: Bool {
        let grain = params.filmRender.grain
        let defaults = baselineParamsForCurrentStocks().filmRender.grain
        return grain.active != defaults.active
            || grain.agxParticleAreaUM2 != defaults.agxParticleAreaUM2
            || grain.sublayersActive != defaults.sublayersActive
    }

    var isHalationModified: Bool {
        params.filmRender.halation != baselineParamsForCurrentStocks().filmRender.halation
    }

    var isDirCouplersModified: Bool {
        params.filmRender.dirCouplers != baselineParamsForCurrentStocks().filmRender.dirCouplers
    }

    var isCameraDiffusionModified: Bool {
        params.camera.diffusionFilter != DiffusionFilterParams()
    }

    func resetGrainSection() {
        var updated = params
        let defaults = baselineParamsForCurrentStocks().filmRender.grain
        updated.filmRender.grain.active = defaults.active
        updated.filmRender.grain.agxParticleAreaUM2 = defaults.agxParticleAreaUM2
        updated.filmRender.grain.sublayersActive = defaults.sublayersActive
        params = updated
    }

    func resetHalationSection() {
        var updated = params
        updated.filmRender.halation = baselineParamsForCurrentStocks().filmRender.halation
        params = updated
    }

    func resetDirCouplersSection() {
        var updated = params
        updated.filmRender.dirCouplers = baselineParamsForCurrentStocks().filmRender.dirCouplers
        params = updated
    }

    func resetCameraDiffusionSection() {
        var updated = params
        updated.camera.diffusionFilter = DiffusionFilterParams()
        params = updated
    }

    // Print sections
    var isPrintFiltrationModified: Bool {
        let base = baselineParamsForCurrentStocks()
        return params.enlarger.yFilterShift != 0.0
            || params.enlarger.mFilterShift != 0.0
            || params.settings.neutralPrintFiltersFromDatabase != true
            || params.enlarger.cFilterNeutral != base.enlarger.cFilterNeutral
            || params.enlarger.mFilterNeutral != base.enlarger.mFilterNeutral
            || params.enlarger.yFilterNeutral != base.enlarger.yFilterNeutral
    }

    var isPrintExposureModified: Bool {
        let def = EnlargerParams()
        return params.enlarger.printExposure != def.printExposure
            || params.printRender.densityCurvesMorph.gammaFactor != 1.0
            || params.printRender.densityCurvesMorph.gammaFactorFast != 1.0
            || params.printRender.densityCurvesMorph.gammaFactorSlow != 1.0
            || params.enlarger.printExposureCompensation != def.printExposureCompensation
            || params.enlarger.normalizePrintExposure != def.normalizePrintExposure
    }

    var isPrintPreflashModified: Bool {
        params.enlarger.preflashExposure != 0.0
            || params.enlarger.preflashYFilterShift != 0.0
            || params.enlarger.preflashMFilterShift != 0.0
    }

    var isPrintGlareAndOpticsModified: Bool {
        let base = baselineParamsForCurrentStocks()
        var optics = params.printRender
        optics.densityCurvesMorph.gammaFactor = base.printRender.densityCurvesMorph.gammaFactor
        optics.densityCurvesMorph.gammaFactorFast = base.printRender.densityCurvesMorph.gammaFactorFast
        optics.densityCurvesMorph.gammaFactorSlow = base.printRender.densityCurvesMorph.gammaFactorSlow
        return optics != base.printRender
            || params.enlarger.diffusionFilter != DiffusionFilterParams()
            || params.enlarger.lensBlurUM != EnlargerParams.referenceLensBlurUM
            || params.enlarger.paperBlurUM != EnlargerParams.referencePaperBlurUM
            || params.settings.lutResolution != SettingsParams().lutResolution
    }

    func resetPrintFiltrationSection() {
        var updated = params
        updated.enlarger.yFilterShift = 0.0
        updated.enlarger.mFilterShift = 0.0
        updated.settings.neutralPrintFiltersFromDatabase = true
        updated = ParamsBuilder.applyDatabaseNeutralPrintFilters(updated)
        params = updated
    }

    func resetPrintExposureSection() {
        let def = EnlargerParams()
        var updated = params
        updated.enlarger.printExposure = def.printExposure
        updated.printRender.densityCurvesMorph.gammaFactor = 1.0
        updated.printRender.densityCurvesMorph.gammaFactorFast = 1.0
        updated.printRender.densityCurvesMorph.gammaFactorSlow = 1.0
        updated.enlarger.printExposureCompensation = def.printExposureCompensation
        updated.enlarger.normalizePrintExposure = def.normalizePrintExposure
        params = updated
    }

    func resetPrintPreflashSection() {
        var updated = params
        updated.enlarger.preflashExposure = 0.0
        updated.enlarger.preflashYFilterShift = 0.0
        updated.enlarger.preflashMFilterShift = 0.0
        params = updated
    }

    func resetPrintGlareAndOpticsSection() {
        let base = baselineParamsForCurrentStocks()
        var updated = params
        updated.printRender = base.printRender
        updated.printRender.densityCurvesMorph.gammaFactor = params.printRender.densityCurvesMorph.gammaFactor
        updated.printRender.densityCurvesMorph.gammaFactorFast = params.printRender.densityCurvesMorph.gammaFactorFast
        updated.printRender.densityCurvesMorph.gammaFactorSlow = params.printRender.densityCurvesMorph.gammaFactorSlow
        updated.enlarger.diffusionFilter = DiffusionFilterParams()
        updated.enlarger.lensBlurUM = EnlargerParams.referenceLensBlurUM
        updated.enlarger.paperBlurUM = EnlargerParams.referencePaperBlurUM
        updated.settings.lutResolution = SettingsParams().lutResolution
        params = updated
    }

    // Scanner sections
    var isScannerColorModified: Bool {
        params.enlarger.yFilterShift != 0 || params.enlarger.mFilterShift != 0
            || (params.film.isNegative && params.scanner.negativeGammaRatio != SIMD3<Double>(repeating: 1))
    }

    func resetScannerColorSection() {
        var updated = params
        updated.enlarger.yFilterShift = 0
        updated.enlarger.mFilterShift = 0
        if updated.film.isNegative { updated.scanner.negativeGammaRatio = SIMD3(repeating: 1) }
        params = updated
    }

    var isScannerToneModified: Bool {
        let def = ScannerParams()
        let defOptics = params.defaultScannerOptics
        return params.scanner.autoLevels != defOptics.autoLevels
            || params.scanner.whiteLevelShift != def.whiteLevelShift
            || params.scanner.blackLevelShift != def.blackLevelShift
            || params.scanner.toneContrast != def.toneContrast
    }

    var isScannerOpticsModified: Bool {
        params.scanner.optics != params.defaultScannerOptics
    }

    var isScannerGamutModified: Bool {
        params.io.outputGamutCompress != OutputGamutCompressSpec()
    }

    func resetScannerToneSection() {
        let def = ScannerParams()
        var updated = params
        let defOptics = updated.defaultScannerOptics
        updated.scanner.autoLevels = defOptics.autoLevels
        updated.scanner.whiteLevelShift = def.whiteLevelShift
        updated.scanner.blackLevelShift = def.blackLevelShift
        updated.scanner.toneContrast = def.toneContrast
        params = updated
    }

    func resetScannerOpticsSection() {
        var updated = params
        updated.scanner.optics = updated.defaultScannerOptics
        params = updated
    }

    func resetScannerGamutSection() {
        var updated = params
        updated.io.outputGamutCompress = OutputGamutCompressSpec()
        params = updated
    }

}
