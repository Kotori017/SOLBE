import Foundation

/// The photos picked in the list besides the open one.
public struct PhotoSelection: Equatable, Sendable {
    public private(set) var picked: Set<UUID> = []
    /// Where a ⇧-click starts from.
    private var anchor: UUID?

    public init() {}

    /// A plain click or opening a photo.
    public mutating func reset(to id: UUID?) {
        picked = []
        anchor = id
    }

    /// ⌘-click. The open photo always stays selected.
    public mutating func toggle(_ id: UUID, open: UUID?) {
        anchor = id
        guard id != open else { return }
        if picked.remove(id) == nil { picked.insert(id) }
    }

    /// ⇧-click: everything from the last clicked photo to this one.
    public mutating func extend(to id: UUID, open: UUID?, in index: LibraryIndex) {
        let ids = index.photos.map(\.id)
        guard let end = ids.firstIndex(of: id),
              let start = (anchor ?? open).flatMap({ ids.firstIndex(of: $0) }) ?? open.flatMap({ ids.firstIndex(of: $0) })
        else { return }
        picked.formUnion(ids[min(start, end)...max(start, end)])
        if let open { picked.remove(open) }
    }

    public func contains(_ id: UUID, open: UUID?) -> Bool { id == open || picked.contains(id) }
}

/// Which photos an export is for.
public enum ExportScope: String, CaseIterable, Sendable {
    case open, selected, changed, edited, all
}

extension PhotoRecord {
    /// Its look differs from what was last exported.
    public var hasChangedSinceExport: Bool {
        guard let exportedDigest else { return isEdited }
        let current: String? = isEdited ? editDigest : ""
        return exportedDigest != current
    }
}

extension LibraryIndex {
    /// In the order of the list.
    public func photos(in scope: ExportScope, selection: PhotoSelection) -> [PhotoRecord] {
        photos.filter { photo in
            switch scope {
            case .open: return photo.id == selectedID
            case .selected: return selection.contains(photo.id, open: selectedID)
            case .changed: return photo.hasChangedSinceExport
            case .edited: return photo.isEdited
            case .all: return true
            }
        }
    }
}

public enum ExportNaming {
    /// `name.ext`, or `name-2.ext` and so on when that is taken.
    public static func freeURL(in folder: URL, name: String, extension ext: String, isTaken: (URL) -> Bool) -> URL {
        var url = folder.appendingPathComponent("\(name).\(ext)")
        var number = 2
        while isTaken(url) {
            url = folder.appendingPathComponent("\(name)-\(number).\(ext)")
            number += 1
        }
        return url
    }
}
