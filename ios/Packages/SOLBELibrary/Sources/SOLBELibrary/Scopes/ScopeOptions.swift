import Foundation

public enum ScopeKind: String, Codable, CaseIterable, Sendable {
    case histogram, waveform, parade, vectorscope, chromaticity
}

public enum ScopeComponent: String, Codable, CaseIterable, Sendable {
    case y, cb, cr, red, green, blue
}

/// Everything one scope remembers. Each kind reads the options that concern it.
public struct ScopeOptions: Codable, Hashable, Sendable {
    public enum HistogramMode: String, Codable, CaseIterable, Sendable { case rgb, yrgb }
    public enum WaveformMode: String, Codable, CaseIterable, Sendable { case y, rgb, cbcr }
    public enum ParadeMode: String, Codable, CaseIterable, Sendable { case rgb, yrgb, ycbcr }
    public enum LevelScale: String, Codable, CaseIterable, Sendable { case bits10, bits12, percent, millivolts }
    public enum TonalRange: String, Codable, CaseIterable, Sendable { case all, low, mid, high }
    public enum Diagram: String, Codable, CaseIterable, Sendable { case xy1931, uv1976 }

    public var kind: ScopeKind
    public var histogramMode = HistogramMode.rgb
    public var waveformMode = WaveformMode.rgb
    public var paradeMode = ParadeMode.rgb
    public var showsRed = true
    public var showsGreen = true
    public var showsBlue = true
    public var colorizes = true
    public var showsExtents = false
    public var usesLowPass = false
    public var scale = LevelScale.bits10
    public var showsReferences = false
    public var lowReference = 0.0
    public var highReference = 1.0
    public var zooms2x = false
    public var showsSkinTone = true
    public var tonalRange = TonalRange.all
    public var diagram = Diagram.xy1931
    public var gamut = ScopeGamut.displayP3
    public var secondGamut: ScopeGamut? = .rec709

    public init(kind: ScopeKind) { self.kind = kind }

    /// The signals shown, in drawing order.
    public var components: [ScopeComponent] {
        let rgb: [ScopeComponent] = [.red, .green, .blue]
        switch kind {
        case .histogram: return histogramMode == .rgb ? rgb : [.y] + rgb
        case .waveform:
            switch waveformMode {
            case .y: return [.y]
            case .cbcr: return [.cb, .cr]
            case .rgb:
                return zip(rgb, [showsRed, showsGreen, showsBlue]).filter(\.1).map(\.0)
            }
        case .parade:
            switch paradeMode {
            case .rgb: return rgb
            case .yrgb: return [.y] + rgb
            case .ycbcr: return [.y, .cb, .cr]
            }
        case .vectorscope, .chromaticity: return []
        }
    }
}

/// Gamuts as the triangles of their primaries in CIE 1931 xy.
public enum ScopeGamut: String, Codable, CaseIterable, Sendable {
    case rec709, displayP3, adobeRGB, rec2020, proPhoto

    public var primaries: [SIMD2<Double>] {
        switch self {
        case .rec709: return [SIMD2(0.640, 0.330), SIMD2(0.300, 0.600), SIMD2(0.150, 0.060)]
        case .displayP3: return [SIMD2(0.680, 0.320), SIMD2(0.265, 0.690), SIMD2(0.150, 0.060)]
        case .adobeRGB: return [SIMD2(0.640, 0.330), SIMD2(0.210, 0.710), SIMD2(0.150, 0.060)]
        case .rec2020: return [SIMD2(0.708, 0.292), SIMD2(0.170, 0.797), SIMD2(0.131, 0.046)]
        case .proPhoto: return [SIMD2(0.7347, 0.2653), SIMD2(0.1596, 0.8404), SIMD2(0.0366, 0.0001)]
        }
    }
}
