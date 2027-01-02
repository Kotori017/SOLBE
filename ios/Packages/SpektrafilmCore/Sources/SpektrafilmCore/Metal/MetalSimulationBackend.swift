import Accelerate
import Foundation
import Metal
import simd

/// GPU-direct simulation output keeping pixels inside `MTLTexture` with zero CPU readback.
public struct TextureSimulationResult: @unchecked Sendable {
    public let texture: MTLTexture
    public let timings: [String: Double]
    public let totalElapsedTime: Double
    public let backendName: String
    public let levelEndpoints: ScannerLevelEndpoints?

    public init(
        texture: MTLTexture,
        timings: [String: Double] = [:],
        totalElapsedTime: Double = 0.0,
        backendName: String,
        levelEndpoints: ScannerLevelEndpoints? = nil
    ) {
        self.texture = texture
        self.timings = timings
        self.totalElapsedTime = totalElapsedTime
        self.backendName = backendName
        self.levelEndpoints = levelEndpoints
    }
}

// MARK: - SimulationBackend Conformance

/// Metal GPU implementation of `SimulationBackend` with automatic fallback to CPU `SimulationPipeline`
/// when Metal is unavailable or when pipeline options (like taps, crop, upscale) require CPU execution.
/// Serializes GPU execution via `AsyncSerialGate` and supports cooperative Swift `Task` cancellation.
/// Stages of the Metal film simulation, in execution order.
public enum FilmSimulationStage: Sendable, Equatable {
    case preparingLUTs      // auto-exposure + spectral LUT baking
    case exposingFilm
    case diffusion(print: Bool, fraction: Double)
    case halation
    case developingFilm
    case grain(layer: Int, count: Int, fraction: Double)
    case grainBlend
    case exposingPrint      // enlarger exposure onto print paper
    case developingPrint    // print development
    case scanningFilm       // direct film scan
    case scanningPrint      // print scan (glare, sharpening, gamut)
    case finishingGPU       // GPU completion + readback
}

public final class MetalSimulationBackend: SimulationBackend, @unchecked Sendable {
    public static let shared = MetalSimulationBackend()
    /// For exports next to an editor in use (Mac): has its own engine and caches, and lets the previews of the
    /// other backends go first between its GPU steps. The pixels are the same.
    public static let background = MetalSimulationBackend(givesWay: true)
    private static let previews = PreviewPriority()

    public let name: String = "Metal GPU"
    private let engine: MetalEngine?
    private let grainSeedSalt: UInt32
    private let serialGate = AsyncSerialGate()
    private let givesWay: Bool

    public var isMetalAvailable: Bool { engine != nil }
    public var metalDevice: MTLDevice? { engine?.device }

    public init(engine: MetalEngine? = try? MetalEngine(), grainSeedSalt: UInt32 = 0, givesWay: Bool = false) {
        self.engine = engine
        self.givesWay = givesWay
        if givesWay {
            engine?.betweenPasses = {
                try Task.checkCancellation()
                Self.previews.giveWay()
            }
        }
        self.grainSeedSalt = grainSeedSalt
    }

    private func pause() throws {
        try Task.checkCancellation()
        guard givesWay else { return }
        Self.previews.giveWay()
        try Task.checkCancellation()
    }

    public func clearCaches() {
        engine?.clearCaches()
    }

    /// Releases transient GPU memory (LUT caches; per-render texture pool and staging buffers are
    /// freed when each render returns). Safe to call at any time from any thread.
    public func releaseTransientResources() {
        engine?.releaseTransientResources()
    }

    public func cropTexture(_ source: MTLTexture, to aspectRatio: FilmAspectRatio?) throws -> MTLTexture {
        guard let aspectRatio else { return source }
        let rect = aspectRatio.cropRect(width: source.width, height: source.height)
        guard rect.width != source.width || rect.height != source.height else { return source }
        guard let engine else { throw MetalEngineError.metalUnavailable }

        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: source.pixelFormat, width: rect.width, height: rect.height, mipmapped: false
        )
        descriptor.storageMode = .private
        descriptor.usage = .shaderRead
        guard let result = source.device.makeTexture(descriptor: descriptor) else {
            throw MetalEngineError.textureAllocationFailed(rect.width, rect.height)
        }
        let batch = CommandBatch(commandQueue: engine.commandQueue)
        try batch.encodeBlit { blit in
            blit.copy(
                from: source, sourceSlice: 0, sourceLevel: 0,
                sourceOrigin: MTLOrigin(x: rect.x, y: rect.y, z: 0),
                sourceSize: MTLSize(width: rect.width, height: rect.height, depth: 1),
                to: result, destinationSlice: 0, destinationLevel: 0,
                destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0)
            )
        }
        try batch.flush()
        return result
    }

    public func simulate(image: ImageBuffer, params: RuntimePhotoParams) async throws -> SimulationResult {
        try await simulate(image: image, params: params, stageHandler: nil)
    }

    /// Same as `simulate(image:params:)`, reporting each film stage as it starts (GPU path only).
    /// Export callbacks follow completion of the preceding GPU work.
    /// With `filmInputID`, a name for exactly these input pixels, the developed film is kept and reused while only
    /// print or scanner settings change.
    public func simulate(
        image: ImageBuffer,
        params: RuntimePhotoParams,
        filmInputID: String? = nil,
        stageHandler: (@Sendable (FilmSimulationStage) -> Void)?
    ) async throws -> SimulationResult {
        try Task.checkCancellation()

        if let engine, !requiresCPUFallback(params: params) {
            if !givesWay { Self.previews.begin() }
            defer { if !givesWay { Self.previews.end() } }
            try await serialGate.acquire()
            do {
                try Task.checkCancellation()
                let result = try engine.simulate(
                    image: image,
                    params: params,
                    grainSeedSalt: grainSeedSalt,
                    filmInputID: filmInputID,
                    checkCancellation: pause,
                    stageHandler: stageHandler
                )
                await serialGate.release()
                return result
            } catch {
                await serialGate.release()
                throw error
            }
        }

        try Task.checkCancellation()
        let cpu = SimulationPipeline(params: params)
        return try await cpu.simulate(image: image, params: params)
    }

    /// Zero-copy GPU-direct simulation keeping pixels on GPU for hardware export or Metal consumers.
    public func simulateTexture(
        inputTexture: MTLTexture,
        params: RuntimePhotoParams,
        stageHandler: (@Sendable (FilmSimulationStage) -> Void)? = nil
    ) async throws -> TextureSimulationResult {
        try Task.checkCancellation()
        guard let engine else {
            throw MetalEngineError.metalUnavailable
        }
        if !givesWay { Self.previews.begin() }
        defer { if !givesWay { Self.previews.end() } }
        try await serialGate.acquire()
        do {
            try Task.checkCancellation()
            let res = try engine.simulateTexture(
                inputTexture: inputTexture,
                params: params,
                grainSeedSalt: grainSeedSalt,
                checkCancellation: pause,
                stageHandler: stageHandler
            )
            await serialGate.release()
            return TextureSimulationResult(
                texture: res.texture,
                timings: res.timings,
                totalElapsedTime: res.totalElapsedTime,
                backendName: "Metal GPU",
                levelEndpoints: res.levelEndpoints
            )
        } catch {
            await serialGate.release()
            throw error
        }
    }

    public func simulate(
        image: ImageBuffer,
        params: RuntimePhotoParams,
        inject: String?,
        collect: String?
    ) async throws -> SimulationResult {
        var overridden = params
        if let inject { overridden.taps.inject = inject }
        if let collect { overridden.taps.collect = collect }
        return try await simulate(image: image, params: overridden)
    }

    private func requiresCPUFallback(params: RuntimePhotoParams) -> Bool {
        if params.taps.inject != nil || params.taps.collect != nil {
            return true
        }
        if params.io.crop || params.io.upscaleFactor != 1.0 {
            return true
        }
        return false
    }
}
