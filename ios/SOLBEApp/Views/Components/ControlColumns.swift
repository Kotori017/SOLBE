#if os(macOS)
import SOLBELibrary
#endif
import SwiftUI

/// Holds the sections of one control tab: stacked on the iPhone, side by side in the Mac's palette.
struct ControlColumns<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        #if os(macOS)
        Group(subviews: content()) { PalettePages(blocks: $0) }
            .environment(\.paletteColumns, true)
        #else
        VStack(alignment: .leading, spacing: 14) { content() }
        #endif
    }
}

/// Rows that belong together on the iPhone and are separate rows in the palette.
struct ControlRows<Content: View>: View {
    var spacing: CGFloat = 14
    @ViewBuilder let content: () -> Content

    var body: some View {
        #if os(macOS)
        content()
        #else
        VStack(alignment: .leading, spacing: spacing) { content() }
        #endif
    }
}

/// The palette shows a small title above a control that has a section of its own on the iPhone.
struct ControlStackWithTitle<Content: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder let content: () -> Content

    var body: some View {
        #if os(macOS)
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(DarkroomTheme.textPrimary.opacity(0.9))
            content()
        }
        .paletteRow(PaletteMetrics.labelled)
        #else
        content()
        #endif
    }
}

#if os(macOS)
/// One or two wheels that use the full height of the palette.
struct WheelRow<Content: View>: View {
    let count: Int
    @ViewBuilder let content: () -> Content
    @Environment(\.paletteSize) private var size

    var body: some View {
        let height = max(size.height - PaletteMetrics.header, 80)
        HStack(spacing: 20) { content() }
            .frame(height: height)
            .paletteRow(height, span: count)
    }
}
#endif

extension EnvironmentValues {
    /// Sections stand side by side in the Mac's palette.
    @Entry var paletteColumns = false
    /// Size available to one page of the palette.
    @Entry var paletteSize = CGSize(width: 1400, height: 260)
}

extension ContainerValues {
    /// Height of a row of a section. The default is that of a slider.
    @Entry var rowHeight: CGFloat = PaletteMetrics.slider
    @Entry var rowSpan = 1
    /// Shown only after the section's Expert button was pressed.
    @Entry var isExpertRow = false
    #if os(macOS)
    @Entry var block = PalettePaging.Block(height: 120)
    #endif
}

enum PaletteMetrics {
    static let slider: CGFloat = 52, line: CGFloat = 34, labelled: CGFloat = 58, card: CGFloat = 78
    static let header: CGFloat = 26, margin: CGFloat = 16, gap: CGFloat = 12
}

extension View {
    /// Height this row takes in a column of the palette; no effect on the iPhone.
    func paletteRow(_ height: CGFloat, span: Int = 1) -> some View {
        containerValue(\.rowHeight, height).containerValue(\.rowSpan, span)
    }
}

/// Cards to choose from: one row that scrolls sideways, or on the Mac a grid in the list of a `PaletteChoice`.
struct CardStrip<Content: View>: View {
    /// Narrowest card of the grid.
    let minimum: CGFloat
    @ViewBuilder let content: () -> Content

    var body: some View {
        #if os(macOS)
        LazyVGrid(columns: [GridItem(.adaptive(minimum: minimum), spacing: 7)], spacing: 7) { content() }
            .padding(.vertical, 2)
        #else
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 8) { content() }
                .padding(.vertical, 2)
        }
        #endif
    }
}

#if os(macOS)
/// The page of the palette on screen, per tab, and how many pages that tab has.
@MainActor
@Observable
final class PalettePager {
    /// Opens the expert controls of all sections, for the smoke test.
    var opensExpert = false
    var tab = "" { didSet { if tab != oldValue { tallest = 0 } } }
    private var pages: [String: Int] = [:]
    fileprivate(set) var count = 1
    /// Height of the highest column on screen, for the smoke test.
    @ObservationIgnored fileprivate(set) var tallest: CGFloat = 0

    var page: Int {
        get { min(pages[tab] ?? 0, count - 1) }
        set {
            tallest = 0
            pages[tab] = min(max(newValue, 0), count - 1)
        }
    }

    /// After the last page comes the first.
    func advance() { page = page + 1 < count ? page + 1 : 0 }
}

/// One page of sections.
private struct PalettePages: View {
    let blocks: SubviewsCollection
    @Environment(\.paletteSize) private var size
    @Environment(PalettePager.self) private var pager

    var body: some View {
        let pages = PalettePaging.arrange(blocks.map(\.containerValues.block), columns: PalettePaging.columns(in: size.width),
                                          height: size.height, gap: PaletteMetrics.gap)
        let widest = pages.map { $0.reduce(0) { $0 + $1.span } }.max() ?? 1
        let pitch = min(size.width / CGFloat(max(widest, 1)), PalettePaging.maximumWidth)
        let columns = pages[min(pager.page, pages.count - 1)]
        HStack(alignment: .top, spacing: 0) {
            ForEach(Array(columns.enumerated()), id: \.element.blocks.first) { index, column in
                VStack(alignment: .leading, spacing: PaletteMetrics.gap) {
                    ForEach(column.blocks, id: \.self) { blocks[$0] }
                }
                .background {
                    GeometryReader { geo in
                        Color.clear.onChange(of: geo.size.height, initial: true) { _, height in
                            pager.tallest = max(pager.tallest, height)
                        }
                    }
                }
                .padding(.horizontal, PaletteMetrics.margin)
                .frame(width: pitch * CGFloat(column.span), height: size.height, alignment: .topLeading)
                .overlay(alignment: .leading) {
                    // Only between sections: never beside an empty column, nor within a section.
                    if index > 0, column.startsSection {
                        Rectangle().fill(DarkroomTheme.border).frame(width: 1)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: pages.count, initial: true) { _, count in pager.count = count }
    }
}

/// The chosen card; pressing it opens all cards.
struct PaletteChoice<Selection: Equatable, Card: View, Cards: View>: View {
    let selection: Selection
    var width: CGFloat = 620
    /// Receives the action that opens the list.
    @ViewBuilder let card: (@escaping () -> Void) -> Card
    @ViewBuilder let cards: () -> Cards
    @State private var isOpen = false

    var body: some View {
        card { isOpen.toggle() }
            .overlay(alignment: .bottomTrailing) {
                HStack(spacing: 5) {
                    Text("List")
                    Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
                }
                .font(DarkroomFont.note)
                .foregroundStyle(DarkroomTheme.textSecondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(DarkroomTheme.elevated.opacity(0.85), in: RoundedRectangle(cornerRadius: 5))
                .padding([.trailing, .bottom], 5)
                .allowsHitTesting(false)
            }
            .popover(isPresented: $isOpen, arrowEdge: .top) {
                cards().padding(14).frame(width: width).background(DarkroomTheme.panel)
            }
            .onChange(of: selection) { isOpen = false }
            .paletteRow(PaletteMetrics.card)
    }
}
#endif
