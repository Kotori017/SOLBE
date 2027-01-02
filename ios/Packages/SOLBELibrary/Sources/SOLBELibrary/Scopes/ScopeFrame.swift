import Foundation

/// The pixels being measured: 8-bit RGBA with the sRGB transfer curve.
public struct ScopeFrame: Sendable {
    public enum Space: Sendable {
        case sRGB, displayP3

        /// Linear RGB to CIE XYZ (D65), row by row.
        var toXYZ: [SIMD3<Float>] {
            switch self {
            case .sRGB:
                return [SIMD3(0.4123908, 0.3575843, 0.1804808), SIMD3(0.2126390, 0.7151687, 0.0721923),
                        SIMD3(0.0193308, 0.1191948, 0.9505322)]
            case .displayP3:
                return [SIMD3(0.4865709, 0.2656677, 0.1982173), SIMD3(0.2289746, 0.6917385, 0.0792869),
                        SIMD3(0.0000000, 0.0451134, 1.0439444)]
            }
        }

        public var lumaWeights: SIMD3<Float> { toXYZ[1] }
    }

    public let width: Int
    public let height: Int
    public let pixels: [UInt8]
    public let space: Space

    public init?(width: Int, height: Int, pixels: [UInt8], space: Space) {
        guard width > 0, height > 0, pixels.count == width * height * 4 else { return nil }
        self.width = width
        self.height = height
        self.pixels = pixels
        self.space = space
    }

    /// The colour at a position of 0...1 from the top left.
    public func color(u: Double, v: Double) -> SIMD3<Float> {
        let x = min(max(Int(u * Double(width)), 0), width - 1)
        let y = min(max(Int(v * Double(height)), 0), height - 1)
        let i = (y * width + x) * 4
        return SIMD3(Float(pixels[i]), Float(pixels[i + 1]), Float(pixels[i + 2])) / 255
    }
}
