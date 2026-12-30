import Foundation
import simd

/// 3x3 row-major double-precision matrix helper.
public struct Mat3x3: Sendable, Equatable {
    public var r0: SIMD3<Double>
    public var r1: SIMD3<Double>
    public var r2: SIMD3<Double>

    public static let identity = Mat3x3(
        SIMD3(1, 0, 0),
        SIMD3(0, 1, 0),
        SIMD3(0, 0, 1)
    )

    @inlinable
    public init(_ r0: SIMD3<Double>, _ r1: SIMD3<Double>, _ r2: SIMD3<Double>) {
        self.r0 = r0
        self.r1 = r1
        self.r2 = r2
    }

    public init(rows: [[Double]]) {
        precondition(rows.count == 3 && rows[0].count == 3 && rows[1].count == 3 && rows[2].count == 3)
        self.r0 = SIMD3(rows[0][0], rows[0][1], rows[0][2])
        self.r1 = SIMD3(rows[1][0], rows[1][1], rows[1][2])
        self.r2 = SIMD3(rows[2][0], rows[2][1], rows[2][2])
    }

    @inlinable
    public func multiply(_ v: SIMD3<Double>) -> SIMD3<Double> {
        SIMD3(simd_dot(r0, v), simd_dot(r1, v), simd_dot(r2, v))
    }

    @inlinable
    public func multiply(_ other: Mat3x3) -> Mat3x3 {
        let c0 = SIMD3(other.r0.x, other.r1.x, other.r2.x)
        let c1 = SIMD3(other.r0.y, other.r1.y, other.r2.y)
        let c2 = SIMD3(other.r0.z, other.r1.z, other.r2.z)
        return Mat3x3(
            SIMD3(simd_dot(r0, c0), simd_dot(r0, c1), simd_dot(r0, c2)),
            SIMD3(simd_dot(r1, c0), simd_dot(r1, c1), simd_dot(r1, c2)),
            SIMD3(simd_dot(r2, c0), simd_dot(r2, c1), simd_dot(r2, c2))
        )
    }

    public func inverted() -> Mat3x3 {
        let m = simd_double3x3(rows: [r0, r1, r2])
        let inv = m.inverse
        // simd_double3x3 stores columns in columns[0..2]
        return Mat3x3(
            SIMD3(inv.columns.0.x, inv.columns.1.x, inv.columns.2.x),
            SIMD3(inv.columns.0.y, inv.columns.1.y, inv.columns.2.y),
            SIMD3(inv.columns.0.z, inv.columns.1.z, inv.columns.2.z)
        )
    }
}

/// Chromatic adaptation transform matrices matching `colour-science`.
public enum ChromaticAdaptationTransform: String, Sendable, Equatable {
    case cat02 = "CAT02"
    case cat16 = "CAT16"
    case bradford = "Bradford"

    public var matrix: Mat3x3 {
        switch self {
        case .cat02:
            return Mat3x3(
                SIMD3( 0.7328,  0.4296, -0.1624),
                SIMD3(-0.7036,  1.6975,  0.0061),
                SIMD3( 0.0030,  0.0136,  0.9834)
            )
        case .cat16:
            return Mat3x3(
                SIMD3( 0.401288,  0.650173, -0.051461),
                SIMD3(-0.250268,  1.204414,  0.045854),
                SIMD3(-0.002079,  0.048952,  0.953127)
            )
        case .bradford:
            return Mat3x3(
                SIMD3( 0.8951,  0.2664, -0.1614),
                SIMD3(-0.7502,  1.7135,  0.0367),
                SIMD3( 0.0389, -0.0685,  1.0296)
            )
        }
    }

    public var inverseMatrix: Mat3x3 {
        matrix.inverted()
    }
}

/// Named RGB color space operations backed by `SpectralTables.shared`.
public enum ColorSpace {

    public struct ResolvedSpace: Sendable {
        public let name: String
        public let rgbToXYZ: Mat3x3
        public let xyzToRGB: Mat3x3
        public let whitepointXY: SIMD2<Double>
        public let whitepointXYZ: SIMD3<Double>
    }

    private static let cache: [String: ResolvedSpace] = {
        var out: [String: ResolvedSpace] = [:]
        for (name, spec) in SpectralTables.shared.colorSpaces {
            let wp = SIMD2(spec.whitepointXY[0], spec.whitepointXY[1])
            out[name] = ResolvedSpace(
                name: name,
                rgbToXYZ: Mat3x3(rows: spec.matrixRGBToXYZ),
                xyzToRGB: Mat3x3(rows: spec.matrixXYZToRGB),
                whitepointXY: wp,
                whitepointXYZ: xyToXYZ(wp)
            )
        }
        return out
    }()

    public static func space(_ name: String) -> ResolvedSpace {
        if let resolved = cache[name] {
            return resolved
        }
        // Fallback to sRGB if unknown, though all 6 standard spaces are bundled.
        return cache["sRGB"]!
    }

    public static var availableColorSpaceNames: [String] {
        Array(cache.keys).sorted()
    }

    // MARK: - xy <-> XYZ

    @inlinable
    public static func xyToXYZ(_ xy: SIMD2<Double>) -> SIMD3<Double> {
        let y = max(xy.y, 1e-12)
        return SIMD3(xy.x / y, 1.0, (1.0 - xy.x - xy.y) / y)
    }

    @inlinable
    public static func xyzToXY(_ xyz: SIMD3<Double>) -> SIMD2<Double> {
        let sum = xyz.x + xyz.y + xyz.z
        if abs(sum) < 1e-15 {
            return SIMD2(0.0, 0.0)
        }
        return SIMD2(xyz.x / sum, xyz.y / sum)
    }

    // MARK: - Von Kries Chromatic Adaptation

    public static func adaptationMatrix(
        fromXY: SIMD2<Double>,
        toXY: SIMD2<Double>,
        transform: ChromaticAdaptationTransform = .cat02
    ) -> Mat3x3 {
        if simd_distance(fromXY, toXY) < 1e-15 {
            return .identity
        }
        return adaptationMatrix(
            fromXYZ: xyToXYZ(fromXY),
            toXYZ: xyToXYZ(toXY),
            transform: transform
        )
    }

    public static func adaptationMatrix(
        fromXYZ xyzW: SIMD3<Double>,
        toXYZ xyzWR: SIMD3<Double>,
        transform: ChromaticAdaptationTransform = .cat02
    ) -> Mat3x3 {
        let m = transform.matrix
        let mInv = transform.inverseMatrix
        let rgbW = m.multiply(xyzW)
        let rgbWR = m.multiply(xyzWR)
        let d0 = rgbW.x != 0.0 ? rgbWR.x / rgbW.x : 0.0
        let d1 = rgbW.y != 0.0 ? rgbWR.y / rgbW.y : 0.0
        let d2 = rgbW.z != 0.0 ? rgbWR.z / rgbW.z : 0.0
        // diag(D) * M
        let dM = Mat3x3(m.r0 * d0, m.r1 * d1, m.r2 * d2)
        return mInv.multiply(dM)
    }

    // MARK: - Single-pixel transforms

    public static func rgbToXYZMatrix(
        colorSpace name: String,
        illuminantXY: SIMD2<Double>? = nil,
        transform: ChromaticAdaptationTransform = .cat02
    ) -> Mat3x3 {
        let cs = space(name)
        guard let illu = illuminantXY else { return cs.rgbToXYZ }
        let mCat = adaptationMatrix(fromXY: cs.whitepointXY, toXY: illu, transform: transform)
        return mCat.multiply(cs.rgbToXYZ)
    }

    public static func xyzToRGBMatrix(
        colorSpace name: String,
        illuminantXY: SIMD2<Double>? = nil,
        transform: ChromaticAdaptationTransform = .cat02
    ) -> Mat3x3 {
        let cs = space(name)
        guard let illu = illuminantXY else { return cs.xyzToRGB }
        let mCat = adaptationMatrix(fromXY: illu, toXY: cs.whitepointXY, transform: transform)
        return cs.xyzToRGB.multiply(mCat)
    }

    public static func rgbToRGBMatrix(
        from inputName: String,
        to outputName: String,
        transform: ChromaticAdaptationTransform = .cat02
    ) -> Mat3x3 {
        let inCS = space(inputName)
        let outCS = space(outputName)
        if inputName == outputName {
            return .identity
        }
        let mCat = adaptationMatrix(
            fromXYZ: inCS.whitepointXYZ,
            toXYZ: outCS.whitepointXYZ,
            transform: transform
        )
        return outCS.xyzToRGB.multiply(mCat.multiply(inCS.rgbToXYZ))
    }

    // MARK: - Buffer transforms

    public static func rgbToXYZ(
        _ rgb: [Double],
        colorSpace name: String,
        illuminantXY: SIMD2<Double>? = nil,
        transform: ChromaticAdaptationTransform = .cat02,
        applyCCTFDecoding: Bool = false
    ) -> [Double] {
        let matrix = rgbToXYZMatrix(colorSpace: name, illuminantXY: illuminantXY, transform: transform)
        var out = [Double](repeating: 0.0, count: rgb.count)
        let pixelCount = rgb.count / 3
        for p in 0..<pixelCount {
            let idx = p * 3
            var r = rgb[idx]
            var g = rgb[idx + 1]
            var b = rgb[idx + 2]
            if applyCCTFDecoding {
                (r, g, b) = CCTF.decodeRGB(r, g, b, colorSpace: name)
            }
            let xyz = matrix.multiply(SIMD3(r, g, b))
            out[idx] = xyz.x
            out[idx + 1] = xyz.y
            out[idx + 2] = xyz.z
        }
        return out
    }

    public static func xyzToRGB(
        _ xyz: [Double],
        colorSpace name: String,
        illuminantXY: SIMD2<Double>? = nil,
        transform: ChromaticAdaptationTransform = .cat02,
        applyCCTFEncoding: Bool = false
    ) -> [Double] {
        let matrix = xyzToRGBMatrix(colorSpace: name, illuminantXY: illuminantXY, transform: transform)
        var out = [Double](repeating: 0.0, count: xyz.count)
        let pixelCount = xyz.count / 3
        for p in 0..<pixelCount {
            let idx = p * 3
            let rgb = matrix.multiply(SIMD3(xyz[idx], xyz[idx + 1], xyz[idx + 2]))
            if applyCCTFEncoding {
                let (r, g, b) = CCTF.encodeRGB(rgb.x, rgb.y, rgb.z, colorSpace: name)
                out[idx] = r
                out[idx + 1] = g
                out[idx + 2] = b
            } else {
                out[idx] = rgb.x
                out[idx + 1] = rgb.y
                out[idx + 2] = rgb.z
            }
        }
        return out
    }

    public static func rgbToRGB(
        _ rgb: [Double],
        from inputName: String,
        to outputName: String,
        transform: ChromaticAdaptationTransform = .cat02,
        applyCCTFDecoding: Bool = false,
        applyCCTFEncoding: Bool = false
    ) -> [Double] {
        let matrix = rgbToRGBMatrix(from: inputName, to: outputName, transform: transform)
        var out = [Double](repeating: 0.0, count: rgb.count)
        let pixelCount = rgb.count / 3
        for p in 0..<pixelCount {
            let idx = p * 3
            var r = rgb[idx]
            var g = rgb[idx + 1]
            var b = rgb[idx + 2]
            if applyCCTFDecoding {
                (r, g, b) = CCTF.decodeRGB(r, g, b, colorSpace: inputName)
            }
            let mapped = matrix.multiply(SIMD3(r, g, b))
            if applyCCTFEncoding {
                let (er, eg, eb) = CCTF.encodeRGB(mapped.x, mapped.y, mapped.z, colorSpace: outputName)
                out[idx] = er
                out[idx + 1] = eg
                out[idx + 2] = eb
            } else {
                out[idx] = mapped.x
                out[idx + 1] = mapped.y
                out[idx + 2] = mapped.z
            }
        }
        return out
    }
}
