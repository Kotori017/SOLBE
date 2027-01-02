import SwiftUI

struct ShortcutsSheet: View {
    @Environment(\.dismiss) private var dismiss

    private static let rows: [(LocalizedStringKey, String)] = [
        ("Add Photos…", "⌘O"),
        ("Previous / Next Photo", "← / →"),
        ("Select Several Photos", "⌘ / ⇧ + Click"),
        ("Export", "⌘⇧E"),
        ("Export with Previous Settings", "⌥⌘⇧E"),
        ("Undo / Redo", "⌘Z / ⌘⇧Z"),
        ("Copy / Paste Settings", "⌘⇧C / ⌘⇧V"),
        ("Save Still", "⌥⌘G"),
        ("Reset", "⌘⇧R"),
        ("Show Original", "\\  ¥"),
        ("Fit / 100%", "Z"),
        ("Zoom In / Out", "⌘+ / ⌘-"),
        ("Show or Hide Controls", "Tab"),
        ("Show or Hide All Panels", "⇧Tab"),
        ("Fullscreen Preview", "F / Esc"),
        ("Scopes", "H"),
        ("Open RAW – Scanner", "⌘1 – ⌘6"),
        ("Previous / Next Page", "Page Up / Page Down  (fn ↑ / ↓)"),
        ("Adjust the slider under the pointer", "↑ / ↓  (⇧)"),
        ("Remove from List…", "Delete"),
        ("Keyboard Shortcuts", "⌘/"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Keyboard Shortcuts").font(.system(size: 14, weight: .semibold))
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(.bottom, 14)
            ForEach(Self.rows.indices, id: \.self) { row in
                HStack {
                    Text(Self.rows[row].0).font(.system(size: 12.5)).foregroundStyle(DarkroomTheme.textSecondary)
                    Spacer()
                    Text(verbatim: Self.rows[row].1)
                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                        .foregroundStyle(DarkroomTheme.textPrimary)
                }
                .frame(height: 25)
            }
        }
        .padding(20)
        .frame(width: 420)
        .background(DarkroomTheme.panel)
    }
}
