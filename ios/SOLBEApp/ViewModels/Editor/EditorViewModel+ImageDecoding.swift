import Foundation
import Metal
import OpticalBokehKit
import SpektrafilmCore

extension EditorViewModel {
    /// Runs `operation` detached from the caller's actor while forwarding cancellation into it.
    nonisolated internal static func runDetached<T: Sendable>(
        priority: TaskPriority = .userInitiated,
        _ operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        let inner = Task.detached(priority: priority, operation: operation)
        return try await withTaskCancellationHandler {
            try await inner.value
        } onCancel: {
            inner.cancel()
        }
    }

    nonisolated internal static func downloadRAWResourcesIfNeeded(
        source: ActiveImageSource,
        requestedDecoderVersion: String? = nil,
        preferLatestDecoder: Bool = true,
        timeout: TimeInterval = 45.0
    ) async throws {
        switch source {
        case .fileURL(let url):
            try await ProRAWDecoder.downloadResourcesIfNeeded(
                url: url,
                requestedDecoderVersion: requestedDecoderVersion,
                preferLatestDecoder: preferLatestDecoder,
                timeout: timeout
            )
        case .data(let data, let utType):
            try await ProRAWDecoder.downloadResourcesIfNeeded(
                data: data,
                utType: utType,
                requestedDecoderVersion: requestedDecoderVersion,
                preferLatestDecoder: preferLatestDecoder,
                timeout: timeout
            )
        }
    }

    nonisolated internal static func extractDNGProfile(source: ActiveImageSource) -> DNGSDRProfile? {
        switch source {
        case .fileURL(let url): return DNGProfileExtractor.extract(url: url)
        case .data(let data, _): return DNGProfileExtractor.extract(data: data)
        }
    }

    nonisolated static func makeFilmMeter(source: ActiveImageSource, profile: DNGSDRProfile?) throws -> FilmMeter {
        let raw = defaultProRAWParams(forBypass: false, hasGainTable: profile?.hasUsableGainTable == true,
                                      supportsAppleBypass: false)
        let applier = DNGProfileApplier(profile: profile, bypassFilm: false, params: raw)
        let decoded = try decode(source: source, params: applier?.decodeParams(raw) ?? raw,
                                 maxLongEdge: 256, preferLatestDecoder: false, rawInDisplayP3: applier != nil,
                                 forMetering: true)
        let image = try applier?.apply(to: decoded.buffer) ?? decoded.buffer
        return FilmMeter(image: image, space: decoded.inputColorSpace,
                         aspect: FilmAspectRatio.closest(width: decoded.nativeWidth, height: decoded.nativeHeight))
    }

    nonisolated internal static func decode(
        source: ActiveImageSource,
        params: ProRAWDecodeParams,
        maxLongEdge: Int?,
        preferLatestDecoder: Bool = true,
        rawInDisplayP3: Bool = false,
        forMetering: Bool = false
    ) throws -> DecodedImageResult {
        switch source {
        case .fileURL(let url):
            return try ProRAWDecoder.decode(
                url: url,
                params: params,
                maxLongEdge: maxLongEdge,
                preferLatestDecoder: preferLatestDecoder,
                rawInDisplayP3: rawInDisplayP3,
                forMetering: forMetering
            )
        case .data(let data, let utType):
            return try ProRAWDecoder.decode(
                data: data,
                utType: utType,
                params: params,
                maxLongEdge: maxLongEdge,
                preferLatestDecoder: preferLatestDecoder,
                rawInDisplayP3: rawInDisplayP3,
                forMetering: forMetering
            )
        }
    }

    nonisolated internal static func decodeToTexture(
        source: ActiveImageSource,
        params: ProRAWDecodeParams,
        device: MTLDevice,
        maxLongEdge: Int?,
        preferLatestDecoder: Bool = true
    ) throws -> DecodedTextureResult {
        switch source {
        case .fileURL(let url):
            return try ProRAWDecoder.decodeToTexture(
                url: url,
                params: params,
                device: device,
                maxLongEdge: maxLongEdge,
                preferLatestDecoder: preferLatestDecoder
            )
        case .data(let data, let utType):
            return try ProRAWDecoder.decodeToTexture(
                data: data,
                utType: utType,
                params: params,
                device: device,
                maxLongEdge: maxLongEdge,
                preferLatestDecoder: preferLatestDecoder
            )
        }
    }

    /// Maps known core and app errors to localized, user-facing messages.
    nonisolated static func userMessage(for error: Error) -> String {
        switch error {
        case let error as EditorError:
            return error.errorDescription ?? error.localizedDescription
        case let error as InpaintingError:
            return String(localized: "LaMa could not fill the background: \(error.localizedDescription)")
        case let error as ProRAWDecoderError:
            switch error {
            case .unreadableSource:
                return String(localized: "This file could not be read as an image.")
            case .failedToCreateRAWFilter:
                return String(localized: "This RAW file could not be opened for decoding.")
            case .failedToDecodeImage, .emptyImageExtent:
                return String(localized: "The image could not be decoded. The file may be damaged or in an unsupported format.")
            case .missingColorSpace:
                return String(localized: "A required color space is unavailable on this device.")
            }
        case let error as ImageExporterError:
            switch error {
            case .photoLibraryPermissionDenied:
                return String(localized: "Photo Library access was denied. Allow SOLBE to add photos in Settings.")
            case .photoLibraryUnavailable:
                return String(localized: "The Photo Library is unavailable.")
            default:
                return String(localized: "The image could not be encoded for export.")
            }
        case let error as MetalEngineError:
            switch error {
            case .backgroundExecutionNotPermitted:
                return EditorError.exportInterruptedByBackground.errorDescription ?? error.localizedDescription
            case .textureAllocationFailed, .bufferAllocationFailed:
                return String(localized: "Not enough GPU memory to process this image.")
            case .metalUnavailable:
                return String(localized: "The Metal GPU is unavailable on this device.")
            default:
                return String(localized: "GPU processing failed. Please try again.")
            }
        default:
            return error.localizedDescription
        }
    }

    internal static func mapKind(_ kind: DecodedImageKind) -> SourceImageKind {
        switch kind {
        case .proRAW: return .appleProRAW
        case .bayerRAW: return .bayerRAW
        case .standard: return .standard
        }
    }
}
