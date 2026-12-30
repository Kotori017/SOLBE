import CoreGraphics
import CoreML
import Foundation
import Metal

/// Selectable Depth Pro 2 Core ML model variant for iOS/macOS apps.
public enum DepthPro2ModelVariant: String, Sendable, CaseIterable, Identifiable {
    /// Fast preview model.
    case small = "depthpro2-s_w1"

    /// W8A16 export package with five aspects at each of the 2048 and 2560 tiers.
    case hugeDual = "depthpro2-h_t2_w8"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .small: return "Depth Pro 2 S (Preview)"
        case .hugeDual: return "Depth Pro 2 H+ (2048 / 2560)"
        }
    }

    /// Resolves either precompiled `.mlmodelc` (preferred) or `.mlpackage` inside `directory`.
    public func resolveURL(in directory: URL) -> URL? {
        let compiled = directory.appendingPathComponent("\(rawValue).mlmodelc")
        if FileManager.default.fileExists(atPath: compiled.path) {
            return compiled
        }
        let package = directory.appendingPathComponent("\(rawValue).mlpackage")
        if FileManager.default.fileExists(atPath: package.path) {
            return package
        }
        return nil
    }
}

/// Keep the preview and export models independent. Only operations on the same
/// variant wait for one another, including while a retired model finishes loading.
public final class DepthPro2ModelManager: @unchecked Sendable {
    public let device: MTLDevice
    public let modelsDirectory: URL
    public let fovModelURL: URL?

    private let lock = NSLock()
    private let previewLock = NSLock()
    private let exportLock = NSLock()
    private var _computeUnits: MLComputeUnits
    private var activeVariant: DepthPro2ModelVariant?
    private var estimators: [DepthPro2ModelVariant: DepthPro2Estimator] = [:]
    private var generations: [DepthPro2ModelVariant: UInt64] = [:]

    public var computeUnits: MLComputeUnits {
        lock.lock()
        defer { lock.unlock() }
        return _computeUnits
    }

    public init(
        modelsDirectory: URL,
        device: MTLDevice,
        computeUnits: MLComputeUnits = .cpuAndGPU,
        fovModelURL: URL? = nil
    ) {
        self.modelsDirectory = modelsDirectory
        self.device = device
        self._computeUnits = computeUnits
        self.fovModelURL = fovModelURL
    }

    /// Switches `MLComputeUnits` at runtime (e.g. `.all` vs `.cpuAndGPU` vs `.cpuAndNeuralEngine`
    /// for on-device benchmarking on iPhone 17 Pro), releasing any currently loaded model first.
    public func setComputeUnits(_ newUnits: MLComputeUnits) {
        lock.lock()
        defer { lock.unlock() }
        guard _computeUnits != newUnits else { return }
        _computeUnits = newUnits
        for variant in DepthPro2ModelVariant.allCases { invalidateLocked(variant) }
    }

    /// Lists all `DepthPro2ModelVariant` packages actually installed on disk in `modelsDirectory`.
    public var availableVariants: [DepthPro2ModelVariant] {
        DepthPro2ModelVariant.allCases.filter { $0.resolveURL(in: modelsDirectory) != nil }
    }

    /// Most recently requested resident variant, or the remaining variant after eviction.
    public var currentVariant: DepthPro2ModelVariant? {
        lock.lock()
        defer { lock.unlock() }
        return activeVariant
    }

    private func invalidateLocked(_ variant: DepthPro2ModelVariant) {
        generations[variant, default: 0] &+= 1
        estimators[variant] = nil
        if activeVariant == variant { activeVariant = estimators.keys.first }
    }

    public func unload() {
        lock.withLock {
            for variant in DepthPro2ModelVariant.allCases { invalidateLocked(variant) }
        }
    }

    public func unload(variant: DepthPro2ModelVariant) {
        lock.withLock { invalidateLocked(variant) }
    }

    public func unloadHeavy() { unload(variant: .hugeDual) }

    public func estimator(for variant: DepthPro2ModelVariant, timing: DepthExportTiming? = nil) throws -> DepthPro2Estimator {
        try withEstimator(for: variant, timing: timing) { $0 }
    }

    // Never take a variant lock while holding the state lock. Invalidation only
    // detaches the estimator, so it never waits for Core ML to return.
    func withEstimator<T>(for variant: DepthPro2ModelVariant, timing: DepthExportTiming? = nil,
                          _ body: (DepthPro2Estimator) throws -> T) throws -> T {
        let generation = lock.withLock { generations[variant, default: 0] }
        let operation = variant == .small ? previewLock : exportLock
        operation.lock()
        defer { operation.unlock() }
        try Task.checkCancellation()
        let (units, cached) = try lock.withLock {
            guard generation == generations[variant, default: 0] else { throw CancellationError() }
            if estimators[variant] != nil { activeVariant = variant }
            return (_computeUnits, estimators[variant])
        }
        timing?.identify(model: variant.rawValue, computeUnits: units)
        if let cached {
            timing?.markCached(.catalog)
            return try body(cached)
        }
        guard let url = variant.resolveURL(in: modelsDirectory) else {
            throw BokehError.depthEstimatorUnavailable(
                "Model \(variant.rawValue) (.mlmodelc or .mlpackage) not found in \(modelsDirectory.path)"
            )
        }
        let estimator = try DepthExportTiming.measure(timing, .catalog) {
            try DepthPro2Estimator(modelURL: url, device: device, configuration: .init(
                computeUnits: units, fovModelURL: fovModelURL, maxCachedSlots: variant == .small ? 2 : 1
            ))
        }
        try lock.withLock {
            try Task.checkCancellation()
            guard generation == generations[variant, default: 0] else { throw CancellationError() }
            estimators[variant] = estimator
            activeVariant = variant
        }
        return try body(estimator)
    }

    public func preload(forWidth width: Int, height: Int, variant: DepthPro2ModelVariant = .hugeDual,
                        resolutionTier: Int? = nil) throws {
        try withEstimator(for: variant) {
            try $0.preload(forWidth: width, height: height, resolutionTier: resolutionTier)
        }
    }

    /// Convenience one-call single-pass metric depth estimation selecting model variant (`S` / `H+`)
    /// and optional H+ resolution tier (2048 or 2560).
    public func estimateDepthMetersTexture(
        from image: CGImage,
        focalLength35mmEquiv: Float? = 24.0,
        variant: DepthPro2ModelVariant = .hugeDual,
        resolutionTier: Int? = nil,
        timing: DepthExportTiming? = nil,
        progressHandler: (@Sendable (Int, Int) -> Void)? = nil
    ) throws -> MTLTexture {
        try withEstimator(for: variant, timing: timing) { estimator in
            try estimator.estimateDepthMetersTexture(
                from: image, focalLength35mmEquiv: focalLength35mmEquiv, resolutionTier: resolutionTier,
                timing: timing, progressHandler: progressHandler
            )
        }
    }

    /// Resolution tiers offered by an installed variant's package, read from its `res_<W>x<H>` function names
    /// without loading the model.
    public func availableResolutionTiers(for variant: DepthPro2ModelVariant) -> [Int] {
        guard let url = variant.resolveURL(in: modelsDirectory) else { return [] }
        return DepthPro2Estimator.resolutionTiers(ofModelAt: url)
    }
}
