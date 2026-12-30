import CoreGraphics
import Foundation
import ImageIO

/// Helper for resolving bundled resources across both SwiftPM (`Bundle.module` with `.copy("Resources")`)
/// and Xcode `.app` bundles.
public enum SpektrafilmResourceLocator {
    /// The resource bundle containing SpektrafilmCore's bundled profiles, filters, and tables.
    public static var bundle: Bundle { .module }

    private static let chartLock = NSLock()
    private static let chartURL = FileManager.default.temporaryDirectory
        .appendingPathComponent("SOLBE-chart-" + UUID().uuidString + ".png")

    /// One process-local sRGB chart for import, benchmarks and decoder tests.
    public static var sampleChartURL: URL? {
        chartLock.lock()
        defer { chartLock.unlock() }
        let url = chartURL
        if FileManager.default.fileExists(atPath: url.path) { return url }

        let width = 960, height = 640
        var pixels = [UInt8]()
        pixels.reserveCapacity(width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let level = UInt8(x * 255 / (width - 1))
                let mask = y < height / 2 ? 7 - x * 8 / width : 7
                let value: UInt8 = y < height / 2 ? 232 : level
                for bit in [4, 2, 1] {
                    pixels.append(mask & bit == 0 ? 24 : value)
                }
                pixels.append(255)
            }
        }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let provider = CGDataProvider(data: Data(pixels) as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8,
                                  bitsPerPixel: 32, bytesPerRow: width * 4, space: space,
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
              let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        return url
    }

    public static func url(
        forResource name: String,
        withExtension ext: String?,
        subdirectory: String? = nil,
        in bundle: Bundle? = nil
    ) -> URL? {
        let resolvedBundle = bundle ?? .module
        let candidates: [String?]
        if let subdirectory, !subdirectory.isEmpty {
            candidates = ["Resources/\(subdirectory)", subdirectory]
        } else {
            candidates = ["Resources", nil]
        }

        for dir in candidates {
            if let found = resolvedBundle.url(forResource: name, withExtension: ext, subdirectory: dir) {
                return found
            }
        }
        return nil
    }

    public static func urls(
        forResourcesWithExtension ext: String?,
        subdirectory: String? = nil,
        in bundle: Bundle? = nil
    ) -> [URL] {
        let resolvedBundle = bundle ?? .module
        let candidates: [String?]
        if let subdirectory, !subdirectory.isEmpty {
            candidates = ["Resources/\(subdirectory)", subdirectory]
        } else {
            candidates = ["Resources", nil]
        }

        for dir in candidates {
            if let found = resolvedBundle.urls(forResourcesWithExtension: ext, subdirectory: dir), !found.isEmpty {
                return found
            }
        }
        return []
    }
}
