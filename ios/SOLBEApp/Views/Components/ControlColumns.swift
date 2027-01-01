import SwiftUI

/// Holds the sections of one control tab: stacked on the iPhone, side by side in the Mac's palette.
struct ControlColumns<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        #if os(macOS)
        Group(subviews: content()) { sections in
            ColumnLayout { sections }
                .background { ColumnLines(sections: sections.count) }
        }
        .environment(\.paletteColumns, true)
        #else
        VStack(alignment: .leading, spacing: 14) { content() }
        #endif
    }
}

enum ControlDefaults {
    /// The palette has room for every section; on the iPhone the rarely used ones start folded.
    #if os(macOS)
    static let foldsSections = false
    #else
    static let foldsSections = true
    #endif
}

extension EnvironmentValues {
    /// Sections stand side by side, so they need no line above them.
    @Entry var paletteColumns = false
    /// Height available to one column of the palette.
    @Entry var paletteHeight: CGFloat = 240
}

/// Cards to choose from: one row that scrolls sideways, or in the palette a grid that scrolls up and down.
struct CardStrip<Content: View>: View {
    /// Narrowest card of the grid.
    let minimum: CGFloat
    /// Height of what stands above and below the grid in the same section.
    var reserved: CGFloat = 30
    @ViewBuilder let content: () -> Content
    @Environment(\.paletteColumns) private var paletteColumns
    @Environment(\.paletteHeight) private var paletteHeight

    var body: some View {
        if paletteColumns {
            ScrollView(.vertical) {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: minimum), spacing: 7)], spacing: 7) { content() }
                    .padding(.vertical, 2)
            }
            .scrollIndicators(.automatic)
            .frame(height: max(150, paletteHeight - reserved))
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 8) { content() }
                    .padding(.vertical, 2)
            }
        }
    }
}

#if os(macOS)
/// Columns of equal width. A section goes to the shortest column and then stays there, so opening or closing
/// something never moves the controls of another column.
struct ColumnLayout: Layout {
    static let minimumWidth: CGFloat = 300, margin: CGFloat = 16, spacing: CGFloat = 18

    struct Cache { var columns = 0; var places: [Int] = [] }

    static func columns(in width: CGFloat) -> Int {
        width.isFinite ? max(1, Int(width / minimumWidth)) : 1
    }

    func makeCache(subviews: Subviews) -> Cache { Cache() }
    func updateCache(_ cache: inout Cache, subviews: Subviews) {}

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        let width = usable(proposal.width)
        let frames = arrange(subviews, width: width, cache: &cache)
        return CGSize(width: width, height: frames.map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        for (subview, frame) in zip(subviews, arrange(subviews, width: bounds.width, cache: &cache)) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                          proposal: ProposedViewSize(width: frame.width, height: frame.height))
        }
    }

    private func usable(_ width: CGFloat?) -> CGFloat {
        guard let width, width.isFinite else { return Self.minimumWidth }
        return max(width, 2 * Self.margin + 1)
    }

    private func arrange(_ subviews: Subviews, width: CGFloat, cache: inout Cache) -> [CGRect] {
        let columns = Self.columns(in: width)
        let pitch = width / CGFloat(columns), inner = pitch - 2 * Self.margin
        let isKnown = cache.columns == columns && cache.places.count == subviews.count
        var bottoms = [CGFloat](repeating: 0, count: columns)
        var places: [Int] = []
        let frames = subviews.indices.map { index -> CGRect in
            let size = subviews[index].sizeThatFits(ProposedViewSize(width: inner, height: nil))
            var column = 0
            if isKnown {
                column = cache.places[index]
            } else {
                for other in 1..<max(columns, 2) where other < columns && bottoms[other] < bottoms[column] { column = other }
            }
            places.append(column)
            let top = bottoms[column] > 0 ? bottoms[column] + Self.spacing : 0
            bottoms[column] = top + size.height
            return CGRect(x: CGFloat(column) * pitch + Self.margin, y: top, width: inner, height: size.height)
        }
        cache = Cache(columns: columns, places: places)
        return frames
    }
}

/// Lines between the columns that hold something; the sections fill the columns from the left.
private struct ColumnLines: View {
    let sections: Int
    @Environment(\.paletteHeight) private var paletteHeight

    var body: some View {
        GeometryReader { geo in
            let columns = ColumnLayout.columns(in: geo.size.width)
            ForEach(1..<max(min(columns, sections), 1), id: \.self) { index in
                Rectangle()
                    .fill(DarkroomTheme.border)
                    .frame(width: 1, height: max(geo.size.height, paletteHeight))
                    .offset(x: geo.size.width * CGFloat(index) / CGFloat(columns))
            }
        }
    }
}
#endif
