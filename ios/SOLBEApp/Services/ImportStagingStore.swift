import Foundation
import SpektrafilmCore

internal enum ImportStagingStore {
    private static let exportFilenameFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        return formatter
    }()

    static func stagingDirectoryURL() -> URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = caches.appendingPathComponent("SpektrafilmImports", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    static func exportDirectoryURL() -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SpektrafilmExports", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    static func makeExportFileURL(format: ExportFormat) -> URL {
        let filename = "SOLBE_\(exportFilenameFormatter.string(from: Date())).\(format.fileExtension)"
        return exportDirectoryURL().appendingPathComponent(filename)
    }

    /// Removes all exported files written for sharing.
    static func purgeExports() {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: exportDirectoryURL(),
            includingPropertiesForKeys: nil
        ) else {
            return
        }
        for url in urls {
            try? fm.removeItem(at: url)
        }
    }

    static func makeStagingURL(extension ext: String) -> URL {
        stagingDirectoryURL().appendingPathComponent("\(UUID().uuidString).\(ext)")
    }

    /// `copyItem` keeps the source's modification date, so a copy of a days-old photo would look stale
    /// to `purgeStaleStagedImports` (which runs at launch, possibly while that copy is being imported).
    /// Stamp staged copies with the time they were staged.
    static func markFresh(_ url: URL) {
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
    }

    static func purgeStaleStagedImports(olderThan maxAge: TimeInterval) {
        let fm = FileManager.default
        let dir = stagingDirectoryURL()
        guard let urls = try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.contentModificationDateKey, .creationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }
        let cutoff = Date().addingTimeInterval(-maxAge)
        for url in urls {
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .creationDateKey])
            let timestamp = values?.contentModificationDate ?? values?.creationDate ?? Date.distantPast
            if timestamp < cutoff {
                try? fm.removeItem(at: url)
            }
        }
    }
}
