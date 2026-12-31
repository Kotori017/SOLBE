import Foundation
import Metal
import simd

/// Decodable metadata supporting both `.lenspack` v1 (single focus) and v2 (multi-focus + optical character).
public struct LensPackManifest: Codable, Sendable {
    // Malformed display fields should not prevent loading the optical profile.
    private struct CardText: Codable, Sendable {
        let value: String?

        init(from decoder: Decoder) throws {
            value = try? decoder.singleValueContainer().decode(String.self)
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.singleValueContainer()
            try container.encode(value)
        }
    }

    public struct LensMetadata: Codable, Sendable {
        private let brandText: CardText?
        private let accentText: CardText?
        public var brand: String? { brandText?.value }
        public var accentColor: String? { accentText?.value }
        public let id: String
        public let name: String
        public let patent: String
        public let focalLengthMM: Float
        public let nominalFocalLengthMM: Float
        public let maxFNumber: Float
        public let nominalFNumber: Float
        public let imageCircleRadiusMM: Float
        public let minFocusDistanceM: Float
        public let apertureBlades: Int
        public let bflMM: Float
        public let entrancePupilZMM: Float
        public let exitPupilZRelLastMM: Float

        enum CodingKeys: String, CodingKey {
            case id, name, patent
            case brandText = "brand"
            case accentText = "accent_color"
            case focalLengthMM = "focal_length_mm"
            case nominalFocalLengthMM = "nominal_focal_length_mm"
            case maxFNumber = "max_f_number"
            case nominalFNumber = "nominal_f_number"
            case imageCircleRadiusMM = "image_circle_radius_mm"
            case minFocusDistanceM = "min_focus_distance_m"
            case apertureBlades = "aperture_blades"
            case bflMM = "bfl_mm"
            case entrancePupilZMM = "entrance_pupil_z_mm"
            case exitPupilZRelLastMM = "exit_pupil_z_rel_last_mm"
        }
    }

    public struct OpticalCharacter: Codable, Sendable {
        public let airGlassInterfaces: Int
        public let totalGlassThicknessMM: Float
        public let veilingGlareFactor: Float
        public let transmissionRGBP3: [Float]
        public let hasAsphericalOnionRings: Bool
        public let distortionLUTRadialScale: [Float]

        enum CodingKeys: String, CodingKey {
            case airGlassInterfaces = "air_glass_interfaces"
            case totalGlassThicknessMM = "total_glass_thickness_mm"
            case veilingGlareFactor = "veiling_glare_factor"
            case transmissionRGBP3 = "transmission_rgb_p3"
            case hasAsphericalOnionRings = "has_aspherical_onion_rings"
            case distortionLUTRadialScale = "distortion_lut_radial_scale"
        }

        public static let neutral = OpticalCharacter(
            airGlassInterfaces: 10,
            totalGlassThicknessMM: 30.0,
            veilingGlareFactor: 0.035,
            transmissionRGBP3: [1.0, 1.0, 1.0],
            hasAsphericalOnionRings: false,
            distortionLUTRadialScale: [Float](repeating: 1.0, count: 16)
        )
    }

    public struct AtlasMetadata: Codable, Sendable {
        public let file: String
        public let dtype: String
        public let metalPixelFormat: String
        public let colorSpace: String
        public let layout: String
        public let shape: [Int]
        public let bytes: Int
        public let focusDistancesM: [Float]?
        public let fNumbers: [Float]
        public let defocusCoCRadiusMM: [Float]
        public let fieldHeightsNorm: [Float]
        public let orientation: String

        enum CodingKeys: String, CodingKey {
            case file, dtype, layout, shape, bytes, orientation
            case metalPixelFormat = "metal_pixel_format"
            case colorSpace = "color_space"
            case focusDistancesM = "focus_distances_m"
            case fNumbers = "f_numbers"
            case defocusCoCRadiusMM = "defocus_coc_radius_mm"
            case fieldHeightsNorm = "field_heights_norm"
        }
    }

    public struct RealLens: Codable, Sendable {
        public let focalLengthMM: Float?
        public let maxFNumber: Float?
        public let imageCircleRadiusMM: Float?
        private let formatText: CardText?
        public var format: String? { formatText?.value }

        enum CodingKeys: String, CodingKey {
            case focalLengthMM = "focal_length_mm"
            case maxFNumber = "max_f_number"
            case imageCircleRadiusMM = "image_circle_radius_mm"
            case formatText = "format"
        }
    }

    public let format: String
    public let version: Int
    public let lens: LensMetadata
    public let realLens: RealLens?
    public let opticalCharacter: OpticalCharacter?
    public let atlas: AtlasMetadata

    // v1 uses 3D [F][D][H], v2 uses 4D [Focus][F][D][H]
    public let sliceHalfExtentV1: [[[Float]]]?
    public let sliceRelativeFluxV1: [[[Float]]]?
    public let sliceHalfExtentV2: [[[[Float]]]]?
    public let sliceRelativeFluxV2: [[[[Float]]]]?

    enum CodingKeys: String, CodingKey {
        case format, version, lens, atlas
        case realLens = "real_lens"
        case opticalCharacter = "optical_character"
        case sliceHalfExtentMM = "slice_half_extent_mm"
        case sliceRelativeFlux = "slice_relative_flux"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.format = try c.decode(String.self, forKey: .format)
        self.version = try c.decode(Int.self, forKey: .version)
        self.lens = try c.decode(LensMetadata.self, forKey: .lens)
        self.realLens = try? c.decode(RealLens.self, forKey: .realLens)
        self.opticalCharacter = try c.decodeIfPresent(OpticalCharacter.self, forKey: .opticalCharacter)
        self.atlas = try c.decode(AtlasMetadata.self, forKey: .atlas)

        if version >= 2 {
            self.sliceHalfExtentV2 = try c.decode([[[[Float]]]].self, forKey: .sliceHalfExtentMM)
            self.sliceRelativeFluxV2 = try c.decode([[[[Float]]]].self, forKey: .sliceRelativeFlux)
            self.sliceHalfExtentV1 = nil
            self.sliceRelativeFluxV1 = nil
        } else {
            self.sliceHalfExtentV1 = try c.decode([[[Float]]].self, forKey: .sliceHalfExtentMM)
            self.sliceRelativeFluxV1 = try c.decode([[[Float]]].self, forKey: .sliceRelativeFlux)
            self.sliceHalfExtentV2 = nil
            self.sliceRelativeFluxV2 = nil
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(format, forKey: .format)
        try c.encode(version, forKey: .version)
        try c.encode(lens, forKey: .lens)
        try c.encodeIfPresent(realLens, forKey: .realLens)
        try c.encodeIfPresent(opticalCharacter, forKey: .opticalCharacter)
        try c.encode(atlas, forKey: .atlas)
        if let v2h = sliceHalfExtentV2, let v2r = sliceRelativeFluxV2 {
            try c.encode(v2h, forKey: .sliceHalfExtentMM)
            try c.encode(v2r, forKey: .sliceRelativeFlux)
        } else if let v1h = sliceHalfExtentV1, let v1r = sliceRelativeFluxV1 {
            try c.encode(v1h, forKey: .sliceHalfExtentMM)
            try c.encode(v1r, forKey: .sliceRelativeFlux)
        }
    }
}

/// Physical optical lens profile loaded from a `.lenspack` v1, v2 or v3 bundle.
///
/// The `[numFocus, numF, numDefocus, numField, K, K, 4]` `rgba16Float` PSF atlas stays memory-mapped on
/// disk (v2 32.5 MiB, v3 160 MiB). Only the f-number bracket a render needs (every focus plane of one
/// or two f-numbers) is uploaded to the GPU, by `activeAtlas(fIndex0:fIndex1:)`, and cached.
public final class LensPack: @unchecked Sendable {
    public let url: URL
    public let manifest: LensPackManifest
    public let opticalCharacter: LensPackManifest.OpticalCharacter

    /// Flattened 2D array texture of length `numFocus * numF * numDefocus * numField`.
    /// Slice index: `((focIdx * numF + fIdx) * numDefocus + dIdx) * numField + hIdx`.
    /// The memory-mapped atlas file.
    private let atlasData: Data
    private let device: MTLDevice
    private let subsetLock = NSLock()
    private var cachedSubset: ActiveAtlas?

    public let sliceHalfExtentBuffer: MTLBuffer
    public let sliceRelativeFluxBuffer: MTLBuffer
    public let focusDistancesBuffer: MTLBuffer
    public let fNumbersBuffer: MTLBuffer
    public let defocusAxisBuffer: MTLBuffer
    public let fieldAxisBuffer: MTLBuffer
    public let distortionLUTBuffer: MTLBuffer

    public let numFocus: Int
    public let numF: Int
    public let numDefocus: Int
    public let numField: Int
    public let kernelSize: Int
    public let distortionLUTCount: Int
    public let focusDistancesM: [Float]

    public var id: String { manifest.lens.id }
    public var name: String { manifest.lens.name }
    public var focalLengthMM: Float { manifest.lens.focalLengthMM }
    public var maxFNumber: Float { manifest.lens.maxFNumber }
    public var imageCircleRadiusMM: Float { manifest.lens.imageCircleRadiusMM }
    public var veilingGlareFactor: Float { opticalCharacter.veilingGlareFactor }

    public var transmissionRGBP3: SIMD3<Float> {
        let t = opticalCharacter.transmissionRGBP3
        guard t.count >= 3 else { return SIMD3<Float>(1, 1, 1) }
        return SIMD3<Float>(t[0], t[1], t[2])
    }

    private init(
        url: URL,
        manifest: LensPackManifest,
        opticalCharacter: LensPackManifest.OpticalCharacter,
        atlasData: Data,
        device: MTLDevice,
        sliceHalfExtentBuffer: MTLBuffer,
        sliceRelativeFluxBuffer: MTLBuffer,
        focusDistancesBuffer: MTLBuffer,
        fNumbersBuffer: MTLBuffer,
        defocusAxisBuffer: MTLBuffer,
        fieldAxisBuffer: MTLBuffer,
        distortionLUTBuffer: MTLBuffer,
        numFocus: Int,
        numF: Int,
        numDefocus: Int,
        numField: Int,
        kernelSize: Int,
        distortionLUTCount: Int,
        focusDistancesM: [Float]
    ) {
        self.url = url
        self.manifest = manifest
        self.opticalCharacter = opticalCharacter
        self.atlasData = atlasData
        self.device = device
        self.sliceHalfExtentBuffer = sliceHalfExtentBuffer
        self.sliceRelativeFluxBuffer = sliceRelativeFluxBuffer
        self.focusDistancesBuffer = focusDistancesBuffer
        self.fNumbersBuffer = fNumbersBuffer
        self.defocusAxisBuffer = defocusAxisBuffer
        self.fieldAxisBuffer = fieldAxisBuffer
        self.distortionLUTBuffer = distortionLUTBuffer
        self.numFocus = numFocus
        self.numF = numF
        self.numDefocus = numDefocus
        self.numField = numField
        self.kernelSize = kernelSize
        self.distortionLUTCount = distortionLUTCount
        self.focusDistancesM = focusDistancesM
    }

    /// Load a `.lenspack` v1 or v2 directory bundle onto the specified Metal device.
    public static func load(from bundleURL: URL, device: MTLDevice) throws -> LensPack {
        let manifestURL = bundleURL.appendingPathComponent("manifest.json")
        guard FileManager.default.fileExists(atPath: manifestURL.path) else {
            throw BokehError.manifestNotFound(bundleURL)
        }
        let manifestData = try Data(contentsOf: manifestURL)
        let manifest = try JSONDecoder().decode(LensPackManifest.self, from: manifestData)
        guard manifest.format == "lenspack", ((1...3).contains(manifest.version)) else {
            throw BokehError.unsupportedLensPackVersion(manifest.version)
        }

        let numFocus: Int
        let numF: Int
        let numDefocus: Int
        let numField: Int
        let kernelH: Int
        let kernelW: Int
        let focusDistancesM: [Float]
        var flatHalfExtents = [Float]()
        var flatRelFlux = [Float]()

        if manifest.version >= 2 {
            guard manifest.atlas.shape.count == 7, manifest.atlas.shape[6] == 4 else {
                throw BokehError.invalidAtlasSize(expected: 7, actual: manifest.atlas.shape.count)
            }
            numFocus = manifest.atlas.shape[0]
            numF = manifest.atlas.shape[1]
            numDefocus = manifest.atlas.shape[2]
            numField = manifest.atlas.shape[3]
            kernelH = manifest.atlas.shape[4]
            kernelW = manifest.atlas.shape[5]
            focusDistancesM = manifest.atlas.focusDistancesM ?? [1.0, 100.0]

            let he4 = manifest.sliceHalfExtentV2 ?? []
            let rf4 = manifest.sliceRelativeFluxV2 ?? []
            flatHalfExtents.reserveCapacity(numFocus * numF * numDefocus * numField)
            flatRelFlux.reserveCapacity(numFocus * numF * numDefocus * numField)
            for foc in 0..<numFocus {
                for f in 0..<numF {
                    for d in 0..<numDefocus {
                        for h in 0..<numField {
                            flatHalfExtents.append(he4[foc][f][d][h])
                            flatRelFlux.append(rf4[foc][f][d][h])
                        }
                    }
                }
            }
        } else {
            guard manifest.atlas.shape.count == 6, manifest.atlas.shape[5] == 4 else {
                throw BokehError.invalidAtlasSize(expected: 6, actual: manifest.atlas.shape.count)
            }
            numFocus = 1
            numF = manifest.atlas.shape[0]
            numDefocus = manifest.atlas.shape[1]
            numField = manifest.atlas.shape[2]
            kernelH = manifest.atlas.shape[3]
            kernelW = manifest.atlas.shape[4]
            focusDistancesM = [100.0]

            let he3 = manifest.sliceHalfExtentV1 ?? []
            let rf3 = manifest.sliceRelativeFluxV1 ?? []
            flatHalfExtents.reserveCapacity(numF * numDefocus * numField)
            flatRelFlux.reserveCapacity(numF * numDefocus * numField)
            for f in 0..<numF {
                for d in 0..<numDefocus {
                    for h in 0..<numField {
                        flatHalfExtents.append(he3[f][d][h])
                        flatRelFlux.append(rf3[f][d][h])
                    }
                }
            }
        }

        let totalSlices = numFocus * numF * numDefocus * numField
        let bytesPerRow = kernelW * 4 * MemoryLayout<UInt16>.stride
        let bytesPerSlice = bytesPerRow * kernelH
        let expectedBytes = bytesPerSlice * totalSlices

        let atlasURL = bundleURL.appendingPathComponent(manifest.atlas.file)
        guard FileManager.default.fileExists(atPath: atlasURL.path) else {
            throw BokehError.atlasNotFound(bundleURL)
        }
        let atlasData = try Data(contentsOf: atlasURL, options: .mappedIfSafe)
        guard atlasData.count == expectedBytes else {
            throw BokehError.invalidAtlasSize(expected: expectedBytes, actual: atlasData.count)
        }

        let optChar = manifest.opticalCharacter ?? .neutral
        let distLUT = optChar.distortionLUTRadialScale.isEmpty
            ? [Float](repeating: 1.0, count: 16)
            : optChar.distortionLUTRadialScale

        func makeFloatBuffer(_ values: [Float], label: String) throws -> MTLBuffer {
            guard let buf = device.makeBuffer(
                bytes: values,
                length: values.count * MemoryLayout<Float>.stride,
                options: .storageModeShared
            ) else {
                throw BokehError.textureAllocationFailed("Buffer \(label)")
            }
            buf.label = label
            return buf
        }

        return LensPack(
            url: bundleURL,
            manifest: manifest,
            opticalCharacter: optChar,
            atlasData: atlasData,
            device: device,
            sliceHalfExtentBuffer: try makeFloatBuffer(flatHalfExtents, label: "LensPack.HalfExtents"),
            sliceRelativeFluxBuffer: try makeFloatBuffer(flatRelFlux, label: "LensPack.RelativeFlux"),
            focusDistancesBuffer: try makeFloatBuffer(focusDistancesM, label: "LensPack.FocusDistances"),
            fNumbersBuffer: try makeFloatBuffer(manifest.atlas.fNumbers, label: "LensPack.FNumbers"),
            defocusAxisBuffer: try makeFloatBuffer(manifest.atlas.defocusCoCRadiusMM, label: "LensPack.DefocusAxis"),
            fieldAxisBuffer: try makeFloatBuffer(manifest.atlas.fieldHeightsNorm, label: "LensPack.FieldAxis"),
            distortionLUTBuffer: try makeFloatBuffer(distLUT, label: "LensPack.DistortionLUT"),
            numFocus: numFocus,
            numF: numF,
            numDefocus: numDefocus,
            numField: numField,
            kernelSize: kernelH,
            distortionLUTCount: distLUT.count,
            focusDistancesM: focusDistancesM
        )
    }

    /// The part of the atlas one render reads: every focus plane of the f-number bracket.
    /// Layout `[numFocus][numF (1 or 2)][numDefocus][numField]`, with matching half-extent / flux buffers.
    public struct ActiveAtlas: @unchecked Sendable {
        public let texture: MTLTexture
        public let halfExtentBuffer: MTLBuffer
        public let relativeFluxBuffer: MTLBuffer
        /// f-number slices held (1 or 2) and the local indices of the bracket.
        public let numF: Int
        public let fIndex0: UInt32
        public let fIndex1: UInt32
        let globalF: [Int]
    }

    /// Uploads (or returns the cached) atlas subset for the f-number bracket `fIndex0...fIndex1`.
    public func activeAtlas(fIndex0: UInt32, fIndex1: UInt32) throws -> ActiveAtlas {
        let globalF = fIndex1 != fIndex0 ? [Int(fIndex0), Int(fIndex1)] : [Int(fIndex0)]
        subsetLock.lock()
        defer { subsetLock.unlock() }
        if let cached = cachedSubset, cached.globalF == globalF { return cached }
        cachedSubset = nil  // release the previous subset before allocating the next one

        let perF = numDefocus * numField
        let slices = numFocus * globalF.count * perF
        let bytesPerRow = kernelSize * 4 * MemoryLayout<UInt16>.stride
        let bytesPerSlice = bytesPerRow * kernelSize

        let texDesc = MTLTextureDescriptor()
        texDesc.textureType = .type2DArray
        texDesc.pixelFormat = .rgba16Float
        texDesc.width = kernelSize
        texDesc.height = kernelSize
        texDesc.arrayLength = slices
        texDesc.usage = [.shaderRead]
        texDesc.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: texDesc) else {
            throw BokehError.textureAllocationFailed("PSF atlas subset (\(kernelSize)x\(kernelSize)x\(slices))")
        }
        texture.label = "LensPack.\(id).PSFAtlas.F\(globalF.map(String.init).joined(separator: "-"))"

        let fullHE = sliceHalfExtentBuffer.contents().assumingMemoryBound(to: Float.self)
        let fullRF = sliceRelativeFluxBuffer.contents().assumingMemoryBound(to: Float.self)
        var he = [Float](), rf = [Float]()
        he.reserveCapacity(slices)
        rf.reserveCapacity(slices)
        let region = MTLRegionMake2D(0, 0, kernelSize, kernelSize)
        atlasData.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var dst = 0
            for foc in 0..<numFocus {
                for f in globalF {
                    for local in 0..<perF {
                        let src = (foc * numF + f) * perF + local
                        texture.replace(region: region, mipmapLevel: 0, slice: dst,
                                        withBytes: base.advanced(by: src * bytesPerSlice),
                                        bytesPerRow: bytesPerRow, bytesPerImage: bytesPerSlice)
                        he.append(fullHE[src])
                        rf.append(fullRF[src])
                        dst += 1
                    }
                }
            }
        }
        guard let heBuf = device.makeBuffer(bytes: he, length: he.count * 4, options: .storageModeShared),
              let rfBuf = device.makeBuffer(bytes: rf, length: rf.count * 4, options: .storageModeShared) else {
            throw BokehError.textureAllocationFailed("PSF atlas subset metadata")
        }
        let subset = ActiveAtlas(
            texture: texture, halfExtentBuffer: heBuf, relativeFluxBuffer: rfBuf,
            numF: globalF.count, fIndex0: 0, fIndex1: UInt32(globalF.count - 1), globalF: globalF
        )
        cachedSubset = subset
        return subset
    }

    /// Drops the cached GPU atlas subset (memory pressure).
    public func releaseActiveAtlas() {
        subsetLock.lock()
        cachedSubset = nil
        subsetLock.unlock()
    }

    /// Interpolates the bracketed f-number indices and blend factor `[0, 1]` for a working aperture.
    public func fNumberLookup(for requestedFNumber: Float) -> (f0: UInt32, f1: UInt32, tf: Float) {
        let arr = manifest.atlas.fNumbers
        let clamped = max(requestedFNumber, manifest.lens.maxFNumber)
        if clamped <= arr.first ?? clamped {
            return (0, 0, 0.0)
        }
        if clamped >= arr.last ?? clamped {
            let last = UInt32(max(arr.count - 1, 0))
            return (last, last, 0.0)
        }
        for i in 0..<(arr.count - 1) {
            if clamped >= arr[i] && clamped <= arr[i + 1] {
                let denom = max(arr[i + 1] - arr[i], 1e-5)
                return (UInt32(i), UInt32(i + 1), (clamped - arr[i]) / denom)
            }
        }
        let last = UInt32(max(arr.count - 1, 0))
        return (last, last, 0.0)
    }

    /// Computes the true maximum physical PSF half-extent (in mm) across all focus & field slices
    /// for the active f-stop bracket, accounting for linear extrapolation when `maxCoCRadiusMM`
    /// exceeds the baked defocus axis bounds (matching `sampleActivePSF` on GPU).
    public func maxPSFExtentMM(
        forMaxCoC maxCoCRadiusMM: Float,
        fIndex0: UInt32,
        fIndex1: UInt32,
        fBlend: Float
    ) -> Float {
        let defocusArr = manifest.atlas.defocusCoCRadiusMM
        guard !defocusArr.isEmpty, numDefocus > 0, numField > 0 else {
            return maxCoCRadiusMM * 1.4
        }
        let ptr = sliceHalfExtentBuffer.contents().assumingMemoryBound(to: Float.self)
        let strideF = numDefocus * numField
        let strideFocus = numF * strideF
        let f0 = Int(fIndex0)
        let f1 = Int(fIndex1)

        var maxExtent: Float = maxCoCRadiusMM
        for foc in 0..<numFocus {
            for d in 0..<numDefocus {
                let cAxis = defocusArr[d]
                let absAxis = abs(cAxis)
                // Extrapolation scale applied on extreme slices when maxCoCRadiusMM > |cAxis|
                let isExtreme = (d == 0 || d == numDefocus - 1)
                let extraScale: Float = (isExtreme && maxCoCRadiusMM > absAxis && absAxis > 1e-5)
                    ? (maxCoCRadiusMM / absAxis)
                    : 1.0
                for h in 0..<numField {
                    let slice = d * numField + h
                    let v0 = ptr[foc * strideFocus + f0 * strideF + slice]
                    let v1 = (f1 != f0 && fBlend > 1e-4)
                        ? ptr[foc * strideFocus + f1 * strideF + slice]
                        : v0
                    let blended = v0 + (v1 - v0) * fBlend
                    let scaled = blended * extraScale
                    if scaled.isFinite {
                        maxExtent = max(maxExtent, scaled)
                    }
                }
            }
        }
        return maxExtent
    }
}
