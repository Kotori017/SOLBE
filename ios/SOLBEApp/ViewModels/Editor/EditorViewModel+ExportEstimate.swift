import Foundation
import SpektrafilmCore

extension EditorViewModel {
    func simulationExportDimensions(memorySafetyEnabled: Bool) -> (width: Int, height: Int)? {
        guard nativeWidth > 0, nativeHeight > 0 else { return nil }
        if memorySafetyEnabled,
           let limit = Self.exportLongEdgeLimit(
            nativeWidth: nativeWidth,
            nativeHeight: nativeHeight,
            lensActive: lensSettings.isActive
           ) {
            let longEdge = max(nativeWidth, nativeHeight)
            if longEdge > limit {
                let scale = Double(limit) / Double(longEdge)
                let w = max(1, Int((Double(nativeWidth) * scale).rounded()))
                let h = max(1, Int((Double(nativeHeight) * scale).rounded()))
                return (w, h)
            }
        }
        return (nativeWidth, nativeHeight)
    }

    /// Final output dimensions after applying the optional high-resolution auto-downscale (10–20 MP).
    /// Computed deterministically from `nativeWidth × nativeHeight` so the Export UI always matches
    /// the exact dimensions written to disk even if intermediate memory limits fluctuate.
    func finalExportDimensions(
        autoDownscaleHighRes: Bool,
        memorySafetyEnabled: Bool
    ) -> (width: Int, height: Int)? {
        guard nativeWidth > 0, nativeHeight > 0 else { return nil }
        let fullSimDims = simulationExportDimensions(memorySafetyEnabled: memorySafetyEnabled) ?? (nativeWidth, nativeHeight)
        let simDims = params.io.filmFrameDimensions(width: fullSimDims.width, height: fullSimDims.height)
        let nativeFrame = nativeFilmFrameDimensions
        guard autoDownscaleHighRes,
              let reduced = ImageExporter.autoDownscaledDimensions(width: nativeFrame.width, height: nativeFrame.height) else {
            return simDims
        }
        // Never upscale if an extreme memory limit forced simulation smaller than `reduced`.
        if simDims.width < reduced.width || simDims.height < reduced.height {
            return simDims
        }
        return reduced
    }

    func clearExportEstimateCache() {
        cachedEstimateKey = nil
        cachedEstimateBuffer = nil
    }

    /// Estimates the final exported file size in bytes for the chosen format, color space, quality,
    /// and optional high-resolution auto-downscale.
    /// Simulates a compact 2×2 quadrant mosaic at the exact full-resolution simulation pixel density (`pixelSizeUM`)
    /// so physical film grain, scene smoothness, and format-dependent effects match full-resolution simulation,
    /// applies the matching post-simulation downscale if enabled, then encodes with `ImageExporter`.
    func estimateExportFileSize(
        format: ExportFormat,
        colorSpace: ExportColorSpace,
        quality: Double,
        autoDownscaleHighRes: Bool = false,
        memorySafetyEnabled: Bool
    ) async -> Int64? {
        guard let fullSimDims = simulationExportDimensions(memorySafetyEnabled: memorySafetyEnabled) else { return nil }
        let simDims = params.io.filmFrameDimensions(width: fullSimDims.width, height: fullSimDims.height)
        let outDims = finalExportDimensions(
            autoDownscaleHighRes: autoDownscaleHighRes,
            memorySafetyEnabled: memorySafetyEnabled
        ) ?? simDims
        let targetPixels = Double(outDims.width) * Double(outDims.height)
        guard targetPixels > 0 else { return nil }

        let simW = simDims.width
        let simH = simDims.height
        let outW = outDims.width
        let outH = outDims.height
        let useBokehSample = lensSettings.isActive && cachedPreviewBokehBuffer != nil
            && cachedPreviewBokehKey?.resourceRevision == LensEmulationEngine.shared.bokehResourceRevision
        let sampleSourceBuffer = useBokehSample ? cachedPreviewBokehBuffer : previewInputBuffer
        let bypassFilm = bypassFilmSimulation
        let bypassSrcSpace = useBokehSample ? "Display P3" : sourceInputColorSpace
        let bypassSrcCCTF = useBokehSample ? false : sourceInputCCTFDecoding
        var estimateParams = effectiveFilmParams
        estimateParams.io.inputColorSpace = bypassSrcSpace
        estimateParams.io.inputCCTFDecoding = bypassSrcCCTF
        estimateParams.io.outputColorSpace = colorSpace.rawValue
        estimateParams.io.outputCCTFEncoding = true
        if estimateParams.io.filmAspectRatio != nil {
            estimateParams.io.crop = false
        }
        Self.sanitize(&estimateParams)

        let cacheKey = ExportEstimateCacheKey(
            sourceRevision: sourceRevision,
            bypassFilmSimulation: bypassFilm,
            params: estimateParams,
            proRAWParams: effectiveProRAWParams(forBypass: bypassFilm),
            lensRenderKey: useBokehSample ? lensSettings.renderKey : nil,
            redrawHighlights: lensSettings.redrawHighlights,
            targetWidth: simW,
            targetHeight: simH
        )

        let simulatedSample: ImageBuffer?
        if cachedEstimateKey == cacheKey, let cached = cachedEstimateBuffer {
            simulatedSample = cached
        } else if let previewInput = sampleSourceBuffer {
            let capturedEstimateParams = estimateParams
            let built: ImageBuffer? = try? await Self.runDetached(priority: .utility) {
                try Task.checkCancellation()
                let mosaicLongEdge = 640
                let targetLongEdge = max(simW, simH)
                let framedInput = previewInput.cropped(to: capturedEstimateParams.io.filmAspectRatio)
                let patchInput: ImageBuffer
                var patchParams = capturedEstimateParams

                if targetLongEdge <= mosaicLongEdge {
                    patchInput = framedInput
                } else {
                    patchInput = Self.makeExportDensityMosaic(
                        from: framedInput,
                        targetWidth: simW,
                        targetHeight: simH,
                        mosaicLongEdge: mosaicLongEdge
                    )
                    let actualPatchLongEdge = Double(max(patchInput.width, patchInput.height))
                    patchParams.camera.filmFormatMM = capturedEstimateParams.camera.filmFormatMM * (actualPatchLongEdge / Double(targetLongEdge))
                }

                try Task.checkCancellation()
                if bypassFilm {
                    return ImagePixelConverter.convertBufferForBypassDisplay(
                        buffer: patchInput,
                        sourceColorSpace: bypassSrcSpace,
                        isSourceCCTFEncoded: bypassSrcCCTF,
                        targetColorSpace: colorSpace.rawValue
                    )
                }
                return try await MetalSimulationBackend.shared.simulate(
                    image: patchInput,
                    params: patchParams
                ).image
            }
            if let built {
                cachedEstimateKey = cacheKey
                cachedEstimateBuffer = built
            }
            simulatedSample = built
        } else {
            simulatedSample = nil
        }

        guard let sampleBuffer = simulatedSample else { return nil }
        let clampedQ = min(max(quality, 0.0), 1.0)
        let shouldDownscaleSample = (outW < simW || outH < simH)
        let downscaleX = Double(outW) / Double(max(simW, 1))
        let downscaleY = Double(outH) / Double(max(simH, 1))

        return try? await Self.runDetached(priority: .utility) {
            try Task.checkCancellation()
            let encodeBuffer: ImageBuffer
            if shouldDownscaleSample {
                let sw = max(32, Int((Double(sampleBuffer.width) * downscaleX).rounded()))
                let sh = max(32, Int((Double(sampleBuffer.height) * downscaleY).rounded()))
                encodeBuffer = sampleBuffer.downscaled(toWidth: sw, height: sh)
            } else {
                encodeBuffer = sampleBuffer
            }

            let options = ExportOptions(
                format: format,
                colorSpace: colorSpace,
                isDisplayEncoded: true,
                quality: clampedQ,
                metadata: nil
            )
            let encoded = try ImageExporter.exportData(buffer: encodeBuffer, options: options)
            let samplePixels = Double(encodeBuffer.width * encodeBuffer.height)
            guard samplePixels > 0 else { return nil }

            let containerHeader: Double
            let metadataOverhead: Double
            switch format {
            case .jpeg:
                containerHeader = 700.0
                metadataOverhead = 24_576.0
            case .heic:
                containerHeader = 3_500.0
                metadataOverhead = 24_576.0
            case .tiff16:
                containerHeader = 1_024.0
                metadataOverhead = 32_768.0
            case .png16:
                containerHeader = 1_024.0
                metadataOverhead = 24_576.0
            }

            let payloadBytes = max(Double(encoded.count) - containerHeader, 512.0)
            let pixelRatio = targetPixels / samplePixels
            // Slight discount (~3%) for the 2 interior mosaic boundaries on lossy codecs when upscaling.
            let seamFactor: Double = (!format.is16Bit && pixelRatio > 1.5) ? 0.96 : 1.0
            return Int64((payloadBytes * pixelRatio * seamFactor + metadataOverhead).rounded())
        }
    }

    /// Samples 4 representative quadrant patches from `preview` at 1:1 target export spatial scale
    /// into a compact 2×2 mosaic so both scene smoothness and physical film grain match full-res export.
    nonisolated internal static func makeExportDensityMosaic(
        from preview: ImageBuffer,
        targetWidth: Int,
        targetHeight: Int,
        mosaicLongEdge: Int
    ) -> ImageBuffer {
        let targetLongEdge = max(targetWidth, targetHeight)
        let scale = Double(mosaicLongEdge) / Double(max(targetLongEdge, 1))
        let mW = max(64, Int((Double(targetWidth) * scale).rounded()) & ~1)
        let mH = max(64, Int((Double(targetHeight) * scale).rounded()) & ~1)
        let halfW = mW / 2
        let halfH = mH / 2
        var out = [Float](repeating: 0, count: mW * mH * 3)

        let patchFracW = Double(halfW) / Double(max(targetWidth, 1))
        let patchFracH = Double(halfH) / Double(max(targetHeight, 1))
        let maxOX = max(0.0, 1.0 - patchFracW)
        let maxOY = max(0.0, 1.0 - patchFracH)
        let ox0 = min(0.18, maxOX)
        let ox1 = min(0.58, maxOX)
        let oy0 = min(0.18, maxOY)
        let oy1 = min(0.58, maxOY)

        let quadrants: [(Double, Double, Int, Int)] = [
            (ox0, oy0, 0, 0),
            (ox1, oy0, halfW, 0),
            (ox0, oy1, 0, halfH),
            (ox1, oy1, halfW, halfH),
        ]

        let srcW = preview.width
        let srcH = preview.height
        let srcCh = preview.channels
        let srcMaxX = Double(max(srcW - 1, 1))
        let srcMaxY = Double(max(srcH - 1, 1))
        let invTargetW = 1.0 / Double(max(targetWidth, 1))
        let invTargetH = 1.0 / Double(max(targetHeight, 1))

        preview.data.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBufferPointer { dst in
                guard let s = src.baseAddress, let d = dst.baseAddress else { return }
                for (ox, oy, dx0, dy0) in quadrants {
                    for y in 0..<halfH {
                        let ny = min(max(oy + Double(y) * invTargetH, 0.0), 1.0)
                        let fy = ny * srcMaxY
                        let y0 = Int(fy)
                        let y1 = min(y0 + 1, srcH - 1)
                        let wy = Float(fy - Double(y0))
                        let oneMinusWy = 1.0 - wy
                        let row0 = y0 * srcW
                        let row1 = y1 * srcW
                        let dstRow = (dy0 + y) * mW + dx0

                        for x in 0..<halfW {
                            let nx = min(max(ox + Double(x) * invTargetW, 0.0), 1.0)
                            let fx = nx * srcMaxX
                            let x0 = Int(fx)
                            let x1 = min(x0 + 1, srcW - 1)
                            let wx = Float(fx - Double(x0))
                            let oneMinusWx = 1.0 - wx

                            let i00 = (row0 + x0) * srcCh
                            let i10 = (row0 + x1) * srcCh
                            let i01 = (row1 + x0) * srcCh
                            let i11 = (row1 + x1) * srcCh
                            let o = (dstRow + x) * 3

                            for c in 0..<3 {
                                let top = s[i00 + c] * oneMinusWx + s[i10 + c] * wx
                                let bot = s[i01 + c] * oneMinusWx + s[i11 + c] * wx
                                d[o + c] = top * oneMinusWy + bot * wy
                            }
                        }
                    }
                }
            }
        }

        return ImageBuffer(width: mW, height: mH, channels: 3, data: out)
    }
}
