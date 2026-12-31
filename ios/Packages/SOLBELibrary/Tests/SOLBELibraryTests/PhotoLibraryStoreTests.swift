import Foundation
import XCTest
@testable import SOLBELibrary

final class PhotoLibraryStoreTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testRoundTripKeepsOrderSelectionAndEdits() throws {
        let store = try PhotoLibraryStore(root: root)
        var index = LibraryIndex()
        let a = try XCTUnwrap(index.addFile(path: "/photos/a.dng", bookmark: Data([1])))
        let b = try XCTUnwrap(index.addFile(path: "/photos/b.jpg", bookmark: nil))
        index.selectedID = b
        try store.save(index)
        try store.saveEdit(Data("edit a".utf8), for: a)

        let reopened = try PhotoLibraryStore(root: root)
        let (loaded, recovered) = reopened.load()
        XCTAssertNil(recovered)
        XCTAssertEqual(loaded, index)
        XCTAssertEqual(loaded.photos.map(\.name), ["a.dng", "b.jpg"])
        XCTAssertEqual(try reopened.edit(for: a), Data("edit a".utf8))
        XCTAssertNil(try reopened.edit(for: b))
    }

    func testFirstLaunchIsEmptyWithoutRecovery() throws {
        let (index, recovered) = try PhotoLibraryStore(root: root).load()
        XCTAssertTrue(index.photos.isEmpty)
        XCTAssertNil(recovered)
    }

    func testDamagedIndexIsSetAsideAndEditsSurvive() throws {
        let store = try PhotoLibraryStore(root: root)
        let id = UUID()
        try store.saveEdit(Data("kept".utf8), for: id)
        try Data("{ broken".utf8).write(to: store.indexURL)

        let (index, recovered) = store.load()
        XCTAssertTrue(index.photos.isEmpty)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(recovered)), Data("{ broken".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.indexURL.path))
        XCTAssertEqual(try store.edit(for: id), Data("kept".utf8))
    }

    func testNewerIndexVersionIsSetAsideNotOverwritten() throws {
        let store = try PhotoLibraryStore(root: root)
        try Data(#"{"version":99,"photos":[]}"#.utf8).write(to: store.indexURL)
        XCTAssertNotNil(store.load().recoveredFrom)
    }

    func testSameFileIsAddedOnce() {
        var index = LibraryIndex()
        XCTAssertNotNil(index.addFile(path: "/photos/a.dng", bookmark: nil))
        XCTAssertNil(index.addFile(path: "/photos/x/../a.dng", bookmark: nil))
        XCTAssertEqual(index.photos.count, 1)
    }

    func testRemovingDeletesOnlyThatPhotosFilesAndSelectsNeighbour() throws {
        let store = try PhotoLibraryStore(root: root)
        var index = LibraryIndex()
        let original = root.appendingPathComponent("original.dng")
        try Data("raw".utf8).write(to: original)
        let a = try XCTUnwrap(index.addFile(path: original.path, bookmark: nil))
        let managed = store.managedDirectory.appendingPathComponent("m.heic")
        try Data("copy".utf8).write(to: managed)
        let b = index.addManaged(fileName: "m.heic", name: "写真 1")
        let c = try XCTUnwrap(index.addFile(path: "/c.jpg", bookmark: nil))
        try store.saveEdit(Data("a".utf8), for: a)
        try store.saveEdit(Data("b".utf8), for: b)

        index.selectedID = b
        let removedB = try XCTUnwrap(index.remove(b))
        store.removeFiles(for: removedB)
        XCTAssertEqual(index.selectedID, c)
        XCTAssertFalse(FileManager.default.fileExists(atPath: managed.path))
        XCTAssertNil(try store.edit(for: b))
        XCTAssertEqual(try store.edit(for: a), Data("a".utf8))

        let removedA = try XCTUnwrap(index.remove(a))
        store.removeFiles(for: removedA)
        XCTAssertTrue(FileManager.default.fileExists(atPath: original.path), "originals are never deleted")
        XCTAssertNotNil(index.remove(c))
        XCTAssertNil(index.selectedID)
    }

    func testRelinkKeepsIdentity() throws {
        var index = LibraryIndex()
        let a = try XCTUnwrap(index.addFile(path: "/old/a.dng", bookmark: nil))
        index.relink(a, path: "/new/a2.dng", bookmark: Data([2]))
        XCTAssertEqual(index.photos[0].id, a)
        XCTAssertEqual(index.photos[0].name, "a2.dng")
        XCTAssertEqual(index.photos[0].source, .file(path: "/new/a2.dng", bookmark: Data([2])))
    }

    func testNeighbourStopsAtTheEnds() throws {
        var index = LibraryIndex()
        let a = try XCTUnwrap(index.addFile(path: "/a", bookmark: nil))
        let b = try XCTUnwrap(index.addFile(path: "/b", bookmark: nil))
        XCTAssertEqual(index.neighbour(of: a, offset: 1), b)
        XCTAssertNil(index.neighbour(of: b, offset: 1))
        XCTAssertNil(index.neighbour(of: a, offset: -1))
        XCTAssertEqual(index.neighbour(of: nil, offset: 1), a)
    }
}
