import Foundation

/// Reads and writes the photo list and one edit file per photo. Never touches original photos.
public final class PhotoLibraryStore: Sendable {
    public let root: URL
    public var indexURL: URL { root.appendingPathComponent("library.json") }
    public var editsDirectory: URL { root.appendingPathComponent("Edits", isDirectory: true) }
    public var managedDirectory: URL { root.appendingPathComponent("Photos", isDirectory: true) }
    public var thumbnailsDirectory: URL { root.appendingPathComponent("Thumbnails", isDirectory: true) }

    public var stillsDirectory: URL { root.appendingPathComponent("Stills", isDirectory: true) }

    public init(root: URL) throws {
        self.root = root
        for directory in [root, editsDirectory, managedDirectory, thumbnailsDirectory, stillsDirectory] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
    }

    /// An unreadable or newer-format list is renamed, never overwritten; `recoveredFrom` is where it went.
    public func load() -> (index: LibraryIndex, recoveredFrom: URL?) {
        guard FileManager.default.fileExists(atPath: indexURL.path) else { return (LibraryIndex(), nil) }
        if let data = try? Data(contentsOf: indexURL),
           let index = try? JSONDecoder().decode(LibraryIndex.self, from: data),
           index.version <= LibraryIndex.currentVersion {
            return (index, nil)
        }
        let aside = root.appendingPathComponent("library-damaged-\(UUID().uuidString).json")
        try? FileManager.default.moveItem(at: indexURL, to: aside)
        return (LibraryIndex(), aside)
    }

    public func save(_ index: LibraryIndex) throws {
        try JSONEncoder().encode(index).write(to: indexURL, options: .atomic)
    }

    public func editURL(for id: UUID) -> URL {
        editsDirectory.appendingPathComponent("\(id.uuidString).json")
    }

    public func thumbnailURL(for id: UUID) -> URL {
        thumbnailsDirectory.appendingPathComponent("\(id.uuidString).jpg")
    }

    /// nil when the photo has never been edited.
    public func edit(for id: UUID) throws -> Data? {
        let url = editURL(for: id)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try Data(contentsOf: url)
    }

    public func saveEdit(_ data: Data, for id: UUID) throws {
        try data.write(to: editURL(for: id), options: .atomic)
    }

    /// Keeps an edit this version cannot read under another name.
    public func setAsideEdit(for id: UUID) {
        let aside = editsDirectory.appendingPathComponent("\(id.uuidString)-damaged-\(UUID().uuidString).json")
        try? FileManager.default.moveItem(at: editURL(for: id), to: aside)
    }

    public func removeEdit(for id: UUID) {
        try? FileManager.default.removeItem(at: editURL(for: id))
        try? FileManager.default.removeItem(at: thumbnailURL(for: id))
    }

    /// Oldest first. Files that cannot be read are skipped and kept.
    public func stills() -> [StillRecord] {
        let files = (try? FileManager.default.contentsOfDirectory(at: stillsDirectory, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }
            .compactMap { try? JSONDecoder().decode(StillRecord.self, from: Data(contentsOf: $0)) }
            .filter { $0.version <= StillRecord.currentVersion }
            .sorted { ($0.created, $0.id.uuidString) < ($1.created, $1.id.uuidString) }
    }

    public func save(_ still: StillRecord) throws {
        try JSONEncoder().encode(still).write(to: stillURL(still.id), options: .atomic)
    }

    public func removeStill(_ id: UUID) throws {
        try FileManager.default.removeItem(at: stillURL(id))
    }

    private func stillURL(_ id: UUID) -> URL {
        stillsDirectory.appendingPathComponent("\(id.uuidString).json")
    }

    /// Deletes the app's own files for a photo that left the list.
    public func removeFiles(for record: PhotoRecord) {
        removeEdit(for: record.id)
        if case .managed(let fileName) = record.source {
            try? FileManager.default.removeItem(at: managedDirectory.appendingPathComponent(fileName))
        }
    }
}
