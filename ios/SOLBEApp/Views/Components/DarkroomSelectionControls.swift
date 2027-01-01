import SwiftUI

struct DarkroomPickerRow<Selection: Hashable, Options: View>: View {
    let title: LocalizedStringKey
    @Binding var selection: Selection
    var showsProgress = false
    @ViewBuilder var options: () -> Options

    var body: some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(DarkroomTheme.textPrimary)
            Spacer(minLength: 8)
            if showsProgress {
                ProgressView()
                    .controlSize(.mini)
                    .tint(DarkroomTheme.accent)
            }
            Picker(title, selection: $selection, content: options)
                .pickerStyle(.menu)
                .labelsHidden()
                .tint(DarkroomTheme.accent)
        }
        .paletteRow(PaletteMetrics.line)
    }
}

/// Hardware-inspired minimal switch (flat anodized chassis, crisp sliding thumb).
struct DarkroomToggle: View {
    let title: LocalizedStringKey
    @Binding var isOn: Bool

    var body: some View {
        Button {
            DarkroomHaptics.tick()
            withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) {
                isOn.toggle()
            }
        } label: {
            HStack(spacing: 12) {
                Text(title)
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(DarkroomTheme.textPrimary)
                Spacer()
                ZStack(alignment: isOn ? .trailing : .leading) {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(isOn ? DarkroomTheme.accent.opacity(0.22) : DarkroomTheme.card)
                        .frame(width: 38, height: 20)
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(
                                    isOn ? DarkroomTheme.accent.opacity(0.75) : DarkroomTheme.borderStrong,
                                    lineWidth: 0.75
                                )
                        )

                    RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                        .fill(isOn ? DarkroomTheme.accent : DarkroomTheme.textSecondary)
                        .frame(width: 14, height: 14)
                        .padding(3)
                }
            }
            .contentShape(Rectangle())
            .padding(.vertical, 3)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(.isToggle)
        .accessibilityValue(isOn ? "On" : "Off")
        .paletteRow(PaletteMetrics.line)
    }
}

/// Flat geometric segmented control for discrete technical choices (film format, LUT size).
struct DarkroomSegmentedPicker<Value: Hashable>: View {
    let options: [(value: Value, label: String)]
    @Binding var selection: Value

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(options.enumerated()), id: \.offset) { index, item in
                let isSelected = item.value == selection
                Button {
                    guard item.value != selection else { return }
                    DarkroomHaptics.tick()
                    withAnimation(.easeOut(duration: 0.15)) {
                        selection = item.value
                    }
                } label: {
                    Text(item.label)
                        .font(.system(size: 11, weight: isSelected ? .semibold : .regular, design: .monospaced))
                        .foregroundStyle(isSelected ? DarkroomTheme.textPrimary : DarkroomTheme.textSecondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .background(isSelected ? DarkroomTheme.elevated : Color.clear)
                        .overlay(alignment: .bottom) {
                            if isSelected {
                                Rectangle()
                                    .fill(DarkroomTheme.accent)
                                    .frame(height: 1.5)
                            }
                        }
                }
                .buttonStyle(.plain)

                if index < options.count - 1 {
                    Rectangle()
                        .fill(DarkroomTheme.border)
                        .frame(width: 0.5)
                }
            }
        }
        .background(DarkroomTheme.card)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(DarkroomTheme.border, lineWidth: 0.5)
        )
    }
}
