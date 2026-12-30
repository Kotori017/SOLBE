import SwiftUI

/// Color-neutral achromatic darkroom instrument palette (Plan A + C hybrid).
/// Designed to avoid chromatic cast during photo color grading while reserving
/// a single vermilion-orange needle accent for active indicators and modified values.
enum DarkroomTheme {
    static let background = Color(white: 10 / 255)
    static let panel = Color(white: 18 / 255)
    static let card = Color(white: 27 / 255)
    static let elevated = Color(white: 37 / 255)
    static let border = Color(white: 52 / 255)
    static let borderStrong = Color(white: 85 / 255)
    static let accent = Color(red: 1, green: 103 / 255, blue: 56 / 255)
    static let accentMuted = accent.opacity(0.16)
    static let textPrimary = Color(white: 243 / 255)
    static let textSecondary = Color(white: 172 / 255)
    static let textMuted = Color(white: 134 / 255)
    static let rawBlue = Color(red: 0.329, green: 0.604, blue: 0.898)
    static let danger = Color(red: 0.878, green: 0.302, blue: 0.278)
    static let success = Color(red: 0.298, green: 0.722, blue: 0.451)
}

/// Shared text roles. Fixed sizes, like the rest of the panel UI; text styles such as `.caption`
/// follow Dynamic Type and would not match the neighbouring labels.
enum DarkroomFont {
    static let section = Font.system(size: 11.5, weight: .semibold)
    static let note = Font.system(size: 11)
    static let action = Font.system(size: 12.5, weight: .semibold)
}

struct DarkroomBadge: View {
    let text: LocalizedStringKey
    let color: Color

    var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold, design: .monospaced))
            .tracking(0.6)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .foregroundStyle(color)
            .background(Color.black.opacity(0.68), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .strokeBorder(color.opacity(0.45), lineWidth: 0.5)
            )
    }
}
