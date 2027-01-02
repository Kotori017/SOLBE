import AppKit
import ImageIO
import Observation
import PhotosUI
import SOLBELibrary
import SpektrafilmCore
import SwiftUI
import UniformTypeIdentifiers

/// Connects the photo list to the editor: opens photos, saves each photo's edit and keeps its undo history.
///
/// `index.selectedID` is what the user picked; `loadedID` is the photo whose pixels and settings the editor
/// holds. They differ while a photo is loading. Edits are only ever saved to `loadedID`.
@MainActor
@Observable
final class LibraryController {
    enum Problem: Equatable { case missing, unreadable }

    let editor: EditorViewModel
    let canvas = CanvasModel()
    let lens = LensSession()
    let scopes = ScopeModel()
    let gallery: StillGallery
    let exports: ExportQueue

    private(set) var index: LibraryIndex
    /// Photos picked with ⌘ and ⇧ besides the open one.
    private(set) var selection = PhotoSelection()
    private(set) var loadedID: UUID?
    private(set) var problems: [UUID: Problem] = [:]
    private(set) var thumbnails: [UUID: CGImage] = [:]
    private(set) var copiedEdit: PhotoEdit?
    /// Photo waiting for the user to confirm its removal.
    var pendingRemoval: UUID?

    private var histories: [UUID: EditHistory<PhotoEdit>] = [:]
    @ObservationIgnored private let store: PhotoLibraryStore
    @ObservationIgnored private var savedEdit: PhotoEdit?
    /// What the loaded photo looks like without any edit, when known.
    @ObservationIgnored private var unedited: PhotoEdit?
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var settleTask: Task<Void, Never>?
    @ObservationIgnored private var indexSaveTask: Task<Void, Never>?
    @ObservationIgnored private var editedThumbnailTask: Task<Void, Never>?
    @ObservationIgnored private var thumbnailRequests: Set<UUID> = []
    @ObservationIgnored private let preloader = PhotoPreloader()
    @ObservationIgnored private var preloadTask: Task<Void, Never>?
    @ObservationIgnored private var travel = 1

    nonisolated static var defaultRoot: URL {
        URL.applicationSupportDirectory.appending(path: "SOLBE Mac Library", directoryHint: .isDirectory)
    }

    init(editor: EditorViewModel, root: URL = LibraryController.defaultRoot, defaults: UserDefaults = .standard) {
        self.editor = editor
        do {
            store = try PhotoLibraryStore(root: root)
        } catch {
            // Without its folder nothing could be saved, so say so and use a temporary one.
            let temporary = FileManager.default.temporaryDirectory.appending(path: "SOLBE Library \(UUID().uuidString)")
            store = (try? PhotoLibraryStore(root: temporary)) ?? { fatalError("No writable folder: \(error)") }()
            editor.errorMessage = String(localized: "Edits cannot be saved: \(error.localizedDescription)")
        }
        gallery = StillGallery(store: store, defaults: defaults)
        exports = ExportQueue(defaults: defaults)
        let (index, recovered) = store.load()
        self.index = index
        if let recovered {
            editor.errorMessage = String(localized: "The photo list could not be read. It was kept as “\(recovered.lastPathComponent)” and a new list was started.")
        }
        exports.willBlockEditing = { [weak self] in self?.flush() }
        exports.didExport = { [weak self] job in self?.didExport(job) }
    }

    // MARK: - State

    /// Nothing can be changed while a photo is exported that needs the whole Mac.
    var isLocked: Bool { exports.blocksEditing || editor.isExporting }
    var selected: PhotoRecord? { index.selectedID.flatMap { index[$0] } }
    /// True when the controls belong to the selected photo and may be used.
    var canEdit: Bool { loadedID != nil && loadedID == index.selectedID && !isLocked }
    var canExport: Bool { canEdit && editor.renderState.hasRenderedImage }
    var canUndo: Bool { canEdit && (loadedID.flatMap { histories[$0]?.canUndo } ?? false) }
    var canRedo: Bool { canEdit && (loadedID.flatMap { histories[$0]?.canRedo } ?? false) }

    func openSelection() {
        if let id = index.selectedID { load(id) }
    }

    // MARK: - Selecting

    func select(_ id: UUID) {
        guard !isLocked, index[id] != nil, index.selectedID != id else { return }
        let positions = [index.selectedID, id].map { id in index.photos.firstIndex { $0.id == id } ?? 0 }
        travel = positions[1] < positions[0] ? -1 : 1
        index.selectedID = id
        selection.reset(to: id)
        saveIndexSoon()
        load(id)
    }

    /// A click in the list: ⌘ adds or removes a photo, ⇧ adds a range, a plain click opens it.
    func click(_ id: UUID, modifiers: NSEvent.ModifierFlags) {
        if modifiers.contains(.command) {
            selection.toggle(id, open: index.selectedID)
        } else if modifiers.contains(.shift) {
            selection.extend(to: id, open: index.selectedID, in: index)
        } else {
            selection.reset(to: id)
            select(id)
        }
    }

    func selectNeighbour(_ offset: Int) {
        if let id = index.neighbour(of: index.selectedID, offset: offset) { select(id) }
    }

    private func load(_ id: UUID) {
        let isBusy = editor.pendingLoadGeneration != nil || loadTask != nil
        loadTask?.cancel()
        loadTask = nil
        preloadTask?.cancel()
        if loadedID == id {
            editor.cancelPendingLoad()
            return
        }
        loadTask = Task { [weak self] in
            // While stepping through photos quickly, only the one the user stops at is decoded.
            if isBusy, self?.preloader.isReady(id) != true { try? await Task.sleep(for: .milliseconds(160)) }
            guard !Task.isCancelled else { return }
            await self?.open(id)
            if !Task.isCancelled { self?.loadTask = nil }
        }
    }

    private func open(_ id: UUID) async {
        guard let record = index[id] else { return }
        guard let url = resolve(record) else {
            problems[id] = .missing
            editor.cancelPendingLoad()
            return
        }
        problems[id] = nil

        let restored = readEdit(for: id)
        editor.previewLongEdge = fittedPreviewLongEdge
        let prepared = preloadKey(id, url: url, restored: restored).flatMap(preloader.prepared)
        let hooks = LoadHooks(
            prepared: prepared,
            willReplace: { [weak self] in self?.flush() },
            didReplace: { [weak self] in self?.didOpen(id, name: record.name, restored: restored) }
        )
        let didLoad = await editor.importFromFileURL(
            url, policy: restored.map(LoadEditPolicy.restore) ?? .defaults, hooks: hooks
        )
        if !didLoad, !Task.isCancelled, index.selectedID == id, loadedID != id {
            problems[id] = .unreadable
        }
        if didLoad { preloadNeighbours(of: id) }
    }

    /// Opens the photos next to this one in the background, the likely next one first.
    private func preloadNeighbours(of id: UUID) {
        preloadTask?.cancel()
        let wanted = [travel, -travel].compactMap { offset -> UUID? in
            let neighbour = index.neighbour(of: id, offset: offset)
            return neighbour == id ? nil : neighbour
        }.prefix(PhotoPreloader.capacity)
        preloadTask = Task { [weak self] in
            self?.preloader.keep(Set(wanted).union([id]))
            for neighbour in wanted {
                // The photo on screen always comes first.
                repeat {
                    try? await Task.sleep(for: .milliseconds(250))
                    guard !Task.isCancelled, let self, self.loadedID == id else { return }
                } while self.map { $0.editor.isRendering || $0.editor.isDecodingRAW || $0.isLocked } ?? false
                    || NSEvent.pressedMouseButtons != 0
                guard let self, let record = self.index[neighbour], let url = self.resolve(record) else { continue }
                let restored: PhotoEdit?
                do {
                    restored = try self.store.edit(for: neighbour).map(PhotoEdit.read)
                } catch {
                    continue // Opening the photo reports it.
                }
                guard let key = self.preloadKey(neighbour, url: url, restored: restored) else { continue }
                await self.preloader.prepare(key, live: self.editor.params)
            }
        }
    }

    func isPreloaded(_ id: UUID) -> Bool { preloader.isReady(id) }

    private func preloadKey(_ id: UUID, url: URL, restored: PhotoEdit?) -> PhotoPreloader.Key? {
        PhotoPreloader.Key(id: id, url: url, restored: restored, longEdge: fittedPreviewLongEdge)
    }

    private func didOpen(_ id: UUID, name: String, restored: PhotoEdit?) {
        lens.close()
        canvas.resetForNewPhoto()
        // Show the new photo's original until its render is ready, never the previous photo.
        editor.renderedUIImage = nil
        editor.exportBaseName = (name as NSString).deletingPathExtension + "_SOLBE"
        loadedID = id
        let edit = editor.captureEdit()
        savedEdit = edit
        unedited = restored == nil ? edit : nil
        if histories[id]?.current != edit { histories[id] = EditHistory(edit) }
        gallery.match(edit)
    }

    private var fittedPreviewLongEdge: Int {
        let size = canvas.viewSize
        let pixels = Int((max(size.width, size.height) * canvas.displayScale).rounded(.up))
        return EditorViewModel.previewLongEdgeBuckets.first { $0 >= pixels } ?? EditorViewModel.maxPreviewLongEdge
    }

    private func readEdit(for id: UUID) -> PhotoEdit? {
        do {
            guard let data = try store.edit(for: id) else { return nil }
            let edit = try PhotoEdit.read(data)
            _ = try edit.resolvedParams(live: editor.params)
            return edit
        } catch {
            store.setAsideEdit(for: id)
            index.setEdit(id, digest: nil)
            saveIndexSoon()
            editor.errorMessage = String(localized: "The saved edit of this photo could not be read, so it was opened without it. The file was kept in the Edits folder.")
            return nil
        }
    }

    // MARK: - Files

    /// Finds the original, following its bookmark when it was moved.
    private func resolve(_ record: PhotoRecord) -> URL? {
        switch record.source {
        case .managed(let fileName):
            let url = store.managedDirectory.appending(path: fileName)
            return FileManager.default.fileExists(atPath: url.path) ? url : nil
        case .file(let path, let bookmark):
            if FileManager.default.fileExists(atPath: path) { return URL(filePath: path) }
            var isStale = false
            guard let bookmark,
                  let url = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting],
                                     bookmarkDataIsStale: &isStale),
                  FileManager.default.fileExists(atPath: url.path) else { return nil }
            index.relink(record.id, path: url.path, bookmark: try? url.bookmarkData())
            saveIndexSoon()
            return url
        }
    }

    func revealInFinder(_ id: UUID) {
        if let record = index[id], let url = resolve(record) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }

    func isOriginalInFinder(_ id: UUID) -> Bool {
        if case .file = index[id]?.source { return true }
        return false
    }

    func locate(_ id: UUID) {
        guard !isLocked, let record = index[id] else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = Self.importTypes
        panel.message = String(localized: "Locate “\(record.name)”")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        index.relink(id, path: url.path, bookmark: try? url.bookmarkData())
        problems[id] = nil
        thumbnails[id] = nil
        saveIndexSoon()
        if index.selectedID == id {
            if loadedID == id { flush(); loadedID = nil }
            load(id)
        }
    }

    static let importTypes: [UTType] = {
        var types: [UTType] = [.rawImage, .image]
        if let dng = UTType("com.adobe.raw-image") { types.insert(dng, at: 0) }
        return types
    }()

    func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.allowedContentTypes = Self.importTypes
        if panel.runModal() == .OK { Task { await add(panel.urls) } }
    }

    /// Adds files and everything inside folders, then opens the first one.
    func add(_ urls: [URL]) async {
        guard !isLocked else { return }
        let files = await Task.detached(priority: .userInitiated) { Self.photoFiles(in: urls) }.value
        guard !files.isEmpty else {
            editor.errorMessage = String(localized: "No photos were found to add.")
            return
        }
        var first: UUID?
        for file in files {
            var id: UUID?
            if Self.isTemporary(file.url) {
                do {
                    id = try addManagedCopy(of: file.url, name: file.url.lastPathComponent)
                } catch {
                    editor.errorMessage = EditorViewModel.userMessage(for: error)
                }
            } else {
                id = index.addFile(path: file.url.path, bookmark: file.bookmark) ?? index.photo(atPath: file.url.path)
            }
            if first == nil { first = id }
        }
        saveIndexSoon()
        if let first { select(first) }
    }

    func addTestChart() {
        guard !isLocked, let url = SpektrafilmResourceLocator.sampleChartURL else { return }
        do {
            let id = try addManagedCopy(of: url, name: String(localized: "Test Chart"))
            saveIndexSoon()
            select(id)
        } catch {
            editor.errorMessage = EditorViewModel.userMessage(for: error)
        }
    }

    func addFromPhotos(_ items: [PhotosPickerItem]) async {
        var first: UUID?
        for item in items {
            do {
                let staged = try await Self.stagedFile(for: item)
                defer { try? FileManager.default.removeItem(at: staged) }
                let number = index.photos.count + 1
                let id = try addManagedCopy(of: staged, name: String(localized: "Photo \(number)"))
                if first == nil { first = id }
            } catch {
                editor.errorMessage = EditorViewModel.userMessage(for: error)
            }
        }
        saveIndexSoon()
        if let first { select(first) }
    }

    private func addManagedCopy(of url: URL, name: String) throws -> UUID {
        let fileName = "\(UUID().uuidString).\(url.pathExtension)"
        try FileManager.default.copyItem(at: url, to: store.managedDirectory.appending(path: fileName))
        return index.addManaged(fileName: fileName, name: name)
    }

    /// Same order as the iPhone import: RAW first, so Photos does not hand over a converted JPEG.
    private static func stagedFile(for item: PhotosPickerItem) async throws -> URL {
        let isRAW = item.supportedContentTypes.contains { $0.conforms(to: .rawImage) }
        if isRAW {
            if let dng = try? await item.loadTransferable(type: DNGFileTransferable.self) { return dng.fileURL }
            if let raw = try? await item.loadTransferable(type: RawImageFileTransferable.self) { return raw.fileURL }
        } else if let identifier = item.itemIdentifier,
                  let raw = await EditorViewModel.fetchPairedRAW(localIdentifier: identifier) {
            return raw
        }
        guard let data = try await item.loadTransferable(type: Data.self) else {
            throw EditorError.photoDataUnavailable
        }
        let ext = item.supportedContentTypes.first?.preferredFilenameExtension ?? "jpg"
        let url = ImportStagingStore.makeStagingURL(extension: ext)
        try data.write(to: url)
        return url
    }

    /// Drops from other apps can point at files that disappear soon.
    private static func isTemporary(_ url: URL) -> Bool {
        let path = url.resolvingSymlinksInPath().path
        let temporary = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path
        return path.hasPrefix(temporary) || path.contains(".photoslibrary/")
    }

    nonisolated private static func photoFiles(in urls: [URL]) -> [(url: URL, bookmark: Data?)] {
        let keys: [URLResourceKey] = [.contentTypeKey, .isDirectoryKey]
        let readable = Set((CGImageSourceCopyTypeIdentifiers() as? [String]) ?? [])
        func isPhoto(_ url: URL) -> Bool {
            guard let type = (try? url.resourceValues(forKeys: Set(keys)))?.contentType else { return false }
            return type.conforms(to: .rawImage)
                || (type.conforms(to: .image) && !type.conforms(to: .pdf) && readable.contains(type.identifier))
        }
        var found: [URL] = []
        for url in urls {
            if (try? url.resourceValues(forKeys: Set(keys)))?.isDirectory == true {
                let files = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys,
                                                           options: [.skipsHiddenFiles, .skipsPackageDescendants])
                let photos = (files?.allObjects as? [URL] ?? []).filter(isPhoto)
                found += photos.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
            } else if isPhoto(url) {
                found.append(url)
            }
        }
        return found.map { ($0, try? $0.bookmarkData()) }
    }

    func remove(_ id: UUID) {
        guard !isLocked else { return }
        settleTask?.cancel()
        let wasSelected = index.selectedID == id
        guard let record = index.remove(id) else { return }
        selection.reset(to: index.selectedID)
        store.removeFiles(for: record)
        histories[id] = nil
        thumbnails[id] = nil
        problems[id] = nil
        if loadedID == id {
            loadedID = nil
            lens.close()
        }
        saveIndexSoon()
        if wasSelected {
            if let next = index.selectedID {
                load(next)
            } else {
                loadTask?.cancel()
                editor.cancelPendingLoad()
            }
        }
    }

    // MARK: - Saving edits

    /// Called whenever a setting changes. One slider drag becomes one undo step.
    func editChanged() {
        guard loadedID != nil else { return }
        settleTask?.cancel()
        settleTask = Task { [weak self] in
            repeat {
                try? await Task.sleep(for: .milliseconds(400))
                if Task.isCancelled { return }
            } while NSEvent.pressedMouseButtons != 0
            self?.flush()
        }
    }

    /// Records and saves the loaded photo's edit now.
    func flush() {
        settleTask?.cancel()
        settleTask = nil
        guard let id = loadedID, index[id] != nil else { return }
        lens.commitPending(to: editor)
        let edit = editor.captureEdit()
        histories[id]?.record(edit)
        guard edit != savedEdit else { return }
        gallery.match(edit)
        do {
            if edit == unedited {
                store.removeEdit(for: id)
                index.setEdit(id, digest: nil)
                thumbnails[id] = nil
            } else {
                try store.saveEdit(try JSONEncoder().encode(edit), for: id)
                index.setEdit(id, digest: ExportQueue.digest(of: edit))
            }
            savedEdit = edit
            saveIndexSoon()
        } catch {
            editor.errorMessage = String(localized: "Edits cannot be saved: \(error.localizedDescription)")
        }
    }

    func undo() {
        guard canEdit, let id = loadedID else { return }
        flush()
        if let edit = histories[id]?.undo() { apply(edit) }
    }

    func redo() {
        guard canEdit, let id = loadedID else { return }
        flush()
        if let edit = histories[id]?.redo() { apply(edit) }
    }

    private func apply(_ edit: PhotoEdit) {
        editor.applyEdit(edit)
        lens.settingsChanged(in: editor)
        flush()
    }

    func copyEdit() {
        guard canEdit else { return }
        flush()
        copiedEdit = editor.captureEdit()
    }

    func pasteEdit() {
        guard canEdit, let copiedEdit else { return }
        flush()
        apply(editor.captureEdit().pasting(copiedEdit))
    }

    // MARK: - Exporting

    func photos(in scope: ExportScope) -> [PhotoRecord] { index.photos(in: scope, selection: selection) }

    /// Queues the photos with the settings they have now.
    func export(_ scope: ExportScope, _ request: ExportRequest) {
        flush()
        exports.add(photos(in: scope).map { record in
            var job = ExportJob(photoID: record.id, name: (record.name as NSString).deletingPathExtension + "_SOLBE",
                                source: resolve(record), request: request)
            if record.id == loadedID {
                job.edit = editor.captureEdit()
                job.ahead = editor.takePreparedExport()
            } else {
                do {
                    job.edit = try store.edit(for: record.id).map(PhotoEdit.read)
                } catch {
                    job.problem = String(localized: "The saved edit could not be read.")
                }
            }
            if record.isEdited, let edit = job.edit { job.digest = record.editDigest ?? ExportQueue.digest(of: edit) }
            // The app's own copy goes away when the photo is removed from the list.
            if case .managed = record.source, let source = job.source {
                let copy = ImportStagingStore.makeStagingURL(extension: source.pathExtension)
                if (try? FileManager.default.copyItem(at: source, to: copy)) != nil {
                    ImportStagingStore.markFresh(copy)
                    job.source = copy
                    job.ownsSource = true
                }
            }
            return job
        })
    }

    /// Exports the open photo and the ones picked with it like the last time, without the sheet.
    /// False when there was no export yet or its folder is gone.
    func exportLikeLastTime() -> Bool {
        guard canExport, let request = exports.lastRequest, request.hasFolder else { return false }
        export(.selected, request)
        return true
    }

    private func didExport(_ job: ExportJob) {
        index.setExported(job.photoID, digest: job.digest)
        saveIndexSoon()
        // The export sheet shows the last export's log.
        editor.lastExportMemorySnapshot = exports.exporter.lastExportMemorySnapshot
        editor.lastExportTelemetryLog = exports.exporter.lastExportTelemetryLog
        editor.lastExportNotice = exports.exporter.lastExportNotice
    }

    /// Finds out once, when nothing else is going on, whether this Mac can export and edit at the same time.
    func diagnoseWhenCalm() {
        guard exports.capability.diagnosis == nil else { return }
        Task { [weak self] in
            repeat {
                try? await Task.sleep(for: .seconds(4))
                guard let self, self.exports.capability.diagnosis == nil else { return }
            } while self.map { $0.editor.isRendering || $0.editor.isDecodingRAW || $0.exports.isActive } ?? true
                || NSEvent.pressedMouseButtons != 0
            await self?.exports.capability.diagnose()
        }
    }

    // MARK: - Stills

    /// Saves the settings of the photo on screen as a new still, or into `id`.
    func saveStill(replacing id: UUID? = nil) async {
        guard canEdit else { return }
        flush()
        do {
            try await gallery.save(editor.captureEdit(), replacing: id)
        } catch {
            editor.errorMessage = String(localized: "The still cannot be saved: \(error.localizedDescription)")
        }
    }

    func applyStill(_ id: UUID) {
        guard canEdit, let still = gallery.edits[id] else { return }
        flush()
        do {
            let edit = editor.captureEdit()
            let changed = try edit.applying(still, items: gallery.items)
            gallery.currentID = id
            if changed != edit { apply(changed) }
        } catch {
            editor.errorMessage = EditorViewModel.userMessage(for: error)
        }
    }

    func setStillItem(_ item: StillItem, _ isOn: Bool) {
        if isOn { gallery.items.insert(item) } else { gallery.items.remove(item) }
        if loadedID != nil { gallery.match(editor.captureEdit()) }
    }

    func changeStill(_ change: (StillGallery) throws -> Void) {
        do {
            try change(gallery)
        } catch {
            editor.errorMessage = String(localized: "The still cannot be saved: \(error.localizedDescription)")
        }
    }

    func reset() {
        guard canEdit else { return }
        flush()
        editor.resetParameters()
        lens.settingsChanged(in: editor)
        unedited = editor.captureEdit()
        flush()
    }

    /// Writes everything that is still pending, before quitting.
    func saveAll() {
        flush()
        indexSaveTask?.cancel()
        saveIndex()
    }

    private func saveIndexSoon() {
        indexSaveTask?.cancel()
        indexSaveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            if !Task.isCancelled { self?.saveIndex() }
        }
    }

    private func saveIndex() {
        do {
            try store.save(index)
        } catch {
            editor.errorMessage = String(localized: "Edits cannot be saved: \(error.localizedDescription)")
        }
    }

    // MARK: - Thumbnails

    func requestThumbnail(_ id: UUID) async {
        guard thumbnails[id] == nil, !thumbnailRequests.contains(id), let record = index[id] else { return }
        thumbnailRequests.insert(id)
        defer { thumbnailRequests.remove(id) }
        let cached = store.thumbnailURL(for: id)
        guard let url = resolve(record) else {
            problems[id] = .missing
            thumbnails[id] = await Self.thumbnailMaker.image(cached: cached, source: nil)
            return
        }
        let image = await Self.thumbnailMaker.image(cached: cached, source: url)
        if index[id] != nil, thumbnails[id] == nil { thumbnails[id] = image }
    }

    /// After an edit has rendered, its preview becomes the thumbnail.
    func previewChanged() {
        editedThumbnailTask?.cancel()
        guard let id = loadedID else { return }
        editedThumbnailTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled, let self, self.loadedID == id, self.index[id]?.isEdited == true,
                  !self.editor.isRendering, !self.editor.isDecodingRAW,
                  let image = self.editor.renderedUIImage?.cgImage else { return }
            let url = self.store.thumbnailURL(for: id)
            let small = await Self.thumbnailMaker.store(image, at: url)
            guard self.index[id]?.isEdited == true else {
                try? FileManager.default.removeItem(at: url)
                return
            }
            self.thumbnails[id] = small ?? self.thumbnails[id]
        }
    }

    private static let thumbnailMaker = ThumbnailMaker()
}

/// Makes thumbnails one at a time so a large folder does not compete with the photo being edited.
private actor ThumbnailMaker {
    private static let longEdge = 400

    func image(cached: URL, source: URL?) -> CGImage? {
        if let image = Self.read(cached) { return image }
        guard let source, let image = Self.read(source) else { return nil }
        Self.write(image, to: cached)
        return image
    }

    func store(_ image: CGImage, at url: URL) -> CGImage? {
        let scale = min(1, CGFloat(Self.longEdge) / CGFloat(max(image.width, image.height)))
        let width = max(1, Int(CGFloat(image.width) * scale)), height = max(1, Int(CGFloat(image.height) * scale))
        guard let space = CGColorSpace(name: CGColorSpace.displayP3),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let small = context.makeImage() else { return nil }
        Self.write(small, to: url)
        return small
    }

    private static func read(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: longEdge,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    private static func write(_ image: CGImage, to url: URL) {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
        else { return }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        CGImageDestinationFinalize(destination)
    }
}
