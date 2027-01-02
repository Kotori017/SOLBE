import AppKit
import SpektrafilmCore

/// The Mac's export folder in place of the iPhone share sheet.
enum ExportDestinationPanel {
    /// Starts at the folder used so far.
    @MainActor
    static func chooseFolder(from folder: URL?) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.directoryURL = folder
        panel.prompt = String(localized: "Choose")
        return panel.runModal() == .OK ? panel.url : nil
    }

    /// Moves the photo to `destination` and the depth map, when there is one, next to it. Never replaces a file.
    static func move(_ urls: [URL], to destination: URL) throws {
        guard let photo = urls.first else { return }
        try FileManager.default.moveItem(at: photo, to: destination)
        for extra in urls.dropFirst() {
            let base = destination.deletingPathExtension().lastPathComponent + "_depth"
            let folder = destination.deletingLastPathComponent()
            var target = folder.appendingPathComponent(base).appendingPathExtension(extra.pathExtension)
            var number = 2
            while FileManager.default.fileExists(atPath: target.path) {
                target = folder.appendingPathComponent("\(base)-\(number)").appendingPathExtension(extra.pathExtension)
                number += 1
            }
            try FileManager.default.moveItem(at: extra, to: target)
        }
    }
}
