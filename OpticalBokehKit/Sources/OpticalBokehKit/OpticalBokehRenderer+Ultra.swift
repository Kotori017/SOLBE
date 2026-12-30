import Foundation
@preconcurrency import Metal
import simd

extension OpticalBokehRenderer {
    /// Runs Pull-Push hole filling over `(rgbPyramid, cdPyramid)` (with optional `fgBounds` / indirect dispatch).
    internal func encodePullPush(
        enc: MTLComputeCommandEncoder,
        rgbPyramid: [MTLTexture],
        cdPyramid: [MTLTexture],
        uniforms: inout BokehUniforms,
        fgBounds: MTLBuffer? = nil,
        layerIndex: UInt32 = 0,
        indirectBuffer: MTLBuffer? = nil,
        indirectBaseOffset: Int = 0
    ) {
        let pyCount = rgbPyramid.count
        guard pyCount >= 2 else { return }

        let pullTG = threadgroupSize2D(for: pullCleanBgPipeline)
        let pushTG = threadgroupSize2D(for: fgFillPushPipeline)
        let sharedLevelTGW = min(pullTG.width, pushTG.width)
        let sharedLevelTGH = min(pullTG.height, pushTG.height)

        // Pull: L=0 -> L=pyCount-1
        enc.setComputePipelineState(pullCleanBgPipeline)
        for lvl in 0..<(pyCount - 1) {
            let dstTex = rgbPyramid[lvl + 1]
            enc.setTexture(rgbPyramid[lvl], index: 0)
            enc.setTexture(cdPyramid[lvl], index: 1)
            enc.setTexture(dstTex, index: 2)
            enc.setTexture(cdPyramid[lvl + 1], index: 3)
            if let indirectBuffer {
                let tg = MTLSize(width: min(dstTex.width, sharedLevelTGW),
                                 height: min(dstTex.height, sharedLevelTGH),
                                 depth: 1)
                let slotOffset = indirectBaseOffset + (lvl + 1) * 16
                enc.dispatchThreadgroups(indirectBuffer: indirectBuffer,
                                         indirectBufferOffset: slotOffset,
                                         threadsPerThreadgroup: tg)
            } else {
                let tg = threadgroupSize2D(for: pullCleanBgPipeline,
                                           preferredWidth: min(dstTex.width, 16),
                                           preferredHeight: min(dstTex.height, 16))
                enc.dispatchThreads(MTLSize(width: dstTex.width, height: dstTex.height, depth: 1),
                                    threadsPerThreadgroup: tg)
            }
        }

        // Top normalize/fill (<= 8x8 single threadgroup)
        let topRGB = rgbPyramid[pyCount - 1]
        let topCD = cdPyramid[pyCount - 1]
        let topTG = MTLSize(width: min(topRGB.width, 8), height: min(topRGB.height, 8), depth: 1)
        if let fgBounds {
            var layer = layerIndex
            enc.setComputePipelineState(fgFillTopPipeline)
            enc.setTexture(topRGB, index: 0)
            enc.setTexture(topCD, index: 1)
            enc.setBytes(&uniforms, length: MemoryLayout<BokehUniforms>.stride, index: 0)
            enc.setBuffer(fgBounds, offset: 0, index: 1)
            enc.setBytes(&layer, length: 4, index: 2)
            if let indirectBuffer {
                enc.dispatchThreadgroups(indirectBuffer: indirectBuffer,
                                         indirectBufferOffset: indirectBaseOffset + 12 * 16,
                                         threadsPerThreadgroup: topTG)
            } else {
                enc.dispatchThreads(MTLSize(width: topRGB.width, height: topRGB.height, depth: 1),
                                    threadsPerThreadgroup: topTG)
            }

            // Push (FG): L=pyCount-2 down to 0
            enc.setComputePipelineState(fgFillPushPipeline)
            for lvl in stride(from: pyCount - 2, through: 0, by: -1) {
                let fineRGB = rgbPyramid[lvl]
                enc.setTexture(rgbPyramid[lvl + 1], index: 0)
                enc.setTexture(cdPyramid[lvl + 1], index: 1)
                enc.setTexture(fineRGB, index: 2)
                enc.setTexture(cdPyramid[lvl], index: 3)
                enc.setBytes(&uniforms, length: MemoryLayout<BokehUniforms>.stride, index: 0)
                enc.setBuffer(fgBounds, offset: 0, index: 1)
                enc.setBytes(&layer, length: 4, index: 2)
                if let indirectBuffer {
                    let tg = MTLSize(width: min(fineRGB.width, sharedLevelTGW),
                                     height: min(fineRGB.height, sharedLevelTGH),
                                     depth: 1)
                    enc.dispatchThreadgroups(indirectBuffer: indirectBuffer,
                                             indirectBufferOffset: indirectBaseOffset + lvl * 16,
                                             threadsPerThreadgroup: tg)
                } else {
                    let tg = threadgroupSize2D(for: fgFillPushPipeline,
                                               preferredWidth: min(fineRGB.width, 16),
                                               preferredHeight: min(fineRGB.height, 16))
                    enc.dispatchThreads(MTLSize(width: fineRGB.width, height: fineRGB.height, depth: 1),
                                        threadsPerThreadgroup: tg)
                }
            }
        } else {
            enc.setComputePipelineState(fillTopCleanBgPipeline)
            enc.setTexture(topRGB, index: 0)
            enc.setTexture(topCD, index: 1)
            enc.dispatchThreads(MTLSize(width: topRGB.width, height: topRGB.height, depth: 1),
                                threadsPerThreadgroup: topTG)

            // Push (BG): L=pyCount-2 down to 0
            enc.setComputePipelineState(pushCleanBgPipeline)
            for lvl in stride(from: pyCount - 2, through: 0, by: -1) {
                let fineRGB = rgbPyramid[lvl]
                enc.setTexture(rgbPyramid[lvl + 1], index: 0)
                enc.setTexture(cdPyramid[lvl + 1], index: 1)
                enc.setTexture(fineRGB, index: 2)
                enc.setTexture(cdPyramid[lvl], index: 3)
                let tg = threadgroupSize2D(for: pushCleanBgPipeline,
                                           preferredWidth: min(fineRGB.width, 16),
                                           preferredHeight: min(fineRGB.height, 16))
                enc.dispatchThreads(MTLSize(width: fineRGB.width, height: fineRGB.height, depth: 1),
                                    threadsPerThreadgroup: tg)
            }
        }
    }

    internal func encodeTileExtentDilation(
        enc: MTLComputeCommandEncoder,
        work: FrameResources,
        uniforms: inout BokehUniforms,
        lensPack: LensPack,
        focusMetersBuffer: MTLBuffer
    ) {
        let tgTile = MTLSize(width: 8, height: 8, depth: 1)
        let tileGrid = MTLSize(width: work.tileW, height: work.tileH, depth: 1)

        enc.setComputePipelineState(tileReducePipeline)
        enc.setTexture(work.cocDepth, index: 0)
        enc.setTexture(work.tileRaw, index: 1)
        enc.setBytes(&uniforms, length: MemoryLayout<BokehUniforms>.stride, index: 0)
        enc.setBuffer(lensPack.defocusAxisBuffer, offset: 0, index: 1)
        enc.setBuffer(lensPack.fieldAxisBuffer, offset: 0, index: 2)
        enc.setBuffer(work.activeHalfExtents, offset: 0, index: 3)
        enc.setBuffer(focusMetersBuffer, offset: 0, index: 4)
        enc.dispatchThreads(tileGrid, threadsPerThreadgroup: tgTile)

        enc.setComputePipelineState(tileDilateHPipeline)
        enc.setTexture(work.tileRaw, index: 0)
        enc.setTexture(work.tileDilatedH, index: 1)
        enc.setBytes(&uniforms, length: MemoryLayout<BokehUniforms>.stride, index: 0)
        enc.dispatchThreads(tileGrid, threadsPerThreadgroup: tgTile)

        enc.setComputePipelineState(tileDilateVPipeline)
        enc.setTexture(work.tileDilatedH, index: 0)
        enc.setTexture(work.tileDilated, index: 1)
        enc.setBytes(&uniforms, length: MemoryLayout<BokehUniforms>.stride, index: 0)
        enc.dispatchThreads(tileGrid, threadsPerThreadgroup: tgTile)
    }

    internal func encodeUltraDepthAndCleanBg(
        encSlot: ComputeEncoderSlot,
        currentCommandBuffer: () -> MTLCommandBuffer,
        work: FrameResources,
        uniforms: inout BokehUniforms,
        lensPack: LensPack,
        sourceLinearTexture: MTLTexture,
        depthMetersTexture: MTLTexture,
        focusMetersBuffer: MTLBuffer,
        directionalInpainting: Bool,
        markStage: (@escaping @Sendable () -> BokehRenderStage?) -> Void,
        hasStageHandler: Bool,
        seedBand: ((ComputeEncoderSlot) throws -> Void)? = nil,
        section: ((String) throws -> MTLComputeCommandEncoder)? = nil
    ) throws {
        guard var enc = encSlot.current else {
            throw BokehError.pipelineCreationFailed("Missing MTLComputeCommandEncoder")
        }
        // Benchmark-only: ends the encoder and continues in a separately timed command buffer.
        func mark(_ label: String) throws {
            if let section {
                encSlot.end()
                let next = try section(label)
                encSlot.replace(with: next)
                enc = next
            }
        }
        let width = sourceLinearTexture.width
        let height = sourceLinearTexture.height
        let tg16 = MTLSize(width: 16, height: 16, depth: 1)
        let fullGrid = MTLSize(width: width, height: height, depth: 1)

        // Ultra Stage 2: avoid double 5x5 over-blur when depth map is already ~1:1 (e.g. Tiled 3x3).
        let depthInputForUltra: MTLTexture
        // Refinement off still runs the coarse kernel: it then writes the bilinearly upsampled model depth.
        if uniforms.bilateralStridePx >= 2 || (uniforms.depthRefineFlags & 1) != 0 {
            try mark("depth.coarseGuided")
            enc.setComputePipelineState(coarseDepthPipeline)
            enc.setTexture(sourceLinearTexture, index: 0)
            enc.setTexture(depthMetersTexture, index: 1)
            enc.setTexture(work.coarseDepth, index: 2)
            enc.setBytes(&uniforms, length: MemoryLayout<BokehUniforms>.stride, index: 0)
            enc.dispatchThreads(fullGrid, threadsPerThreadgroup: tg16)
            depthInputForUltra = work.coarseDepth
        } else {
            depthInputForUltra = depthMetersTexture
        }

        try mark("depth.fineBilateral+CoC")
        if uniforms.subtractSourceLensBlur != 0 {
            let tgTile = MTLSize(width: 8, height: 8, depth: 1)
            let tileGrid = MTLSize(width: work.tileW, height: work.tileH, depth: 1)

            enc.setComputePipelineState(buildRawDepthTileMinPipeline)
            enc.setTexture(depthInputForUltra, index: 0)
            enc.setTexture(work.tileRaw, index: 1)
            enc.setBytes(&uniforms, length: MemoryLayout<BokehUniforms>.stride, index: 0)
            enc.dispatchThreads(tileGrid, threadsPerThreadgroup: tgTile)

            enc.setComputePipelineState(dilateRawDepthTileMinHPipeline)
            enc.setTexture(work.tileRaw, index: 0)
            enc.setTexture(work.tileDilatedH, index: 1)
            enc.setBytes(&uniforms, length: MemoryLayout<BokehUniforms>.stride, index: 0)
            enc.dispatchThreads(tileGrid, threadsPerThreadgroup: tgTile)

            enc.setComputePipelineState(dilateRawDepthTileMinVPipeline)
            enc.setTexture(work.tileDilatedH, index: 0)
            enc.setTexture(work.tileDilated, index: 1)
            enc.setBytes(&uniforms, length: MemoryLayout<BokehUniforms>.stride, index: 0)
            enc.dispatchThreads(tileGrid, threadsPerThreadgroup: tgTile)
        }

        enc.setComputePipelineState(ultraRefinedDepthCoCPipeline)
        enc.setTexture(sourceLinearTexture, index: 0)
        enc.setTexture(depthInputForUltra, index: 1)
        enc.setTexture(work.cocDepth, index: 2)
        enc.setTexture(work.tileDilated, index: 3)
        enc.setBytes(&uniforms, length: MemoryLayout<BokehUniforms>.stride, index: 0)
        enc.setBuffer(focusMetersBuffer, offset: 0, index: 1)
        // Full 16x16 threadgroups even at the right / bottom edge: the kernel loads its 20x20 tile into
        // threadgroup memory assuming 256 threads (a partial edge group left part of the tile unloaded,
        // so the edge columns' depth and CoC read uninitialised memory and changed from run to run).
        enc.dispatchThreadgroups(
            MTLSize(width: (width + 15) / 16, height: (height + 15) / 16, depth: 1),
            threadsPerThreadgroup: tg16
        )

        // Pass 3A & 3B before Pull-Push init so `initCleanBackgroundLayer` can early-exit cleanly.
        try mark("tileExtentDilation")
        encodeTileExtentDilation(enc: enc, work: work, uniforms: &uniforms, lensPack: lensPack,
                                 focusMetersBuffer: focusMetersBuffer)

        if hasStageHandler {
            encSlot.end()
            markStage { .fillingHiddenBackground }
            guard let e = currentCommandBuffer().makeComputeCommandEncoder() else {
                throw BokehError.pipelineCreationFailed("Failed to create MTLComputeCommandEncoder")
            }
            encSlot.replace(with: e)
            enc = e
        }

        // Pass 2U: Pull-Push Clean Background Pyramid
        try mark("cleanBg.pullPush")
        let pyCount = work.cleanBgRGB.count
        enc.setComputePipelineState(initCleanBgPipeline)
        enc.setTexture(sourceLinearTexture, index: 0)
        enc.setTexture(work.cocDepth, index: 1)
        enc.setTexture(work.tileDilated, index: 2)
        enc.setTexture(work.cleanBgRGB[0], index: 3)
        enc.setTexture(work.cleanBgCD[0], index: 4)
        enc.setBytes(&uniforms, length: MemoryLayout<BokehUniforms>.stride, index: 0)
        enc.dispatchThreads(fullGrid, threadsPerThreadgroup: tg16)

        if uniforms.subtractSourceLensBlur != 0 {
            enc.setComputePipelineState(featherCleanBgValidityPipeline)
            enc.setTexture(work.cleanBgRGB[0], index: 0)
            enc.setTexture(work.cocDepth, index: 1)
            enc.setTexture(work.tileDilated, index: 2)
            enc.setTexture(work.cleanBgCD[0], index: 3)
            enc.setBytes(&uniforms, length: MemoryLayout<BokehUniforms>.stride, index: 0)
            enc.dispatchThreads(fullGrid, threadsPerThreadgroup: tg16)

            enc.setComputePipelineState(syncFeatheredCleanBgRGBPipeline)
            enc.setTexture(sourceLinearTexture, index: 0)
            enc.setTexture(work.cleanBgCD[0], index: 1)
            enc.setTexture(work.cleanBgRGB[0], index: 2)
            enc.setBytes(&uniforms, length: MemoryLayout<BokehUniforms>.stride, index: 0)
            enc.dispatchThreads(fullGrid, threadsPerThreadgroup: tg16)
        }

        if let seedBand {
            try seedBand(encSlot)
            guard let resumed = encSlot.current else {
                throw BokehError.pipelineCreationFailed("Missing MTLComputeCommandEncoder after seedBand")
            }
            enc = resumed
        }
        encodePullPush(enc: enc, rgbPyramid: work.cleanBgRGB, cdPyramid: work.cleanBgCD, uniforms: &uniforms)

        // Pass 2U-Dir: Structure-Aware Directional Background Inpainting (0 extra VRAM)
        if let tensorL0 = work.ultraAccum, pyCount >= 2, directionalInpainting {
            try mark("cleanBg.directionalInpaint")
            enc.setComputePipelineState(initBgStructureTensorPipeline)
            enc.setTexture(work.cleanBgRGB[0], index: 0)
            enc.setTexture(work.cleanBgCD[0], index: 1)
            enc.setTexture(tensorL0, index: 2)
            enc.dispatchThreads(fullGrid, threadsPerThreadgroup: tg16)

            enc.setComputePipelineState(pullBgTensorPipeline)
            for lvl in 0..<(pyCount - 1) {
                let srcT = (lvl == 0) ? tensorL0 : work.cleanBgRGB[lvl]
                let dstT = work.cleanBgRGB[lvl + 1]
                let tg = threadgroupSize2D(for: pullBgTensorPipeline,
                                           preferredWidth: min(dstT.width, 16),
                                           preferredHeight: min(dstT.height, 16))
                enc.setTexture(srcT, index: 0)
                enc.setTexture(dstT, index: 1)
                enc.dispatchThreads(MTLSize(width: dstT.width, height: dstT.height, depth: 1), threadsPerThreadgroup: tg)
            }

            let topT = work.cleanBgRGB[pyCount - 1]
            enc.setComputePipelineState(fillTopBgTensorPipeline)
            enc.setTexture(topT, index: 0)
            enc.dispatchThreads(
                MTLSize(width: topT.width, height: topT.height, depth: 1),
                threadsPerThreadgroup: MTLSize(width: min(topT.width, 8), height: min(topT.height, 8), depth: 1)
            )

            enc.setComputePipelineState(pushBgTensorPipeline)
            for lvl in stride(from: pyCount - 2, through: 0, by: -1) {
                let coarseT = work.cleanBgRGB[lvl + 1]
                let fineT = (lvl == 0) ? tensorL0 : work.cleanBgRGB[lvl]
                let tg = threadgroupSize2D(for: pushBgTensorPipeline,
                                           preferredWidth: min(fineT.width, 16),
                                           preferredHeight: min(fineT.height, 16))
                enc.setTexture(coarseT, index: 0)
                enc.setTexture(fineT, index: 1)
                enc.dispatchThreads(MTLSize(width: fineT.width, height: fineT.height, depth: 1), threadsPerThreadgroup: tg)
            }

            enc.setComputePipelineState(inpaintDirectionalCleanBgPipeline)
            enc.setTexture(work.cleanBgRGB[0], index: 0)
            enc.setTexture(work.cleanBgCD[0], index: 1)
            enc.setTexture(tensorL0, index: 2)
            enc.setTexture(work.bokehTemp, index: 3)
            enc.setBytes(&uniforms, length: MemoryLayout<BokehUniforms>.stride, index: 0)
            enc.dispatchThreads(fullGrid, threadsPerThreadgroup: tg16)
        }
    }
}
