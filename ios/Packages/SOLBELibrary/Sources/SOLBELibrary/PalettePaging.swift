#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation

/// Distributes the controls of a tab over columns and pages, so that nothing has to scroll.
public enum PalettePaging {
    /// A section, or the part of one that fills a column.
    public struct Block: Equatable, Sendable {
        public var height: CGFloat
        /// Columns it is wide.
        public var span: Int
        /// False for the further parts of a section.
        public var startsSection: Bool
        /// Goes below the block before it when there is room.
        public var stacks: Bool

        public init(height: CGFloat, span: Int = 1, startsSection: Bool = true, stacks: Bool = false) {
            self.height = height
            self.span = span
            self.startsSection = startsSection
            self.stacks = stacks
        }
    }

    public struct Column: Equatable, Sendable {
        public var blocks: [Int]
        public var span: Int
        public var startsSection: Bool
    }

    public static let minimumWidth: CGFloat = 270, maximumWidth: CGFloat = 360

    public static func columns(in width: CGFloat) -> Int {
        width.isFinite ? max(1, Int(width / minimumWidth)) : 1
    }

    /// Splits rows into columns no higher than `capacity`; a row that is higher on its own gets one to itself.
    public static func split(_ heights: [CGFloat], capacity: CGFloat) -> [Range<Int>] {
        var parts: [Range<Int>] = []
        var start = 0, used: CGFloat = 0
        for (index, height) in heights.enumerated() {
            if index > start, used + height > capacity {
                parts.append(start..<index)
                (start, used) = (index, 0)
            }
            used += height
        }
        if start < heights.count { parts.append(start..<heights.count) }
        return parts
    }

    /// A section moves to the next page as a whole unless it is wider than a page.
    public static func arrange(_ blocks: [Block], columns: Int, height: CGFloat, gap: CGFloat) -> [[Column]] {
        let limit = max(columns, 1)
        var sections: [[Column]] = []
        var bottom: CGFloat = 0
        for (index, block) in blocks.enumerated() {
            if block.stacks, let section = sections.indices.last, let column = sections[section].indices.last,
               bottom + gap + block.height <= height {
                sections[section][column].blocks.append(index)
                bottom += gap + block.height
                continue
            }
            let column = Column(blocks: [index], span: min(max(block.span, 1), limit), startsSection: block.startsSection)
            if block.startsSection || sections.isEmpty { sections.append([column]) } else { sections[sections.count - 1].append(column) }
            bottom = block.height
        }

        var pages: [[Column]] = [[]], used = 0
        for section in sections {
            let width = section.reduce(0) { $0 + $1.span }
            if used > 0, used + width > limit {
                pages.append([])
                used = 0
            }
            for column in section {
                if used > 0, used + column.span > limit {
                    pages.append([])
                    used = 0
                }
                pages[pages.count - 1].append(column)
                used += column.span
            }
        }
        return pages
    }
}
