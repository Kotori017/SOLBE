import Foundation

/// Errors thrown by `OpticalBokehKit` during lens loading, shader compilation, or rendering.
public enum BokehError: Error, LocalizedError, Sendable {
    case manifestNotFound(URL)
    case atlasNotFound(URL)
    case unsupportedLensPackVersion(Int)
    case invalidAtlasSize(expected: Int, actual: Int)
    case metalDeviceUnavailable
    case shaderLibraryCompilationFailed(String)
    case pipelineCreationFailed(String)
    case textureAllocationFailed(String)
    case invalidInputTexture(String)
    case depthEstimatorUnavailable(String)
    case edgeBandDimensions(width: Int, height: Int)
    case edgeBandMemory(required: Int, available: Int)

    public var errorDescription: String? {
        switch self {
        case .manifestNotFound(let url):
            return "manifest.json not found in lenspack at \(url.path)"
        case .atlasNotFound(let url):
            return "psf_atlas.bin not found in lenspack at \(url.path)"
        case .unsupportedLensPackVersion(let version):
            return "Unsupported .lenspack format version: \(version)"
        case .invalidAtlasSize(let expected, let actual):
            return "PSF atlas byte size mismatch: expected \(expected) bytes, got \(actual) bytes"
        case .metalDeviceUnavailable:
            return "No compatible Metal GPU device available"
        case .shaderLibraryCompilationFailed(let detail):
            return "Failed to load or compile OpticalBokehKit Metal shaders: \(detail)"
        case .pipelineCreationFailed(let detail):
            return "Failed to create Metal compute pipeline: \(detail)"
        case .textureAllocationFailed(let detail):
            return "Failed to allocate Metal working texture: \(detail)"
        case .invalidInputTexture(let detail):
            return "Invalid input/output Metal texture: \(detail)"
        case .depthEstimatorUnavailable(let detail):
            return "Depth Pro 2 Core ML estimator unavailable: \(detail)"
        case .edgeBandDimensions(let width, let height):
            return "ボケ書き出しの作業寸法が上限を超えています（\(width)×\(height)）。"
        case .edgeBandMemory(let required, let available):
            return "ボケ書き出しに必要なメモリが不足しています（必要 \(required / 1_048_576) MiB、空き \(available / 1_048_576) MiB）。"
        }
    }
}
