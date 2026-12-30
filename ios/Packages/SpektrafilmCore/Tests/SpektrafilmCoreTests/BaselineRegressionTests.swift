import Foundation
import XCTest
@testable import SpektrafilmCore

final class BaselineRegressionTests: XCTestCase {

    private struct BaselineFixtureRoot: Decodable {
        let cases: [BaselineCase]
    }

    private struct BaselineCase: Decodable {
        let caseId: String
        let filmProfile: String
        let printProfile: String
        let imageRecipe: String
        let outputMode: String
        let tapsCollect: String?
        let width: Int
        let height: Int
        let channels: Int
        let inputRGB: [Double]
        let expectedOutput: [Double]
        let livePythonOutput: [Double]
        let expectedShape: [Int]
        let rtol: Double
        let atol: Double
        let params: BaselineSerializedParams

        enum CodingKeys: String, CodingKey {
            case caseId = "case_id"
            case filmProfile = "film_profile"
            case printProfile = "print_profile"
            case imageRecipe = "image_recipe"
            case outputMode = "output_mode"
            case tapsCollect = "taps_collect"
            case width
            case height
            case channels
            case inputRGB = "input_rgb"
            case expectedOutput = "expected_output"
            case livePythonOutput = "live_python_output"
            case expectedShape = "expected_shape"
            case rtol
            case atol
            case params
        }
    }

    private struct BaselineSerializedParams: Decodable {
        let filmProfile: String
        let printProfile: String
        let inputColorSpace: String
        let inputCCTFDecoding: Bool
        let outputColorSpace: String
        let outputCCTFEncoding: Bool
        let inputGamutCompress: InputGamutCompressSpec
        let outputGamutCompress: OutputGamutCompressSpec
        let upscaleFactor: Double
        let crop: Bool
        let scanFilm: Bool
        let autoExposure: Bool
        let exposureCompensationEV: Double
        let filmFormatMM: Double
        let enlargerIlluminant: String
        let printExposure: Double
        let printExposureCompensation: Bool
        let normalizePrintExposure: Bool
        let cFilterNeutral: Double
        let mFilterNeutral: Double
        let yFilterNeutral: Double
        let yFilterShift: Double
        let mFilterShift: Double
        let rgbToRawMethod: String
        let applyHanatos2025AdaptationWindow: Bool
        let applyHanatos2025AdaptationSurface: Bool
        let spectralGaussianBlur: Double
        let useEnlargerLUT: Bool
        let useScannerLUT: Bool
        let deactivateSpatialEffects: Bool
        let deactivateStochasticEffects: Bool
        let dirCouplersActive: Bool
        let dirCouplersAmount: Double
        let dirCouplersGammaSamelayerRGB: [Double]
        let dirCouplersGammaInterlayerRToGB: [Double]
        let dirCouplersGammaInterlayerGToRB: [Double]
        let dirCouplersGammaInterlayerBToRG: [Double]
        let glareActive: Bool
        let glarePercent: Double
        let glareRoughness: Double
        let tapsCollect: String?

        enum CodingKeys: String, CodingKey {
            case filmProfile = "film_profile"
            case printProfile = "print_profile"
            case inputColorSpace = "input_color_space"
            case inputCCTFDecoding = "input_cctf_decoding"
            case outputColorSpace = "output_color_space"
            case outputCCTFEncoding = "output_cctf_encoding"
            case inputGamutCompress = "input_gamut_compress"
            case outputGamutCompress = "output_gamut_compress"
            case upscaleFactor = "upscale_factor"
            case crop
            case scanFilm = "scan_film"
            case autoExposure = "auto_exposure"
            case exposureCompensationEV = "exposure_compensation_ev"
            case filmFormatMM = "film_format_mm"
            case enlargerIlluminant = "enlarger_illuminant"
            case printExposure = "print_exposure"
            case printExposureCompensation = "print_exposure_compensation"
            case normalizePrintExposure = "normalize_print_exposure"
            case cFilterNeutral = "c_filter_neutral"
            case mFilterNeutral = "m_filter_neutral"
            case yFilterNeutral = "y_filter_neutral"
            case yFilterShift = "y_filter_shift"
            case mFilterShift = "m_filter_shift"
            case rgbToRawMethod = "rgb_to_raw_method"
            case applyHanatos2025AdaptationWindow = "apply_hanatos2025_adaptation_window"
            case applyHanatos2025AdaptationSurface = "apply_hanatos2025_adaptation_surface"
            case spectralGaussianBlur = "spectral_gaussian_blur"
            case useEnlargerLUT = "use_enlarger_lut"
            case useScannerLUT = "use_scanner_lut"
            case deactivateSpatialEffects = "deactivate_spatial_effects"
            case deactivateStochasticEffects = "deactivate_stochastic_effects"
            case dirCouplersActive = "dir_couplers_active"
            case dirCouplersAmount = "dir_couplers_amount"
            case dirCouplersGammaSamelayerRGB = "dir_couplers_gamma_samelayer_rgb"
            case dirCouplersGammaInterlayerRToGB = "dir_couplers_gamma_interlayer_r_to_gb"
            case dirCouplersGammaInterlayerGToRB = "dir_couplers_gamma_interlayer_g_to_rb"
            case dirCouplersGammaInterlayerBToRG = "dir_couplers_gamma_interlayer_b_to_rg"
            case glareActive = "glare_active"
            case glarePercent = "glare_percent"
            case glareRoughness = "glare_roughness"
            case tapsCollect = "taps_collect"
        }
    }

    private static func loadFixtures() throws -> [BaselineCase] {
        guard let url = Bundle.module.url(forResource: "baselines", withExtension: "json", subdirectory: "Fixtures")
            ?? Bundle.module.url(forResource: "baselines", withExtension: "json") else {
            throw NSError(domain: "BaselineRegressionTests", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Missing Fixtures/baselines.json in test bundle."
            ])
        }
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(BaselineFixtureRoot.self, from: data).cases
    }

    private static func makeFastTestParams(filmProfile: String, printProfile: String, tapsCollect: String?, applyAdaptationSurface: Bool) throws -> RuntimePhotoParams {
        var params = try ParamsBuilder.initParams(filmProfile: filmProfile, printProfile: printProfile)
        params.debug.deactivateSpatialEffects = true
        params.debug.deactivateStochasticEffects = true
        params.settings.applyHanatos2025AdaptationSurface = applyAdaptationSurface
        params.settings.useEnlargerLUT = false
        params.settings.useScannerLUT = false
        params.io.upscaleFactor = 1.0
        params.io.crop = false
        params.camera.autoExposure = false
        params.camera.exposureCompensationEV = 0.0
        params = ParamsBuilder.digestParams(params)
        if let tapsCollect {
            params.taps.collect = tapsCollect
        }
        return params
    }

    private struct DiffStats {
        let maxAbs: Double
        let meanAbs: Double
        let maxRel: Double
        let firstMismatchIndex: Int?
        let firstMismatchActual: Double
        let firstMismatchExpected: Double
    }

    private static func compareAllClose(
        actual: [Double],
        expected: [Double],
        rtol: Double,
        atol: Double
    ) -> DiffStats {
        precondition(actual.count == expected.count)
        var maxAbs = 0.0
        var sumAbs = 0.0
        var maxRel = 0.0
        var firstIdx: Int?
        var firstAct = 0.0
        var firstExp = 0.0

        for i in 0..<actual.count {
            let a = actual[i]
            let e = expected[i]
            let diff = abs(a - e)
            let tol = atol + rtol * abs(e)
            let rel = diff / max(abs(e), 1e-12)
            if diff > maxAbs { maxAbs = diff }
            if rel > maxRel { maxRel = rel }
            sumAbs += diff
            if diff > tol && firstIdx == nil {
                firstIdx = i
                firstAct = a
                firstExp = e
            }
        }
        return DiffStats(
            maxAbs: maxAbs,
            meanAbs: sumAbs / Double(max(actual.count, 1)),
            maxRel: maxRel,
            firstMismatchIndex: firstIdx,
            firstMismatchActual: firstAct,
            firstMismatchExpected: firstExp
        )
    }

    func testAdaptationSurfaceDefaultsOnAndPreservesSavedOff() throws {
        let params = try ParamsBuilder.initParams(filmProfile: "kodak_portra_400", printProfile: "kodak_portra_endura")
        XCTAssertTrue(params.settings.applyHanatos2025AdaptationSurface)

        let encoded = try JSONEncoder().encode(params.settings)
        var settings = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        let key = "apply_hanatos2025_adaptation_surface"
        XCTAssertEqual(settings.removeValue(forKey: key) as? Bool, true)
        let missing = try JSONSerialization.data(withJSONObject: settings)
        XCTAssertEqual(try JSONDecoder().decode(SettingsParams.self, from: missing), params.settings)

        settings[key] = false
        let disabled = try JSONSerialization.data(withJSONObject: settings)
        XCTAssertFalse(try JSONDecoder().decode(SettingsParams.self, from: disabled).applyHanatos2025AdaptationSurface)
    }

    func testAllFiveRegressionBaselinesMatchLivePythonAndNPZ() throws {
        let cases = try Self.loadFixtures()
        XCTAssertEqual(cases.count, 5, "Expected all 5 regression baseline cases")

        let expectedCaseIDs: Set<String> = [
            "print_rgb_portra_endura_gray_ramp16",
            "negative_density_portra_endura_gray_ramp16",
            "film_raw_portra_endura_gray_ramp16",
            "print_rgb_fuji_crystal_gray_ramp16",
            "print_rgb_portra_endura_green_patch8",
        ]
        XCTAssertEqual(Set(cases.map(\.caseId)), expectedCaseIDs)

        let staleCol0NPZCases: Set<String> = [
            "print_rgb_portra_endura_gray_ramp16",
            "print_rgb_fuji_crystal_gray_ramp16",
        ]

        for fixture in cases {
            let params = try Self.makeFastTestParams(
                filmProfile: fixture.filmProfile,
                printProfile: fixture.printProfile,
                tapsCollect: fixture.tapsCollect,
                applyAdaptationSurface: fixture.params.applyHanatos2025AdaptationSurface
            )

            // Verify digested Swift parameters match serialized Python digested parameters.
            XCTAssertEqual(params.enlarger.cFilterNeutral, fixture.params.cFilterNeutral, accuracy: 1e-12, fixture.caseId)
            XCTAssertEqual(params.enlarger.mFilterNeutral, fixture.params.mFilterNeutral, accuracy: 1e-12, fixture.caseId)
            XCTAssertEqual(params.enlarger.yFilterNeutral, fixture.params.yFilterNeutral, accuracy: 1e-12, fixture.caseId)
            XCTAssertEqual(params.filmRender.dirCouplers.active, fixture.params.dirCouplersActive, fixture.caseId)
            XCTAssertEqual(params.filmRender.dirCouplers.amount, fixture.params.dirCouplersAmount, accuracy: 1e-12, fixture.caseId)
            XCTAssertEqual(params.printRender.glare.active, fixture.params.glareActive, fixture.caseId)

            let input = DoubleImage(
                width: fixture.width,
                height: fixture.height,
                channels: fixture.channels,
                data: fixture.inputRGB
            )
            let pipeline = SimulationPipeline(params: params)
            let actual = try pipeline.process(input)

            XCTAssertEqual([actual.height, actual.width, actual.channels], fixture.expectedShape, fixture.caseId)
            XCTAssertEqual(actual.data.count, fixture.livePythonOutput.count, fixture.caseId)
            XCTAssertTrue(actual.data.allSatisfy(\.isFinite), "\(fixture.caseId): non-finite output")

            let liveStats = Self.compareAllClose(
                actual: actual.data,
                expected: fixture.livePythonOutput,
                rtol: 1.5e-3,
                atol: 1e-6
            )
            print(
                String(
                    format: "[BaselineLive] %@: maxAbs=%.3e meanAbs=%.3e maxRel=%.3e",
                    fixture.caseId,
                    liveStats.maxAbs,
                    liveStats.meanAbs,
                    liveStats.maxRel
                )
            )
            XCTAssertNil(
                liveStats.firstMismatchIndex,
                "\(fixture.caseId) failed live Python parity at index \(liveStats.firstMismatchIndex ?? -1): actual=\(liveStats.firstMismatchActual), expected=\(liveStats.firstMismatchExpected), maxAbs=\(liveStats.maxAbs), maxRel=\(liveStats.maxRel)"
            )

            if staleCol0NPZCases.contains(fixture.caseId) {
                // Upstream tests/baselines/*.npz has stale col 0 for these 2 cases; verify cols 1..width-1 match .npz.
                var actualCols1Plus: [Double] = []
                var expectedCols1Plus: [Double] = []
                actualCols1Plus.reserveCapacity(fixture.height * (fixture.width - 1) * fixture.channels)
                expectedCols1Plus.reserveCapacity(fixture.height * (fixture.width - 1) * fixture.channels)
                for y in 0..<fixture.height {
                    for x in 1..<fixture.width {
                        for c in 0..<fixture.channels {
                            let idx = (y * fixture.width + x) * fixture.channels + c
                            actualCols1Plus.append(actual.data[idx])
                            expectedCols1Plus.append(fixture.expectedOutput[idx])
                        }
                    }
                }
                let npzSubStats = Self.compareAllClose(
                    actual: actualCols1Plus,
                    expected: expectedCols1Plus,
                    rtol: 1.5e-3,
                    atol: 1e-6
                )
                print(
                    String(
                        format: "[BaselineNPZ col1+] %@: maxAbs=%.3e maxRel=%.3e",
                        fixture.caseId,
                        npzSubStats.maxAbs,
                        npzSubStats.maxRel
                    )
                )
                XCTAssertNil(
                    npzSubStats.firstMismatchIndex,
                    "\(fixture.caseId) col 1..15 failed NPZ parity: maxAbs=\(npzSubStats.maxAbs), maxRel=\(npzSubStats.maxRel)"
                )
            } else {
                let npzStats = Self.compareAllClose(
                    actual: actual.data,
                    expected: fixture.expectedOutput,
                    rtol: 1.5e-3,
                    atol: 1e-6
                )
                print(
                    String(
                        format: "[BaselineNPZ full] %@: maxAbs=%.3e maxRel=%.3e",
                        fixture.caseId,
                        npzStats.maxAbs,
                        npzStats.maxRel
                    )
                )
                XCTAssertNil(
                    npzStats.firstMismatchIndex,
                    "\(fixture.caseId) failed NPZ parity: maxAbs=\(npzStats.maxAbs), maxRel=\(npzStats.maxRel)"
                )
            }
        }
    }
}
