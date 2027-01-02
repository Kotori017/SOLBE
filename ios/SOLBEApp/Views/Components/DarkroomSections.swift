import Foundation
#if os(macOS)
import SOLBELibrary
#endif
import SwiftUI

/// Architectural hairline-separated section (zero card boxes, zero decorative header icons).
extension EnvironmentValues {
    @Entry var controlScroll: ScrollViewProxy? = nil
}

struct DarkroomSection<Content: View>: View {
    let title: LocalizedStringKey
    var systemImage: String? = nil
    var isModified: Bool = false
    var onReset: (() -> Void)? = nil
    var showTopDivider: Bool = true
    /// When set, the title row becomes a disclosure toggle that folds the content away.
    var isCollapsed: Binding<Bool>? = nil
    /// In the palette: goes below the section before it when there is room.
    var stacks = false
    @ViewBuilder let content: () -> Content

    @Environment(\.controlScroll) private var controlScroll
    @Environment(\.paletteColumns) private var paletteColumns
    @Environment(\.paletteSize) private var paletteSize
    @State private var headerID = UUID()
    @State private var showsExpert = false
    #if os(macOS)
    @Environment(PalettePager.self) private var pager: PalettePager?
    #endif

    var body: some View {
        #if os(macOS)
        if paletteColumns { palette } else { list }
        #else
        list
        #endif
    }

    #if os(macOS)
    /// One column for every four sliders. Nothing folds, as what does not fit goes to another page.
    private var palette: some View {
        Group(subviews: content()) { all in
            let hasExpert = all.contains { $0.containerValues.isExpertRow }
            let rows = all.filter { showsExpert || pager?.opensExpert == true || !$0.containerValues.isExpertRow }
            let heights = rows.map(\.containerValues.rowHeight)
            let parts = PalettePaging.split(heights, capacity: paletteSize.height - PaletteMetrics.header)
            ForEach(parts, id: \.lowerBound) { part in
                let isFirst = part.lowerBound == 0
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 10) {
                        if isFirst { paletteHeader(hasExpert: hasExpert) }
                    }
                    .frame(height: PaletteMetrics.header, alignment: .top)
                    ForEach(rows[part]) { row in
                        row
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .frame(minHeight: row.containerValues.rowHeight, alignment: .top)
                    }
                }
                .containerValue(\.block, PalettePaging.Block(
                    height: PaletteMetrics.header + heights[part].reduce(0, +),
                    span: rows[part].map(\.containerValues.rowSpan).max() ?? 1,
                    startsSection: isFirst, stacks: isFirst && stacks
                ))
            }
        }
    }

    @ViewBuilder private func paletteHeader(hasExpert: Bool) -> some View {
        Text(title)
            .font(DarkroomFont.section)
            .textCase(.uppercase)
            .tracking(1.1)
            .lineLimit(1)
            .foregroundStyle(DarkroomTheme.textSecondary)
        Spacer(minLength: 0)
        if isModified, let onReset {
            Button {
                DarkroomHaptics.detent()
                withAnimation(.easeOut(duration: 0.15)) { onReset() }
            } label: {
                Image(systemName: "arrow.counterclockwise").contentShape(Rectangle())
            }
            .foregroundStyle(DarkroomTheme.accent)
            .help("Reset")
            .accessibilityLabel("Reset")
            .buttonStyle(.plain)
        }
        if hasExpert {
            Button {
                DarkroomHaptics.tick()
                showsExpert.toggle()
            } label: {
                HStack(spacing: 4) {
                    Text("Expert").textCase(.uppercase)
                    Image(systemName: showsExpert ? "minus" : "plus").font(.system(size: 8, weight: .semibold))
                }
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .contentShape(Rectangle())
            }
            .foregroundStyle(showsExpert ? DarkroomTheme.accent : DarkroomTheme.textSecondary)
            .buttonStyle(.plain)
        }
    }
    #endif

    private var list: some View {
        VStack(alignment: .leading, spacing: 11) {
            if showTopDivider {
                Rectangle()
                    .fill(DarkroomTheme.border)
                    .frame(height: 0.5)
                    .padding(.bottom, 2)
            }

            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if let isCollapsed {
                    Button {
                        DarkroomHaptics.tick()
                        withAnimation(.easeOut(duration: 0.18)) { isCollapsed.wrappedValue.toggle() }
                    } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 9, weight: .semibold))
                                .rotationEffect(.degrees(isCollapsed.wrappedValue ? 0 : 90))
                            Text(title)
                                .font(DarkroomFont.section)
                                .textCase(.uppercase)
                                .tracking(1.1)
                            if isModified {
                                Circle().fill(DarkroomTheme.accent).frame(width: 5, height: 5)
                                    .accessibilityLabel("Modified")
                            }
                            Spacer(minLength: 0)
                        }
                        .frame(minHeight: 36)
                        .foregroundStyle(DarkroomTheme.textSecondary)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                } else {
                    Text(title)
                        .font(DarkroomFont.section)
                        .textCase(.uppercase)
                        .tracking(1.1)
                        .foregroundStyle(DarkroomTheme.textSecondary)
                }
                if isCollapsed == nil { Spacer() }
                if isModified, let onReset {
                    Button {
                        DarkroomHaptics.detent()
                        withAnimation(.easeOut(duration: 0.15)) {
                            onReset()
                        }
                    } label: {
                        Text("Reset")
                            .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                            .tracking(0.4)
                            .foregroundStyle(DarkroomTheme.accent)
                    }
                    .buttonStyle(.plain)
                    .transition(.opacity)
                }
            }
            .id(headerID)
            .onChange(of: isCollapsed?.wrappedValue) { _, collapsed in
                if collapsed == false {
                    withAnimation { controlScroll?.scrollTo(headerID, anchor: .top) }
                }
            }

            if !(isCollapsed?.wrappedValue ?? false) {
                VStack(alignment: .leading, spacing: 13) {
                    content()
                }
            }
        }
        .padding(.bottom, 6)
    }
}

/// Minimal collapsible drawer for deep physical parameters.
struct ExpertDisclosure<Content: View>: View {
    /// In the palette: how many of the first rows are always visible.
    var paletteShows = 0
    @State private var isExpanded = false
    @ViewBuilder let content: () -> Content

    @Environment(\.controlScroll) private var controlScroll
    @Environment(\.paletteColumns) private var paletteColumns
    @State private var headerID = UUID()

    var body: some View {
        if paletteColumns {
            // The section's title row holds the button.
            Group(subviews: content()) { rows in
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    row.containerValue(\.isExpertRow, index >= paletteShows)
                }
            }
        } else {
            list
        }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                DarkroomHaptics.tick()
                withAnimation(.easeInOut(duration: 0.2)) {
                    isExpanded.toggle()
                }
            } label: {
                HStack(spacing: 6) {
                    Text("Expert")
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        .textCase(.uppercase)
                        .tracking(1.0)
                        .foregroundStyle(isExpanded ? DarkroomTheme.accent : DarkroomTheme.textSecondary)
                    Spacer()
                    Image(systemName: isExpanded ? "minus" : "plus")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(isExpanded ? DarkroomTheme.accent : DarkroomTheme.textSecondary)
                }
                .frame(minHeight: 38)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .id(headerID)
            .onChange(of: isExpanded) { _, expanded in
                if expanded {
                    withAnimation { controlScroll?.scrollTo(headerID, anchor: .top) }
                }
            }

            if isExpanded {
                VStack(alignment: .leading, spacing: 10) {
                    content()
                }
                .padding(.leading, 10)
                .overlay(alignment: .leading) {
                    Rectangle()
                        .fill(DarkroomTheme.borderStrong)
                        .frame(width: 1)
                }
                .transition(.opacity)
            }
        }
        .padding(.top, 2)
    }
}
