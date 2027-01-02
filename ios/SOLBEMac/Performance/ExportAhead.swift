import Foundation
import SpektrafilmCore

/// Reads the RAW at full size as soon as the export sheet opens, so that exporting can start with the film.
/// The picture is also kept for further exports until the sheet closes.
struct ExportAhead: Sendable {
    let sourceID: Int
    let params: ProRAWDecodeParams
    let longEdge: Int?
    let prefersLatestDecoder: Bool
    let task: Task<DecodedTextureResult, Error>

    func decoded(
        sourceID: Int, params: ProRAWDecodeParams, longEdge: Int?, prefersLatestDecoder: Bool
    ) async -> DecodedTextureResult? {
        guard sourceID == self.sourceID, params == self.params, longEdge == self.longEdge,
              prefersLatestDecoder == self.prefersLatestDecoder else { return nil }
        return try? await task.value
    }
}

extension EditorViewModel {
    func prepareExport(memorySafetyEnabled: Bool) {
        cancelPreparedExport()
        // Eight bytes a pixel, kept next to everything the export itself needs.
        guard let source = activeSource, !isExporting, let device = MetalSimulationBackend.shared.metalDevice,
              nativeWidth > 0, nativeWidth * nativeHeight * 8 < Int(ProcessInfo.processInfo.physicalMemory / 16) else { return }
        let params = exportDecodeParams
        let usesRAW9 = exportsWithRAW9
        let longEdge = Self.exportDecodeLongEdge(width: nativeWidth, height: nativeHeight, lensActive: lensSettings.isActive,
                                                 memorySafetyEnabled: memorySafetyEnabled)
        let task = Task.detached(priority: .userInitiated) {
            if usesRAW9 {
                try await Self.downloadRAWResourcesIfNeeded(source: source, requestedDecoderVersion: params.decoderVersion,
                                                            preferLatestDecoder: true)
            }
            try Task.checkCancellation()
            return try autoreleasepool {
                try Self.decodeToTexture(source: source, params: params, device: device, maxLongEdge: longEdge,
                                         preferLatestDecoder: usesRAW9)
            }
        }
        exportAhead = ExportAhead(sourceID: committedSourceID, params: params, longEdge: longEdge,
                                  prefersLatestDecoder: usesRAW9, task: task)
    }

    func cancelPreparedExport() {
        exportAhead?.task.cancel()
        exportAhead = nil
    }
}

extension ExportAhead {
    /// For the same photo loaded elsewhere.
    func moved(to sourceID: Int) -> ExportAhead {
        ExportAhead(sourceID: sourceID, params: params, longEdge: longEdge, prefersLatestDecoder: prefersLatestDecoder, task: task)
    }
}

extension EditorViewModel {
    /// Hands the picture read ahead to an export, so that closing the sheet does not drop it.
    func takePreparedExport() -> ExportAhead? {
        defer { exportAhead = nil }
        return exportAhead
    }
}
