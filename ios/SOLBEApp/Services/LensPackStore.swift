import Foundation
import OpticalBokehKit

/// Lens data (`.lenspack` v3: 96 px PSFs, CoC axis to ±3.0 mm, 3 focus planes, ~160 MiB per lens) is not
/// shipped in the app. Like the Depth Pro 2 model, it is imported once from the Files app as
/// `lenspacks*.aar` through `DepthModelStore.importModel`, and installed into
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

        for pack in packs { _ = try validate(pack) }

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

    static func validate(_ pack: URL) throws -> LensPackManifest {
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
        guard manifest.format == "lenspack", (2...3).contains(manifest.version) else {
            throw InstallError.invalidPack(name, "unsupported version \(manifest.version)")
        }
        guard "\(manifest.lens.id).lenspack" == name else {
            throw InstallError.invalidPack(name, "lens id \(manifest.lens.id)")
        }
        let lens = manifest.lens
        let atlas = manifest.atlas
        guard lens.id.range(of: #"^[A-Za-z0-9][A-Za-z0-9_-]{0,95}\z"#, options: .regularExpression) != nil,
              !lens.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              [lens.focalLengthMM, lens.nominalFocalLengthMM, lens.maxFNumber, lens.nominalFNumber,
               lens.imageCircleRadiusMM, lens.minFocusDistanceM, lens.bflMM].allSatisfy({ $0.isFinite && $0 > 0 }),
              Int(exactly: lens.focalLengthMM.rounded()) != nil,
              lens.entrancePupilZMM.isFinite, lens.exitPupilZRelLastMM.isFinite, lens.apertureBlades >= 3,
              atlas.file == "psf_atlas.bin", atlas.dtype == "float16", atlas.metalPixelFormat == "rgba16Float",
              let focus = atlas.focusDistancesM else {
            throw InstallError.invalidPack(name, "lens / atlas")
        }
        let stops = atlas.fNumbers
        let coc = atlas.defocusCoCRadiusMM
        let field = atlas.fieldHeightsNorm
        let axes = [focus, stops, coc, field]
        guard axes.allSatisfy({ axis in
            !axis.isEmpty && axis.allSatisfy({ $0.isFinite }) &&
                zip(axis, axis.dropFirst()).allSatisfy({ $0.0 < $0.1 })
        }), focus[0] > 0, stops[0] == lens.maxFNumber,
            stops.allSatisfy({ Int(exactly: (Double($0) * 100).rounded()) != nil }),
            let firstCoC = coc.first, let lastCoC = coc.last, firstCoC < 0, lastCoC > 0, coc.contains(0),
            field.first == 0, field.last == 1,
            atlas.shape.count == 7, Array(atlas.shape.prefix(4)) == axes.map(\.count),
            atlas.shape[4] == atlas.shape[5], (1...16384).contains(atlas.shape[4]), atlas.shape[6] == 4 else {
            throw InstallError.invalidPack(name, "atlas axes / shape")
        }
        var bytes = 2
        for dimension in atlas.shape {
            guard dimension <= Int.max / bytes else { throw InstallError.invalidPack(name, "atlas size") }
            bytes *= dimension
        }
        guard bytes == atlas.bytes, focus.count * min(2, stops.count) * coc.count * field.count <= 2048 else {
            throw InstallError.invalidPack(name, "atlas bytes / slices")
        }
        func validSlices(_ values: [[[[Float]]]]?, positive: Bool) -> Bool {
            guard let values, values.count == focus.count else { return false }
            for plane in values {
                guard plane.count == stops.count else { return false }
                for aperture in plane {
                    guard aperture.count == coc.count else { return false }
                    for row in aperture {
                        guard row.count == field.count,
                              row.allSatisfy({ $0.isFinite && (positive ? $0 > 0 : $0 >= 0) }) else { return false }
                    }
                }
            }
            return true
        }
        guard validSlices(manifest.sliceHalfExtentV2, positive: true),
              validSlices(manifest.sliceRelativeFluxV2, positive: false) else {
            throw InstallError.invalidPack(name, "slice_half_extent_mm / slice_relative_flux")
        }
        if let optics = manifest.opticalCharacter {
            guard optics.transmissionRGBP3.count == 3, optics.transmissionRGBP3.allSatisfy({ $0.isFinite }),
                  optics.distortionLUTRadialScale.allSatisfy({ $0.isFinite }) else {
                throw InstallError.invalidPack(name, "optical_character")
            }
        }
        let atlasURL = pack.appendingPathComponent(atlas.file)
        let size = (try? atlasURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? -1
        guard size == manifest.atlas.bytes else {
            throw InstallError.invalidPack(name, "atlas \(size) bytes, expected \(manifest.atlas.bytes)")
        }
        return manifest
    }
}
