import Foundation
import Metal
import simd

public struct DNGProfileApplier: Sendable {
    let profile: DNGSDRProfile
    let amount: Float
    let tables: [DNGRGBTable]
    private var color = SIMD2<Float>(1, 0)

    public init(profile: DNGSDRProfile, bypassFilm: Bool, localToneMapAmount: Double) {
        self.profile = profile
        amount = localToneMapAmount.isFinite ? Float(min(max(localToneMapAmount, 0), 1)) : 0
        tables = bypassFilm ? profile.tables : []
    }

    /// A nil result keeps the original unprofiled decode path and its color space.
    public init?(profile: DNGSDRProfile?, bypassFilm: Bool, params: ProRAWDecodeParams) {
        let saturation = params.saturation.isFinite ? min(max(params.saturation, 0), 2) : 1
        let vibrance = params.vibrance.isFinite ? min(max(params.vibrance, -1), 1) : 0
        guard profile != nil || saturation != 1 || vibrance != 0 else { return nil }
        // Apple bypass and Bayer RAW can have color controls without custom gain or RGB tables.
        let source = profile ?? DNGSDRProfile(
            geometry: DNGProfileGeometry(orientation: 1, origin: .zero, size: .one),
            gain: nil, tables: [], sequential: false
        )
        self.init(profile: source, bypassFilm: bypassFilm, localToneMapAmount: params.localToneMapAmount)
        color = [Float(saturation), Float(vibrance)]
    }

    private var profileIsIdentity: Bool { (amount == 0 || profile.gain == nil) && tables.isEmpty }
    public var isIdentity: Bool { profileIsIdentity && color == [1, 0] }

    public func decodeParams(_ params: ProRAWDecodeParams) -> ProRAWDecodeParams {
        var result = params
        // Keep post-decode controls out of the CIRAWFilter preview cache key.
        result.saturation = 1
        result.vibrance = 0
        // The extracted gain table consumes this amount after the RAW decode.
        if profile.hasUsableGainTable { result.localToneMapAmount = 0 }
        return result
    }

    // D65 Display P3 to D50 ProPhoto, with the white points from the RGB matrices.
    static let p3ToProPhoto: simd_float3x3 = {
        let p3 = simd_double3x3(rows: [
            [0.48657095, 0.26566769, 0.19821729], [0.22897456, 0.69173852, 0.07928691], [0, 0.04511338, 1.04394437]
        ])
        let proPhoto = simd_double3x3(rows: [
            [0.7976749, 0.1351917, 0.0313534], [0.2880402, 0.7118741, 0.0000857], [0, 0, 0.8252100]
        ])
        let bradford = simd_double3x3(rows: [
            [0.8951, 0.2664, -0.1614], [-0.7502, 1.7135, 0.0367], [0.0389, -0.0685, 1.0296]
        ])
        let white = SIMD3<Double>(repeating: 1)
        let adaptation = bradford.inverse * simd_double3x3(diagonal: (bradford * (proPhoto * white)) /
            (bradford * (p3 * white))) * bradford
        let matrix = proPhoto.inverse * adaptation * p3
        return simd_float3x3(SIMD3<Float>(matrix.columns.0), SIMD3<Float>(matrix.columns.1),
                             SIMD3<Float>(matrix.columns.2))
    }()
    static let proPhotoToP3 = p3ToProPhoto.inverse

    /// Input and output are extended linear Display P3, with row zero at the top.
    public func apply(to input: ImageBuffer) throws -> ImageBuffer {
        guard !isIdentity, input.channels == 3 else { return input }
        var output = input
        let width = input.width, height = input.height
        try Task.checkCancellation()
        input.data.withUnsafeBufferPointer { source in
            output.data.withUnsafeMutableBufferPointer { target in
                nonisolated(unsafe) let target = target
                DispatchQueue.concurrentPerform(iterations: height) { y in
                    for x in 0..<width {
                        let i = (y * width + x) * 3
                        let rgb = SIMD3(source[i], source[i + 1], source[i + 2])
                        let uv = SIMD2((Float(x) + 0.5) / Float(width), (Float(y) + 0.5) / Float(height))
                        let result = apply(rgb, at: uv)
                        target[i] = result.x
                        target[i + 1] = result.y
                        target[i + 2] = result.z
                    }
                }
            }
        }
        try Task.checkCancellation()
        return output
    }

    private static func finiteHalfRange(_ rgb: SIMD3<Float>) -> SIMD3<Float> {
        func channel(_ value: Float) -> Float {
            value.isFinite ? min(max(value, -65504), 65504) : 0
        }
        return SIMD3(channel(rgb.x), channel(rgb.y), channel(rgb.z))
    }

    func apply(_ input: SIMD3<Float>, at uv: SIMD2<Float>) -> SIMD3<Float> {
        let rgb = applyProfile(input, at: uv)
        guard color != [1, 0] else { return rgb }
        let peak = simd_reduce_max(rgb)
        let chroma = min(max((peak - simd_reduce_min(rgb)) / max(peak, 1e-4), 0), 1)
        let gain = color.x * max(0, 1 + color.y * (1 - chroma))
        let gray = SIMD3<Float>(repeating: simd_dot(rgb, [0.22897, 0.69174, 0.07929]))
        return Self.finiteHalfRange(gray + (rgb - gray) * gain)
    }

    private func applyProfile(_ input: SIMD3<Float>, at uv: SIMD2<Float>) -> SIMD3<Float> {
        guard input.x.isFinite, input.y.isFinite, input.z.isFinite else { return Self.finiteHalfRange(input) }
        guard !profileIsIdentity else { return Self.finiteHalfRange(input) }
        let position = profile.geometry.position(uv)
        var rgb = Self.p3ToProPhoto * input
        if amount > 0, let gain = profile.gain {
            let t = simd_dot(rgb, gain.weights) + simd_dot(
                SIMD2(simd_reduce_min(rgb), simd_reduce_max(rgb)), gain.minMaxWeights
            )
            if t.isFinite {
                let xy = (position - gain.origin) / gain.spacing
                let d = gain.dimensions
                let sample = interpolate(SIMD3(xy.x, xy.y, pow(min(max(t, 0), 1), gain.gamma) * Float(d.z)), d) {
                    gain.samples[($0.y * Int(d.x) + $0.x) * Int(d.z) + $0.z]
                }
                let multiplier = (1 - amount) + amount * sample
                if multiplier.isFinite {
                    // A scalar gain commutes with the color transform.
                    if tables.isEmpty { return Self.finiteHalfRange(input * multiplier) }
                    rgb *= multiplier
                }
            }
        }
        guard !tables.isEmpty else { return Self.finiteHalfRange(input) }
        let total = tables.reduce(Float(0)) { $0 + ($1.mask?.weight(at: position) ?? 0) }
        let background = 1 - min(total, 1)
        var sum = SIMD3<Float>.zero
        var weightSum: Float = 0
        for table in tables {
            let weight = table.mask?.weight(at: position) ?? background
            guard weight > 0 else { continue }
            let transformed = table.transform(rgb)
            if profile.sequential {
                rgb += weight * (transformed - rgb)
            } else {
                sum += weight * transformed
                weightSum += weight
            }
        }
        if !profile.sequential {
            // A missing background table is the identity transform.
            if !tables.contains(where: { $0.mask == nil }) {
                sum += background * rgb
                weightSum += background
            }
            if weightSum > 0 { rgb = sum / weightSum }
        }
        return Self.finiteHalfRange(Self.proPhotoToP3 * rgb)
    }

    public func apply(to input: MTLTexture, engine: MetalEngine) throws -> MTLTexture {
        guard !isIdentity else { return input }
        let output = try engine.makeTexture2D(width: input.width, height: input.height, format: .rgba16Float)
        let pipeline = try engine.pipeline(named: "apply_dng_sdr_profile")
        let origin = profile.geometry.position(.zero)
        let xAxis = profile.geometry.position([1, 0]) - origin
        let yAxis = profile.geometry.position([0, 1]) - origin
        let gain = amount > 0 ? profile.gain : nil
        var geometry: [SIMD4<Float>] = [
            [origin.x, origin.y, xAxis.x, xAxis.y], [yAxis.x, yAxis.y, amount, gain?.gamma ?? 1],
            [gain?.origin.x ?? 0, gain?.origin.y ?? 0, gain?.spacing.x ?? 1, gain?.spacing.y ?? 1],
            [gain?.weights.x ?? 0, gain?.weights.y ?? 0, gain?.weights.z ?? 0, gain?.minMaxWeights.x ?? 0],
            [gain?.minMaxWeights.y ?? 0, color.x, color.y, 0]
        ]
        for matrix in [Self.p3ToProPhoto, Self.proPhotoToP3] {
            for column in [matrix.columns.0, matrix.columns.1, matrix.columns.2] {
                geometry.append([column.x, column.y, column.z, 0])
            }
        }
        let dim = gain?.dimensions ?? .zero
        var settings: [SIMD4<UInt32>] = [
            [UInt32(dim.x), UInt32(dim.y), UInt32(dim.z), UInt32(tables.count)],
            [profile.sequential ? 1 : 0, tables.contains(where: { $0.mask == nil }) ? 1 : 0, 0, 0]
        ]
        var samples = gain?.samples ?? []
        var masks: [UInt8] = []
        for table in tables {
            settings.append([UInt32(samples.count), UInt32(table.divisions), table.extendsGamut ? 1 : 0,
                             UInt32(masks.count)])
            samples += table.samples
            if let mask = table.mask {
                settings.append([UInt32(mask.size.x), UInt32(mask.size.y),
                                 UInt32(mask.fullSize.x), UInt32(mask.fullSize.y)])
                settings.append([UInt32(mask.offset.x), UInt32(mask.offset.y), 0, 0])
                masks += mask.samples
            } else {
                settings += [.zero, .zero]
            }
        }
        if samples.isEmpty { samples = [0] }
        if masks.isEmpty { masks = [0] }
        func buffer<T>(_ values: [T]) throws -> MTLBuffer {
            guard let buffer = values.withUnsafeBytes({
                engine.device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared)
            }) else { throw ProRAWDecoderError.failedToDecodeImage }
            return buffer
        }
        let geometryBuffer = try buffer(geometry)
        let settingsBuffer = try buffer(settings)
        let samplesBuffer = try buffer(samples)
        let masksBuffer = try buffer(masks)
        guard let command = engine.commandQueue.makeCommandBuffer(),
              let encoder = command.makeComputeCommandEncoder() else { throw ProRAWDecoderError.failedToDecodeImage }
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(input, index: 0)
        encoder.setTexture(output, index: 1)
        encoder.setBuffer(geometryBuffer, offset: 0, index: 0)
        encoder.setBuffer(settingsBuffer, offset: 0, index: 1)
        encoder.setBuffer(samplesBuffer, offset: 0, index: 2)
        encoder.setBuffer(masksBuffer, offset: 0, index: 3)
        let width = pipeline.threadExecutionWidth
        encoder.dispatchThreads(MTLSize(width: input.width, height: input.height, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: width, height: min(8, pipeline.maxTotalThreadsPerThreadgroup / width), depth: 1))
        encoder.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        guard command.status == .completed else { throw command.error ?? ProRAWDecoderError.failedToDecodeImage }
        return output
    }
}

func dngInterpolationIndices(_ position: SIMD3<Float>, size: SIMD3<Int32>)
    -> (low: SIMD3<Int32>, high: SIMD3<Int32>, fraction: SIMD3<Float>) {
    let upper = size &- 1
    let q = simd_clamp(position, .zero, SIMD3<Float>(upper))
    let low = simd_clamp(SIMD3<Int32>(q), .zero, upper)
    let high = simd_clamp(low &+ 1, .zero, upper)
    let fraction = simd_clamp(q - SIMD3<Float>(low), .zero, .one)
    return (low, high, fraction)
}

private func interpolate<T: SIMD>(_ p: SIMD3<Float>, _ size: SIMD3<Int32>,
                                  _ sample: (SIMD3<Int>) -> T) -> T where T.Scalar == Float {
    let (low, high, f) = dngInterpolationIndices(p, size: size)
    let a = SIMD3<Int>(clamping: low)
    let b = SIMD3<Int>(clamping: high)
    func lerp(_ x: T, _ y: T, _ w: Float) -> T {
        let lhs = x * (Float(1) - w)
        let rhs = y * w
        return lhs + rhs
    }
    func row(_ y: Int, _ z: Int) -> T { lerp(sample([a.x, y, z]), sample([b.x, y, z]), f.x) }
    return lerp(lerp(row(a.y, a.z), row(b.y, a.z), f.y),
                lerp(row(a.y, b.z), row(b.y, b.z), f.y), f.z)
}

private func interpolate(_ p: SIMD3<Float>, _ size: SIMD3<Int32>,
                         _ sample: (SIMD3<Int>) -> Float) -> Float {
    let value: SIMD2<Float> = interpolate(p, size) { [sample($0), 0] }
    return value.x
}

extension DNGSemanticMask {
    func weight(at position: SIMD2<Float>) -> Float {
        let point = position * SIMD2<Float>(fullSize) - SIMD2<Float>(offset)
        guard point.x >= 0, point.y >= 0, point.x < Float(size.x), point.y < Float(size.y) else { return 0 }
        let x = min(max(point.x - 0.5, 0), Float(size.x - 1))
        let y = min(max(point.y - 0.5, 0), Float(size.y - 1))
        let x0 = min(max(Int(x), 0), Int(size.x) - 1)
        let y0 = min(max(Int(y), 0), Int(size.y) - 1)
        let x1 = min(x0 + 1, Int(size.x) - 1)
        let y1 = min(y0 + 1, Int(size.y) - 1)
        let fx = x - Float(x0)
        let fy = y - Float(y0)
        let width = Int(size.x)
        func row(_ y: Int) -> Float {
            let base = y * width
            let a = Float(samples[base + x0]) / 255
            let b = Float(samples[base + x1]) / 255
            return a * (1 - fx) + b * fx
        }
        return row(y0) * (1 - fy) + row(y1) * fy
    }
}

private extension DNGRGBTable {
    func transform(_ rgb: SIMD3<Float>) -> SIMD3<Float> {
        let clamped = simd_clamp(rgb, .zero, .one)
        let coords = SIMD3(pow(clamped.x, 1 / 2.2), pow(clamped.y, 1 / 2.2), pow(clamped.z, 1 / 2.2))
            * Float(divisions - 1)
        let value: SIMD3<Float> = interpolate(coords, SIMD3(repeating: Int32(divisions))) {
            let i = (($0.x * divisions + $0.y) * divisions + $0.z) * 3
            return [samples[i], samples[i + 1], samples[i + 2]]
        }
        let linear = SIMD3(pow(value.x, 2.2), pow(value.y, 2.2), pow(value.z, 2.2))
        return extendsGamut ? linear + (rgb - clamped) : linear
    }
}
