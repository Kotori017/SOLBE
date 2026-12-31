import CoreML
import Foundation
import OpticalBokehKit
import UniformTypeIdentifiers

/// Depth Pro 2 Core ML models are not shipped inside the app bundle.
/// Import a .mlmodelc or .mlpackage directly or inside a single .aar.
/// Core ML compiles packages on device before installation in Application Support/CoreMLModels.
///
/// The same route also installs the high-resolution lens data `lenspacks_hc3.aar`:
/// `.lenspack` bundles that replace the bundled 64 px ones (see `LensPackStore`), and the optional LaMa
/// inpainting model `lama_w1.aar` (fills the background hidden behind foreground objects when exporting with a lens).
enum DepthModelStore {
    // MARK: - Progress

    enum ImportProgress: Sendable {
        case waitingForICloud(name: String, downloaded: Int64, total: Int64, elapsed: Int)
        case copying
        case extracting(done: Int64, total: Int64)
        case verifying
        case compiling

        private static let byteCountFormatter: ByteCountFormatter = {
            let fmt = ByteCountFormatter()
            fmt.countStyle = .file
            return fmt
        }()

        var localizedDescription: String {
            let fmt = Self.byteCountFormatter
            switch self {
            case .waitingForICloud(let name, let downloaded, let total, let elapsed):
                if total > 0, downloaded > 0 {
                    return String(localized: "Downloading \(name) from iCloud: \(fmt.string(fromByteCount: downloaded)) of \(fmt.string(fromByteCount: total)) (\(elapsed) s)")
                }
                return String(localized: "Waiting for iCloud to download \(name)… (\(elapsed) s)")
            case .copying:
                return String(localized: "Copying model…")
            case .extracting(let done, let total):
                let percent = total > 0 ? Int(Double(done) / Double(total) * 100) : 0
                return String(localized: "Extracting model… \(percent)%")
            case .verifying:
                return String(localized: "Verifying model…")
            case .compiling:
                return String(localized: "Compiling model…")
            }
        }
    }

    // MARK: - Errors

    enum ImportStep: Sendable {
        case accessing, downloading, copying, extracting, compiling, validating, installing

        var localizedName: String {
            switch self {
            case .accessing: return String(localized: "opening the selected item")
            case .downloading: return String(localized: "downloading from iCloud")
            case .copying: return String(localized: "copying the model")
            case .extracting: return String(localized: "extracting the archive")
            case .compiling: return String(localized: "compiling the model")
            case .validating: return String(localized: "checking the model")
            case .installing: return String(localized: "installing the model")
            }
        }
    }

    enum ImportError: LocalizedError {
        case unrecognizedModel(String)
        case incompleteModel(String)
        case notEnoughSpace(needed: Int64, available: Int64)
        case nothingToImport(String)
        case iCloudDownloadFailed(name: String, detail: String)
        case iCloudDownloadStalled(name: String, downloaded: Int64, total: Int64, minutes: Int)
        case stepFailed(step: ImportStep, detail: String)

        var errorDescription: String? {
            let fmt = ByteCountFormatter()
            fmt.countStyle = .file
            switch self {
            case .unrecognizedModel(let name):
                return String(localized: "\(name) is not a recognized model. Choose depthpro2-s_w1.aar, depthpro2-h_t2_w8.aar, lama_w1.aar, lenspacks_hc3.aar, a .mlpackage, or a .mlmodelc.")
            case .incompleteModel(let detail):
                return String(localized: "The model is incomplete (\(detail)). Import the complete .aar, .mlpackage, or .mlmodelc again.")
            case .notEnoughSpace(let needed, let available):
                return String(localized: "Not enough storage: \(fmt.string(fromByteCount: needed)) needed, \(fmt.string(fromByteCount: available)) available.")
            case .nothingToImport(let name):
                return String(localized: "No Depth Pro 2 model or model archive was found in \(name).")
            case .iCloudDownloadFailed(let name, let detail):
                return String(localized: "iCloud could not download \(name): \(detail)")
            case .iCloudDownloadStalled(let name, let downloaded, let total, let minutes):
                let progress = total > 0
                    ? "\(fmt.string(fromByteCount: downloaded)) / \(fmt.string(fromByteCount: total))"
                    : "?"
                return String(localized: "The iCloud download of \(name) did not complete (no progress for \(minutes) min, \(progress)). Check the network and free storage, keep the app open, and try again.")
            case .stepFailed(let step, let detail):
                return String(localized: "Import failed while \(step.localizedName): \(detail)")
            }
        }
    }

    /// Readable description of any error including the system domain/code and underlying error,
    /// so that a failure on the device can be diagnosed from the alert text alone.
    static func describe(_ error: Error) -> String {
        if error is ImportError || error is ModelArchive.ArchiveError || error is LensPackStore.InstallError {
            return error.localizedDescription
        }
        let ns = error as NSError
        var text = "\(ns.localizedDescription) (\(ns.domain) \(ns.code))"
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError {
            text += " ← \(underlying.localizedDescription) (\(underlying.domain) \(underlying.code))"
        }
        return text
    }

    /// Runs `body`, converting foreign errors into `ImportError.stepFailed` tagged with `step`.
    private static func step<T>(_ step: ImportStep, _ body: () async throws -> T) async throws -> T {
        do {
            return try await body()
        } catch let error as ImportError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw ImportError.stepFailed(step: step, detail: describe(error))
        }
    }

    // MARK: - Locations / types

    /// File types offered in the document picker. `.mlmodelc` / `.mlpackage` are packages on Apple platforms;
    /// `.folder` covers model folders shown as plain folders; `.data` covers `.aar` files whatever type
    /// iOS assigns to them.
    static let importContentTypes: [UTType] = {
        var types: [UTType] = []
        if let t = UTType("com.apple.coreml.mlmodelc") { types.append(t) }
        if let t = UTType("com.apple.coreml.mlpackage") { types.append(t) }
        if let t = UTType(filenameExtension: "aar") { types.append(t) }
        types.append(contentsOf: [.package, .folder, .data])
        return types
    }()

    /// `Application Support/CoreMLModels` (created on demand, excluded from iCloud/iTunes backup).
    static var installedModelsDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("CoreMLModels", isDirectory: true)
    }

    /// What a picked item installs.
    enum ImportTarget: Sendable, Equatable {
        case depthModel(DepthPro2ModelVariant)
        case lensPacks
        /// LaMa inpainting model (`lama_w1.mlmodelc`).
        case inpaintModel
    }

    /// Installed name (without extension) of the LaMa inpainting model.
    static let inpaintModelName = "lama_w1"

    /// The installed LaMa inpainting model, if any.
    static var installedInpaintModelURL: URL? {
        let url = installedModelsDirectory.appendingPathComponent("\(inpaintModelName).mlmodelc", isDirectory: true)
        return FileManager.default.fileExists(atPath: url.appendingPathComponent("model.mil").path) ? url : nil
    }

    static func installedInpaintModelSize() -> Int64 {
        installedInpaintModelURL.map(directorySize(at:)) ?? 0
    }

    static func deleteInpaintModel() throws {
        let url = installedModelsDirectory.appendingPathComponent("\(inpaintModelName).mlmodelc", isDirectory: true)
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }

    static func installedVariants() -> [DepthPro2ModelVariant] {
        return DepthPro2ModelVariant.allCases.filter { $0.resolveURL(in: installedModelsDirectory) != nil }
    }

    /// On-disk size of an installed model (0 if not installed).
    static func installedSize(of variant: DepthPro2ModelVariant) -> Int64 {
        guard let url = variant.resolveURL(in: installedModelsDirectory) else { return 0 }
        return directorySize(at: url)
    }

    /// Deletes an imported model (`.mlmodelc` and any `.mlpackage` of the same variant).
    /// Unload before deletion, then call `LensEmulationEngine.reloadDepthModels()` to invalidate cached depth.
    static func deleteModel(_ variant: DepthPro2ModelVariant) throws {
        let fm = FileManager.default
        for ext in ["mlmodelc", "mlpackage"] {
            let url = installedModelsDirectory.appendingPathComponent("\(variant.rawValue).\(ext)", isDirectory: true)
            if fm.fileExists(atPath: url.path) {
                try fm.removeItem(at: url)
            }
        }
    }

    // MARK: - Import

    private enum Source {
        /// `.mlmodelc` (or a folder holding its contents) or `.mlpackage`.
        case modelDirectory(URL, isPackage: Bool)
        /// Apple Archive (`.aar`).
        case archive(URL)
    }

    /// Imports a picked model or model archive into `installedModelsDirectory`.
    /// Blocking work (iCloud download, copy, extraction) — call off the main actor.
    @discardableResult
    static func importModel(
        from pickedURLs: [URL],
        progress: @escaping @Sendable (ImportProgress) -> Void = { _ in }
    ) async throws -> ImportTarget {
        guard !pickedURLs.isEmpty else { throw ImportError.nothingToImport("—") }
        let fm = FileManager.default
        let scoped = pickedURLs.filter { $0.startAccessingSecurityScopedResource() }
        defer { scoped.forEach { $0.stopAccessingSecurityScopedResource() } }

        let displayName = pickedURLs.count == 1
            ? pickedURLs[0].lastPathComponent
            : "\(pickedURLs[0].lastPathComponent) (+\(pickedURLs.count - 1))"

        // 1. Work out what was picked.
        let (source, target) = try await step(.accessing) { try await resolveSource(pickedURLs, displayName: displayName, progress: progress) }
        let installName: String
        switch target {
        case .depthModel(let v):
            installName = v.rawValue
        case .inpaintModel:
            installName = inpaintModelName
        case .lensPacks:
            guard case .archive = source else { throw ImportError.unrecognizedModel(displayName) }
            installName = ""  // unused
        }

        let destDir = target == .lensPacks ? LensPackStore.installedDirectory : installedModelsDirectory
        try await step(.installing) {
            try fm.createDirectory(at: destDir, withIntermediateDirectories: true)
            var backupValues = URLResourceValues()
            backupValues.isExcludedFromBackup = true
            var mutableDestDir = destDir
            try? mutableDestDir.setResourceValues(backupValues)
        }

        // 2. Free space: the archive (downloaded into the iCloud Drive cache on this device) and the
        //    extracted / copied model coexist until the import finishes. Bytes already local are
        //    already counted by the volume, so only the not-yet-downloaded part of the source is added.
        let needed: Int64
        switch source {
        case .modelDirectory(let url, let isPackage):
            needed = directorySize(at: url) * (isPackage ? 2 : 1)
        case .archive(let url):
            let archiveSize = fileSize(url)
            let pendingDownload = isDownloaded(url) ? 0 : archiveSize
            needed = pendingDownload + archiveSize + archiveSize / 8
        }
        func checkSpace(_ bytes: Int64) throws {
            let required = bytes + (64 << 20)
            if let available = try? destDir.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
                .volumeAvailableCapacityForImportantUsage,
               available > 0, required > available {
                throw ImportError.notEnoughSpace(needed: required, available: available)
            }
        }
        try checkSpace(needed)

        // 3. Make sure iCloud has the data locally (explicit request + wait with progress / stall detection).
        switch source {
        case .modelDirectory(let url, _):
            try await waitForICloudDownloads([(url, nil)], progress: progress)
        case .archive(let url):
            try await waitForICloudDownloads([(url, nil)], progress: progress)
        }

        // Stage inside the destination volume so the final move is an atomic rename and a
        // half-copied model is never visible to `DepthPro2ModelManager`.
        let staging = destDir.appendingPathComponent(".import-\(UUID().uuidString)", isDirectory: true)
        try await step(.installing) { try fm.createDirectory(at: staging, withIntermediateDirectories: true) }
        defer { try? fm.removeItem(at: staging) }

        // 4. Copy / extract into staging.
        let staged: URL
        switch source {
        case .modelDirectory(let url, _):
            progress(.copying)
            let stagedCopy = staging.appendingPathComponent(url.lastPathComponent, isDirectory: true)
            try await step(.copying) { try await coordinatedRead([url]) { urls in
                try FileManager.default.copyItem(at: urls[0], to: stagedCopy)
            } }
            staged = stagedCopy

        case .archive(let url):
            let extracted = staging.appendingPathComponent("extracted", isDirectory: true)
            try await step(.extracting) {
                try fm.createDirectory(at: extracted, withIntermediateDirectories: true)
                progress(.extracting(done: 0, total: 0))
                try await coordinatedRead([url]) { readURLs in
                    try ModelArchive.extract(archive: readURLs[0], into: extracted) { done, total in
                        progress(.extracting(done: done, total: total))
                    }
                }
            }
            if target == .lensPacks {
                progress(.verifying)
                try await step(.installing) { try LensPackStore.install(from: extracted) }
                return target
            }
            staged = try await step(.validating) { try locateModelRoot(in: extracted) }
        }

        let compiled: URL
        if staged.pathExtension.lowercased() == "mlpackage" {
            // The package is now local. Reserve another copy for the compiler output.
            try checkSpace(directorySize(at: staged))
            progress(.compiling)
            compiled = try await step(.compiling) {
                let temporary = try await MLModel.compileModel(at: staged)
                defer { try? fm.removeItem(at: temporary) }
                let result = staging.appendingPathComponent("compiled.mlmodelc", isDirectory: true)
                try fm.moveItem(at: temporary, to: result)
                return result
            }
        } else {
            compiled = staged
        }

        // 5. Validate and atomically install.
        progress(.verifying)
        try await step(.validating) { try validateCompiledModel(at: compiled, requiresResolutions: target != .inpaintModel) }
        let finalURL = destDir.appendingPathComponent("\(installName).mlmodelc", isDirectory: true)
        try await step(.installing) {
            if fm.fileExists(atPath: finalURL.path) {
                _ = try fm.replaceItemAt(finalURL, withItemAt: compiled, options: .usingNewMetadataOnly)
            } else {
                try fm.moveItem(at: compiled, to: finalURL)
            }
        }
        return target
    }

    // MARK: - Source resolution

    private static func resolveSource(
        _ urls: [URL],
        displayName: String,
        progress: @escaping @Sendable (ImportProgress) -> Void
    ) async throws -> (Source, ImportTarget) {
        if urls.count == 1 {
            let url = urls[0]
            let ext = url.pathExtension.lowercased()
            if ext == "mlmodelc" || ext == "mlpackage" {
                return (.modelDirectory(url, isPackage: ext == "mlpackage"), try identifyVariant(name: url.lastPathComponent, modelDirectory: url))
            }
            if ext == "aar" {
                return (.archive(url), try identifyVariant(name: url.lastPathComponent, modelDirectory: nil))
            }
            if isDirectory(url) {
                return try await resolveFolder(url, progress: progress)
            }
        }
        throw ImportError.unrecognizedModel(displayName)
    }

    /// A plain folder: a folder holding an `.aar` / `.mlmodelc`, or `.mlmodelc` contents.
    private static func resolveFolder(
        _ folder: URL,
        progress: @escaping @Sendable (ImportProgress) -> Void
    ) async throws -> (Source, ImportTarget) {
        // Ask iCloud to materialize the folder (listing); the items inside are downloaded later, with progress.
        try? FileManager.default.startDownloadingUbiquitousItem(at: folder)
        let entries = listFolder(folder)
        let names = entries.map(\.name)

        if names.contains("model.mil") || names.contains("coremldata.bin") {
            return (.modelDirectory(folder, isPackage: false), try identifyVariant(name: folder.lastPathComponent, modelDirectory: folder))
        }
        // Prefer .aar > .mlmodelc > .mlpackage, skipping retired packages.
        let importable = { (name: String) -> Bool in
            let lower = name.lowercased()
            return lower.hasPrefix("depthpro2-s") || (lower as NSString).deletingPathExtension == DepthPro2ModelVariant.hugeDual.rawValue
                || lower.hasPrefix("lenspacks")
                || lower.hasPrefix("lama")
        }
        for ext in ["aar", "mlmodelc", "mlpackage"] {
            if let hit = entries.first(where: { importable($0.name) && ($0.name as NSString).pathExtension.lowercased() == ext }) {
                return try await resolveSource([hit.url], displayName: hit.name, progress: progress)
            }
        }
        throw ImportError.nothingToImport(folder.lastPathComponent)
    }

    /// Folder listing with legacy iCloud placeholders (`.name.icloud`) mapped to the real item URL.
    private static func listFolder(_ folder: URL) -> [(url: URL, name: String)] {
        let raw = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [])) ?? []
        var seen = Set<String>()
        var result: [(url: URL, name: String)] = []
        for url in raw {
            let name = normalizedName(url.lastPathComponent)
            if name.hasPrefix(".") || name == "Icon\r" { continue }
            guard seen.insert(name).inserted else { continue }
            result.append((folder.appendingPathComponent(name), name))
        }
        return result.sorted { $0.name < $1.name }
    }

    /// Map an iCloud placeholder to the original filename.
    private static func normalizedName(_ name: String) -> String {
        if name.hasPrefix("."), name.hasSuffix(".icloud") {
            return String(name.dropFirst().dropLast(".icloud".count))
        }
        return name
    }

    private static func identifyVariant(name rawName: String, modelDirectory: URL?) throws -> ImportTarget {
        let name = rawName.lowercased()
        if name.hasPrefix("lenspacks") { return .lensPacks }
        if name.hasPrefix("lama") { return .inpaintModel }
        if name.hasPrefix("depthpro2-s") { return .depthModel(.small) }
        let stem = (name as NSString).deletingPathExtension
        if stem == DepthPro2ModelVariant.hugeDual.rawValue { return .depthModel(.hugeDual) }
        // Renamed model directory: fall back to the model's own description.
        if let modelDirectory,
           let data = try? Data(contentsOf: modelDirectory.appendingPathComponent("metadata.json")),
           let text = String(data: data, encoding: .utf8) {
            if text.contains("depthpro2-s") { return .depthModel(.small) }
            if text.contains(DepthPro2ModelVariant.hugeDual.rawValue) { return .depthModel(.hugeDual) }
        }
        throw ImportError.unrecognizedModel(rawName)
    }

    private static func locateModelRoot(in extracted: URL) throws -> URL {
        let fm = FileManager.default
        if fm.fileExists(atPath: extracted.appendingPathComponent("model.mil").path) {
            return extracted
        }
        if fileSize(extracted.appendingPathComponent("Manifest.json")) > 0,
           isDirectory(extracted.appendingPathComponent("Data")) {
            // Core ML expects the package extension even for archives of the contents alone.
            let package = extracted.appendingPathExtension("mlpackage")
            try fm.moveItem(at: extracted, to: package)
            return package
        }
        let children = try fm.contentsOfDirectory(at: extracted, includingPropertiesForKeys: nil)
        let models = children.filter {
            ["mlmodelc", "mlpackage"].contains($0.pathExtension.lowercased()) && isDirectory($0)
        }
        guard models.count == 1, let model = models.first else {
            throw ImportError.incompleteModel("expected one .mlmodelc or .mlpackage")
        }
        return model
    }

    // MARK: - iCloud download

    /// Explicitly asks iCloud Drive to download every not-yet-local item and waits for it, reporting progress.
    /// Throws a readable error when iCloud reports a download error or nothing moves for too long,
    /// instead of blocking forever inside a coordinated read.
    private static func waitForICloudDownloads(
        _ items: [(url: URL, expectedSize: Int64?)],
        progress: @escaping @Sendable (ImportProgress) -> Void
    ) async throws {
        let statusKeys: Set<URLResourceKey> = [
            .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey, .ubiquitousItemDownloadingErrorKey,
        ]
        func status(_ url: URL) -> URLResourceValues? {
            var fresh = url
            fresh.removeAllCachedResourceValues()
            return try? fresh.resourceValues(forKeys: statusKeys)
        }
        func isLocal(_ values: URLResourceValues?) -> Bool {
            guard let values, values.isUbiquitousItem == true else { return true } // not iCloud: nothing to wait for
            return values.ubiquitousItemDownloadingStatus == .current
        }

        // Logical sizes are known even for not-yet-downloaded (dataless) files.
        let items = items.map { item in (url: item.url, expectedSize: item.expectedSize ?? fileSize(item.url)) }
        var pending = items.filter { !isLocal(status($0.url)) }
        if pending.isEmpty { return }

        func request(_ url: URL) throws {
            do {
                try FileManager.default.startDownloadingUbiquitousItem(at: url)
            } catch {
                throw ImportError.iCloudDownloadFailed(name: url.lastPathComponent, detail: describe(error))
            }
        }
        for item in pending { try request(item.url) }

        let started = Date()
        let stallInterval: TimeInterval = 300
        var lastChange = Date()
        var lastSignature = ""
        var retried = false
        let grandTotal = items.reduce(Int64(0)) { $0 + $1.expectedSize }

        while !pending.isEmpty {
            try await Task.sleep(nanoseconds: 1_000_000_000)

            var stillPending: [(url: URL, expectedSize: Int64)] = []
            for item in pending {
                let values = status(item.url)
                if let error = values?.ubiquitousItemDownloadingError {
                    throw ImportError.iCloudDownloadFailed(name: item.url.lastPathComponent, detail: describe(error))
                }
                if !isLocal(values) { stillPending.append(item) }
            }
            pending = stillPending

            // Progress: completed items count fully; pending ones by allocated bytes where visible.
            var downloaded: Int64 = 0
            for item in items {
                let size = item.expectedSize
                if !pending.contains(where: { $0.url == item.url }) {
                    downloaded += size
                } else {
                    downloaded += min(allocatedSize(item.url), size > 0 ? size : .max)
                }
            }
            let name = pending.first?.url.lastPathComponent ?? items[0].url.lastPathComponent
            let total = grandTotal > 0 ? grandTotal : 0
            progress(.waitingForICloud(name: name, downloaded: total > 0 ? downloaded : 0, total: total,
                                       elapsed: Int(Date().timeIntervalSince(started))))

            let signature = "\(pending.count)|\(downloaded)"
            if signature != lastSignature {
                lastSignature = signature
                lastChange = Date()
                retried = false
            } else if !pending.isEmpty, Date().timeIntervalSince(lastChange) > stallInterval {
                if !retried {
                    // Nudge iCloud once more before giving up.
                    retried = true
                    lastChange = Date()
                    for item in pending { try? FileManager.default.startDownloadingUbiquitousItem(at: item.url) }
                } else {
                    throw ImportError.iCloudDownloadStalled(
                        name: name, downloaded: downloaded, total: total,
                        minutes: Int(stallInterval * 2 / 60))
                }
            }
        }
    }

    // MARK: - Helpers

    /// Coordinated read of several items; `body` runs synchronously with the URLs to read from.
    @discardableResult
    private static func coordinatedRead<T>(_ urls: [URL], _ body: @escaping ([URL]) throws -> T) async throws -> T {
        let intents = urls.map { NSFileAccessIntent.readingIntent(with: $0, options: []) }
        let queue = OperationQueue()
        queue.qualityOfService = .userInitiated
        return try await withCheckedThrowingContinuation { continuation in
            NSFileCoordinator().coordinate(with: intents, queue: queue) { error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                do {
                    continuation.resume(returning: try body(intents.map(\.url)))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private static func validateCompiledModel(at url: URL, requiresResolutions: Bool) throws {
        let fm = FileManager.default
        for required in ["model.mil", "coremldata.bin", "weights/weight.bin"] {
            let fileURL = url.appendingPathComponent(required)
            guard let size = (try? fm.attributesOfItem(atPath: fileURL.path))?[.size] as? NSNumber,
                  size.int64Value > 0 else {
                throw ImportError.incompleteModel("missing \(required)")
            }
        }
        // On-device compilation writes no metadata.json, so read the function names from the program itself.
        guard try !requiresResolutions
            || Data(contentsOf: url.appendingPathComponent("model.mil"), options: .mappedIfSafe)
                .range(of: Data("func res_".utf8)) != nil else {
            throw ImportError.incompleteModel("no res_<W>x<H> functions")
        }
    }

    /// `true` unless the item is in iCloud and its current version is not on this device.
    private static func isDownloaded(_ url: URL) -> Bool {
        var fresh = url
        fresh.removeAllCachedResourceValues()
        guard let values = try? fresh.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]),
              values.isUbiquitousItem == true else { return true }
        return values.ubiquitousItemDownloadingStatus == .current
    }

    private static func isDirectory(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }

    private static func fileSize(_ url: URL) -> Int64 {
        Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }

    /// Bytes actually present on disk (grows while iCloud downloads, where the provider exposes it).
    private static func allocatedSize(_ url: URL) -> Int64 {
        var fresh = url
        fresh.removeAllCachedResourceValues()
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey]
        guard let values = try? fresh.resourceValues(forKeys: keys) else { return 0 }
        return Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? 0)
    }

    static func directorySize(at url: URL) -> Int64 {
        guard let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]
        ) else { return 0 }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            if values?.isRegularFile == true {
                total += Int64(values?.fileSize ?? 0)
            }
        }
        return total
    }
}
