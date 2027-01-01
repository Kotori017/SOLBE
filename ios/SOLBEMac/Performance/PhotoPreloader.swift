import Foundation
import SpektrafilmCore

/// Keeps the photos next to the open one decoded, so stepping through the list does not wait for the file.
@MainActor
final class PhotoPreloader {
    struct Key: Equatable {
        let id: UUID
        let url: URL
        let modified: Date
        let size: Int
        let restored: PhotoEdit?
        let longEdge: Int

        init?(id: UUID, url: URL, restored: PhotoEdit?, longEdge: Int) {
            var fresh = url
            fresh.removeAllCachedResourceValues()
            guard let values = try? fresh.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
                  let modified = values.contentModificationDate, let size = values.fileSize else { return nil }
            self.id = id
            self.url = url
            self.modified = modified
            self.size = size
            self.restored = restored
            self.longEdge = longEdge
        }
    }

    private struct Entry {
        let key: Key
        let task: Task<EditorViewModel.PreparedLoad, Error>
        var isReady = false
    }

    /// One photo ahead on an 8 GB Mac, otherwise both neighbours.
    static let capacity = ProcessInfo.processInfo.physicalMemory > 9_000_000_000 ? 2 : 1

    private var entries: [UUID: Entry] = [:]

    func isReady(_ id: UUID) -> Bool { entries[id]?.isReady == true }

    /// The load for exactly this file and edit, if it was started.
    func prepared(_ key: Key) -> Task<EditorViewModel.PreparedLoad, Error>? {
        guard let entry = entries[key.id], entry.key == key else { return nil }
        return entry.task
    }

    func keep(_ ids: Set<UUID>) {
        for (id, entry) in entries where !ids.contains(id) {
            entry.task.cancel()
            entries[id] = nil
        }
    }

    func prepare(_ key: Key, live: RuntimePhotoParams) async {
        if let entry = entries[key.id], entry.key == key { return }
        entries[key.id]?.task.cancel()
        entries[key.id] = nil
        let params: RuntimePhotoParams
        if let restored = key.restored {
            guard let resolved = try? restored.resolvedParams(live: live) else { return }
            params = resolved
        } else {
            params = EditorViewModel.makeDefaultParams()
        }
        let task = Task.detached(priority: .utility) {
            try EditorViewModel.prepareLoad(
                source: .fileURL(key.url), isSample: false, startParams: params, restored: key.restored,
                bypassFilm: key.restored?.bypassesFilm ?? false, maxLongEdge: key.longEdge
            )
        }
        entries[key.id] = Entry(key: key, task: task)
        let result = await task.result
        guard entries[key.id]?.key == key else { return }
        if case .success = result {
            entries[key.id]?.isReady = true
        } else {
            entries[key.id] = nil
        }
    }
}
