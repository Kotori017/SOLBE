import Foundation
import Metal

extension MetalEngine {
    // MARK: - Spatial Sub-Passes (Gaussian, Exponential, Diffusion Filter, Halation, Grain)

    internal func runGaussianBlur(
        src: MTLTexture,
        dst: MTLTexture,
        sigma: SIMD3<Double>,
        truncate: Double = 3.0,
        width: Int,
        height: Int,
        format: MTLPixelFormat,
        batch: CommandBatch,
        pool: TexturePool
    ) throws {
        let maxSigma = max(sigma.x, max(sigma.y, sigma.z))
        if maxSigma <= 0.0 {
            try copyTexture(src: src, dst: dst, batch: batch)
            return
        }

        let positives = [sigma.x, sigma.y, sigma.z].filter { $0 > 0.0 }
        let minPosSigma = positives.min() ?? maxSigma

        // Use downsampled pyramid for large sigmas (fast + small memory) unless one channel is very tight
        if maxSigma > 14.0 && minPosSigma >= 4.0 {
            let maxLevelsByDim = max(0, Int(floor(log2(Double(min(width, height)) / 8.0))))
            let desiredLevels = Int(ceil(log2(maxSigma / 8.0)))
            let levels = min(maxLevelsByDim, max(1, desiredLevels))
            if levels >= 1 {
                var current: MTLTexture = src
                var ownedCurrent = false
                let downPso = try pipeline(named: "downsample_2x_box")

                for _ in 0..<levels {
                    let nextW = max(1, (current.width + 1) / 2)
                    let nextH = max(1, (current.height + 1) / 2)
                    let nextTex = try pool.checkout(width: nextW, height: nextH, format: format)
                    let cTex = current
                    try batch.encodeCompute { enc in
                        enc.setComputePipelineState(downPso)
                        enc.setTexture(cTex, index: 0)
                        enc.setTexture(nextTex, index: 1)
                        dispatch2D(enc, pipeline: downPso, width: nextW, height: nextH)
                    }
                    if ownedCurrent {
                        pool.checkin(current)
                    }
                    current = nextTex
                    ownedCurrent = true
                }

                let factor = pow(2.0, Double(levels))
                let boxVar = (1.0 - pow(4.0, Double(-levels))) / 3.0
                let sigmaDown = SIMD3<Double>(
                    sigma.x > 0.0 ? sqrt(max(pow(sigma.x / factor, 2.0) - boxVar, 0.25)) : 0.0,
                    sigma.y > 0.0 ? sqrt(max(pow(sigma.y / factor, 2.0) - boxVar, 0.25)) : 0.0,
                    sigma.z > 0.0 ? sqrt(max(pow(sigma.z / factor, 2.0) - boxVar, 0.25)) : 0.0
                )

                let blurredDown = try pool.checkout(width: current.width, height: current.height, format: format)
                try runFullResGaussianFIR(
                    src: current,
                    dst: blurredDown,
                    sigma: sigmaDown,
                    truncate: truncate,
                    width: current.width,
                    height: current.height,
                    format: format,
                    batch: batch,
                    pool: pool
                )
                if ownedCurrent {
                    pool.checkin(current)
                }

                let upPso = try pipeline(named: "upsample_bilinear")
                try batch.encodeCompute { enc in
                    enc.setComputePipelineState(upPso)
                    enc.setTexture(blurredDown, index: 0)
                    enc.setTexture(dst, index: 1)
                    dispatch2D(enc, pipeline: upPso, width: width, height: height)
                }
                pool.checkin(blurredDown)
                return
            }
        }

        try runFullResGaussianFIR(
            src: src,
            dst: dst,
            sigma: sigma,
            truncate: truncate,
            width: width,
            height: height,
            format: format,
            batch: batch,
            pool: pool
        )
    }

    internal func runFullResGaussianFIR(
        src: MTLTexture,
        dst: MTLTexture,
        sigma: SIMD3<Double>,
        truncate: Double,
        width: Int,
        height: Int,
        format: MTLPixelFormat,
        batch: CommandBatch,
        pool: TexturePool
    ) throws {
        var weights: [Float] = []
        var radii = SIMD3<Int32>(0, 0, 0)
        var offsets = SIMD3<Int32>(0, 0, 0)

        for c in 0..<3 {
            let s = sigma[c]
            let rad = s > 0.0 ? Int(truncate * s + 0.5) : 0
            // Reuse identical channel weights so identical-sigma blurs hit the 3-channel SIMD fast path.
            var matched = false
            for prev in 0..<c where radii[prev] == Int32(rad) && abs(sigma[prev] - s) < 1e-9 {
                radii[c] = radii[prev]
                offsets[c] = offsets[prev]
                matched = true
                break
            }
            if matched { continue }

            if rad <= 0 {
                radii[c] = 0
                offsets[c] = Int32(weights.count)
                weights.append(1.0)
            } else {
                radii[c] = Int32(rad)
                offsets[c] = Int32(weights.count)
                let size = 2 * rad + 1
                var row = [Double](repeating: 0.0, count: size)
                var total = 0.0
                for i in 0..<size {
                    let x = Double(i - rad)
                    let val = exp(-0.5 * (x / s) * (x / s))
                    row[i] = val
                    total += val
                }
                for i in 0..<size {
                    weights.append(Float(row[i] / total))
                }
            }
        }

        if radii.x == 0 && radii.y == 0 && radii.z == 0 {
            try copyTexture(src: src, dst: dst, batch: batch)
            return
        }

        let byteLen = weights.count * MemoryLayout<Float>.stride
        guard let weightsBuf = device.makeBuffer(bytes: weights, length: byteLen, options: .storageModeShared) else {
            throw MetalEngineError.bufferAllocationFailed(byteLen)
        }
        batch.retain(weightsBuf)

        var passParams = GaussianPassParamsGPU(radii: radii, offsets: offsets)
        let tmpTex = try pool.checkout(width: width, height: height, format: format)

        let hPso = try pipeline(named: "gaussian_blur_1d_h")
        let vPso = try pipeline(named: "gaussian_blur_1d_v")
        try batch.encodeCompute { encH in
            encH.setComputePipelineState(hPso)
            encH.setTexture(src, index: 0)
            encH.setTexture(tmpTex, index: 1)
            encH.setBuffer(weightsBuf, offset: 0, index: 0)
            encH.setBytes(&passParams, length: MemoryLayout<GaussianPassParamsGPU>.stride, index: 1)
            dispatch2D(encH, pipeline: hPso, width: width, height: height)
        }
        try batch.encodeCompute { encV in
            encV.setComputePipelineState(vPso)
            encV.setTexture(tmpTex, index: 0)
            encV.setTexture(dst, index: 1)
            encV.setBuffer(weightsBuf, offset: 0, index: 0)
            encV.setBytes(&passParams, length: MemoryLayout<GaussianPassParamsGPU>.stride, index: 1)
            dispatch2D(encV, pipeline: vPso, width: width, height: height)
        }
        pool.checkin(tmpTex)
    }

    internal func runSeparableFIR(
        src: MTLTexture,
        dst: MTLTexture,
        weights: [Float],
        radii: SIMD3<Int32>,
        offsets: SIMD3<Int32>,
        width: Int,
        height: Int,
        format: MTLPixelFormat,
        batch: CommandBatch,
        pool: TexturePool
    ) throws {
        if radii.x == 0 && radii.y == 0 && radii.z == 0 {
            try copyTexture(src: src, dst: dst, batch: batch)
            return
        }
        let byteLen = weights.count * MemoryLayout<Float>.stride
        guard let weightsBuf = device.makeBuffer(bytes: weights, length: byteLen, options: .storageModeShared) else {
            throw MetalEngineError.bufferAllocationFailed(byteLen)
        }
        batch.retain(weightsBuf)

        var passParams = GaussianPassParamsGPU(radii: radii, offsets: offsets)
        let tmpTex = try pool.checkout(width: width, height: height, format: format)

        let hPso = try pipeline(named: "fir_1d_clamp_h")
        let vPso = try pipeline(named: "fir_1d_clamp_v")
        try batch.encodeCompute { encH in
            encH.setComputePipelineState(hPso)
            encH.setTexture(src, index: 0)
            encH.setTexture(tmpTex, index: 1)
            encH.setBuffer(weightsBuf, offset: 0, index: 0)
            encH.setBytes(&passParams, length: MemoryLayout<GaussianPassParamsGPU>.stride, index: 1)
            dispatch2D(encH, pipeline: hPso, width: width, height: height)
        }
        try batch.encodeCompute { encV in
            encV.setComputePipelineState(vPso)
            encV.setTexture(tmpTex, index: 0)
            encV.setTexture(dst, index: 1)
            encV.setBuffer(weightsBuf, offset: 0, index: 0)
            encV.setBytes(&passParams, length: MemoryLayout<GaussianPassParamsGPU>.stride, index: 1)
            dispatch2D(encV, pipeline: vPso, width: width, height: height)
        }
        pool.checkin(tmpTex)
    }

    internal func runExponentialBlurDirect(
        src: MTLTexture,
        dst: MTLTexture,
        decay: SIMD3<Double>,
        width: Int,
        height: Int,
        format: MTLPixelFormat,
        batch: CommandBatch,
        pool: TexturePool
    ) throws {
        let components = Self.exponentialGaussianFit3
        guard !components.isEmpty else {
            try copyTexture(src: src, dst: dst, batch: batch)
            return
        }
        let texComp = try pool.checkout(width: width, height: height, format: format)
        let texAlt = components.count > 1 ? try pool.checkout(width: width, height: height, format: format) : dst
        let blendPso = try pipeline(named: "blend_linear_2tex")

        // Start on dst when component count is odd (and texAlt when even) so final iteration lands directly in dst.
        var curAccum: MTLTexture = (components.count % 2 == 1) ? dst : texAlt
        var nextAccum: MTLTexture = (curAccum === dst) ? texAlt : dst

        for (idx, comp) in components.enumerated() {
            let sigmaK = decay * comp.sigmaRatio
            try runGaussianBlur(
                src: src,
                dst: texComp,
                sigma: sigmaK,
                width: width,
                height: height,
                format: format,
                batch: batch,
                pool: pool
            )
            if idx == 0 {
                var bp = BlendParamsGPU(a: SIMD3<Float>(repeating: Float(comp.amplitude)), b: SIMD3<Float>.zero)
                let outTarget = curAccum
                try batch.encodeCompute { enc in
                    enc.setComputePipelineState(blendPso)
                    enc.setTexture(texComp, index: 0)
                    enc.setTexture(texComp, index: 1)
                    enc.setTexture(outTarget, index: 2)
                    enc.setBytes(&bp, length: MemoryLayout<BlendParamsGPU>.stride, index: 0)
                    dispatch2D(enc, pipeline: blendPso, width: width, height: height)
                }
            } else {
                var bp = BlendParamsGPU(a: SIMD3<Float>(repeating: 1.0), b: SIMD3<Float>(repeating: Float(comp.amplitude)))
                let inAccum = curAccum
                let outTarget = nextAccum
                try batch.encodeCompute { enc in
                    enc.setComputePipelineState(blendPso)
                    enc.setTexture(inAccum, index: 0)
                    enc.setTexture(texComp, index: 1)
                    enc.setTexture(outTarget, index: 2)
                    enc.setBytes(&bp, length: MemoryLayout<BlendParamsGPU>.stride, index: 0)
                    dispatch2D(enc, pipeline: blendPso, width: width, height: height)
                }
                swap(&curAccum, &nextAccum)
            }
        }
        pool.checkin(texComp)
        if texAlt !== dst {
            pool.checkin(texAlt)
        }
    }

    internal func applyHalationGPU(
        texA: inout MTLTexture,
        texB: inout MTLTexture,
        halation: HalationParams,
        pixelSizeUM: Double,
        width: Int,
        height: Int,
        format: MTLPixelFormat,
        batch: CommandBatch,
        pool: TexturePool
    ) throws {
        // 1. In-emulsion scatter
        let sAmount = halation.scatterAmount
        let sScale = halation.scatterSpatialScale
        let wS = halation.scatterTailWeight
        let sigmaCPx = halation.scatterCoreUM * sScale / pixelSizeUM
        let lambdaTPx = halation.scatterTailUM * sScale / pixelSizeUM

        if sAmount > 0.0 && (max(sigmaCPx.x, max(sigmaCPx.y, sigmaCPx.z)) > 0.0 || max(lambdaTPx.x, max(lambdaTPx.y, lambdaTPx.z)) > 0.0) {
            let texCore = try pool.checkout(width: width, height: height, format: format)
            let texTail = try pool.checkout(width: width, height: height, format: format)

            let clampedCore = SIMD3(max(sigmaCPx.x, 1e-6), max(sigmaCPx.y, 1e-6), max(sigmaCPx.z, 1e-6))
            let clampedTail = SIMD3(max(lambdaTPx.x, 1e-6), max(lambdaTPx.y, 1e-6), max(lambdaTPx.z, 1e-6))

            try runGaussianBlur(
                src: texA,
                dst: texCore,
                sigma: clampedCore,
                width: width,
                height: height,
                format: format,
                batch: batch,
                pool: pool
            )
            try runExponentialBlurDirect(
                src: texA,
                dst: texTail,
                decay: clampedTail,
                width: width,
                height: height,
                format: format,
                batch: batch,
                pool: pool
            )

            let blend3Pso = try pipeline(named: "blend_linear_3tex")
            let wSF = SIMD3<Float>(Float(wS.x), Float(wS.y), Float(wS.z))
            let sAmountF = Float(sAmount)
            var fusedBlend = Blend3ParamsGPU(
                a: SIMD3<Float>(repeating: 1.0 - sAmountF),
                b: (SIMD3<Float>(repeating: 1.0) - wSF) * sAmountF,
                c: wSF * sAmountF
            )
            let srcUnscattered = texA
            let dstOut = texB
            try batch.encodeCompute { enc in
                enc.setComputePipelineState(blend3Pso)
                enc.setTexture(srcUnscattered, index: 0)
                enc.setTexture(texCore, index: 1)
                enc.setTexture(texTail, index: 2)
                enc.setTexture(dstOut, index: 3)
                enc.setBytes(&fusedBlend, length: MemoryLayout<Blend3ParamsGPU>.stride, index: 0)
                dispatch2D(enc, pipeline: blend3Pso, width: width, height: height)
            }
            swap(&texA, &texB)
            pool.checkin(texCore)
            pool.checkin(texTail)
        }

        // 2. Back-reflection halation bounces
        let nBounces = halation.halationNBounces
        let aTot = halation.halationStrength * halation.halationAmount
        let sigmaHPx = halation.halationFirstSigmaUM * halation.halationSpatialScale / pixelSizeUM
        let maxATot = max(aTot.x, max(aTot.y, aTot.z))
        let maxSigmaH = max(sigmaHPx.x, max(sigmaHPx.y, sigmaHPx.z))

        if nBounces >= 1 && maxATot > 0.0 && maxSigmaH > 0.0 {
            let rho = halation.halationBounceDecay
            var decay = (1...nBounces).map { pow(rho, Double($0 - 1)) }
            let dSum = decay.reduce(0.0, +)
            if dSum > 0.0 {
                decay = decay.map { $0 / dSum }
            }

            let texBlurBounce = try pool.checkout(width: width, height: height, format: format)
            var curAccum = try pool.checkout(width: width, height: height, format: format)
            var nextAccum = decay.count > 1 ? try pool.checkout(width: width, height: height, format: format) : curAccum
            let blendPso = try pipeline(named: "blend_linear_2tex")

            for (idx, wk) in decay.enumerated() {
                let kSqrt = sqrt(Double(idx + 1))
                let sK = SIMD3(
                    max(sigmaHPx.x * kSqrt, 1e-6),
                    max(sigmaHPx.y * kSqrt, 1e-6),
                    max(sigmaHPx.z * kSqrt, 1e-6)
                )
                try runGaussianBlur(
                    src: texA,
                    dst: texBlurBounce,
                    sigma: sK,
                    width: width,
                    height: height,
                    format: format,
                    batch: batch,
                    pool: pool
                )
                if idx == 0 {
                    var bp = BlendParamsGPU(a: SIMD3<Float>(repeating: Float(wk)), b: SIMD3<Float>.zero)
                    let outTarget = curAccum
                    try batch.encodeCompute { enc in
                        enc.setComputePipelineState(blendPso)
                        enc.setTexture(texBlurBounce, index: 0)
                        enc.setTexture(texBlurBounce, index: 1)
                        enc.setTexture(outTarget, index: 2)
                        enc.setBytes(&bp, length: MemoryLayout<BlendParamsGPU>.stride, index: 0)
                        dispatch2D(enc, pipeline: blendPso, width: width, height: height)
                    }
                } else {
                    var bp = BlendParamsGPU(a: SIMD3<Float>(repeating: 1.0), b: SIMD3<Float>(repeating: Float(wk)))
                    let inAccum = curAccum
                    let outTarget = nextAccum
                    try batch.encodeCompute { enc in
                        enc.setComputePipelineState(blendPso)
                        enc.setTexture(inAccum, index: 0)
                        enc.setTexture(texBlurBounce, index: 1)
                        enc.setTexture(outTarget, index: 2)
                        enc.setBytes(&bp, length: MemoryLayout<BlendParamsGPU>.stride, index: 0)
                        dispatch2D(enc, pipeline: blendPso, width: width, height: height)
                    }
                    swap(&curAccum, &nextAccum)
                }
            }

            let aTotF = SIMD3<Float>(Float(aTot.x), Float(aTot.y), Float(aTot.z))
            let denomF = halation.halationRenormalize ? (SIMD3<Float>(repeating: 1.0) + aTotF) : SIMD3<Float>(repeating: 1.0)
            var finalBlend = BlendParamsGPU(
                a: SIMD3<Float>(repeating: 1.0) / denomF,
                b: aTotF / denomF
            )
            let srcA = texA
            let dstB = texB
            try batch.encodeCompute { enc in
                enc.setComputePipelineState(blendPso)
                enc.setTexture(srcA, index: 0)
                enc.setTexture(curAccum, index: 1)
                enc.setTexture(dstB, index: 2)
                enc.setBytes(&finalBlend, length: MemoryLayout<BlendParamsGPU>.stride, index: 0)
                dispatch2D(enc, pipeline: blendPso, width: width, height: height)
            }
            swap(&texA, &texB)
            pool.checkin(texBlurBounce)
            pool.checkin(curAccum)
            if nextAccum !== curAccum {
                pool.checkin(nextAccum)
            }
        }
    }

    internal func applyDiffusionFilterGPU(
        texA: inout MTLTexture,
        texB: inout MTLTexture,
        diffusionFilter: DiffusionFilterParams,
        isPrint: Bool = false,
        pixelSizeUM: Double,
        width: Int,
        height: Int,
        format: MTLPixelFormat,
        batch: CommandBatch,
        pool: TexturePool
    ) throws {
        guard diffusionFilter.active,
              diffusionFilter.strength > 0.0,
              diffusionFilter.spatialScale > 0.0,
              let components = Diffusion.resolveDiffusionFilterComponents(for: diffusionFilter, pixelSizeUM: pixelSizeUM) else {
            return
        }

        let ps = components.scatterFraction
        guard ps > 0.0, !components.items.isEmpty else { return }

        var curAccum = try pool.checkout(width: width, height: height, format: format)
        var nextAccum = components.items.count > 1 ? try pool.checkout(width: width, height: height, format: format) : curAccum
        let texExp = try pool.checkout(width: width, height: height, format: format)
        let blendPso = try pipeline(named: "blend_linear_2tex")

        for (idx, comp) in components.items.enumerated() {
            try batch.begin(.diffusion(print: isPrint, fraction: Double(idx) / Double(components.items.count)))
            let decay = SIMD3<Double>(repeating: comp.lambdaPx)
            try runExponentialBlurDirect(
                src: texA,
                dst: texExp,
                decay: decay,
                width: width,
                height: height,
                format: format,
                batch: batch,
                pool: pool
            )
            let wF = SIMD3<Float>(Float(comp.weight.x), Float(comp.weight.y), Float(comp.weight.z))
            if idx == 0 {
                var bp = BlendParamsGPU(a: wF, b: SIMD3<Float>.zero)
                let outTarget = curAccum
                try batch.encodeCompute { enc in
                    enc.setComputePipelineState(blendPso)
                    enc.setTexture(texExp, index: 0)
                    enc.setTexture(texExp, index: 1)
                    enc.setTexture(outTarget, index: 2)
                    enc.setBytes(&bp, length: MemoryLayout<BlendParamsGPU>.stride, index: 0)
                    dispatch2D(enc, pipeline: blendPso, width: width, height: height)
                }
            } else {
                var bp = BlendParamsGPU(a: SIMD3<Float>(repeating: 1.0), b: wF)
                let inAccum = curAccum
                let outTarget = nextAccum
                try batch.encodeCompute { enc in
                    enc.setComputePipelineState(blendPso)
                    enc.setTexture(inAccum, index: 0)
                    enc.setTexture(texExp, index: 1)
                    enc.setTexture(outTarget, index: 2)
                    enc.setBytes(&bp, length: MemoryLayout<BlendParamsGPU>.stride, index: 0)
                    dispatch2D(enc, pipeline: blendPso, width: width, height: height)
                }
                swap(&curAccum, &nextAccum)
            }
        }

        var finalBlend = BlendParamsGPU(
            a: SIMD3<Float>(repeating: Float(1.0 - ps)),
            b: SIMD3<Float>(repeating: Float(ps))
        )
        let srcA = texA
        let dstB = texB
        try batch.encodeCompute { enc in
            enc.setComputePipelineState(blendPso)
            enc.setTexture(srcA, index: 0)
            enc.setTexture(curAccum, index: 1)
            enc.setTexture(dstB, index: 2)
            enc.setBytes(&finalBlend, length: MemoryLayout<BlendParamsGPU>.stride, index: 0)
            dispatch2D(enc, pipeline: blendPso, width: width, height: height)
        }
        swap(&texA, &texB)
        pool.checkin(curAccum)
        if nextAccum !== curAccum {
            pool.checkin(nextAccum)
        }
        pool.checkin(texExp)
    }

}
