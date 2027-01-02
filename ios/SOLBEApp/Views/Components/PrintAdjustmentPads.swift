import CoreGraphics
import Foundation
import SpektrafilmCore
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

private extension View {
    /// `moved` receives the distance from where the drag began.
    func padGesture(began: @escaping () -> Void, moved: @escaping (CGSize) -> Void,
                    ended: @escaping () -> Void, reset: @escaping () -> Void) -> some View {
        gesture(PadHoldGesture(began: began, moved: moved, ended: ended))
            .simultaneousGesture(TapGesture(count: 2).onEnded(reset))
    }
}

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

#endif

/// A value below a wheel of the Mac app.
struct WheelNumber {
    let label: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var format = "%.2f"
}

/// Two gamma factors on one pad. Both are neutral at 1, the pad centre.
struct GammaPadView: View {
    /// Converts a factor to and from a pad position in 0...1.
    struct Scale {
        let position: (Double) -> CGFloat
        let factor: (CGFloat) -> Double

        static let paper = Scale(
            position: { 0.5 + ($0 - 1) / ($0 < 1 ? 1.2 : 2) },
            factor: { 1 + ($0 - 0.5) * ($0 < 0.5 ? 1.2 : 2) }
        )
        /// Logarithmic, reaching 1/1.5 and 1.5 at the edges.
        static let negative = Scale(
            position: { 0.5 + log($0) / (2 * log(1.5)) },
            factor: { pow(1.5, 2 * Double($0) - 1) }
        )
    }

    let title: LocalizedStringKey
    @Binding var vertical: Double
    @Binding var horizontal: Double
    let verticalLabel: String
    let horizontalLabel: String
    let readout: String
    let scale: Scale
    let logExposure: [Double]
    let densityCurves: [[Double]]
    /// The values below the Mac's wheel, which can be typed in.
    var numbers: [WheelNumber] = []
    let onEditing: (Bool) -> Void
    @State private var startValues: (vertical: Double, horizontal: Double)?
    private var dragging: Bool { startValues != nil }

    private func position(_ factor: Double) -> CGFloat {
        min(max(scale.position(factor), 0), 1)
    }

    private func factor(_ position: CGFloat) -> Double {
        scale.factor(min(max(position, 0), 1))
    }

    #if os(macOS)
    var body: some View {
        ControlWheel(
            title: title, verticalLabel: verticalLabel, horizontalLabel: horizontalLabel,
            pair: CGPoint(x: 2 * position(horizontal) - 1, y: 2 * position(vertical) - 1),
            isModified: vertical != 1 || horizontal != 1, numbers: numbers,
            onMove: { pair in
                horizontal = factor((pair.x + 1) / 2)
                vertical = factor((pair.y + 1) / 2)
            },
            onEditing: onEditing,
            onReset: { (vertical, horizontal) = (1, 1) }
        ) {
            DensityTraces(exposure: logExposure, density: densityCurves, samples: 161).opacity(0.7)
        }
    }
    #else
    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 4) {
                Text(title)
                    .tracking(0.8)
                    .fontWeight(.semibold)
                Spacer(minLength: 0)
                Text(verbatim: readout)
                    .foregroundStyle(vertical == 1 && horizontal == 1 ? DarkroomTheme.textSecondary : DarkroomTheme.accent)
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
                    PadMarker(vertical: verticalLabel, horizontal: horizontalLabel,
                              point: CGPoint(x: 10 + w * position(horizontal), y: 10 + h * (1 - position(vertical))),
                              dragging: dragging)
                }
                .contentShape(Rectangle())
                .padGesture(
                    began: { startValues = (vertical, horizontal); onEditing(true) },
                    moved: { translation in
                        guard let start = startValues else { return }
                        horizontal = factor(position(start.horizontal) + translation.width / w)
                        vertical = factor(position(start.vertical) - translation.height / h)
                    },
                    ended: {
                        guard startValues != nil else { return }
                        startValues = nil
                        onEditing(false)
                    },
                    reset: {
                        DarkroomHaptics.detent()
                        vertical = 1
                        horizontal = 1
                    }
                )
            }
            .aspectRatio(1.12, contentMode: .fit)
            .background(Color(red: 0.055, green: 0.055, blue: 0.060))
            .clipShape(RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7)
                .strokeBorder(dragging ? DarkroomTheme.borderStrong : DarkroomTheme.border, lineWidth: 0.5))
        }
    }    #endif
}

// MARK: - Interactive Enlarger Dichroic Y / M 2D Color Head Pad (Plan C Hybrid)

struct DichroicColorPadView: View {
    @Binding var yShift: Double
    @Binding var mShift: Double
    let title: LocalizedStringKey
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

    #if os(macOS)
    var body: some View {
        ControlWheel(
            title: title, verticalLabel: "M", horizontalLabel: "Y", showsHues: true,
            pair: CGPoint(x: padPosition(for: yShift), y: padPosition(for: mShift)),
            isModified: yShift != 0 || mShift != 0,
            numbers: [WheelNumber(label: "Y", value: $yShift, range: range, format: "%+.1f"),
                      WheelNumber(label: "M", value: $mShift, range: range, format: "%+.1f")],
            onMove: { pair in
                yShift = cc(forPadPosition: pair.x)
                mShift = cc(forPadPosition: pair.y)
            },
            onEditing: onEditing,
            onReset: { (yShift, mShift) = (0, 0) }
        ) { EmptyView() }
    }
    #else
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Text(title)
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
                .padGesture(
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
                    },
                    reset: {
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
    }    #endif
}

struct FilterShiftControls: View {
    enum Part { case pad, sliders }

    #if os(macOS)
    static let padHint: LocalizedStringKey = "Drag to adjust"
    #else
    static let padHint: LocalizedStringKey = "Press and hold, then drag"
    #endif

    @Bindable var viewModel: EditorViewModel
    @Binding var adjustingColor: Bool
    let part: Part
    @AppStorage("didUsePrintPad") private var didUsePrintPad = false

    /// Cubic slider response for the ±100 CC filter shifts: fine near 0 (half travel = 12.5 CC),
    /// the full range still reachable at the ends.
    static let filterShiftMapping = DarkroomSlider.PositionMapping(
        positionForValue: { v in
            let t = min(max(v / 100.0, -1.0), 1.0)
            let u = t < 0 ? -pow(-t, 1.0 / 3.0) : pow(t, 1.0 / 3.0)
            return (u + 1.0) / 2.0
        },
        valueForPosition: { p in
            let u = min(max(p, 0.0), 1.0) * 2.0 - 1.0
            return 100.0 * u * u * u
        }
    )

    private var colorPad: some View {
        DichroicColorPadView(
            yShift: $viewModel.params.enlarger.yFilterShift,
            mShift: $viewModel.params.enlarger.mFilterShift,
            title: viewModel.params.io.scanFilm ? "Y / M" : "ENLARGER Y / M",
            onEditing: { editing in
                adjustingColor = editing
                if !editing { didUsePrintPad = true }
            }
        )
    }

    @ViewBuilder
    private var colorShifts: some View {
        DarkroomSlider(
            title: "Yellow Shift (Y)",
            value: $viewModel.params.enlarger.yFilterShift,
            range: -100...100,
            defaultValue: 0.0,
            format: "%.1f",
            positionMapping: Self.filterShiftMapping,
            linkedPadActive: adjustingColor
        )
        DarkroomSlider(
            title: "Magenta Shift (M)",
            value: $viewModel.params.enlarger.mFilterShift,
            range: -100...100,
            defaultValue: 0.0,
            format: "%.1f",
            positionMapping: Self.filterShiftMapping,
            linkedPadActive: adjustingColor
        )
    }

    var body: some View {
        switch part {
        case .pad: colorPad
        case .sliders: colorShifts
        }
    }
}
