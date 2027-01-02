import Foundation
import XCTest
@testable import SOLBELibrary

final class StillRecordTests: XCTestCase {
    func testNamesCountUpAndFillGaps() {
        XCTAssertEqual(StillRecord.nextName(after: []), "A")
        XCTAssertEqual(StillRecord.nextName(after: ["A", "C", "Summer"]), "B")
        let letters = (65...90).map { String(UnicodeScalar(UInt8($0))) }
        XCTAssertEqual(StillRecord.nextName(after: letters), "AA")
        XCTAssertEqual(StillRecord.nextName(after: letters + ["AA"]), "AB")
    }

    func testStillsAreKeptInOrderAndDamagedFilesSurvive() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try PhotoLibraryStore(root: root)
        XCTAssertEqual(store.stills(), [])
        let later = StillRecord(name: "B", created: Date(timeIntervalSince1970: 20), colors: [[0, 0.5, 1]], edit: Data("b".utf8))
        var first = StillRecord(name: "A", created: Date(timeIntervalSince1970: 10), colors: [], edit: Data("a".utf8))
        try store.save(later)
        try store.save(first)
        let damaged = store.stillsDirectory.appendingPathComponent("x.json")
        try Data("?".utf8).write(to: damaged)
        XCTAssertEqual(store.stills(), [first, later])
        first.name = "K"
        try store.save(first)
        try store.removeStill(later.id)
        XCTAssertEqual(try PhotoLibraryStore(root: root).stills(), [first])
        XCTAssertTrue(FileManager.default.fileExists(atPath: damaged.path))
    }
}
