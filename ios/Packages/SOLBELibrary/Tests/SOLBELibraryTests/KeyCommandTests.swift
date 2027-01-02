import XCTest
@testable import SOLBELibrary

final class KeyCommandTests: XCTestCase {
    private func resolve(_ code: UInt16, _ characters: String, shift: Bool = false,
                         other: Bool = false, editing: Bool = false) -> KeyCommand? {
        KeyCommand.resolve(keyCode: code, characters: characters, shift: shift,
                           hasOtherModifiers: other, isEditingText: editing)
    }

    func testTableFromTheSpec() {
        XCTAssertEqual(resolve(123, "\u{F702}"), .previousPhoto)
        XCTAssertEqual(resolve(124, "\u{F703}"), .nextPhoto)
        XCTAssertEqual(resolve(126, "\u{F700}"), .nudge(direction: 1, isLarge: false))
        XCTAssertEqual(resolve(125, "\u{F701}", shift: true), .nudge(direction: -1, isLarge: true))
        XCTAssertEqual(resolve(48, "\t"), .toggleInspector)
        XCTAssertEqual(resolve(48, "\u{19}", shift: true), .togglePanels)
        XCTAssertEqual(resolve(53, "\u{1B}"), .leavePhotoOnly)
        XCTAssertEqual(resolve(51, "\u{7F}"), .removePhoto)
        XCTAssertEqual(resolve(117, "\u{F728}"), .removePhoto)
        XCTAssertEqual(resolve(116, "\u{F72C}"), .previousPage)
        XCTAssertEqual(resolve(121, "\u{F72D}"), .nextPage)
        XCTAssertEqual(resolve(6, "z"), .toggleZoom)
        XCTAssertEqual(resolve(3, "f"), .togglePhotoOnly)
        XCTAssertEqual(resolve(4, "h"), .toggleHistogram)
    }

    func testOriginalOnUSAndJapaneseKeyboards() {
        XCTAssertEqual(resolve(42, "\\"), .toggleOriginal)
        XCTAssertEqual(resolve(93, "¥"), .toggleOriginal)
        XCTAssertEqual(resolve(93, "ー"), .toggleOriginal)
        XCTAssertNil(resolve(42, "]"), "key 42 is ] on a Japanese keyboard")
    }

    func testLettersWorkWhileKanaInputIsOn() {
        XCTAssertEqual(resolve(6, "つ"), .toggleZoom)
        XCTAssertEqual(resolve(3, "は"), .togglePhotoOnly)
        XCTAssertEqual(resolve(4, "く"), .toggleHistogram)
    }

    func testOtherLatinLayoutsFollowTheLetter() {
        XCTAssertEqual(resolve(13, "z"), .toggleZoom)
        XCTAssertNil(resolve(6, "w"))
    }

    func testNothingFiresWhileTypingOrWithOtherModifiers() {
        for code: UInt16 in [123, 124, 126, 48, 53, 51, 6, 3, 4, 93] {
            XCTAssertNil(resolve(code, "z", editing: true))
            XCTAssertNil(resolve(code, "z", other: true))
        }
    }
}
