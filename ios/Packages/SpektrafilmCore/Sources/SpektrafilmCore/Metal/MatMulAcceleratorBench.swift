import Foundation
import Metal
import MetalPerformanceShadersGraph

/// GPU matrix-multiply micro-benchmark for the depth model's ViT-L linear layers.
///
/// Question it answers: do Metal 4 TensorOps (`matmul2d`, which uses the GPU Neural Accelerators on
/// A19 / M5) beat what Core ML's GPU path uses today? MPSGraph is the reference for "today" (Core ML runs
/// GPU models through it); `simdgroup_matrix` is the classic GPU path without the accelerators. If
/// TensorOps is clearly faster than MPSGraph, swapping the linear layers for custom kernels can pay off;
/// if MPSGraph already matches TensorOps, Core ML is probably using the accelerators already.
///
/// Shapes: ViT-L (width 1024, MLP 4096) on 16 patches of 576 tokens (M = 9216), fp16 inputs.
public enum MatMulAcceleratorBench {
    public struct Shape: Sendable {
        public let name: String
        public let m: Int, n: Int, k: Int
        public var flops: Double { 2.0 * Double(m) * Double(n) * Double(k) }
    }

    public struct Result: Sendable {
        public let shape: String
        public let method: String
        /// Mean milliseconds per matmul (nil when the method failed).
        public let ms: Double?
        public let tflops: Double?
        /// Max relative error of 256 sampled outputs against a CPU float reference.
        public let maxRelError: Double?
        public let error: String?
    }

    public static let vitShapes: [Shape] = [
        Shape(name: "qkv 9216x1024x3072", m: 9216, n: 3072, k: 1024),
        Shape(name: "mlp.fc1 9216x1024x4096", m: 9216, n: 4096, k: 1024),
        Shape(name: "mlp.fc2 9216x4096x1024", m: 9216, n: 1024, k: 4096),
    ]

    enum BenchError: LocalizedError {
        case setup(String)
        var errorDescription: String? { if case .setup(let s) = self { return s }; return nil }
    }

    // A (MxK), B (KxN), C (MxN), all row-major. TensorOps tensors list the contiguous axis first.
    static let source = """
    #include <metal_stdlib>
    #include <metal_tensor>
    #include <MetalPerformancePrimitives/MetalPerformancePrimitives.h>
    using namespace metal;
    using namespace mpp::tensor_ops;

    template <int TM, int TN, typename OutT>
    inline void tensorMatmul(device half* a, device half* b, device OutT* c, uint3 mnk, uint2 tgid) {
        int M = int(mnk.x), N = int(mnk.y), K = int(mnk.z);
        tensor<device half, dextents<int32_t, 2>, tensor_inline> A(a, dextents<int32_t, 2>(K, M));
        tensor<device half, dextents<int32_t, 2>, tensor_inline> B(b, dextents<int32_t, 2>(N, K));
        tensor<device OutT, dextents<int32_t, 2>, tensor_inline> C(c, dextents<int32_t, 2>(N, M));
        constexpr auto desc = matmul2d_descriptor(TM, TN, static_cast<int>(dynamic_extent));
        matmul2d<desc, execution_simdgroups<4>> op;
        auto mA = A.slice(0, int(tgid.y) * TM);
        auto mB = B.slice(int(tgid.x) * TN, 0);
        auto mC = C.slice(int(tgid.x) * TN, int(tgid.y) * TM);
        op.run(mA, mB, mC);
    }

    kernel void mm_tensor_f32acc_64x32(device half* a [[buffer(0)]], device half* b [[buffer(1)]],
                                       device float* c [[buffer(2)]], constant uint3& mnk [[buffer(3)]],
                                       uint2 tgid [[threadgroup_position_in_grid]]) {
        tensorMatmul<64, 32, float>(a, b, c, mnk, tgid);
    }
    kernel void mm_tensor_f32acc_128x64(device half* a [[buffer(0)]], device half* b [[buffer(1)]],
                                        device float* c [[buffer(2)]], constant uint3& mnk [[buffer(3)]],
                                        uint2 tgid [[threadgroup_position_in_grid]]) {
        tensorMatmul<128, 64, float>(a, b, c, mnk, tgid);
    }
    kernel void mm_tensor_f16out_64x32(device half* a [[buffer(0)]], device half* b [[buffer(1)]],
                                       device half* c [[buffer(2)]], constant uint3& mnk [[buffer(3)]],
                                       uint2 tgid [[threadgroup_position_in_grid]]) {
        tensorMatmul<64, 32, half>(a, b, c, mnk, tgid);
    }

    // Classic GPU path: each simdgroup computes a 32x32 tile with 8x8 simdgroup matrices, float accumulate.
    // 4 simdgroups per threadgroup -> 64x64 output tile. M, N, K must be multiples of 64 / 8.
    kernel void mm_simdgroup_64x64(device const half* a [[buffer(0)]], device const half* b [[buffer(1)]],
                                   device float* c [[buffer(2)]], constant uint3& mnk [[buffer(3)]],
                                   uint2 tgid [[threadgroup_position_in_grid]],
                                   uint sgid [[simdgroup_index_in_threadgroup]]) {
        uint N = mnk.y, K = mnk.z;
        uint row0 = tgid.y * 64 + (sgid / 2) * 32;
        uint col0 = tgid.x * 64 + (sgid % 2) * 32;
        simdgroup_float8x8 acc[4][4];
        for (int i = 0; i < 4; ++i) for (int j = 0; j < 4; ++j) acc[i][j] = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
        for (uint k = 0; k < K; k += 8) {
            simdgroup_half8x8 ma[4], mb[4];
            for (int i = 0; i < 4; ++i) simdgroup_load(ma[i], a + (row0 + i * 8) * K + k, K);
            for (int j = 0; j < 4; ++j) simdgroup_load(mb[j], b + k * N + col0 + j * 8, N);
            for (int i = 0; i < 4; ++i) for (int j = 0; j < 4; ++j) simdgroup_multiply_accumulate(acc[i][j], ma[i], mb[j], acc[i][j]);
        }
        for (int i = 0; i < 4; ++i) for (int j = 0; j < 4; ++j) simdgroup_store(acc[i][j], c + (row0 + i * 8) * N + col0 + j * 8, N);
    }
    """

    /// Runs every method on every shape. `iterations` matmuls are timed per method after one warm-up.
    public static func run(device: MTLDevice, shapes: [Shape] = vitShapes, iterations: Int = 10,
                           progress: ((String) -> Void)? = nil) -> [Result] {
        guard let queue = device.makeCommandQueue() else {
            return [Result(shape: "-", method: "-", ms: nil, tflops: nil, maxRelError: nil, error: "no command queue")]
        }
        // Metal 4 language for <metal_tensor>; compiled at runtime so the package's shader build is untouched.
        var library: MTLLibrary?
        var libraryError: String?
        if #available(iOS 26.0, macOS 26.0, *) {
            do {
                let opts = MTLCompileOptions()
                opts.languageVersion = .version4_0
                library = try device.makeLibrary(source: source, options: opts)
            } catch {
                libraryError = "shader compile: \(error.localizedDescription)"
            }
        } else {
            libraryError = "TensorOps needs iOS 26 / macOS 26"
        }

        let kernels: [(method: String, function: String, tm: Int, tn: Int, f32Out: Bool)] = [
            ("TensorOps f16→f32 64x32", "mm_tensor_f32acc_64x32", 64, 32, true),
            ("TensorOps f16→f32 128x64", "mm_tensor_f32acc_128x64", 128, 64, true),
            ("TensorOps f16→f16 64x32", "mm_tensor_f16out_64x32", 64, 32, false),
            ("simdgroup_matrix f16→f32", "mm_simdgroup_64x64", 64, 64, true),
        ]

        var results: [Result] = []
        for shape in shapes {
            let (m, n, k) = (shape.m, shape.n, shape.k)
            // Deterministic inputs in [-0.5, 0.5) so fp16 products stay well inside range.
            var aHost = [Float16](repeating: 0, count: m * k)
            var bHost = [Float16](repeating: 0, count: k * n)
            var seed: UInt32 = 0x1234_5678
            func next() -> Float16 {
                seed = seed &* 1_664_525 &+ 1_013_904_223
                return Float16(Float(seed >> 8) / Float(1 << 24) - 0.5)
            }
            for i in 0..<aHost.count { aHost[i] = next() }
            for i in 0..<bHost.count { bHost[i] = next() }
            guard let aBuf = device.makeBuffer(bytes: aHost, length: aHost.count * 2, options: .storageModeShared),
                  let bBuf = device.makeBuffer(bytes: bHost, length: bHost.count * 2, options: .storageModeShared),
                  let cBuf = device.makeBuffer(length: m * n * 4, options: .storageModeShared) else {
                results.append(Result(shape: shape.name, method: "-", ms: nil, tflops: nil, maxRelError: nil, error: "buffer alloc"))
                continue
            }
            // CPU reference at 256 sampled outputs.
            var samples: [(Int, Int, Double)] = []
            for s in 0..<256 {
                let i = (s * 7919) % m, j = (s * 104_729) % n
                var acc = 0.0
                for kk in 0..<k { acc += Double(aHost[i * k + kk]) * Double(bHost[kk * n + j]) }
                samples.append((i, j, acc))
            }
            func relError(f32: Bool) -> Double {
                var worst = 0.0
                for (i, j, ref) in samples {
                    let v: Double = f32
                        ? Double(cBuf.contents().assumingMemoryBound(to: Float.self)[i * n + j])
                        : Double(cBuf.contents().assumingMemoryBound(to: Float16.self)[i * n + j])
                    // Relative to the output's typical magnitude (sqrt(K) * 1/12), not to a near-zero element.
                    worst = max(worst, abs(v - ref) / (Double(k).squareRoot() / 12.0))
                }
                return worst
            }

            for kern in kernels {
                progress?("\(shape.name) · \(kern.method)")
                guard let library else {
                    results.append(Result(shape: shape.name, method: kern.method, ms: nil, tflops: nil, maxRelError: nil, error: libraryError))
                    continue
                }
                do {
                    guard let fn = library.makeFunction(name: kern.function) else { throw BenchError.setup("missing \(kern.function)") }
                    let pso = try device.makeComputePipelineState(function: fn)
                    var mnk = SIMD3<UInt32>(UInt32(m), UInt32(n), UInt32(k))
                    let grid = MTLSize(width: (n + kern.tn - 1) / kern.tn, height: (m + kern.tm - 1) / kern.tm, depth: 1)
                    let tg = MTLSize(width: pso.threadExecutionWidth * 4, height: 1, depth: 1)
                    func encode(_ count: Int) throws -> Double {
                        guard let cb = queue.makeCommandBuffer() else { throw BenchError.setup("command buffer") }
                        if let blit = cb.makeBlitCommandEncoder() {
                            blit.fill(buffer: cBuf, range: 0..<cBuf.length, value: 0)
                            blit.endEncoding()
                        }
                        guard let enc = cb.makeComputeCommandEncoder() else { throw BenchError.setup("encoder") }
                        enc.setComputePipelineState(pso)
                        enc.setBuffer(aBuf, offset: 0, index: 0)
                        enc.setBuffer(bBuf, offset: 0, index: 1)
                        enc.setBuffer(cBuf, offset: 0, index: 2)
                        enc.setBytes(&mnk, length: MemoryLayout<SIMD3<UInt32>>.stride, index: 3)
                        for _ in 0..<count { enc.dispatchThreadgroups(grid, threadsPerThreadgroup: tg) }
                        enc.endEncoding()
                        let t0 = CFAbsoluteTimeGetCurrent()
                        cb.commit()
                        cb.waitUntilCompleted()
                        if let err = cb.error { throw err }
                        let gpu = cb.gpuEndTime - cb.gpuStartTime
                        return gpu > 0 ? gpu : (CFAbsoluteTimeGetCurrent() - t0)
                    }
                    _ = try encode(1) // warm-up; leaves exactly one product in C for the error check
                    let err = relError(f32: kern.f32Out)
                    let sec = try encode(iterations) / Double(iterations)
                    results.append(Result(shape: shape.name, method: kern.method, ms: sec * 1000,
                                          tflops: shape.flops / sec / 1e12, maxRelError: err, error: nil))
                } catch {
                    results.append(Result(shape: shape.name, method: kern.method, ms: nil, tflops: nil, maxRelError: nil,
                                          error: error.localizedDescription))
                }
            }

            // MPSGraph (what Core ML's GPU path is built on), fp16 in / fp16 out. Optimization level 0 keeps it
            // on the GPU; the default level 1 may place the matmul on the Neural Engine (on an M1 it ran at
            // ~6 TFLOPS, above the GPU's ~2.6 TFLOPS peak), so it is reported separately for reference.
            let sa = [NSNumber(value: m), NSNumber(value: k)]
            let sb = [NSNumber(value: k), NSNumber(value: n)]
            let sc = [NSNumber(value: m), NSNumber(value: n)]
            let graph = MPSGraph()
            let pa = graph.placeholder(shape: sa, dataType: .float16, name: nil)
            let pb = graph.placeholder(shape: sb, dataType: .float16, name: nil)
            let pc = graph.matrixMultiplication(primary: pa, secondary: pb, name: nil)
            let aData = MPSGraphTensorData(aBuf, shape: sa, dataType: .float16)
            let bData = MPSGraphTensorData(bBuf, shape: sb, dataType: .float16)
            let cData = MPSGraphTensorData(cBuf, shape: sc, dataType: .float16)
            var graphConfigs: [(String, MPSGraphOptimization)] = [("MPSGraph f16 GPU のみ (Core ML GPU 相当)", .level0)]
            #if os(macOS)
            // Not on iOS: the Neural Engine path errored for the depth model on iPhone 17 Pro.
            graphConfigs.append(("MPSGraph f16 既定 (ANE 可)", .level1))
            #endif
            for (label, level) in graphConfigs {
                progress?("\(shape.name) · \(label)")
                let desc = MPSGraphCompilationDescriptor()
                desc.optimizationLevel = level
                let exe = graph.compile(with: MPSGraphDevice(mtlDevice: device),
                                        feeds: [pa: MPSGraphShapedType(shape: sa, dataType: .float16),
                                                pb: MPSGraphShapedType(shape: sb, dataType: .float16)],
                                        targetTensors: [pc], targetOperations: nil, compilationDescriptor: desc)
                func runGraph(_ count: Int) -> Double {
                    let t0 = CFAbsoluteTimeGetCurrent()
                    for _ in 0..<count {
                        _ = exe.run(with: queue, inputs: [aData, bData], results: [cData], executionDescriptor: nil)
                    }
                    return CFAbsoluteTimeGetCurrent() - t0
                }
                _ = runGraph(1)
                let err = relError(f32: false)
                let sec = runGraph(iterations) / Double(iterations)
                results.append(Result(shape: shape.name, method: label, ms: sec * 1000,
                                      tflops: shape.flops / sec / 1e12, maxRelError: err, error: nil))
            }
        }
        return results
    }

    /// Depth Pro 2 H+ 2048 runs global attention over 12,293 tokens (20 heads x 64, ~25 TFLOP, half of
    /// the model) and the exported model keeps it in FP32. This times MPSGraph SDPA (GPU only) on that
    /// sequence length in FP32 vs FP16, with the FP16 result's error against FP32. `heads` is kept small
    /// so an unfused implementation still fits in memory; the TFLOPS rate is what matters.
    @available(iOS 18.0, macOS 15.0, *)
    public static func runAttention(device: MTLDevice, tokens: Int = 12_293, heads: Int = 2, headDim: Int = 64,
                                    iterations: Int = 3, progress: ((String) -> Void)? = nil) -> [Result] {
        guard let queue = device.makeCommandQueue() else { return [] }
        let shapeName = "sdpa \(heads)x\(tokens)x\(headDim)"
        let flops = 4.0 * Double(heads) * Double(tokens) * Double(tokens) * Double(headDim)
        let shape = [1, heads, tokens, headDim].map { NSNumber(value: $0) }
        let count = heads * tokens * headDim
        var seed: UInt32 = 0x9E37_79B9
        func next() -> Float {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            return (Float(seed >> 8) / Float(1 << 24) - 0.5) * 2.0
        }
        let q32 = (0..<count).map { _ in next() }, k32 = (0..<count).map { _ in next() }, v32 = (0..<count).map { _ in next() }
        var outputs: [MPSDataType: [Float]] = [:]
        var results: [Result] = []
        for dtype in [MPSDataType.float32, .float16] {
            let label = dtype == .float32 ? "MPSGraph SDPA FP32 GPU のみ (現行 H+)" : "MPSGraph SDPA FP16 GPU のみ"
            progress?("\(shapeName) · \(label)")
            func makeBuffer(_ v: [Float]) -> MTLBuffer? {
                if dtype == .float32 { return device.makeBuffer(bytes: v, length: v.count * 4, options: .storageModeShared) }
                let h = v.map { Float16($0) }
                return device.makeBuffer(bytes: h, length: h.count * 2, options: .storageModeShared)
            }
            guard let qb = makeBuffer(q32), let kb = makeBuffer(k32), let vb = makeBuffer(v32),
                  let ob = device.makeBuffer(length: count * (dtype == .float32 ? 4 : 2), options: .storageModeShared) else {
                results.append(Result(shape: shapeName, method: label, ms: nil, tflops: nil, maxRelError: nil, error: "buffer alloc"))
                continue
            }
            let graph = MPSGraph()
            let pq = graph.placeholder(shape: shape, dataType: dtype, name: nil)
            let pk = graph.placeholder(shape: shape, dataType: dtype, name: nil)
            let pv = graph.placeholder(shape: shape, dataType: dtype, name: nil)
            let po = graph.scaledDotProductAttention(query: pq, key: pk, value: pv,
                                                     scale: 1.0 / Float(headDim).squareRoot(), name: nil)
            let desc = MPSGraphCompilationDescriptor()
            desc.optimizationLevel = .level0
            let feedsType = [pq: MPSGraphShapedType(shape: shape, dataType: dtype),
                             pk: MPSGraphShapedType(shape: shape, dataType: dtype),
                             pv: MPSGraphShapedType(shape: shape, dataType: dtype)]
            let exe = graph.compile(with: MPSGraphDevice(mtlDevice: device), feeds: feedsType, targetTensors: [po],
                                    targetOperations: nil, compilationDescriptor: desc)
            let inputs = [qb, kb, vb].map { MPSGraphTensorData($0, shape: shape, dataType: dtype) }
            let out = MPSGraphTensorData(ob, shape: shape, dataType: dtype)
            _ = exe.run(with: queue, inputs: inputs, results: [out], executionDescriptor: nil)
            let t0 = CFAbsoluteTimeGetCurrent()
            for _ in 0..<iterations { _ = exe.run(with: queue, inputs: inputs, results: [out], executionDescriptor: nil) }
            let sec = (CFAbsoluteTimeGetCurrent() - t0) / Double(iterations)
            let vals: [Float] = dtype == .float32
                ? Array(UnsafeBufferPointer(start: ob.contents().assumingMemoryBound(to: Float.self), count: count))
                : UnsafeBufferPointer(start: ob.contents().assumingMemoryBound(to: Float16.self), count: count).map { Float($0) }
            outputs[dtype] = vals
            var err: Double? = nil
            if dtype == .float16, let ref = outputs[.float32] {
                var worst = 0.0, scale = 0.0
                for i in stride(from: 0, to: count, by: 7) {
                    worst = max(worst, Double(abs(vals[i] - ref[i])))
                    scale = max(scale, Double(abs(ref[i])))
                }
                err = worst / max(scale, 1e-12)
            }
            results.append(Result(shape: shapeName, method: label, ms: sec * 1000, tflops: flops / sec / 1e12,
                                  maxRelError: err, error: nil))
        }
        return results
    }
}
