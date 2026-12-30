import Foundation

extension LayeredBokehPass {
    /// One depth bin, described on the signed-CoC axis (mm; negative = in front of focus).
    struct Bin {
        var radiusOverDiagonal: Float = 0
        var aThis: Float, bThis: Float      // n_k ramp
        var aNext: Float, bNext: Float      // n_{k+1} ramp
        var cThis: Float                    // PSF CoC for known non-member pixels
        var cMemberLo: Float, cMemberHi: Float
        var sourceIsCleanBg: Bool
        var level: Int
        var windowRadius: Int
    }

    // MARK: - Bin layout

    /// Largest PSF half-extent (mm) any member of the signed-CoC range `[lo, hi]` can have, over all
    /// field heights and focus slices (the focus distance may only be known on the GPU).
    static func maxHalfExtentMM(
        lensPack: LensPack, lo: Float, hi: Float, fIndex0: UInt32, fIndex1: UInt32, fBlend: Float
    ) -> Float {
        let axis = lensPack.manifest.atlas.defocusCoCRadiusMM
        let numD = lensPack.numDefocus, numH = lensPack.numField
        guard axis.count == numD, numD > 0, numH > 0, let cMin = axis.first, let cMax = axis.last else {
            return max(abs(lo), abs(hi)) * 1.8
        }
        let ptr = lensPack.sliceHalfExtentBuffer.contents().assumingMemoryBound(to: Float.self)
        let strideF = numD * numH
        let strideFocus = lensPack.numF * strideF
        let f0 = Int(fIndex0), f1 = Int(fIndex1)

        func sliceMax(_ d: Int) -> Float {
            var m: Float = 0
            for foc in 0..<lensPack.numFocus {
                for h in 0..<numH {
                    let v0 = ptr[foc * strideFocus + f0 * strideF + d * numH + h]
                    let v1 = (f1 != f0 && fBlend > 1e-4) ? ptr[foc * strideFocus + f1 * strideF + d * numH + h] : v0
                    let v = v0 + (v1 - v0) * fBlend
                    if v.isFinite { m = max(m, v) }
                }
            }
            return m
        }
        func extent(at c: Float) -> Float {
            let cc = min(max(c, cMin), cMax)
            let extra: Float = (abs(c) > abs(cc) && abs(cc) > 1e-5) ? abs(c) / abs(cc) : 1
            var d0 = numD - 1, d1 = numD - 1
            var t: Float = 0
            if cc <= axis[0] {
                d0 = 0; d1 = 0
            } else if cc < axis[numD - 1] {
                for i in 0..<(numD - 1) where cc <= axis[i + 1] {
                    d0 = i; d1 = i + 1
                    t = (cc - axis[i]) / max(axis[i + 1] - axis[i], 1e-6)
                    break
                }
            }
            // Max over field of a per-field lerp is bounded by the lerp of the per-slice maxima.
            return (sliceMax(d0) * (1 - t) + sliceMax(d1) * t) * extra
        }

        // Piecewise linear along the defocus axis: the maximum sits at an endpoint or an axis node.
        var m = max(extent(at: lo), extent(at: hi))
        for c in axis where c > lo && c < hi {
            m = max(m, extent(at: c))
        }
        return m
    }

    /// Bins ordered far -> near (the compositing order).
    static func makeBins(
        lensPack: LensPack, parameters: BokehParameters, pxPerMM: Float,
        fIndex0: UInt32, fIndex1: UInt32, fBlend: Float,
        imageWidth: Int = 0, imageHeight: Int = 0
    ) -> [Bin] {
        let pixelCount = imageWidth * imageHeight
        let isUltraHighRes = pixelCount > 16_000_000
        let resScale: Float = isUltraHighRes ? min(max(Float(max(imageWidth, imageHeight)) / 4096.0, 1.0), 2.0) : 1.0
        let effectiveFirstRadiusPx = firstBinRadiusPx * resScale
        let effectiveTexelsPerMinRadius: Float = isUltraHighRes ? 4.0 : texelsPerMinRadius

        let maxCoC = max(parameters.maxCoCRadiusMM, 0.05)
        var centres: [Float] = []
        var c = effectiveFirstRadiusPx / max(pxPerMM, 1e-3)
        while c < maxCoC && centres.count < 40 {
            centres.append(c)
            c *= binRatio
        }
        centres.append(maxCoC)
        let j = centres.count
        let always: (Float, Float) = (-1e30, -1e29)   // ramp == 1 everywhere
        let never: (Float, Float) = (1e29, 1e30)      // ramp == 0 everywhere
        let fgEps: Float = 1e-4                       // matches `kLayerFgEps` / clean-background hollowing

        func finish(_ b: Bin) -> Bin {
            var bin = b
            bin.radiusOverDiagonal = abs(b.cThis) / (2 * lensPack.imageCircleRadiusMM)
            let extentPx = maxHalfExtentMM(
                lensPack: lensPack, lo: bin.cMemberLo, hi: bin.cMemberHi,
                fIndex0: fIndex0, fIndex1: fIndex1, fBlend: fBlend
            ) * pxPerMM
            let minRadiusPx = min(abs(bin.cMemberLo), abs(bin.cMemberHi)) * pxPerMM
            let level = Int(floor(log2(max(minRadiusPx / effectiveTexelsPerMinRadius, 1.0))))
            bin.level = min(max(level, 0), 8)
            bin.windowRadius = max(Int(ceil(extentPx * 1.4143 / Float(1 << bin.level))) + 1, 1)
            return bin
        }

        var bins: [Bin] = []

        // Behind focus, farthest first: centres[j-1] ... centres[0], then the in-focus bin (centre 0).
        for i in stride(from: j - 1, through: 0, by: -1) {
            let prev: Float = (i == 0) ? 0 : centres[i - 1]
            let next: (Float, Float) = (i == j - 1) ? never : (centres[i], centres[i + 1])
            bins.append(finish(Bin(
                aThis: prev, bThis: centres[i], aNext: next.0, bNext: next.1,
                cThis: centres[i], cMemberLo: prev, cMemberHi: (i == j - 1) ? maxCoC : centres[i + 1],
                sourceIsCleanBg: true, level: 0, windowRadius: 1
            )))
        }
        let firstNearRamp: (Float, Float) = (-1.5 * fgEps, -fgEps)
        bins.append(finish(Bin(
            aThis: always.0, bThis: always.1, aNext: 0, bNext: centres[0],
            cThis: 0, cMemberLo: 0, cMemberHi: centres[0],
            sourceIsCleanBg: true, level: 0, windowRadius: 1
        )))

        // In front of focus, from just in front of the focus plane out to the nearest bin.
        for i in 0..<j {
            let cThis = -centres[i]
            let nearer: (Float, Float) = (i == j - 1) ? always : (-centres[i + 1], -centres[i])
            // The bin next to the focus plane owns everything up to the foreground threshold.
            let farther: (Float, Float) = (i == 0) ? firstNearRamp : (-centres[i], -centres[i - 1])
            bins.append(finish(Bin(
                aThis: nearer.0, bThis: nearer.1, aNext: farther.0, bNext: farther.1,
                cThis: cThis, cMemberLo: (i == j - 1) ? -maxCoC : -centres[i + 1],
                cMemberHi: farther.1,
                sourceIsCleanBg: false, level: 0, windowRadius: 1
            )))
        }
        if ProcessInfo.processInfo.environment["LAYERED_DEBUG"] != nil {
            for b in bins {
                print(String(format: "bin c=%+.4fmm (%+.1fpx) members[%+.4f,%+.4f] L=%d W=%d %@",
                             b.cThis, b.cThis * pxPerMM, b.cMemberLo, b.cMemberHi, b.level, b.windowRadius,
                             b.sourceIsCleanBg ? "bg" : "fg"))
            }
        }
        return bins
    }
}
