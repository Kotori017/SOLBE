import CoreGraphics
import Foundation
import SwiftUI
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

// MARK: - Print layer gamma

#if canImport(UIKit)
private struct PadHoldGesture: UIGestureRecognizerRepresentable {
    let began: () -> Void
    let moved: (CGSize) -> Void
    let ended: () -> Void

    final class Coordinator {
        var origin = CGPoint.zero
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
        Coordinator()
    }

    func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer {
        let press = UILongPressGestureRecognizer()
        press.minimumPressDuration = 0.15
        press.allowableMovement = 10
        return press
    }

    func handleUIGestureRecognizerAction(_ press: UILongPressGestureRecognizer, context: Context) {
        let point = press.location(in: press.view)
        switch press.state {
        case .began:
            context.coordinator.origin = point
            began()
            DarkroomHaptics.tick()
        case .changed:
            let origin = context.coordinator.origin
            moved(CGSize(width: point.x - origin.x, height: point.y - origin.y))
        case .ended, .cancelled, .failed:
            ended()
        default:
            break
        }
    }
}

#else
/// Mouse and trackpad version: the pad follows the pointer from the press onwards.
private struct PadHoldGesture: NSGestureRecognizerRepresentable {
    let began: () -> Void
    let moved: (CGSize) -> Void
    let ended: () -> Void

    final class Coordinator {
        var origin = CGPoint.zero
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
        Coordinator()
    }

    func makeNSGestureRecognizer(context: Context) -> NSPressGestureRecognizer {
        let press = NSPressGestureRecognizer()
        press.minimumPressDuration = 0.05
        press.allowableMovement = 10_000
        return press
    }

    func handleNSGestureRecognizerAction(_ press: NSPressGestureRecognizer, context: Context) {
        let point = context.converter.localLocation
        switch press.state {
        case .began:
            context.coordinator.origin = point
            began()
            DarkroomHaptics.tick()
        case .changed:
            let origin = context.coordinator.origin
            moved(CGSize(width: point.x - origin.x, height: point.y - origin.y))
        case .ended, .cancelled, .failed:
            ended()
        default:
            break
        }
    }
}
#endif

private struct PadMarker: View {
    let vertical: String
    let horizontal: String
    let point: CGPoint
    let dragging: Bool

    var body: some View {
        ZStack {
            VStack {
                Text(verbatim: "+\(vertical)")
                Spacer()
                Text(verbatim: "-\(vertical)")
            }
            .padding(.vertical, 3)
            HStack {
                Text(verbatim: "-\(horizontal)")
                Spacer()
                Text(verbatim: "+\(horizontal)")
            }
            .padding(.horizontal, 4)
            Circle()
                .fill(DarkroomTheme.accent)
                .padding(1)
                .overlay(Circle().strokeBorder(.white.opacity(0.6), lineWidth: 1))
                .frame(width: 8, height: 8)
                .overlay {
                    if dragging {
                        Circle().stroke(DarkroomTheme.accent, lineWidth: 1.5)
                            .frame(width: 23, height: 23)
                    }
                }
                .scaleEffect(dragging ? 1.35 : 1)
                .animation(.easeOut(duration: 0.12), value: dragging)
                .position(point)
        }
        .font(.system(size: 9, weight: .medium, design: .monospaced))
        .foregroundStyle(DarkroomTheme.textSecondary)
    }
}

struct PrintGammaPadView: View {
    @Binding var fast: Double
    @Binding var slow: Double
    let logExposure: [Double]
    let densityCurves: [[Double]]
    let onEditing: (Bool) -> Void
    @State private var startValues: (fast: Double, slow: Double)?
    private var dragging: Bool { startValues != nil }

    private func position(_ gamma: Double) -> CGFloat {
        0.5 + (gamma - 1) / (gamma < 1 ? 1.2 : 2)
    }

    private func gamma(_ position: CGFloat) -> Double {
        let offset = min(max(position, 0), 1) - 0.5
        return 1 + offset * (offset < 0 ? 1.2 : 2)
    }

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 4) {
                Text("GAMMA")
                    .tracking(0.8)
                    .fontWeight(.semibold)
                Spacer(minLength: 0)
                Text(verbatim: String(format: "F %.2f  S %.2f", fast, slow))
                    .foregroundStyle(fast == 1 && slow == 1 ? DarkroomTheme.textSecondary : DarkroomTheme.accent)
            }
            .font(.system(size: 9.5, design: .monospaced))
            .foregroundStyle(DarkroomTheme.textSecondary)

            GeometryReader { geo in
                let w = max(1, geo.size.width - 20)
                let h = max(1, geo.size.height - 20)
                ZStack {
                    Canvas { context, size in
                        for i in 1...3 {
                            let x = 10 + w * CGFloat(i) / 4
                            let y = 10 + h * CGFloat(i) / 4
                            var grid = Path()
                            grid.move(to: CGPoint(x: x, y: 0))
                            grid.addLine(to: CGPoint(x: x, y: size.height))
                            grid.move(to: CGPoint(x: 0, y: y))
                            grid.addLine(to: CGPoint(x: size.width, y: y))
                            context.stroke(grid, with: .color(.white.opacity(i == 2 ? 0.24 : 0.09)), lineWidth: 0.5)
                        }
                    }
                    DensityTraces(exposure: logExposure, density: densityCurves, samples: 161)
                        .padding(10)
                    PadMarker(vertical: "F", horizontal: "S",
                              point: CGPoint(x: 10 + w * position(slow), y: 10 + h * (1 - position(fast))),
                              dragging: dragging)
                }
                .contentShape(Rectangle())
                .gesture(PadHoldGesture(
                    began: { startValues = (fast, slow); onEditing(true) },
                    moved: { translation in
                        guard let start = startValues else { return }
                        slow = gamma(position(start.slow) + translation.width / w)
                        fast = gamma(position(start.fast) - translation.height / h)
                    },
                    ended: {
                        guard startValues != nil else { return }
                        startValues = nil
                        onEditing(false)
                    }
                ))
                .simultaneousGesture(TapGesture(count: 2).onEnded {
                    DarkroomHaptics.detent()
                    fast = 1
                    slow = 1
                })
            }
            .aspectRatio(1.12, contentMode: .fit)
            .background(Color(red: 0.055, green: 0.055, blue: 0.060))
            .clipShape(RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7)
                .strokeBorder(dragging ? DarkroomTheme.borderStrong : DarkroomTheme.border, lineWidth: 0.5))
        }
    }
}

// MARK: - Interactive Enlarger Dichroic Y / M 2D Color Head Pad (Plan C Hybrid)

struct DichroicColorPadView: View {
    @Binding var yShift: Double
    @Binding var mShift: Double
    var range: ClosedRange<Double> = -100...100

    let onEditing: (Bool) -> Void
    @State private var startValues: (y: Double, m: Double)?
    private var isDragging: Bool { startValues != nil }

    /// Half-range of the symmetric CC shift (±100 CC by default).
    private var halfRange: Double { max(abs(range.upperBound), abs(range.lowerBound), 1) }

    /// Cubic response, same as the Y/M Shift sliders: pad position u ∈ [-1, 1] maps to
    /// `halfRange · u³`, so the centre is fine (half travel = 12.5 CC) and the edges reach ±100 CC.
    private func padPosition(for cc: Double) -> Double {
        let t = min(max(cc / halfRange, -1.0), 1.0)
        return t < 0 ? -pow(-t, 1.0 / 3.0) : pow(t, 1.0 / 3.0)
    }

    private func cc(forPadPosition u: Double) -> Double {
        let c = min(max(u, -1.0), 1.0)
        return min(max(halfRange * c * c * c, range.lowerBound), range.upperBound)
    }

    private var normX: CGFloat {
        CGFloat((padPosition(for: yShift) + 1.0) / 2.0)
    }

    private var normY: CGFloat {
        // Positive M shift at top (standard color head orientation)
        CGFloat(1.0 - (padPosition(for: mShift) + 1.0) / 2.0)
    }

    private var isModified: Bool {
        abs(yShift) > 0.5 || abs(mShift) > 0.5
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Text("ENLARGER Y / M")
                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                    .tracking(0.8)
                    .foregroundStyle(DarkroomTheme.textSecondary)
                Spacer()
                Text(verbatim: String(format: "Y%+.1f M%+.1f", yShift, mShift))
                    .font(.system(size: 9.5, weight: isModified ? .semibold : .regular, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(isModified ? DarkroomTheme.accent : DarkroomTheme.textMuted)
            }

            GeometryReader { geo in
                let w = max(geo.size.width, 1)
                let h = max(geo.size.height, 1)
                let dotX = normX * w
                let dotY = normY * h

                ZStack {
                    // Subtle optical subtractive color field (restrained for darkroom readability)
                    LinearGradient(
                        colors: [
                            Color(red: 0.22, green: 0.36, blue: 0.65).opacity(0.24),
                            Color.clear,
                            Color(red: 0.72, green: 0.60, blue: 0.16).opacity(0.24),
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    LinearGradient(
                        colors: [
                            Color(red: 0.68, green: 0.18, blue: 0.44).opacity(0.24),
                            Color.clear,
                            Color(red: 0.16, green: 0.52, blue: 0.34).opacity(0.24),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )

                    Canvas { context, size in
                        let cx = size.width * 0.5
                        let cy = size.height * 0.5

                        // Crosshair axes
                        var axes = Path()
                        axes.move(to: CGPoint(x: 0, y: cy))
                        axes.addLine(to: CGPoint(x: size.width, y: cy))
                        axes.move(to: CGPoint(x: cx, y: 0))
                        axes.addLine(to: CGPoint(x: cx, y: size.height))
                        context.stroke(axes, with: .color(Color.white.opacity(0.20)), lineWidth: 0.5)

                        // Graduated ticks along axes
                        var ticks = Path()
                        for i in 1..<8 where i != 4 {
                            let frac = CGFloat(i) / 8.0
                            let x = frac * size.width
                            let y = frac * size.height
                            ticks.move(to: CGPoint(x: x, y: cy - 3))
                            ticks.addLine(to: CGPoint(x: x, y: cy + 3))
                            ticks.move(to: CGPoint(x: cx - 3, y: y))
                            ticks.addLine(to: CGPoint(x: cx + 3, y: y))
                        }
                        context.stroke(ticks, with: .color(Color.white.opacity(0.22)), lineWidth: 0.5)

                        // Subtle vector line from origin to current shift
                        if abs(dotX - cx) > 1.5 || abs(dotY - cy) > 1.5 {
                            var vec = Path()
                            vec.move(to: CGPoint(x: cx, y: cy))
                            vec.addLine(to: CGPoint(x: dotX, y: dotY))
                            context.stroke(vec, with: .color(DarkroomTheme.accent.opacity(0.45)), lineWidth: 1.0)
                        }
                    }
                    PadMarker(vertical: "M", horizontal: "Y",
                              point: CGPoint(x: dotX, y: dotY), dragging: isDragging)
                }
                .contentShape(Rectangle())
                .gesture(PadHoldGesture(
                    began: { startValues = (yShift, mShift); onEditing(true) },
                    moved: { translation in
                        guard let start = startValues else { return }
                        let uY = padPosition(for: start.y) + Double(translation.width / w) * 2.0
                        let uM = padPosition(for: start.m) + Double(-translation.height / h) * 2.0

                        // Continuous: rounding CC near 0 would pin the dot to 0 and to the axes (u³ is flat there).
                        let nextY = cc(forPadPosition: uY)
                        let nextM = cc(forPadPosition: uM)
                        if nextY != yShift { yShift = nextY }
                        if nextM != mShift { mShift = nextM }
                    },
                    ended: {
                        guard startValues != nil else { return }
                        startValues = nil
                        onEditing(false)
                    }
                ))
                .simultaneousGesture(
                    TapGesture(count: 2).onEnded {
                        DarkroomHaptics.detent()
                        withAnimation(.easeOut(duration: 0.15)) {
                            yShift = 0.0
                            mShift = 0.0
                        }
                    }
                )
            }
            .frame(maxWidth: .infinity)
            .aspectRatio(1.12, contentMode: .fit)
            .background(Color(red: 0.055, green: 0.055, blue: 0.060))
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(isDragging ? DarkroomTheme.borderStrong : DarkroomTheme.border, lineWidth: 0.5)
            )
        }
    }
}
