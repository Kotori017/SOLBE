import Foundation

public enum PhotoSource: Codable, Equatable, Sendable {
    /// An original left where the user keeps it. The bookmark follows moves and renames.
    case file(path: String, bookmark: Data?)
    /// A copy inside the app's own folder (photos added from the Photos app).
    case managed(fileName: String)
}

public struct PhotoRecord: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public var name: String
    public var source: PhotoSource
    public var isEdited = false
    /// Names the saved edit's content; nil for an edit saved before exports were tracked.
    public var editDigest: String?
    /// The edit the last export was made with, "" for none; nil when the photo was never exported.
    public var exportedDigest: String?

    public init(id: UUID = UUID(), name: String, source: PhotoSource) {
        self.id = id
        self.name = name
        self.source = source
    }
}

/// The photo list in the order it was added, and the selected photo.
public struct LibraryIndex: Codable, Equatable, Sendable {
    public static let currentVersion = 1

    public private(set) var version = Self.currentVersion
    public private(set) var photos: [PhotoRecord] = []
    public var selectedID: UUID?

    public init() {}

    public subscript(id: UUID) -> PhotoRecord? {
        photos.first { $0.id == id }
    }

    /// Returns nil when the file is already in the list.
    public mutating func addFile(path: String, bookmark: Data?) -> UUID? {
        let url = URL(fileURLWithPath: path).standardizedFileURL
        guard photo(atPath: url.path) == nil else { return nil }
        let record = PhotoRecord(name: url.lastPathComponent, source: .file(path: url.path, bookmark: bookmark))
        photos.append(record)
        return record.id
    }

    public mutating func addManaged(fileName: String, name: String) -> UUID {
        let record = PhotoRecord(name: name, source: .managed(fileName: fileName))
        photos.append(record)
        return record.id
    }

    public func photo(atPath path: String) -> UUID? {
        let standardized = URL(fileURLWithPath: path).standardizedFileURL.path
        return photos.first {
            if case .file(let existing, _) = $0.source { return existing == standardized }
            return false
        }?.id
    }

    public mutating func relink(_ id: UUID, path: String, bookmark: Data?) {
        guard let i = photos.firstIndex(where: { $0.id == id }) else { return }
        let url = URL(fileURLWithPath: path).standardizedFileURL
        photos[i].name = url.lastPathComponent
        photos[i].source = .file(path: url.path, bookmark: bookmark)
    }

    public mutating func setEdited(_ id: UUID, _ isEdited: Bool) {
        guard let i = photos.firstIndex(where: { $0.id == id }) else { return }
        photos[i].isEdited = isEdited
    }

    /// `digest` names the saved edit, nil when the photo has none any more.
    public mutating func setEdit(_ id: UUID, digest: String?) {
        guard let i = photos.firstIndex(where: { $0.id == id }) else { return }
        photos[i].isEdited = digest != nil
        photos[i].editDigest = digest
    }

    /// `digest` names the edit that was exported, "" for an unedited photo.
    public mutating func setExported(_ id: UUID, digest: String) {
        guard let i = photos.firstIndex(where: { $0.id == id }) else { return }
        photos[i].exportedDigest = digest
        if photos[i].isEdited, photos[i].editDigest == nil { photos[i].editDigest = digest }
    }

    /// Removes the photo from the list. When it was selected, the next photo (or the previous one) is.
    public mutating func remove(_ id: UUID) -> PhotoRecord? {
        guard let i = photos.firstIndex(where: { $0.id == id }) else { return nil }
        let removed = photos.remove(at: i)
        if selectedID == id {
            selectedID = photos.isEmpty ? nil : photos[min(i, photos.count - 1)].id
        }
        return removed
    }

    public func neighbour(of id: UUID?, offset: Int) -> UUID? {
        guard let id, let i = photos.firstIndex(where: { $0.id == id }) else { return photos.first?.id }
        let target = i + offset
        return photos.indices.contains(target) ? photos[target].id : nil
    }
}
