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
    // MARK: - Adaptive Preview Size

    /// Reports the preview canvas size; re-decodes the preview only when the size bucket changes.
    func updatePreviewCanvas(size: CGSize, displayScale: CGFloat) {
        let pixels = Double(max(size.width, size.height) * max(displayScale, 1.0))
        guard pixels.isFinite, pixels > 0 else { return }
        let target = Int(pixels.rounded(.up))
        let bucket = Self.previewLongEdgeBuckets.first { $0 >= target } ?? Self.maxPreviewLongEdge
        guard bucket != previewLongEdge else { return }
        previewLongEdge = bucket
        guard activeSource != nil, bucket != decodedPreviewLongEdge, !isExporting else { return }
        #if os(macOS)
        // The canvas already waited for the zoom to rest, and a smaller draft would only look worse.
        scheduleRAWDecodeAndSimulate(immediate: true)
        #else
        scheduleRAWDecodeAndSimulate()
        #endif
    }

    // MARK: - Scene Phase

    func scenePhaseChanged(_ phase: ScenePhase) {
        scenePhase = phase
        switch phase {
        case .background:
            cancelExportDepthPreload(releaseAll: true)
            if isExporting {
                exportWentToBackground = true
            }
        case .active:
            if needsRenderWhenActive && !isExporting {
                needsRenderWhenActive = false
                scheduleSimulation(immediate: true)
            } else {
                scheduleExportDepthPreload()
            }
        default:
            break
        }
    }

    // MARK: - Debounced RAW Decode & Simulation

    internal func scheduleRAWDecodeAndSimulate(immediate: Bool = false, ensureResources: Bool = false) {
        guard !isExporter else { return }
        #if os(macOS)
        requestLiveDecode(isGradual: !immediate, ensureResources: ensureResources)
        #else
        startRAWDecode(immediate: immediate, ensureResources: ensureResources)
        #endif
    }

    /// `draftLongEdge` decodes a smaller preview while a setting is still moving (Mac).
    internal func startRAWDecode(
        immediate: Bool, ensureResources: Bool, draftLongEdge: Int? = nil,
        completion: (@MainActor () -> Void)? = nil
    ) {
        guard !isExporting else { return }
        decodeTask?.cancel()
        guard let source = activeSource else { return }
        let bypassFilm = bypassFilmSimulation
        let currentDecodeParams = effectiveProRAWParams(forBypass: bypassFilm)
        let applier = rawProfileApplier(for: currentDecodeParams)
        let baseParams = applier?.decodeParams(currentDecodeParams) ?? currentDecodeParams
        let cachedBase = applier == nil ? nil : previewDNGBase
        let isDraft = draftLongEdge != nil
        let maxLongEdge = draftLongEdge ?? previewLongEdge
        let sourceID = committedSourceID
        let initialAllowLatest = allowLatestRAWDecoder
        let explicitlyRequestsRAW9 = currentDecodeParams.decoderVersion.map(ProRAWDecoder.isRAW9Version) ?? false

        #if os(macOS)
        // While only the exposure moves, a decode at hand is made lighter or darker.
        let light = isDraft ? movableLight(for: baseParams, isDisplayP3: applier != nil) : nil
        #endif

        decodeTask = Task { [weak self] in
            defer { completion?() }
            if !immediate {
                try? await Task.sleep(nanoseconds: 120_000_000)
            }
            guard !Task.isCancelled, let self, sourceID == self.committedSourceID else { return }
            self.isDecodingRAW = true

            do {
                var useLatestDecoder = explicitlyRequestsRAW9 && initialAllowLatest
                if ensureResources && explicitlyRequestsRAW9 {
                    self.isDownloadingRAWResources = true
                    do {
                        try await Self.runDetached {
                            try Task.checkCancellation()
                            try await Self.downloadRAWResourcesIfNeeded(
                                source: source,
                                requestedDecoderVersion: currentDecodeParams.decoderVersion,
                                preferLatestDecoder: true
                            )
                        }
                        useLatestDecoder = true
                        if sourceID == self.committedSourceID {
                            self.allowLatestRAWDecoder = true
                        }
                    } catch is CancellationError {
                        self.isDownloadingRAWResources = false
                        throw CancellationError()
                    } catch {
                        useLatestDecoder = false
                    }
                    guard !Task.isCancelled, sourceID == self.committedSourceID else { return }
                    self.isDownloadingRAWResources = false
                }

                let resolvedUseLatest = useLatestDecoder
                // Serialize preview decodes: CIRAWFilter cannot be interrupted, so a new decode waits
                // for the previous one and is skipped if it was cancelled in the meantime.
                let previous = self.previewDecodeWork
                #if os(macOS)
                var movedLight: LivePreview.Light?
                if let light {
                    let draft = light.decoded.buffer.width == LivePreview.makeDraftWidth(light.decoded.buffer)
                        ? light : try await Self.runDetached { light.draft() }
                    self.live.light = draft
                    movedLight = draft
                }
                let moved = movedLight
                #endif
                let work = Task.detached(priority: .userInitiated) { () throws -> DecodedImageResult in
                    #if os(macOS)
                    if let moved { return moved.exposed(to: baseParams.exposureEV) }
                    #endif
                    _ = await previous?.result
                    try Task.checkCancellation()
                    if let cachedBase, cachedBase.params == baseParams, cachedBase.longEdge == maxLongEdge,
                       cachedBase.preferLatestDecoder == resolvedUseLatest {
                        return cachedBase.decoded
                    }
                    return try Self.decode(
                        source: source,
                        params: baseParams,
                        maxLongEdge: maxLongEdge,
                        preferLatestDecoder: resolvedUseLatest,
                        rawInDisplayP3: applier != nil
                    )
                }
                #if os(macOS)
                // The next real decode still has to wait for the last one.
                if moved == nil { self.previewDecodeWork = work }
                let keepsBase = moved != nil
                #else
                self.previewDecodeWork = work
                let keepsBase = false
                #endif
                let decoded = try await withTaskCancellationHandler {
                    try await work.value
                } onCancel: {
                    work.cancel()
                }

                let preview = try await Self.runDetached {
                    try applier?.apply(to: decoded.buffer) ?? decoded.buffer
                }
                guard !Task.isCancelled, sourceID == self.committedSourceID else { return }
                if keepsBase {
                    // `previewDNGBase` stays the last real decode.
                } else if applier != nil {
                    self.previewDNGBase = PreviewDNGBase(params: baseParams, longEdge: maxLongEdge,
                                                         preferLatestDecoder: resolvedUseLatest, decoded: decoded)
                } else {
                    self.previewDNGBase = nil
                }
                if self.decodedBypassFilm != bypassFilm {
                    self.sourceRevision &+= 1
                    self.depthPrewarmTask?.cancel()
                    self.cachedDepthKey = nil
                    self.cachedDepthTexture = nil
                }
                self.decodedBypassFilm = bypassFilm
                self.previewInputBuffer = preview
                #if os(macOS)
                self.live.hasDraftInput = isDraft
                if !isDraft { self.live.light = nil }
                #endif
                self.decodedPreviewLongEdge = maxLongEdge
                self.decodedProRAWParams = currentDecodeParams
                self.cachedPreviewBokehKey = nil
                self.cachedPreviewBokehBuffer = nil
                self.sourceInputColorSpace = decoded.inputColorSpace
                self.sourceInputCCTFDecoding = decoded.inputCCTFDecoding
                self.isLocalToneMapSupported = decoded.isLocalToneMapSupported
                if let temp = decoded.asShotTemperature {
                    self.asShotTemperature = temp
                }
                if let tint = decoded.asShotTint {
                    self.asShotTint = tint
                }
                self.rawDecoderVersion = decoded.decoderVersion
                self.supportedRAWDecoderVersions = decoded.supportedDecoderVersions
                if let actual = decoded.decoderVersion,
                   self.proRAWParams.decoderVersion != nil,
                   self.proRAWParams.decoderVersion != actual {
                    self.suppressReactiveUpdates = true
                    self.proRAWParams.decoderVersion = actual
                    self.suppressReactiveUpdates = false
                    self.decodedProRAWParams.decoderVersion = actual
                }

                if isDraft {
                    self.decodedPreviewDidChange(isDraft: true)
                    return
                }
                let origImage = try await Self.runDetached {
                    ImagePixelConverter.makePreviewUIImage(
                        from: preview,
                        colorSpaceName: decoded.inputColorSpace,
                        isCCTFEncoded: decoded.inputCCTFDecoding
                    )
                }

                guard !Task.isCancelled, sourceID == self.committedSourceID else { return }
                self.originalUIImage = origImage
                // Keep the busy indicator while a newer import is still in flight.
                self.isDecodingRAW = self.pendingLoadGeneration != nil
                self.decodedPreviewDidChange(isDraft: false)
            } catch is CancellationError {
                return
            } catch {
                if !Task.isCancelled && sourceID == self.committedSourceID {
                    self.isDecodingRAW = self.pendingLoadGeneration != nil
                    self.errorMessage = Self.userMessage(for: error)
                    // Still show a render of the current image.
                    if self.previewInputBuffer != nil {
                        self.scheduleSimulation(immediate: true)
                    }
                }
            }
        }
    }

    private func decodedPreviewDidChange(isDraft: Bool) {
        #if os(macOS)
        // Show this exposure even if the slider has moved on; the next decode is already waiting.
        requestLiveRender(allowsOlderExposure: true, startsSharp: !isDraft && !live.wantsDecode)
        #else
        scheduleSimulation(immediate: true)
        #endif
    }

    internal func scheduleSimulation(immediate: Bool = false) {
        guard !isExporter else { return }
        #if os(macOS)
        requestLiveRender()
        #else
        startSimulation(immediate: immediate)
        #endif
    }

    /// Renders the preview. `isDraft` renders a smaller copy of it and leaves `isRendering` on, because the
    /// full-size render follows (Mac). Returns false when there is nothing that can be rendered now.
    @discardableResult
    internal func startSimulation(
        immediate: Bool, isDraft: Bool = false, allowsOlderExposure: Bool = false,
        completion: (@MainActor () -> Void)? = nil
    ) -> Bool {
        renderTask?.cancel()
        guard let rawInputBuffer = previewInputBuffer, let source = activeSource,
              !bypassChangesRAWDecode || decodedBypassFilm == bypassFilmSimulation,
              allowsOlderExposure || decodedProRAWParams.exposureEV == activeProRAWParams.exposureEV
        else { return false }

        let activeLens = lensSettings
        let bypassFilm = bypassFilmSimulation
        let rev = sourceRevision
        let bokehKey = PreviewBokehCacheKey(
            sourceRevision: rev,
            proRAWParams: decodedProRAWParams,
            previewLongEdge: decodedPreviewLongEdge,
            lensRenderKey: activeLens.renderKey
        )
        #if os(macOS)
        let cachedDraftInput = live.draftInput
        let inputRevision = live.inputRevision
        let cachedBokeh: ImageBuffer? = !activeLens.isActive ? nil
            : isDraft ? (live.draftBokehKey == bokehKey ? live.draftBokeh : nil)
            : (cachedPreviewBokehKey == bokehKey ? cachedPreviewBokehBuffer : nil)
        // Names the pixels that reach the film; unknown while a new lens picture is being made.
        let filmInputID: String? = activeLens.isActive && cachedBokeh == nil ? nil
            : "\(live.inputRevision) \(isDraft) \(activeLens.isActive ? live.bokehRevision : 0)"
                + " \(String(describing: params.io.filmAspectRatio))"
        #else
        let filmInputID: String? = nil
        let cachedBokeh: ImageBuffer? = (activeLens.isActive && cachedPreviewBokehKey == bokehKey)
            ? cachedPreviewBokehBuffer
            : nil
        #endif
        let needsBokehPass = activeLens.isActive && cachedBokeh == nil

        var rawSimParams = effectiveFilmParams
        if rawSimParams.io.filmAspectRatio != nil {
            rawSimParams.io.crop = false
        }
        if activeLens.isActive {
            // OpticalBokehKit outputs Linear Display P3 HDR directly; SpektrafilmCore ingests it without round-tripping to BT.2020.
            rawSimParams.io.inputColorSpace = "Display P3"
            rawSimParams.io.inputCCTFDecoding = false
        } else {
            rawSimParams.io.inputColorSpace = sourceInputColorSpace
            rawSimParams.io.inputCCTFDecoding = sourceInputCCTFDecoding
        }
        rawSimParams.settings.previewMode = false

        let capturedRawParams = rawSimParams
        let capturedSourceColorSpace = sourceInputColorSpace
        let capturedSourceCCTF = sourceInputCCTFDecoding
        let capturedEXIF = opticalEXIF
        let capturedDepthKey = cachedDepthKey
        let capturedDepthTex = cachedDepthTexture

        struct PreviewOutcome: @unchecked Sendable {
            let uiImage: UIImage?
            let levelEndpoints: ScannerLevelEndpoints?
            let histogram: RGBHistogramData?
            let elapsedSeconds: Double
            let backendName: String
            let computedBokehBuffer: ImageBuffer?
            var draftInput: ImageBuffer?
            var stageTimings: [String: Double] = [:]
            let computedDepthTexture: MTLTexture?
            let computedDepthKey: DepthCacheKey?
            let resolvedFocusMeters: Float?
        }

        renderTask = Task { [weak self] in
            defer { completion?() }
            if !immediate {
                try? await Task.sleep(nanoseconds: 55_000_000)
            }
            let capturedParams = ParamsBuilder.digestParams(capturedRawParams, applyStocksSpecifics: false)
            guard !Task.isCancelled, let self else { return }
            if self.scenePhase == .background {
                // GPU work is not permitted in the background; render once the app is active again.
                self.needsRenderWhenActive = true
                self.isRendering = false
                self.isApplyingLens = false
                return
            }
            self.isRendering = true
            self.isApplyingLens = needsBokehPass

            let shouldComputeHist = self.showHistogram
            do {
                let outcome: PreviewOutcome = try await Self.runDetached {
                    try Task.checkCancellation()

                    #if os(macOS)
                    let inputBuffer = isDraft ? cachedDraftInput ?? LivePreview.makeDraft(rawInputBuffer) : rawInputBuffer
                    #else
                    let inputBuffer = rawInputBuffer
                    #endif
                    let fullFrame: ImageBuffer
                    var newBokehBuffer: ImageBuffer? = nil
                    var newDepthTex: MTLTexture? = nil
                    var newDepthKey: DepthCacheKey? = nil
                    var resolvedFocus: Float? = nil
                    var lensElapsed = 0.0

                    if activeLens.isActive, let error = LensEmulationEngine.shared.depthModels.importError {
                        throw error
                    }
                    if let cachedBokeh {
                        fullFrame = cachedBokeh
                    } else if activeLens.isActive {
                        let depthTex: MTLTexture
                        let neededKey = DepthCacheKey(sourceRevision: rev, variant: activeLens.previewDepthVariant)
                        if let existing = capturedDepthTex, capturedDepthKey == neededKey {
                            depthTex = existing
                        } else {
                            let cg = try ProRAWDecoder.makeDepthSDRCGImage(
                                fromSource: source, maxLongEdge: Self.depthInputLongEdge(for: activeLens.previewDepthVariant)
                            )
                            depthTex = try LensEmulationEngine.shared.estimateDepthTexture(
                                from: cg,
                                focalLength35mmEquiv: capturedEXIF.effectiveFocalLength35mmEquiv,
                                variant: activeLens.previewDepthVariant
                            )
                            newDepthTex = depthTex
                            newDepthKey = neededKey
                        }
                        try Task.checkCancellation()
                        let bokehRes = try LensEmulationEngine.shared.applyBokehToBuffer(
                            sourceBuffer: inputBuffer,
                            sourceColorSpace: capturedSourceColorSpace,
                            isCCTFEncoded: capturedSourceCCTF,
                            depthMetersTexture: depthTex,
                            settings: activeLens,
                            exif: capturedEXIF,
                            quality: .balanced
                        )
                        fullFrame = bokehRes.buffer
                        newBokehBuffer = bokehRes.buffer
                        resolvedFocus = bokehRes.resolvedFocusMeters
                        lensElapsed = bokehRes.elapsedSeconds
                    } else {
                        fullFrame = inputBuffer
                    }

                    try Task.checkCancellation()
                    let filmInputBuffer = fullFrame.cropped(to: capturedParams.io.filmAspectRatio)
                    let outputBuffer: ImageBuffer
                    let endpoints: ScannerLevelEndpoints?
                    let outputSpace: String
                    let outputCCTF: Bool
                    let simElapsed: Double
                    let backendName: String
                    var stageTimings: [String: Double] = [:]
                    if bypassFilm {
                        endpoints = nil
                        outputBuffer = filmInputBuffer
                        outputSpace = activeLens.isActive ? "Display P3" : capturedSourceColorSpace
                        outputCCTF = activeLens.isActive ? false : capturedSourceCCTF
                        simElapsed = 0.0
                        backendName = "Bypass"
                    } else {
                        var previewParams = capturedParams
                        previewParams.settings.useDyeCloudPreviewProxy = true
                        let result = try await MetalSimulationBackend.shared.simulate(
                            image: filmInputBuffer,
                            params: previewParams,
                            filmInputID: filmInputID,
                            stageHandler: nil
                        )
                        endpoints = result.levelEndpoints
                        stageTimings = result.timings
                        outputBuffer = result.image
                        outputSpace = capturedParams.io.outputColorSpace
                        outputCCTF = capturedParams.io.outputCCTFEncoding
                        simElapsed = result.totalElapsedTime
                        backendName = result.backendName
                    }
                    try Task.checkCancellation()
                    let uiImage = ImagePixelConverter.makePreviewUIImage(
                        from: outputBuffer,
                        colorSpaceName: outputSpace,
                        isCCTFEncoded: outputCCTF
                    )
                    let hist: RGBHistogramData? = shouldComputeHist
                        ? ImagePixelConverter.computeHistogram(
                            from: outputBuffer,
                            colorSpaceName: outputSpace,
                            isCCTFEncoded: outputCCTF
                        )
                        : nil
                    return PreviewOutcome(
                        uiImage: uiImage,
                        levelEndpoints: endpoints,
                        histogram: hist,
                        elapsedSeconds: simElapsed + lensElapsed,
                        backendName: backendName,
                        computedBokehBuffer: newBokehBuffer,
                        draftInput: isDraft ? inputBuffer : nil,
                        stageTimings: stageTimings,
                        computedDepthTexture: newDepthTex,
                        computedDepthKey: newDepthKey,
                        resolvedFocusMeters: resolvedFocus
                    )
                }

                guard !Task.isCancelled else { return }
                #if os(macOS)
                self.live.stageTimings = outcome.stageTimings
                if outcome.computedBokehBuffer != nil { self.live.bokehRevision += 1 }
                if isDraft, self.live.inputRevision == inputRevision {
                    self.live.draftInput = outcome.draftInput
                    if let newBokeh = outcome.computedBokehBuffer {
                        self.live.draftBokehKey = bokehKey
                        self.live.draftBokeh = newBokeh
                    }
                }
                #endif
                if !isDraft, let newBokeh = outcome.computedBokehBuffer, self.sourceRevision == rev {
                    self.cachedPreviewBokehKey = bokehKey
                    self.cachedPreviewBokehBuffer = newBokeh
                }
                if let newDepth = outcome.computedDepthTexture, let newKey = outcome.computedDepthKey, self.sourceRevision == rev {
                    self.cachedDepthKey = newKey
                    self.cachedDepthTexture = newDepth
                }
                if let resolved = outcome.resolvedFocusMeters {
                    self.resolvedFocusDistanceMeters = resolved
                }

                if self.sourceRevision == rev { self.levelEndpoints = outcome.levelEndpoints }
                self.renderedUIImage = outcome.uiImage
                if let hist = outcome.histogram {
                    self.histogram = hist
                    self.histogramNeedsRefresh = false
                } else if self.showHistogram, let cgImg = outcome.uiImage?.cgImage {
                    self.histogramNeedsRefresh = false
                    self.histogramGeneration &+= 1
                    let gen = self.histogramGeneration
                    Task.detached(priority: .utility) { [weak self] in
                        let computed = ImagePixelConverter.computeHistogram(from: cgImg)
                        await MainActor.run { [weak self] in
                            guard let self, self.histogramGeneration == gen else { return }
                            self.histogram = computed
                        }
                    }
                } else {
                    self.histogramNeedsRefresh = true
                }
                let ms = Int((outcome.elapsedSeconds * 1000.0).rounded())
                if let entry = activeLens.selectedEntry {
                    let fStr = entry.apertureLabel(activeLens.fNumber)
                    self.renderTimingLabel = "\(ms) ms · \(entry.shortName) \(fStr)"
                } else {
                    self.renderTimingLabel = "\(ms) ms · \(outcome.backendName)"
                }
                self.isApplyingLens = false
                if isDraft { return }
                self.isRendering = false
                self.scheduleExportDepthPreload()
            } catch is CancellationError {
                if !Task.isCancelled {
                    self.isApplyingLens = false
                    self.isRendering = false
                }
            } catch {
                if !Task.isCancelled {
                    self.isApplyingLens = false
                    self.isRendering = false
                    if case MetalEngineError.backgroundExecutionNotPermitted = error {
                        self.needsRenderWhenActive = true
                    } else {
                        self.errorMessage = Self.userMessage(for: error)
                    }
                }
            }
        }
        return true
    }

}
