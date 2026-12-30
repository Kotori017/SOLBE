import Foundation
import Metal

struct BgSeedUniforms {
    var width: Int32
    var height: Int32
    var numWorkers: Int32
    var rowOffset: Int32 = 0
    var fMinDepth: Float
    var focusMM: Float
    var scale: Float
    var pxPerMM: Float
    var diagPx: Float
    var crop: Float
    var aperture: Float
    var pad1: Float = 0
}

/// Self-contained MSL kernels for `BgSeedBand`, compiled with `mathMode = .safe` and
/// `mathFloatingPointFunctions = .precise` (IEEE-754 safe arithmetic, no fast-math approximations
/// or unsafe FMA contraction) so results do not depend on `OpticalBokeh.metal`'s `.fast` mode.
private let kBgSeedMetalSource = """
#include <metal_stdlib>
using namespace metal;

struct BgSeedUniforms {
    int width;
    int height;
    int numWorkers;
    int rowOffset;
    float fMinDepth;
    float focusMM;
    float scale;
    float pxPerMM;
    float diagPx;
    float crop;
    float aperture;
    float pad1;
};

inline ushort halfOrderKey(half h) {
    ushort b = as_type<ushort>(h);
    return (b & 0x8000u) ? ushort(~b) : ushort(b ^ 0x8000u);
}

inline half orderKeyToHalf(ushort k) {
    ushort b = (k & 0x8000u) ? ushort(k ^ 0x8000u) : ushort(~k);
    return as_type<half>(b);
}

inline bool isBgSeedHole(texture2d<half, access::read> backgroundCD, uint2 p) {
    return float(backgroundCD.read(p).b) < 0.98f;
}

inline bool isBgSeedFg(texture2d<half, access::read> cocDepth, texture2d<half, access::read> backgroundCD, uint2 p) {
    return isBgSeedHole(backgroundCD, p) && float(cocDepth.read(p).r) < -0.0001f;
}

kernel void bgSeedInitFlagsFromTextures(
    texture2d<half, access::read> backgroundCD [[texture(0)]],
    texture2d<half, access::read> cocDepth [[texture(1)]],
    device int* nearestHole [[buffer(0)]],
    device int* nearestFg [[buffer(1)]],
    device atomic_uint* stats [[buffer(2)]],
    constant BgSeedUniforms& u [[buffer(3)]],
    uint2 p [[thread_position_in_grid]]
) {
    if (int(p.x) >= u.width || int(p.y) >= u.height) return;
    int i = int(p.y) * u.width + int(p.x);
    bool hole = isBgSeedHole(backgroundCD, p);
    bool fg = hole && float(cocDepth.read(p).r) < -0.0001f;
    nearestHole[i] = hole ? int(p.y) : -1;
    nearestFg[i] = fg ? int(p.y) : -1;
    if (hole) {
        atomic_store_explicit(&stats[0], 1u, memory_order_relaxed);
    } else {
        atomic_store_explicit(&stats[1], 1u, memory_order_relaxed);
    }
    if (fg) {
        atomic_store_explicit(&stats[2], 1u, memory_order_relaxed);
    }
}

// Exact column pass of the separable squared-Euclidean EDT.
// On entry, `nearest[y * w + x]` is `y` for feature pixels and `-1` otherwise.
// Equal distances keep the earlier (smaller) row (`next - y < y - prev`).
kernel void bgSeedEDTColumns(
    device int* nearest [[buffer(0)]],
    constant BgSeedUniforms& u [[buffer(1)]],
    uint tid [[thread_position_in_grid]]
) {
    int x = int(tid);
    if (x >= u.width) return;
    int w = u.width;
    int h = u.height;
    int previous = -1;
    for (int y = 0; y < h; ++y) {
        int i = y * w + x;
        if (nearest[i] == y) {
            previous = y;
        }
        nearest[i] = previous;
    }
    int next = h;
    for (int y = h - 1; y >= 0; --y) {
        int i = y * w + x;
        if (nearest[i] == y) {
            next = y;
        }
        int prev = nearest[i];
        if (next < h && (prev < 0 || (next - y) < (y - prev))) {
            nearest[i] = next;
        }
    }
}

// Exact row pass of the separable squared-Euclidean EDT.
// Uses 64-bit `long` arithmetic for the parabola intersection to match Swift `Int`.
// Equal distances keep the first column, then the first row (`floor + 1` tie-break).
kernel void bgSeedEDTRows(
    device int* nearest [[buffer(0)]],
    device int* rowScratch [[buffer(1)]],
    constant BgSeedUniforms& u [[buffer(2)]],
    uint tid [[thread_position_in_grid]]
) {
    int worker = int(tid);
    if (worker >= u.numWorkers) return;
    int w = u.width;
    int h = u.height;
    int y = u.rowOffset + worker;
    if (y >= h) return;
    device int* centres = rowScratch + worker * w * 3;
    device int* starts = centres + w;
    device int* rowOut = starts + w;
    const int kIntMin = (-2147483647 - 1);

    {
        int offset = y * w;
        int count = 0;
        for (int x = 0; x < w; ++x) {
            int seedY = nearest[offset + x];
            if (seedY < 0) continue;
            long lx = long(x);
            long ldy = long(seedY - y);
            int start = kIntMin;
            while (count > 0) {
                int last = centres[count - 1];
                long llast = long(last);
                long llastDY = long(nearest[offset + last] - y);
                long numerator = lx * lx + ldy * ldy - llast * llast - llastDY * llastDY;
                long denominator = 2L * (lx - llast);
                // The new parabola must be strictly lower to supersede a tie.
                long q = numerator / denominator;
                long r = numerator % denominator;
                long fl = q - (r < 0L ? 1L : 0L);
                start = int(fl + 1L);
                if (start > starts[count - 1]) break;
                count -= 1;
            }
            centres[count] = x;
            starts[count] = (count == 0) ? kIntMin : start;
            count += 1;
        }
        if (count == 0) return;
        int active = 0;
        for (int x = 0; x < w; ++x) {
            while (active + 1 < count && starts[active + 1] <= x) {
                active += 1;
            }
            int col = centres[active];
            rowOut[x] = nearest[offset + col] * w + col;
        }
        for (int x = 0; x < w; ++x) {
            nearest[offset + x] = rowOut[x];
        }
    }
}

inline void insertSortedKey(thread ushort* arr, int len, ushort key) {
    int j = len;
    while (j > 0 && arr[j - 1] > key) {
        arr[j] = arr[j - 1];
        j -= 1;
    }
    arr[j] = key;
}

inline ushort selectOrderKeyAlongRay(
    texture2d<half, access::read> backgroundCD,
    texture2d<half, access::read> cocDepth,
    int fx, int fy, float ux, float uy, int maxStep,
    int width, int height, bool isDepthChannel, int targetRank,
    int minKey, int maxKey
) {
    int lo = minKey;
    int hi = maxKey;
    while (lo < hi) {
        int mid = (lo + hi) >> 1;
        int leCount = 0;
        for (int step = 0; step <= maxStep; ++step) {
            int sx = fx - int(rint(ux * float(step)));
            int sy = fy - int(rint(uy * float(step)));
            if (sx < 0 || sx >= width || sy < 0 || sy >= height) break;
            uint2 q = uint2(uint(sx), uint(sy));
            if (isBgSeedFg(cocDepth, backgroundCD, q)) {
                half v = isDepthChannel ? cocDepth.read(q).g : cocDepth.read(q).r;
                if (int(halfOrderKey(v)) <= mid) {
                    leCount += 1;
                }
            }
        }
        if (leCount > targetRank) {
            hi = mid;
        } else {
            lo = mid + 1;
        }
    }
    return ushort(lo);
}

kernel void bgSeedFill(
    texture2d<half, access::read> backgroundCD [[texture(0)]],
    texture2d<half, access::read> cocDepth [[texture(1)]],
    device const int* nearestHole [[buffer(0)]],
    device const int* nearestFg [[buffer(1)]],
    device const atomic_uint* stats [[buffer(2)]],
    device half4* entries [[buffer(3)]],
    device atomic_uint* bandCount [[buffer(4)]],
    constant BgSeedUniforms& u [[buffer(5)]],
    uint2 tid [[thread_position_in_grid]]
) {
    int x = int(tid.x);
    int y = int(tid.y) + u.rowOffset;
    if (x >= u.width || y >= u.height) return;
    uint2 p = uint2(uint(x), uint(y));
    int i = y * u.width + x;

    uint hasHole = atomic_load_explicit(&stats[0], memory_order_relaxed);
    uint hasNonHole = atomic_load_explicit(&stats[1], memory_order_relaxed);
    uint hasFg = atomic_load_explicit(&stats[2], memory_order_relaxed);
    if (!(hasHole && hasNonHole && hasFg && u.crop > 0.2f && u.aperture > 0.5f)) {
        entries[i] = half4(0.0h);
        return;
    }
    if (isBgSeedHole(backgroundCD, p)) {
        entries[i] = half4(0.0h);
        return;
    }

    int hole = nearestHole[i];
    int hx = hole % u.width;
    int hy = hole / u.width;
    long dx = long(x) - long(hx);
    long dy = long(y) - long(hy);
    float distance = precise::sqrt(float(dx * dx + dy * dy));

    int owner = nearestFg[i];
    int fx = owner % u.width;
    int fy = owner / u.width;
    float depth = max(float(cocDepth.read(uint2(uint(fx), uint(fy))).g) * 1000.0f, u.fMinDepth);
    float radius = u.scale * fabs((depth - u.focusMM) / depth) * u.pxPerMM;
    if (!isfinite(radius) || distance > radius) {
        entries[i] = half4(0.0h);
        return;
    }

    long rdx = long(x) - long(fx);
    long rdy = long(y) - long(fy);
    float length = precise::sqrt(float(rdx * rdx + rdy * rdy));
    float ux = float(rdx) / length;
    float uy = float(rdy) / length;
    int maxStep = int(min(radius, u.diagPx));

    constexpr int kFastCap = 32;
    ushort cKeys[kFastCap];
    ushort dKeys[kFastCap];
    int cMinKey = 65535;
    int cMaxKey = 0;
    int dMinKey = 65535;
    int dMaxKey = 0;
    int n = 0;

    for (int step = 0; step <= maxStep; ++step) {
        int sx = fx - int(rint(ux * float(step)));
        int sy = fy - int(rint(uy * float(step)));
        if (sx < 0 || sx >= u.width || sy < 0 || sy >= u.height) break;
        uint2 q = uint2(uint(sx), uint(sy));
        if (isBgSeedFg(cocDepth, backgroundCD, q)) {
            half2 cd = cocDepth.read(q).rg;
            ushort ck = halfOrderKey(cd.x);
            ushort dk = halfOrderKey(cd.y);
            cMinKey = min(cMinKey, int(ck));
            cMaxKey = max(cMaxKey, int(ck));
            dMinKey = min(dMinKey, int(dk));
            dMaxKey = max(dMaxKey, int(dk));
            if (n < kFastCap) {
                insertSortedKey(cKeys, n, ck);
                insertSortedKey(dKeys, n, dk);
            }
            n += 1;
        }
    }

    if (n <= 0) {
        entries[i] = half4(0.0h);
        return;
    }

    float cMed, dMed;
    int mid = n / 2;
    bool isEven = ((n & 1) == 0);
    if (n <= kFastCap) {
        cMed = isEven
            ? (float(orderKeyToHalf(cKeys[mid - 1])) + float(orderKeyToHalf(cKeys[mid]))) * 0.5f
            : float(orderKeyToHalf(cKeys[mid]));
        dMed = isEven
            ? (float(orderKeyToHalf(dKeys[mid - 1])) + float(orderKeyToHalf(dKeys[mid]))) * 0.5f
            : float(orderKeyToHalf(dKeys[mid]));
    } else {
        ushort cHi = (cMinKey == cMaxKey) ? ushort(cMinKey) : selectOrderKeyAlongRay(backgroundCD, cocDepth, fx, fy, ux, uy, maxStep, u.width, u.height, false, mid, cMinKey, cMaxKey);
        ushort dHi = (dMinKey == dMaxKey) ? ushort(dMinKey) : selectOrderKeyAlongRay(backgroundCD, cocDepth, fx, fy, ux, uy, maxStep, u.width, u.height, true, mid, dMinKey, dMaxKey);
        if (isEven) {
            ushort cLo = (cMinKey == int(cHi)) ? ushort(cMinKey) : selectOrderKeyAlongRay(backgroundCD, cocDepth, fx, fy, ux, uy, maxStep, u.width, u.height, false, mid - 1, cMinKey, int(cHi));
            ushort dLo = (dMinKey == int(dHi)) ? ushort(dMinKey) : selectOrderKeyAlongRay(backgroundCD, cocDepth, fx, fy, ux, uy, maxStep, u.width, u.height, true, mid - 1, dMinKey, int(dHi));
            cMed = (float(orderKeyToHalf(cLo)) + float(orderKeyToHalf(cHi))) * 0.5f;
            dMed = (float(orderKeyToHalf(dLo)) + float(orderKeyToHalf(dHi))) * 0.5f;
        } else {
            cMed = float(orderKeyToHalf(cHi));
            dMed = float(orderKeyToHalf(dHi));
        }
    }

    float t = clamp(1.0f - distance / (radius + 1.0f), 0.0f, 1.0f);
    float w = t * t * (3.0f - 2.0f * t);
    entries[i] = half4(half(cMed), half(dMed), half(w), 1.0h);
    atomic_fetch_add_explicit(&bandCount[0], 1u, memory_order_relaxed);
}
"""

/// Compiled Metal compute pipelines for `BgSeedBand` (safe/precise IEEE-754 math mode).
final class BgSeedPipelines: @unchecked Sendable {
    let initFlags: MTLComputePipelineState
    let edtColumns: MTLComputePipelineState
    let edtRows: MTLComputePipelineState
    let fill: MTLComputePipelineState

    private static let cacheLock = NSLock()
    nonisolated(unsafe) private static var cache: [ObjectIdentifier: BgSeedPipelines] = [:]  // guarded by cacheLock

    static func shared(for device: MTLDevice) throws -> BgSeedPipelines {
        let key = ObjectIdentifier(device)
        cacheLock.lock()
        if let existing = cache[key] {
            cacheLock.unlock()
            return existing
        }
        cacheLock.unlock()

        let created = try BgSeedPipelines(device: device)
        cacheLock.lock()
        if let existing = cache[key] {
            cacheLock.unlock()
            return existing
        }
        cache[key] = created
        cacheLock.unlock()
        return created
    }

    private init(device: MTLDevice) throws {
        let options = MTLCompileOptions()
        options.mathMode = .safe
        options.mathFloatingPointFunctions = .precise
        let library: MTLLibrary
        do {
            library = try device.makeLibrary(source: kBgSeedMetalSource, options: options)
        } catch {
            throw BokehError.shaderLibraryCompilationFailed("BgSeedBand: \(error.localizedDescription)")
        }
        func makePipeline(_ name: String) throws -> MTLComputePipelineState {
            guard let fn = library.makeFunction(name: name) else {
                throw BokehError.pipelineCreationFailed("BgSeedBand kernel not found: \(name)")
            }
            return try device.makeComputePipelineState(function: fn)
        }
        initFlags = try makePipeline("bgSeedInitFlagsFromTextures")
        edtColumns = try makePipeline("bgSeedEDTColumns")
        edtRows = try makePipeline("bgSeedEDTRows")
        fill = try makePipeline("bgSeedFill")
    }
}

/// The additional BG-seed mask and the CoC/coverage transfer, computed on GPU in the full working grid.
/// Integer steps (EDT 2 passes + tie-breaking, exact Float16 median) match the reference exactly;
/// floating-point steps (distance <= radius, ray rounding, smoothstep weight) use IEEE-754 FP32.
struct BgSeedBand {
    let entries: MTLBuffer
    let count: Int

    /// GPU path capacity: covers 48MP (8064x6048 = 48.77MP) with Int32 indices and 16 B/px working buffers.
    static let maximumLongEdge = 8192
    static let maximumPixels = 8192 * 6144

    /// App-side memory-safety downscale ceiling (kept unchanged from the 12.58MP budget).
    static let memorySafetyMaximumLongEdge = 4096
    static let memorySafetyMaximumPixels = 4096 * 3072

    static let maxEDTRowWorkers = 256

    /// Working memory bytes required on GPU:
    /// `nearestHole` (4 B/px) + `nearestFg` (4 B/px) + `entries` (8 B/px) = 16 B/px, plus `rowScratch`.
    static func requiredMemoryBytes(width: Int, height: Int) -> Int {
        let count = width * height
        let workers = min(height, maxEDTRowWorkers)
        let rowScratchBytes = workers * width * 3 * MemoryLayout<Int32>.stride
        return 16 * count + rowScratchBytes
    }

    static func makeUniforms(
        width: Int, height: Int,
        source35: Float, aperture: Float, crop: Float, circle: Float, focus: Float
    ) -> BgSeedUniforms {
        let f = source35 / crop
        let focusMM = max(focus * 1000, f * 1.5)
        let scale = crop * min(max(circle / 21.6333, 0.25), 2)
            * (f * f / (2 * aperture * (focusMM - f)))
        let diagPx = hypot(Float(width), Float(height))
        let pxPerMM = diagPx / (2 * circle)
        return BgSeedUniforms(
            width: Int32(width),
            height: Int32(height),
            numWorkers: Int32(min(height, maxEDTRowWorkers)),
            fMinDepth: f * 1.2,
            focusMM: focusMM,
            scale: scale,
            pxPerMM: pxPerMM,
            diagPx: diagPx,
            crop: crop,
            aperture: aperture
        )
    }

    /// Target pixel count per `bgSeedFill` command buffer to stay well below the GPU watchdog.
    static let targetFillPixelsPerCB = 2_000_000

    /// Encodes the column pass of the exact separable EDT on an initialized `nearest` buffer.
    static func encodeEDTColumns(
        encoder: MTLComputeCommandEncoder,
        pipelines: BgSeedPipelines,
        nearest: MTLBuffer,
        uniforms: inout BgSeedUniforms
    ) {
        let w = Int(uniforms.width)
        let uLen = MemoryLayout<BgSeedUniforms>.stride
        encoder.setComputePipelineState(pipelines.edtColumns)
        encoder.setBuffer(nearest, offset: 0, index: 0)
        encoder.setBytes(&uniforms, length: uLen, index: 1)
        let colTG = min(max(pipelines.edtColumns.threadExecutionWidth, 1), 64, max(w, 1))
        encoder.dispatchThreads(MTLSize(width: w, height: 1, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: colTG, height: 1, depth: 1))
    }

    /// Encodes one horizontal chunk of the exact EDT row pass (1 row per thread).
    static func encodeEDTRowChunk(
        encoder: MTLComputeCommandEncoder,
        pipelines: BgSeedPipelines,
        nearest: MTLBuffer,
        rowScratch: MTLBuffer,
        uniforms: inout BgSeedUniforms,
        rowOffset: Int,
        rowCount: Int
    ) {
        let uLen = MemoryLayout<BgSeedUniforms>.stride
        uniforms.rowOffset = Int32(rowOffset)
        encoder.setComputePipelineState(pipelines.edtRows)
        encoder.setBuffer(nearest, offset: 0, index: 0)
        encoder.setBuffer(rowScratch, offset: 0, index: 1)
        encoder.setBytes(&uniforms, length: uLen, index: 2)
        let rowTG = min(max(pipelines.edtRows.threadExecutionWidth, 1), 64, max(rowCount, 1))
        encoder.dispatchThreads(MTLSize(width: rowCount, height: 1, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: rowTG, height: 1, depth: 1))
    }

    /// Encodes the exact 2-pass separable EDT (columns then rows) on an initialized `nearest` buffer.
    static func encodeEDT(
        encoder: MTLComputeCommandEncoder,
        pipelines: BgSeedPipelines,
        nearest: MTLBuffer,
        rowScratch: MTLBuffer,
        uniforms: inout BgSeedUniforms
    ) {
        let h = Int(uniforms.height)
        let workers = Int(uniforms.numWorkers)
        encodeEDTColumns(encoder: encoder, pipelines: pipelines, nearest: nearest, uniforms: &uniforms)
        for rowOffset in stride(from: 0, to: h, by: workers) {
            let rowCount = min(workers, h - rowOffset)
            encodeEDTRowChunk(encoder: encoder, pipelines: pipelines, nearest: nearest, rowScratch: rowScratch, uniforms: &uniforms, rowOffset: rowOffset, rowCount: rowCount)
        }
        uniforms.rowOffset = 0
    }

    /// Test helper: runs the exact GPU separable EDT on a boolean feature array.
    static func computeNearestGPU(
        device: MTLDevice,
        queue: MTLCommandQueue,
        flags: [Bool],
        width: Int,
        height: Int
    ) throws -> [Int32] {
        let pipelines = try BgSeedPipelines.shared(for: device)
        let count = width * height
        var initData = [Int32](repeating: -1, count: count)
        for y in 0..<height {
            for x in 0..<width {
                if flags[y * width + x] {
                    initData[y * width + x] = Int32(y)
                }
            }
        }
        let workers = min(height, maxEDTRowWorkers)
        guard let nearestBuf = device.makeBuffer(bytes: &initData, length: count * MemoryLayout<Int32>.stride, options: .storageModeShared),
              let rowScratch = device.makeBuffer(length: workers * width * 3 * MemoryLayout<Int32>.stride, options: .storageModePrivate),
              let cb = queue.makeCommandBuffer(),
              let enc = cb.makeComputeCommandEncoder() else {
            throw BokehError.textureAllocationFailed("BgSeedBand EDT test buffers")
        }
        var u = makeUniforms(width: width, height: height, source35: 24, aperture: 1.8, crop: 1, circle: 21.6333, focus: 2)
        encodeEDT(encoder: enc, pipelines: pipelines, nearest: nearestBuf, rowScratch: rowScratch, uniforms: &u)
        enc.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        guard cb.status == .completed else {
            throw BokehError.pipelineCreationFailed("BgSeedBand EDT test execution failed")
        }
        let ptr = nearestBuf.contents().assumingMemoryBound(to: Int32.self)
        return Array(UnsafeBufferPointer(start: ptr, count: count))
    }

    /// Test helper: runs the full GPU `BgSeedBand` fill pipeline on in-memory seed samples.
    static func computeEntriesGPU(
        device: MTLDevice,
        queue: MTLCommandQueue,
        samples: [SIMD4<Float16>],
        width: Int,
        height: Int,
        source35: Float,
        aperture: Float,
        crop: Float,
        circle: Float,
        focus: Float
    ) throws -> (entries: [SIMD4<Float16>], count: Int) {
        let pipelines = try BgSeedPipelines.shared(for: device)
        let count = width * height
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: width, height: height, mipmapped: false)
        desc.usage = [.shaderRead, .shaderWrite]
        desc.storageMode = .shared
        guard let bgCD = device.makeTexture(descriptor: desc),
              let cocDepth = device.makeTexture(descriptor: desc) else {
            throw BokehError.textureAllocationFailed("BgSeedBand test textures")
        }
        var bgData = [SIMD4<Float16>](repeating: .zero, count: count)
        var cdData = [SIMD4<Float16>](repeating: .zero, count: count)
        for i in 0..<count {
            cdData[i] = SIMD4(samples[i].x, samples[i].y, 0, 0)
            bgData[i] = SIMD4(0, 0, samples[i].z, 0)
        }
        let region = MTLRegionMake2D(0, 0, width, height)
        let bpr = width * MemoryLayout<SIMD4<Float16>>.stride
        bgData.withUnsafeBytes { bgCD.replace(region: region, mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: bpr) }
        cdData.withUnsafeBytes { cocDepth.replace(region: region, mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: bpr) }

        let workers = min(height, maxEDTRowWorkers)
        guard let nearestHole = device.makeBuffer(length: count * MemoryLayout<Int32>.stride, options: .storageModePrivate),
              let nearestFg = device.makeBuffer(length: count * MemoryLayout<Int32>.stride, options: .storageModePrivate),
              let rowScratch = device.makeBuffer(length: workers * width * 3 * MemoryLayout<Int32>.stride, options: .storageModePrivate),
              let statsBuf = device.makeBuffer(length: 16, options: .storageModeShared),
              let countBuf = device.makeBuffer(length: 4, options: .storageModeShared),
              let entriesBuf = device.makeBuffer(length: count * MemoryLayout<SIMD4<Float16>>.stride, options: .storageModeShared),
              let cb = queue.makeCommandBuffer(),
              let enc = cb.makeComputeCommandEncoder() else {
            throw BokehError.textureAllocationFailed("BgSeedBand test buffers")
        }
        memset(statsBuf.contents(), 0, 16)
        memset(countBuf.contents(), 0, 4)

        var u = makeUniforms(width: width, height: height, source35: source35, aperture: aperture, crop: crop, circle: circle, focus: focus)
        let uLen = MemoryLayout<BgSeedUniforms>.stride
        let grid = MTLSize(width: width, height: height, depth: 1)
        let threads = MTLSize(width: 16, height: 16, depth: 1)

        enc.setComputePipelineState(pipelines.initFlags)
        enc.setTexture(bgCD, index: 0)
        enc.setTexture(cocDepth, index: 1)
        enc.setBuffer(nearestHole, offset: 0, index: 0)
        enc.setBuffer(nearestFg, offset: 0, index: 1)
        enc.setBuffer(statsBuf, offset: 0, index: 2)
        enc.setBytes(&u, length: uLen, index: 3)
        enc.dispatchThreads(grid, threadsPerThreadgroup: threads)

        encodeEDT(encoder: enc, pipelines: pipelines, nearest: nearestHole, rowScratch: rowScratch, uniforms: &u)
        encodeEDT(encoder: enc, pipelines: pipelines, nearest: nearestFg, rowScratch: rowScratch, uniforms: &u)

        enc.setComputePipelineState(pipelines.fill)
        enc.setTexture(bgCD, index: 0)
        enc.setTexture(cocDepth, index: 1)
        enc.setBuffer(nearestHole, offset: 0, index: 0)
        enc.setBuffer(nearestFg, offset: 0, index: 1)
        enc.setBuffer(statsBuf, offset: 0, index: 2)
        enc.setBuffer(entriesBuf, offset: 0, index: 3)
        enc.setBuffer(countBuf, offset: 0, index: 4)
        enc.setBytes(&u, length: uLen, index: 5)
        enc.dispatchThreads(grid, threadsPerThreadgroup: threads)

        enc.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        guard cb.status == .completed else {
            throw BokehError.pipelineCreationFailed("BgSeedBand fill test execution failed")
        }
        let ptr = entriesBuf.contents().assumingMemoryBound(to: SIMD4<Float16>.self)
        let n = Int(countBuf.contents().load(as: UInt32.self))
        return (Array(UnsafeBufferPointer(start: ptr, count: count)), n)
    }
}

extension OpticalBokehRenderer {
    /// Returns the reduced long edge for app-side memory-safety exports (4096 / 12.58MP ceiling unchanged).
    public static func edgeBandExportLongEdge(width: Int, height: Int) -> Int? {
        guard width > 0, height > 0 else { return nil }
        let long = Double(max(width, height))
        let pixels = Double(width) * Double(height)
        let scale = min(1, Double(BgSeedBand.memorySafetyMaximumLongEdge) / long,
                        sqrt(Double(BgSeedBand.memorySafetyMaximumPixels) / pixels))
        return scale < 1 ? Int((long * scale).rounded(.down)) : nil
    }

    func prepareBgSeedBand(
        encSlot: ComputeEncoderSlot, work: FrameResources, focusBuffer: MTLBuffer,
        uniforms: BokehUniforms, commandBuffer: () -> MTLCommandBuffer,
        split: () throws -> Void, committed: () -> MTLCommandBuffer?, band: inout BgSeedBand?,
        timings: inout [BgSeedCommandBufferTiming]
    ) throws {
        guard encSlot.current != nil else {
            throw BokehError.pipelineCreationFailed("BgSeedBand missing encoder")
        }
        let width = work.cocDepth.width
        let height = work.cocDepth.height
        let count = width * height
        guard max(width, height) <= BgSeedBand.maximumLongEdge,
              count <= BgSeedBand.maximumPixels else {
            throw BokehError.edgeBandDimensions(width: width, height: height)
        }
        #if os(iOS)
        let available = os_proc_available_memory()
        let required = BgSeedBand.requiredMemoryBytes(width: width, height: height)
        if available > 0, available < required {
            throw BokehError.edgeBandMemory(required: required, available: available)
        }
        #endif

        let pipelines = try BgSeedPipelines.shared(for: device)
        let intStride = MemoryLayout<Int32>.stride
        let entryStride = MemoryLayout<SIMD4<Float16>>.stride
        let workers = min(height, BgSeedBand.maxEDTRowWorkers)
        guard let nearestHole = device.makeBuffer(length: count * intStride, options: .storageModePrivate),
              let nearestFg = device.makeBuffer(length: count * intStride, options: .storageModePrivate),
              let rowScratch = device.makeBuffer(length: workers * width * 3 * intStride, options: .storageModePrivate),
              let statsBuf = device.makeBuffer(length: 16, options: .storageModeShared),
              let countBuf = device.makeBuffer(length: 4, options: .storageModeShared),
              let entries = device.makeBuffer(length: count * entryStride, options: .storageModePrivate) else {
            throw BokehError.textureAllocationFailed("BgSeedBand GPU buffers")
        }
        memset(statsBuf.contents(), 0, 16)
        memset(countBuf.contents(), 0, 4)

        // Wait for the preceding pass to publish `focusMetersBuffer` on CPU before building uniforms.
        encSlot.end()
        try split()
        let focusSubmitted = committed()
        focusSubmitted?.waitUntilCompleted()
        guard focusSubmitted?.status == .completed,
              let seedEncoder = commandBuffer().makeComputeCommandEncoder() else {
            throw BokehError.pipelineCreationFailed("BgSeedBand focus readback: status \(focusSubmitted.map { String($0.status.rawValue) } ?? "nil") \(focusSubmitted?.error?.localizedDescription ?? "no error")")
        }
        encSlot.replace(with: seedEncoder)

        let focus = focusBuffer.contents().load(as: Float.self)
        var u = BgSeedBand.makeUniforms(
            width: width, height: height,
            source35: uniforms.sourceFocalLengthMM, aperture: uniforms.sourceFNumber,
            crop: uniforms.sourceSensorCropFactor, circle: uniforms.imageCircleRadiusMM, focus: focus
        )
        let uLen = MemoryLayout<BgSeedUniforms>.stride
        let grid = MTLSize(width: width, height: height, depth: 1)
        let threads = MTLSize(width: 16, height: 16, depth: 1)

        var submittedCBs: [(label: String, buffer: MTLCommandBuffer)] = []
        func commitAndContinue(label: String) throws -> MTLComputeCommandEncoder {
            commandBuffer().label = label
            encSlot.end()
            try split()
            if let cb = committed() {
                submittedCBs.append((label: label, buffer: cb))
            }
            guard let next = commandBuffer().makeComputeCommandEncoder() else {
                throw BokehError.pipelineCreationFailed("BgSeedBand missing continuation encoder after \(label)")
            }
            encSlot.replace(with: next)
            return next
        }

        seedEncoder.setComputePipelineState(pipelines.initFlags)
        seedEncoder.setTexture(work.cleanBgCD[0], index: 0)
        seedEncoder.setTexture(work.cocDepth, index: 1)
        seedEncoder.setBuffer(nearestHole, offset: 0, index: 0)
        seedEncoder.setBuffer(nearestFg, offset: 0, index: 1)
        seedEncoder.setBuffer(statsBuf, offset: 0, index: 2)
        seedEncoder.setBytes(&u, length: uLen, index: 3)
        seedEncoder.dispatchThreads(grid, threadsPerThreadgroup: threads)

        var lastLabel = "initFlags"
        for (kind, nearest) in [("hole", nearestHole), ("fg", nearestFg)] {
            var enc = try commitAndContinue(label: lastLabel)
            BgSeedBand.encodeEDTColumns(encoder: enc, pipelines: pipelines, nearest: nearest, uniforms: &u)
            lastLabel = "edtColumns \(kind)"
            var chunkIndex = 0
            for rowOffset in stride(from: 0, to: height, by: workers) {
                let rowCount = min(workers, height - rowOffset)
                enc = try commitAndContinue(label: lastLabel)
                BgSeedBand.encodeEDTRowChunk(encoder: enc, pipelines: pipelines, nearest: nearest, rowScratch: rowScratch, uniforms: &u, rowOffset: rowOffset, rowCount: rowCount)
                lastLabel = "edtRows \(kind)[\(chunkIndex)] y=\(rowOffset)..<\(rowOffset + rowCount)"
                chunkIndex += 1
            }
        }

        let stripRows = max(16, (BgSeedBand.targetFillPixelsPerCB / max(width, 1)) & ~15)
        var stripIndex = 0
        for rowOffset in stride(from: 0, to: height, by: stripRows) {
            let rowCount = min(stripRows, height - rowOffset)
            let enc = try commitAndContinue(label: lastLabel)
            u.rowOffset = Int32(rowOffset)
            enc.setComputePipelineState(pipelines.fill)
            enc.setTexture(work.cleanBgCD[0], index: 0)
            enc.setTexture(work.cocDepth, index: 1)
            enc.setBuffer(nearestHole, offset: 0, index: 0)
            enc.setBuffer(nearestFg, offset: 0, index: 1)
            enc.setBuffer(statsBuf, offset: 0, index: 2)
            enc.setBuffer(entries, offset: 0, index: 3)
            enc.setBuffer(countBuf, offset: 0, index: 4)
            enc.setBytes(&u, length: uLen, index: 5)
            enc.dispatchThreads(MTLSize(width: width, height: rowCount, depth: 1), threadsPerThreadgroup: threads)
            lastLabel = "fill[\(stripIndex)] y=\(rowOffset)..<\(rowOffset + rowCount)"
            stripIndex += 1
        }

        let maskEnc = try commitAndContinue(label: lastLabel)
        maskEnc.setComputePipelineState(bgSeedMaskPipeline)
        maskEnc.setTexture(work.cleanBgCD[0], index: 0)
        maskEnc.setTexture(work.cleanBgRGB[0], index: 1)
        maskEnc.setBuffer(entries, offset: 0, index: 0)
        maskEnc.dispatchThreads(grid, threadsPerThreadgroup: threads)
        lastLabel = "mask"

        commandBuffer().label = lastLabel
        encSlot.end()
        try split()
        if let finalCB = committed() {
            submittedCBs.append((label: lastLabel, buffer: finalCB))
            finalCB.waitUntilCompleted()
        }
        if let failed = submittedCBs.first(where: { $0.buffer.status != .completed }) {
            throw BokehError.pipelineCreationFailed("BgSeedBand readback [\(failed.label)]: status \(failed.buffer.status.rawValue) \(failed.buffer.error?.localizedDescription ?? "no error")")
        }
        timings = submittedCBs.map { item in
            let start = item.buffer.gpuStartTime
            let end = item.buffer.gpuEndTime
            let ms = (end > start) ? (end - start) * 1000.0 : 0.0
            return BgSeedCommandBufferTiming(label: item.label, gpuMilliseconds: ms)
        }
        guard !submittedCBs.isEmpty,
              let continuation = commandBuffer().makeComputeCommandEncoder() else {
            throw BokehError.pipelineCreationFailed("BgSeedBand readback: status nil no error")
        }
        encSlot.replace(with: continuation)

        let n = Int(countBuf.contents().load(as: UInt32.self))
        if n > 0 {
            band = BgSeedBand(entries: entries, count: n)
        }
    }
}
