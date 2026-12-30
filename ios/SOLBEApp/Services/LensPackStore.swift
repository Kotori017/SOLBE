import Foundation
import OpticalBokehKit

/// Lens data (`.lenspack` v3: 96 px PSFs, CoC axis to ±3.0 mm, 3 focus planes, ~160 MiB per lens) is not
/// shipped in the app. Like the Depth Pro 2 model, it is imported once from the Files app as
/// `lenspacks_hc3.aar` through `DepthModelStore.importModel`, and installed into
/// `Application Support/LensPacks`. Until then Lens Studio lists no lenses and offers the import.
/// (The older 64 px v2 packs live in `ios/TestData/LensPacks` for the kit's smoke tests only.)
/// Archives are produced on the Mac with `Scripts/make_model_archive.sh <lenspacks_hc3 folder> <out>`.
enum LensPackStore {
    enum InstallError: LocalizedError {
        case noLensPacks
        case invalidPack(String, String)

        var errorDescription: String? {
            switch self {
            case .noLensPacks:
                return String(localized: "The archive contains no .lenspack lens data.")
            case .invalidPack(let name, let detail):
                return String(localized: "The lens data \(name) is invalid (\(detail)).")
            }
        }
    }

    /// `Application Support/LensPacks` (excluded from backup by the importer).
    static var installedDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("LensPacks", isDirectory: true)
    }

    /// The installed (imported) pack of a lens, if any.
    static func installedPackURL(id: String) -> URL? {
        let url = installedDirectory.appendingPathComponent("\(id).lenspack", isDirectory: true)
        let manifest = url.appendingPathComponent("manifest.json")
        return FileManager.default.fileExists(atPath: manifest.path) ? url : nil
    }

    /// Lens IDs with installed high-resolution data.
    static func installedLensIDs() -> [String] {
        let items = (try? FileManager.default.contentsOfDirectory(at: installedDirectory, includingPropertiesForKeys: nil)) ?? []
        return items
            .filter { $0.pathExtension == "lenspack" }
            .map { $0.deletingPathExtension().lastPathComponent }
            .filter { installedPackURL(id: $0) != nil }
            .sorted()
    }

    /// On-disk size of an installed lens pack (0 if not installed).
    static func installedSize(id: String) -> Int64 {
        guard let url = installedPackURL(id: id) else { return 0 }
        return DepthModelStore.directorySize(at: url)
    }

    /// Deletes an imported lens pack. The caller must drop cached packs (`LensEmulationEngine.reloadLensPacks()`).
    static func delete(id: String) throws {
        let url = installedDirectory.appendingPathComponent("\(id).lenspack", isDirectory: true)
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }

    /// Validates every `.lenspack` found in `extracted` (top level or one folder down) and moves it into
    /// `installedDirectory`, replacing an older install of the same lens.
    static func install(from extracted: URL) throws {
        let fm = FileManager.default
        var packs: [URL] = []
        func scan(_ dir: URL, depth: Int) {
            let children = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
            for child in children {
                if child.pathExtension == "lenspack" {
                    packs.append(child)
                } else if depth > 0, (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                    scan(child, depth: depth - 1)
                }
            }
        }
        scan(extracted, depth: 1)
        guard !packs.isEmpty else { throw InstallError.noLensPacks }

        for pack in packs { try validate(pack) }

        let dest = installedDirectory
        try fm.createDirectory(at: dest, withIntermediateDirectories: true)
        for pack in packs {
            let target = dest.appendingPathComponent(pack.lastPathComponent, isDirectory: true)
            if fm.fileExists(atPath: target.path) {
                _ = try fm.replaceItemAt(target, withItemAt: pack, options: .usingNewMetadataOnly)
            } else {
                try fm.moveItem(at: pack, to: target)
            }
        }
    }

    private static func validate(_ pack: URL) throws {
        let name = pack.lastPathComponent
        let manifestURL = pack.appendingPathComponent("manifest.json")
        guard let data = try? Data(contentsOf: manifestURL) else {
            throw InstallError.invalidPack(name, "missing manifest.json")
        }
        let manifest: LensPackManifest
        do {
            manifest = try JSONDecoder().decode(LensPackManifest.self, from: data)
        } catch {
            throw InstallError.invalidPack(name, error.localizedDescription)
        }
        guard manifest.format == "lenspack", manifest.version >= 2 else {
            throw InstallError.invalidPack(name, "unsupported version \(manifest.version)")
        }
        guard "\(manifest.lens.id).lenspack" == name else {
            throw InstallError.invalidPack(name, "lens id \(manifest.lens.id)")
        }
        let atlasURL = pack.appendingPathComponent(manifest.atlas.file)
        let size = (try? atlasURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? -1
        guard size == manifest.atlas.bytes else {
            throw InstallError.invalidPack(name, "atlas \(size) bytes, expected \(manifest.atlas.bytes)")
        }
    }
}
