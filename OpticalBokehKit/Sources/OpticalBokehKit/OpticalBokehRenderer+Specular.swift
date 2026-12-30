import Foundation
@preconcurrency import Metal
import simd

extension OpticalBokehRenderer {
    internal func encodeClearSpecularState(
        enc: MTLComputeCommandEncoder,
        work: FrameResources,
        spec: FrameResources.SpecularBuffers
    ) {
        var numSpecTiles = UInt32(max(work.specTileW * work.specTileH, 1))
        enc.setComputePipelineState(clearSpecularStatePipeline)
        enc.setBuffer(spec.specCount, offset: 0, index: 0)
        enc.setBuffer(spec.tileSpecCount, offset: 0, index: 1)
        enc.setBytes(&numSpecTiles, length: 4, index: 2)
        enc.dispatchThreads(
            MTLSize(width: Int(numSpecTiles), height: 1, depth: 1),
            threadsPerThreadgroup: MTLSize(width: min(Int(numSpecTiles), 256), height: 1, depth: 1)
        )
    }

    internal func encodeEstimateSpecularThreshold(
        enc: MTLComputeCommandEncoder,
        sourceTex: MTLTexture,
        cocDepthTex: MTLTexture,
        spec: FrameResources.SpecularBuffers,
        imageSize: SIMD2<UInt32>
    ) {
        var size = imageSize
        enc.setComputePipelineState(estimateSpecularThresholdPipeline)
        enc.setTexture(sourceTex, index: 0)
        enc.setTexture(cocDepthTex, index: 1)
        enc.setBuffer(spec.specParams, offset: 0, index: 0)
        enc.setBytes(&size, length: MemoryLayout<SIMD2<UInt32>>.stride, index: 1)
        enc.dispatchThreadgroups(
            MTLSize(width: 1, height: 1, depth: 1),
            threadsPerThreadgroup: MTLSize(width: 256, height: 1, depth: 1)
        )
    }

    internal func encodePrepareSpecularIndirect(
        enc: MTLComputeCommandEncoder,
        spec: FrameResources.SpecularBuffers,
        imageSize: SIMD2<UInt32>,
        scatterTg: MTLSize? = nil
    ) {
        var size = imageSize
        let resolvedTg = scatterTg ?? threadgroupSize2D(for: layeredPass.specularScatterPipeline)
        var tgSize = SIMD2<UInt32>(UInt32(max(resolvedTg.width, 1)), UInt32(max(resolvedTg.height, 1)))
        enc.setComputePipelineState(prepareSpecularIndirectPipeline)
        enc.setBuffer(spec.specCount, offset: 0, index: 0)
        enc.setBuffer(spec.specIndirect, offset: 0, index: 1)
        enc.setBytes(&size, length: MemoryLayout<SIMD2<UInt32>>.stride, index: 2)
        enc.setBytes(&tgSize, length: MemoryLayout<SIMD2<UInt32>>.stride, index: 3)
        enc.dispatchThreads(MTLSize(width: 1, height: 1, depth: 1),
                            threadsPerThreadgroup: MTLSize(width: 1, height: 1, depth: 1))
    }

    internal func encodeStripExtractedSpecular(
        enc: MTLComputeCommandEncoder,
        targetTex: MTLTexture,
        spec: FrameResources.SpecularBuffers,
        isForeground: Bool
    ) {
        var isFg: UInt32 = isForeground ? 1 : 0
        enc.setComputePipelineState(stripExtractedSpecularPipeline)
        enc.setTexture(targetTex, index: 0)
        enc.setBuffer(spec.specCount, offset: 0, index: 0)
        enc.setBuffer(spec.specList, offset: 0, index: 1)
        enc.setBytes(&isFg, length: 4, index: 2)
        enc.dispatchThreadgroups(
            indirectBuffer: spec.specIndirect,
            indirectBufferOffset: 0,
            threadsPerThreadgroup: MTLSize(width: 256, height: 1, depth: 1)
        )
    }

    internal func encodeExtractBgSpecular(
        enc: MTLComputeCommandEncoder, redrawScale: Float,
        cleanBgRGB: MTLTexture,
        cleanBgCD: MTLTexture,
        uniforms: inout BokehUniforms,
        lensPack: LensPack,
        work: FrameResources,
        spec: FrameResources.SpecularBuffers,
        focusMetersBuffer: MTLBuffer,
        width: Int,
        height: Int
    ) {
        enc.setComputePipelineState(extractBgSpecularPipeline)
        var scale = redrawScale
        enc.setBytes(&scale, length: 4, index: 8)
        enc.setTexture(cleanBgRGB, index: 0)
        enc.setTexture(cleanBgCD, index: 1)
        enc.setBytes(&uniforms, length: MemoryLayout<BokehUniforms>.stride, index: 0)
        enc.setBuffer(lensPack.defocusAxisBuffer, offset: 0, index: 1)
        enc.setBuffer(lensPack.fieldAxisBuffer, offset: 0, index: 2)
        enc.setBuffer(work.activeHalfExtents, offset: 0, index: 3)
        enc.setBuffer(spec.specCount, offset: 0, index: 4)
        enc.setBuffer(spec.specList, offset: 0, index: 5)
        enc.setBuffer(focusMetersBuffer, offset: 0, index: 6)
        enc.setBuffer(spec.specParams, offset: 0, index: 7)
        enc.dispatchThreads(MTLSize(width: width, height: height, depth: 1),
                            threadsPerThreadgroup: threadgroupSize2D(for: extractBgSpecularPipeline))
        // Pass 2 (race-free): strip extracted BG specular peaks back into cleanBgRGB
        encodePrepareSpecularIndirect(enc: enc, spec: spec, imageSize: uniforms.imageSize)
        encodeStripExtractedSpecular(enc: enc, targetTex: cleanBgRGB, spec: spec, isForeground: false)
    }

    internal func encodeExtractFgSpecular(
        enc: MTLComputeCommandEncoder,
        fgSource: MTLTexture,
        uniforms: inout BokehUniforms,
        lensPack: LensPack,
        work: FrameResources,
        spec: FrameResources.SpecularBuffers,
        focusMetersBuffer: MTLBuffer,
        layeredCoC: UInt32,
        width: Int,
        height: Int
    ) {
        var flag = layeredCoC
        enc.setComputePipelineState(extractFgSpecularPipeline)
        enc.setTexture(fgSource, index: 0)
        enc.setTexture(work.cocDepth, index: 1)
        enc.setBytes(&uniforms, length: MemoryLayout<BokehUniforms>.stride, index: 0)
        enc.setBuffer(lensPack.defocusAxisBuffer, offset: 0, index: 1)
        enc.setBuffer(lensPack.fieldAxisBuffer, offset: 0, index: 2)
        enc.setBuffer(work.activeHalfExtents, offset: 0, index: 3)
        enc.setBuffer(focusMetersBuffer, offset: 0, index: 4)
        enc.setBuffer(spec.specCount, offset: 0, index: 5)
        enc.setBuffer(spec.specList, offset: 0, index: 6)
        enc.setBytes(&flag, length: 4, index: 7)
        enc.setBuffer(spec.specParams, offset: 0, index: 8)
        enc.dispatchThreads(MTLSize(width: width, height: height, depth: 1),
                            threadsPerThreadgroup: threadgroupSize2D(for: extractFgSpecularPipeline))
        // Pass 2 (race-free): strip extracted FG specular peaks back into fgSource
        encodePrepareSpecularIndirect(enc: enc, spec: spec, imageSize: uniforms.imageSize)
        encodeStripExtractedSpecular(enc: enc, targetTex: fgSource, spec: spec, isForeground: true)
    }

    /// Packs the specular entries into per-tile lists using GPU indirect dispatch (zero work if specCount == 0).
    internal func encodeSpecularBinning(
        _ enc: MTLComputeCommandEncoder,
        spec: FrameResources.SpecularBuffers,
        grid: inout SIMD2<UInt32>
    ) {
        let entryTg = MTLSize(width: 256, height: 1, depth: 1)
        enc.setComputePipelineState(countSpecularTilesPipeline)
        enc.setBuffer(spec.specCount, offset: 0, index: 0)
        enc.setBuffer(spec.specList, offset: 0, index: 1)
        enc.setBuffer(spec.tileSpecCount, offset: 0, index: 2)
        enc.setBytes(&grid, length: MemoryLayout<SIMD2<UInt32>>.stride, index: 4)
        enc.dispatchThreadgroups(indirectBuffer: spec.specIndirect,
                                 indirectBufferOffset: 0,
                                 threadsPerThreadgroup: entryTg)

        var capacity = UInt32(spec.tileSpecIndices.length / 4)
        enc.setComputePipelineState(scanSpecularTilesPipeline)
        enc.setBuffer(spec.tileSpecCount, offset: 0, index: 0)
        enc.setBytes(&grid, length: MemoryLayout<SIMD2<UInt32>>.stride, index: 1)
        enc.setBytes(&capacity, length: 4, index: 2)
        let scanThreads = min(1024, scanSpecularTilesPipeline.maxTotalThreadsPerThreadgroup)
        enc.dispatchThreadgroups(indirectBuffer: spec.specIndirect,
                                 indirectBufferOffset: 16,
                                 threadsPerThreadgroup: MTLSize(width: scanThreads, height: 1, depth: 1))

        enc.setComputePipelineState(binSpecularToTilesPipeline)
        enc.setBuffer(spec.specCount, offset: 0, index: 0)
        enc.setBuffer(spec.specList, offset: 0, index: 1)
        enc.setBuffer(spec.tileSpecCount, offset: 0, index: 2)
        enc.setBuffer(spec.tileSpecIndices, offset: 0, index: 3)
        enc.setBytes(&grid, length: MemoryLayout<SIMD2<UInt32>>.stride, index: 4)
        enc.dispatchThreadgroups(indirectBuffer: spec.specIndirect,
                                 indirectBufferOffset: 0,
                                 threadsPerThreadgroup: entryTg)
    }
}
