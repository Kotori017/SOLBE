import SwiftUI

/// Shown above film-only controls while the film simulation is off.
struct FilmBypassNotice: View {
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "film.stack")
                .font(DarkroomFont.note)
                .foregroundStyle(DarkroomTheme.textMuted)
            Text("Film simulation is bypassed (None). Select a film stock to enable.")
                .font(DarkroomFont.note)
                .foregroundStyle(DarkroomTheme.textSecondary)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DarkroomTheme.card, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(DarkroomTheme.border, lineWidth: 0.5)
        )
    }
}
