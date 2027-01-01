import SOLBELibrary
import SwiftUI

/// A round control for two values at once. Zero, the centre, is neutral; `pair` is in -1...1 with up positive.
struct ControlWheel<Background: View>: View {
    private static var ring: CGFloat { 7 }

    let title: LocalizedStringKey
    let verticalLabel: String
    let horizontalLabel: String
    var showsHues = false
    let pair: CGPoint
    let isModified: Bool
    let numbers: [WheelNumber]
    let onMove: (CGPoint) -> Void
    let onEditing: (Bool) -> Void
    let onReset: () -> Void
    @ViewBuilder let background: () -> Background
    @State private var isDragging = false

    /// The hue each direction adds: yellow right, magenta up, with their opposites blue and green.
    private static var hues: Gradient {
        Gradient(stops: [
            .init(color: Color(red: 0.85, green: 0.73, blue: 0.18), location: 0),
            .init(color: Color(red: 0.31, green: 0.60, blue: 0.24), location: 0.125),
            .init(color: Color(red: 0.18, green: 0.60, blue: 0.42), location: 0.25),
            .init(color: Color(red: 0.23, green: 0.56, blue: 0.71), location: 0.375),
            .init(color: Color(red: 0.27, green: 0.38, blue: 0.79), location: 0.5),
            .init(color: Color(red: 0.54, green: 0.25, blue: 0.68), location: 0.625),
            .init(color: Color(red: 0.82, green: 0.22, blue: 0.54), location: 0.75),
            .init(color: Color(red: 0.87, green: 0.42, blue: 0.24), location: 0.875),
            .init(color: Color(red: 0.85, green: 0.73, blue: 0.18), location: 1),
        ])
    }

    var body: some View {
        VStack(spacing: 7) {
            GeometryReader { geo in
                let side = min(geo.size.width, geo.size.height)
                wheel(radius: max(side / 2 - Self.ring - 5, 1))
                    .frame(width: side, height: side)
                    .position(x: geo.size.width / 2, y: geo.size.height / 2)
            }
            HStack(spacing: 10) {
                Text(title)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(DarkroomTheme.textSecondary)
                    .lineLimit(1)
                ForEach(numbers.indices, id: \.self) { NumberField(number: numbers[$0], isModified: isModified) }
            }
            .frame(height: 16)
        }
    }

    private func wheel(radius: CGFloat) -> some View {
        let disc = WheelMapping.disc(pair)
        let center = radius + Self.ring + 5
        let knob = CGPoint(x: center + disc.x * radius, y: center - disc.y * radius)
        return ZStack {
            Circle().fill(Color(red: 0.055, green: 0.055, blue: 0.060)).padding(Self.ring)
            background()
                .frame(width: radius * 1.5, height: radius * 1.3)
                .allowsHitTesting(false)
            Path { path in
                path.move(to: CGPoint(x: center - radius, y: center))
                path.addLine(to: CGPoint(x: center + radius, y: center))
                path.move(to: CGPoint(x: center, y: center - radius))
                path.addLine(to: CGPoint(x: center, y: center + radius))
            }
            .stroke(.white.opacity(0.2), lineWidth: 0.5)
            Group {
                if showsHues {
                    Circle().strokeBorder(AngularGradient(gradient: Self.hues, center: .center), lineWidth: Self.ring)
                } else {
                    Circle().strokeBorder(Color.white.opacity(0.16), lineWidth: Self.ring)
                }
            }
            .opacity(isDragging ? 1 : 0.85)
            labels.padding(Self.ring + 7)
            Path { path in
                path.move(to: CGPoint(x: center, y: center))
                path.addLine(to: knob)
            }
            .stroke(DarkroomTheme.accent.opacity(0.5), lineWidth: 1)
            Circle()
                .fill(DarkroomTheme.accent)
                .overlay(Circle().strokeBorder(.white.opacity(0.8), lineWidth: 1))
                .frame(width: isDragging ? 13 : 10, height: isDragging ? 13 : 10)
                .position(knob)
        }
        .overlay {
            WheelPointerOverlay(
                knob: knob, center: CGPoint(x: center, y: center), radius: radius,
                onBegin: { isDragging = true; onEditing(true) },
                onMove: { point in
                    onMove(WheelMapping.pair(CGPoint(x: (point.x - center) / radius, y: (center - point.y) / radius)))
                },
                onEnd: { isDragging = false; onEditing(false) },
                onReset: {
                    DarkroomHaptics.detent()
                    withAnimation(.easeOut(duration: 0.15)) { onReset() }
                }
            )
        }
        .accessibilityElement()
        .accessibilityLabel(Text(title))
        .accessibilityValue(numbers.map { "\($0.label) \(String(format: $0.format, $0.value))" }.joined(separator: " "))
    }

    private var labels: some View {
        ZStack {
            VStack {
                Text(verbatim: "+\(verticalLabel)")
                Spacer()
                Text(verbatim: "-\(verticalLabel)")
            }
            HStack {
                Text(verbatim: "-\(horizontalLabel)")
                Spacer()
                Text(verbatim: "+\(horizontalLabel)")
            }
        }
        .font(.system(size: 9, weight: .medium, design: .monospaced))
        .foregroundStyle(DarkroomTheme.textSecondary)
    }
}

/// Same mouse handling as the sliders, in two directions and only inside the disc.
private struct WheelPointerOverlay: NSViewRepresentable {
    let knob: CGPoint
    let center: CGPoint
    let radius: CGFloat
    let onBegin: () -> Void
    let onMove: (CGPoint) -> Void
    let onEnd: () -> Void
    let onReset: () -> Void

    /// Keeps the place of the knob while dragging, as rounding in the values must not hold it back.
    final class Coordinator { var point = CGPoint.zero }

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> PointerScrubView { PointerScrubView() }

    func updateNSView(_ view: PointerScrubView, context: Context) {
        let knob = knob, center = center, radius = radius, coordinator = context.coordinator
        let onBegin = onBegin, onMove = onMove
        view.isScrubEnabled = context.environment.isEnabled
        view.knob = { _ in knob }
        view.confine = { point, _ in
            let inside = WheelMapping.confined(CGPoint(x: (point.x - center.x) / radius, y: (point.y - center.y) / radius))
            return CGPoint(x: center.x + inside.x * radius, y: center.y + inside.y * radius)
        }
        view.accepts = { point, _ in hypot(point.x - center.x, point.y - center.y) <= radius + 12 }
        view.onBegin = { coordinator.point = knob; onBegin() }
        view.onMove = { delta in
            coordinator.point.x += delta.width
            coordinator.point.y += delta.height
            onMove(coordinator.point)
        }
        view.onEnd = onEnd
        view.onReset = onReset
    }
}

/// A value that can be clicked to type another one.
private struct NumberField: View {
    let number: WheelNumber
    let isModified: Bool
    @State private var isEditing = false
    @State private var text = ""
    @FocusState private var isFocused: Bool
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        HStack(spacing: 3) {
            Text(verbatim: number.label).foregroundStyle(DarkroomTheme.textMuted)
            if isEditing {
                TextField("", text: $text)
                    .textFieldStyle(.plain)
                    .frame(width: 46)
                    .focused($isFocused)
                    .onSubmit { commit() }
                    .onExitCommand { isEditing = false }
                    .onChange(of: isFocused) { _, focused in if !focused, isEditing { commit() } }
                    .onAppear { isFocused = true }
                    .foregroundStyle(DarkroomTheme.accent)
            } else {
                Text(verbatim: String(format: number.format, number.value))
                    .foregroundStyle(isModified ? DarkroomTheme.accent : DarkroomTheme.textPrimary)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        guard isEnabled else { return }
                        text = String(format: number.format, number.value)
                        isEditing = true
                    }
            }
        }
        .font(.system(size: 11, weight: .medium, design: .monospaced))
    }

    private func commit() {
        isEditing = false
        if let entered = Double(typed: text) { number.value = min(max(entered, number.range.lowerBound), number.range.upperBound) }
    }
}

extension Double {
    /// Full-width digits from a Japanese input method and decimal commas are understood.
    init?(typed text: String) {
        let halfWidth = text.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? text
        let cleaned = halfWidth.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces)
        guard let value = Double(cleaned), value.isFinite else { return nil }
        self = value
    }
}
