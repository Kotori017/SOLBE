import XCTest
@testable import SOLBELibrary

final class ExportScopeTests: XCTestCase {
    private func makeIndex(_ count: Int) -> (LibraryIndex, [UUID]) {
        var index = LibraryIndex()
        let ids = (0..<count).map { index.addManaged(fileName: "\($0)", name: "\($0)") }
        return (index, ids)
    }

    func testClicksSelectPhotos() {
        let (index, ids) = makeIndex(6)
        var selection = PhotoSelection()
        selection.reset(to: ids[1])
        selection.toggle(ids[3], open: ids[1])
        XCTAssertEqual(selection.picked, [ids[3]])
        selection.extend(to: ids[5], open: ids[1], in: index)
        XCTAssertEqual(selection.picked, [ids[3], ids[4], ids[5]])
        selection.toggle(ids[4], open: ids[1])
        selection.toggle(ids[1], open: ids[1])
        XCTAssertEqual(selection.picked, [ids[3], ids[5]])
        XCTAssertTrue(selection.contains(ids[1], open: ids[1]), "the open photo stays selected")
        selection.extend(to: ids[0], open: ids[1], in: index)
        XCTAssertTrue(selection.picked.contains(ids[0]))
        XCTAssertFalse(selection.picked.contains(ids[1]))
        selection.reset(to: ids[2])
        XCTAssertTrue(selection.picked.isEmpty)
    }

    func testScopes() {
        var (index, ids) = makeIndex(4)
        index.selectedID = ids[2]
        var selection = PhotoSelection()
        selection.toggle(ids[0], open: ids[2])
        index.setEdit(ids[1], digest: "a")
        func list(_ scope: ExportScope) -> [UUID] { index.photos(in: scope, selection: selection).map(\.id) }
        XCTAssertEqual(list(.open), [ids[2]])
        XCTAssertEqual(list(.selected), [ids[0], ids[2]])
        XCTAssertEqual(list(.edited), [ids[1]])
        XCTAssertEqual(list(.all), ids)
        XCTAssertEqual(list(.changed), [ids[1]])
    }

    func testChangedSinceExport() {
        var (index, ids) = makeIndex(1)
        let id = ids[0]
        func changed() -> Bool { index[id]!.hasChangedSinceExport }
        XCTAssertFalse(changed())
        index.setExported(id, digest: "")
        XCTAssertFalse(changed())
        index.setEdit(id, digest: "a")
        XCTAssertTrue(changed())
        index.setExported(id, digest: "a")
        XCTAssertFalse(changed())
        index.setEdit(id, digest: "b")
        XCTAssertTrue(changed())
        index.setEdit(id, digest: "a")
        XCTAssertFalse(changed(), "undoing the change makes it exported again")
        index.setEdit(id, digest: nil)
        XCTAssertTrue(changed(), "a reset photo no longer looks like its export")
    }

    func testPhotosEditedBeforeExportsWereTracked() throws {
        var (index, ids) = makeIndex(1)
        index.setEdited(ids[0], true)
        XCTAssertTrue(index[ids[0]]!.hasChangedSinceExport)
        index.setExported(ids[0], digest: "a")
        XCTAssertFalse(index[ids[0]]!.hasChangedSinceExport)
        let old = #"{"version":1,"photos":[{"id":"\#(UUID().uuidString)","name":"x","source":{"managed":{"fileName":"x"}},"isEdited":true}]}"#
        let read = try JSONDecoder().decode(LibraryIndex.self, from: Data(old.utf8))
        XCTAssertNil(read.photos[0].exportedDigest)
        XCTAssertTrue(read.photos[0].isEdited)
    }

    func testNamesAreNeverReused() {
        let folder = URL(fileURLWithPath: "/x")
        let taken: Set<String> = ["a.jpg", "a-2.jpg"]
        func name(_ name: String) -> String {
            ExportNaming.freeURL(in: folder, name: name, extension: "jpg") { taken.contains($0.lastPathComponent) }.lastPathComponent
        }
        XCTAssertEqual(name("a"), "a-3.jpg")
        XCTAssertEqual(name("b"), "b.jpg")
    }

    func testPolicy() {
        let good = ExportDiagnosis(picturesPerSecond: 20, hasEnoughMemory: true)
        let slow = ExportDiagnosis(picturesPerSecond: 8, hasEnoughMemory: true)
        let small = ExportDiagnosis(picturesPerSecond: 20, hasEnoughMemory: false)
        func allows(_ mode: BackgroundExportMode, _ diagnosis: ExportDiagnosis?, _ fits: Bool = true) -> Bool {
            BackgroundExportPolicy.allowsEditing(mode, diagnosis: diagnosis, photoFitsMemory: fits)
        }
        XCTAssertTrue(allows(.automatic, good))
        XCTAssertFalse(allows(.automatic, good, false))
        XCTAssertFalse(allows(.automatic, slow))
        XCTAssertFalse(allows(.automatic, small))
        XCTAssertFalse(allows(.automatic, nil))
        XCTAssertTrue(allows(.always, slow, false))
        XCTAssertFalse(allows(.never, good))
        func warns(_ mode: BackgroundExportMode, _ diagnosis: ExportDiagnosis?, _ short: Bool = false) -> Bool {
            BackgroundExportPolicy.warns(mode, diagnosis: diagnosis, isShortOfMemory: short)
        }
        XCTAssertFalse(warns(.always, good))
        XCTAssertTrue(warns(.always, good, true))
        XCTAssertTrue(warns(.always, slow))
        XCTAssertTrue(warns(.always, small))
        XCTAssertFalse(warns(.automatic, slow))
        XCTAssertFalse(warns(.never, slow))
    }
}
