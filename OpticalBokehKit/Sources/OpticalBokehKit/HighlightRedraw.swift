import Metal

/// One export's source solve and a reusable light plane for the current depth bin.
struct HighlightRedraw {
    enum Kernel: String, CaseIterable {
        case ntInput, ntBackground, ntForward, ntAdjoint, ntPenalty, ntSubtract, ntEnergy
        case ntClear, ntScatter, ntComposite
    }

    struct Pipelines {
        private let states: [Kernel: MTLComputePipelineState]

        init(make: (String) throws -> MTLComputePipelineState) throws {
            states = try Dictionary(uniqueKeysWithValues: Kernel.allCases.map { ($0, try make($0.rawValue)) })
        }

        subscript(_ kernel: Kernel) -> MTLComputePipelineState { states[kernel]! }
    }

    var sourceScale: Float { geometry.x }
    private let imageSize: MTLSize
    private let pipelines: Pipelines
    private struct Grid {
        let pitch: Int
        let size: MTLSize
        let cells: MTLBuffer

        init(_ device: MTLDevice, _ w: Int, _ h: Int, pitch: Int) throws {
            self.pitch = pitch
            size = MTLSize(width: (w + pitch - 1) / pitch, height: (h + pitch - 1) / pitch, depth: 1)
            guard let buffer = device.makeBuffer(length: size.width * size.height * 128, options: .storageModePrivate)
            else { throw BokehError.textureAllocationFailed("HighlightRedraw.cells") }
            cells = buffer
        }
    }
    private let fine: Grid
    private let coarse: Grid
    private let active: MTLBuffer
    private let light: MTLBuffer
    private let geometry: SIMD4<Float>
    private let group = MTLSize(width: 8, height: 8, depth: 1)

    init(device: MTLDevice, pipelines: Pipelines, source: MTLTexture, optics: OpticalEXIFMetadata) throws {
        self.pipelines = pipelines
        let w = source.width, h = source.height
        // 4032 × 3024 has a 5040 px diagonal. Reserve the finest light plane across all depth bins.
        let step = max(2, Int((hypot(Double(w), Double(h)) / 2520).rounded()))
        fine = try Grid(device, w, h, pitch: 2 * step)
        coarse = try Grid(device, w, h, pitch: 4 * step)
        let plane = MTLSize(width: (w + step - 1) / step, height: (h + step - 1) / step, depth: 1)
        // NTCell contains eight float4 vectors. Light is RGB energy and RGB kernel mass per output sample.
        guard let light = device.makeBuffer(length: plane.width * plane.height * 24, options: .storageModePrivate) else {
            throw BokehError.textureAllocationFailed("HighlightRedraw")
        }
        let blocks = ((plane.width + 31) / 32) * ((plane.height + 31) / 32)
        guard let active = device.makeBuffer(length: blocks * 4, options: .storageModePrivate) else {
            throw BokehError.textureAllocationFailed("HighlightRedraw.active")
        }
        self.active = active
        imageSize = MTLSize(width: w, height: h, depth: 1)
        self.light = light
        let calibrated = optics.cameraModel.contains("iPhone 17 Pro") && abs(optics.physicalFocalLengthMM - 16.891) < 0.05
        let scale = calibrated ? min(1, 100 / optics.effectiveFocalLength35mmEquiv) : 0
        geometry = SIMD4(optics.blurPxPerDiopter(outputWidth: w, outputHeight: h),
                         optics.swapsSensorAxes ? scale : 0, optics.swapsSensorAxes ? 0 : scale, 0)
    }

    func solve(_ initial: MTLComputeCommandEncoder, source: MTLTexture, depth: MTLTexture,
               focus: MTLBuffer, uniforms: inout BokehUniforms,
               split: (() throws -> MTLComputeCommandEncoder)?) throws -> MTLComputeCommandEncoder {
        var enc = initial
        var grid = fine
        var config = geometry
        func beginBatch() throws {
            if let split { enc = try split() }
            var stride = SIMD2<UInt32>(UInt32(grid.pitch), grid.pitch == fine.pitch ? 1 : 0)
            enc.setBytes(&stride, length: 8, index: 4)
            enc.setTexture(source, index: 0)
            enc.setTexture(depth, index: 1)
            enc.setBytes(&uniforms, length: MemoryLayout<BokehUniforms>.stride, index: 0)
            enc.setBuffer(grid.cells, offset: 0, index: 1)
            enc.setBuffer(focus, offset: 0, index: 2)
        }
        func run(_ kernel: Kernel) {
            enc.setComputePipelineState(pipelines[kernel])
            enc.setBytes(&config, length: 16, index: 3)
            enc.dispatchThreads(grid.size, threadsPerThreadgroup: group)
        }
        for level in [fine, coarse] {
            grid = level
            try beginBatch()
            config.w = -2
            run(.ntInput)
            run(.ntBackground)
            run(.ntForward)
            run(.ntAdjoint)
            run(.ntPenalty)
            var t: Float = 1
            for iteration in 0..<35 {
                if iteration.isMultiple(of: 5) { try beginBatch() }
                let next = (1 + (1 + 4 * t * t).squareRoot()) / 2
                config.w = (t - 1) / next
                run(.ntForward)
                run(.ntAdjoint)
                t = next
            }
            try beginBatch()
            config.w = -1
            run(.ntForward)
        }
        // One thread owns a coarse cell and its four children. Both fits saw the same background.
        enc.setBuffer(fine.cells, offset: 0, index: 5)
        run(.ntSubtract)
        run(.ntEnergy)
        grid = fine
        try beginBatch()
        run(.ntEnergy)
        return try split?() ?? enc
    }

    func composite(_ initial: MTLComputeCommandEncoder, atlas: MTLTexture, accum: MTLTexture, layer: MTLTexture,
                   defocus: MTLBuffer, field: MTLBuffer, extents: MTLBuffer, tile: MTLSize,
                   origin: SIMD2<UInt32>, radiusOverDiagonal: Float,
                   betweenBands: (() throws -> MTLComputeCommandEncoder)?,
                   bind: (MTLComputeCommandEncoder) -> Void) throws -> MTLComputeCommandEncoder {
        var enc = initial
        for level in [fine, coarse] {
            let grid = level.size
            let cells = level.cells
            let pitch = level.pitch
            // Adjacent bins crossfade through layerInterval. Keep the plane fixed within a bin.
            let step = radiusOverDiagonal >= 32.0 / 5040 ? pitch : pitch / 2
            // Include the neighbouring light samples read by the cell integral.
            let x = max(0, Int(origin.x) / step - 2)
            let y = max(0, Int(origin.y) / step - 2)
            let endX = min((imageSize.width + step - 1) / step, (Int(origin.x) + tile.width + step - 1) / step + 2)
            let endY = min((imageSize.height + step - 1) / step, (Int(origin.y) + tile.height + step - 1) / step + 2)
            var bounds = SIMD4<UInt32>(UInt32(x), UInt32(y), UInt32(endX), UInt32(endY))
            let rows = betweenBands == nil ? grid.height : (step == pitch ? 32 : 16)
            for row in stride(from: 0, to: grid.height, by: rows) {
                if let betweenBands { enc = try betweenBands() }
                bind(enc)
                var band = SIMD4<UInt32>(UInt32(step), UInt32(row), UInt32(pitch), 0)
                enc.setBytes(&band, length: 16, index: 7)
                enc.setBytes(&bounds, length: 16, index: 8)
                enc.setBuffer(defocus, offset: 0, index: 2)
                enc.setBuffer(field, offset: 0, index: 3)
                enc.setBuffer(extents, offset: 0, index: 4)
                enc.setBuffer(cells, offset: 0, index: 5)
                enc.setBuffer(light, offset: 0, index: 6)
                enc.setTexture(atlas, index: 0)
                enc.setBuffer(active, offset: 0, index: 9)
                if row == 0 {
                    enc.setComputePipelineState(pipelines[.ntClear])
                    enc.dispatchThreads(MTLSize(width: endX - x, height: endY - y, depth: 1), threadsPerThreadgroup: group)
                    // Mark every block that could contribute to a nonzero composite.
                    band.w = 1
                    enc.setBytes(&band, length: 16, index: 7)
                    enc.setComputePipelineState(pipelines[.ntScatter])
                    enc.dispatchThreads(grid, threadsPerThreadgroup: group)
                    band.w = 0
                    enc.setBytes(&band, length: 16, index: 7)
                }
                enc.setComputePipelineState(pipelines[.ntScatter])
                enc.dispatchThreads(MTLSize(width: grid.width, height: min(rows, grid.height - row), depth: 1),
                                    threadsPerThreadgroup: group)
            }
            enc.setTexture(accum, index: 1)
            enc.setTexture(layer, index: 2)
            enc.setComputePipelineState(pipelines[.ntComposite])
            enc.dispatchThreads(tile, threadsPerThreadgroup: group)
        }
        return enc
    }
}
