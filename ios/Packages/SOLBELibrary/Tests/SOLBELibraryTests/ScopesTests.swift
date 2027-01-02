import Foundation
@testable import SOLBELibrary
import XCTest

final class ScopesTests: XCTestCase {
    private func frame(_ width: Int, _ height: Int, _ space: ScopeFrame.Space = .sRGB,
                       _ color: (Int, Int) -> (UInt8, UInt8, UInt8)) -> ScopeFrame {
        var pixels: [UInt8] = []
        for y in 0..<height { for x in 0..<width { let c = color(x, y); pixels += [c.0, c.1, c.2, 255] } }
        return ScopeFrame(width: width, height: height, pixels: pixels, space: space)!
    }

    private func options(_ kind: ScopeKind, _ change: (inout ScopeOptions) -> Void = { _ in }) -> ScopeOptions {
        var options = ScopeOptions(kind: kind)
        change(&options)
        return options
    }

    /// Centre of the lit cells, as a fraction of width and height.
    private func centre(_ trace: ScopeTrace) -> SIMD2<Double> {
        var sum = SIMD2<Double>.zero, total = 0.0
        for i in 0..<(trace.width * trace.height) {
            let light = (0..<3).map { Double(trace.pixels[i * 4 + $0]) }.reduce(0, +)
            sum += SIMD2(Double(i % trace.width) + 0.5, Double(i / trace.width) + 0.5) * light
            total += light
        }
        return sum / total / SIMD2(Double(trace.width), Double(trace.height))
    }

    func testRejectsWrongSize() {
        XCTAssertNil(ScopeFrame(width: 2, height: 2, pixels: [0], space: .sRGB))
        XCTAssertNil(ScopeFrame(width: 0, height: 0, pixels: [], space: .sRGB))
    }

    func testHistogramCountsChannels() {
        let trace = Scopes.trace(frame(4, 4) { x, _ in (x < 2 ? 0 : 255, 128, 10) }, options(.histogram) { $0.histogramMode = .yrgb })
        XCTAssertEqual(trace.bins.count, 4)
        XCTAssertEqual(trace.bins[1][0], 0.5)
        XCTAssertEqual(trace.bins[1][255], 0.5)
        XCTAssertEqual(trace.bins[2][128], 1)
    }

    func testRampIsADiagonal() {
        let ramp = frame(256, 8) { x, _ in (UInt8(x), UInt8(x), UInt8(x)) }
        let trace = Scopes.trace(ramp, options(.waveform) { $0.waveformMode = .y })
        XCTAssertEqual(trace.width, 256)
        for x in stride(from: 5, to: 250, by: 20) {
            let lit = (0..<256).filter { trace.pixels[($0 * 256 + x) * 4] > 0 }
            XCTAssertEqual(lit, [255 - x])
        }
    }

    func testUnevenColumnsAreEquallyBright() {
        let plain = frame(1000, 100) { _, y in (UInt8(y), UInt8(y), UInt8(y)) }
        let trace = Scopes.trace(plain, options(.waveform) { $0.waveformMode = .y })
        XCTAssertEqual(trace.width, 768)
        let row = (255 - 50) * trace.width
        XCTAssertEqual(Set((0..<trace.width).map { trace.pixels[(row + $0) * 4] }).count, 1)
    }

    func testParadeSeparatesChannels() {
        let red = Scopes.trace(frame(64, 8) { _, _ in (255, 0, 0) }, options(.parade))
        XCTAssertEqual(red.width, 192)
        XCTAssertGreaterThan(red.pixels[10 * 4], 0)                    // red panel, top row
        XCTAssertEqual(red.pixels[(64 + 10) * 4 + 1], 0)               // green panel, top row
        XCTAssertGreaterThan(red.pixels[(255 * 192 + 64 + 10) * 4 + 1], 0) // green panel, bottom row
    }

    func testHiddenChannelsGiveAnEmptyTrace() {
        let trace = Scopes.trace(frame(8, 8) { _, _ in (200, 200, 200) }, options(.waveform) {
            $0.showsRed = false; $0.showsGreen = false; $0.showsBlue = false
        })
        XCTAssertTrue(stride(from: 0, to: trace.pixels.count, by: 4).allSatisfy { trace.pixels[$0] == 0 })
    }

    func testLowPassHidesASpikeButExtentsKeepIt() {
        let spike = frame(70, 1) { x, _ in x == 35 ? (255, 255, 255) : (0, 0, 0) }
        let trace = Scopes.trace(spike, options(.waveform) { $0.waveformMode = .y; $0.usesLowPass = true; $0.showsExtents = true })
        XCTAssertTrue((0..<70).allSatisfy { trace.pixels[$0 * 4] == 0 })
        XCTAssertEqual(trace.extents[0][35].upperBound, 1, accuracy: 0.001)
    }

    func testNeutralIsCentred() {
        for space in [ScopeFrame.Space.sRGB, .displayP3] {
            for level in [Float(0), 0.3, 1] {
                let chroma = Scopes.chroma(of: SIMD3(repeating: level), in: space)
                XCTAssertEqual(chroma.x, 0, accuracy: 1e-5)
                XCTAssertEqual(chroma.y, 0, accuracy: 1e-5)
            }
        }
        let middle = centre(Scopes.trace(frame(16, 16) { _, _ in (128, 128, 128) }, options(.vectorscope)))
        XCTAssertEqual(middle.x, 0.5, accuracy: 0.003)
        XCTAssertEqual(middle.y, 0.5, accuracy: 0.003)
    }

    func testKnownChromaOfRed() {
        let red = Scopes.chroma(of: SIMD3(1, 0, 0), in: .sRGB)
        XCTAssertEqual(red.x, -0.1146, accuracy: 0.001)
        XCTAssertEqual(red.y, 0.5, accuracy: 0.001)
        for corner in [SIMD3<Float>(1, 0, 0), SIMD3(0, 1, 0), SIMD3(0, 0, 1), SIMD3(1, 1, 0), SIMD3(0, 1, 1), SIMD3(1, 0, 1)] {
            let c = Scopes.chroma(of: corner, in: .displayP3)
            XCTAssertLessThan((c * c).sum().squareRoot(), Scopes.vectorRadius)
        }
    }

    func testZoomDoublesTheDistance() {
        let skin = frame(16, 16) { _, _ in (200, 150, 130) }
        let normal = centre(Scopes.trace(skin, options(.vectorscope))) - SIMD2(0.5, 0.5)
        let zoomed = centre(Scopes.trace(skin, options(.vectorscope) { $0.zooms2x = true })) - SIMD2(0.5, 0.5)
        XCTAssertEqual(zoomed.x, normal.x * 2, accuracy: 0.004)
        XCTAssertEqual(zoomed.y, normal.y * 2, accuracy: 0.004)
        XCTAssertLessThan(normal.x, 0)
        XCTAssertLessThan(normal.y, 0) // up, towards red
    }

    func testZoomIgnoresWhatIsOutside() {
        let red = Scopes.trace(frame(8, 8) { _, _ in (255, 0, 0) }, options(.vectorscope) { $0.zooms2x = true })
        XCTAssertTrue(stride(from: 0, to: red.pixels.count, by: 4).allSatisfy { red.pixels[$0] == 0 })
    }

    func testTonalRange() {
        let dark = frame(8, 8) { _, _ in (40, 30, 30) }
        func isLit(_ range: ScopeOptions.TonalRange) -> Bool {
            Scopes.trace(dark, options(.vectorscope) { $0.tonalRange = range }).pixels.enumerated()
                .contains { $0.offset % 4 != 3 && $0.element > 0 }
        }
        XCTAssertTrue(isLit(.all))
        XCTAssertTrue(isLit(.low))
        XCTAssertFalse(isLit(.mid))
        XCTAssertFalse(isLit(.high))
    }

    func testPrimariesSitOnTheirTriangles() throws {
        for (space, gamut) in [(ScopeFrame.Space.sRGB, ScopeGamut.rec709), (.displayP3, .displayP3)] {
            for (index, color) in [SIMD3<Float>(1, 0, 0), SIMD3(0, 1, 0), SIMD3(0, 0, 1)].enumerated() {
                let xy = try XCTUnwrap(Scopes.chromaticity(of: color, in: space))
                XCTAssertEqual(xy.x, gamut.primaries[index].x, accuracy: 0.001)
                XCTAssertEqual(xy.y, gamut.primaries[index].y, accuracy: 0.001)
            }
        }
        XCTAssertNil(Scopes.chromaticity(of: .zero, in: .sRGB))
    }

    func testDiagramsPlaceWhite() {
        let white = frame(8, 8) { _, _ in (255, 255, 255) }
        let xy = centre(Scopes.trace(white, options(.chromaticity)))
        XCTAssertEqual(xy.x * 0.8, 0.3127, accuracy: 0.003)
        XCTAssertEqual((1 - xy.y) * 0.9, 0.3290, accuracy: 0.003)
        let uv = centre(Scopes.trace(white, options(.chromaticity) { $0.diagram = .uv1976 }))
        XCTAssertEqual(uv.x * 0.65, 0.1978, accuracy: 0.003)
        XCTAssertEqual((1 - uv.y) * 0.65, 0.4683, accuracy: 0.003)
    }

    func testOptionsSurviveSaving() throws {
        var options = ScopeOptions(kind: .vectorscope)
        options.zooms2x = true
        options.secondGamut = nil
        let read = try JSONDecoder().decode(ScopeOptions.self, from: JSONEncoder().encode(options))
        XCTAssertEqual(read, options)
    }

    func testSpeed() {
        let photo = frame(640, 427) { x, y in (UInt8(x % 256), UInt8(y % 256), UInt8((x + y) % 256)) }
        for kind in ScopeKind.allCases {
            let start = Date()
            _ = Scopes.trace(photo, options(kind) { $0.showsExtents = true })
            print("scope \(kind): \(Int(Date().timeIntervalSince(start) * 1000)) ms")
        }
    }
}
