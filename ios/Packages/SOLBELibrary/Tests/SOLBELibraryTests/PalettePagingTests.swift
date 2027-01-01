import XCTest
@testable import SOLBELibrary

final class PalettePagingTests: XCTestCase {
    private typealias Block = PalettePaging.Block

    func testFourSlidersFillAColumn() {
        XCTAssertEqual(PalettePaging.split([CGFloat](repeating: 52, count: 9), capacity: 243), [0..<4, 4..<8, 8..<9])
        XCTAssertEqual(PalettePaging.split([34, 52, 52, 52, 52], capacity: 243), [0..<5], "a switch fits above four")
        XCTAssertEqual(PalettePaging.split([300, 52], capacity: 243), [0..<1, 1..<2])
        XCTAssertEqual(PalettePaging.split([], capacity: 243), [])
    }

    func testSectionsStayTogetherOnAPage() {
        let blocks = [Block(height: 200), Block(height: 200, span: 2), Block(height: 200),
                      Block(height: 200), Block(height: 100, startsSection: false)]
        let pages = PalettePaging.arrange(blocks, columns: 5, height: 269, gap: 12)
        XCTAssertEqual(pages.map { $0.flatMap(\.blocks) }, [[0, 1, 2], [3, 4]])
        XCTAssertEqual(pages[1].map(\.startsSection), [true, false])
    }

    func testSectionWiderThanAPageIsSplit() {
        let blocks = (0..<5).map { Block(height: 200, startsSection: $0 == 0) }
        XCTAssertEqual(PalettePaging.arrange(blocks, columns: 3, height: 269, gap: 12).map(\.count), [3, 2])
    }

    func testStackingNeedsRoom() {
        let small = [Block(height: 90), Block(height: 110, stacks: true)]
        XCTAssertEqual(PalettePaging.arrange(small, columns: 5, height: 269, gap: 12)[0].map(\.blocks), [[0, 1]])
        XCTAssertEqual(PalettePaging.arrange(small, columns: 5, height: 200, gap: 12)[0].map(\.blocks), [[0], [1]])
    }

    func testNoPageIsWiderThanTheWindow() {
        let blocks = [Block(height: 9, span: 2), Block(height: 9), Block(height: 9, span: 2)]
        for columns in 1...6 {
            let pages = PalettePaging.arrange(blocks, columns: columns, height: 269, gap: 12)
            XCTAssertTrue(pages.allSatisfy { $0.reduce(0) { $0 + $1.span } <= columns })
            XCTAssertEqual(pages.flatMap { $0.flatMap(\.blocks) }, [0, 1, 2])
        }
        XCTAssertEqual(PalettePaging.arrange([], columns: 4, height: 269, gap: 12), [[]])
    }

    func testWheelReachesEveryPairAndComesBack() {
        for x in stride(from: -1.0, through: 1, by: 0.125) {
            for y in stride(from: -1.0, through: 1, by: 0.125) {
                let disc = WheelMapping.disc(CGPoint(x: x, y: y)), pair = WheelMapping.pair(disc)
                XCTAssertLessThanOrEqual(disc.x * disc.x + disc.y * disc.y, 1 + 1e-9)
                XCTAssertEqual(Double(pair.x), x, accuracy: 1e-6)
                XCTAssertEqual(Double(pair.y), y, accuracy: 1e-6)
            }
        }
        XCTAssertEqual(WheelMapping.pair(CGPoint(x: 3, y: 0)).x, 1, accuracy: 1e-9)
    }
}
