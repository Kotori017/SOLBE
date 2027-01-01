#if os(macOS)
import CoreImage
import ImageIO
import Metal
import XCTest
@testable import SpektrafilmCore

final class FastExportTests: XCTestCase {
    /// Placing each dye cloud once gives the same grain as working it out for every pixel.
    func testCloudsPlacedOnceGiveTheSameGrain() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal is unavailable") }
        let once = try MetalEngine(), perPixel = try MetalEngine()
        XCTAssertTrue(once.placesCloudsOnce)
        perPixel.placesCloudsOnce = false
        let width = 300, height = 210
        var density = [Float](repeating: 0, count: width * height * 3)
        for y in 0..<height {
            for x in 0..<width {
                let edge: Float = (x / 30 + y / 30) % 2 == 0 ? 0.3 : 0
                for c in 0..<3 { density[(y * width + x) * 3 + c] = Float(x) / Float(width) * 2 + edge }
            }
        }
        for (stock, pixel) in [("kodak_portra_400", 6.0), ("kodak_portra_400", 1.6), ("kodak_vision3_500t", 3.1)] {
            let params = try ParamsBuilder.createParams(filmProfile: stock, printProfile: "kodak_portra_endura")
            func patch(_ engine: MetalEngine) throws -> [Float] {
                try engine.renderDyeCloudCustomDensityPatch(
                    profile: params.film, grain: params.filmRender.grain, dirCouplers: params.filmRender.dirCouplers,
                    densityData: density, pixelSizeUM: pixel, width: width, height: height, seedSalt: 5
                ).data
            }
            let a = try patch(once), b = try patch(perPixel)
            let error = zip(a, b).map { abs($0 - $1) }.max() ?? 1
            let grain = zip(b, density).map { abs($0 - $1) }.max() ?? 0
            print("largest difference \(error), largest grain \(grain)")
            XCTAssertGreaterThan(grain, 0.02)
            XCTAssertLessThan(error, 2e-4, "\(stock) at \(pixel) µm")
        }
    }

    /// The 16-bit files hold the exact pixels, the color profile and the metadata.
    func testLosslessFilesKeepPixelsAndMetadata() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Metal is unavailable") }
        let width = 1031, height = 777
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Float, width: width, height: height, mipmapped: false)
        descriptor.usage = [.shaderRead]
        descriptor.storageMode = .shared
        let texture = try XCTUnwrap(device.makeTexture(descriptor: descriptor))
        var values = [UInt16](repeating: 0, count: width * height * 3)
        var pixels = [Float](repeating: 1, count: width * height * 4)
        for i in 0..<(width * height) {
            for c in 0..<3 {
                let value = UInt16(truncatingIfNeeded: (i % width) * 50 + (i / width) * 9 + c * 4000 + (i * 7919) % 300)
                values[i * 3 + c] = value
                pixels[i * 4 + c] = Float(value) / 65535
            }
        }
        texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: pixels, bytesPerRow: width * 16)
        let metadata = ImageMetadata(rawProperties: [
            kCGImagePropertyExifDictionary as String: [kCGImagePropertyExifISOSpeedRatings as String: [640],
                                                       kCGImagePropertyExifFNumber as String: 2.8],
            kCGImagePropertyTIFFDictionary as String: [kCGImagePropertyTIFFModel as String: "Test camera"],
        ])
        for format in [ExportFormat.tiff16, .png16] {
            let data = try ImageExporter.exportData(
                texture: texture, device: device,
                options: ExportOptions(format: format, colorSpace: .displayP3, metadata: metadata)
            )
            let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
            XCTAssertEqual(CGImageSourceGetStatus(source), .statusComplete)
            let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
            XCTAssertEqual([image.width, image.height, image.bitsPerComponent], [width, height, 16])
            XCTAssertEqual(image.colorSpace?.name, CGColorSpace.displayP3, "\(format)")
            let bytes = try XCTUnwrap(image.dataProvider?.data as Data?)
            let samples = image.bitsPerPixel / 16
            let isLittle = image.byteOrderInfo == .order16Little
            var largest = 0
            bytes.withUnsafeBytes { raw in
                for y in 0..<height {
                    for x in 0..<width {
                        for c in 0..<3 {
                            let stored = raw.loadUnaligned(fromByteOffset: y * image.bytesPerRow + (x * samples + c) * 2, as: UInt16.self)
                            let value = isLittle ? UInt16(littleEndian: stored) : UInt16(bigEndian: stored)
                            largest = max(largest, abs(Int(value) - Int(values[(y * width + x) * 3 + c])))
                        }
                    }
                }
            }
            XCTAssertLessThanOrEqual(largest, 1, "\(format)")
            let properties = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any])
            let exif = try XCTUnwrap(properties[kCGImagePropertyExifDictionary as String] as? [String: Any], "\(format)")
            XCTAssertEqual(exif[kCGImagePropertyExifISOSpeedRatings as String] as? [Int], [640])
            XCTAssertEqual(exif[kCGImagePropertyExifPixelXDimension as String] as? Int, width, "\(format)")
            XCTAssertEqual(exif[kCGImagePropertyExifPixelYDimension as String] as? Int, height, "\(format)")
            let tiff = properties[kCGImagePropertyTIFFDictionary as String] as? [String: Any]
            XCTAssertEqual(tiff?[kCGImagePropertyTIFFModel as String] as? String, "Test camera", "\(format)")
        }
    }
}
#endif
