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

    var stageTimings: [String: Double] = [:]
    private var nextID = 0
    /// Seconds per megapixel of the last full-size preview.
    private var fullSizeCost: Double?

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

    func measured(seconds: Double, pixels: Int) {
        guard pixels > 0 else { return }
        fullSizeCost = seconds / (Double(pixels) / 1e6)
    }

    func needsDraft(_ input: ImageBuffer) -> Bool {
        guard max(input.width, input.height) > Self.draftLongEdge * 5 / 4 else { return false }
        guard let fullSizeCost else { return true }
        return fullSizeCost * Double(input.pixelCount) / 1e6 > Self.smoothSeconds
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
        let hasDraft = previewInputBuffer.map(live.needsDraft) ?? false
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
        let run = LivePreview.Run(id: live.makeID(), sourceID: committedSourceID, isDraft: isDraft)
        let pixels = previewInputBuffer?.pixelCount ?? 0
        let start = ProcessInfo.processInfo.systemUptime
        live.render = run
        let didStart = startSimulation(immediate: true, isDraft: isDraft, allowsOlderExposure: allowsOlderExposure) { [weak self] in
            self?.liveRenderEnded(run, pixels: pixels, seconds: ProcessInfo.processInfo.systemUptime - start)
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
        if !run.isDraft { live.measured(seconds: seconds, pixels: pixels) }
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
        guard previewLongEdge > LivePreview.draftLongEdge * 5 / 4, sourceKind.isRAW else { return false }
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
