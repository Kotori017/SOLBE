import AppKit
import SpektrafilmCore

/// The Mac's save panel in place of the iPhone share sheet.
enum ExportDestinationPanel {
    @MainActor
    static func choose(baseName: String, format: ExportFormat) -> URL? {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [format.utType]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.nameFieldStringValue = "\(baseName).\(format.fileExtension)"
        return panel.runModal() == .OK ? panel.url : nil
    }

    /// For several photos.
    @MainActor
    static func chooseFolder() -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = String(localized: "Export Here")
        return panel.runModal() == .OK ? panel.url : nil
    }

    /// Moves the photo to `destination` and the depth map, when there is one, next to it.
    static func move(_ urls: [URL], to destination: URL) throws {
        guard let photo = urls.first else { return }
        try replace(destination, with: photo)
        for extra in urls.dropFirst() {
            let base = destination.deletingPathExtension().lastPathComponent + "_depth"
            let folder = destination.deletingLastPathComponent()
            var target = folder.appendingPathComponent(base).appendingPathExtension(extra.pathExtension)
            // The save panel only asked about the photo, so never overwrite another depth map.
            var number = 2
            while FileManager.default.fileExists(atPath: target.path) {
                target = folder.appendingPathComponent("\(base)-\(number)").appendingPathExtension(extra.pathExtension)
                number += 1
            }
            try FileManager.default.moveItem(at: extra, to: target)
        }
    }

    /// Writes the new file completely before the old one goes away.
    private static func replace(_ destination: URL, with source: URL) throws {
        let files = FileManager.default
        guard files.fileExists(atPath: destination.path) else {
            try files.moveItem(at: source, to: destination)
            return
        }
        let staging = try files.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                    appropriateFor: destination, create: true)
        defer { try? files.removeItem(at: staging) }
        let staged = staging.appendingPathComponent(destination.lastPathComponent)
        try files.moveItem(at: source, to: staged)
        _ = try files.replaceItemAt(destination, withItemAt: staged)
    }
}
