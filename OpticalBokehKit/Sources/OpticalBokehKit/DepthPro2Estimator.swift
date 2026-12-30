import Accelerate
import CoreGraphics
import CoreML
import CoreVideo
import Foundation
import Metal

/// Core ML wrapper for Apple Depth Pro 2 (`.mlmodelc` / `.mlpackage`), producing a
/// metric depth `MTLTexture` (`.r32Float`, values in meters) ready for `OpticalBokehRenderer`.
///
/// Designed for arbitrary camera bodies, resolutions, and aspect ratios (4:3 smartphones,
/// 3:2 mirrorless/DSLR, 1:1 medium format, 16:9 crops, vertical/horizontal):
/// - Automatically picks the closest upright multi-function entry (`res_<W>x<H>`) inside the
///   weight-shared `.mlmodelc` for the requested resolution tier (`1024 / 1536 / 2048 / 2560`) so gravity
///   orientation is always preserved (no 90° rotation).
/// - Uses zero-distortion Aspect-Fit scaling with edge-replicate padding for non-exact ratios,
///   then crops the valid region back out so aspect ratio & focal length remain exact.
/// - Optionally falls back to Apple's `depthpro2-fov` Core ML model when EXIF focal length is missing.
public final class DepthPro2Estimator: @unchecked Sendable {
    public struct FunctionSlot: Sendable, Equatable {
        public let name: String
        public let width: Int
        public let height: Int
        public var aspectRatio: Float { Float(width) / Float(height) }
        /// Nominal resolution tier (`1024 / 1536 / 2048 / 2560`) of this slot: its long side (or 4:3
        /// pixel-equivalent long side for 1:1 square slots: 896→1024, 1344→1536, 1792→2048, 2240→2560)
        /// snapped to the nearest tier, ties going up.
        public var resolutionTier: Int {
            let long = max(width, height)
            let effectiveLong = (width == height)
                ? Int((Double(long) * 2.0 / sqrt(3.0)).rounded())
                : long
            return DepthPro2Estimator.resolutionTiers.min { a, b in
                let da = abs(a - effectiveLong), db = abs(b - effectiveLong)
                return da != db ? da < db : a > b
            } ?? long
        }
    }

    /// Resolution tiers a multi-resolution package may offer (`res_<W>x<H>` functions grouped by long side).
    public static let resolutionTiers = [1024, 1536, 2048, 2560]

    /// Tiers present in this model, in ascending order.
    public var availableResolutionTiers: [Int] {
        Array(Set(availableFunctions.map(\.resolutionTier))).sorted()
    }

    public struct Configuration: Sendable {
        public var computeUnits: MLComputeUnits
        /// Optional explicit function slots available in the multi-function `.mlpackage`.
        /// If `nil`, automatically discovers slots via `MLModelAsset.functionNames`.
        public var availableFunctions: [FunctionSlot]?
        /// Optional URL to `depthpro2-fov_*.mlpackage` for automatic focal-length estimation on EXIF-less photos.
        public var fovModelURL: URL?
        /// Maximum number of `functionName` `MLModel` instances kept warm in RAM simultaneously.
        /// Keep `1` for heavy models (`H+`, 1.7 GB); `2` is ideal for lightweight preview models (`S`, ~52 MB)
        /// so portrait ↔ landscape switching never pays a cold Core ML reload.
        public var maxCachedSlots: Int

        /// Defaults to `.cpuAndGPU` (matching Apple's Depth Pro 2 demo).
        /// On M1 MacBook (`res_768x1024`), `.cpuAndGPU` ran ~2.1s cold / ~1.10s steady vs `.all` ~72s cold / ~1.53s steady.
        /// On newer Apple Silicon / iPhone 17 Pro (A19 Pro), benchmark `.all`, `.cpuAndGPU`, and `.cpuAndNeuralEngine` on-device.
        public init(
            computeUnits: MLComputeUnits = .cpuAndGPU,
            availableFunctions: [FunctionSlot]? = nil,
            fovModelURL: URL? = nil,
            maxCachedSlots: Int = 1
        ) {
            self.computeUnits = computeUnits
            self.availableFunctions = availableFunctions
            self.fovModelURL = fovModelURL
            self.maxCachedSlots = max(1, maxCachedSlots)
        }
    }

    public let device: MTLDevice
    public let compiledModelURL: URL
    public let computeUnits: MLComputeUnits
    public let availableFunctions: [FunctionSlot]
    private let maxCachedSlots: Int

    /// Serializes Core ML inference so concurrent callers never hold two 1.7 GB `MLModel` instances in RAM.
    private let inferenceLock = NSLock()
    private var loadedModels: [(name: String, actualName: String, model: MLModel)] = []
    private var fovModel: MLModel?

    /// Private designated initializer used by both sync `init` and deadlock-free `async load(...)`.
    private init(
        compiledModelURL: URL,
        device: MTLDevice,
        computeUnits: MLComputeUnits,
        availableFunctions: [FunctionSlot],
        fovModel: MLModel?,
        maxCachedSlots: Int
    ) {
        self.compiledModelURL = compiledModelURL
        self.device = device
        self.computeUnits = computeUnits
        self.availableFunctions = availableFunctions
        self.fovModel = fovModel
        self.maxCachedSlots = max(1, maxCachedSlots)
    }

    /// Recommended async factory safe to call from any Swift Concurrency task without semaphore blocking.
    public static func load(
        modelURL: URL,
        device: MTLDevice,
        configuration: Configuration = Configuration()
    ) async throws -> DepthPro2Estimator {
        let compiledURL: URL
        if modelURL.pathExtension == "mlmodelc" {
            compiledURL = modelURL
        } else {
            compiledURL = try await MLModel.compileModel(at: modelURL)
        }

        let functions: [FunctionSlot]
        if let explicit = configuration.availableFunctions, !explicit.isEmpty {
            functions = explicit
        } else {
            functions = await Self.discoverFunctionsAsync(at: compiledURL)
        }

        var loadedFOV: MLModel?
        if let fovURL = configuration.fovModelURL {
            let compiledFOV = (fovURL.pathExtension == "mlmodelc")
                ? fovURL
                : try await MLModel.compileModel(at: fovURL)
            let fovCfg = MLModelConfiguration()
            fovCfg.computeUnits = configuration.computeUnits
            loadedFOV = try MLModel(contentsOf: compiledFOV, configuration: fovCfg)
        }

        return DepthPro2Estimator(
            compiledModelURL: compiledURL,
            device: device,
            computeUnits: configuration.computeUnits,
            availableFunctions: functions,
            fovModel: loadedFOV,
            maxCachedSlots: configuration.maxCachedSlots
        )
    }

    /// Synchronous initializer for non-Swift-Concurrency contexts.
    /// Note: When calling from inside an `async` Swift Concurrency task, prefer `DepthPro2Estimator.load(...) async`.
    public init(modelURL: URL, device: MTLDevice, configuration: Configuration = Configuration()) throws {
        self.device = device
        self.computeUnits = configuration.computeUnits
        self.maxCachedSlots = max(1, configuration.maxCachedSlots)

        if modelURL.pathExtension == "mlmodelc" {
            self.compiledModelURL = modelURL
        } else {
            self.compiledModelURL = try MLModel.compileModel(at: modelURL)
        }

        if let explicit = configuration.availableFunctions, !explicit.isEmpty {
            self.availableFunctions = explicit
        } else {
            self.availableFunctions = Self.discoverFunctionsSync(at: self.compiledModelURL)
        }

        if let fovURL = configuration.fovModelURL {
            let compiledFOV = (fovURL.pathExtension == "mlmodelc")
                ? fovURL
                : try MLModel.compileModel(at: fovURL)
            let fovCfg = MLModelConfiguration()
            fovCfg.computeUnits = configuration.computeUnits
            self.fovModel = try MLModel(contentsOf: compiledFOV, configuration: fovCfg)
        }
    }

    private static func parseFunctionSlots(from names: [String]) -> [FunctionSlot] {
        var slots = [FunctionSlot]()
        for name in names where name.hasPrefix("res_") {
            let dims = name.dropFirst(4).split(separator: "x")
            if dims.count == 2, let w = Int(dims[0]), let h = Int(dims[1]), w > 0, h > 0 {
                slots.append(FunctionSlot(name: name, width: w, height: h))
            }
        }
        return slots
    }

    /// Non-blocking async multi-function discovery via iOS 18 / macOS 15 `MLModelAsset.functionNames`.
    private static func discoverFunctionsAsync(at compiledURL: URL) async -> [FunctionSlot] {
        if let asset = try? MLModelAsset(url: compiledURL),
           let names = try? await asset.functionNames {
            let slots = parseFunctionSlots(from: names)
            if !slots.isEmpty {
                return slots
            }
        }
        return fallbackSingleFunctionSlot(at: compiledURL)
    }

    /// Synchronous fallback discovery (avoids blocking cooperative threads by inspecting model metadata first).
    private static func discoverFunctionsSync(at compiledURL: URL) -> [FunctionSlot] {
        // Fast non-blocking check: scan compiled MIL / metadata for `res_<W>x<H>` function names before falling back
        let milURL = compiledURL.appendingPathComponent("model.mil")
        if let milText = try? String(contentsOf: milURL, encoding: .utf8),
           let regex = try? NSRegularExpression(pattern: #"\bfunc\s+(res_\d+x\d+)\b"#) {
            let matches = regex.matches(in: milText, range: NSRange(milText.startIndex..., in: milText))
            var seen = Set<String>()
            var names = [String]()
            for m in matches {
                if let r = Range(m.range(at: 1), in: milText) {
                    let n = String(milText[r])
                    if seen.insert(n).inserted { names.append(n) }
                }
            }
            let slots = parseFunctionSlots(from: names)
            if !slots.isEmpty {
                return slots
            }
        }

        // Secondary fallback via MLModelAsset on a detached GCD thread
        final class Box: @unchecked Sendable { var names: [String] = [] }
        let box = Box()
        let sem = DispatchSemaphore(value: 0)
        Task.detached(priority: .userInitiated) {
            if let asset = try? MLModelAsset(url: compiledURL),
               let names = try? await asset.functionNames {
                box.names = names
            }
            sem.signal()
        }
        sem.wait()

        let slots = parseFunctionSlots(from: box.names)
        if !slots.isEmpty {
            return slots
        }
        return fallbackSingleFunctionSlot(at: compiledURL)
    }

    /// Resolution tiers of a model (`.mlmodelc` or `.mlpackage`), read from `res_<W>x<H>` names without loading weights.
    /// Single-function or unreadable models report `[1024]`.
    public static func resolutionTiers(ofModelAt url: URL) -> [Int] {
        let milURL = url.appendingPathComponent("model.mil")
        if let data = try? Data(contentsOf: milURL, options: .mappedIfSafe) {
            let text = String(decoding: data, as: UTF8.self)
            if let regex = try? NSRegularExpression(pattern: #"\bfunc\s+(res_\d+x\d+)\b"#) {
                var names = [String]()
                for m in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                    if let r = Range(m.range(at: 1), in: text) { names.append(String(text[r])) }
                }
                let tiers = Set(parseFunctionSlots(from: names).map(\.resolutionTier))
                if !tiers.isEmpty { return tiers.sorted() }
            }
        }
        // Fallback for `.mlpackage`: scan UTF-8 function names inside `Data/com.apple.CoreML/model.mlmodel` (protobuf, no weights).
        let pkgModelURL = url.appendingPathComponent("Data/com.apple.CoreML/model.mlmodel")
        if let data = try? Data(contentsOf: pkgModelURL, options: .mappedIfSafe) {
            let text = String(decoding: data, as: UTF8.self)
            if let regex = try? NSRegularExpression(pattern: #"\b(res_\d+x\d+)\b"#) {
                var names = Set<String>()
                for m in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                    if let r = Range(m.range(at: 1), in: text) { names.insert(String(text[r])) }
                }
                let tiers = Set(parseFunctionSlots(from: Array(names)).map(\.resolutionTier))
                if !tiers.isEmpty { return tiers.sorted() }
            }
        }
        return [1024]
    }

    private static func fallbackSingleFunctionSlot(at compiledURL: URL) -> [FunctionSlot] {
        let probeCfg = MLModelConfiguration()
        probeCfg.computeUnits = .cpuOnly
        if let probe = try? MLModel(contentsOf: compiledURL, configuration: probeCfg) {
            let desc = probe.modelDescription.inputDescriptionsByName["frame"]
                ?? probe.modelDescription.inputDescriptionsByName.values.first
            if let shape = desc?.multiArrayConstraint?.shape, shape.count >= 4 {
                let h = shape[shape.count - 2].intValue
                let w = shape[shape.count - 1].intValue
                if w > 0, h > 0 {
                    return [FunctionSlot(name: "", width: w, height: h)]
                }
            }
            if let imgConstraint = desc?.imageConstraint,
               imgConstraint.pixelsWide > 0, imgConstraint.pixelsHigh > 0 {
                return [FunctionSlot(name: "", width: imgConstraint.pixelsWide, height: imgConstraint.pixelsHigh)]
            }
        }
        return [FunctionSlot(name: "", width: 512, height: 512)]
    }

    /// Picks the available upright function slot whose aspect ratio best matches `(imageWidth, imageHeight)`,
    /// among the slots of the nearest available tier (the smallest tier when nil).
    public func bestFunctionSlot(forWidth imageWidth: Int, height imageHeight: Int, resolutionTier: Int? = nil) -> FunctionSlot {
        let targetAR = Float(max(imageWidth, 1)) / Float(max(imageHeight, 1))
        let tiers = availableResolutionTiers
        let tier: Int? = {
            guard let first = tiers.first else { return nil }
            guard let wanted = resolutionTier else { return first }
            return tiers.min { abs($0 - wanted) < abs($1 - wanted) }
        }()
        let candidates = availableFunctions.filter { tier == nil || $0.resolutionTier == tier }
        let pool = candidates.isEmpty ? availableFunctions : candidates
        return pool.min { a, b in
            abs(log(a.aspectRatio / targetAR)) < abs(log(b.aspectRatio / targetAR))
        } ?? availableFunctions[0]
    }

    /// Warm the exact function used by inference, without allocating inputs or predicting.
    public func preload(forWidth width: Int, height: Int, resolutionTier: Int? = nil) throws {
        inferenceLock.lock()
        defer { inferenceLock.unlock() }
        try Task.checkCancellation()
        let slot = bestFunctionSlot(forWidth: width, height: height, resolutionTier: resolutionTier)
        _ = try loadModel(for: slot, timing: nil)
    }

    // Both callers hold inferenceLock through eviction and load.
    private func loadModel(for slot: FunctionSlot, timing: DepthExportTiming?) throws -> MLModel {
        if let idx = loadedModels.firstIndex(where: { $0.name == slot.name }) {
            let hit = loadedModels.remove(at: idx)
            loadedModels.append(hit)
            timing?.identify(slot: hit.actualName)
            timing?.markCached(.load)
            return hit.model
        }
        // Evict oldest BEFORE loading so peak RAM never exceeds `maxCachedSlots` models.
        while loadedModels.count >= maxCachedSlots {
            loadedModels.removeFirst()
        }

        let cfg = MLModelConfiguration()
        cfg.computeUnits = computeUnits
        if !slot.name.isEmpty {
            cfg.functionName = slot.name
        }
        let model = try DepthExportTiming.measure(timing, .load) {
            let model: MLModel
            do {
                model = try MLModel(contentsOf: compiledModelURL, configuration: cfg)
            } catch {
                let msg = error.localizedDescription
                if !slot.name.isEmpty && (msg.contains("functionName") || msg.contains("ML Program")) {
                    cfg.functionName = nil
                    timing?.identify(slot: "main")
                    model = try MLModel(contentsOf: compiledModelURL, configuration: cfg)
                } else {
                    throw error
                }
            }
            return model
        }

        try Task.checkCancellation()
        loadedModels.append((name: slot.name, actualName: cfg.functionName ?? "main", model: model))
        return model
    }

    /// Computes focal length in pixels for a given 35mm-equivalent focal length and image dimensions.
    public static func focalLengthPixels(
        focalLength35mmEquiv: Float,
        imageWidth: Int,
        imageHeight: Int
    ) -> Float {
        let diagPx = hypot(Float(imageWidth), Float(imageHeight))
        return (focalLength35mmEquiv / 43.266615) * diagPx
    }

    private static let u8ToFloat16LUT: [Float16] = (0..<256).map { Float16(Float($0) / 255.0) }

    /// Packs tightly-packed RGBA8 pixels into a `[1, 3, H, W]` `.float16` NCHW `MLMultiArray` using a 256-entry LUT.
    private static func packRGBANCHWFloat16(
        rgba: [UInt8],
        width: Int,
        height: Int,
        into array: MLMultiArray
    ) {
        let plane = width * height
        let dst = array.dataPointer.assumingMemoryBound(to: Float16.self)
        let dstG = dst + plane
        let dstB = dst + 2 * plane
        rgba.withUnsafeBufferPointer { srcBuf in
            u8ToFloat16LUT.withUnsafeBufferPointer { lutBuf in
                guard let s = srcBuf.baseAddress, let lut = lutBuf.baseAddress else { return }
                for i in 0..<plane {
                    let base = i &* 4
                    dst[i] = lut[Int(s[base])]
                    dstG[i] = lut[Int(s[base &+ 1])]
                    dstB[i] = lut[Int(s[base &+ 2])]
                }
            }
        }
    }

    /// Estimates 35mm-equivalent focal length using the optional `depthpro2-fov` Core ML model
    /// when EXIF metadata is unavailable (e.g. vintage manual lenses or stripped files).
    public func estimateFocalLength35mmEquiv(from image: CGImage) throws -> Float {
        guard let fov = fovModel else {
            throw BokehError.depthEstimatorUnavailable("No FOV Core ML model configured for EXIF-less focal estimation")
        }
        let w = 896
        let h = 512
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        _ = try renderAspectFitReplicateRGBA8(image: image, targetWidth: w, targetHeight: h, rgba: &rgba)
        let arr = try MLMultiArray(shape: [1, 3, NSNumber(value: h), NSNumber(value: w)], dataType: .float16)
        Self.packRGBANCHWFloat16(rgba: rgba, width: w, height: h, into: arr)
        let inName = fov.modelDescription.inputDescriptionsByName.keys.first ?? "frame"
        let out = try fov.prediction(from: MLDictionaryFeatureProvider(dictionary: [
            inName: MLFeatureValue(multiArray: arr),
        ]))
        guard let firstVal = out.featureNames.compactMap({ out.featureValue(for: $0)?.multiArrayValue }).first else {
            throw BokehError.depthEstimatorUnavailable("FOV model returned empty output")
        }
        let rawVal = firstVal[0].floatValue
        if rawVal > 5.0 && rawVal < 150.0 {
            let fEq = 18.0 / tan((rawVal * .pi / 180.0) * 0.5)
            return min(max(fEq, 12.0), 300.0)
        }
        return 28.0
    }

    private struct AspectFitBounds {
        let validX: Int
        let validY: Int
        let validW: Int
        let validH: Int
    }

    /// Renders `image` directly into `rgba` `(targetWidth, targetHeight)` preserving exact aspect ratio (Aspect-Fit)
    /// and filling any letterbox/pillarbox margin via edge-pixel replication.
    private func renderAspectFitReplicateRGBA8(
        image: CGImage,
        targetWidth: Int,
        targetHeight: Int,
        rgba: inout [UInt8]
    ) throws -> AspectFitBounds {
        let srcW = max(image.width, 1)
        let srcH = max(image.height, 1)
        let scale = min(Double(targetWidth) / Double(srcW), Double(targetHeight) / Double(srcH))
        let validW = max(1, min(targetWidth, Int(round(Double(srcW) * scale))))
        let validH = max(1, min(targetHeight, Int(round(Double(srcH) * scale))))
        let validX = (targetWidth - validW) / 2
        let validY = (targetHeight - validH) / 2

        let neededCount = targetWidth * targetHeight * 4
        if rgba.count != neededCount {
            rgba = [UInt8](repeating: 0, count: neededCount)
        }

        let cs = CGColorSpaceCreateDeviceRGB()
        let drawSuccess: Bool = rgba.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress,
                  let ctx = CGContext(
                      data: base,
                      width: targetWidth,
                      height: targetHeight,
                      bitsPerComponent: 8,
                      bytesPerRow: targetWidth * 4,
                      space: cs,
                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
                  ) else {
                return false
            }
            ctx.interpolationQuality = .high
            // Memory row `validY` corresponds to Quartz Y `targetHeight - validY - validH`.
            let drawRect = CGRect(
                x: validX,
                y: targetHeight - validY - validH,
                width: validW,
                height: validH
            )
            if validW != targetWidth || validH != targetHeight {
                ctx.clip(to: drawRect)
            }
            ctx.draw(image, in: drawRect)
            return true
        }
        guard drawSuccess else {
            throw BokehError.depthEstimatorUnavailable("Failed to create CGContext for Aspect-Fit resize")
        }

        if validW != targetWidth || validH != targetHeight {
            let rowBytes = targetWidth * 4
            rgba.withUnsafeMutableBytes { raw in
                guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
                let endX = validX + validW
                let endY = validY + validH
                // Step 1: Left/right margin replication for all rendered rows
                if validX > 0 || endX < targetWidth {
                    let base32 = raw.baseAddress!.assumingMemoryBound(to: UInt32.self)
                    for y in validY..<endY {
                        let rowPtr = base32 + y * targetWidth
                        if validX > 0 {
                            let leftPx = rowPtr[validX]
                            for x in 0..<validX {
                                rowPtr[x] = leftPx
                            }
                        }
                        if endX < targetWidth {
                            let rightPx = rowPtr[endX - 1]
                            for x in endX..<targetWidth {
                                rowPtr[x] = rightPx
                            }
                        }
                    }
                }
                // Step 2: Top margin row replication
                if validY > 0 {
                    let srcTop = base + validY * rowBytes
                    for y in 0..<validY {
                        memcpy(base + y * rowBytes, srcTop, rowBytes)
                    }
                }
                // Step 3: Bottom margin row replication
                if endY < targetHeight {
                    let srcBot = base + (endY - 1) * rowBytes
                    for y in endY..<targetHeight {
                        memcpy(base + y * rowBytes, srcBot, rowBytes)
                    }
                }
            }
        }

        return AspectFitBounds(validX: validX, validY: validY, validW: validW, validH: validH)
    }

    /// Runs a single Core ML pass on `image` using `slot` and returns **metric inverse depth** (`1 / depth_m`,
    /// in diopters `1/m`) cropped to the exact valid Aspect-Fit region `(cropW, cropH)`.
    private func runSinglePassInverseDepth(
        image: CGImage,
        slot: FunctionSlot,
        model: MLModel,
        focalLength35mmEquiv: Float,
        reusableRGBA: inout [UInt8],
        reusableInputArray: inout MLMultiArray?,
        timing: DepthExportTiming?
    ) throws -> (invDepth: [Float], width: Int, height: Int) {
        let w = slot.width
        let h = slot.height
        let (fit, provider) = try DepthExportTiming.measure(timing, .pack) {
            let fit = try renderAspectFitReplicateRGBA8(
                image: image,
                targetWidth: w,
                targetHeight: h,
                rgba: &reusableRGBA
            )

            let inputArray: MLMultiArray
            if let existing = reusableInputArray,
               existing.shape.count == 4,
               existing.shape[2].intValue == h,
               existing.shape[3].intValue == w {
                inputArray = existing
            } else {
                let created = try MLMultiArray(
                    shape: [1, 3, NSNumber(value: h), NSNumber(value: w)],
                    dataType: .float16
                )
                reusableInputArray = created
                inputArray = created
            }
            Self.packRGBANCHWFloat16(rgba: reusableRGBA, width: w, height: h, into: inputArray)

            let inputName = model.modelDescription.inputDescriptionsByName["frame"] != nil
                ? "frame"
                : (model.modelDescription.inputDescriptionsByName.keys.first ?? "frame")

            let provider = try MLDictionaryFeatureProvider(dictionary: [
                inputName: MLFeatureValue(multiArray: inputArray),
            ])
            return (fit, provider)
        }

        let prediction = try DepthExportTiming.measure(timing, .prediction) {
            let prediction: MLFeatureProvider
            if !model.modelDescription.stateDescriptionsByName.isEmpty {
                let state = model.makeState()
                prediction = try model.prediction(from: provider, using: state)
            } else {
                prediction = try model.prediction(from: provider)
            }
            return prediction
        }

        return try DepthExportTiming.measure(timing, .postprocess) {
            guard let outArray = prediction.featureValue(for: "inverse_depth")?.multiArrayValue
                ?? prediction.featureValue(for: "depth")?.multiArrayValue
                ?? prediction.featureNames.compactMap({ prediction.featureValue(for: $0)?.multiArrayValue }).first else {
                throw BokehError.depthEstimatorUnavailable("Model returned no depth multiArray output")
            }

            let isInverseDepth = prediction.featureValue(for: "inverse_depth") != nil
            let outW = outArray.shape[outArray.shape.count - 1].intValue
            let rowStride = (outArray.strides.count >= 2)
                ? max(outArray.strides[outArray.strides.count - 2].intValue, outW)
                : outW

            let fPx = Self.focalLengthPixels(
                focalLength35mmEquiv: focalLength35mmEquiv,
                imageWidth: fit.validW,
                imageHeight: fit.validH
            )
            // depth_m = fPx / (outW * canonical_inv_d)  =>  inv_depth_diopters = 1/depth_m = (outW / fPx) * canonical_inv_d
            let invScale = Float(outW) / max(fPx, 1.0)
            let cropW = fit.validW
            let cropH = fit.validH
            let count = cropW * cropH
            var invDepth = [Float](unsafeUninitializedCapacity: count) { _, initializedCount in
                initializedCount = count
            }

            switch outArray.dataType {
            case .float16:
                let ptr = outArray.dataPointer.assumingMemoryBound(to: Float16.self)
                let srcStart = ptr + fit.validY * rowStride + fit.validX
                invDepth.withUnsafeMutableBufferPointer { dstBuf in
                    guard let dstBase = dstBuf.baseAddress else { return }
                    var srcImg = vImage_Buffer(
                        data: UnsafeMutableRawPointer(mutating: srcStart),
                        height: vImagePixelCount(cropH),
                        width: vImagePixelCount(cropW),
                        rowBytes: rowStride * MemoryLayout<Float16>.stride
                    )
                    var dstImg = vImage_Buffer(
                        data: dstBase,
                        height: vImagePixelCount(cropH),
                        width: vImagePixelCount(cropW),
                        rowBytes: cropW * MemoryLayout<Float>.stride
                    )
                    vImageConvert_Planar16FtoPlanarF(&srcImg, &dstImg, 0)
                    if isInverseDepth {
                        var s = invScale
                        vDSP_vsmul(dstBase, 1, &s, dstBase, 1, vImagePixelCount(count))
                    } else {
                        var minDepth: Float = 0.05
                        var one: Float = 1.0
                        vDSP_vthr(dstBase, 1, &minDepth, dstBase, 1, vImagePixelCount(count))
                        vDSP_svdiv(&one, dstBase, 1, dstBase, 1, vImagePixelCount(count))
                    }
                    var lo: Float = 0.01
                    var hi: Float = 20.0
                    vDSP_vclip(dstBase, 1, &lo, &hi, dstBase, 1, vImagePixelCount(count))
                }
            case .float32:
                let ptr = outArray.dataPointer.assumingMemoryBound(to: Float.self)
                invDepth.withUnsafeMutableBufferPointer { dstBuf in
                    guard let dstBase = dstBuf.baseAddress else { return }
                    let rowBytes = cropW * MemoryLayout<Float>.stride
                    for cy in 0..<cropH {
                        let sy = fit.validY + cy
                        memcpy(dstBase + cy * cropW, ptr + sy * rowStride + fit.validX, rowBytes)
                    }
                    if isInverseDepth {
                        var s = invScale
                        vDSP_vsmul(dstBase, 1, &s, dstBase, 1, vImagePixelCount(count))
                    } else {
                        var minDepth: Float = 0.05
                        var one: Float = 1.0
                        vDSP_vthr(dstBase, 1, &minDepth, dstBase, 1, vImagePixelCount(count))
                        vDSP_svdiv(&one, dstBase, 1, dstBase, 1, vImagePixelCount(count))
                    }
                    var lo: Float = 0.01
                    var hi: Float = 20.0
                    vDSP_vclip(dstBase, 1, &lo, &hi, dstBase, 1, vImagePixelCount(count))
                }
            default:
                throw BokehError.depthEstimatorUnavailable("Unsupported output MLMultiArray dataType: \(outArray.dataType.rawValue)")
            }
            return (invDepth, cropW, cropH)
        }

    }

    /// Estimates a single-pass metric depth `MTLTexture` (`.r32Float`, meters) for ANY camera
    /// resolution & aspect ratio.
    ///
    /// - Parameters:
    ///   - image: Upright sRGB preview `CGImage` of the photo (orientation already applied).
    ///   - focalLength35mmEquiv: EXIF 35mm-equivalent focal length (e.g. `24.0`, `35.0`, `50.0`).
    ///     If `nil`, uses the configured `fovModelURL` or falls back to `28.0` mm.
    ///   - resolutionTier: Long-side resolution tier (`1024`, `1536`, `2048`, `2560`) for multi-tier packages
    ///     such as H+. Pass nil for the smallest available tier.
    /// - Returns: `.r32Float` `MTLTexture` cropped to the exact aspect ratio of `image` (no distortion).
    public func estimateDepthMetersTexture(
        from image: CGImage,
        focalLength35mmEquiv: Float? = 24.0,
        resolutionTier: Int? = nil,
        timing: DepthExportTiming? = nil,
        progressHandler: (@Sendable (Int, Int) -> Void)? = nil
    ) throws -> MTLTexture {
        inferenceLock.lock()
        defer { inferenceLock.unlock() }
        let slot = bestFunctionSlot(forWidth: image.width, height: image.height, resolutionTier: resolutionTier)
        timing?.identify(slot: slot.name)
        let model = try loadModel(for: slot, timing: timing)

        let resolvedFocal35: Float
        if let f = focalLength35mmEquiv, f > 5.0 {
            resolvedFocal35 = f
        } else if fovModel != nil {
            resolvedFocal35 = try estimateFocalLength35mmEquiv(from: image)
        } else {
            resolvedFocal35 = 28.0
        }

        progressHandler?(0, 1)

        var reusableRGBA = [UInt8](repeating: 0, count: slot.width * slot.height * 4)
        var reusableInputArray: MLMultiArray? = nil

        let pass = try runSinglePassInverseDepth(
            image: image,
            slot: slot,
            model: model,
            focalLength35mmEquiv: resolvedFocal35,
            reusableRGBA: &reusableRGBA,
            reusableInputArray: &reusableInputArray,
            timing: timing
        )
        progressHandler?(1, 1)

        return try DepthExportTiming.measure(timing, .postprocess) {
            let outW = pass.width
            let outH = pass.height
            let count = outW * outH
            var meters = pass.invDepth
            meters.withUnsafeMutableBufferPointer { mBuf in
                guard let mp = mBuf.baseAddress else { return }
                var minInv: Float = 1e-4
                var one: Float = 1.0
                var loM: Float = 0.05
                var hiM: Float = 100.0
                vDSP_vthr(mp, 1, &minInv, mp, 1, vDSP_Length(count))
                vDSP_svdiv(&one, mp, 1, mp, 1, vDSP_Length(count))
                vDSP_vclip(mp, 1, &loM, &hiM, mp, 1, vDSP_Length(count))
            }

            let desc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .r32Float,
                width: outW,
                height: outH,
                mipmapped: false
            )
            desc.usage = [.shaderRead]
            desc.storageMode = .shared

            guard let tex = device.makeTexture(descriptor: desc) else {
                throw BokehError.textureAllocationFailed("DepthPro2 output texture (\(outW)x\(outH))")
            }
            tex.label = "DepthPro2.MetricDepthMeters(\(slot.name))"
            meters.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                tex.replace(
                    region: MTLRegionMake2D(0, 0, outW, outH),
                    mipmapLevel: 0,
                    withBytes: base,
                    bytesPerRow: outW * MemoryLayout<Float>.stride
                )
            }
            return tex
        }

    }
}
