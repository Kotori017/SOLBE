/// Double-precision interleaved row-major image buffer used internally by the CPU physics pipeline.
public struct DoubleImage: Sendable, Equatable {
    public var width: Int
    public var height: Int
    public var channels: Int
    /// Row-major `[y * width * channels + x * channels + c]`.
    public var data: [Double]

    public var pixelCount: Int { width * height }

    public init(width: Int, height: Int, channels: Int = 3, data: [Double]) {
        precondition(width >= 0 && height >= 0 && channels > 0)
        precondition(data.count == width * height * channels)
        self.width = width
        self.height = height
        self.channels = channels
        self.data = data
    }

    public init(width: Int, height: Int, channels: Int = 3, repeating value: Double = 0.0) {
        self.width = width
        self.height = height
        self.channels = channels
        self.data = [Double](repeating: value, count: width * height * channels)
    }

    public init(imageBuffer: ImageBuffer) {
        self.width = imageBuffer.width
        self.height = imageBuffer.height
        self.channels = min(imageBuffer.channels, 3)
        let n = imageBuffer.width * imageBuffer.height
        if imageBuffer.channels == 3 {
            self.data = imageBuffer.asDoubleArray()
        } else {
            var rgb = [Double](repeating: 0.0, count: n * 3)
            let srcC = imageBuffer.channels
            for p in 0..<n {
                for c in 0..<min(srcC, 3) {
                    rgb[p * 3 + c] = Double(imageBuffer.data[p * srcC + c])
                }
            }
            self.channels = 3
            self.data = rgb
        }
    }

    public func toImageBuffer() -> ImageBuffer {
        ImageBuffer(width: width, height: height, channels: channels, doubleData: data)
    }
}
