@preconcurrency import Metal

// MARK: - External clean-background inpainting

extension OpticalBokehRenderer {
    func encodeExternalInpainting(
        inpainter: CleanBackgroundInpainting,
        failOnInpaintingError: Bool,
        work: FrameResources,
        sourceLinearTexture: MTLTexture,
        useLocalFill: Bool = false,
        uniforms: BokehUniforms,
        width: Int,
        height: Int,
        stageHandler: (@Sendable (BokehRenderStage) -> Void)?,
        pureLaMa: Bool = false,
        commandBuffer: () -> MTLCommandBuffer,
        splitAndWait: () throws -> Bool
    ) throws {
        let scale = min(1.0, Double(inpainter.workingLongEdge) / Double(max(width, height)))
        let ww = max(Int((Double(width) * scale).rounded()), 1)
        let wh = max(Int((Double(height) * scale).rounded()), 1)
        let dilatePx = UInt32(max(3, min(10, Int((Float(max(width, height)) / 750.0).rounded()))))
        var pu = InpaintUniforms(
            fullSize: SIMD2(UInt32(width), UInt32(height)),
            workSize: SIMD2(UInt32(ww), UInt32(wh)),
            invScale: SIMD2(Float(width) / Float(ww), Float(height) / Float(wh)),
            validThreshold: useLocalFill ? 0.50 : 0.98,
            dilatePx: useLocalFill ? 0 : dilatePx,
            localMode: useLocalFill ? 1 : 0
        )
        guard let bgraBuf = device.makeBuffer(length: ww * wh * 4, options: .storageModeShared),
              let maskBuf = device.makeBuffer(length: ww * wh, options: .storageModeShared),
              let prep = commandBuffer().makeComputeCommandEncoder() else {
            throw BokehError.textureAllocationFailed("OpticalBokeh.InpaintInput \(ww)x\(wh)")
        }
        let tg = MTLSize(width: 16, height: 16, depth: 1)
        var uCopy = uniforms
        prep.label = "OpticalBokehKit.PrepareInpaint"
        prep.setComputePipelineState(prepareInpaintPipeline)
        prep.setTexture(sourceLinearTexture, index: 0)
        prep.setTexture(work.cleanBgCD[0], index: 1)
        prep.setTexture(work.tileDilated, index: 2)
        prep.setBuffer(bgraBuf, offset: 0, index: 0)
        prep.setBuffer(maskBuf, offset: 0, index: 1)
        prep.setBytes(&pu, length: MemoryLayout<InpaintUniforms>.stride, index: 2)
        prep.setBytes(&uCopy, length: MemoryLayout<BokehUniforms>.stride, index: 3)
        prep.dispatchThreads(MTLSize(width: ww, height: wh, depth: 1), threadsPerThreadgroup: tg)
        prep.endEncoding()
        guard try splitAndWait() else {
            if failOnInpaintingError { throw InpaintingError.prediction("Failed to prepare the background mask") }
            return
        }

        let mask = Array(UnsafeBufferPointer(start: maskBuf.contents().assumingMemoryBound(to: UInt8.self), count: ww * wh))
        guard mask.contains(255) else {
            lastInpaintingError = nil
            return
        }
        try Task.checkCancellation()
        let bgra = Array(UnsafeBufferPointer(start: bgraBuf.contents().assumingMemoryBound(to: UInt8.self), count: ww * wh * 4))
        stageHandler?(.inpaintingHiddenBackground)
        let filled: [UInt8]
        do {
            filled = try inpainter.inpaint(bgra: bgra, mask: mask, width: ww, height: wh)
            guard filled.count == ww * wh * 4 else {
                throw InpaintingError.prediction("returned \(filled.count) bytes, expected \(ww * wh * 4)")
            }
        } catch {
            if failOnInpaintingError { throw error }
            lastInpaintingError = error   // keep the built-in fill
            return
        }
        lastInpaintingError = nil

        let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm_srgb, width: ww, height: wh, mipmapped: false)
        td.usage = [.shaderRead]
        td.storageMode = .shared
        guard let fillTex = device.makeTexture(descriptor: td),
              let comp = commandBuffer().makeComputeCommandEncoder() else {
            throw BokehError.textureAllocationFailed("OpticalBokeh.InpaintFill \(ww)x\(wh)")
        }
        filled.withUnsafeBytes {
            fillTex.replace(region: MTLRegionMake2D(0, 0, ww, wh), mipmapLevel: 0,
                            withBytes: $0.baseAddress!, bytesPerRow: ww * 4)
        }
        if pureLaMa && !useLocalFill { pu.localMode = 2 }
        comp.label = "OpticalBokehKit.CompositeInpaint"
        comp.setComputePipelineState(compositeInpaintPipeline)
        comp.setTexture(work.cleanBgCD[0], index: 0)
        comp.setTexture(fillTex, index: 1)
        comp.setTexture(work.cleanBgRGB[0], index: 2)
        comp.setTexture(work.tileDilated, index: 3)
        comp.setTexture(sourceLinearTexture, index: 4)
        comp.setBytes(&pu, length: MemoryLayout<InpaintUniforms>.stride, index: 0)
        comp.setBytes(&uCopy, length: MemoryLayout<BokehUniforms>.stride, index: 1)
        comp.dispatchThreads(MTLSize(width: width, height: height, depth: 1), threadsPerThreadgroup: tg)
        comp.endEncoding()
        // Diagnostics: the clean-background dump should show the inpainted result.
        if let debug = debugCleanBgCopyTarget, debug.width == width, debug.height == height,
           let blit = commandBuffer().makeBlitCommandEncoder() {
            blit.copy(from: work.cleanBgRGB[0], to: debug)
            blit.endEncoding()
        }
    }

    /// Optional LaMa inpainting pass for a mid-foreground bin's hidden-content fill (regions of a
    /// mid-foreground surface occluded behind an even nearer foreground object). Skips cleanly when
    /// fewer than 256 working-resolution pixels are occluded.
    func encodeMidForegroundInpainting(
        inpainter: CleanBackgroundInpainting,
        failOnInpaintingError: Bool,
        work: FrameResources,
        fillRGB0: MTLTexture,
        fillCD0: MTLTexture,
        luPtr: UnsafeRawPointer,
        luLen: Int,
        width: Int,
        height: Int,
        probeOnly: Bool = false,
        commandBuffer: () -> MTLCommandBuffer,
        splitAndWait: () throws -> Bool
    ) throws -> Bool {
        let scale = min(1.0, Double(inpainter.workingLongEdge) / Double(max(width, height)))
        let ww = max(Int((Double(width) * scale).rounded()), 1)
        let wh = max(Int((Double(height) * scale).rounded()), 1)
        let dilatePx = UInt32(max(2, min(6, Int((Float(max(width, height)) / 1000.0).rounded()))))
        var pu = InpaintUniforms(
            fullSize: SIMD2(UInt32(width), UInt32(height)),
            workSize: SIMD2(UInt32(ww), UInt32(wh)),
            invScale: SIMD2(Float(width) / Float(ww), Float(height) / Float(wh)),
            validThreshold: 0.98,
            dilatePx: dilatePx
        )
        guard let bgraBuf = device.makeBuffer(length: ww * wh * 4, options: .storageModeShared),
              let maskBuf = device.makeBuffer(length: ww * wh, options: .storageModeShared),
              let prep = commandBuffer().makeComputeCommandEncoder() else {
            return false
        }
        let tg = MTLSize(width: 16, height: 16, depth: 1)
        prep.label = "OpticalBokehKit.PrepareFgFillInpaint"
        prep.setComputePipelineState(prepareFgFillInpaintPipeline)
        prep.setTexture(fillRGB0, index: 0)
        prep.setTexture(fillCD0, index: 1)
        prep.setTexture(work.cocDepth, index: 2)
        prep.setBuffer(bgraBuf, offset: 0, index: 0)
        prep.setBuffer(maskBuf, offset: 0, index: 1)
        prep.setBytes(&pu, length: MemoryLayout<InpaintUniforms>.stride, index: 2)
        prep.setBytes(luPtr, length: luLen, index: 3)
        prep.dispatchThreads(MTLSize(width: ww, height: wh, depth: 1), threadsPerThreadgroup: tg)
        prep.endEncoding()
        guard try splitAndWait() else { return false }

        let maskPtr = maskBuf.contents().assumingMemoryBound(to: UInt8.self)
        // 255 = occluded surface of this bin (composited back), 254 = no bin colour at all (context only).
        var holeCount = 0
        var minX = ww, maxX = -1, minY = wh, maxY = -1
        for y in 0..<wh {
            for x in 0..<ww where maskPtr[y * ww + x] == 255 {
                holeCount += 1
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        guard holeCount >= 256 else { return false }
        if probeOnly { return true }

        // Context-only pixels near the holes are synthesised too (so the fill is not conditioned on black);
        // farther ones stay as black context so the inpainter's tiles stay around the real holes.
        let margin = max(inpainter.workingLongEdge / 4, 32)
        var mask = Array(UnsafeBufferPointer(start: maskPtr, count: ww * wh))
        for y in 0..<wh {
            let nearY = y >= minY - margin && y <= maxY + margin
            for x in 0..<ww where mask[y * ww + x] == 254 {
                mask[y * ww + x] = (nearY && x >= minX - margin && x <= maxX + margin) ? 255 : 0
            }
        }
        let bgra = Array(UnsafeBufferPointer(start: bgraBuf.contents().assumingMemoryBound(to: UInt8.self), count: ww * wh * 4))
        let filled: [UInt8]
        do {
            filled = try inpainter.inpaint(bgra: bgra, mask: mask, width: ww, height: wh)
            guard filled.count == ww * wh * 4 else {
                throw InpaintingError.prediction("returned \(filled.count) bytes, expected \(ww * wh * 4)")
            }
        } catch {
            if failOnInpaintingError { throw error }
            return false   // keep the pull-push foreground fill
        }

        let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm_srgb, width: ww, height: wh, mipmapped: false)
        td.usage = [.shaderRead]
        td.storageMode = .shared
        guard let fillTex = device.makeTexture(descriptor: td),
              let comp = commandBuffer().makeComputeCommandEncoder() else {
            return false
        }
        filled.withUnsafeBytes {
            fillTex.replace(region: MTLRegionMake2D(0, 0, ww, wh), mipmapLevel: 0,
                            withBytes: $0.baseAddress!, bytesPerRow: ww * 4)
        }
        comp.label = "OpticalBokehKit.CompositeFgFillInpaint"
        comp.setComputePipelineState(compositeFgFillInpaintPipeline)
        comp.setTexture(fillCD0, index: 0)
        comp.setTexture(work.cocDepth, index: 1)
        comp.setTexture(fillTex, index: 2)
        comp.setTexture(fillRGB0, index: 3)
        comp.setBytes(&pu, length: MemoryLayout<InpaintUniforms>.stride, index: 0)
        comp.setBytes(luPtr, length: luLen, index: 1)
        comp.dispatchThreads(MTLSize(width: width, height: height, depth: 1), threadsPerThreadgroup: tg)
        comp.endEncoding()
        return true
    }


}
