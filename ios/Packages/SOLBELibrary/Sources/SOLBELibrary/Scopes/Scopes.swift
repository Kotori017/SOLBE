import Foundation

/// One measured scope: a picture of the trace plus what is drawn as lines over it.
public struct ScopeTrace: Sendable {
    /// Lowest and highest level in each column of a panel; nil where there is none.
    public typealias Extents = [ClosedRange<Float>]

    public var width = 0
    public var height = 0
    /// Opaque RGBA, top row first. Empty for the histogram.
    public var pixels: [UInt8] = []
    /// One entry per component.
    public var extents: [Extents] = []
    /// Vectorscope: outermost chroma for each direction, as (Cb, Cr).
    public var outline: [SIMD2<Float>] = []
    /// Histogram: 256 bins per component, 0...1.
    public var bins: [[Float]] = []
}

public enum Scopes {
    /// Distance from the centre to the edge of the vectorscope; holds fully saturated cyan and red.
    public static let vectorRadius: Float = 0.62
    /// Angle of the skin tone line, counter-clockwise from +Cb.
    public static let skinToneDegrees = 123.0
    static let levels = 256
    static let waveformColumns = 768
    static let planeSize = 384

    public static func trace(_ frame: ScopeFrame, _ options: ScopeOptions) -> ScopeTrace {
        switch options.kind {
        case .histogram: return histogram(frame, options)
        case .waveform, .parade: return waveform(frame, options)
        case .vectorscope: return vectorscope(frame, options)
        case .chromaticity: return chromaticity(frame, options)
        }
    }

    // MARK: - Signals

    /// Position of a component on a 0...1 level scale. Colour differences are centred on 0.5.
    public static func level(_ component: ScopeComponent, of rgb: SIMD3<Float>, in space: ScopeFrame.Space) -> Float {
        let w = weights(component, space.lumaWeights)
        return w.x * rgb.x + w.y * rgb.y + w.z * rgb.z + w.w
    }

    /// (Cb, Cr), each -0.5...0.5.
    public static func chroma(of rgb: SIMD3<Float>, in space: ScopeFrame.Space) -> SIMD2<Float> {
        SIMD2(level(.cb, of: rgb, in: space) - 0.5, level(.cr, of: rgb, in: space) - 0.5)
    }

    /// Weights for red, green and blue and a constant.
    private static func weights(_ component: ScopeComponent, _ k: SIMD3<Float>) -> SIMD4<Float> {
        switch component {
        case .red: return SIMD4(1, 0, 0, 0)
        case .green: return SIMD4(0, 1, 0, 0)
        case .blue: return SIMD4(0, 0, 1, 0)
        case .y: return SIMD4(k.x, k.y, k.z, 0)
        case .cb:
            let s = 1 / (2 * (1 - k.z))
            return SIMD4(-k.x * s, -k.y * s, 0.5, 0.5)
        case .cr:
            let s = 1 / (2 * (1 - k.x))
            return SIMD4(0.5, -k.y * s, -k.z * s, 0.5)
        }
    }

    // MARK: - Histogram

    private static func histogram(_ frame: ScopeFrame, _ options: ScopeOptions) -> ScopeTrace {
        var trace = ScopeTrace()
        let all = options.components.map { component -> [Float] in
            let w = weights(component, frame.space.lumaWeights) / 255
            var bins = [Float](repeating: 0, count: 256)
            frame.pixels.withUnsafeBufferPointer { p in
                for i in stride(from: 0, to: p.count, by: 4) {
                    let level = w.x * Float(p[i]) + w.y * Float(p[i + 1]) + w.z * Float(p[i + 2])
                    bins[min(Int(level * 255 + 0.5), 255)] += 1
                }
            }
            return bins
        }
        let peak = max(1, all.flatMap { $0 }.max() ?? 1)
        trace.bins = all.map { $0.map { $0 / peak } }
        return trace
    }

    // MARK: - Waveform and parade

    private static func waveform(_ frame: ScopeFrame, _ options: ScopeOptions) -> ScopeTrace {
        let components = options.components
        let isParade = options.kind == .parade
        let panels = isParade ? max(components.count, 1) : 1
        let columns = waveformColumns / panels
        let usedColumns = min(columns, frame.width)
        let width = usedColumns * panels
        var light = [SIMD3<Float>](repeating: .zero, count: width * levels)
        var trace = ScopeTrace(width: width, height: levels)
        // A level holding 4 % of a column's pixels is drawn at full brightness. Columns can differ by one
        // pixel in width, so each has its own gain; a shared one would draw stripes.
        var columnWidths = [Int](repeating: 0, count: usedColumns)
        for x in 0..<frame.width { columnWidths[x * usedColumns / frame.width] += 1 }
        let gains = columnWidths.map { 1 / max(1, Float($0 * frame.height) * 0.04) }
        // Without separate channel colours the luma trace takes the photo's own colours.
        let usesPhotoColor = options.colorizes

        var row = [Float](repeating: 0, count: frame.width)
        for (index, component) in components.enumerated() {
            let w = weights(component, frame.space.lumaWeights), k = SIMD4<Float>(w.x / 255, w.y / 255, w.z / 255, w.w)
            let takesPhotoColor = usesPhotoColor && component == .y
            var counts = [Float](repeating: 0, count: usedColumns * levels)
            var colors = [SIMD3<Float>](repeating: .zero, count: takesPhotoColor ? counts.count : 0)
            var low = [Float](repeating: .infinity, count: usedColumns)
            var high = [Float](repeating: -.infinity, count: usedColumns)
            frame.pixels.withUnsafeBufferPointer { p in
                for y in 0..<frame.height {
                    let start = y * frame.width * 4
                    for x in 0..<frame.width {
                        let i = start + x * 4
                        row[x] = k.x * Float(p[i]) + k.y * Float(p[i + 1]) + k.z * Float(p[i + 2]) + k.w
                    }
                    for x in 0..<frame.width {
                        let column = x * usedColumns / frame.width
                        // Extents always follow the unfiltered signal, so the filter cannot hide clipping.
                        low[column] = min(low[column], row[x])
                        high[column] = max(high[column], row[x])
                        var value = row[x]
                        if options.usesLowPass {
                            let a = max(x - 3, 0), b = min(x + 3, frame.width - 1)
                            var sum: Float = 0
                            for n in a...b { sum += row[n] }
                            value = sum / Float(b - a + 1)
                        }
                        let bin = min(max(Int(value * 255 + 0.5), 0), 255) * usedColumns + column
                        counts[bin] += 1
                        if takesPhotoColor {
                            let i = start + x * 4
                            colors[bin] += SIMD3(Float(p[i]), Float(p[i + 1]), Float(p[i + 2]))
                        }
                    }
                }
            }
            let tint = options.colorizes ? color(component) : SIMD3<Float>(repeating: 0.82 / (isParade ? 1 : 1.4))
            let offset = isParade ? index * usedColumns : 0
            for level in 0..<levels {
                for column in 0..<usedColumns {
                    let bin = level * usedColumns + column
                    guard counts[bin] > 0 else { continue }
                    let strength = min(1, 0.12 + (counts[bin] * gains[column]).squareRoot())
                    let base = takesPhotoColor ? normalized(colors[bin]) : tint
                    light[(levels - 1 - level) * width + offset + column] += base * strength
                }
            }
            if options.showsExtents {
                trace.extents.append((0..<usedColumns).map { low[$0]...max(low[$0], high[$0]) })
            }
        }
        trace.pixels = rgba(light)
        return trace
    }

    private static func color(_ component: ScopeComponent) -> SIMD3<Float> {
        switch component {
        case .y: return SIMD3(0.86, 0.86, 0.86)
        case .red: return SIMD3(1.00, 0.24, 0.20)
        case .green: return SIMD3(0.18, 0.95, 0.32)
        case .blue: return SIMD3(0.22, 0.48, 1.00)
        case .cb: return SIMD3(0.35, 0.60, 1.00)
        case .cr: return SIMD3(1.00, 0.42, 0.38)
        }
    }

    /// The same hue at full brightness, so dark parts of the photo stay visible in the trace.
    private static func normalized(_ color: SIMD3<Float>) -> SIMD3<Float> {
        let peak = color.max()
        return peak > 0 ? 0.15 + 0.85 * color / peak : SIMD3(repeating: 0.8)
    }

    // MARK: - Vectorscope

    private static func vectorscope(_ frame: ScopeFrame, _ options: ScopeOptions) -> ScopeTrace {
        let size = planeSize
        let radius = vectorRadius / (options.zooms2x ? 2 : 1)
        let space = frame.space
        let toCb = weights(.cb, space.lumaWeights) / 255, toCr = weights(.cr, space.lumaWeights) / 255
        let toY = space.lumaWeights / 255
        let range: ClosedRange<Float>
        switch options.tonalRange {
        case .all: range = -1...2
        case .low: range = -1...(1 / 3)
        case .mid: range = (1 / 3)...(2 / 3)
        case .high: range = (2 / 3)...2
        }
        var counts = [Float](repeating: 0, count: size * size)
        let sectors = 240
        var reach = [Float](repeating: 0, count: sectors)
        var furthest = [SIMD2<Float>](repeating: .zero, count: sectors)
        let scale = Float(size) / (2 * radius)
        frame.pixels.withUnsafeBufferPointer { p in
            for i in stride(from: 0, to: p.count, by: 4) {
                let rgb = SIMD3(Float(p[i]), Float(p[i + 1]), Float(p[i + 2]))
                let y = (toY * rgb).sum()
                guard range.contains(y) else { continue }
                let cb = toCb.x * rgb.x + toCb.y * rgb.y + toCb.z * rgb.z
                let cr = toCr.x * rgb.x + toCr.y * rgb.y + toCr.z * rgb.z
                splat(&counts, size, x: (cb + radius) * scale - 0.5, y: (radius - cr) * scale - 0.5)
                if options.showsExtents {
                    let distance = cb * cb + cr * cr
                    let turn = (atan2(cr, cb) / (2 * .pi) + 1).truncatingRemainder(dividingBy: 1)
                    let sector = min(Int(turn * Float(sectors)), sectors - 1)
                    if distance > reach[sector] { reach[sector] = distance; furthest[sector] = SIMD2(cb, cr) }
                }
            }
        }
        // 8-bit steps are wider than a cell at 2x; smoothing closes the gaps between them.
        for _ in 0..<(options.zooms2x ? 2 : 1) { smooth(&counts, size) }
        var trace = ScopeTrace(width: size, height: size)
        trace.pixels = plane(counts, size) { x, y in
            guard options.colorizes else { return SIMD3(repeating: 0.82) }
            let cb = (Float(x) + 0.5) / scale - radius, cr = radius - (Float(y) + 0.5) / scale
            return hue(cb: cb, cr: cr, k: space.lumaWeights, radius: radius)
        }
        if options.showsExtents { trace.outline = furthest }
        return trace
    }

    private static func hue(cb: Float, cr: Float, k: SIMD3<Float>, radius: Float) -> SIMD3<Float> {
        let boost: Float = 1.1 / max(radius, 0.01) * 0.5
        let y: Float = 0.62
        let r: Float = y + 2 * (1 - k.x) * cr * boost
        let b: Float = y + 2 * (1 - k.z) * cb * boost
        let g: Float = (y - k.x * r - k.z * b) / k.y
        return SIMD3(r, g, b).clamped(lowerBound: SIMD3(repeating: 0.08), upperBound: SIMD3(repeating: 1))
    }

    // MARK: - Chromaticity

    /// Largest coordinates shown by a diagram.
    public static func bounds(_ diagram: ScopeOptions.Diagram) -> SIMD2<Double> {
        diagram == .xy1931 ? SIMD2(0.80, 0.90) : SIMD2(0.65, 0.65)
    }

    public static func project(_ xy: SIMD2<Double>, _ diagram: ScopeOptions.Diagram) -> SIMD2<Double> {
        guard diagram == .uv1976 else { return xy }
        let d = -2 * xy.x + 12 * xy.y + 3
        return SIMD2(4 * xy.x / d, 9 * xy.y / d)
    }

    /// nil for black, which has no chromaticity.
    public static func chromaticity(of rgb: SIMD3<Float>, in space: ScopeFrame.Space) -> SIMD2<Double>? {
        let m = space.toXYZ, linear = SIMD3(decode(rgb.x), decode(rgb.y), decode(rgb.z))
        let xyz = SIMD3((m[0] * linear).sum(), (m[1] * linear).sum(), (m[2] * linear).sum())
        guard xyz.sum() > 0.0005 else { return nil }
        return SIMD2(Double(xyz.x / xyz.sum()), Double(xyz.y / xyz.sum()))
    }

    private static func decode(_ v: Float) -> Float { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }

    private static func chromaticity(_ frame: ScopeFrame, _ options: ScopeOptions) -> ScopeTrace {
        let size = planeSize, bounds = SIMD2<Float>(Self.bounds(options.diagram))
        let linear = (0..<256).map { decode(Float($0) / 255) }
        let m = frame.space.toXYZ
        var counts = [Float](repeating: 0, count: size * size)
        frame.pixels.withUnsafeBufferPointer { p in
            linear.withUnsafeBufferPointer { table in
                for i in stride(from: 0, to: p.count, by: 4) {
                    let rgb = SIMD3(table[Int(p[i])], table[Int(p[i + 1])], table[Int(p[i + 2])])
                    let x = (m[0] * rgb).sum(), y = (m[1] * rgb).sum(), z = (m[2] * rgb).sum()
                    // Near black, 8-bit steps turn into large, meaningless colour differences.
                    guard x + y + z > 0.006 else { continue }
                    let position: SIMD2<Float>
                    if options.diagram == .xy1931 {
                        position = SIMD2(x, y) / (x + y + z)
                    } else {
                        position = SIMD2(4 * x, 9 * y) / (x + 15 * y + 3 * z)
                    }
                    let cell = position / bounds * Float(size)
                    splat(&counts, size, x: cell.x - 0.5, y: Float(size) - cell.y - 0.5)
                }
            }
        }
        smooth(&counts, size)
        var trace = ScopeTrace(width: size, height: size)
        trace.pixels = plane(counts, size) { x, y in
            guard options.colorizes else { return SIMD3(repeating: 0.82) }
            let a = (Float(x) + 0.5) / Float(size) * bounds.x, b = (1 - (Float(y) + 0.5) / Float(size)) * bounds.y
            return surfaceColor(a, b, options.diagram)
        }
        return trace
    }

    /// The screen colour closest to a position on the diagram.
    private static func surfaceColor(_ a: Float, _ b: Float, _ diagram: ScopeOptions.Diagram) -> SIMD3<Float> {
        var x = a, y = max(b, 0.001)
        if diagram == .uv1976 {
            let d = 6 * a - 16 * y + 12
            x = 9 * a / d
            y = 4 * y / d
        }
        let X = x / y, Z = (1 - x - y) / y
        let r: Float = 3.2409699 * X - 1.5373832 - 0.4986108 * Z
        let g: Float = -0.9692436 * X + 1.8759675 + 0.0415551 * Z
        let blue: Float = 0.0556301 * X - 0.2039770 + 1.0569715 * Z
        var rgb = SIMD3<Float>(r, g, blue)
        rgb = rgb.clamped(lowerBound: .zero, upperBound: SIMD3(repeating: .greatestFiniteMagnitude))
        rgb /= max(rgb.max(), 0.0001)
        return SIMD3(rgb.x.squareRoot(), rgb.y.squareRoot(), rgb.z.squareRoot())
    }

    /// Edge of the visible colours in CIE 1931 xy, 380 to 700 nm.
    public static let spectralLocus: [SIMD2<Double>] = [
        (0.1741, 0.0050), (0.1733, 0.0048), (0.1714, 0.0051), (0.1689, 0.0069), (0.1644, 0.0109), (0.1566, 0.0177),
        (0.1440, 0.0297), (0.1241, 0.0578), (0.1096, 0.0868), (0.0913, 0.1327), (0.0687, 0.2007), (0.0454, 0.2950),
        (0.0235, 0.4127), (0.0082, 0.5384), (0.0039, 0.6548), (0.0139, 0.7502), (0.0389, 0.8120), (0.0743, 0.8338),
        (0.1142, 0.8262), (0.1547, 0.8059), (0.1929, 0.7816), (0.2296, 0.7543), (0.3016, 0.6923), (0.3731, 0.6245),
        (0.4441, 0.5547), (0.5125, 0.4866), (0.5752, 0.4242), (0.6270, 0.3725), (0.6658, 0.3340), (0.6915, 0.3083),
        (0.7190, 0.2809), (0.7347, 0.2653),
    ].map { SIMD2($0.0, $0.1) }

    // MARK: - Drawing helpers

    /// Shares one pixel between the four nearest cells.
    private static func splat(_ counts: inout [Float], _ size: Int, x: Float, y: Float) {
        guard x > -1, y > -1, x < Float(size), y < Float(size) else { return }
        let x0 = Int(x.rounded(.down)), y0 = Int(y.rounded(.down))
        let fx = x - Float(x0), fy = y - Float(y0)
        func add(_ cx: Int, _ cy: Int, _ weight: Float) {
            if cx >= 0, cy >= 0, cx < size, cy < size { counts[cy * size + cx] += weight }
        }
        add(x0, y0, (1 - fx) * (1 - fy))
        add(x0 + 1, y0, fx * (1 - fy))
        add(x0, y0 + 1, (1 - fx) * fy)
        add(x0 + 1, y0 + 1, fx * fy)
    }

    private static func smooth(_ counts: inout [Float], _ size: Int) {
        for pass in [1, size] {
            let source = counts
            for y in 0..<size {
                for x in 0..<size {
                    let i = y * size + x, at = pass == 1 ? x : y
                    let before = at > 0 ? source[i - pass] : 0, after = at < size - 1 ? source[i + pass] : 0
                    counts[i] = 0.5 * source[i] + 0.25 * (before + after)
                }
            }
        }
    }

    private static func plane(_ counts: [Float], _ size: Int, color: (Int, Int) -> SIMD3<Float>) -> [UInt8] {
        let total = counts.reduce(0, +)
        // A cell holding 0.05 % of the photo is drawn at full brightness.
        let gain = 1 / max(1, total * 0.0005)
        let faint = max(0.02, total * 0.0000002)
        var light = [SIMD3<Float>](repeating: .zero, count: counts.count)
        for i in counts.indices where counts[i] > faint {
            light[i] = color(i % size, i / size) * min(1, 0.06 + (counts[i] * gain).squareRoot())
        }
        return rgba(light)
    }

    private static func rgba(_ light: [SIMD3<Float>]) -> [UInt8] {
        var out = [UInt8](repeating: 255, count: light.count * 4)
        for i in light.indices {
            let c = light[i].clamped(lowerBound: .zero, upperBound: SIMD3(repeating: 1)) * 255
            out[i * 4] = UInt8(c.x)
            out[i * 4 + 1] = UInt8(c.y)
            out[i * 4 + 2] = UInt8(c.z)
        }
        return out
    }
}
