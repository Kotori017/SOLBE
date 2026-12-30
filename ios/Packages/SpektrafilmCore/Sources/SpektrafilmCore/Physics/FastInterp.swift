import Foundation

/// 1D linear interpolation matching `spektrafilm.utils.fast_interp` and `np.interp`.
public enum FastInterp {

    /// 1D `np.interp(x, xp, fp)` with right-biased binary search and endpoint clamping.
    @inlinable
    public static func interp1D(_ x: Double, xp: [Double], fp: [Double]) -> Double {
        let k = xp.count
        guard k > 0 else { return .nan }
        if k == 1 { return fp[0] }
        if x <= xp[0] { return fp[0] }
        if x >= xp[k - 1] { return fp[k - 1] }

        // searchsorted(xp, x, side='right')
        var lo = 0
        var hi = k
        while lo < hi {
            let mid = (lo + hi) >> 1
            if xp[mid] <= x {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        let low = lo - 1
        let dx = xp[low + 1] - xp[low]
        if dx == 0.0 { return fp[low] }
        let t = (x - xp[low]) / dx
        return fp[low] + t * (fp[low + 1] - fp[low])
    }

    /// Interpolates a vector `xs` against `(xp, fp)`.
    public static func interp1D(_ xs: [Double], xp: [Double], fp: [Double]) -> [Double] {
        xs.map { interp1D($0, xp: xp, fp: fp) }
    }

    /// Per-channel 3-channel image interpolation matching `fast_interp(image, x_axis_2d, y_vals)`.
    /// - Parameters:
    ///   - imageData: Interleaved `[N * 3]` values.
    ///   - xAxisPerChannel: Shape `[3][K]` monotonic ascending axes per channel.
    ///   - yValsPerChannel: Shape `[3][K]` reference y values per channel.
    public static func interpolate3Channel(
        _ imageData: [Double],
        xAxisPerChannel: [[Double]],
        yValsPerChannel: [[Double]]
    ) -> [Double] {
        let k = xAxisPerChannel[0].count
        precondition(k >= 2)
        var invDx = [[Double]](repeating: [Double](repeating: 0.0, count: k - 1), count: 3)
        for c in 0..<3 {
            for i in 0..<(k - 1) {
                let dx = xAxisPerChannel[c][i + 1] - xAxisPerChannel[c][i]
                invDx[c][i] = dx != 0.0 ? (1.0 / dx) : 0.0
            }
        }

        let pixelCount = imageData.count / 3
        var out = [Double](repeating: 0.0, count: imageData.count)
        let x0 = xAxisPerChannel[0], x1 = xAxisPerChannel[1], x2 = xAxisPerChannel[2]
        let y0 = yValsPerChannel[0], y1 = yValsPerChannel[1], y2 = yValsPerChannel[2]
        let inv0 = invDx[0], inv1 = invDx[1], inv2 = invDx[2]

        for p in 0..<pixelCount {
            let idx = p * 3
            out[idx]     = interpSingle(imageData[idx],     xa: x0, ya: y0, invDx: inv0, k: k)
            out[idx + 1] = interpSingle(imageData[idx + 1], xa: x1, ya: y1, invDx: inv1, k: k)
            out[idx + 2] = interpSingle(imageData[idx + 2], xa: x2, ya: y2, invDx: inv2, k: k)
        }
        return out
    }

    private static func interpSingle(
        _ x: Double,
        xa: [Double],
        ya: [Double],
        invDx: [Double],
        k: Int
    ) -> Double {
        if x <= xa[0] { return ya[0] }
        if x >= xa[k - 1] { return ya[k - 1] }
        var lo = 0
        var hi = k
        while lo < hi {
            let mid = (lo + hi) >> 1
            if xa[mid] <= x {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        let low = lo - 1
        let t = (x - xa[low]) * invDx[low]
        return ya[low] + t * (ya[low + 1] - ya[low])
    }
}

/// 2D and 3D LUT interpolation matching `spektrafilm.utils.fast_interp_lut`.
public enum FastInterpLUT {

    @inlinable
    public static func mitchellWeight(_ t: Double, b: Double = 1.0 / 3.0, c: Double = 1.0 / 3.0) -> Double {
        let x = abs(t)
        if x < 1.0 {
            let x2 = x * x
            let x3 = x2 * x
            return (1.0 / 6.0) * ((12.0 - 9.0 * b - 6.0 * c) * x3 + (-18.0 + 12.0 * b + 6.0 * c) * x2 + (6.0 - 2.0 * b))
        } else if x < 2.0 {
            let x2 = x * x
            let x3 = x2 * x
            return (1.0 / 6.0) * ((-b - 6.0 * c) * x3 + (6.0 * b + 30.0 * c) * x2 + (-12.0 * b - 48.0 * c) * x + (8.0 * b + 24.0 * c))
        }
        return 0.0
    }

    @inlinable
    public static func safeIndex(_ idx: Int, _ size: Int) -> Int {
        if idx < 0 { return -idx }
        if idx >= size { return 2 * (size - 1) - idx }
        return idx
    }

    @inlinable
    public static func clampCoordinate(_ coord: Double, _ size: Int) -> Double {
        if coord <= 0.0 { return 0.0 }
        let upper = Double(size - 1)
        if coord >= upper { return upper }
        return coord
    }

    @inlinable
    public static func cubicCoordinateBaseFraction(_ coord: Double, _ size: Int) -> (Int, Double) {
        let c = clampCoordinate(coord, size)
        if c >= Double(size - 1) {
            return (size - 2, 1.0)
        }
        let base = Int(floor(c))
        return (base, c - Double(base))
    }

    // MARK: - 2D Cubic LUT (Mitchell-Netravali, reflected boundary)

    /// Evaluates a 2D LUT of shape `[L][L][3]` (flattened `[i * L * 3 + j * 3 + ch]`) at normalized coordinates `(u, v)` in `[0, 1]`.
    @inlinable
    public static func sampleCubic2D(
        lut: [Double],
        size L: Int,
        u: Double,
        v: Double
    ) -> SIMD3<Double> {
        if L < 2 {
            return SIMD3(lut[0], lut[1], lut[2])
        }
        let scale = Double(L - 1)
        let x = u * scale
        let y = v * scale
        let (xBase, xFrac) = cubicCoordinateBaseFraction(x, L)
        let (yBase, yFrac) = cubicCoordinateBaseFraction(y, L)

        let wx0 = mitchellWeight(xFrac + 1.0)
        let wx1 = mitchellWeight(xFrac)
        let wx2 = mitchellWeight(xFrac - 1.0)
        let wx3 = mitchellWeight(xFrac - 2.0)

        let wy0 = mitchellWeight(yFrac + 1.0)
        let wy1 = mitchellWeight(yFrac)
        let wy2 = mitchellWeight(yFrac - 1.0)
        let wy3 = mitchellWeight(yFrac - 2.0)

        let wx = (wx0, wx1, wx2, wx3)
        let wy = (wy0, wy1, wy2, wy3)

        var out = SIMD3<Double>(0.0, 0.0, 0.0)
        var weightSum = 0.0
        for i in 0..<4 {
            let xi = safeIndex(xBase - 1 + i, L)
            let wxi: Double = i == 0 ? wx.0 : (i == 1 ? wx.1 : (i == 2 ? wx.2 : wx.3))
            for j in 0..<4 {
                let yj = safeIndex(yBase - 1 + j, L)
                let wyj: Double = j == 0 ? wy.0 : (j == 1 ? wy.1 : (j == 2 ? wy.2 : wy.3))
                let w = wxi * wyj
                weightSum += w
                let base = (xi * L + yj) * 3
                out.x += w * lut[base]
                out.y += w * lut[base + 1]
                out.z += w * lut[base + 2]
            }
        }
        if weightSum != 0.0 {
            out /= weightSum
        }
        return out
    }

    // MARK: - 3D PCHIP LUT

    public struct PreparedPchipLUT3D: Sendable {
        public let size: Int
        public let lut: [Double]      // [size^3 * 3]
        public let slopeX: [Double]   // [size^3 * 3]
        public let slopeY: [Double]   // [size^3 * 3]
        public let slopeZ: [Double]   // [size^3 * 3]
        public let cellMin: [Double]  // [(size-1)^3 * 3]
        public let cellMax: [Double]  // [(size-1)^3 * 3]
    }

    private static func fillMonotoneSlopes1D(_ values: [Double]) -> [Double] {
        let size = values.count
        var slopes = [Double](repeating: 0.0, count: size)
        if size == 1 { return slopes }
        var deltas = [Double](repeating: 0.0, count: size - 1)
        for i in 0..<(size - 1) {
            deltas[i] = values[i + 1] - values[i]
        }
        if size == 2 {
            slopes[0] = deltas[0]
            slopes[1] = deltas[0]
            return slopes
        }
        var left = 0.5 * (3.0 * deltas[0] - deltas[1])
        if left * deltas[0] <= 0.0 {
            left = 0.0
        } else if deltas[0] * deltas[1] < 0.0 && abs(left) > abs(3.0 * deltas[0]) {
            left = 3.0 * deltas[0]
        }
        slopes[0] = left

        for i in 1..<(size - 1) {
            let dp = deltas[i - 1]
            let dn = deltas[i]
            if dp == 0.0 || dn == 0.0 || dp * dn <= 0.0 {
                slopes[i] = 0.0
            } else {
                slopes[i] = 2.0 * dp * dn / (dp + dn)
            }
        }

        var right = 0.5 * (3.0 * deltas[size - 2] - deltas[size - 3])
        if right * deltas[size - 2] <= 0.0 {
            right = 0.0
        } else if deltas[size - 2] * deltas[size - 3] < 0.0 && abs(right) > abs(3.0 * deltas[size - 2]) {
            right = 3.0 * deltas[size - 2]
        }
        slopes[size - 1] = right
        return slopes
    }

    public static func preparePchipLUT3D(lut: [Double], size: Int) -> PreparedPchipLUT3D {
        let n3 = size * size * size * 3
        var slopeX = [Double](repeating: 0.0, count: n3)
        var slopeY = [Double](repeating: 0.0, count: n3)
        var slopeZ = [Double](repeating: 0.0, count: n3)

        @inline(__always)
        func idx3(_ i: Int, _ j: Int, _ k: Int, _ c: Int) -> Int {
            ((i * size + j) * size + k) * 3 + c
        }

        var line = [Double](repeating: 0.0, count: size)
        // X slopes
        for j in 0..<size {
            for k in 0..<size {
                for c in 0..<3 {
                    for i in 0..<size { line[i] = lut[idx3(i, j, k, c)] }
                    let s = fillMonotoneSlopes1D(line)
                    for i in 0..<size { slopeX[idx3(i, j, k, c)] = s[i] }
                }
            }
        }
        // Y slopes
        for i in 0..<size {
            for k in 0..<size {
                for c in 0..<3 {
                    for j in 0..<size { line[j] = lut[idx3(i, j, k, c)] }
                    let s = fillMonotoneSlopes1D(line)
                    for j in 0..<size { slopeY[idx3(i, j, k, c)] = s[j] }
                }
            }
        }
        // Z slopes
        for i in 0..<size {
            for j in 0..<size {
                for c in 0..<3 {
                    for k in 0..<size { line[k] = lut[idx3(i, j, k, c)] }
                    let s = fillMonotoneSlopes1D(line)
                    for k in 0..<size { slopeZ[idx3(i, j, k, c)] = s[k] }
                }
            }
        }

        let m = max(size - 1, 0)
        var cellMin = [Double](repeating: 0.0, count: m * m * m * 3)
        var cellMax = [Double](repeating: 0.0, count: m * m * m * 3)
        for i in 0..<m {
            for j in 0..<m {
                for k in 0..<m {
                    for c in 0..<3 {
                        var minVal = lut[idx3(i, j, k, c)]
                        var maxVal = minVal
                        for di in 0..<2 {
                            for dj in 0..<2 {
                                for dk in 0..<2 {
                                    let sample = lut[idx3(i + di, j + dj, k + dk, c)]
                                    if sample < minVal { minVal = sample }
                                    else if sample > maxVal { maxVal = sample }
                                }
                            }
                        }
                        let cIdx = ((i * m + j) * m + k) * 3 + c
                        cellMin[cIdx] = minVal
                        cellMax[cIdx] = maxVal
                    }
                }
            }
        }

        return PreparedPchipLUT3D(
            size: size,
            lut: lut,
            slopeX: slopeX,
            slopeY: slopeY,
            slopeZ: slopeZ,
            cellMin: cellMin,
            cellMax: cellMax
        )
    }

    private static func hermite(_ y0: Double, _ y1: Double, _ m0: Double, _ m1: Double, _ t: Double) -> Double {
        let t2 = t * t
        let t3 = t2 * t
        return (2.0 * t3 - 3.0 * t2 + 1.0) * y0
            + (t3 - 2.0 * t2 + t) * m0
            + (-2.0 * t3 + 3.0 * t2) * y1
            + (t3 - t2) * m1
    }

    private static func linearMix(_ v0: Double, _ v1: Double, _ t: Double) -> Double {
        v0 + t * (v1 - v0)
    }

    public static func applyPchipLUT3D(_ prepared: PreparedPchipLUT3D, normalizedImage: [Double]) -> [Double] {
        let size = prepared.size
        let pixelCount = normalizedImage.count / 3
        var output = [Double](repeating: 0.0, count: normalizedImage.count)
        if size == 1 {
            for p in 0..<pixelCount {
                output[p * 3] = prepared.lut[0]
                output[p * 3 + 1] = prepared.lut[1]
                output[p * 3 + 2] = prepared.lut[2]
            }
            return output
        }

        let scale = Double(size - 1)
        let m = size - 1
        let lut = prepared.lut
        let sx = prepared.slopeX
        let sy = prepared.slopeY
        let sz = prepared.slopeZ
        let cMin = prepared.cellMin
        let cMax = prepared.cellMax

        @inline(__always)
        func idx3(_ i: Int, _ j: Int, _ k: Int, _ c: Int) -> Int {
            ((i * size + j) * size + k) * 3 + c
        }

        for p in 0..<pixelCount {
            let base = p * 3
            let (i, tr) = cubicCoordinateBaseFraction(normalizedImage[base] * scale, size)
            let (j, tg) = cubicCoordinateBaseFraction(normalizedImage[base + 1] * scale, size)
            let (k, tb) = cubicCoordinateBaseFraction(normalizedImage[base + 2] * scale, size)

            let cellBase = ((i * m + j) * m + k) * 3
            for c in 0..<3 {
                let i000 = idx3(i, j, k, c),     i100 = idx3(i + 1, j, k, c)
                let i010 = idx3(i, j + 1, k, c), i110 = idx3(i + 1, j + 1, k, c)
                let i001 = idx3(i, j, k + 1, c), i101 = idx3(i + 1, j, k + 1, c)
                let i011 = idx3(i, j + 1, k + 1, c), i111 = idx3(i + 1, j + 1, k + 1, c)

                let v000 = hermite(lut[i000], lut[i100], sx[i000], sx[i100], tr)
                let v010 = hermite(lut[i010], lut[i110], sx[i010], sx[i110], tr)
                let v001 = hermite(lut[i001], lut[i101], sx[i001], sx[i101], tr)
                let v011 = hermite(lut[i011], lut[i111], sx[i011], sx[i111], tr)

                let sy00 = linearMix(sy[i000], sy[i100], tr)
                let sy10 = linearMix(sy[i010], sy[i110], tr)
                let sy01 = linearMix(sy[i001], sy[i101], tr)
                let sy11 = linearMix(sy[i011], sy[i111], tr)

                let vz0 = hermite(v000, v010, sy00, sy10, tg)
                let vz1 = hermite(v001, v011, sy01, sy11, tg)

                let sz0 = linearMix(linearMix(sz[i000], sz[i100], tr), linearMix(sz[i010], sz[i110], tr), tg)
                let sz1 = linearMix(linearMix(sz[i001], sz[i101], tr), linearMix(sz[i011], sz[i111], tr), tg)

                let interp = hermite(vz0, vz1, sz0, sz1, tb)
                let lo = cMin[cellBase + c]
                let hi = cMax[cellBase + c]
                output[base + c] = min(max(interp, lo), hi)
            }
        }
        return output
    }
}
