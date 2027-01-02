import Metal
import XCTest
@testable import SpektrafilmCore

final class DevelopedFilmCacheTests: XCTestCase {
    private func picture(_ seed: Float) -> ImageBuffer {
        let width = 120, height = 80
        let data = (0..<(width * height * 3)).map { i in 0.02 + Float((i * 37) % 211) / 211 * seed }
        return ImageBuffer(width: width, height: height, channels: 3, data: data)
    }

    /// Every change gives the same picture with the kept film as a render from scratch.
    func testKeptFilmGivesTheSamePicture() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal is unavailable") }
        let keeping = try MetalEngine(), fresh = try MetalEngine()
        var params = try ParamsBuilder.createParams(filmProfile: "kodak_portra_400", printProfile: "kodak_portra_endura")
        params.camera.autoExposure = false
        params.io.inputColorSpace = "Display P3"
        params.io.inputCCTFDecoding = false

        func compare(_ step: String, image: ImageBuffer, id: String, reuses: Bool, line: UInt = #line) throws {
            let kept = try keeping.simulate(image: image, params: params, filmInputID: id)
            let expected = try fresh.simulate(image: image, params: params)
            XCTAssertEqual(kept.image.data, expected.image.data, step, line: line)
            XCTAssertEqual(kept.timings["filming.expose"] == nil, reuses, step, line: line)
        }

        let first = picture(0.6), second = picture(0.9)
        try compare("first", image: first, id: "a", reuses: false)
        params.enlarger.printExposure *= 1.3
        try compare("print exposure", image: first, id: "a", reuses: true)
        params.enlarger.yFilterShift += 8
        try compare("filter", image: first, id: "a", reuses: true)
        params.scanner.unsharpMaskAmount += 0.2
        try compare("scanner", image: first, id: "a", reuses: true)
        params.camera.exposureCompensationEV = 0.7
        try compare("camera", image: first, id: "a", reuses: false)
        params.filmRender.halation.halationAmount *= 2
        try compare("halation", image: first, id: "a", reuses: false)
        try compare("other picture", image: second, id: "b", reuses: false)
        params.io.scanFilm = true
        try compare("negative scan", image: second, id: "b", reuses: true)
        keeping.releaseTransientResources()
        try compare("after freeing memory", image: second, id: "b", reuses: false)
    }
}
