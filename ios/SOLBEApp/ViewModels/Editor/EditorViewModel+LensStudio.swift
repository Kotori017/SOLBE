import Metal
import OpticalBokehKit

extension EditorViewModel {
    // MARK: - Lens Emulation Studio Bridge

    /// True when the loaded photo includes complete optical EXIF metadata (physical focal length,
    /// working F-number, and exact sensor crop via `FocalLenIn35mmFilm` or `FocalPlaneResolution`).
    var hasOpticalEXIF: Bool {
        opticalEXIF.hasCompleteOpticalEXIF
    }

    var isLensEmulationAvailable: Bool {
        originalUIImage != nil && !isDecodingRAW && hasOpticalEXIF
    }

    func makeLensStudioSnapshot() -> LensStudioInputSnapshot? {
        guard hasOpticalEXIF, let buffer = previewInputBuffer, let orig = originalUIImage,
              let source = activeSource else { return nil }
        return LensStudioInputSnapshot(
            previewBuffer: buffer,
            sourceColorSpace: sourceInputColorSpace,
            isCCTFEncoded: sourceInputCCTFDecoding,
            originalImage: orig,
            source: source,
            sourceRevision: sourceRevision,
            exif: opticalEXIF,
            currentSettings: lensSettings,
            cachedDepthTexture: cachedDepthTexture,
            cachedDepthKey: cachedDepthKey
        )
    }

    func cacheDepthTexture(_ texture: MTLTexture, for key: DepthCacheKey) {
        guard key.sourceRevision == sourceRevision else { return }
        cachedDepthKey = key
        cachedDepthTexture = texture
    }

    func commitLensSettings(
        _ newSettings: LensEmulationSettings,
        depthTexture: MTLTexture?,
        depthKey: DepthCacheKey?,
        resolvedFocusMeters: Float?
    ) {
        newSettings.persistDepthPreferences()
        if let depthTexture, let depthKey, depthKey.sourceRevision == sourceRevision {
            cachedDepthKey = depthKey
            cachedDepthTexture = depthTexture
        }

        let renderChanged = (lensSettings.renderKey != newSettings.renderKey)
        lensSettings = newSettings
        resolvedFocusDistanceMeters = newSettings.isActive ? resolvedFocusMeters : nil
        if renderChanged || !newSettings.isActive || cachedPreviewBokehKey?.resourceRevision != LensEmulationEngine.shared.bokehResourceRevision {
            cachedPreviewBokehKey = nil
            cachedPreviewBokehBuffer = nil
            clearExportEstimateCache()
        }
        scheduleSimulation(immediate: true)
    }
}
