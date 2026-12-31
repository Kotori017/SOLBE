import Foundation

/// Swift counterpart to `spektrafilm.runtime.params_builder`.
public enum ParamsBuilder {
    private struct HalationPreset {
        let sigmaH: SIMD3<Double>
        let strength: SIMD3<Double>
    }

    private static let halationPresets: [String: HalationPreset] = [
        "still|strong": HalationPreset(sigmaH: SIMD3(65.0, 65.0, 65.0), strength: SIMD3(0.015, 0.005, 0.0)),
        "still|weak": HalationPreset(sigmaH: SIMD3(65.0, 65.0, 65.0), strength: SIMD3(0.08, 0.02, 0.0)),
        "still|no": HalationPreset(sigmaH: SIMD3(65.0, 65.0, 65.0), strength: SIMD3(0.30, 0.10, 0.015)),
        "cine|strong": HalationPreset(sigmaH: SIMD3(50.0, 50.0, 50.0), strength: SIMD3(0.015, 0.005, 0.0)),
        "cine|weak": HalationPreset(sigmaH: SIMD3(50.0, 50.0, 50.0), strength: SIMD3(0.08, 0.02, 0.0)),
        "cine|no": HalationPreset(sigmaH: SIMD3(50.0, 50.0, 50.0), strength: SIMD3(0.30, 0.10, 0.015)),
    ]

    /// Build a `RuntimePhotoParams` for the given film & print stocks, optionally digesting it.
    public static func createParams(
        filmProfile: String = "kodak_portra_400",
        printProfile: String = "kodak_portra_endura",
        digest: Bool = true,
        applyStocksSpecifics: Bool = true,
        profileRepository: ProfileRepository = .shared,
        filterRepository: FilterRepository = .shared
    ) throws -> RuntimePhotoParams {
        let raw = try initParams(
            filmProfile: filmProfile,
            printProfile: printProfile,
            repository: profileRepository
        )
        return digest
            ? digestParams(raw, applyStocksSpecifics: applyStocksSpecifics, filterRepository: filterRepository)
            : raw
    }

    /// Initialize an undigested `RuntimePhotoParams` from profile slugs (`init_params` in Python).
    public static func initParams(
        filmProfile: String = "kodak_portra_400",
        printProfile: String = "kodak_portra_endura",
        repository: ProfileRepository = .shared
    ) throws -> RuntimePhotoParams {
        let film = try repository.profile(named: filmProfile)
        let print = try repository.profile(named: printProfile)
        return RuntimePhotoParams(film: film, print: print)
    }

    /// Populate `enlarger.{c,m,y}FilterNeutral` from `neutral_print_filters.json` when enabled.
    @discardableResult
    public static func applyDatabaseNeutralPrintFilters(
        _ params: RuntimePhotoParams,
        filterRepository: FilterRepository = .shared
    ) -> RuntimePhotoParams {
        guard params.settings.neutralPrintFiltersFromDatabase else {
            return params
        }
        var copy = params
        if let neutral = filterRepository.neutralPrintFilter(
            printStock: copy.print.info.stock,
            illuminant: copy.enlarger.illuminant,
            filmStock: copy.film.info.stock
        ) {
            copy.enlarger.cFilterNeutral = neutral.c
            copy.enlarger.mFilterNeutral = neutral.m
            copy.enlarger.yFilterNeutral = neutral.y
        }
        return copy
    }

    /// Digest runtime parameters before passing them to the simulation pipeline (`digest_params` in Python).
    public static func digestParams(
        _ params: RuntimePhotoParams,
        applyStocksSpecifics: Bool = true,
        filterRepository: FilterRepository = .shared
    ) -> RuntimePhotoParams {
        var out = applyDatabaseNeutralPrintFilters(params, filterRepository: filterRepository)

        if out.settings.previewMode {
            out.enlarger.lensBlurUM = 0.0
            out.enlarger.paperBlurUM = 0.0
            out.filmRender.dirCouplers.diffusionSizeUM = 0.0
            out.filmRender.grain.active = false
            out.filmRender.grain.agxParticleAreaUM2 = 0.0
            out.filmRender.grain.blur = 0.0
            out.printRender.glare.blur = 0.0
            out.camera.lensBlurUM = 0.0
            out.scanner.lensBlurUM = 0.0
            out.scanner.chromaNREnabled = false
            out.scanner.unsharpMaskEnabled = false
            out.scanner.unsharpMaskAmount = 0.0
        }

        if applyStocksSpecifics {
            applyFilmSpecifics(&out)
            applyPrintSpecifics(&out)
        }

        if out.debug.lutMode {
            out.debug.deactivateSpatialEffects = true
            out.debug.deactivateStochasticEffects = true
            out.camera.autoExposure = false
            out.scanner.autoLevels = false
            out.scanner.whiteLevelShift = 0
            out.scanner.blackLevelShift = 0
            out.scanner.chromaNREnabled = false
            out.scanner.unsharpMaskEnabled = false
            out.scanner.unsharpMaskAmount = 0.0
        }

        if out.debug.deactivateSpatialEffects {
            out.filmRender.halation.scatterCoreUM = SIMD3(0.0, 0.0, 0.0)
            out.filmRender.halation.scatterTailUM = SIMD3(0.0, 0.0, 0.0)
            out.filmRender.halation.halationFirstSigmaUM = SIMD3(0.0, 0.0, 0.0)
            out.filmRender.dirCouplers.diffusionSizeUM = 0.0
            out.filmRender.grain.blur = 0.0
            out.filmRender.grain.blurDyeCloudsUM = 0.0
            out.printRender.glare.blur = 0.0
            out.camera.lensBlurUM = 0.0
            out.enlarger.lensBlurUM = 0.0
            out.enlarger.paperBlurUM = 0.0
            out.enlarger.diffusionFilter.active = false
            out.camera.diffusionFilter.active = false
            out.scanner.lensBlurUM = 0.0
            out.scanner.chromaNREnabled = false
            out.scanner.unsharpMaskEnabled = false
            out.scanner.unsharpMaskAmount = 0.0
        }

        if out.debug.deactivateStochasticEffects {
            out.filmRender.grain.active = false
            out.printRender.glare.active = false
        }

        return out
    }

    private static func applyFilmSpecifics(_ params: inout RuntimePhotoParams) {
        if params.film.isPositive {
            params.filmRender.dirCouplers.gammaSamelayerRGB = SIMD3(0.12, 0.08, 0.06)
            params.filmRender.dirCouplers.gammaInterlayerRToGB = SIMD2(0.12, 0.06)
            params.filmRender.dirCouplers.gammaInterlayerGToRB = SIMD2(0.08, 0.06)
            params.filmRender.dirCouplers.gammaInterlayerBToRG = SIMD2(0.06, 0.06)
        }

        if params.film.isNegative {
            params.filmRender.dirCouplers.gammaSamelayerRGB = SIMD3(0.336, 0.319, 0.273)
            params.filmRender.dirCouplers.gammaInterlayerRToGB = SIMD2(0.353, 0.302)
            params.filmRender.dirCouplers.gammaInterlayerGToRB = SIMD2(0.154, 0.353)
            params.filmRender.dirCouplers.gammaInterlayerBToRG = SIMD2(0.168, 0.226)
        }

        applyHalationPreset(&params)

        switch params.film.info.stock {
        case "fujifilm_velvia_100":
            params.filmRender.dirCouplers.gammaSamelayerRGB = SIMD3(0.108, 0.072, 0.054)
            params.filmRender.dirCouplers.gammaInterlayerRToGB = SIMD2(0.108, 0.054)
            params.filmRender.dirCouplers.gammaInterlayerGToRB = SIMD2(0.072, 0.054)
            params.filmRender.dirCouplers.gammaInterlayerBToRG = SIMD2(0.054, 0.054)
        case "fujifilm_provia_100f":
            params.filmRender.dirCouplers.gammaSamelayerRGB = SIMD3(0.156, 0.104, 0.078)
            params.filmRender.dirCouplers.gammaInterlayerRToGB = SIMD2(0.156, 0.078)
            params.filmRender.dirCouplers.gammaInterlayerGToRB = SIMD2(0.104, 0.078)
            params.filmRender.dirCouplers.gammaInterlayerBToRG = SIMD2(0.078, 0.078)
        default:
            break
        }
    }

    private static func applyHalationPreset(_ params: inout RuntimePhotoParams) {
        guard params.film.isFilm else { return }
        let key = "\(params.film.info.use)|\(params.film.info.antihalation)"
        guard let preset = halationPresets[key] else { return }
        params.filmRender.halation.halationFirstSigmaUM = preset.sigmaH
        params.filmRender.halation.halationStrength = preset.strength
    }

    private static func applyPrintSpecifics(_ params: inout RuntimePhotoParams) {
        // Matches Python _apply_print_specifics hook.
        _ = params
    }
}
