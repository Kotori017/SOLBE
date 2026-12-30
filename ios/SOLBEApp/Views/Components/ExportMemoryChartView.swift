import OpticalBokehKit
import SwiftUI

/// High-performance single-pass SwiftUI `Canvas` memory trace chart for live export progress
/// and post-export benchmark inspection.
struct ExportMemoryChartView: View, Equatable {
    let snapshot: ExportMemoryTraceSnapshot
    var chartHeight: CGFloat = 136

    private static let maxPlotBuckets = 90

    private struct StageSegment {
        let category: ExportMemoryStageCategory
        let samples: [ExportMemorySample]
    }

    private var usageColor: Color {
        guard let limit = snapshot.limitMB, limit > 0 else { return DarkroomTheme.textPrimary }
        let r = snapshot.currentMB / limit
        let hue: Double
        if r <= 0.50 {
            hue = 0.40
        } else if r <= 0.74 {
            hue = 0.40 - (r - 0.50) / 0.24 * 0.26   // green -> yellow
        } else if r <= 0.88 {
            hue = 0.14 - (r - 0.74) / 0.14 * 0.14   // yellow -> red
        } else {
            hue = 0.0
        }
        return Color(hue: hue, saturation: 0.72, brightness: 0.97)
    }

    private var yMaxMB: Double {
        let limitTop = (snapshot.limitMB ?? 0) * 1.08
        let peakTop = snapshot.peakMB * 1.22
        let raw = max(limitTop, peakTop, 256.0)
        return ceil(raw / 250.0) * 250.0
    }

    private var xMaxSeconds: Double {
        max(snapshot.elapsedSeconds, 1.0)
    }

    private var limitLineColor: Color {
        switch snapshot.warningLevel {
        case .normal: return Color.white.opacity(0.36)
        case .caution: return Color(red: 0.98, green: 0.78, blue: 0.24).opacity(0.90)
        case .critical: return Color(red: 0.96, green: 0.30, blue: 0.28).opacity(0.95)
        }
    }

    static func stageColor(for category: ExportMemoryStageCategory) -> Color {
        switch category {
        case .decode: return Color(red: 0.43, green: 0.66, blue: 1.00)
        case .depth: return Color(red: 0.51, green: 0.55, blue: 0.97)
        case .coreML: return Color(red: 0.20, green: 0.83, blue: 0.60)
        case .c4: return Color(red: 0.64, green: 0.90, blue: 0.21)
        case .lama: return DarkroomTheme.accent
        case .layered: return Color(red: 0.98, green: 0.75, blue: 0.14)
        case .bokeh: return Color(red: 0.98, green: 0.57, blue: 0.24)
        case .film: return Color(red: 0.96, green: 0.45, blue: 0.71)
        case .encode: return Color(red: 0.58, green: 0.64, blue: 0.72)
        case .save: return Color(red: 0.29, green: 0.87, blue: 0.50)
        case .other: return DarkroomTheme.textSecondary
        }
    }

    var body: some View {
        let currentColor = usageColor
        let yMax = yMaxMB
        let xMax = xMaxSeconds
        let limitColor = limitLineColor

        VStack(alignment: .leading, spacing: 8) {
            // Header: Current / Peak / Remaining monospaced readouts
            HStack(spacing: 0) {
                metricColumn(
                    title: snapshot.isFinished ? "FINAL" : "CURRENT",
                    value: "\(Int(snapshot.currentMB.rounded()))",
                    unit: "MB",
                    color: currentColor,
                    dotColor: snapshot.isFinished ? nil : currentColor
                )
                Spacer(minLength: 6)
                metricColumn(
                    title: "PEAK",
                    value: "\(Int(snapshot.peakMB.rounded()))",
                    unit: "MB",
                    color: DarkroomTheme.textPrimary
                )
                if let free = snapshot.availableMB, free.isFinite, free.rounded() > 0 {
                    Spacer(minLength: 6)
                    metricColumn(
                        title: "FREE",
                        value: "\(Int(free.rounded()))",
                        unit: "MB",
                        color: DarkroomTheme.textPrimary,
                        alignment: .trailing
                    )
                }
            }

            // Single-pass Canvas plot: grid, axes, stage rules, monotone area+line, limit/peak lines, live dot
            Canvas { context, size in
                drawPlot(
                    in: &context,
                    size: size,
                    xMax: xMax,
                    yMax: yMax,
                    usageColor: currentColor,
                    limitColor: limitColor
                )
            }
            .frame(height: chartHeight)

            // Stage legend with per-stage peaks, wrapped onto as many rows as needed (no scrolling).
            if !snapshot.stagePeaks.isEmpty {
                LegendFlowLayout(spacing: 5, rowSpacing: 4) {
                    ForEach(snapshot.stagePeaks) { peak in
                        let color = Self.stageColor(for: peak.category)
                        HStack(spacing: 3.5) {
                            Circle()
                                .fill(color)
                                .frame(width: 5, height: 5)
                            Text(peak.label)
                                .font(.system(size: 8.5, weight: .medium, design: .monospaced))
                                .foregroundStyle(DarkroomTheme.textSecondary)
                            Text("\(Int(peak.peakMB.rounded()))")
                                .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
                                .monospacedDigit()
                                .foregroundStyle(DarkroomTheme.textPrimary)
                        }
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(DarkroomTheme.elevated.opacity(0.8), in: RoundedRectangle(cornerRadius: 2.5, style: .continuous))
                    }
                }
            }
        }
    }

    // MARK: - Single-Pass Canvas Rendering

    private func drawPlot(
        in context: inout GraphicsContext,
        size: CGSize,
        xMax: Double,
        yMax: Double,
        usageColor: Color,
        limitColor: Color
    ) {
        let leftPad: CGFloat = 32
        let topPad: CGFloat = 13
        let rightPad: CGFloat = 6
        let bottomPad: CGFloat = 15

        let plotWidth = max(1, size.width - leftPad - rightPad)
        let plotHeight = max(1, size.height - topPad - bottomPad)
        let plotRect = CGRect(x: leftPad, y: topPad, width: plotWidth, height: plotHeight)
        let plotCorner: CGFloat = 3
        let plotBorderPath = Path(roundedRect: plotRect, cornerRadius: plotCorner, style: .continuous)

        let invXMax = 1.0 / xMax
        let invYMax = 1.0 / yMax
        @inline(__always) func xCoord(_ seconds: Double) -> CGFloat {
            let t = min(max(seconds * invXMax, 0.0), 1.0)
            return plotRect.minX + CGFloat(t) * plotRect.width
        }
        @inline(__always) func yCoord(_ mb: Double) -> CGFloat {
            let t = min(max(mb * invYMax, 0.0), 1.0)
            return plotRect.maxY - CGFloat(t) * plotRect.height
        }

        // 1. Plot background
        context.fill(plotBorderPath, with: .color(DarkroomTheme.background.opacity(0.55)))

        // 2. Y-axis ticks & horizontal grid lines
        let yTicks = Self.niceTicks(maxValue: yMax, targetCount: 3)
        let axisFont = Font.system(size: 8, design: .monospaced).monospacedDigit()
        var hGridPath = Path()
        for mb in yTicks {
            let y = yCoord(mb)
            if mb > 0 && mb < yMax {
                hGridPath.move(to: CGPoint(x: plotRect.minX, y: y))
                hGridPath.addLine(to: CGPoint(x: plotRect.maxX, y: y))
            }
            let label = context.resolve(
                Text("\(Int(mb.rounded()))")
                    .font(axisFont)
                    .foregroundStyle(DarkroomTheme.textMuted)
            )
            let labelSize = label.measure(in: CGSize(width: leftPad, height: 14))
            let ly = min(max(y, plotRect.minY + labelSize.height * 0.5), plotRect.maxY - labelSize.height * 0.5)
            context.draw(label, at: CGPoint(x: plotRect.minX - 4, y: ly), anchor: .trailing)
        }
        context.stroke(hGridPath, with: .color(Color.white.opacity(0.07)), lineWidth: 0.4)

        // 3. X-axis ticks & vertical grid lines
        let xTicks = Self.niceTimeTicks(maxSeconds: xMax, targetCount: 4)
        var vGridPath = Path()
        for sec in xTicks {
            let x = xCoord(sec)
            if sec > 0 && sec < xMax {
                vGridPath.move(to: CGPoint(x: x, y: plotRect.minY))
                vGridPath.addLine(to: CGPoint(x: x, y: plotRect.maxY))
            }
            let label = context.resolve(
                Text(String(format: sec == sec.rounded() ? "%.0fs" : "%.1fs", sec))
                    .font(axisFont)
                    .foregroundStyle(DarkroomTheme.textMuted)
            )
            let labelSize = label.measure(in: CGSize(width: 40, height: 14))
            let halfW = labelSize.width * 0.5
            let clampedX = min(max(x, plotRect.minX + halfW), plotRect.maxX - halfW)
            context.draw(label, at: CGPoint(x: clampedX, y: plotRect.maxY + 3), anchor: .top)
        }
        context.stroke(vGridPath, with: .color(Color.white.opacity(0.06)), lineWidth: 0.4)

        // 4. Clipped plot interior: stage vertical rules, segments, peak & limit lines
        context.drawLayer { layer in
            layer.clip(to: plotBorderPath)

            // Stage vertical dashed rules
            let stageRuleStyle = StrokeStyle(lineWidth: 0.75, dash: [2, 2])
            for mark in snapshot.stageMarks {
                let x = xCoord(mark.elapsedSeconds)
                var rule = Path()
                rule.move(to: CGPoint(x: x, y: plotRect.minY))
                rule.addLine(to: CGPoint(x: x, y: plotRect.maxY))
                let color = Self.stageColor(for: mark.category)
                layer.stroke(rule, with: .color(color.opacity(0.38)), style: stageRuleStyle)
            }

            // Stage-colored monotone area fill + line stroke
            let segments = Self.buildBucketedSegments(from: snapshot.samples, xMaxSeconds: xMax)
            let lineStyle = StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round)
            for seg in segments {
                guard !seg.samples.isEmpty else { continue }
                let color = Self.stageColor(for: seg.category)
                let pts = seg.samples.map { CGPoint(x: xCoord($0.elapsedSeconds), y: yCoord($0.footprintMB)) }
                let linePath = Self.monotonePath(through: pts, minY: plotRect.minY, maxY: plotRect.maxY)

                if pts.count >= 2 {
                    var areaPath = linePath
                    areaPath.addLine(to: CGPoint(x: pts[pts.count - 1].x, y: plotRect.maxY))
                    areaPath.addLine(to: CGPoint(x: pts[0].x, y: plotRect.maxY))
                    areaPath.closeSubpath()

                    let gradient = Gradient(colors: [color.opacity(0.34), color.opacity(0.02)])
                    layer.fill(
                        areaPath,
                        with: .linearGradient(
                            gradient,
                            startPoint: CGPoint(x: plotRect.minX, y: plotRect.minY),
                            endPoint: CGPoint(x: plotRect.minX, y: plotRect.maxY)
                        )
                    )
                    layer.stroke(linePath, with: .color(color), style: lineStyle)
                } else if let only = pts.first {
                    let dotRect = CGRect(x: only.x - 1.5, y: only.y - 1.5, width: 3, height: 3)
                    layer.fill(Path(ellipseIn: dotRect), with: .color(color))
                }
            }

            // Faint peak level dashed line
            if snapshot.samples.count >= 2, snapshot.peakMB > 0 {
                let py = yCoord(snapshot.peakMB)
                var peakLine = Path()
                peakLine.move(to: CGPoint(x: plotRect.minX, y: py))
                peakLine.addLine(to: CGPoint(x: plotRect.maxX, y: py))
                layer.stroke(
                    peakLine,
                    with: .color(Color.white.opacity(0.22)),
                    style: StrokeStyle(lineWidth: 0.6, dash: [1.5, 2.5])
                )
            }

            // Dashed headroom/limit line + trailing LIMIT label
            if let limitMB = snapshot.limitMB, limitMB > 0 {
                let ly = yCoord(limitMB)
                var limitLine = Path()
                limitLine.move(to: CGPoint(x: plotRect.minX, y: ly))
                limitLine.addLine(to: CGPoint(x: plotRect.maxX, y: ly))
                layer.stroke(
                    limitLine,
                    with: .color(limitColor),
                    style: StrokeStyle(lineWidth: 1.0, dash: [4, 3])
                )

                let limitLabel = layer.resolve(
                    Text("LIMIT \(Int(limitMB.rounded()))")
                        .font(.system(size: 7.5, weight: .semibold, design: .monospaced).monospacedDigit())
                        .foregroundStyle(limitColor)
                )
                let labelSize = limitLabel.measure(in: CGSize(width: 90, height: 12))
                let drawAbove = (ly - labelSize.height - 2) >= plotRect.minY
                let textY = drawAbove ? (ly - 1.5) : (ly + 2.0)
                layer.draw(
                    limitLabel,
                    at: CGPoint(x: plotRect.maxX - 3, y: textY),
                    anchor: drawAbove ? .bottomTrailing : .topTrailing
                )
            }
        }

        // 5. Plot border stroke
        context.stroke(plotBorderPath, with: .color(DarkroomTheme.border), lineWidth: 0.5)

        // 6. Stage top labels with pixel-accurate overlap avoidance
        let stageLabelFont = Font.system(size: 7.5, weight: .semibold, design: .monospaced)
        var lastLabelRightX: CGFloat = -CGFloat.greatestFiniteMagnitude
        for mark in snapshot.stageMarks {
            let x = xCoord(mark.elapsedSeconds)
            let color = Self.stageColor(for: mark.category)
            let resolved = context.resolve(
                Text(mark.label)
                    .font(stageLabelFont)
                    .foregroundStyle(color)
            )
            let textSize = resolved.measure(in: CGSize(width: plotRect.width, height: topPad))
            let drawX = min(x + 1, plotRect.maxX - textSize.width)
            if drawX >= lastLabelRightX + 4 || lastLabelRightX == -CGFloat.greatestFiniteMagnitude {
                let clampedX = max(plotRect.minX, drawX)
                if clampedX >= lastLabelRightX + 4 || lastLabelRightX == -CGFloat.greatestFiniteMagnitude {
                    context.draw(resolved, at: CGPoint(x: clampedX, y: plotRect.minY - 2), anchor: .bottomLeading)
                    lastLabelRightX = clampedX + textSize.width
                }
            }
        }

        // 7. Live position dot at the right end (current value)
        if let last = snapshot.samples.last, !snapshot.isFinished {
            let pt = CGPoint(x: xCoord(last.elapsedSeconds), y: yCoord(last.footprintMB))
            let radius: CGFloat = 2.8
            let dotRect = CGRect(x: pt.x - radius, y: pt.y - radius, width: radius * 2, height: radius * 2)
            context.fill(Path(ellipseIn: dotRect), with: .color(usageColor))
        }
    }

    // MARK: - Fast Bucket Summarization & Monotone Path

    private static func buildBucketedSegments(
        from all: [ExportMemorySample],
        xMaxSeconds: Double
    ) -> [StageSegment] {
        guard !all.isEmpty else { return [] }
        let bucketSeconds = xMaxSeconds / Double(maxPlotBuckets)
        var result: [StageSegment] = []
        result.reserveCapacity(8)

        var segStart = 0
        var curIdx = all[0].stageIndex
        var curCat = all[0].stageCategory

        for i in 1..<all.count {
            let s = all[i]
            if s.stageIndex != curIdx {
                // Include transition sample `all[i]` at end of previous segment so segments bridge seamlessly.
                let summarized = envelope(all[segStart...i], bucketSeconds: bucketSeconds)
                result.append(StageSegment(category: curCat, samples: summarized))
                segStart = i
                curIdx = s.stageIndex
                curCat = s.stageCategory
            }
        }
        let tail = envelope(all[segStart..<all.count], bucketSeconds: bucketSeconds)
        result.append(StageSegment(category: curCat, samples: tail))
        return result
    }

    /// Keeps the first and last sample and, inside each fixed time bucket, only the peak sample.
    private static func envelope(
        _ slice: ArraySlice<ExportMemorySample>,
        bucketSeconds: Double
    ) -> [ExportMemorySample] {
        let count = slice.count
        guard count > 2, bucketSeconds > 0 else { return Array(slice) }
        let invBucket = 1.0 / bucketSeconds
        var out: [ExportMemorySample] = []
        out.reserveCapacity(min(count, maxPlotBuckets + 2))

        let first = slice[slice.startIndex]
        let last = slice[slice.index(before: slice.endIndex)]
        out.append(first)

        var best: ExportMemorySample?
        var bestBucket = Int(first.elapsedSeconds * invBucket)

        var idx = slice.index(after: slice.startIndex)
        let lastIdx = slice.index(before: slice.endIndex)
        while idx < lastIdx {
            let s = slice[idx]
            let b = Int(s.elapsedSeconds * invBucket)
            if b != bestBucket, let kept = best {
                out.append(kept)
                best = nil
            }
            bestBucket = b
            if best == nil || s.footprintMB > best!.footprintMB {
                best = s
            }
            idx = slice.index(after: idx)
        }
        if let kept = best {
            out.append(kept)
        }
        out.append(last)
        return out
    }

    /// Fritsch-Carlson monotone cubic Hermite spline path that matches Swift Charts `.monotone`
    /// without overshooting extrema or the plot bounds.
    private static func monotonePath(through pts: [CGPoint], minY: CGFloat, maxY: CGFloat) -> Path {
        var path = Path()
        let n = pts.count
        guard n > 0 else { return path }
        path.move(to: pts[0])
        if n == 1 { return path }
        if n == 2 {
            path.addLine(to: pts[1])
            return path
        }

        var dx = [CGFloat](repeating: 0, count: n - 1)
        var slope = [CGFloat](repeating: 0, count: n - 1)
        for i in 0..<(n - 1) {
            let d = pts[i + 1].x - pts[i].x
            dx[i] = d
            slope[i] = d > 1e-4 ? (pts[i + 1].y - pts[i].y) / d : 0
        }

        var tangent = [CGFloat](repeating: 0, count: n)
        tangent[0] = slope[0]
        tangent[n - 1] = slope[n - 2]
        for i in 1..<(n - 1) {
            let s0 = slope[i - 1]
            let s1 = slope[i]
            if s0 * s1 <= 0 {
                tangent[i] = 0
            } else {
                let d0 = dx[i - 1]
                let d1 = dx[i]
                let w1 = 2 * d1 + d0
                let w2 = d1 + 2 * d0
                tangent[i] = (w1 + w2) / (w1 / s0 + w2 / s1)
            }
        }

        for i in 0..<(n - 1) {
            let d = dx[i]
            if d <= 1e-4 {
                path.addLine(to: pts[i + 1])
                continue
            }
            let third = d / 3.0
            let c1y = min(max(pts[i].y + tangent[i] * third, minY), maxY)
            let c2y = min(max(pts[i + 1].y - tangent[i + 1] * third, minY), maxY)
            path.addCurve(
                to: pts[i + 1],
                control1: CGPoint(x: pts[i].x + third, y: c1y),
                control2: CGPoint(x: pts[i + 1].x - third, y: c2y)
            )
        }
        return path
    }

    // MARK: - Axis Tick Computation

    private static func niceTicks(maxValue: Double, targetCount: Int) -> [Double] {
        guard maxValue > 0 else { return [0] }
        let rough = maxValue / Double(max(targetCount - 1, 1))
        let mag = pow(10.0, floor(log10(rough)))
        let norm = rough / mag
        let niceNorm: Double
        if norm <= 1.0 { niceNorm = 1.0 }
        else if norm <= 2.0 { niceNorm = 2.0 }
        else if norm <= 2.5 { niceNorm = 2.5 }
        else if norm <= 5.0 { niceNorm = 5.0 }
        else { niceNorm = 10.0 }
        let step = niceNorm * mag

        var ticks: [Double] = [0]
        var v = step
        while v <= maxValue + step * 0.001 {
            ticks.append(min(v, maxValue))
            v += step
        }
        return ticks
    }

    private static func niceTimeTicks(maxSeconds: Double, targetCount: Int) -> [Double] {
        guard maxSeconds > 0 else { return [0] }
        let candidates: [Double] = [0.5, 1, 2, 5, 10, 15, 20, 30, 60, 120, 180, 300, 600]
        let rough = maxSeconds / Double(max(targetCount - 1, 1))
        let step = candidates.first(where: { $0 >= rough }) ?? ceil(rough / 60.0) * 60.0

        var ticks: [Double] = [0]
        var v = step
        while v <= maxSeconds + 1e-6 {
            ticks.append(v)
            v += step
        }
        return ticks
    }

    // MARK: - Metric Header Column

    private func metricColumn(
        title: String,
        value: String,
        unit: String,
        color: Color,
        dotColor: Color? = nil,
        alignment: HorizontalAlignment = .leading
    ) -> some View {
        VStack(alignment: alignment, spacing: 1.5) {
            HStack(spacing: 4) {
                if let dotColor {
                    Circle()
                        .fill(dotColor)
                        .frame(width: 5, height: 5)
                }
                Text(title)
                    .font(.system(size: 8, weight: .semibold, design: .monospaced))
                    .tracking(0.8)
                    .foregroundStyle(DarkroomTheme.textMuted)
            }
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value)
                    .font(.system(size: 16, weight: .bold, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(color)
                if !unit.isEmpty {
                    Text(unit)
                        .font(.system(size: 9, weight: .medium, design: .monospaced))
                        .foregroundStyle(DarkroomTheme.textMuted)
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.8)
        }
    }
}

/// Left-aligned wrapping row layout for the memory graph's stage legend.
struct LegendFlowLayout: Layout {
    var spacing: CGFloat = 5
    var rowSpacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, widest: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > maxWidth {
                y += rowHeight + rowSpacing
                x = 0
                rowHeight = 0
            }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: proposal.width ?? widest, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowHeight: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX {
                y += rowHeight + rowSpacing
                x = bounds.minX
                rowHeight = 0
            }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
