import Foundation

/// Output produced by a CPU or Metal simulation backend.
public struct SimulationResult: Sendable, Equatable {
    public let image: ImageBuffer
    /// Stage timings in seconds.
    public let timings: [String: Double]
    /// Total wall-clock simulation time in seconds.
    public let totalElapsedTime: Double
    public let backendName: String
    public let metadata: [String: String]
    public let autoExposureEV: Double?
    public let levelEndpoints: ScannerLevelEndpoints?

    public init(
        image: ImageBuffer,
        timings: [String: Double] = [:],
        totalElapsedTime: Double = 0.0,
        backendName: String,
        metadata: [String: String] = [:],
        autoExposureEV: Double? = nil,
        levelEndpoints: ScannerLevelEndpoints? = nil
    ) {
        self.image = image
        self.timings = timings
        self.totalElapsedTime = totalElapsedTime
        self.backendName = backendName
        self.metadata = metadata
        self.autoExposureEV = autoExposureEV
        self.levelEndpoints = levelEndpoints
    }
}

/// Unified abstraction implemented by the CPU `SimulationPipeline` and GPU `MetalSimulationBackend`.
public protocol SimulationBackend: Sendable {
    var name: String { get }

    func simulate(image: ImageBuffer, params: RuntimePhotoParams) async throws -> SimulationResult

    func simulate(
        image: ImageBuffer,
        params: RuntimePhotoParams,
        inject: String?,
        collect: String?
    ) async throws -> SimulationResult
}

public extension SimulationBackend {
    func simulate(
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
}
