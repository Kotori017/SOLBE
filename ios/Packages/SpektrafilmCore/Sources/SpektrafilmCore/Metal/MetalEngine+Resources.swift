import Accelerate
import Foundation
import Metal
import simd

extension MetalEngine {
    // MARK: - Metal Resource & Dispatch Utilities

    internal func makeTexture2D(
        width: Int,
        height: Int,
        format: MTLPixelFormat,
        storageMode: MTLStorageMode = .private
    ) throws -> MTLTexture {
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: format,
            width: width,
            height: height,
            mipmapped: false
        )
        desc.usage = [.shaderRead, .shaderWrite]
        desc.storageMode = storageMode
        guard let tex = device.makeTexture(descriptor: desc) else {
            throw MetalEngineError.textureAllocationFailed(width, height)
        }
        return tex
    }

    internal func uploadLUT3DTexture(data: [Double], steps: Int) throws -> MTLTexture {
        let count = steps * steps * steps
        var rgba = [Float](repeating: 1.0, count: count * 4)
        for idx in 0..<count {
            let s = idx * 3
            let d = idx * 4
            rgba[d] = Float(data[s])
            rgba[d + 1] = Float(data[s + 1])
            rgba[d + 2] = Float(data[s + 2])
        }
        let desc = MTLTextureDescriptor()
        desc.textureType = .type3D
        desc.pixelFormat = .rgba32Float
        desc.width = steps
        desc.height = steps
        desc.depth = steps
        desc.usage = [.shaderRead]
        desc.storageMode = .shared
        guard let tex = device.makeTexture(descriptor: desc) else {
            throw MetalEngineError.textureAllocationFailed(steps, steps)
        }
        rgba.withUnsafeBytes { ptr in
            tex.replace(
                region: MTLRegionMake3D(0, 0, 0, steps, steps, steps),
                mipmapLevel: 0,
                slice: 0,
                withBytes: ptr.baseAddress!,
                bytesPerRow: steps * 4 * MemoryLayout<Float>.stride,
                bytesPerImage: steps * steps * 4 * MemoryLayout<Float>.stride
            )
        }
        return tex
    }

    internal func uploadRGBBuffer(
        _ floats: [Float],
        to texture: MTLTexture,
        width: Int,
        height: Int,
        batch: CommandBatch
    ) throws {
        let byteCount = floats.count * MemoryLayout<Float>.stride
        guard let staging = device.makeBuffer(bytes: floats, length: byteCount, options: .storageModeShared) else {
            throw MetalEngineError.bufferAllocationFailed(byteCount)
        }
        batch.retain(staging)
        var dims = DimensionsParamsGPU(width: UInt32(width), height: UInt32(height))
        let pso = try pipeline(named: "pack_rgb_to_rgba32f")
        try batch.encodeCompute { enc in
            enc.setComputePipelineState(pso)
            enc.setBuffer(staging, offset: 0, index: 0)
            enc.setTexture(texture, index: 0)
            enc.setBytes(&dims, length: MemoryLayout<DimensionsParamsGPU>.stride, index: 1)
            dispatch2D(enc, pipeline: pso, width: width, height: height)
        }
    }

    /// Encodes the RGBA -> RGB unpack, flushes, and returns the shared staging buffer holding
    /// `width * height * 3` floats. The caller copies out once (after releasing textures).
    internal func downloadRGBBuffer(
        from texture: MTLTexture,
        width: Int,
        height: Int,
        batch: CommandBatch
    ) throws -> MTLBuffer {
        let byteCount = width * height * 3 * MemoryLayout<Float>.stride
        guard let staging = device.makeBuffer(length: byteCount, options: .storageModeShared) else {
            throw MetalEngineError.bufferAllocationFailed(byteCount)
        }
        batch.retain(staging)
        var dims = DimensionsParamsGPU(width: UInt32(width), height: UInt32(height))
        let pso = try pipeline(named: "unpack_rgba32f_to_rgb")
        try batch.encodeCompute { enc in
            enc.setComputePipelineState(pso)
            enc.setTexture(texture, index: 0)
            enc.setBuffer(staging, offset: 0, index: 1)
            enc.setBytes(&dims, length: MemoryLayout<DimensionsParamsGPU>.stride, index: 2)
            dispatch2D(enc, pipeline: pso, width: width, height: height)
        }
        try batch.flush()
        return staging
    }

    internal func copyTexture(src: MTLTexture, dst: MTLTexture, batch: CommandBatch) throws {
        if src.pixelFormat == dst.pixelFormat {
            try batch.encodeBlit { blit in
                blit.copy(
                    from: src,
                    sourceSlice: 0,
                    sourceLevel: 0,
                    sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                    sourceSize: MTLSize(width: src.width, height: src.height, depth: 1),
                    to: dst,
                    destinationSlice: 0,
                    destinationLevel: 0,
                    destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0)
                )
            }
            return
        }
        var dims = DimensionsParamsGPU(width: UInt32(dst.width), height: UInt32(dst.height))
        let pso = try pipeline(named: "copy_texture_rgba")
        try batch.encodeCompute { enc in
            enc.setComputePipelineState(pso)
            enc.setTexture(src, index: 0)
            enc.setTexture(dst, index: 1)
            enc.setBytes(&dims, length: MemoryLayout<DimensionsParamsGPU>.stride, index: 0)
            dispatch2D(enc, pipeline: pso, width: dst.width, height: dst.height)
        }
    }

    internal func reduceMaxRGB(
        tex: MTLTexture,
        width: Int,
        height: Int,
        batch: CommandBatch
    ) throws -> Double {
        let pso = try pipeline(named: "reduce_max_rgb")
        let tgW = 16
        let tgH = 16
        let nGroupsX = (width + tgW - 1) / tgW
        let nGroupsY = (height + tgH - 1) / tgH
        let totalGroups = nGroupsX * nGroupsY
        let byteLen = totalGroups * MemoryLayout<Float>.stride
        guard let outBuf = device.makeBuffer(length: byteLen, options: .storageModeShared) else {
            throw MetalEngineError.bufferAllocationFailed(byteLen)
        }
        batch.retain(outBuf)

        try batch.encodeCompute { enc in
            enc.setComputePipelineState(pso)
            enc.setTexture(tex, index: 0)
            enc.setBuffer(outBuf, offset: 0, index: 0)
            enc.dispatchThreadgroups(
                MTLSize(width: nGroupsX, height: nGroupsY, depth: 1),
                threadsPerThreadgroup: MTLSize(width: tgW, height: tgH, depth: 1)
            )
        }
        // Flush so CPU can read the reduction result
        try batch.flush()

        let ptr = outBuf.contents().bindMemory(to: Float.self, capacity: totalGroups)
        var maxVal: Float = 0.0
        if totalGroups > 0 {
            vDSP_maxv(ptr, 1, &maxVal, vDSP_Length(totalGroups))
            if maxVal < 0.0 { maxVal = 0.0 }
        }
        return Double(maxVal)
    }

    internal func dispatch2D(
        _ enc: MTLComputeCommandEncoder,
        pipeline: MTLComputePipelineState,
        width: Int,
        height: Int
    ) {
        let w = min(32, max(pipeline.threadExecutionWidth, 1))
        let h = max(1, min(8, pipeline.maxTotalThreadsPerThreadgroup / w))
        let tgSize = MTLSize(width: w, height: h, depth: 1)
        let groups = MTLSize(
            width: (width + w - 1) / w,
            height: (height + h - 1) / h,
            depth: 1
        )
        enc.dispatchThreadgroups(groups, threadsPerThreadgroup: tgSize)
    }

    internal func cctfCode(for colorSpace: String) -> UInt32 {
        switch colorSpace {
        case "ACES2065-1", "ACEScg": return 0
        case "sRGB", "Display P3": return 1
        case "ProPhoto RGB": return 2
        case "ITU-R BT.2020": return 3
        default: return 1
        }
    }

    internal func makeAutoExposureProxy(texture: MTLTexture, maxSize: Int) throws -> DoubleImage {
        let w = texture.width
        let h = texture.height
        let maxDim = max(w, h)
        let scale = maxDim <= maxSize ? 1.0 : Double(maxSize) / Double(maxDim)
        let newW = max(1, Int((Double(w) * scale).rounded()))
        let newH = max(1, Int((Double(h) * scale).rounded()))
        let count = newW * newH * 3
        let byteLen = count * MemoryLayout<Float>.stride
        guard let dstBuf = device.makeBuffer(length: byteLen, options: .storageModeShared) else {
            throw MetalEngineError.bufferAllocationFailed(byteLen)
        }
        let batch = CommandBatch(commandQueue: commandQueue)
        var params = AutoExposureProxyParamsGPU(
            srcWidth: UInt32(w),
            srcHeight: UInt32(h),
            dstWidth: UInt32(newW),
            dstHeight: UInt32(newH),
            scale: Float(scale)
        )
        let pso = try pipeline(named: "sample_autoexposure_proxy")
        try batch.encodeCompute { enc in
            enc.setComputePipelineState(pso)
            enc.setTexture(texture, index: 0)
            enc.setBuffer(dstBuf, offset: 0, index: 0)
            enc.setBytes(&params, length: MemoryLayout<AutoExposureProxyParamsGPU>.stride, index: 1)
            dispatch2D(enc, pipeline: pso, width: newW, height: newH)
        }
        try batch.flush()
        let src = dstBuf.contents().bindMemory(to: Float.self, capacity: count)
        var out = [Double](repeating: 0.0, count: count)
        for i in 0..<count {
            out[i] = Double(src[i])
        }
        return DoubleImage(width: newW, height: newH, channels: 3, data: out)
    }
}
