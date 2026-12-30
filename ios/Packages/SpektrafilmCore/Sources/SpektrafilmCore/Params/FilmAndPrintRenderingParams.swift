public enum GrainModel: String, Codable, Sendable, Equatable {
    case dyeCloud = "dye_cloud"
}

public struct GrainParams: Codable, Sendable, Equatable {
    public var active: Bool
    public let model: GrainModel
    public var sublayersActive: Bool
    public var agxParticleAreaUM2: Double
    public var agxParticleScale: SIMD3<Double>
    public var agxParticleScaleLayers: SIMD3<Double>
    public var densityMin: SIMD3<Double>
    public var uniformity: SIMD3<Double>
    public var blur: Double
    public var blurDyeCloudsUM: Double
    public var microStructure: SIMD2<Double>
    public var nSubLayers: Int

    enum CodingKeys: String, CodingKey {
        case active
        case model
        case sublayersActive = "sublayers_active"
        case agxParticleAreaUM2 = "agx_particle_area_um2"
        case agxParticleScale = "agx_particle_scale"
        case agxParticleScaleLayers = "agx_particle_scale_layers"
        case densityMin = "density_min"
        case uniformity
        case blur
        case blurDyeCloudsUM = "blur_dye_clouds_um"
        case microStructure = "micro_structure"
        case nSubLayers = "n_sub_layers"
    }

    public init(
        active: Bool = true,
        sublayersActive: Bool = true,
        agxParticleAreaUM2: Double = 0.2,
        agxParticleScale: SIMD3<Double> = SIMD3(1.6, 1.6, 3.2),
        agxParticleScaleLayers: SIMD3<Double> = SIMD3(2.0, 1.0, 0.5),
        densityMin: SIMD3<Double> = SIMD3(0.03, 0.03, 0.03),
        uniformity: SIMD3<Double> = SIMD3(0.97, 0.99, 0.97),
        blur: Double = 0.65,
        blurDyeCloudsUM: Double = 1.0,
        microStructure: SIMD2<Double> = SIMD2(0.2, 30.0),
        nSubLayers: Int = 1
    ) {
        self.active = active
        self.model = .dyeCloud
        self.sublayersActive = sublayersActive
        self.agxParticleAreaUM2 = agxParticleAreaUM2
        self.agxParticleScale = agxParticleScale
        self.agxParticleScaleLayers = agxParticleScaleLayers
        self.densityMin = densityMin
        self.uniformity = uniformity
        self.blur = blur
        self.blurDyeCloudsUM = blurDyeCloudsUM
        self.microStructure = microStructure
        self.nSubLayers = nSubLayers
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let def = GrainParams()
        self.active = try c.decodeIfPresent(Bool.self, forKey: .active) ?? def.active
        self.model = try c.decode(GrainModel.self, forKey: .model)
        self.sublayersActive = try c.decodeIfPresent(Bool.self, forKey: .sublayersActive) ?? def.sublayersActive
        self.agxParticleAreaUM2 = try c.decodeIfPresent(Double.self, forKey: .agxParticleAreaUM2) ?? def.agxParticleAreaUM2
        self.agxParticleScale = try c.decodeIfPresent(SIMD3<Double>.self, forKey: .agxParticleScale) ?? def.agxParticleScale
        self.agxParticleScaleLayers = try c.decodeIfPresent(SIMD3<Double>.self, forKey: .agxParticleScaleLayers) ?? def.agxParticleScaleLayers
        self.densityMin = try c.decodeIfPresent(SIMD3<Double>.self, forKey: .densityMin) ?? def.densityMin
        self.uniformity = try c.decodeIfPresent(SIMD3<Double>.self, forKey: .uniformity) ?? def.uniformity
        self.blur = try c.decodeIfPresent(Double.self, forKey: .blur) ?? def.blur
        self.blurDyeCloudsUM = try c.decodeIfPresent(Double.self, forKey: .blurDyeCloudsUM) ?? def.blurDyeCloudsUM
        self.microStructure = try c.decodeIfPresent(SIMD2<Double>.self, forKey: .microStructure) ?? def.microStructure
        self.nSubLayers = try c.decodeIfPresent(Int.self, forKey: .nSubLayers) ?? def.nSubLayers
    }
}

public struct HalationParams: Codable, Sendable, Equatable {
    public var active: Bool
    public var scatterAmount: Double
    public var scatterSpatialScale: Double
    public var halationAmount: Double
    public var halationSpatialScale: Double
    public var scatterCoreUM: SIMD3<Double>
    public var scatterTailUM: SIMD3<Double>
    public var scatterTailWeight: SIMD3<Double>
    public var boostEV: Double
    public var boostRange: Double
    public var protectEV: Double
    public var halationStrength: SIMD3<Double>
    public var halationFirstSigmaUM: SIMD3<Double>
    public var halationNBounces: Int
    public var halationBounceDecay: Double
    public var halationRenormalize: Bool

    enum CodingKeys: String, CodingKey {
        case active
        case scatterAmount = "scatter_amount"
        case scatterSpatialScale = "scatter_spatial_scale"
        case halationAmount = "halation_amount"
        case halationSpatialScale = "halation_spatial_scale"
        case scatterCoreUM = "scatter_core_um"
        case scatterTailUM = "scatter_tail_um"
        case scatterTailWeight = "scatter_tail_weight"
        case boostEV = "boost_ev"
        case boostRange = "boost_range"
        case protectEV = "protect_ev"
        case halationStrength = "halation_strength"
        case halationFirstSigmaUM = "halation_first_sigma_um"
        case halationNBounces = "halation_n_bounces"
        case halationBounceDecay = "halation_bounce_decay"
        case halationRenormalize = "halation_renormalize"
    }

    public init(
        active: Bool = true,
        scatterAmount: Double = 1.0,
        scatterSpatialScale: Double = 1.0,
        halationAmount: Double = 1.0,
        halationSpatialScale: Double = 1.0,
        scatterCoreUM: SIMD3<Double> = SIMD3(2.2, 2.0, 1.6),
        scatterTailUM: SIMD3<Double> = SIMD3(9.3, 9.7, 9.1),
        scatterTailWeight: SIMD3<Double> = SIMD3(0.78, 0.65, 0.67),
        boostEV: Double = 0.0,
        boostRange: Double = 0.3,
        protectEV: Double = 4.0,
        halationStrength: SIMD3<Double> = SIMD3(0.05, 0.015, 0.0),
        halationFirstSigmaUM: SIMD3<Double> = SIMD3(65.0, 65.0, 65.0),
        halationNBounces: Int = 3,
        halationBounceDecay: Double = 0.5,
        halationRenormalize: Bool = true
    ) {
        self.active = active
        self.scatterAmount = scatterAmount
        self.scatterSpatialScale = scatterSpatialScale
        self.halationAmount = halationAmount
        self.halationSpatialScale = halationSpatialScale
        self.scatterCoreUM = scatterCoreUM
        self.scatterTailUM = scatterTailUM
        self.scatterTailWeight = scatterTailWeight
        self.boostEV = boostEV
        self.boostRange = boostRange
        self.protectEV = protectEV
        self.halationStrength = halationStrength
        self.halationFirstSigmaUM = halationFirstSigmaUM
        self.halationNBounces = halationNBounces
        self.halationBounceDecay = halationBounceDecay
        self.halationRenormalize = halationRenormalize
    }
}

public struct DirCouplersParams: Codable, Sendable, Equatable {
    public var active: Bool
    public var amount: Double
    public var inhibitionSamelayer: Double
    public var inhibitionInterlayer: Double
    public var gammaSamelayerRGB: SIMD3<Double>
    public var gammaInterlayerRToGB: SIMD2<Double>
    public var gammaInterlayerGToRB: SIMD2<Double>
    public var gammaInterlayerBToRG: SIMD2<Double>
    public var diffusionSizeUM: Double
    public var diffusionTailUM: Double
    public var diffusionTailWeight: Double

    enum CodingKeys: String, CodingKey {
        case active
        case amount
        case inhibitionSamelayer = "inhibition_samelayer"
        case inhibitionInterlayer = "inhibition_interlayer"
        case gammaSamelayerRGB = "gamma_samelayer_rgb"
        case gammaInterlayerRToGB = "gamma_interlayer_r_to_gb"
        case gammaInterlayerGToRB = "gamma_interlayer_g_to_rb"
        case gammaInterlayerBToRG = "gamma_interlayer_b_to_rg"
        case diffusionSizeUM = "diffusion_size_um"
        case diffusionTailUM = "diffusion_tail_um"
        case diffusionTailWeight = "diffusion_tail_weight"
    }

    public init(
        active: Bool = true,
        amount: Double = 1.0,
        inhibitionSamelayer: Double = 1.0,
        inhibitionInterlayer: Double = 1.0,
        gammaSamelayerRGB: SIMD3<Double> = SIMD3(0.341, 0.324, 0.273),
        gammaInterlayerRToGB: SIMD2<Double> = SIMD2(0.355, 0.305),
        gammaInterlayerGToRB: SIMD2<Double> = SIMD2(0.154, 0.358),
        gammaInterlayerBToRG: SIMD2<Double> = SIMD2(0.171, 0.225),
        diffusionSizeUM: Double = 20.0,
        diffusionTailUM: Double = 200.0,
        diffusionTailWeight: Double = 0.06
    ) {
        self.active = active
        self.amount = amount
        self.inhibitionSamelayer = inhibitionSamelayer
        self.inhibitionInterlayer = inhibitionInterlayer
        self.gammaSamelayerRGB = gammaSamelayerRGB
        self.gammaInterlayerRToGB = gammaInterlayerRToGB
        self.gammaInterlayerGToRB = gammaInterlayerGToRB
        self.gammaInterlayerBToRG = gammaInterlayerBToRG
        self.diffusionSizeUM = diffusionSizeUM
        self.diffusionTailUM = diffusionTailUM
        self.diffusionTailWeight = diffusionTailWeight
    }
}

public struct GlareParams: Codable, Sendable, Equatable {
    public var active: Bool
    public var percent: Double
    public var roughness: Double
    public var blur: Double

    public init(
        active: Bool = true,
        percent: Double = 0.03,
        roughness: Double = 0.7,
        blur: Double = 0.5
    ) {
        self.active = active
        self.percent = percent
        self.roughness = roughness
        self.blur = blur
    }
}

public struct FilmRenderingParams: Codable, Sendable, Equatable {
    public var densityCurveGamma: Double
    public var grain: GrainParams
    public var halation: HalationParams
    public var dirCouplers: DirCouplersParams
    public var glare: GlareParams

    enum CodingKeys: String, CodingKey {
        case densityCurveGamma = "density_curve_gamma"
        case grain
        case halation
        case dirCouplers = "dir_couplers"
        case glare
    }

    public init(
        densityCurveGamma: Double = 1.0,
        grain: GrainParams = GrainParams(),
        halation: HalationParams = HalationParams(),
        dirCouplers: DirCouplersParams = DirCouplersParams(),
        glare: GlareParams = GlareParams()
    ) {
        self.densityCurveGamma = densityCurveGamma
        self.grain = grain
        self.halation = halation
        self.dirCouplers = dirCouplers
        self.glare = glare
    }
}

public struct PrintRenderingParams: Codable, Sendable, Equatable {
    public var glare: GlareParams
    public var densityCurvesMorph: PrintCurvesMorphParams

    enum CodingKeys: String, CodingKey {
        case glare
        case densityCurvesMorph = "density_curves_morph"
    }

    public init(
        glare: GlareParams = GlareParams(),
        densityCurvesMorph: PrintCurvesMorphParams = PrintCurvesMorphParams(active: false)
    ) {
        self.glare = glare
        self.densityCurvesMorph = densityCurvesMorph
    }
}
