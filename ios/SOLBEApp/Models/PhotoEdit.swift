import Foundation
import SpektrafilmCore

/// Everything the user can change about one photo, for saving, undo and copying between photos.
///
/// Film and paper are kept by stock name: their curves contain NaN, which never compares equal, and they
/// always come from the bundled profiles. Colour spaces of the source and the export are not edits.
struct PhotoEdit: Codable, Equatable, Sendable {
    /// 2: SOLBE 1.0.5 replaced the white and black point switches with level shifts.
    static let currentVersion = 2

    private(set) var version = Self.currentVersion
    private var filmStock: String
    private var printStock: String
    private var params: RuntimePhotoParams
    private(set) var raw: ProRAWDecodeParams
    private(set) var bypassesFilm: Bool
    private(set) var bypassTone: EditorViewModel.RAWBypassToneOverrides?
    private(set) var lens: LensEmulationSettings

    init(
        params: RuntimePhotoParams,
        raw: ProRAWDecodeParams,
        bypassesFilm: Bool,
        bypassTone: EditorViewModel.RAWBypassToneOverrides?,
        lens: LensEmulationSettings
    ) {
        filmStock = params.film.info.stock
        printStock = params.print.info.stock
        var stripped = params
        stripped.film = Profile()
        stripped.print = Profile()
        let neutral = IOParams()
        stripped.io.inputColorSpace = neutral.inputColorSpace
        stripped.io.inputCCTFDecoding = neutral.inputCCTFDecoding
        stripped.io.outputColorSpace = neutral.outputColorSpace
        self.params = stripped
        self.raw = raw
        self.bypassesFilm = bypassesFilm
        self.bypassTone = bypassTone
        self.lens = lens
    }

    /// Reads a saved edit of this or an earlier version.
    static func read(_ data: Data) throws -> PhotoEdit {
        var edit = try JSONDecoder().decode(PhotoEdit.self, from: data)
        guard edit.version <= currentVersion else { throw CocoaError(.fileReadCorruptFile) }
        if edit.version < 2 {
            let old = try JSONDecoder().decode(Version1.self, from: data).params.scanner
            let white = old.white_correction ?? false, black = old.black_correction ?? false
            edit.params.scanner.autoLevels = white || black
            edit.params.scanner.whiteLevelShift = white || !black ? nil : 0
            edit.params.scanner.blackLevelShift = black || !white ? nil : 0
            edit.version = currentVersion
        }
        return edit
    }

    private struct Version1: Decodable {
        struct Params: Decodable { var scanner: Scanner }
        struct Scanner: Decodable { var white_correction: Bool?; var black_correction: Bool? }
        var params: Params
    }

    /// Full parameters, with the colour spaces taken from `live`. Throws if a film or paper is unknown.
    func resolvedParams(live: RuntimePhotoParams) throws -> RuntimePhotoParams {
        var resolved = params
        resolved.film = try ProfileRepository.shared.profile(named: filmStock)
        resolved.print = try ProfileRepository.shared.profile(named: printStock)
        resolved.io.inputColorSpace = live.io.inputColorSpace
        resolved.io.inputCCTFDecoding = live.io.inputCCTFDecoding
        resolved.io.outputColorSpace = live.io.outputColorSpace
        return resolved
    }

    /// This photo's edit after pasting `copied` onto it. What belongs to the photo itself stays: focus
    /// point, exposure, white balance, RAW decoder and frame shape.
    func pasting(_ copied: PhotoEdit) -> PhotoEdit {
        var result = copied
        result.raw.exposureEV = raw.exposureEV
        result.raw.temperature = raw.temperature
        result.raw.tint = raw.tint
        result.raw.decoderVersion = raw.decoderVersion
        result.bypassTone?.exposureEV = bypassTone?.exposureEV ?? 0
        result.lens.focusPoint = lens.focusPoint
        result.params.camera.autoExposure = params.camera.autoExposure
        result.params.io.filmAspectRatio = params.io.filmAspectRatio
        return result
    }
}

/// Where a newly loaded photo's settings come from.
enum LoadEditPolicy: Sendable {
    /// Keep the current film settings and reset RAW and lens (iPhone).
    case carryOver
    case defaults
    case restore(PhotoEdit)

    var restored: PhotoEdit? {
        if case .restore(let edit) = self { return edit }
        return nil
    }
}

/// Called on the main actor right before and right after the loaded photo replaces the current one, with
/// no suspension in between, so an edit can never be attributed to the wrong photo.
struct LoadHooks {
    /// The same load, already made or being made ahead of time.
    var prepared: Task<EditorViewModel.PreparedLoad, Error>?
    var willReplace: @MainActor () -> Void = {}
    var didReplace: @MainActor () -> Void = {}
}

extension EditorViewModel {
    func captureEdit() -> PhotoEdit {
        PhotoEdit(params: params, raw: proRAWParams, bypassesFilm: bypassFilmSimulation,
                  bypassTone: bypassToneOverrides, lens: lensSettings)
    }

    /// Applies a saved, undone or pasted edit to the loaded photo and renders once.
    func applyEdit(_ edit: PhotoEdit) {
        let resolved: RuntimePhotoParams
        do {
            resolved = try edit.resolvedParams(live: params)
        } catch {
            errorMessage = Self.userMessage(for: error)
            return
        }
        let previousRAW = activeProRAWParams
        let previousBypass = bypassFilmSimulation
        let previousLens = lensSettings.renderKey

        suppressReactiveUpdates = true
        params = resolved
        bypassFilmSimulation = edit.bypassesFilm
        proRAWParams = edit.raw
        bypassToneOverrides = edit.bypassTone
        suppressReactiveUpdates = false
        lensSettings = edit.lens
        initialFilmEV = filmMeter?.ev(for: params) ?? initialFilmEV

        if lensSettings.renderKey != previousLens {
            cachedPreviewBokehKey = nil
            cachedPreviewBokehBuffer = nil
            resolvedFocusDistanceMeters = nil
        }
        clearExportEstimateCache()
        if activeProRAWParams != previousRAW || bypassFilmSimulation != previousBypass {
            renderTask?.cancel()
            let needsRAW9 = proRAWParams.decoderVersion.map(ProRAWDecoder.isRAW9Version) ?? false
            scheduleRAWDecodeAndSimulate(immediate: true, ensureResources: needsRAW9)
        } else {
            scheduleSimulation(immediate: true)
        }
    }
}
