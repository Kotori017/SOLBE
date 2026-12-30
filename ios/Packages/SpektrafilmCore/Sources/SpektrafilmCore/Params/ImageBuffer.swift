import Foundation

/// Interleaved row-major RGB floating-point image buffer shared across CPU, Metal, and UI layers.
public struct ImageBuffer: Codable, Sendable, Equatable {
    public var width: Int
    public var height: Int
    public var channels: Int
    /// Interleaved row-major `[y * width * channels + x * channels + c]` pixel values.
    public var data: [Float]

    public var pixelCount: Int { width * height }
    public var isEmpty: Bool { width <= 0 || height <= 0 || data.isEmpty }

    public init(width: Int, height: Int, channels: Int = 3, data: [Float]) {
        precondition(width >= 0 && height >= 0 && channels > 0)
        precondition(data.count == width * height * channels, "ImageBuffer data length must equal width * height * channels")
        self.width = width
        self.height = height
        self.channels = channels
        self.data = data
    }

    public init(width: Int, height: Int, channels: Int = 3, repeating value: Float = 0.0) {
        precondition(width >= 0 && height >= 0 && channels > 0)
        self.width = width
        self.height = height
        self.channels = channels
        self.data = [Float](repeating: value, count: width * height * channels)
    }

    public init(width: Int, height: Int, channels: Int = 3, doubleData: [Double]) {
        self.init(width: width, height: height, channels: channels, data: doubleData.map { Float($0) })
    }

    public func asDoubleArray() -> [Double] {
        data.map { Double($0) }
    }

    @inlinable
    public func index(x: Int, y: Int, channel: Int = 0) -> Int {
        (y * width + x) * channels + channel
    }

    @inlinable
    public func pixel(x: Int, y: Int) -> SIMD3<Float> {
        let base = (y * width + x) * channels
        return SIMD3(data[base], data[base + 1], data[base + 2])
    }

    public func cropped(to aspectRatio: FilmAspectRatio?) -> ImageBuffer {
        guard let aspectRatio, !isEmpty else { return self }
        let rect = aspectRatio.cropRect(width: width, height: height)
        guard rect.width != width || rect.height != height else { return self }
        var pixels: [Float] = []
        let rowLength = rect.width * channels
        pixels.reserveCapacity(rowLength * rect.height)
        for y in rect.y..<(rect.y + rect.height) {
            let start = index(x: rect.x, y: y)
            pixels.append(contentsOf: data[start..<(start + rowLength)])
        }
        return ImageBuffer(width: rect.width, height: rect.height, channels: channels, data: pixels)
    }

    /// High-quality anti-aliased separable Lanczos-2 downscaler operating directly on Float32 pixels.
    /// Processes in horizontal strips across available cores to keep peak scratch memory small (< ~10 MB)
    /// even for 48 MP → 12 MP exports.
    public func downscaled(toWidth dstW: Int, height dstH: Int) -> ImageBuffer {
        if isEmpty { return self }
        guard dstW > 0, dstH > 0 else {
            return ImageBuffer(width: max(dstW, 0), height: max(dstH, 0), channels: max(channels, 1), data: [])
        }
        if dstW == width && dstH == height {
            return self
        }

        struct TapSet {
            let start: Int
            let weights: [Float]
        }

        func makeTaps(srcSize: Int, dstSize: Int) -> [TapSet] {
            let scale = Double(dstSize) / Double(srcSize)
            let filterScale = min(scale, 1.0)
            let support = 2.0 / filterScale
            let invScale = 1.0 / scale
            var sets = [TapSet]()
            sets.reserveCapacity(dstSize)

            @inline(__always)
            func lanczos2(_ x: Double) -> Double {
                let ax = abs(x)
                if ax < 1e-9 { return 1.0 }
                if ax >= 2.0 { return 0.0 }
                let px = Double.pi * ax
                let pxHalf = px * 0.5
                return (sin(px) / px) * (sin(pxHalf) / pxHalf)
            }

            for dstIdx in 0..<dstSize {
                let center = (Double(dstIdx) + 0.5) * invScale - 0.5
                let left = max(0, Int(floor(center - support)))
                let right = min(srcSize - 1, Int(ceil(center + support)))
                var weights = [Double]()
                weights.reserveCapacity(max(1, right - left + 1))
                var sum = 0.0
                for srcIdx in left...right {
                    let w = lanczos2((Double(srcIdx) - center) * filterScale)
                    weights.append(w)
                    sum += w
                }
                let invSum = (sum != 0.0 && sum.isFinite) ? (1.0 / sum) : 1.0
                sets.append(TapSet(start: left, weights: weights.map { Float($0 * invSum) }))
            }
            return sets
        }

        let xTaps = makeTaps(srcSize: width, dstSize: dstW)
        let yTaps = makeTaps(srcSize: height, dstSize: dstH)
        let ch = channels
        let srcW = width
        let srcData = data
        let stripHeight = 64
        let stripCount = (dstH + stripHeight - 1) / stripHeight

        let outputData = [Float](unsafeUninitializedCapacity: dstW * dstH * ch) { outBuf, initializedCount in
            guard let outBase = outBuf.baseAddress else {
                initializedCount = 0
                return
            }
            srcData.withUnsafeBufferPointer { srcBuf in
                guard let srcBase = srcBuf.baseAddress else { return }

                DispatchQueue.concurrentPerform(iterations: stripCount) { stripIdx in
                    let yStart = stripIdx * stripHeight
                    let yEnd = min(dstH, yStart + stripHeight)
                    guard yStart < yEnd else { return }

                    var minSrcY = height - 1
                    var maxSrcY = 0
                    for dy in yStart..<yEnd {
                        let tap = yTaps[dy]
                        if tap.start < minSrcY { minSrcY = tap.start }
                        let last = tap.start + tap.weights.count - 1
                        if last > maxSrcY { maxSrcY = last }
                    }
                    let neededRows = maxSrcY - minSrcY + 1
                    var horiz = [Float](repeating: 0, count: neededRows * dstW * ch)

                    horiz.withUnsafeMutableBufferPointer { hBuf in
                        guard let hBase = hBuf.baseAddress else { return }

                        // Horizontal pass for only the source rows required by this output strip.
                        for localRow in 0..<neededRows {
                            let sy = minSrcY + localRow
                            let srcRowBase = sy * srcW * ch
                            let hRowBase = localRow * dstW * ch
                            for dx in 0..<dstW {
                                let tap = xTaps[dx]
                                let dstPixel = hRowBase + dx * ch
                                if ch == 3 {
                                    var r: Float = 0
                                    var g: Float = 0
                                    var b: Float = 0
                                    var sIdx = srcRowBase + tap.start * 3
                                    for w in tap.weights {
                                        r += srcBase[sIdx] * w
                                        g += srcBase[sIdx + 1] * w
                                        b += srcBase[sIdx + 2] * w
                                        sIdx += 3
                                    }
                                    hBase[dstPixel] = r
                                    hBase[dstPixel + 1] = g
                                    hBase[dstPixel + 2] = b
                                } else {
                                    for c in 0..<ch {
                                        var acc: Float = 0
                                        var sIdx = srcRowBase + tap.start * ch + c
                                        for w in tap.weights {
                                            acc += srcBase[sIdx] * w
                                            sIdx += ch
                                        }
                                        hBase[dstPixel + c] = acc
                                    }
                                }
                            }
                        }

                        // Vertical pass combining the horizontally-resampled rows into the output strip.
                        let rowFloats = dstW * ch
                        for dy in yStart..<yEnd {
                            let tap = yTaps[dy]
                            let dstRowBase = dy * rowFloats
                            for i in 0..<rowFloats {
                                outBase[dstRowBase + i] = 0
                            }
                            for (k, w) in tap.weights.enumerated() {
                                let hRowBase = (tap.start + k - minSrcY) * rowFloats
                                for i in 0..<rowFloats {
                                    outBase[dstRowBase + i] += hBase[hRowBase + i] * w
                                }
                            }
                        }
                    }
                }
            }
            initializedCount = dstW * dstH * ch
        }

        return ImageBuffer(width: dstW, height: dstH, channels: ch, data: outputData)
    }
}
