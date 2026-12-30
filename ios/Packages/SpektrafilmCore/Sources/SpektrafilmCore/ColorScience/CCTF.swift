import Foundation

/// Colour Component Transfer Functions (CCTF) matching `colour-science` 1:1.
public enum CCTF {

    /// Safe signed power `sign(a) * |a|^p`, matching `colour.algebra.spow`.
    @inlinable
    public static func spow(_ a: Double, _ p: Double) -> Double {
        if a == 0.0 {
            return 0.0
        }
        let s = a > 0.0 ? 1.0 : -1.0
        return s * Foundation.pow(abs(a), p)
    }

    // MARK: - sRGB / Display P3

    @usableFromInline static let srgbThresholdLinear = 0.0031308
    @usableFromInline static let srgbThresholdEncoded = 0.0031308 * 12.92 // 0.040449936

    @inlinable
    public static func encodeSRGB(_ linear: Double) -> Double {
        if linear <= srgbThresholdLinear {
            return linear * 12.92
        }
        return 1.055 * spow(linear, 1.0 / 2.4) - 0.055
    }

    @inlinable
    public static func decodeSRGB(_ encoded: Double) -> Double {
        if encoded <= srgbThresholdEncoded {
            return encoded / 12.92
        }
        return spow((encoded + 0.055) / 1.055, 2.4)
    }

    // MARK: - ProPhoto RGB (ROMM RGB)

    // E_t = 16^(1.8 / (1 - 1.8)) = 16^-2.25 = 1 / 512 = 0.001953125
    @usableFromInline static let proPhotoEt = Foundation.pow(16.0, 1.8 / (1.0 - 1.8))
    @usableFromInline static let proPhotoEncodedThreshold = 16.0 * proPhotoEt // 0.03125

    @inlinable
    public static func encodeProPhotoRGB(_ linear: Double) -> Double {
        if linear < proPhotoEt {
            return linear * 16.0
        }
        return spow(linear, 1.0 / 1.8)
    }

    @inlinable
    public static func decodeProPhotoRGB(_ encoded: Double) -> Double {
        if encoded < proPhotoEncodedThreshold {
            return encoded / 16.0
        }
        return spow(encoded, 1.8)
    }

    // MARK: - ITU-R BT.2020 (10-bit default in colour-science)

    @usableFromInline static let bt2020Alpha = 1.099
    @usableFromInline static let bt2020Beta = 0.018
    @usableFromInline static let bt2020EncodedThreshold = 1.099 * Foundation.pow(0.018, 0.45) - (1.099 - 1.0)

    @inlinable
    public static func encodeBT2020(_ linear: Double) -> Double {
        if linear < bt2020Beta {
            return linear * 4.5
        }
        return bt2020Alpha * spow(linear, 0.45) - (bt2020Alpha - 1.0)
    }

    @inlinable
    public static func decodeBT2020(_ encoded: Double) -> Double {
        if encoded < bt2020EncodedThreshold {
            return encoded / 4.5
        }
        return spow((encoded + (bt2020Alpha - 1.0)) / bt2020Alpha, 1.0 / 0.45)
    }

    // MARK: - Dispatch by named colour space

    @inlinable
    public static func encode(_ value: Double, colorSpace: String) -> Double {
        switch colorSpace {
        case "sRGB", "Display P3":
            return encodeSRGB(value)
        case "ProPhoto RGB":
            return encodeProPhotoRGB(value)
        case "ITU-R BT.2020":
            return encodeBT2020(value)
        case "ACES2065-1", "ACEScg":
            return value
        default:
            return encodeSRGB(value)
        }
    }

    @inlinable
    public static func decode(_ value: Double, colorSpace: String) -> Double {
        switch colorSpace {
        case "sRGB", "Display P3":
            return decodeSRGB(value)
        case "ProPhoto RGB":
            return decodeProPhotoRGB(value)
        case "ITU-R BT.2020":
            return decodeBT2020(value)
        case "ACES2065-1", "ACEScg":
            return value
        default:
            return decodeSRGB(value)
        }
    }

    /// Encode an RGB triple in-place or returning a tuple.
    @inlinable
    public static func encodeRGB(_ r: Double, _ g: Double, _ b: Double, colorSpace: String) -> (Double, Double, Double) {
        switch colorSpace {
        case "ACES2065-1", "ACEScg":
            return (r, g, b)
        case "sRGB", "Display P3":
            return (encodeSRGB(r), encodeSRGB(g), encodeSRGB(b))
        case "ProPhoto RGB":
            return (encodeProPhotoRGB(r), encodeProPhotoRGB(g), encodeProPhotoRGB(b))
        case "ITU-R BT.2020":
            return (encodeBT2020(r), encodeBT2020(g), encodeBT2020(b))
        default:
            return (encodeSRGB(r), encodeSRGB(g), encodeSRGB(b))
        }
    }

    /// Decode an RGB triple.
    @inlinable
    public static func decodeRGB(_ r: Double, _ g: Double, _ b: Double, colorSpace: String) -> (Double, Double, Double) {
        switch colorSpace {
        case "ACES2065-1", "ACEScg":
            return (r, g, b)
        case "sRGB", "Display P3":
            return (decodeSRGB(r), decodeSRGB(g), decodeSRGB(b))
        case "ProPhoto RGB":
            return (decodeProPhotoRGB(r), decodeProPhotoRGB(g), decodeProPhotoRGB(b))
        case "ITU-R BT.2020":
            return (decodeBT2020(r), decodeBT2020(g), decodeBT2020(b))
        default:
            return (decodeSRGB(r), decodeSRGB(g), decodeSRGB(b))
        }
    }

    /// Apply CCTF encoding across a flat RGB buffer (length 3*N) in-place.
    public static func encodeBuffer(_ buffer: inout [Double], colorSpace: String) {
        if colorSpace == "ACES2065-1" || colorSpace == "ACEScg" { return }
        for i in buffer.indices {
            buffer[i] = encode(buffer[i], colorSpace: colorSpace)
        }
    }

    /// Apply CCTF decoding across a flat RGB buffer (length 3*N) in-place.
    public static func decodeBuffer(_ buffer: inout [Double], colorSpace: String) {
        if colorSpace == "ACES2065-1" || colorSpace == "ACEScg" { return }
        for i in buffer.indices {
            buffer[i] = decode(buffer[i], colorSpace: colorSpace)
        }
    }
}
