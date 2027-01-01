import Foundation
import SpektrafilmCore

/// Keeps the preview following the hand on the Mac.
///
/// The iPhone waits until a slider pauses before it renders. Here one picture is always in the works and the
/// newest settings come next, so dragging shows a steady stream of pictures. When a full-size preview takes too
/// long for that, a smaller one is shown while the setting moves and the full-size one as soon as it rests.
@MainActor
final class LivePreview {
    /// Long edge of the pictures shown while a setting moves.
    nonisolated static let draftLongEdge = 1280
    /// A full-size preview slower than this gets drafts.
    private static let smoothSeconds = 0.045

    struct Run {
        let id: Int
        let sourceID: Int
        let isDraft: Bool
        var needsFilm = true
        var inputRevision = 0
        var film: RuntimePhotoParams?
        var lens = LensEmulationSettings()
    }

    // Rendering
    var render: Run?
    var wantsRender = false
    var wantsOlderExposure = false
    var sharpenTask: Task<Void, Never>?
    // Decoding
    var decode: Run?
    var wantsDecode = false
    var wantsResources = false
    var finishDecodeTask: Task<Void, Never>?

    // Small copies of the current preview input
    private(set) var inputRevision = 0
    var draftInput: ImageBuffer?
    var draftBokehKey: EditorViewModel.PreviewBokehCacheKey?
    var draftBokeh: ImageBuffer?
    /// Changes with every new lens picture.
    var bokehRevision = 0

    var stageTimings: [String: Double] = [:]
    private var nextID = 0
    /// Seconds per megapixel of the last full-size previews, with and without developing the film again.
    private var fullSizeCosts: [Bool: Double] = [:]
    /// What the engine keeps of the last full-size preview: its input and film settings.
    private var developed: (input: Int, film: RuntimePhotoParams?, lens: LensEmulationSettings)?

    func inputChanged() {
        inputRevision += 1
        draftInput = nil
        draftBokehKey = nil
        draftBokeh = nil
    }

    func makeID() -> Int {
        nextID += 1
        return nextID
    }

    /// True when a full-size preview has to develop the film again rather than only print it.
    func needsFilm(_ editor: EditorViewModel) -> Bool {
        guard let developed else { return true }
        return developed.input != inputRevision || developed.lens != editor.lensSettings
            || developed.film != editor.params.filmingPart
    }

    func measured(_ run: Run, pixels: Int, seconds: Double) {
        guard pixels > 0 else { return }
        fullSizeCosts[run.needsFilm] = seconds / (Double(pixels) / 1e6)
        developed = (run.inputRevision, run.film, run.lens)
    }

    func needsDraft(_ editor: EditorViewModel) -> Bool {
        guard let input = editor.previewInputBuffer,
              max(input.width, input.height) > Self.draftLongEdge * 5 / 4 else { return false }
        guard let cost = fullSizeCosts[needsFilm(editor)] else { return true }
        return cost * Double(input.pixelCount) / 1e6 > Self.smoothSeconds
    }

    nonisolated static func makeDraft(_ input: ImageBuffer) -> ImageBuffer {
        let scale = Double(draftLongEdge) / Double(max(input.width, input.height))
        guard scale < 1 else { return input }
        return input.downscaled(toWidth: max(1, Int((Double(input.width) * scale).rounded())),
                                height: max(1, Int((Double(input.height) * scale).rounded())))
    }
}

extension EditorViewModel {
    // MARK: - Rendering

    /// Renders the current settings now, or right after the picture that is being rendered.
    func requestLiveRender(allowsOlderExposure: Bool = false, startsSharp: Bool = false) {
        live.sharpenTask?.cancel()
        live.sharpenTask = nil
        let hasDraft = live.needsDraft(self)
        if let run = live.render, run.sourceID == committedSourceID, renderTask?.isCancelled == false,
           run.isDraft || !hasDraft {
            live.wantsRender = true
            live.wantsOlderExposure = live.wantsOlderExposure || allowsOlderExposure
            return
        }
        // A full-size render that is no longer wanted gives way to the draft of the new settings.
        startLiveRender(isDraft: hasDraft && !startsSharp, allowsOlderExposure: allowsOlderExposure)
    }

    private func startLiveRender(isDraft: Bool, allowsOlderExposure: Bool) {
        live.wantsRender = false
        live.wantsOlderExposure = false
        var run = LivePreview.Run(id: live.makeID(), sourceID: committedSourceID, isDraft: isDraft)
        if !isDraft {
            run.needsFilm = live.needsFilm(self)
            run.inputRevision = live.inputRevision
            run.film = params.filmingPart
            run.lens = lensSettings
        }
        let current = run
        let pixels = previewInputBuffer?.pixelCount ?? 0
        let start = ProcessInfo.processInfo.systemUptime
        live.render = current
        let didStart = startSimulation(immediate: true, isDraft: isDraft, allowsOlderExposure: allowsOlderExposure) { [weak self] in
            self?.liveRenderEnded(current, pixels: pixels, seconds: ProcessInfo.processInfo.systemUptime - start)
        }
        if !didStart {
            live.render = nil
            isRendering = false
            isApplyingLens = false
        }
    }

    private func liveRenderEnded(_ run: LivePreview.Run, pixels: Int, seconds: Double) {
        guard live.render?.id == run.id else { return }
        live.render = nil
        // Cancelled from outside: a newer decode, load or export takes over.
        guard renderTask?.isCancelled == false, run.sourceID == committedSourceID else { return }
        if !run.isDraft { live.measured(run, pixels: pixels, seconds: seconds) }
        if live.wantsRender {
            requestLiveRender(allowsOlderExposure: live.wantsOlderExposure)
        } else if run.isDraft {
            sharpenSoon()
        }
    }

    private func sharpenSoon() {
        let sourceID = committedSourceID
        live.sharpenTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(90))
            guard !Task.isCancelled, let self else { return }
            guard sourceID == self.committedSourceID, !self.isExporting, self.pendingLoadGeneration == nil else {
                self.isRendering = false
                return
            }
            self.startLiveRender(isDraft: false, allowsOlderExposure: self.live.decode != nil)
        }
    }

    // MARK: - Decoding

    /// Decodes with the current RAW settings now, or right after the decode in progress.
    func requestLiveDecode(isGradual: Bool, ensureResources: Bool) {
        guard !isExporting, activeSource != nil else { return }
        live.finishDecodeTask?.cancel()
        live.finishDecodeTask = nil
        // Downloading a RAW model can take long, so that one is replaced instead of waited for.
        if let run = live.decode, run.sourceID == committedSourceID, decodeTask?.isCancelled == false,
           !isDownloadingRAWResources {
            live.wantsDecode = true
            live.wantsResources = live.wantsResources || ensureResources
            return
        }
        startLiveDecode(isDraft: isGradual && needsDraftDecode, ensureResources: ensureResources)
    }

    /// Saturation and vibrance only rework the decoded picture, which is fast at full size.
    private var needsDraftDecode: Bool {
        guard previewLongEdge > LivePreview.draftLongEdge * 5 / 4 else { return false }
        let params = effectiveProRAWParams(forBypass: bypassFilmSimulation)
        guard params != decodedProRAWParams else { return false }
        guard let base = previewDNGBase, base.longEdge == previewLongEdge,
              let applier = rawProfileApplier(for: params) else { return true }
        return applier.decodeParams(params) != base.params
    }

    private func startLiveDecode(isDraft: Bool, ensureResources: Bool) {
        live.wantsDecode = false
        live.wantsResources = false
        let run = LivePreview.Run(id: live.makeID(), sourceID: committedSourceID, isDraft: isDraft)
        live.decode = run
        startRAWDecode(immediate: true, ensureResources: ensureResources,
                       draftLongEdge: isDraft ? LivePreview.draftLongEdge : nil) { [weak self] in
            self?.liveDecodeEnded(run)
        }
    }

    private func liveDecodeEnded(_ run: LivePreview.Run) {
        guard live.decode?.id == run.id else { return }
        live.decode = nil
        guard decodeTask?.isCancelled == false, run.sourceID == committedSourceID else { return }
        if live.wantsDecode {
            startLiveDecode(isDraft: needsDraftDecode, ensureResources: live.wantsResources)
        } else if run.isDraft {
            let sourceID = committedSourceID
            live.finishDecodeTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(120))
                guard !Task.isCancelled, let self, sourceID == self.committedSourceID,
                      self.pendingLoadGeneration == nil, !self.isExporting else { return }
                self.startLiveDecode(isDraft: false, ensureResources: false)
            }
        }
    }
}
