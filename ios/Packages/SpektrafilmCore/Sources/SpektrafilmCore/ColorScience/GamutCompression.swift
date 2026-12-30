import Foundation
import simd

/// Input & output gamut compression matching `spektrafilm.utils.gamut_compression`.
public enum GamutCompression {

    // MARK: - Triangular <-> Square Coordinate Mapping (shared with SpectralUpsampling)

    @inlinable
    public static func tri2quad(_ tc: SIMD2<Double>) -> SIMD2<Double> {
        let tx = tc.x
        let ty = tc.y
        let y = ty / max(1.0 - tx, 1e-10)
        let x = (1.0 - tx) * (1.0 - tx)
        return SIMD2(min(max(x, 0.0), 1.0), min(max(y, 0.0), 1.0))
    }

    @inlinable
    public static func quad2tri(_ xy: SIMD2<Double>) -> SIMD2<Double> {
        let sx = sqrt(max(xy.x, 0.0))
        let tx = 1.0 - sx
        let ty = xy.y * sx
        return SIMD2(tx, ty)
    }

    // MARK: - Spectral Locus Polygon

    /// Closed CIE 1931 2° visible spectral locus polygon in xy (5 nm steps, 380...700 nm, first vertex repeated).
    public static let spectralLocusXY: [SIMD2<Double>] = {
        let cmfs = SpectralTables.shared.cmfsCIE1931_2Deg
        // 380 nm is index 0, 700 nm is index 64 ((700 - 380)/5 = 64)
        let count = min(65, cmfs.count)
        var poly: [SIMD2<Double>] = []
        poly.reserveCapacity(count + 1)
        for i in 0..<count {
            let x = cmfs[i][0]
            let y = cmfs[i][1]
            let z = cmfs[i][2]
            let total = max(x + y + z, 1e-12)
            poly.append(SIMD2(x / total, y / total))
        }
        if let first = poly.first {
            poly.append(first)
        }
        return poly
    }()

    /// Standard ray-casting point-in-polygon check matching `matplotlib.path.Path.contains_points`.
    @inlinable
    public static func pointInPolygon(_ p: SIMD2<Double>, polygon: [SIMD2<Double>]) -> Bool {
        var inside = false
        let n = polygon.count
        guard n >= 3 else { return false }
        for i in 0..<(n - 1) {
            let a = polygon[i]
            let b = polygon[i + 1]
            let cond = (a.y > p.y) != (b.y > p.y)
            if cond {
                let xIntersect = (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x
                if p.x < xIntersect {
                    inside.toggle()
                }
            }
        }
        return inside
    }

    // MARK: - Reinhard Knee

    @inlinable
    public static func reinhardKnee(
        _ d: Double,
        threshold: Double,
        limit: Double,
        power: Double
    ) -> Double {
        if limit <= threshold + 1e-9 {
            return min(d, limit)
        }
        guard d > threshold else { return d }
        let scale = limit - threshold
        let x = (d - threshold) / scale
        let safePower = max(power, 1e-6)
        let y = x / pow(1.0 + pow(x, safePower), 1.0 / safePower)
        return threshold + scale * y
    }

    // MARK: - Ray-Polygon Distance & XY Radial Compression

    @inlinable
    public static func rayPolygonDistance(
        origin: SIMD2<Double>,
        direction: SIMD2<Double>,
        polygon: [SIMD2<Double>]
    ) -> Double {
        var tMin = Double.infinity
        let dx = direction.x
        let dy = direction.y
        for k in 0..<(polygon.count - 1) {
            let a = polygon[k]
            let b = polygon[k + 1]
            let ex = b.x - a.x
            let ey = b.y - a.y
            let denom = dx * ey - dy * ex
            if abs(denom) > 1e-12 {
                let ox = origin.x - a.x
                let oy = origin.y - a.y
                let t = (-ox * ey + oy * ex) / denom
                let s = (-ox * dy + oy * dx) / denom
                if t > 1e-9 && s >= 0.0 && s <= 1.0 && t < tMin {
                    tMin = t
                }
            }
        }
        return tMin
    }

    public static func compressXYRadial(
        _ xy: SIMD2<Double>,
        whiteXY: SIMD2<Double>,
        threshold: Double,
        limit: Double,
        power: Double,
        locus: [SIMD2<Double>] = spectralLocusXY
    ) -> SIMD2<Double> {
        let delta = xy - whiteXY
        let dist = hypot(delta.x, delta.y)
        if dist < 1e-9 {
            return xy
        }
        let safeDist = max(dist, 1e-12)
        let direction = delta / safeDist
        let boundary = rayPolygonDistance(origin: whiteXY, direction: direction, polygon: locus)
        let dNorm = dist / max(boundary, 1e-12)
        let dCompressed = reinhardKnee(dNorm, threshold: threshold, limit: limit, power: power)
        return whiteXY + direction * (dCompressed * boundary)
    }

    public static func compressXY(
        _ xy: SIMD2<Double>,
        whiteXY: SIMD2<Double>,
        spec: InputGamutCompressSpec,
        locus: [SIMD2<Double>] = spectralLocusXY
    ) -> SIMD2<Double> {
        guard spec.active else { return xy }
        let threshold = spec.knee.x
        let limit = spec.knee.y
        let power = spec.knee.z
        switch spec.algorithm {
        case "xy":
            return compressXYRadial(
                xy,
                whiteXY: whiteXY,
                threshold: threshold,
                limit: limit,
                power: power,
                locus: locus
            )
        case "oklch":
            return compressXYOklchChroma(
                xy,
                threshold: threshold,
                limit: limit,
                power: power,
                locus: locus
            )
        default:
            return xy
        }
    }

    // MARK: - Input Oklch Chroma Compression

    private static let tableNL = 64
    private static let tableNH = 720
    private static let tableNBisect = 18

    private struct CMaxTable: Sendable {
        let lGrid: [Double]
        let hGrid: [Double]
        let table: [Double] // row-major [lIdx * nH + hIdx]
        let nL: Int
        let nH: Int

        func lookup(L: Double, h: Double) -> Double {
            let clampedL = min(max(L, lGrid[0]), lGrid[nL - 1])
            let hStep = hGrid[1] - hGrid[0]
            let hIdx = (h - hGrid[0]) / hStep
            let hFloor = Int(floor(hIdx))
            var hLo = hFloor % nH
            if hLo < 0 { hLo += nH }
            let hHi = (hLo + 1) % nH
            let hFrac = hIdx - Double(hFloor)

            let lIdx = (clampedL - lGrid[0]) / (lGrid[nL - 1] - lGrid[0]) * Double(nL - 1)
            let lLo = min(max(Int(floor(lIdx)), 0), nL - 2)
            let lHi = lLo + 1
            let lFrac = lIdx - Double(lLo)

            let v00 = table[lLo * nH + hLo]
            let v01 = table[lLo * nH + hHi]
            let v10 = table[lHi * nH + hLo]
            let v11 = table[lHi * nH + hHi]

            return v00 * (1.0 - lFrac) * (1.0 - hFrac)
                + v01 * (1.0 - lFrac) * hFrac
                + v10 * lFrac * (1.0 - hFrac)
                + v11 * lFrac * hFrac
        }
    }

    private static let tableLock = NSLock()
    private static var inputOklchTableCache: CMaxTable?
    private static var outputCMaxCache: [String: CMaxTable] = [:]

    private static func getInputOklchCMaxTable(locus: [SIMD2<Double>]) -> CMaxTable {
        tableLock.lock()
        defer { tableLock.unlock() }
        if let cached = inputOklchTableCache, locus.count == spectralLocusXY.count {
            return cached
        }
        let nL = tableNL
        let nH = tableNH
        let lGrid = (0..<nL).map { 0.05 + Double($0) * (1.0 - 0.05) / Double(nL - 1) }
        let hStep = (2.0 * Double.pi) / Double(nH)
        let hGrid = (0..<nH).map { -Double.pi + Double($0) * hStep }
        let cosH = hGrid.map { cos($0) }
        let sinH = hGrid.map { sin($0) }

        var table = [Double](repeating: 0.0, count: nL * nH)
        for li in 0..<nL {
            let L = lGrid[li]
            for hi in 0..<nH {
                var lo = 0.0
                var hiVal = 0.5
                let ch = cosH[hi]
                let sh = sinH[hi]
                for _ in 0..<tableNBisect {
                    let mid = (lo + hiVal) * 0.5
                    let xyz = oklabToXYZ(SIMD3(L, mid * ch, mid * sh))
                    let xy = ColorSpace.xyzToXY(xyz)
                    if pointInPolygon(xy, polygon: locus) {
                        lo = mid
                    } else {
                        hiVal = mid
                    }
                }
                table[li * nH + hi] = lo
            }
        }
        let built = CMaxTable(lGrid: lGrid, hGrid: hGrid, table: table, nL: nL, nH: nH)
        if locus.count == spectralLocusXY.count {
            inputOklchTableCache = built
        }
        return built
    }

    public static func compressXYOklchChroma(
        _ xy: SIMD2<Double>,
        threshold: Double,
        limit: Double,
        power: Double,
        locus: [SIMD2<Double>] = spectralLocusXY
    ) -> SIMD2<Double> {
        let cMaxTable = getInputOklchCMaxTable(locus: locus)
        let xyz = ColorSpace.xyToXYZ(xy)
        let lab = xyzToOklab(xyz)
        let L = lab.x
        let a = lab.y
        let b = lab.z
        let C = hypot(a, b)
        let h = atan2(b, a)
        let cMax = max(cMaxTable.lookup(L: L, h: h), 1e-9)
        let dNorm = C / cMax
        let dComp = reinhardKnee(dNorm, threshold: threshold, limit: limit, power: power)
        let cNew = dComp * cMax
        let labNew = SIMD3(L, cNew * cos(h), cNew * sin(h))
        let xyzNew = oklabToXYZ(labNew)
        let total = max(xyzNew.x + xyzNew.y + xyzNew.z, 1e-12)
        return SIMD2(xyzNew.x / total, xyzNew.y / total)
    }

    // MARK: - TC LUT Remap-Resample (Input Gamut Compression)

    /// Bakes input gamut compression into a `tc_lut` (`[H][W][3]` flattened row-major `[i * W * 3 + j * 3 + ch]`).
    public static func remapTCLutForCompression(
        tcLut: [Double],
        width: Int,
        height: Int,
        referenceIlluminantXY: SIMD2<Double>,
        spec: InputGamutCompressSpec
    ) -> [Double] {
        guard spec.active else { return tcLut }
        var newLut = [Double](repeating: 0.0, count: tcLut.count)
        let hm1 = Double(height - 1)
        let wm1 = Double(width - 1)

        for i in 0..<height {
            let tx = Double(i) / hm1
            for j in 0..<width {
                let ty = Double(j) / wm1
                let xyCell = quad2tri(SIMD2(tx, ty))
                let xyCompressed = compressXY(xyCell, whiteXY: referenceIlluminantXY, spec: spec)
                let tcCompressed = tri2quad(xyCompressed)

                let ci = tcCompressed.x * hm1
                let cj = tcCompressed.y * wm1

                // Bilinear sample with mode='nearest' matching scipy.ndimage.map_coordinates(order=1, mode='nearest')
                let ciClamped = min(max(ci, 0.0), hm1)
                let cjClamped = min(max(cj, 0.0), wm1)
                let i0 = Int(floor(ciClamped))
                let j0 = Int(floor(cjClamped))
                let i1 = min(i0 + 1, height - 1)
                let j1 = min(j0 + 1, width - 1)
                let fi = ciClamped - Double(i0)
                let fj = cjClamped - Double(j0)

                let w00 = (1.0 - fi) * (1.0 - fj)
                let w01 = (1.0 - fi) * fj
                let w10 = fi * (1.0 - fj)
                let w11 = fi * fj

                let base00 = (i0 * width + j0) * 3
                let base01 = (i0 * width + j1) * 3
                let base10 = (i1 * width + j0) * 3
                let base11 = (i1 * width + j1) * 3
                let dstBase = (i * width + j) * 3

                for ch in 0..<3 {
                    newLut[dstBase + ch] =
                        w00 * tcLut[base00 + ch] +
                        w01 * tcLut[base01 + ch] +
                        w10 * tcLut[base10 + ch] +
                        w11 * tcLut[base11 + ch]
                }
            }
        }
        return newLut
    }

    // MARK: - Perceptual Color Spaces: Oklab / Oklrab

    @usableFromInline static let oklabM1 = Mat3x3(
        SIMD3(0.8189330101, 0.3618667424, -0.1288597137),
        SIMD3(0.0329845436, 0.9293118715, 0.0361456387),
        SIMD3(0.0482003018, 0.2643662691, 0.633851707)
    )
    @usableFromInline static let oklabM1Inv = oklabM1.inverted()

    @usableFromInline static let oklabM2 = Mat3x3(
        SIMD3(0.2104542553, 0.793617785, -0.0040720468),
        SIMD3(1.9779984951, -2.428592205, 0.4505937099),
        SIMD3(0.0259040371, 0.7827717662, -0.808675766)
    )
    @usableFromInline static let oklabM2Inv = oklabM2.inverted()

    @inlinable
    public static func xyzToOklab(_ xyz: SIMD3<Double>) -> SIMD3<Double> {
        let lms = oklabM1.multiply(xyz)
        let lmsP = SIMD3(
            CCTF.spow(lms.x, 1.0 / 3.0),
            CCTF.spow(lms.y, 1.0 / 3.0),
            CCTF.spow(lms.z, 1.0 / 3.0)
        )
        return oklabM2.multiply(lmsP)
    }

    @inlinable
    public static func oklabToXYZ(_ lab: SIMD3<Double>) -> SIMD3<Double> {
        let lmsP = oklabM2Inv.multiply(lab)
        let lms = SIMD3(
            lmsP.x * lmsP.x * lmsP.x,
            lmsP.y * lmsP.y * lmsP.y,
            lmsP.z * lmsP.z * lmsP.z
        )
        return oklabM1Inv.multiply(lms)
    }

    @usableFromInline static let oklrabK1 = 0.206
    @usableFromInline static let oklrabK2 = 0.03
    @usableFromInline static let oklrabK3 = (1.0 + 0.206) / (1.0 + 0.03)

    @inlinable
    public static func oklabLToOklrabLr(_ L: Double) -> Double {
        let t = oklrabK3 * L - oklrabK1
        return 0.5 * (t + sqrt(t * t + 4.0 * oklrabK2 * oklrabK3 * L))
    }

    @inlinable
    public static func oklrabLrToOklabL(_ Lr: Double) -> Double {
        (Lr * (Lr + oklrabK1)) / (oklrabK3 * (Lr + oklrabK2))
    }

    // MARK: - Perceptual Color Space: JzAzBz (Safdar 2017)

    private static let jzazbzYW: Double = 100.0
    private static let jzazbzB: Double = 1.15
    private static let jzazbzG: Double = 0.66
    private static let jzazbzD: Double = -0.56
    private static let jzazbzD0: Double = 1.6295499532821566e-11
    private static let jzazbzC1: Double = 0.8359375
    private static let jzazbzC2: Double = 18.8515625
    private static let jzazbzC3: Double = 18.6875
    private static let jzazbzM1: Double = 0.1593017578125
    private static let jzazbzM2: Double = 1.7 * 2523.0 / 32.0 // 134.034375

    private static let jzazbzXYZToLMS = Mat3x3(
        SIMD3(0.41478972, 0.579999, 0.014648),
        SIMD3(-0.20151, 1.120649, 0.0531008),
        SIMD3(-0.0166008, 0.2648, 0.6684799)
    )
    private static let jzazbzLMSToXYZ = jzazbzXYZToLMS.inverted()

    private static let jzazbzLMSpToIzazbz = Mat3x3(
        SIMD3(0.5, 0.5, 0.0),
        SIMD3(3.524, -4.066708, 0.542708),
        SIMD3(0.199076, 1.096799, -1.295875)
    )
    private static let jzazbzIzazbzToLMSp = jzazbzLMSpToIzazbz.inverted()

    private static func pqEncodeJz(_ c: Double) -> Double {
        let yp = CCTF.spow(c / 10000.0, jzazbzM1)
        return CCTF.spow((jzazbzC1 + jzazbzC2 * yp) / (1.0 + jzazbzC3 * yp), jzazbzM2)
    }

    private static func pqDecodeJz(_ n: Double) -> Double {
        let vp = CCTF.spow(n, 1.0 / jzazbzM2)
        let num = max(0.0, vp - jzazbzC1)
        let l = CCTF.spow(num / (jzazbzC2 - jzazbzC3 * vp), 1.0 / jzazbzM1)
        return 10000.0 * l
    }

    public static func xyzToJzazbz(_ xyzD65Absolute: SIMD3<Double>) -> SIMD3<Double> {
        let xp = jzazbzB * xyzD65Absolute.x - (jzazbzB - 1.0) * xyzD65Absolute.z
        let yp = jzazbzG * xyzD65Absolute.y - (jzazbzG - 1.0) * xyzD65Absolute.x
        let lms = jzazbzXYZToLMS.multiply(SIMD3(xp, yp, xyzD65Absolute.z))
        let lmsP = SIMD3(pqEncodeJz(lms.x), pqEncodeJz(lms.y), pqEncodeJz(lms.z))
        let izazbz = jzazbzLMSpToIzazbz.multiply(lmsP)
        let iz = izazbz.x
        let jz = ((1.0 + jzazbzD) * iz) / (1.0 + jzazbzD * iz) - jzazbzD0
        return SIMD3(jz, izazbz.y, izazbz.z)
    }

    public static func jzazbzToXYZ(_ jab: SIMD3<Double>) -> SIMD3<Double> {
        let jz = jab.x
        let iz = (jz + jzazbzD0) / (1.0 + jzazbzD - jzazbzD * (jz + jzazbzD0))
        let lmsP = jzazbzIzazbzToLMSp.multiply(SIMD3(iz, jab.y, jab.z))
        let lms = SIMD3(pqDecodeJz(lmsP.x), pqDecodeJz(lmsP.y), pqDecodeJz(lmsP.z))
        let xyzP = jzazbzLMSToXYZ.multiply(lms)
        let z = xyzP.z
        let x = (xyzP.x + (jzazbzB - 1.0) * z) / jzazbzB
        let y = (xyzP.y + (jzazbzG - 1.0) * x) / jzazbzG
        return SIMD3(x, y, z)
    }

    // MARK: - Perceptual Color Space: CAM16-UCS (Li et al. 2017)

    private static let cam16LA: Double = 64.0
    private static let cam16Yb: Double = 20.0
    private static let cam16F: Double = 1.0
    private static let cam16C: Double = 0.69
    private static let cam16Nc: Double = 1.0
    private static let cam16C1: Double = 0.007
    private static let cam16C2: Double = 0.0228

    private static let cam16Mat = ChromaticAdaptationTransform.cat16.matrix
    private static let cam16MatInv = ChromaticAdaptationTransform.cat16.inverseMatrix

    private struct CAM16Context: Sendable {
        let xyzW100: SIMD3<Double>
        let dRGB: SIMD3<Double>
        let n: Double
        let fL: Double
        let nBB: Double
        let nCB: Double
        let z: Double
        let aW: Double
    }

    private static func makeCAM16Context(xyzWUnitY: SIMD3<Double>) -> CAM16Context {
        let xyzW = xyzWUnitY * 100.0
        let yW = xyzW.y
        let rgbW = cam16Mat.multiply(xyzW)
        let d = min(max(cam16F * (1.0 - (1.0 / 3.6) * exp((-cam16LA - 42.0) / 92.0)), 0.0), 1.0)
        let n = cam16Yb / yW
        let k = 1.0 / (5.0 * cam16LA + 1.0)
        let k4 = k * k * k * k
        let fL = 0.2 * k4 * (5.0 * cam16LA) + 0.1 * (1.0 - k4) * (1.0 - k4) * CCTF.spow(5.0 * cam16LA, 1.0 / 3.0)
        let nBB = 0.725 * CCTF.spow(1.0 / n, 0.2)
        let nCB = nBB
        let z = 1.48 + sqrt(n)

        let dRGB = SIMD3(
            d * yW / rgbW.x + 1.0 - d,
            d * yW / rgbW.y + 1.0 - d,
            d * yW / rgbW.z + 1.0 - d
        )
        let rgbWC = dRGB * rgbW
        let rgbAW = cam16CompressForward(rgbWC, fL: fL)
        let aW = (2.0 * rgbAW.x + rgbAW.y + 0.05 * rgbAW.z - 0.305) * nBB
        return CAM16Context(xyzW100: xyzW, dRGB: dRGB, n: n, fL: fL, nBB: nBB, nCB: nCB, z: z, aW: aW)
    }

    private static func cam16CompressForward(_ rgb: SIMD3<Double>, fL: Double) -> SIMD3<Double> {
        func comp(_ v: Double) -> Double {
            let s = v > 0.0 ? 1.0 : (v < 0.0 ? -1.0 : 0.0)
            let flv = CCTF.spow(fL * abs(v) / 100.0, 0.42)
            return (400.0 * s * flv) / (27.13 + flv) + 0.1
        }
        return SIMD3(comp(rgb.x), comp(rgb.y), comp(rgb.z))
    }

    private static func cam16CompressInverse(_ rgbA: SIMD3<Double>, fL: Double) -> SIMD3<Double> {
        func inv(_ v: Double) -> Double {
            let vm = v - 0.1
            let s = vm > 0.0 ? 1.0 : (vm < 0.0 ? -1.0 : 0.0)
            let av = abs(vm)
            return s * 100.0 / fL * CCTF.spow((27.13 * av) / (400.0 - av), 1.0 / 0.42)
        }
        return SIMD3(inv(rgbA.x), inv(rgbA.y), inv(rgbA.z))
    }

    private static func xyzToCAM16UCS(_ xyzUnit: SIMD3<Double>, ctx: CAM16Context) -> SIMD3<Double> {
        let xyz = xyzUnit * 100.0
        let rgb = cam16Mat.multiply(xyz)
        let rgbC = ctx.dRGB * rgb
        let rgbA = cam16CompressForward(rgbC, fL: ctx.fL)

        let a = rgbA.x - 12.0 * rgbA.y / 11.0 + rgbA.z / 11.0
        let b = (rgbA.x + rgbA.y - 2.0 * rgbA.z) / 9.0
        var hDeg = atan2(b, a) * 180.0 / Double.pi
        hDeg = hDeg.truncatingRemainder(dividingBy: 360.0)
        if hDeg < 0.0 { hDeg += 360.0 }

        let eT = 0.25 * (cos(2.0 + hDeg * Double.pi / 180.0) + 3.8)
        let aStim = (2.0 * rgbA.x + rgbA.y + 0.05 * rgbA.z - 0.305) * ctx.nBB
        let J = 100.0 * CCTF.spow(aStim / ctx.aW, cam16C * ctx.z)

        let denomT = rgbA.x + rgbA.y + 21.0 * rgbA.z / 20.0
        let t = denomT != 0.0
            ? ((50000.0 / 13.0) * cam16Nc * ctx.nCB) * (eT * sqrt(a * a + b * b) / denomT)
            : 0.0
        let C = CCTF.spow(t, 0.9) * CCTF.spow(J / 100.0, 0.5) * CCTF.spow(1.64 - pow(0.29, ctx.n), 0.73)
        let M = C * CCTF.spow(ctx.fL, 0.25)

        let jp = ((1.0 + 100.0 * cam16C1) * J) / (1.0 + cam16C1 * J)
        let mp = (1.0 / cam16C2) * log1p(cam16C2 * M)
        let hRad = hDeg * Double.pi / 180.0
        return SIMD3(jp, mp * cos(hRad), mp * sin(hRad))
    }

    private static func cam16UCSToXYZ(_ jab: SIMD3<Double>, ctx: CAM16Context) -> SIMD3<Double> {
        let jp = jab.x
        let ap = jab.y
        let bp = jab.z

        let J = jp / (1.0 + cam16C1 * (100.0 - jp))
        let mp = hypot(ap, bp)
        let M = (exp(cam16C2 * mp) - 1.0) / cam16C2
        var hDeg = atan2(bp, ap) * 180.0 / Double.pi
        hDeg = hDeg.truncatingRemainder(dividingBy: 360.0)
        if hDeg < 0.0 { hDeg += 360.0 }

        let C = M / CCTF.spow(ctx.fL, 0.25)
        let jPrime = max(J, 2.220446049250313e-16) // numpy EPSILON
        let t = CCTF.spow(
            C / (sqrt(jPrime / 100.0) * CCTF.spow(1.64 - pow(0.29, ctx.n), 0.73)),
            1.0 / 0.9
        )
        let eT = 0.25 * (cos(2.0 + hDeg * Double.pi / 180.0) + 3.8)
        let A = ctx.aW * CCTF.spow(J / 100.0, 1.0 / (cam16C * ctx.z))

        let p1 = t != 0.0 ? ((50000.0 / 13.0) * cam16Nc * ctx.nCB * eT) / t : 0.0
        let p2 = A / ctx.nBB + 0.305
        let p3 = 21.0 / 20.0

        let hr = hDeg * Double.pi / 180.0
        let sinHr = sin(hr)
        let cosHr = cos(hr)
        let nVal = p2 * (2.0 + p3) * (460.0 / 1403.0)

        var a = 0.0
        var b = 0.0
        if t != 0.0 {
            if abs(sinHr) >= abs(cosHr) {
                let p4 = p1 / sinHr
                let cosOverSin = cosHr / sinHr
                b = nVal / (p4 + (2.0 + p3) * (220.0 / 1403.0) * cosOverSin - (27.0 / 1403.0) + p3 * (6300.0 / 1403.0))
                a = b * cosOverSin
            } else {
                let p5 = p1 / cosHr
                let sinOverCos = sinHr / cosHr
                a = nVal / (p5 + (2.0 + p3) * (220.0 / 1403.0) - ((27.0 / 1403.0) - p3 * (6300.0 / 1403.0)) * sinOverCos)
                b = a * sinOverCos
            }
        }

        let inv1403 = 1.0 / 1403.0
        let rgbA = SIMD3(
            (460.0 * p2 + 451.0 * a + 288.0 * b) * inv1403,
            (460.0 * p2 - 891.0 * a - 261.0 * b) * inv1403,
            (460.0 * p2 - 220.0 * a - 6300.0 * b) * inv1403
        )
        let rgbC = cam16CompressInverse(rgbA, fL: ctx.fL)
        let rgb = rgbC / ctx.dRGB
        let xyz100 = cam16MatInv.multiply(rgb)
        return xyz100 / 100.0
    }

    // MARK: - Output C_max(L, h) Table Builder & Cache

    private static func getOutputCMaxTable(space: String, outputColorSpace: String) -> CMaxTable {
        let key = "\(space)|\(outputColorSpace)"
        tableLock.lock()
        if let cached = outputCMaxCache[key] {
            tableLock.unlock()
            return cached
        }
        tableLock.unlock()

        let cs = ColorSpace.space(outputColorSpace)
        let nL = tableNL
        let nH = tableNH
        let nBisect = tableNBisect

        let lMin: Double
        let lMax: Double
        let chromaUpper: Double
        switch space {
        case "oklch", "oklrab":
            lMin = 0.02
            lMax = 1.0
            chromaUpper = 0.5
        case "jzazbz":
            lMin = 0.002
            lMax = 0.18
            chromaUpper = 0.3
        case "cam16ucs":
            lMin = 1.0
            lMax = 110.0
            chromaUpper = 150.0
        default:
            lMin = 0.02
            lMax = 1.0
            chromaUpper = 0.5
        }

        let lGrid = (0..<nL).map { lMin + Double($0) * (lMax - lMin) / Double(nL - 1) }
        let hStep = (2.0 * Double.pi) / Double(nH)
        let hGrid = (0..<nH).map { -Double.pi + Double($0) * hStep }
        let cosH = hGrid.map { cos($0) }
        let sinH = hGrid.map { sin($0) }

        let camCtx: CAM16Context? = (space == "cam16ucs") ? makeCAM16Context(xyzWUnitY: cs.whitepointXYZ) : nil

        var table = [Double](repeating: 0.0, count: nL * nH)
        table.withUnsafeMutableBufferPointer { tableBuf in
            lGrid.withUnsafeBufferPointer { lBuf in
                cosH.withUnsafeBufferPointer { cBuf in
                    sinH.withUnsafeBufferPointer { sBuf in
                        guard let rawTable = tableBuf.baseAddress,
                              let rawL = lBuf.baseAddress,
                              let rawCos = cBuf.baseAddress,
                              let rawSin = sBuf.baseAddress else { return }
                        nonisolated(unsafe) let tPtr = rawTable
                        nonisolated(unsafe) let lPtr = rawL
                        nonisolated(unsafe) let cosPtr = rawCos
                        nonisolated(unsafe) let sinPtr = rawSin

                        DispatchQueue.concurrentPerform(iterations: nL) { li in
                            let lVal = lPtr[li]
                            let rowBase = li * nH
                            for hi in 0..<nH {
                                var lo = 0.0
                                var hiVal = chromaUpper
                                let ch = cosPtr[hi]
                                let sh = sinPtr[hi]
                                for _ in 0..<nBisect {
                                    let mid = (lo + hiVal) * 0.5
                                    let a = mid * ch
                                    let b = mid * sh
                                    let xyz: SIMD3<Double>
                                    switch space {
                                    case "oklch":
                                        xyz = oklabToXYZ(SIMD3(lVal, a, b))
                                    case "oklrab":
                                        xyz = oklabToXYZ(SIMD3(oklrabLrToOklabL(lVal), a, b))
                                    case "jzazbz":
                                        xyz = jzazbzToXYZ(SIMD3(lVal, a, b)) / jzazbzYW
                                    case "cam16ucs":
                                        xyz = cam16UCSToXYZ(SIMD3(lVal, a, b), ctx: camCtx!)
                                    default:
                                        xyz = oklabToXYZ(SIMD3(lVal, a, b))
                                    }
                                    let rgb = cs.xyzToRGB.multiply(xyz)
                                    let inGamut = (rgb.x >= -1e-6 && rgb.x <= 1.0 + 1e-6) &&
                                                  (rgb.y >= -1e-6 && rgb.y <= 1.0 + 1e-6) &&
                                                  (rgb.z >= -1e-6 && rgb.z <= 1.0 + 1e-6)
                                    if inGamut {
                                        lo = mid
                                    } else {
                                        hiVal = mid
                                    }
                                }
                                tPtr[rowBase + hi] = lo
                            }
                        }
                    }
                }
            }
        }

        let built = CMaxTable(lGrid: lGrid, hGrid: hGrid, table: table, nL: nL, nH: nH)
        tableLock.lock()
        outputCMaxCache[key] = built
        tableLock.unlock()
        return built
    }

    internal struct GPUOutputGamutParams: Sendable {
        let lightnessWhite: Double
        let cMaxLMin: Double
        let cMaxLMax: Double
        let cam16DRGB: SIMD3<Double>
        let cam16FL: Double
        let cam16NBB: Double
        let cam16Z: Double
        let cam16AW: Double
        let cam16N: Double
    }

    internal static func outputCMaxTableFloat(
        space: String,
        outputColorSpace: String
    ) -> (nH: Int, nL: Int, lMin: Double, lMax: Double, values: [Float]) {
        let tbl = getOutputCMaxTable(space: space, outputColorSpace: outputColorSpace)
        return (
            nH: tbl.nH,
            nL: tbl.nL,
            lMin: tbl.lGrid[0],
            lMax: tbl.lGrid[tbl.nL - 1],
            values: tbl.table.map { Float($0) }
        )
    }

    internal static func gpuOutputGamutParams(
        space: String,
        outputColorSpace: String
    ) -> GPUOutputGamutParams {
        let cs = ColorSpace.space(outputColorSpace)
        switch space {
        case "jzazbz":
            let jzWhite = xyzToJzazbz(cs.whitepointXYZ * jzazbzYW).x
            return GPUOutputGamutParams(
                lightnessWhite: jzWhite,
                cMaxLMin: 0.002,
                cMaxLMax: 0.18,
                cam16DRGB: .one,
                cam16FL: 1.0,
                cam16NBB: 1.0,
                cam16Z: 1.0,
                cam16AW: 1.0,
                cam16N: 0.2
            )
        case "cam16ucs":
            let ctx = makeCAM16Context(xyzWUnitY: cs.whitepointXYZ)
            let jpWhite = xyzToCAM16UCS(cs.whitepointXYZ, ctx: ctx).x
            return GPUOutputGamutParams(
                lightnessWhite: jpWhite,
                cMaxLMin: 1.0,
                cMaxLMax: 110.0,
                cam16DRGB: ctx.dRGB,
                cam16FL: ctx.fL,
                cam16NBB: ctx.nBB,
                cam16Z: ctx.z,
                cam16AW: ctx.aW,
                cam16N: ctx.n
            )
        default:
            return GPUOutputGamutParams(
                lightnessWhite: 1.0,
                cMaxLMin: 0.02,
                cMaxLMax: 1.0,
                cam16DRGB: .one,
                cam16FL: 1.0,
                cam16NBB: 1.0,
                cam16Z: 1.0,
                cam16AW: 1.0,
                cam16N: 0.2
            )
        }
    }

    // MARK: - Output RGB Compression

    private static func compressLightness(
        _ L: Double,
        params: SIMD3<Double>,
        lWhite: Double
    ) -> Double {
        let lNorm = L / lWhite
        let compressed = reinhardKnee(lNorm, threshold: params.x, limit: params.y, power: params.z)
        return compressed * lWhite
    }

    public static func compressRGBAcesRGC(
        _ rgb: [Double],
        threshold: Double,
        limit: Double,
        power: Double
    ) -> [Double] {
        var out = rgb
        let pixelCount = rgb.count / 3
        for p in 0..<pixelCount {
            let idx = p * 3
            let r = rgb[idx]
            let g = rgb[idx + 1]
            let b = rgb[idx + 2]
            let ach = max(r, max(g, b))
            guard ach > 1e-12 else { continue }
            let dr = reinhardKnee((ach - r) / ach, threshold: threshold, limit: limit, power: power)
            let dg = reinhardKnee((ach - g) / ach, threshold: threshold, limit: limit, power: power)
            let db = reinhardKnee((ach - b) / ach, threshold: threshold, limit: limit, power: power)
            out[idx] = ach * (1.0 - dr)
            out[idx + 1] = ach * (1.0 - dg)
            out[idx + 2] = ach * (1.0 - db)
        }
        return out
    }

    public static func compressRGB(
        _ rgb: [Double],
        spec: OutputGamutCompressSpec,
        outputColorSpace: String
    ) -> [Double] {
        guard spec.algorithm != "off" else { return rgb }
        let threshold = spec.knee.x
        let limit = spec.knee.y
        let power = spec.knee.z

        if spec.algorithm == "aces_rgc" {
            return compressRGBAcesRGC(rgb, threshold: threshold, limit: limit, power: power)
        }

        let cs = ColorSpace.space(outputColorSpace)
        let cMaxTable = getOutputCMaxTable(space: spec.algorithm, outputColorSpace: outputColorSpace)
        let pixelCount = rgb.count / 3
        var out = [Double](repeating: 0.0, count: rgb.count)

        switch spec.algorithm {
        case "oklch", "oklrab":
            let isRebased = (spec.algorithm == "oklrab")
            for p in 0..<pixelCount {
                let idx = p * 3
                let xyz = cs.rgbToXYZ.multiply(SIMD3(rgb[idx], rgb[idx + 1], rgb[idx + 2]))
                let lab = xyzToOklab(xyz)
                var L = lab.x
                if let lp = spec.lightnessCompression {
                    L = compressLightness(L, params: lp, lWhite: 1.0)
                }
                let lookupL = isRebased ? oklabLToOklrabLr(L) : L
                let C = hypot(lab.y, lab.z)
                let h = atan2(lab.z, lab.y)
                let cMax = max(cMaxTable.lookup(L: lookupL, h: h), 1e-9)
                let dComp = reinhardKnee(C / cMax, threshold: threshold, limit: limit, power: power)
                let cNew = dComp * cMax
                let xyzNew = oklabToXYZ(SIMD3(L, cNew * cos(h), cNew * sin(h)))
                let rgbNew = cs.xyzToRGB.multiply(xyzNew)
                out[idx] = rgbNew.x
                out[idx + 1] = rgbNew.y
                out[idx + 2] = rgbNew.z
            }

        case "jzazbz":
            let jzWhite = xyzToJzazbz(cs.whitepointXYZ * jzazbzYW).x
            for p in 0..<pixelCount {
                let idx = p * 3
                let xyz = cs.rgbToXYZ.multiply(SIMD3(rgb[idx], rgb[idx + 1], rgb[idx + 2]))
                let jab = xyzToJzazbz(xyz * jzazbzYW)
                var jz = jab.x
                if let lp = spec.lightnessCompression {
                    jz = compressLightness(jz, params: lp, lWhite: jzWhite)
                }
                let cz = hypot(jab.y, jab.z)
                let hz = atan2(jab.z, jab.y)
                let czMax = max(cMaxTable.lookup(L: jz, h: hz), 1e-9)
                let dComp = reinhardKnee(cz / czMax, threshold: threshold, limit: limit, power: power)
                let czNew = dComp * czMax
                let xyzNew = jzazbzToXYZ(SIMD3(jz, czNew * cos(hz), czNew * sin(hz))) / jzazbzYW
                let rgbNew = cs.xyzToRGB.multiply(xyzNew)
                out[idx] = rgbNew.x
                out[idx + 1] = rgbNew.y
                out[idx + 2] = rgbNew.z
            }

        case "cam16ucs":
            let camCtx = makeCAM16Context(xyzWUnitY: cs.whitepointXYZ)
            let jpWhite = xyzToCAM16UCS(cs.whitepointXYZ, ctx: camCtx).x
            for p in 0..<pixelCount {
                let idx = p * 3
                let xyz = cs.rgbToXYZ.multiply(SIMD3(rgb[idx], rgb[idx + 1], rgb[idx + 2]))
                let jab = xyzToCAM16UCS(xyz, ctx: camCtx)
                var jp = jab.x
                if let lp = spec.lightnessCompression {
                    jp = compressLightness(jp, params: lp, lWhite: jpWhite)
                }
                let cp = hypot(jab.y, jab.z)
                let hp = atan2(jab.z, jab.y)
                let cpMax = max(cMaxTable.lookup(L: jp, h: hp), 1e-9)
                let dComp = reinhardKnee(cp / cpMax, threshold: threshold, limit: limit, power: power)
                let cpNew = dComp * cpMax
                let xyzNew = cam16UCSToXYZ(SIMD3(jp, cpNew * cos(hp), cpNew * sin(hp)), ctx: camCtx)
                let rgbNew = cs.xyzToRGB.multiply(xyzNew)
                out[idx] = rgbNew.x
                out[idx + 1] = rgbNew.y
                out[idx + 2] = rgbNew.z
            }

        default:
            return rgb
        }

        return out
    }
}
