import CoreGraphics
import Foundation
import ImageIO
import Metal
import simd
import XCTest
@testable import SpektrafilmCore

final class PhysicsModuleTests: XCTestCase {

    func testDownscaleEmptySourcePreservesEmptyBuffer() {
        let empty = ImageBuffer(width: 0, height: 2, channels: 4)
        XCTAssertEqual(empty.downscaled(toWidth: 3, height: 2), empty)

        let image = ImageBuffer(width: 2, height: 2, repeating: 0.5)
        XCTAssertTrue(image.downscaled(toWidth: 0, height: 1).isEmpty)
        XCTAssertEqual(image.downscaled(toWidth: 1, height: 1).data, [0.5, 0.5, 0.5])
    }

    func testLoadAll28ProfilesAndCheckConsistentShapes() throws {
        let repo = ProfileRepository.shared
        XCTAssertEqual(repo.allProfileSlugs.count, 28, "Expected 28 bundled film & print profiles")
        XCTAssertGreaterThan(repo.filmProfiles.count, 0)
        XCTAssertGreaterThan(repo.printProfiles.count, 0)
        XCTAssertEqual(repo.filmProfiles.count + repo.printProfiles.count, 28)

        for slug in repo.allProfileSlugs {
            let profile = try repo.profile(named: slug)
            let k = profile.data.logExposure.count
            let nWl = profile.data.wavelengths.count
            XCTAssertGreaterThan(k, 1, "Empty logExposure for \(slug)")
            XCTAssertEqual(nWl, 81, "Expected 81 wavelengths for \(slug)")
            XCTAssertEqual(profile.data.densityCurves.count, k, slug)
            XCTAssertTrue(profile.data.densityCurves.allSatisfy { $0.count == 3 }, slug)
            XCTAssertEqual(profile.data.logSensitivity.count, nWl, slug)
            XCTAssertTrue(profile.data.logSensitivity.allSatisfy { $0.count == 3 }, slug)
            XCTAssertEqual(profile.data.channelDensity.count, nWl, slug)
            XCTAssertTrue(profile.data.channelDensity.allSatisfy { $0.count == 3 }, slug)
            XCTAssertEqual(profile.data.baseDensity.count, nWl, slug)
            XCTAssertEqual(profile.data.midscaleNeutralDensity.count, nWl, slug)
            XCTAssertNotNil(
                SpectralTables.shared.illuminant(profile.info.referenceIlluminant),
                "Missing reference_illuminant '\(profile.info.referenceIlluminant)' for \(slug)"
            )
            XCTAssertNotNil(
                SpectralTables.shared.illuminant(profile.info.viewingIlluminant),
                "Missing viewing_illuminant '\(profile.info.viewingIlluminant)' for \(slug)"
            )
        }
    }

    func testAllIlluminantsAndColorSpaces() {
        let tables = SpectralTables.shared
        XCTAssertEqual(tables.wavelengths.count, 81)
        XCTAssertEqual(tables.wavelengths.first, 380.0)
        XCTAssertEqual(tables.wavelengths.last, 780.0)
        XCTAssertEqual(tables.cmfsCIE1931_2Deg.count, 81)
        XCTAssertEqual(tables.lmsStockmanSharpe2Deg.count, 81)
        XCTAssertEqual(tables.mallett2019Basis.count, 81)

        let requiredIlluminants = ["D50", "D55", "D65", "T", "K75P", "TH-KG3", "TH-KG3-L", "E", "A", "D75"]
        for name in requiredIlluminants {
            let illu = Illuminants.standardIlluminant(name)
            XCTAssertEqual(illu.count, 81, "Illuminant \(name) should have 81 wavelengths")
            XCTAssertTrue(illu.allSatisfy { $0.isFinite && $0 >= 0.0 }, "Illuminant \(name) must be finite non-negative")
            let xy = Illuminants.illuminantXY(name)
            XCTAssertTrue(xy.x > 0.1 && xy.x < 0.7 && xy.y > 0.1 && xy.y < 0.7, "Invalid xy for \(name): \(xy)")
        }

        // Dynamic blackbody illuminant e.g. 5500K
        let bb = Illuminants.standardIlluminant("5500K")
        XCTAssertEqual(bb.count, 81)
        XCTAssertTrue(bb.max() ?? 0 > 0.0)

        let requiredSpaces = ["sRGB", "Display P3", "ProPhoto RGB", "ITU-R BT.2020", "ACES2065-1", "ACEScg"]
        for cs in requiredSpaces {
            XCTAssertNotNil(tables.colorSpace(cs), "Missing color space \(cs)")
        }
    }

    func testFiltersAndNeutralPrintFiltersLoad() {
        let filters = FilterRepository.shared
        XCTAssertEqual(filters.wavelengths.count, 81)
        XCTAssertEqual(filters.customDichroics.count, 81)
        XCTAssertEqual(filters.thorlabsDichroics.count, 81)
        XCTAssertEqual(filters.edmundOpticsDichroics.count, 81)
        XCTAssertEqual(filters.durstDigitalLightDichroics.count, 81)
        for dichroics in [filters.customDichroics, filters.thorlabsDichroics] {
            for row in dichroics {
                XCTAssertEqual(row.count, 3)
                XCTAssertTrue(row.allSatisfy { $0.isFinite && $0 >= -0.01 && $0 <= 1.01 })
            }
        }
        for dichroics in [filters.edmundOpticsDichroics, filters.durstDigitalLightDichroics] {
            var finiteCount = 0
            for row in dichroics {
                XCTAssertEqual(row.count, 3)
                for v in row where !v.isNaN {
                    finiteCount += 1
                    XCTAssertTrue(v >= -0.01 && v <= 1.01, "Unexpected out-of-range filter transmittance: \(v)")
                }
            }
            XCTAssertGreaterThan(finiteCount, 200, "Expected majority of Akima-interpolated dichroic points to be in-range")
        }
        for single in [filters.schottKG1, filters.schottKG3, filters.schottKG5, filters.canon24f28IS] {
            XCTAssertEqual(single.count, 81)
            XCTAssertTrue(single.allSatisfy { $0.isFinite && $0 >= 0.0 && $0 <= 1.0001 })
        }

        let npf = filters.neutralPrintFilter(
            printStock: "kodak_portra_endura",
            illuminant: "TH-KG3",
            filmStock: "kodak_portra_400"
        )
        XCTAssertNotNil(npf, "Expected neutral print filter for kodak_portra_endura / TH-KG3 / kodak_portra_400")
        if let npf {
            XCTAssertTrue(npf.c.isFinite && npf.m.isFinite && npf.y.isFinite)
        }
    }

    func testHanatos2025AndMallett2019SpectralUpsampling() throws {
        let profile = try ProfileRepository.shared.profile(named: "kodak_portra_400")
        let sensitivity = profile.data.logSensitivity.map { row in
            row.map { val -> Double in
                let s = pow(10.0, val)
                return s.isNaN ? 0.0 : s
            }
        }

        let input = DoubleImage(
            width: 4,
            height: 2,
            channels: 3,
            data: [
                0.18, 0.18, 0.18,
                0.80, 0.20, 0.10,
                0.10, 0.75, 0.20,
                0.10, 0.20, 0.85,
                0.01, 0.01, 0.01,
                0.50, 0.50, 0.50,
                0.95, 0.95, 0.95,
                0.35, 0.60, 0.40,
            ]
        )

        let adaptation = profile.hanatos2025Adaptation(spectralGaussianBlur: 0.0)
        let tcLut = SpectralUpsampling.computeHanatos2025TCLut(
            sensitivity: sensitivity,
            adaptation: adaptation,
            gamutCompress: InputGamutCompressSpec(active: true, algorithm: "xy")
        )
        XCTAssertEqual(tcLut.width, 192)
        XCTAssertEqual(tcLut.height, 192)

        let rawHanatos = SpectralUpsampling.rgbToRawHanatos2025(
            input,
            sensitivity: sensitivity,
            colorSpace: "sRGB",
            applyCCTFDecoding: false,
            referenceIlluminant: profile.info.referenceIlluminant,
            tcLut: tcLut
        )
        let rawMallett = SpectralUpsampling.rgbToRawMallett2019(
            input,
            sensitivity: sensitivity,
            colorSpace: "sRGB",
            applyCCTFDecoding: false,
            referenceIlluminant: profile.info.referenceIlluminant
        )

        XCTAssertEqual(rawHanatos.data.count, input.data.count)
        XCTAssertEqual(rawMallett.data.count, input.data.count)
        XCTAssertTrue(rawHanatos.data.allSatisfy { $0.isFinite && $0 >= 0.0 })
        XCTAssertTrue(rawMallett.data.allSatisfy { $0.isFinite && $0 >= 0.0 })

        // Verify midgray (pixel 0 = 0.18, 0.18, 0.18) maps to positive, reasonably balanced film raw values in both methods
        // (note: kodak_portra_400 reference_illuminant is D55 while sRGB gray is D65, plus Hanatos applies window adaptation)
        XCTAssertGreaterThan(rawHanatos.data[0], 0.5)
        XCTAssertGreaterThan(rawMallett.data[0], 0.5)
        XCTAssertEqual(rawHanatos.data[0], rawHanatos.data[1], accuracy: 0.15)
        XCTAssertEqual(rawHanatos.data[1], rawHanatos.data[2], accuracy: 0.15)
        XCTAssertEqual(rawMallett.data[0], rawMallett.data[1], accuracy: 0.15)
        XCTAssertEqual(rawMallett.data[1], rawMallett.data[2], accuracy: 0.15)
        // Bright gray (pixel 6 = 0.95) > midgray (pixel 0 = 0.18) > dark gray (pixel 4 = 0.01)
        XCTAssertGreaterThan(rawHanatos.data[6 * 3], rawHanatos.data[0])
        XCTAssertGreaterThan(rawHanatos.data[0], rawHanatos.data[4 * 3])
        XCTAssertGreaterThan(rawMallett.data[6 * 3], rawMallett.data[0])
        XCTAssertGreaterThan(rawMallett.data[0], rawMallett.data[4 * 3])

        // Also test full SimulationPipeline with mallett2019
        var params = try ParamsBuilder.createParams()
        params.settings.rgbToRawMethod = "mallett2019"
        params.debug.deactivateSpatialEffects = true
        params.debug.deactivateStochasticEffects = true
        params = ParamsBuilder.digestParams(params)
        let mallettOut = try SimulationPipeline(params: params).process(input)
        XCTAssertEqual(mallettOut.data.count, input.data.count)
        XCTAssertTrue(mallettOut.data.allSatisfy(\.isFinite))
    }

    func testDirCouplers() {
        let noInter = DirCouplersParams(inhibitionInterlayer: 0.0)
        let diagMat = Couplers.computeDirCouplersMatrix(noInter)
        XCTAssertEqual(diagMat.r0.y, 0.0, accuracy: 1e-12)
        XCTAssertEqual(diagMat.r0.z, 0.0, accuracy: 1e-12)
        XCTAssertEqual(diagMat.r1.x, 0.0, accuracy: 1e-12)
        XCTAssertEqual(diagMat.r1.z, 0.0, accuracy: 1e-12)
        XCTAssertEqual(diagMat.r2.x, 0.0, accuracy: 1e-12)
        XCTAssertEqual(diagMat.r2.y, 0.0, accuracy: 1e-12)

        let n = 100
        let logExposure = (0..<n).map { -3.0 + 4.0 * Double($0) / Double(n - 1) }
        let densityCurves: [[Double]] = logExposure.map { le in
            [
                min(max(le + 1.8, 0.0), 2.4),
                min(max(le + 1.6, 0.0), 2.2),
                min(max(le + 1.4, 0.0), 2.0),
            ]
        }

        let zeroMat = Couplers.computeDirCouplersMatrix(DirCouplersParams(inhibitionSamelayer: 0.0, inhibitionInterlayer: 0.0))
        let unchangedCurves = Couplers.computeDensityCurvesBeforeDirCouplers(
            densityCurves: densityCurves,
            logExposure: logExposure,
            dirCouplersMatrix: zeroMat
        )
        for j in 0..<n {
            for c in 0..<3 {
                XCTAssertEqual(unchangedCurves[j][c], densityCurves[j][c], accuracy: 1e-10)
            }
        }

        let logRaw = DoubleImage(width: 4, height: 4, channels: 3, data: (0..<16).flatMap { _ in [-0.8, -1.0, -0.8] })
        for profileType in ["negative", "positive"] {
            let densityCMY = DensityCurves.interpolateExposureToDensity(
                logRaw,
                densityCurves: densityCurves,
                logExposure: logExposure,
                gammaFactor: SIMD3(repeating: 1.1)
            )
            let dirParams = DirCouplersParams(
                active: true,
                amount: 0.7,
                inhibitionSamelayer: 0.9,
                inhibitionInterlayer: 1.1,
                gammaSamelayerRGB: SIMD3(0.5, 0.4, 0.3),
                gammaInterlayerRToGB: SIMD2(0.3, 0.25),
                gammaInterlayerGToRB: SIMD2(0.2, 0.25),
                gammaInterlayerBToRG: SIMD2(0.15, 0.2),
                diffusionSizeUM: 6.0
            )
            let result = Couplers.applyDensityCorrectionDirCouplers(
                densityCMY: densityCMY,
                logRaw: logRaw,
                pixelSizeUM: 2.0,
                logExposure: logExposure,
                densityCurves: densityCurves,
                dirCouplers: dirParams,
                profileType: profileType,
                gammaFactor: 1.1
            )
            XCTAssertEqual(result.data.count, densityCMY.data.count)
            XCTAssertTrue(result.data.allSatisfy(\.isFinite))
            // Active couplers should measurably alter density compared to no-coupler density
            let maxDiff = zip(result.data, densityCMY.data).map { abs($0 - $1) }.max() ?? 0.0
            XCTAssertGreaterThan(maxDiff, 1e-3, "DIR couplers should alter density for \(profileType)")
        }
    }

    func testHalation() {
        let w = 21, h = 21
        var data = [Double](repeating: 0.01, count: w * h * 3)
        let centerIdx = (10 * w + 10) * 3
        data[centerIdx] = 5.0
        data[centerIdx + 1] = 5.0
        data[centerIdx + 2] = 5.0
        let img = DoubleImage(width: w, height: h, channels: 3, data: data)

        let inactive = HalationParams(active: false)
        let unchanged = Diffusion.applyHalationUM(img, halation: inactive, pixelSizeUM: 10.0)
        XCTAssertEqual(unchanged.data, img.data)

        let active = HalationParams(
            active: true,
            scatterAmount: 1.0,
            halationAmount: 1.0,
            halationStrength: SIMD3(0.30, 0.10, 0.015),
            halationFirstSigmaUM: SIMD3(65.0, 65.0, 65.0),
            halationNBounces: 3,
            halationBounceDecay: 0.5,
            halationRenormalize: true
        )
        let halated = Diffusion.applyHalationUM(img, halation: active, pixelSizeUM: 10.0)
        XCTAssertTrue(halated.data.allSatisfy { $0.isFinite && $0 >= 0.0 })

        // Neighbor 6 pixels (60 um) away from highlight should receive red > green > blue halation
        let neighborIdx = (10 * w + 16) * 3
        XCTAssertGreaterThan(halated.data[neighborIdx], img.data[neighborIdx])
        XCTAssertGreaterThan(halated.data[neighborIdx], halated.data[neighborIdx + 1])
        XCTAssertGreaterThan(halated.data[neighborIdx + 1], halated.data[neighborIdx + 2])
    }

    func testSeededDeterministicGrain() {
        let w = 8, h = 8
        let density = DoubleImage(width: w, height: h, channels: 3, data: (0..<(w * h)).flatMap { _ in [0.35, 0.55, 0.75] })
        let k = 10
        let densityCurves: [[Double]] = (0..<k).map { i in
            let t = Double(i) / Double(k - 1)
            return [2.1 * t, 1.9 * t, 1.7 * t]
        }
        let densityCurvesLayers: [[[Double]]] = densityCurves.map { row in
            [
                [row[0] * 0.55, row[1] * 0.50, row[2] * 0.45],
                [row[0] * 0.30, row[1] * 0.33, row[2] * 0.35],
                [row[0] * 0.15, row[1] * 0.17, row[2] * 0.20],
            ]
        }

        // Bypassed / inactive returns exact input
        let inactive = Grain.applyGrain(
            density, pixelSizeUM: 4.0, grain: GrainParams(active: false),
            densityCurves: densityCurves, densityCurvesLayers: densityCurvesLayers, profileType: "negative"
        )
        XCTAssertEqual(inactive.data, density.data)
        let bypassed = Grain.applyGrain(
            density, pixelSizeUM: 4.0, grain: GrainParams(active: true),
            densityCurves: densityCurves, densityCurvesLayers: densityCurvesLayers, profileType: "negative",
            bypassGrain: true
        )
        XCTAssertEqual(bypassed.data, density.data)

        // Seeded determinism across both single-layer and sublayer modes, negative & positive
        for sublayers in [false, true] {
            for profileType in ["negative", "positive"] {
                let grain = GrainParams(active: true, sublayersActive: sublayers, blur: 0.5, blurDyeCloudsUM: 0.5)
                let run1 = Grain.applyGrain(
                    density, pixelSizeUM: 4.0, grain: grain,
                    densityCurves: densityCurves, densityCurvesLayers: densityCurvesLayers,
                    profileType: profileType, fixedSeed: 42
                )
                let run2 = Grain.applyGrain(
                    density, pixelSizeUM: 4.0, grain: grain,
                    densityCurves: densityCurves, densityCurvesLayers: densityCurvesLayers,
                    profileType: profileType, fixedSeed: 42
                )
                let runDiffSeed = Grain.applyGrain(
                    density, pixelSizeUM: 4.0, grain: grain,
                    densityCurves: densityCurves, densityCurvesLayers: densityCurvesLayers,
                    profileType: profileType, fixedSeed: 12345
                )
                XCTAssertEqual(run1.data, run2.data, "Seeded grain must be deterministic (sublayers=\(sublayers), \(profileType))")
                XCTAssertNotEqual(run1.data, runDiffSeed.data, "Different seeds must produce different grain")
                XCTAssertNotEqual(run1.data, density.data, "Active grain must perturb density")
            }
        }
    }

    func testDiffusionFilters() {
        let w = 25, h = 25
        var data = [Double](repeating: 0.02, count: w * h * 3)
        let cIdx = (12 * w + 12) * 3
        data[cIdx] = 4.0
        data[cIdx + 1] = 4.0
        data[cIdx + 2] = 4.0
        let img = DoubleImage(width: w, height: h, channels: 3, data: data)

        let off = Diffusion.applyDiffusionFilterUM(img, diffusionFilter: DiffusionFilterParams(active: false), pixelSizeUM: 10.0)
        XCTAssertEqual(off.data, img.data)

        for family in ["glimmerglass", "black_pro_mist", "pro_mist", "cinebloom"] {
            let params = DiffusionFilterParams(active: true, filterFamily: family, strength: 1.0, spatialScale: 1.0)
            let filtered = Diffusion.applyDiffusionFilterUM(img, diffusionFilter: params, pixelSizeUM: 10.0)
            XCTAssertEqual(filtered.data.count, img.data.count)
            XCTAssertTrue(filtered.data.allSatisfy { $0.isFinite && $0 >= 0.0 })
            let neighborIdx = (12 * w + 14) * 3
            XCTAssertGreaterThan(filtered.data[neighborIdx], img.data[neighborIdx], "Family \(family) should bloom highlight into neighbor")
        }
    }

    func testPrintCurvesMorph() {
        let model = DensityCurvesModel(
            centers: [
                [-1.2, -0.2, 0.8],
                [-1.1, -0.1, 0.9],
                [-1.0, 0.0, 1.0],
            ],
            amplitudes: [
                [0.25, 0.35, 0.30],
                [0.22, 0.34, 0.33],
                [0.20, 0.32, 0.36],
            ],
            sigmas: [
                [0.30, 0.25, 0.35],
                [0.28, 0.24, 0.34],
                [0.26, 0.23, 0.33],
            ]
        )

        for profileType in ["positive", "negative"] {
            let baseline = MorphCurves.applyPrintCurvesMorph(
                logExposure: [0.0],
                densityCurvesModel: model,
                morphParams: PrintCurvesMorphParams(active: true),
                profileType: profileType
            )
            let exhausted = MorphCurves.applyPrintCurvesMorph(
                logExposure: [0.0],
                densityCurvesModel: model,
                morphParams: PrintCurvesMorphParams(active: true, developerExhaustion: 0.35),
                profileType: profileType
            )
            for c in 0..<3 {
                XCTAssertEqual(exhausted[0][c], baseline[0][c], accuracy: 1e-9, "Developer exhaustion should preserve midgray at logE=0 (\(profileType))")
            }

            let leGrid = [-1.0, -0.5, 0.0, 0.5, 1.0]
            let highGamma = MorphCurves.applyPrintCurvesMorph(
                logExposure: leGrid,
                densityCurvesModel: model,
                morphParams: PrintCurvesMorphParams(active: true, gammaFactor: 1.5),
                profileType: profileType
            )
            let unitGamma = MorphCurves.applyPrintCurvesMorph(
                logExposure: leGrid,
                densityCurvesModel: model,
                morphParams: PrintCurvesMorphParams(active: true, gammaFactor: 1.0),
                profileType: profileType
            )
            let contrastHigh = abs(highGamma[4][0] - highGamma[0][0])
            let contrastUnit = abs(unitGamma[4][0] - unitGamma[0][0])
            XCTAssertGreaterThan(contrastHigh, contrastUnit)
        }
    }

    func testPaperContrastWithoutCurveMorph() throws {
        let paper = try ParamsBuilder.createParams(
            filmProfile: "kodak_portra_400",
            printProfile: "kodak_portra_endura"
        ).print
        func curve(_ gamma: Double, red: Double = 1) -> [[Double]] {
            MorphCurves.applyPrintCurvesMorph(
                logExposure: [-0.1, 0, 0.1],
                densityCurvesModel: paper.data.densityCurvesModel,
                morphParams: PrintCurvesMorphParams(active: false, gammaFactor: gamma, gammaFactorRed: red),
                profileType: paper.info.type
            )
        }
        let curves = [0.4, 1.0, 2.0].map { curve($0) }
        XCTAssertEqual(curves[2], curve(2, red: 0.5))
        XCTAssertEqual(curves[0][1], curves[1][1])
        XCTAssertEqual(curves[2][1], curves[1][1])
        for channel in 0..<3 {
            let spans = curves.map { abs($0[2][channel] - $0[0][channel]) }
            print("Paper Contrast channel \(channel), density spans \(spans)")
            XCTAssertLessThan(spans[0], spans[1])
            XCTAssertLessThan(spans[1], spans[2])
        }
    }

    func testPrintBlurReferencesAndProjection() {
        var enlarger = EnlargerParams()
        print("Initial blur (µm)", enlarger.lensBlurUM, enlarger.paperBlurUM)
        XCTAssertEqual(enlarger.lensBlurUM, EnlargerParams.referenceLensBlurUM)
        XCTAssertEqual(enlarger.paperBlurUM, EnlargerParams.referencePaperBlurUM)
        XCTAssertEqual(EnlargerParams.referenceLensBlurUM, 3.2)
        XCTAssertEqual(EnlargerParams.referencePaperBlurUM, 2.2)
        for magnification in [1.0, 4.0, 8.0] {
            enlarger.printLongEdgeMM = 35 * magnification
            let sigma = enlarger.effectiveFilmPlaneBlurUM(filmFormatMM: 35)
            print("Print blur (µm)", enlarger.lensBlurUM, enlarger.paperBlurUM, magnification, sigma)
            XCTAssertEqual(sigma, hypot(3.2, 2.2 / magnification), accuracy: 1e-12)
        }
    }

    func testScanFilmModeCPUSmoke() throws {
        var params = try ParamsBuilder.createParams(
            filmProfile: "kodak_portra_400",
            printProfile: "kodak_portra_endura"
        )
        params.io.scanFilm = true
        params.camera.autoExposure = false
        params.debug.deactivateSpatialEffects = true
        params.debug.deactivateStochasticEffects = true
        params = ParamsBuilder.digestParams(params)

        let img = DoubleImage(
            width: 4,
            height: 4,
            channels: 3,
            data: (0..<16).flatMap { i -> [Double] in
                let v = 0.05 + 0.9 * Double(i) / 15.0
                return [v, v * 0.9, v * 0.8]
            }
        )
        let scanned = try SimulationPipeline(params: params).process(img)
        XCTAssertEqual(scanned.width, 4)
        XCTAssertEqual(scanned.height, 4)
        XCTAssertEqual(scanned.channels, 3)
        XCTAssertTrue(scanned.data.allSatisfy(\.isFinite))
        params.printRender.densityCurvesMorph.gammaFactor = 2
        let changed = try SimulationPipeline(params: params).process(img)
        let delta = zip(scanned.data, changed.data).map { abs($0.0 - $0.1) }.max()
        print("Digital scan max delta after Paper Contrast change", try XCTUnwrap(delta))
        XCTAssertEqual(changed.data, scanned.data)
    }

    func testGPUDirectTextureSimulationAndExportParity() async throws {
        let backend = MetalSimulationBackend.shared
        guard let device = backend.metalDevice else {
            return
        }

        let w = 64
        let h = 48
        var floats = [Float](repeating: 0, count: w * h * 3)
        var rgba16 = [Float16](repeating: 0, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let r = Float(x) / Float(max(w - 1, 1)) * 0.7 + 0.05
                let g = Float(y) / Float(max(h - 1, 1)) * 0.6 + 0.05
                let b: Float = 0.25
                let i3 = (y * w + x) * 3
                floats[i3] = r
                floats[i3 + 1] = g
                floats[i3 + 2] = b
                let i4 = (y * w + x) * 4
                rgba16[i4] = Float16(r)
                rgba16[i4 + 1] = Float16(g)
                rgba16[i4 + 2] = Float16(b)
                rgba16[i4 + 3] = 1.0
            }
        }

        let texDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float,
            width: w,
            height: h,
            mipmapped: false
        )
        texDesc.usage = [.shaderRead, .shaderWrite]
        texDesc.storageMode = .shared
        let inputTex = try XCTUnwrap(device.makeTexture(descriptor: texDesc))
        rgba16.withUnsafeBytes { raw in
            inputTex.replace(
                region: MTLRegionMake2D(0, 0, w, h),
                mipmapLevel: 0,
                withBytes: raw.baseAddress!,
                bytesPerRow: w * 4 * MemoryLayout<Float16>.stride
            )
        }

        var params = try ParamsBuilder.createParams(filmProfile: "kodak_portra_400", printProfile: "kodak_portra_endura")
        params.io.inputColorSpace = "Display P3"
        params.io.inputCCTFDecoding = false
        params.io.outputColorSpace = "Display P3"
        params.io.outputCCTFEncoding = true
        params.io.scanFilm = true
        params.camera.autoExposure = false
        params.filmRender.grain.active = false
        params = ParamsBuilder.digestParams(params)

        let bufRes = try await backend.simulate(
            image: ImageBuffer(width: w, height: h, channels: 3, data: floats),
            params: params
        )
        let texRes = try await backend.simulateTexture(inputTexture: inputTex, params: params)
        XCTAssertEqual(texRes.texture.width, w)
        XCTAssertEqual(texRes.texture.height, h)

        let readbackTexture: MTLTexture
        if texRes.texture.storageMode == .shared {
            readbackTexture = texRes.texture
        } else {
            let sharedDesc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: texRes.texture.pixelFormat,
                width: w,
                height: h,
                mipmapped: false
            )
            sharedDesc.usage = [.shaderRead]
            sharedDesc.storageMode = .shared
            let sharedTex = try XCTUnwrap(device.makeTexture(descriptor: sharedDesc))
            let queue = try XCTUnwrap(device.makeCommandQueue())
            let cmd = try XCTUnwrap(queue.makeCommandBuffer())
            let blit = try XCTUnwrap(cmd.makeBlitCommandEncoder())
            blit.copy(
                from: texRes.texture,
                sourceSlice: 0,
                sourceLevel: 0,
                sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                sourceSize: MTLSize(width: w, height: h, depth: 1),
                to: sharedTex,
                destinationSlice: 0,
                destinationLevel: 0,
                destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0)
            )
            blit.endEncoding()
            cmd.commit()
            cmd.waitUntilCompleted()
            readbackTexture = sharedTex
        }

        var readback = [Float](repeating: 0, count: w * h * 4)
        readback.withUnsafeMutableBytes { raw in
            readbackTexture.getBytes(
                raw.baseAddress!,
                bytesPerRow: w * 4 * MemoryLayout<Float>.stride,
                from: MTLRegionMake2D(0, 0, w, h),
                mipmapLevel: 0
            )
        }
        var sumAbsDiff = 0.0
        for p in 0..<(w * h) {
            for c in 0..<3 {
                sumAbsDiff += abs(Double(bufRes.image.data[p * 3 + c] - readback[p * 4 + c]))
            }
        }
        let mae = sumAbsDiff / Double(w * h * 3)
        XCTAssertLessThan(mae, 0.002, "GPU-Direct texture simulation MAE too high: \(mae)")

        let meta = ImageMetadata(rawProperties: [
            kCGImagePropertyExifDictionary as String: [kCGImagePropertyExifLensModel as String: "Summilux-M 35"],
        ])
        for fmt in [ExportFormat.heic, ExportFormat.jpeg] {
            let exported = try ImageExporter.exportData(
                texture: texRes.texture,
                device: device,
                targetDimensions: (width: 48, height: 36),
                options: ExportOptions(format: fmt, colorSpace: .displayP3, isDisplayEncoded: true, quality: 0.9, metadata: meta)
            )
            XCTAssertGreaterThan(exported.count, 200)
            let src = try XCTUnwrap(CGImageSourceCreateWithData(exported as CFData, nil))
            let props = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [String: Any])
            XCTAssertEqual(props[kCGImagePropertyPixelWidth as String] as? Int, 48)
            XCTAssertEqual(props[kCGImagePropertyPixelHeight as String] as? Int, 36)
            let tiff = props[kCGImagePropertyTIFFDictionary as String] as? [String: Any]
            XCTAssertEqual(tiff?[kCGImagePropertyTIFFSoftware as String] as? String, ImageExporter.softwareIdentifier)
            let exif = props[kCGImagePropertyExifDictionary as String] as? [String: Any]
            XCTAssertEqual(exif?[kCGImagePropertyExifLensModel as String] as? String, "Summilux-M 35")
        }
    }
}
