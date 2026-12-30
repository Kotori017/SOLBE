import CoreML
import CoreVideo
import Foundation

/// Refills the Layered clean background hidden behind foreground objects (the pixels a nearer object covers),
/// replacing the built-in Pull-Push + directional inpainting inside those holes.
///
/// `OpticalBokehRenderer` hands over a reduced (`workingLongEdge`) sRGB image with the holes zeroed and a
/// mask, and composites the returned image back into the holes at full resolution. The hidden background
/// is only ever seen blurred or through the translucent edge of a defocused foreground, so a reduced
/// working resolution is enough.
public protocol CleanBackgroundInpainting: AnyObject {
    /// Long edge (px) of the working image passed to `inpaint`.
    var workingLongEdge: Int { get }
    /// - Parameters:
    ///   - bgra: `width * height * 4` bytes, sRGB BGRA8; hole pixels are zero.
    ///   - mask: `width * height` bytes, 255 = hole to fill, 0 = keep.
    /// - Returns: `width * height * 4` bytes, sRGB BGRA8, with the holes filled.
    func inpaint(bgra: [UInt8], mask: [UInt8], width: Int, height: Int) throws -> [UInt8]
    /// Releases any cached heavyweight model weights after all inpainting passes in a frame complete.
    func releaseModel()
}

public extension CleanBackgroundInpainting {
    func releaseModel() {}
}

/// How one Layered encode fills the clean background hidden behind foreground objects.
/// Pass it to `OpticalBokehRenderer.encode(..., cleanBackgroundFill:)` so concurrent encodes on a shared
/// renderer (e.g. a preview and an export) never see each other's choice; `nil` there falls back to the
/// renderer's `cleanBackgroundDirectionalInpainting` / `cleanBackgroundInpainter`, read once per encode.
public struct CleanBackgroundFill {
    /// Structure-tensor directional inpainting after isotropic pull-push (`false` = pull-push only).
    public var directionalInpainting: Bool
    /// Optional external inpainter (e.g. `LaMaInpainter`) for the holes; needs `allowsCommandBufferSplitting`.
    public var inpainter: CleanBackgroundInpainting?

    /// Propagate a model failure to this encode's caller instead of returning the built-in fill.
    public var failOnInpaintingError: Bool

    public init(
        directionalInpainting: Bool = true,
        inpainter: CleanBackgroundInpainting? = nil,
        failOnInpaintingError: Bool = false
    ) {
        self.directionalInpainting = directionalInpainting
        self.inpainter = inpainter
        self.failOnInpaintingError = failOnInpaintingError
    }
}

public enum InpaintingError: Error, LocalizedError {
    case unsupportedModel(String)
    case pixelBuffer(String)
    case prediction(String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedModel(let d): return "Unsupported inpainting model: \(d)"
        case .pixelBuffer(let d): return "Inpainting pixel buffer: \(d)"
        case .prediction(let d): return "Inpainting prediction failed: \(d)"
        }
    }
}

/// LaMa (Suvorov et al. 2022, Apache-2.0) Core ML inpainter with fixed square image + mask inputs
/// (`image` RGB, `mask` grayscale, output `output` RGB; e.g. 800 x 800).
///
/// Optimised for on-device exports:
/// - Default `workingLongEdge` of 1440 px keeps 3:4 / 4:3 frames within at most 2x2 = 4 tiles (vs 9 at 2016 px).
/// - Tiles are placed over the padded bounding box of the actual hole mask with minimal even spacing, so
///   localised foreground objects run in 1 single tile.
/// - `init(lazyModelURL:...)` defers loading the ~207 MB model until holes are actually present and releases
///   it immediately after `inpaint` returns (before heavy Layered scatter begins).
public final class LaMaInpainter: CleanBackgroundInpainting, @unchecked Sendable {
    public let workingLongEdge: Int
    private let modelURL: URL
    private let computeUnitCandidates: [MLComputeUnits]
    private let releaseAfterInpaint: Bool
    private let modelLock = NSLock()
    private var model: MLModel?
    private var tile: Int

    public init(modelURL: URL, computeUnits: MLComputeUnits = .cpuAndGPU, workingLongEdge: Int = 1440) throws {
        self.modelURL = modelURL
        self.computeUnitCandidates = [computeUnits]
        self.releaseAfterInpaint = false
        let (loaded, tileSize) = try Self.loadModel(from: modelURL, candidates: [computeUnits])
        self.model = loaded
        self.tile = tileSize
        self.workingLongEdge = max(workingLongEdge, tileSize)
    }

    /// Defers Core ML model loading until `inpaint(...)` is called on a frame that actually contains holes,
    /// and optionally releases the model immediately after prediction so Layered scatter has full RAM headroom.
    public init(
        lazyModelURL: URL,
        computeUnits: [MLComputeUnits] = [.cpuAndGPU],
        workingLongEdge: Int = 1440,
        releaseAfterInpaint: Bool = true
    ) {
        self.modelURL = lazyModelURL
        self.computeUnitCandidates = computeUnits.isEmpty ? [.cpuAndGPU] : computeUnits
        self.releaseAfterInpaint = releaseAfterInpaint
        self.model = nil
        self.tile = 800
        self.workingLongEdge = max(workingLongEdge, 800)
    }

    public func releaseModel() {
        modelLock.withLock { model = nil }
    }

    private static func loadModel(from url: URL, candidates: [MLComputeUnits]) throws -> (MLModel, Int) {
        var lastError: Error?
        for units in candidates {
            do {
                let config = MLModelConfiguration()
                config.computeUnits = units
                let loaded = try MLModel(contentsOf: url, configuration: config)
                let inputs = loaded.modelDescription.inputDescriptionsByName
                guard let image = inputs["image"]?.imageConstraint,
                      let mask = inputs["mask"]?.imageConstraint,
                      loaded.modelDescription.outputDescriptionsByName["output"] != nil else {
                    throw InpaintingError.unsupportedModel("expected inputs image/mask and output 'output'")
                }
                guard image.pixelsWide == image.pixelsHigh, mask.pixelsWide == image.pixelsWide,
                      mask.pixelsHigh == image.pixelsHigh, image.pixelsWide >= 64 else {
                    throw InpaintingError.unsupportedModel(
                        "image \(image.pixelsWide)x\(image.pixelsHigh), mask \(mask.pixelsWide)x\(mask.pixelsHigh)"
                    )
                }
                return (loaded, image.pixelsWide)
            } catch {
                lastError = error
            }
        }
        throw lastError ?? InpaintingError.unsupportedModel("could not load model at \(url.lastPathComponent)")
    }

    /// Computes minimal evenly-spaced tile origins covering `[holeLo...holeHi]` (plus context padding)
    /// within `[0..<limit]`. Uses a single centred tile whenever the holes fit with context.
    internal static func tileStarts(holeLo: Int, holeHi: Int, limit: Int, tile: Int) -> [Int] {
        guard limit > tile else { return [0] }
        let holeSpan = holeHi - holeLo + 1
        let minOverlap = max(tile / 10, 64)
        let contextPad = tile / 6
        if holeSpan <= tile - 64 {
            let centered = (holeLo + holeHi + 1 - tile) / 2
            return [min(max(centered, 0), limit - tile)]
        }
        let padLo = max(0, holeLo - contextPad)
        let padHi = min(limit - 1, holeHi + contextPad)
        let span = padHi - padLo + 1
        if span <= tile {
            let centered = (padLo + padHi + 1 - tile) / 2
            return [min(max(centered, 0), limit - tile)]
        }
        let stepMax = max(tile - minOverlap, 1)
        let count = max(2, Int(ceil(Double(span - minOverlap) / Double(stepMax))))
        let first = min(padLo, limit - tile)
        let last = max(min(padHi + 1 - tile, limit - tile), first)
        if count <= 1 || first == last { return [first] }
        var out: [Int] = []
        out.reserveCapacity(count)
        for i in 0..<count {
            let pos = first + Int((Double(last - first) * Double(i) / Double(count - 1)).rounded())
            if out.last != pos { out.append(pos) }
        }
        return out
    }

    // Check the full window, including overlap that contributes to feathering.
    internal static func activeTileOrigins(xs: [Int], ys: [Int], tile: Int,
                                           mask: [UInt8], width: Int, height: Int) -> [(Int, Int)] {
        var activeTiles: [(Int, Int)] = []
        activeTiles.reserveCapacity(xs.count * ys.count)
        for y0 in ys {
            let yEnd = min(y0 + tile, height)
            for x0 in xs {
                let xEnd = min(x0 + tile, width)
                var hasHole = false
                for y in y0..<yEnd where !hasHole {
                    let row = y * width
                    for x in x0..<xEnd where mask[row + x] != 0 {
                        hasHole = true
                        break
                    }
                }
                if hasHole { activeTiles.append((x0, y0)) }
            }
        }
        return activeTiles
    }

    public func inpaint(bgra: [UInt8], mask: [UInt8], width: Int, height: Int) throws -> [UInt8] {
        precondition(bgra.count == width * height * 4 && mask.count == width * height)
        return try modelLock.withLock {
            try inpaintLocked(bgra: bgra, mask: mask, width: width, height: height)
        }
    }

    private func inpaintLocked(bgra: [UInt8], mask: [UInt8], width: Int, height: Int) throws -> [UInt8] {

        // Find the bounding box of all hole pixels; skip model load entirely if there are none.
        var minX = width, maxX = -1, minY = height, maxY = -1
        for y in 0..<height {
            let row = y * width
            for x in 0..<width where mask[row + x] != 0 {
                if x < minX { minX = x }
                if x > maxX { maxX = x }
                if y < minY { minY = y }
                if y > maxY { maxY = y }
            }
        }
        guard maxX >= minX, maxY >= minY else { return bgra }

        let activeModel: MLModel
        if let existing = model {
            activeModel = existing
        } else {
            let (loaded, tileSize) = try Self.loadModel(from: modelURL, candidates: computeUnitCandidates)
            self.model = loaded
            self.tile = tileSize
            activeModel = loaded
        }
        defer {
            if releaseAfterInpaint {
                self.model = nil
            }
        }

        let xs = Self.tileStarts(holeLo: minX, holeHi: maxX, limit: width, tile: tile)
        let ys = Self.tileStarts(holeLo: minY, holeHi: maxY, limit: height, tile: tile)

        let activeTiles = Self.activeTileOrigins(xs: xs, ys: ys, tile: tile,
                                                 mask: mask, width: width, height: height)
        guard !activeTiles.isEmpty else { return bgra }

        let imageBuffer = try makePixelBuffer(format: kCVPixelFormatType_32BGRA)
        let maskBuffer = try makePixelBuffer(format: kCVPixelFormatType_OneComponent8)

        // Fast path: single tile — write directly into `result` without allocating float accumulators.
        if activeTiles.count == 1 {
            let (x0, y0) = activeTiles[0]
            let out = try runTile(model: activeModel, imageBuffer: imageBuffer, maskBuffer: maskBuffer,
                                  bgra: bgra, mask: mask, width: width, height: height, x0: x0, y0: y0)
            var result = bgra
            try copySingleTile(out, x0: x0, y0: y0, width: width, height: height, mask: mask, into: &result)
            return result
        }

        // Multi-tile path: feathered blend across overlapping tiles.
        let feather = max(tile / 8, 8)
        let ramp: [Float] = (0..<tile).map { Float(min(min($0 + 1, tile - $0), feather)) }
        var acc = [Float](repeating: 0, count: width * height * 3)
        var wacc = [Float](repeating: 0, count: width * height)

        for (x0, y0) in activeTiles {
            try Task.checkCancellation()
            let out = try runTile(model: activeModel, imageBuffer: imageBuffer, maskBuffer: maskBuffer,
                                  bgra: bgra, mask: mask, width: width, height: height, x0: x0, y0: y0)
            try accumulate(out, x0: x0, y0: y0, width: width, height: height, ramp: ramp, acc: &acc, wacc: &wacc)
        }

        var result = bgra
        for i in 0..<(width * height) where mask[i] != 0 && wacc[i] > 0 {
            let inv = 1 / wacc[i]
            result[i * 4 + 0] = UInt8(clamping: Int((acc[i * 3 + 2] * inv).rounded()))   // B
            result[i * 4 + 1] = UInt8(clamping: Int((acc[i * 3 + 1] * inv).rounded()))   // G
            result[i * 4 + 2] = UInt8(clamping: Int((acc[i * 3 + 0] * inv).rounded()))   // R
            result[i * 4 + 3] = 255
        }
        return result
    }

    private func runTile(
        model: MLModel,
        imageBuffer: CVPixelBuffer,
        maskBuffer: CVPixelBuffer,
        bgra: [UInt8],
        mask: [UInt8],
        width: Int,
        height: Int,
        x0: Int,
        y0: Int
    ) throws -> CVPixelBuffer {
        fill(imageBuffer, bytesPerSrcPixel: 4, source: bgra, width: width, height: height, x0: x0, y0: y0)
        fill(maskBuffer, bytesPerSrcPixel: 1, source: mask, width: width, height: height, x0: x0, y0: y0)
        let provider = try MLDictionaryFeatureProvider(dictionary: [
            "image": MLFeatureValue(pixelBuffer: imageBuffer),
            "mask": MLFeatureValue(pixelBuffer: maskBuffer),
        ])
        let result: MLFeatureProvider
        do {
            result = try model.prediction(from: provider)
        } catch {
            throw InpaintingError.prediction(error.localizedDescription)
        }
        guard let out = result.featureValue(for: "output")?.imageBufferValue else {
            throw InpaintingError.prediction("no output image")
        }
        return out
    }

    // MARK: - Pixel buffers

    private func makePixelBuffer(format: OSType) throws -> CVPixelBuffer {
        var pb: CVPixelBuffer?
        let attrs: [CFString: Any] = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary]
        let status = CVPixelBufferCreate(kCFAllocatorDefault, tile, tile, format, attrs as CFDictionary, &pb)
        guard status == kCVReturnSuccess, let pb else {
            throw InpaintingError.pixelBuffer("create \(format) failed (\(status))")
        }
        return pb
    }

    /// Copies the `tile x tile` window at (x0, y0) of `source`, replicating edges when the image is smaller.
    private func fill(_ pb: CVPixelBuffer, bytesPerSrcPixel bpp: Int, source: [UInt8],
                      width: Int, height: Int, x0: Int, y0: Int) {
        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        guard let base = CVPixelBufferGetBaseAddress(pb) else { return }
        let rowBytes = CVPixelBufferGetBytesPerRow(pb)
        let dst = base.assumingMemoryBound(to: UInt8.self)
        let validW = min(tile, max(0, width - x0))
        source.withUnsafeBufferPointer { srcBuf in
            guard let src = srcBuf.baseAddress else { return }
            for ty in 0..<tile {
                let sy = min(max(y0 + ty, 0), height - 1)
                let d = dst + ty * rowBytes
                if x0 >= 0 && validW > 0 {
                    let sRow = src + (sy * width + x0) * bpp
                    memcpy(d, sRow, validW * bpp)
                    if validW < tile {
                        let edge = src + (sy * width + (width - 1)) * bpp
                        for tx in validW..<tile {
                            for c in 0..<bpp { d[tx * bpp + c] = edge[c] }
                        }
                    }
                } else {
                    for tx in 0..<tile {
                        let sx = min(max(x0 + tx, 0), width - 1)
                        let s = (sy * width + sx) * bpp
                        for c in 0..<bpp { d[tx * bpp + c] = src[s + c] }
                    }
                }
            }
        }
    }

    private func channelOffsets(for pb: CVPixelBuffer) throws -> (ri: Int, gi: Int, bi: Int) {
        switch CVPixelBufferGetPixelFormatType(pb) {
        case kCVPixelFormatType_32BGRA: return (2, 1, 0)
        case kCVPixelFormatType_32ARGB: return (1, 2, 3)
        case kCVPixelFormatType_32RGBA: return (0, 1, 2)
        default:
            throw InpaintingError.pixelBuffer("unsupported output format \(CVPixelBufferGetPixelFormatType(pb))")
        }
    }

    private func copySingleTile(
        _ pb: CVPixelBuffer, x0: Int, y0: Int, width: Int, height: Int, mask: [UInt8], into result: inout [UInt8]
    ) throws {
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pb),
              CVPixelBufferGetWidth(pb) == tile, CVPixelBufferGetHeight(pb) == tile else {
            throw InpaintingError.pixelBuffer("unexpected output size")
        }
        let (ri, gi, bi) = try channelOffsets(for: pb)
        let rowBytes = CVPixelBufferGetBytesPerRow(pb)
        let p = base.assumingMemoryBound(to: UInt8.self)
        let hLim = min(tile, height - y0)
        let wLim = min(tile, width - x0)
        for ty in 0..<hLim {
            let srcRow = p + ty * rowBytes
            let dstRowIdx = (y0 + ty) * width + x0
            for tx in 0..<wLim {
                let i = dstRowIdx + tx
                guard mask[i] != 0 else { continue }
                let s = tx * 4
                result[i * 4 + 0] = srcRow[s + bi]
                result[i * 4 + 1] = srcRow[s + gi]
                result[i * 4 + 2] = srcRow[s + ri]
                result[i * 4 + 3] = 255
            }
        }
    }

    private func accumulate(_ pb: CVPixelBuffer, x0: Int, y0: Int, width: Int, height: Int, ramp: [Float],
                            acc: inout [Float], wacc: inout [Float]) throws {
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pb),
              CVPixelBufferGetWidth(pb) == tile, CVPixelBufferGetHeight(pb) == tile else {
            throw InpaintingError.pixelBuffer("unexpected output size")
        }
        let (ri, gi, bi) = try channelOffsets(for: pb)
        let rowBytes = CVPixelBufferGetBytesPerRow(pb)
        let p = base.assumingMemoryBound(to: UInt8.self)
        for ty in 0..<min(tile, height - y0) {
            let row = p + ty * rowBytes
            let wy = ramp[ty]
            for tx in 0..<min(tile, width - x0) {
                let w = wy * ramp[tx]
                let i = (y0 + ty) * width + (x0 + tx)
                acc[i * 3 + 0] += Float(row[tx * 4 + ri]) * w
                acc[i * 3 + 1] += Float(row[tx * 4 + gi]) * w
                acc[i * 3 + 2] += Float(row[tx * 4 + bi]) * w
                wacc[i] += w
            }
        }
    }
}
