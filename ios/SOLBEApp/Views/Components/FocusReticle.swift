import SwiftUI

/// Marks the focus point on the photo.
struct FocusReticle: View {
    var isPulsing = false
    var isDragging = false
    var focusMeters: Float?

    var body: some View {
        let boxSize: CGFloat = (isPulsing || isDragging) ? 42 : 34
        return ZStack {
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .strokeBorder(DarkroomTheme.accent, lineWidth: isDragging ? 1.7 : 1.4)
                .frame(width: boxSize, height: boxSize)
                .shadow(color: .black.opacity(0.65), radius: 2)

            if isDragging {
                // Fine precision crosshair hairlines while relative-dragging
                Rectangle()
                    .fill(DarkroomTheme.accent.opacity(0.75))
                    .frame(width: 14, height: 0.75)
                Rectangle()
                    .fill(DarkroomTheme.accent.opacity(0.75))
                    .frame(width: 0.75, height: 14)

                if let dist = focusMeters {
                    Text(String(format: "%.2f m", dist))
                        .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(DarkroomTheme.textPrimary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2.5)
                        .background(Color.black.opacity(0.78), in: RoundedRectangle(cornerRadius: 3, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 3, style: .continuous)
                                .strokeBorder(DarkroomTheme.accent.opacity(0.7), lineWidth: 0.5)
                        )
                        .offset(y: -32)
                }
            } else {
                Circle()
                    .fill(DarkroomTheme.accent)
                    .frame(width: 4, height: 4)
            }
        }
        .animation(.spring(response: 0.20, dampingFraction: 0.72), value: isPulsing)
        .animation(.easeOut(duration: 0.14), value: isDragging)
    }
}
