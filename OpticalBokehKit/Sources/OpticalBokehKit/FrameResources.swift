import Foundation
@preconcurrency import Metal
import simd

/// Thread-safe per-encode working resource bundle checked out for the lifetime of an `MTLCommandBuffer`.
/// Automatically returned to the pool via `commandBuffer.addCompletedHandler`, preventing GPU data races
/// when preview and export (or triple-buffered frames) run concurrently.
internal final class FrameResources: @unchecked Sendable {
    enum Mode: Equatable {
        case standard
        case layered
    }

    struct Key: Equatable {
        let width: Int
        let height: Int
        let glareW: Int
        let glareH: Int
        let numSlices: Int
        let kernelSize: Int
        let mode: Mode

        var isLayered: Bool { mode == .layered }
    }

    struct SpecularBuffers {
        let specCount: MTLBuffer
        let specList: MTLBuffer
        let tileSpecCount: MTLBuffer
        let tileSpecIndices: MTLBuffer
        let specIndirect: MTLBuffer
        let specParams: MTLBuffer
        /// Layered: each specular entry's depth-bin CoC, snapshot before scatter (262144 floats).
        let specBinCoC: MTLBuffer
    }

    let key: Key
    let estimatedBytes: Int
    let tileW: Int
    let tileH: Int
    let coarseDepth: MTLTexture
    let cocDepth: MTLTexture
    let tileRaw: MTLTexture
    let tileDilatedH: MTLTexture
    let tileDilated: MTLTexture
    let bgMipTex: MTLTexture
    let fgMipTex: MTLTexture
    let cleanBgRGB: [MTLTexture]
    let cleanBgCD: [MTLTexture]
    let bokehTemp: MTLTexture
    let glareA: MTLTexture
    let glareB: MTLTexture
    let activePSFAtlas: MTLTexture
    let activeHalfExtents: MTLBuffer
    let activeRelFlux: MTLBuffer
    /// Layered clean-background directional inpainting tensor scratch texture.
    let ultraAccum: MTLTexture?
    /// Layered edge matte `(near colour F, coverage alpha)` from `computeEdgeMatte`; its near CoC goes to
    /// `coarseDepth`, which is free once the refined CoC map exists.
    let edgeMatte: MTLTexture?
    /// Far CoC of front-mode edge-matte pixels (0 elsewhere).
    let edgeMatteFar: MTLTexture?
    let specTileW: Int
    let specTileH: Int
    let specBuffers: SpecularBuffers?

    init(device: MTLDevice, key: Key) throws {
        self.key = key
        self.tileW = (key.width + 15) / 16
        self.tileH = (key.height + 15) / 16
        var totalBytes = 0

        func makeTex(format: MTLPixelFormat, w: Int, h: Int, label: String, bytesPerPx: Int = 8) throws -> MTLTexture {
            let desc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: format, width: w, height: h, mipmapped: false
            )
            desc.usage = [.shaderRead, .shaderWrite]
            desc.storageMode = .private
            guard let t = device.makeTexture(descriptor: desc) else {
                throw BokehError.textureAllocationFailed("\(label) (\(w)x\(h))")
            }
            t.label = label
            totalBytes += w * h * bytesPerPx
            return t
        }

        // Layered still shares coarse/cocDepth + bokehTemp; skip bgMipTex/fgMipTex mip chains when .layered.
        self.coarseDepth = try makeTex(format: .r32Float, w: key.width, h: key.height, label: "OpticalBokeh.CoarseDepth", bytesPerPx: 4)
        self.cocDepth = try makeTex(format: .rg16Float, w: key.width, h: key.height, label: "OpticalBokeh.CoCDepth", bytesPerPx: 4)
        self.tileRaw = try makeTex(format: .rgba16Float, w: tileW, h: tileH, label: "OpticalBokeh.TileRaw")
        self.tileDilatedH = try makeTex(format: .rgba16Float, w: tileW, h: tileH, label: "OpticalBokeh.TileDilatedH")
        self.tileDilated = try makeTex(format: .rgba16Float, w: tileW, h: tileH, label: "OpticalBokeh.TileDilated")

        if key.mode == .layered {
            // Layered does not sample bgMipTex / fgMipTex — bind 1x1 dummy textures.
            self.bgMipTex = try makeTex(format: .rgba16Float, w: 1, h: 1, label: "OpticalBokeh.DummyBgMip")
            self.fgMipTex = try makeTex(format: .rgba16Float, w: 1, h: 1, label: "OpticalBokeh.DummyFgMip")
        } else {
            let bgMipW = max(key.width / 2, 1)
            let bgMipH = max(key.height / 2, 1)
            let bgMipDesc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .rgba16Float,
                width: bgMipW,
                height: bgMipH,
                mipmapped: true
            )
            bgMipDesc.usage = [.shaderRead, .shaderWrite]
            bgMipDesc.storageMode = .private
            guard let bgMip = device.makeTexture(descriptor: bgMipDesc) else {
                throw BokehError.textureAllocationFailed("OpticalBokeh.BackgroundMip (\(bgMipW)x\(bgMipH))")
            }
            bgMip.label = "OpticalBokeh.BackgroundMip"
            self.bgMipTex = bgMip

            guard let fgMip = device.makeTexture(descriptor: bgMipDesc) else {
                throw BokehError.textureAllocationFailed("OpticalBokeh.ForegroundMip (\(bgMipW)x\(bgMipH))")
            }
            fgMip.label = "OpticalBokeh.ForegroundMip"
            self.fgMipTex = fgMip
            totalBytes += (bgMipW * bgMipH * 8 * 4) / 3 * 2
        }

        var pyRGB: [MTLTexture] = []
        var pyCD: [MTLTexture] = []
        if key.isLayered {
            var pw = key.width
            var ph = key.height
            var level = 0
            while level < 12 {
                pyRGB.append(try makeTex(format: .rgba16Float, w: pw, h: ph, label: "OpticalBokeh.CleanBgRGB.L\(level)"))
                pyCD.append(try makeTex(format: .rgba16Float, w: pw, h: ph, label: "OpticalBokeh.CleanBgCD.L\(level)"))
                if max(pw, ph) <= 8 { break }
                pw = max((pw + 1) / 2, 1)
                ph = max((ph + 1) / 2, 1)
                level += 1
            }
        }
        self.cleanBgRGB = pyRGB
        self.cleanBgCD = pyCD

        self.bokehTemp = try makeTex(format: .rgba16Float, w: key.width, h: key.height, label: "OpticalBokeh.BokehTemp")
        self.glareA = try makeTex(format: .rgba16Float, w: key.glareW, h: key.glareH, label: "OpticalBokeh.GlareA")
        self.glareB = try makeTex(format: .rgba16Float, w: key.glareW, h: key.glareH, label: "OpticalBokeh.GlareB")

        let atlasDesc = MTLTextureDescriptor()
        atlasDesc.textureType = .type2DArray
        atlasDesc.pixelFormat = .rgba16Float
        atlasDesc.width = key.kernelSize
        atlasDesc.height = key.kernelSize
        atlasDesc.arrayLength = key.numSlices
        // Only the layered scatter samples minified PSF mip levels; Standard gather uses level 0.
        let atlasMips = key.isLayered ? max(Int(log2(Double(max(key.kernelSize, 1)))) + 1, 1) : 1
        atlasDesc.mipmapLevelCount = atlasMips
        atlasDesc.usage = [.shaderRead, .shaderWrite]
        atlasDesc.storageMode = .private
        guard let activeAtlas = device.makeTexture(descriptor: atlasDesc) else {
            throw BokehError.textureAllocationFailed("OpticalBokeh.ActivePSFAtlas (\(key.numSlices) slices)")
        }
        activeAtlas.label = "OpticalBokeh.ActivePSFAtlas"
        self.activePSFAtlas = activeAtlas
        totalBytes += key.kernelSize * key.kernelSize * key.numSlices * 8 * (atlasMips > 1 ? 4 / 3 : 1)

        let sliceBytes = max(key.numSlices, 1) * MemoryLayout<Float>.stride
        guard let heBuf = device.makeBuffer(length: sliceBytes, options: .storageModePrivate),
              let rfBuf = device.makeBuffer(length: sliceBytes, options: .storageModePrivate) else {
            throw BokehError.textureAllocationFailed("FrameResources buffers")
        }
        self.activeHalfExtents = heBuf
        self.activeRelFlux = rfBuf
        totalBytes += sliceBytes * 2

        self.ultraAccum = key.isLayered
            ? try makeTex(format: .rgba16Float, w: key.width, h: key.height, label: "OpticalBokeh.TensorTemp")
            : nil
        self.edgeMatte = key.isLayered
            ? try makeTex(format: .rgba16Float, w: key.width, h: key.height, label: "OpticalBokeh.EdgeMatte")
            : nil
        self.edgeMatteFar = key.isLayered
            ? try makeTex(format: .r16Float, w: key.width, h: key.height, label: "OpticalBokeh.EdgeMatteFar", bytesPerPx: 2)
            : nil

        let stW = (key.width + 31) / 32
        let stH = (key.height + 31) / 32
        self.specTileW = stW
        self.specTileH = stH

        if key.isLayered {
            let numSpecTiles = max(stW * stH, 1)
            let maxSpecEntries = 262144
            let maxSpecPerTile = 384
            let specEntryStride = 64
            guard let sc = device.makeBuffer(length: 16, options: .storageModePrivate),
                  let sl = device.makeBuffer(length: maxSpecEntries * specEntryStride, options: .storageModePrivate),
                  let tsc = device.makeBuffer(length: numSpecTiles * 4 * 4, options: .storageModePrivate),
                  let tsi = device.makeBuffer(length: numSpecTiles * maxSpecPerTile * 4, options: .storageModePrivate),
                  let ind = device.makeBuffer(length: 48, options: .storageModePrivate),
                  let sp = device.makeBuffer(length: 16, options: .storageModePrivate),
                  let sbc = device.makeBuffer(length: maxSpecEntries * 4, options: .storageModePrivate) else {
                throw BokehError.textureAllocationFailed("Layered specular scatter buffers")
            }
            sc.label = "OpticalBokeh.SpecCount"
            sl.label = "OpticalBokeh.SpecList"
            tsc.label = "OpticalBokeh.TileSpecCount"
            tsi.label = "OpticalBokeh.TileSpecIndices"
            ind.label = "OpticalBokeh.SpecIndirectArgs"
            sp.label = "OpticalBokeh.SpecParams"
            sbc.label = "OpticalBokeh.SpecBinCoC"
            totalBytes += sc.length + sl.length + tsc.length + tsi.length + ind.length + sp.length + sbc.length

            self.specBuffers = SpecularBuffers(
                specCount: sc,
                specList: sl,
                tileSpecCount: tsc,
                tileSpecIndices: tsi,
                specIndirect: ind,
                specParams: sp,
                specBinCoC: sbc
            )
        } else {
            self.specBuffers = nil
        }

        self.estimatedBytes = totalBytes
    }
}
