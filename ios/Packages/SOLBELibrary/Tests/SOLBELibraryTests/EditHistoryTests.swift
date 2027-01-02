import XCTest
@testable import SOLBELibrary

final class EditHistoryTests: XCTestCase {
    func testUndoRedo() {
        var history = EditHistory(0)
        XCTAssertNil(history.undo())
        history.record(1)
        history.record(2)
        XCTAssertEqual(history.undo(), 1)
        XCTAssertEqual(history.undo(), 0)
        XCTAssertFalse(history.canUndo)
        XCTAssertEqual(history.redo(), 1)
        XCTAssertEqual(history.current, 1)
    }

    func testRecordingTheSameStateDoesNothing() {
        var history = EditHistory(5)
        history.record(5)
        XCTAssertFalse(history.canUndo)
    }

    func testNewEditClearsRedo() {
        var history = EditHistory(0)
        history.record(1)
        _ = history.undo()
        history.record(9)
        XCTAssertFalse(history.canRedo)
        XCTAssertEqual(history.undo(), 0)
    }

    func testKeepsOneHundredSteps() {
        var history = EditHistory(0)
        for value in 1...150 { history.record(value) }
        var steps = 0
        while history.undo() != nil { steps += 1 }
        XCTAssertEqual(steps, 100)
        XCTAssertEqual(history.current, 50)
    }
}
