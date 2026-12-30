import CoreGraphics
import Foundation
import ImageIO
import Metal
import UniformTypeIdentifiers
import XCTest
@testable import SpektrafilmCore

final class GPUDirectPipelineTests: XCTestCase {
    private func readbackRGBA32Float(texture: MTLTexture, device: MTLDevice) throws -> [Float] {
        let w = texture.width
        let h = texture.height
        let sharedTex: MTLTexture
        if texture.storageMode == .shared && texture.pixelFormat == .rgba32Float {
            sharedTex = texture
        } else {
            let desc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: texture.pixelFormat,
                width: w,
                height: h,
                mipmapped: false
            )
            desc.usage = [.shaderRead]
            desc.storageMode = .shared
            let st = try XCTUnwrap(device.makeTexture(descriptor: desc))
            let queue = try XCTUnwrap(device.makeCommandQueue())
            let cmd = try XCTUnwrap(queue.makeCommandBuffer())
            let blit = try XCTUnwrap(cmd.makeBlitCommandEncoder())
            blit.copy(
                from: texture,
                sourceSlice: 0,
                sourceLevel: 0,
                sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                sourceSize: MTLSize(width: w, height: h, depth: 1),
                to: st,
                destinationSlice: 0,
                destinationLevel: 0,
                destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0)
            )
            blit.endEncoding()
            cmd.commit()
            cmd.waitUntilCompleted()
            sharedTex = st
        }

        if sharedTex.pixelFormat == .rgba32Float {
            var out = [Float](repeating: 0, count: w * h * 4)
            out.withUnsafeMutableBytes { raw in
                sharedTex.getBytes(
                    raw.baseAddress!,
                    bytesPerRow: w * 4 * MemoryLayout<Float>.stride,
                    from: MTLRegionMake2D(0, 0, w, h),
                    mipmapLevel: 0
                )
            }
            return out
        } else {
            var halfs = [Float16](repeating: 0, count: w * h * 4)
            halfs.withUnsafeMutableBytes { raw in
                sharedTex.getBytes(
                    raw.baseAddress!,
                    bytesPerRow: w * 4 * MemoryLayout<Float16>.stride,
                    from: MTLRegionMake2D(0, 0, w, h),
                    mipmapLevel: 0
                )
            }
            return halfs.map { Float($0) }
        }
    }

    func testGPUDirectFilmAspectRatioCropMatchesBufferCrop() throws {
        let backend = MetalSimulationBackend.shared
        guard let device = backend.metalDevice else { throw XCTSkip("Metal GPU unavailable") }

        let width = 12
        let height = 16
        let pixels = (0..<(width * height * 4)).map { Float($0) }
        let buffer = ImageBuffer(width: width, height: height, channels: 4, data: pixels)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba32Float, width: width, height: height, mipmapped: false
        )
        descriptor.storageMode = .shared
        let texture = try XCTUnwrap(device.makeTexture(descriptor: descriptor))
        pixels.withUnsafeBytes { bytes in
            texture.replace(
                region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
                withBytes: bytes.baseAddress!, bytesPerRow: width * 4 * MemoryLayout<Float>.stride
            )
        }

        for aspectRatio in FilmAspectRatio.allCases {
            let expected = buffer.cropped(to: aspectRatio)
            let cropped = try backend.cropTexture(texture, to: aspectRatio)
            XCTAssertEqual(cropped.width, expected.width, aspectRatio.rawValue)
            XCTAssertEqual(cropped.height, expected.height, aspectRatio.rawValue)
            XCTAssertEqual(try readbackRGBA32Float(texture: cropped, device: device), expected.data, aspectRatio.rawValue)
        }
    }

    func testGPUDirectAutoExposureParity() async throws {
        let backend = MetalSimulationBackend.shared
        guard let device = backend.metalDevice ?? MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("Metal GPU unavailable")
        }

        let w = 96
        let h = 64
        var floats = [Float](repeating: 0, count: w * h * 3)
        var rgba16 = [Float16](repeating: 0, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let fx = Float(x) / Float(max(w - 1, 1))
                let fy = Float(y) / Float(max(h - 1, 1))
                // Intentionally underexposed scene so autoExposure applies a strong EV boost.
                let r = 0.02 + fx * 0.14
                let g = 0.02 + fy * 0.12
                let b: Float = 0.05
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
        params.camera.autoExposure = true
        params.filmRender.grain.active = false
        params = ParamsBuilder.digestParams(params)

        let image = ImageBuffer(width: w, height: h, channels: 3, data: floats)
        let bufRes = try await backend.simulate(image: image, params: params)
        let expectedEV = AutoExposure.measureAutoExposureEV(
            image: DoubleImage(imageBuffer: image),
            colorSpace: params.io.inputColorSpace,
            applyCCTFDecoding: params.io.inputCCTFDecoding,
            method: params.camera.autoExposureMethod
        )
        XCTAssertGreaterThan(expectedEV, 0)
        XCTAssertEqual(try XCTUnwrap(bufRes.autoExposureEV), expectedEV, accuracy: 1e-12)
        let texRes = try await backend.simulateTexture(inputTexture: inputTex, params: params)
        let readback = try readbackRGBA32Float(texture: texRes.texture, device: device)

        var sumAbsDiff = 0.0
        for p in 0..<(w * h) {
            for c in 0..<3 {
                let v = readback[p * 4 + c]
                XCTAssertTrue(v.isFinite)
                sumAbsDiff += abs(Double(bufRes.image.data[p * 3 + c] - v))
            }
        }
        let mae = sumAbsDiff / Double(w * h * 3)
        XCTAssertLessThan(mae, 0.005, "GPU-Direct autoExposure parity MAE too high: \(mae)")
    }

    func testGPUDirectRotatedEXIFDecodeAnd16BitAndColorSpaceExport() async throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("Metal GPU unavailable")
        }

        // Create a raw 96x64 image with EXIF Orientation 6 (90° CW -> upright 64x96):
        // Raw top-left = RED -> after 90° CW rotation, upright top-right becomes RED;
        // Raw bottom-left = BLUE -> after 90° CW rotation, upright top-left becomes BLUE.
        let rawW = 96
        let rawH = 64
        var rgba = [UInt8](repeating: 0, count: rawW * rawH * 4)
        for y in 0..<rawH {
            for x in 0..<rawW {
                let idx = (y * rawW + x) * 4
                let r: UInt8 = (x < rawW / 2 && y < rawH / 2) ? 230 : 20
                let g: UInt8 = (x >= rawW / 2 && y >= rawH / 2) ? 220 : 20
                let b: UInt8 = (x < rawW / 2 && y >= rawH / 2) ? 230 : 20
                rgba[idx] = r
                rgba[idx + 1] = g
                rgba[idx + 2] = b
                rgba[idx + 3] = 255
            }
        }
        let srgb = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let provider = try XCTUnwrap(CGDataProvider(data: Data(rgba) as CFData))
        let cg = try XCTUnwrap(CGImage(
            width: rawW,
            height: rawH,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: rawW * 4,
            space: srgb,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        ))

        let jpegData = NSMutableData()
        let dest = try XCTUnwrap(CGImageDestinationCreateWithData(jpegData, UTType.jpeg.identifier as CFString, 1, nil))
        let srcProps: [String: Any] = [
            kCGImagePropertyOrientation as String: 6,
            kCGImagePropertyExifDictionary as String: [
                kCGImagePropertyExifLensModel as String: "Noctilux 50"
            ],
        ]
        CGImageDestinationAddImage(dest, cg, srcProps as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))

        let data = jpegData as Data
        let cpuDecoded = try ProRAWDecoder.decode(data: data, utType: .jpeg, params: ProRAWDecodeParams())
        let gpuDecoded = try ProRAWDecoder.decodeToTexture(data: data, utType: .jpeg, params: ProRAWDecodeParams(), device: device)

        // Upright dimensions after Orientation 6 rotation must be 64x96.
        XCTAssertEqual(cpuDecoded.buffer.width, 64)
        XCTAssertEqual(cpuDecoded.buffer.height, 96)
        XCTAssertEqual(gpuDecoded.texture.width, 64)
        XCTAssertEqual(gpuDecoded.texture.height, 96)

        // Check orientation consistency via quadrant averages:
        // Orientation 6 (90° CW): raw top-left (Red) -> upright top-right (48,16);
        // raw bottom-left (Blue) -> upright top-left (16,16);
        // raw bottom-right (Green) -> upright bottom-left (16,80).
        let texFloats = try readbackRGBA32Float(texture: gpuDecoded.texture, device: device)
        func avgPixel(x: Int, y: Int) -> (Float, Float, Float) {
            let i = (y * 64 + x) * 4
            return (texFloats[i], texFloats[i + 1], texFloats[i + 2])
        }
        let topLeft = avgPixel(x: 16, y: 16)
        let topRight = avgPixel(x: 48, y: 16)
        let bottomLeft = avgPixel(x: 16, y: 80)
        XCTAssertGreaterThan(topLeft.2, topLeft.0 * 3.0, "Top-left must be Blue after Orientation 6 rotation: \(topLeft)")
        XCTAssertGreaterThan(topRight.0, topRight.2 * 3.0, "Top-right must be Red after Orientation 6 rotation: \(topRight)")
        XCTAssertGreaterThan(bottomLeft.1, bottomLeft.0 * 3.0, "Bottom-left must be Green after Orientation 6 rotation: \(bottomLeft)")

        // CPU decode outputs Linear BT.2020 (wider green primary pulls sRGB green to R≈0.24, G≈0.66).
        let cpuBLIdx = (80 * 64 + 16) * cpuDecoded.buffer.channels
        XCTAssertGreaterThan(cpuDecoded.buffer.data[cpuBLIdx + 1], cpuDecoded.buffer.data[cpuBLIdx] * 2.0)

        // Simulate onto GPU-Direct texture, then verify 16-bit TIFF/PNG + sRGB JPEG/HEIC exports.
        var params = try ParamsBuilder.createParams(filmProfile: "kodak_portra_400", printProfile: "kodak_portra_endura")
        params.io.inputColorSpace = "Display P3"
        params.io.inputCCTFDecoding = false
        params.io.outputColorSpace = "Display P3"
        params.io.outputCCTFEncoding = true
        params.io.scanFilm = true
        params.camera.autoExposure = false
        params.filmRender.grain.active = false
        params = ParamsBuilder.digestParams(params)

        let simRes = try await MetalSimulationBackend.shared.simulateTexture(inputTexture: gpuDecoded.texture, params: params)

        for fmt in [ExportFormat.tiff16, ExportFormat.png16] {
            let outData = try ImageExporter.exportData(
                texture: simRes.texture,
                device: device,
                options: ExportOptions(format: fmt, colorSpace: .displayP3, isDisplayEncoded: true, quality: 1.0, metadata: gpuDecoded.metadata)
            )
            let src = try XCTUnwrap(CGImageSourceCreateWithData(outData as CFData, nil))
            let props = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [String: Any])
            XCTAssertEqual(props[kCGImagePropertyPixelWidth as String] as? Int, 64)
            XCTAssertEqual(props[kCGImagePropertyPixelHeight as String] as? Int, 96)
            XCTAssertEqual(props[kCGImagePropertyDepth as String] as? Int, 16)
            XCTAssertEqual(props[kCGImagePropertyOrientation as String] as? Int ?? 1, 1)
            let exif = props[kCGImagePropertyExifDictionary as String] as? [String: Any]
            XCTAssertEqual(exif?[kCGImagePropertyExifLensModel as String] as? String, "Noctilux 50")
        }

        var srgbParams = params
        srgbParams.io.outputColorSpace = "sRGB"
        srgbParams = ParamsBuilder.digestParams(srgbParams)
        let srgbSim = try await MetalSimulationBackend.shared.simulateTexture(inputTexture: gpuDecoded.texture, params: srgbParams)
        for fmt in [ExportFormat.heic, ExportFormat.jpeg] {
            let outData = try ImageExporter.exportData(
                texture: srgbSim.texture,
                device: device,
                options: ExportOptions(format: fmt, colorSpace: .sRGB, isDisplayEncoded: true, quality: 0.92, metadata: gpuDecoded.metadata)
            )
            let src = try XCTUnwrap(CGImageSourceCreateWithData(outData as CFData, nil))
            let props = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [String: Any])
            XCTAssertEqual(props[kCGImagePropertyPixelWidth as String] as? Int, 64)
            XCTAssertEqual(props[kCGImagePropertyPixelHeight as String] as? Int, 96)
            let profile = props[kCGImagePropertyProfileName as String] as? String ?? ""
            XCTAssertTrue(profile.contains("sRGB"), "Expected sRGB profile, got '\(profile)'")
        }
    }
}
