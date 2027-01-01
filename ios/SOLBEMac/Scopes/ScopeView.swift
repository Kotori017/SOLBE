import SOLBELibrary
import SwiftUI

/// Draws one measured scope with its scale.
struct ScopeView: View {
    let options: ScopeOptions
    /// nil while there is no photo.
    let result: ScopeModel.Result?
    let space: ScopeFrame.Space
    /// Colour and horizontal position under the pointer.
    var pointer: (color: SIMD3<Float>, u: Double)?

    private static let line = Color.white.opacity(0.16)
    private static let text = Color.white.opacity(0.45)

    var body: some View {
        Canvas { context, size in
            let plot = plotRect(size)
            guard plot.width > 10, plot.height > 10 else { return }
            if let picture = result?.picture, result?.options.kind == options.kind {
                context.draw(Image(decorative: picture, scale: 1).interpolation(.medium), in: plot)
            }
            switch options.kind {
            case .histogram: drawHistogram(context, plot)
            case .waveform, .parade: drawLevels(context, plot)
            case .vectorscope: drawVectorscope(context, plot)
            case .chromaticity: drawChromaticity(context, plot)
            }
        }
        .overlay { Canvas { context, size in drawPointer(context, plotRect(size)) }.allowsHitTesting(false) }
        .padding(7)
        .background(Color.black, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous)
            .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5))
    }

    private func plotRect(_ size: CGSize) -> CGRect {
        switch options.kind {
        case .histogram: return CGRect(origin: .zero, size: size)
        case .waveform, .parade: return CGRect(x: 30, y: 4, width: size.width - 30, height: size.height - 8)
        case .vectorscope, .chromaticity:
            let side = min(size.width, size.height)
            return CGRect(x: (size.width - side) / 2, y: (size.height - side) / 2, width: side, height: side)
        }
    }

    private func label(_ context: GraphicsContext, _ text: String, at point: CGPoint, anchor: UnitPoint = .center,
                       color: Color = Self.text) {
        context.draw(Text(verbatim: text).font(.system(size: 8, design: .monospaced)).foregroundStyle(color),
                     at: point, anchor: anchor)
    }

    private func stroke(_ context: GraphicsContext, _ points: [CGPoint], _ color: Color, _ width: CGFloat = 0.5,
                        closed: Bool = false, dash: [CGFloat] = []) {
        var path = Path()
        path.addLines(points)
        if closed { path.closeSubpath() }
        context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: width, lineJoin: .round, dash: dash))
    }

    private func color(_ component: ScopeComponent) -> Color {
        switch component {
        case .y: return Color(white: 0.85)
        case .red: return Color(red: 0.95, green: 0.28, blue: 0.25)
        case .green: return Color(red: 0.25, green: 0.90, blue: 0.42)
        case .blue: return Color(red: 0.28, green: 0.58, blue: 0.98)
        case .cb: return Color(red: 0.45, green: 0.68, blue: 1)
        case .cr: return Color(red: 1, green: 0.5, blue: 0.45)
        }
    }

    // MARK: - Histogram

    private func drawHistogram(_ context: GraphicsContext, _ plot: CGRect) {
        for fraction in [0.25, 0.5, 0.75] {
            let x = plot.minX + plot.width * fraction
            stroke(context, [CGPoint(x: x, y: plot.minY), CGPoint(x: x, y: plot.maxY)], .white.opacity(0.08))
        }
        if let result, result.options.kind == .histogram {
            for (component, bins) in zip(result.options.components, result.trace.bins) {
                var path = Path()
                path.move(to: CGPoint(x: plot.minX, y: plot.maxY))
                for (i, value) in bins.enumerated() {
                    let x: CGFloat = plot.minX + CGFloat(i) / CGFloat(bins.count - 1) * plot.width
                    path.addLine(to: CGPoint(x: x, y: plot.maxY - CGFloat(value) * (plot.height - 2)))
                }
                path.addLine(to: CGPoint(x: plot.maxX, y: plot.maxY))
                path.closeSubpath()
                context.fill(path, with: .color(color(component).opacity(component == .y ? 0.14 : 0.28)))
                context.stroke(path, with: .color(color(component).opacity(0.75)), lineWidth: 0.9)
            }
        }
        if options.showsReferences {
            for level in [options.lowReference, options.highReference] {
                let x = plot.minX + plot.width * level
                stroke(context, [CGPoint(x: x, y: plot.minY), CGPoint(x: x, y: plot.maxY)], DarkroomTheme.accent, 1)
            }
        }
    }

    // MARK: - Waveform and parade

    private func scaleLabel(_ fraction: Double) -> String {
        switch options.scale {
        case .bits10: return "\(Int((fraction * 1023).rounded()))"
        case .bits12: return "\(Int((fraction * 4095).rounded()))"
        case .percent: return "\(Int((fraction * 100).rounded()))"
        case .millivolts: return "\(Int((fraction * 700).rounded()))"
        }
    }

    private func drawLevels(_ context: GraphicsContext, _ plot: CGRect) {
        let steps = plot.height > 150 ? 8 : 4
        for step in 0...steps {
            let fraction = Double(step) / Double(steps), y = plot.maxY - plot.height * fraction
            stroke(context, [CGPoint(x: plot.minX, y: y), CGPoint(x: plot.maxX, y: y)], Self.line)
            label(context, scaleLabel(fraction), at: CGPoint(x: plot.minX - 4, y: y), anchor: .trailing)
        }
        let components = options.components
        let panels = options.kind == .parade ? components.count : 1
        for panel in 1..<max(panels, 2) where panels > 1 {
            let x = plot.minX + plot.width * CGFloat(panel) / CGFloat(panels)
            stroke(context, [CGPoint(x: x, y: plot.minY), CGPoint(x: x, y: plot.maxY)], Self.line)
        }
        if let result, result.options.kind == options.kind {
            for (index, extents) in result.trace.extents.enumerated() where !extents.isEmpty {
                let width = plot.width / CGFloat(panels), left = plot.minX + (panels > 1 ? CGFloat(index) * width : 0)
                let tint = index < components.count ? color(components[index]).opacity(0.8) : Self.text
                for edge in [\ClosedRange<Float>.lowerBound, \.upperBound] {
                    let step = width / CGFloat(extents.count)
                    let points = extents.indices.map { column -> CGPoint in
                        let x: CGFloat = left + (CGFloat(column) + 0.5) * step
                        let level = CGFloat(extents[column][keyPath: edge])
                        return CGPoint(x: x, y: plot.maxY - level * plot.height)
                    }
                    stroke(context, points, tint, 0.75)
                }
            }
        }
        if options.showsReferences {
            for level in [options.lowReference, options.highReference] {
                let y = plot.maxY - plot.height * level
                stroke(context, [CGPoint(x: plot.minX, y: y), CGPoint(x: plot.maxX, y: y)], DarkroomTheme.accent, 1)
            }
        }
    }

    // MARK: - Vectorscope

    private func vectorPoint(_ chroma: SIMD2<Float>, _ plot: CGRect) -> CGPoint {
        let radius = CGFloat(Scopes.vectorRadius) / (options.zooms2x ? 2 : 1)
        return CGPoint(x: plot.midX + CGFloat(chroma.x) / radius * plot.width / 2,
                       y: plot.midY - CGFloat(chroma.y) / radius * plot.height / 2)
    }

    private func drawVectorscope(_ base: GraphicsContext, _ plot: CGRect) {
        var context = base
        context.clip(to: Path(plot))
        let inset = plot.insetBy(dx: 0.5, dy: 0.5)
        context.stroke(Path(ellipseIn: inset), with: .color(Self.line), lineWidth: 0.75)
        stroke(context, [CGPoint(x: plot.minX, y: plot.midY), CGPoint(x: plot.maxX, y: plot.midY)], Self.line)
        stroke(context, [CGPoint(x: plot.midX, y: plot.minY), CGPoint(x: plot.midX, y: plot.maxY)], Self.line)

        let targets: [(String, SIMD3<Float>, Color)] = [
            ("R", SIMD3(1, 0, 0), color(.red)), ("Y", SIMD3(1, 1, 0), .yellow), ("G", SIMD3(0, 1, 0), color(.green)),
            ("C", SIMD3(0, 1, 1), .cyan), ("B", SIMD3(0, 0, 1), color(.blue)), ("M", SIMD3(1, 0, 1), .pink),
        ]
        for (name, rgb, tint) in targets {
            let full = Scopes.chroma(of: rgb, in: space)
            let box = vectorPoint(full * 0.75, plot), tick = vectorPoint(full, plot)
            let side: CGFloat = 8
            context.stroke(Path(CGRect(x: box.x - side / 2, y: box.y - side / 2, width: side, height: side)),
                           with: .color(tint.opacity(0.7)), lineWidth: 0.75)
            context.stroke(Path(CGRect(x: tick.x - 2, y: tick.y - 2, width: 4, height: 4)),
                           with: .color(tint.opacity(0.5)), lineWidth: 0.75)
            label(context, name, at: CGPoint(x: box.x + (full.x < 0 ? -10 : 10), y: box.y), color: tint.opacity(0.9))
        }
        if options.showsSkinTone {
            let angle = CGFloat(Scopes.skinToneDegrees * .pi / 180), radius = plot.width / 2
            let end = CGPoint(x: plot.midX + cos(angle) * radius, y: plot.midY - sin(angle) * radius)
            stroke(context, [CGPoint(x: plot.midX, y: plot.midY), end],
                   Color(red: 1, green: 0.78, blue: 0.62).opacity(0.8), 1)
        }
        if let result, result.options.kind == .vectorscope, options.showsExtents, !result.trace.outline.isEmpty {
            stroke(context, result.trace.outline.map { vectorPoint($0, plot) }, .white.opacity(0.6), 0.75, closed: true)
        }
    }

    // MARK: - Chromaticity

    private func diagramPoint(_ xy: SIMD2<Double>, _ plot: CGRect) -> CGPoint {
        let point = Scopes.project(xy, options.diagram) / Scopes.bounds(options.diagram)
        return CGPoint(x: plot.minX + point.x * plot.width, y: plot.maxY - point.y * plot.height)
    }

    private func drawChromaticity(_ context: GraphicsContext, _ plot: CGRect) {
        let bounds = Scopes.bounds(options.diagram)
        for step in stride(from: 0.0, through: 0.8, by: 0.2) {
            if step <= bounds.x {
                let x = plot.minX + step / bounds.x * plot.width
                stroke(context, [CGPoint(x: x, y: plot.minY), CGPoint(x: x, y: plot.maxY)], Self.line.opacity(0.6))
                if step > 0 { label(context, String(format: "%.1f", step), at: CGPoint(x: x, y: plot.maxY - 5)) }
            }
            if step <= bounds.y {
                let y = plot.maxY - step / bounds.y * plot.height
                stroke(context, [CGPoint(x: plot.minX, y: y), CGPoint(x: plot.maxX, y: y)], Self.line.opacity(0.6))
                if step > 0 { label(context, String(format: "%.1f", step), at: CGPoint(x: plot.minX + 8, y: y - 5)) }
            }
        }
        stroke(context, Scopes.spectralLocus.map { diagramPoint($0, plot) }, .white.opacity(0.45), 0.75, closed: true)
        if let second = options.secondGamut {
            stroke(context, second.primaries.map { diagramPoint($0, plot) }, DarkroomTheme.accent, 1, closed: true, dash: [3, 2])
        }
        stroke(context, options.gamut.primaries.map { diagramPoint($0, plot) }, .white.opacity(0.9), 1, closed: true)
    }

    // MARK: - Pointer

    private func drawPointer(_ context: GraphicsContext, _ plot: CGRect) {
        guard let pointer, plot.width > 10 else { return }
        func dot(_ point: CGPoint, _ tint: Color = .white) {
            let ring = Path(ellipseIn: CGRect(x: point.x - 3.5, y: point.y - 3.5, width: 7, height: 7))
            context.stroke(ring, with: .color(.black), lineWidth: 3)
            context.stroke(ring, with: .color(tint), lineWidth: 1.5)
        }
        switch options.kind {
        case .histogram:
            for component in options.components {
                let x = plot.minX + plot.width * CGFloat(Scopes.level(component, of: pointer.color, in: space))
                stroke(context, [CGPoint(x: x, y: plot.minY), CGPoint(x: x, y: plot.maxY)], color(component), 1)
            }
        case .waveform, .parade:
            let components = options.components, isParade = options.kind == .parade
            let width = plot.width / CGFloat(isParade ? max(components.count, 1) : 1)
            for (index, component) in components.enumerated() {
                let left = plot.minX + (isParade ? CGFloat(index) * width : 0)
                let level = CGFloat(Scopes.level(component, of: pointer.color, in: space))
                dot(CGPoint(x: left + pointer.u * width, y: plot.maxY - level * plot.height), color(component))
            }
        case .vectorscope:
            let point = vectorPoint(Scopes.chroma(of: pointer.color, in: space), plot)
            if plot.contains(point) { dot(point) }
        case .chromaticity:
            if let xy = Scopes.chromaticity(of: pointer.color, in: space) { dot(diagramPoint(xy, plot)) }
        }
    }
}
