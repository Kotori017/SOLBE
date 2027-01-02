#if DEBUG
import AppKit
import ImageIO
import SOLBELibrary
import SpektrafilmCore
import SwiftUI
import UniformTypeIdentifiers

/// `SOLBE --smoke-test <folder>`: drives the real window with generated photos, writes pictures of the
/// window and a log to the folder, then exits with 0 when every check passed. Used by CI.
@MainActor
enum SmokeTest {
    nonisolated static let folder: URL? = {
        let arguments = CommandLine.arguments
        guard let i = arguments.firstIndex(of: "--smoke-test"), arguments.indices.contains(i + 1) else { return nil }
        return URL(filePath: arguments[i + 1], directoryHint: .isDirectory)
    }()

    private struct Failure: Error, CustomStringConvertible { let description: String }
    private static var log = ""
    /// Starts empty every time, so the run does not depend on the last one.
    static let defaults: UserDefaults = {
        let name = "SOLBESmokeTest"
        UserDefaults.standard.removePersistentDomain(forName: name)
        return UserDefaults(suiteName: name) ?? .standard
    }()

    static func run(library: LibraryController, workspace: Workspace) {
        Task {
            var code: Int32 = 0
            do {
                try await steps(library: library, workspace: workspace)
                note("ALL PASSED")
            } catch {
                note("FAILED: \(error)")
                if let message = library.editor.errorMessage { note("editor error: \(message)") }
                library.editor.errorMessage = nil
                try? await Task.sleep(for: .seconds(1))
                snapshot("failure", workspace: workspace)
                code = 1
            }
            try? log.write(to: folder!.appending(path: "log.txt"), atomically: true, encoding: .utf8)
            exit(code)
        }
    }

    private static func steps(library: LibraryController, workspace: Workspace) async throws {
        let editor = library.editor, canvas = library.canvas
        workspace.showsPalette = true
        workspace.showsFilmstrip = true
        workspace.open(.film)
        editor.showHistogram = true
        try await wait("window") { workspace.window != nil && canvas.viewSize.width > 0 }
        workspace.window?.setContentSize(NSSize(width: 1440, height: 860))
        try await Task.sleep(for: .seconds(1))
        snapshot("1-empty", workspace: workspace)

        let photos = folder!.appending(path: "Photos", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
        for number in 1...3 { try writePhoto(number, to: photos.appending(path: "IMG_000\(number).jpg")) }
        let before = try Data(contentsOf: photos.appending(path: "IMG_0001.jpg"))

        await library.add([photos])
        let ids = library.index.photos.map(\.id)
        try check(ids.count == 3, "folder adds three photos")
        try await loaded(ids[0], library)
        await library.add([photos])
        try check(library.index.photos.count == 3, "the same files are not added twice")

        // Edit, undo, redo
        let start = editor.captureEdit()
        editor.params.enlarger.printExposure *= 1.5
        library.flush()
        let edited = editor.captureEdit()
        try check(edited != start && library.canUndo, "an edit can be undone")
        library.undo()
        try check(editor.captureEdit() == start && library.canRedo, "undo restores the settings")
        try check(library.index[ids[0]]?.isEdited == false, "undoing everything leaves the photo unedited")
        library.redo()
        try check(editor.captureEdit() == edited, "redo restores the edit")
        try await rendered(library)
        snapshot("2-film", workspace: workspace)

        // A second photo starts from the defaults; the first keeps its edit.
        library.select(ids[1])
        try await loaded(ids[1], library)
        try check(editor.captureEdit() != edited && library.index[ids[1]]?.isEdited == false, "a new photo starts unedited")
        library.select(ids[0])
        try await loaded(ids[0], library)
        try check(editor.captureEdit() == edited, "coming back restores the edit")

        // Copy and paste
        library.copyEdit()
        library.select(ids[2])
        try await loaded(ids[2], library)
        editor.setProRAWExposureEV(0.7)
        library.flush()
        library.pasteEdit()
        try check(editor.params.enlarger.printExposure == 1.5 * EditorViewModel.makeDefaultParams().enlarger.printExposure,
                  "paste carries film settings")
        try check(abs(editor.proRAWParams.exposureEV - 0.7) < 1e-9, "paste keeps the photo's own exposure")

        try await stills(library, workspace, ids: ids)

        // Fast switching ends on the last photo, and nothing leaks into the others.
        for id in [ids[0], ids[1], ids[2], ids[1], ids[0], ids[1]] {
            library.select(id)
            try await Task.sleep(for: .milliseconds(40))
        }
        try await loaded(ids[1], library)
        library.flush()
        try check(library.index[ids[1]]?.isEdited == false, "fast switching does not edit photos")

        // Relaunch: a second controller reads the same folder.
        library.saveAll()
        let reopened = PhotoReload.edits(root: folder!.appending(path: "Library"), ids: ids)
        try check(reopened[0] == edited && reopened[1] == nil && reopened[2] != nil, "edits are on disk")

        // Edits saved before SOLBE 1.0.5 keep their automatic levels.
        let migrated = try PhotoEdit.read(version1Scan(of: editor)).resolvedParams(live: editor.params).scanner
        try check(migrated.autoLevels && migrated.whiteLevelShift == nil && migrated.blackLevelShift == 0,
                  "an edit from version 1 keeps its levels")

        try await following(library)
        try await preloaded(ids, library)

        // Zoom
        canvas.toggleActualSize(editor: editor)
        try check(canvas.percent == 100, "100% shows one photo pixel per screen pixel")
        try await Task.sleep(for: .seconds(1))
        try await rendered(library)
        snapshot("3-zoom", workspace: workspace)
        canvas.setZoom(1, editor: editor)

        // Panels
        workspace.open(.lens)
        try await Task.sleep(for: .seconds(1))
        snapshot("4-lens", workspace: workspace)
        for group in PaletteGroup.allCases { try await pages(group, workspace) }
        try check(workspace.pager.page == 0, "after the last page comes the first")
        workspace.pager.opensExpert = true
        for group in PaletteGroup.allCases { try await pages(group, workspace, name: "expert-\(group.rawValue)") }
        workspace.pager.opensExpert = false
        workspace.open(.print)
        try await Task.sleep(for: .milliseconds(600))
        try check(workspace.pager.count > 1, "print has more than one page")
        try await turnWheel(library, workspace)
        editor.params.setDigitalScan(true)
        try await rendered(library)
        try await pages(.scanner, workspace, name: "scan")
        library.flush()
        library.undo()
        workspace.togglePanels()
        try await Task.sleep(for: .milliseconds(700))
        snapshot("6-photo-only", workspace: workspace)
        workspace.togglePalette()
        try check(workspace.showsPanels && workspace.showsPalette, "Tab brings the hidden panels back")
        workspace.togglePalette()
        try await Task.sleep(for: .milliseconds(700))
        snapshot("6-palette-hidden", workspace: workspace)
        try check(!workspace.showsPalette && !workspace.isShowing(.scanner), "the palette can be hidden")

        // Sliders: the knob comes to the pointer, then follows it finely or quickly
        workspace.open(.scanner)
        try await Task.sleep(for: .milliseconds(700))
        PointerScrubView.movesPointer = false
        guard let slider = scrubViews(in: workspace.window?.contentView).first(where: { $0.isScrubEnabled && $0.onNudge != nil })
        else { throw Failure(description: "no slider is on screen") }
        let track = slider.bounds.height - 13, unscrubbed = editor.captureEdit()
        slider.press(at: CGPoint(x: slider.bounds.width * 0.6, y: track))
        slider.finish()
        try await Task.sleep(for: .milliseconds(300))
        try check(editor.captureEdit() != unscrubbed, "pressing a slider changes its value")
        try check(abs(slider.knob(slider.bounds).x - slider.bounds.width * 0.6) < 3, "the knob comes to the pointer")
        func travel(_ step: CGFloat, _ events: Int) async throws -> CGFloat {
            slider.press(at: CGPoint(x: slider.bounds.width * 0.3, y: track))
            slider.finish()
            try await Task.sleep(for: .milliseconds(200))
            let start = slider.knob(slider.bounds).x
            slider.press(at: CGPoint(x: start, y: track))
            for event in 0..<events { slider.drag(dx: step, dy: 0, time: Double(event) / 120) }
            slider.finish()
            try await Task.sleep(for: .milliseconds(200))
            return slider.knob(slider.bounds).x - start
        }
        let slow = try await travel(0.5, 120), fast = try await travel(60, 1)
        note("60 points move the knob by \(slow) slowly and \(fast) quickly")
        try check(slow > 0.3 && slow < 1 && fast > 3 * slow && fast <= 6, "a slow drag is fine and a fast one goes further")
        library.flush()
        library.undo()

        // Scopes
        workspace.open(.film)
        canvas.pointer = CGPoint(x: 0.5, y: 0.4)
        try check(workspace.scopes.map(\.options.kind) == [.histogram, .vectorscope], "two scopes at first")
        workspace.scopes[0].options.kind = .parade
        workspace.scopes[1].options.zooms2x = true
        workspace.scopes[1].options.showsExtents = true
        try await measured(library, workspace)
        let chroma = Scopes.chroma(of: library.scopes.frame!.color(u: 0.5, v: 0.4), in: library.scopes.frame!.space)
        try check(abs(chroma.x) + abs(chroma.y) > 0.01, "the pointer reads a colour")
        try await Task.sleep(for: .milliseconds(400))
        snapshot("10-parade-vectorscope", workspace: workspace)
        workspace.scopes[0].options.kind = .waveform
        workspace.scopes[0].options.showsReferences = true
        workspace.scopes[0].options.lowReference = 0.1
        workspace.scopes[0].options.scale = .percent
        workspace.scopes[1].options.kind = .chromaticity
        try await measured(library, workspace)
        try await Task.sleep(for: .milliseconds(400))
        snapshot("11-waveform-cie", workspace: workspace)
        workspace.scopes[0].options.waveformMode = .y
        workspace.scopes[0].options.showsExtents = true
        workspace.scopes[1].options.diagram = .uv1976
        try await measured(library, workspace)
        try await Task.sleep(for: .milliseconds(400))
        snapshot("12-luma-uv", workspace: workspace)
        try check(Workspace(defaults: defaults).scopes == workspace.scopes, "scopes are remembered")
        workspace.closeScope(workspace.scopes[1].id, editor: editor)
        try check(workspace.scopes.count == 1 && editor.showHistogram, "a scope can be closed")
        workspace.addScope()
        try check(workspace.scopes.count == 2, "and opened again")
        library.select(ids[2])
        try await loaded(ids[2], library)
        try await measured(library, workspace)
        canvas.pointer = nil

        // Window sizes
        for (name, size) in [("large", NSSize(width: 1728, height: 1040)), ("small", NSSize(width: 940, height: 600))] {
            workspace.window?.setContentSize(size)
            try await Task.sleep(for: .seconds(1))
            try await rendered(library)
            try check(canvas.viewSize.width > 250 && canvas.viewSize.height > 180, "the photo has room in a \(name) window")
            snapshot("13-\(name)", workspace: workspace)
            for group in [PaletteGroup.print, .film] { try await pages(group, workspace, name: "\(name)-\(group.rawValue)") }
        }
        workspace.window?.setContentSize(NSSize(width: 1440, height: 860))

        // A lens, where its files are installed
        workspace.open(.lens)
        try await Task.sleep(for: .milliseconds(600))
        if let studio = library.lens.studio, !studio.needsDepthModel,
           let lens = studio.availableLenses.first {
            studio.selectLens(lens.id)
            try await wait("lens", seconds: 120) { studio.hasDepth && !studio.isRendering || studio.depthFailure != nil }
            try check(studio.depthFailure == nil, "depth is estimated")
            try await rendered(library)
            try await pages(.lens, workspace, name: "lens-active")
            if DepthModelStore.installedInpaintModelURL != nil, LensEmulationEngine.shared.depthModels.importError == nil {
                try await lensQueue(library)
            } else {
                note("skipped: no files for exports with a lens")
            }
            studio.selectLens(nil)
            try await rendered(library)
        } else {
            note("skipped: no lens files are installed")
        }

        // Export
        library.select(ids[0])
        try await loaded(ids[0], library)
        try await rendered(library)
        let urls = try await editor.exportToTemporaryFile(format: .jpeg, colorSpace: .sRGB, quality: 0.9,
                                                          memorySafetyEnabled: true)
        let destination = folder!.appending(path: "\(editor.exportBaseName).jpg")
        try ExportDestinationPanel.move(urls, to: destination)
        let source = CGImageSourceCreateWithURL(destination as CFURL, nil)
        let properties = source.flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) } as? [CFString: Any]
        try check(destination.lastPathComponent == "IMG_0001_SOLBE.jpg", "export name")
        try check(properties?[kCGImagePropertyPixelWidth] as? Int == 3000, "export has full resolution")
        try check(try Data(contentsOf: photos.appending(path: "IMG_0001.jpg")) == before, "the original is unchanged")

        // An export from the sheet, which has read the photo ahead
        func pixels(_ url: URL) -> Data? {
            CGImageSourceCreateWithURL(url as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }?
                .dataProvider?.data as Data?
        }
        for format in [ExportFormat.tiff16, .png16] {
            let direct = try await editor.exportToTemporaryFile(format: format, colorSpace: .sRGB, quality: 0.9,
                                                                memorySafetyEnabled: true).first.flatMap(pixels)
            editor.prepareExport(memorySafetyEnabled: true)
            try check(editor.exportAhead != nil, "the export sheet reads the photo ahead")
            let prepared = try await editor.exportToTemporaryFile(format: format, colorSpace: .sRGB, quality: 0.9,
                                                                  memorySafetyEnabled: true).first.flatMap(pixels)
            editor.cancelPreparedExport()
            try check(direct != nil && direct == prepared, "\(format.rawValue): the same picture when read ahead")
        }

        try await queue(library, workspace, ids: ids)

        // Missing original
        try FileManager.default.moveItem(at: photos.appending(path: "IMG_0003.jpg"),
                                         to: folder!.appending(path: "moved.jpg"))
        library.select(ids[2])
        try await loaded(ids[2], library)
        note("ok: a moved original is found again")
        library.select(ids[1])
        try await loaded(ids[1], library)
        try FileManager.default.removeItem(at: folder!.appending(path: "moved.jpg"))
        library.select(ids[2])
        try await wait("missing notice") { library.problems[ids[2]] == .missing }
        try check(!library.canEdit && !library.canExport, "a missing photo cannot be edited")
        library.export(.all, request(to: folder!.appending(path: "Missing")))
        await library.exports.finished()
        try check(library.exports.jobs.map { $0.state == .done } == [true, true, false], "a missing photo does not stop the others")
        try check(library.exports.problems?.contains((library.index[ids[2]]!.name as NSString).deletingPathExtension) == true, "and is named at the end")
        library.exports.problems = nil
        snapshot("7-missing", workspace: workspace)

        library.remove(ids[2])
        try await loaded(ids[1], library)
        try check(library.index.photos.count == 2, "removing selects a neighbour")

        workspace.showsExport = true
        try await Task.sleep(for: .seconds(2))
        if let sheet = workspace.window?.attachedSheet { snapshot("8-export", window: sheet) }
        workspace.showsExport = false
        try await Task.sleep(for: .seconds(1))
        workspace.showsShortcuts = true
        try await Task.sleep(for: .seconds(1))
        if let sheet = workspace.window?.attachedSheet { snapshot("9-shortcuts", window: sheet) }
        workspace.showsShortcuts = false
        try check(editor.errorMessage == nil, "no error is left on screen")
    }

    // MARK: - Background export

    private static func request(to folder: URL) -> ExportRequest {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return ExportRequest(format: .tiff16, colorSpace: .sRGB, quality: 0.9, downscales: false, limitsMemory: true,
                             includesDepthMap: false, folder: folder)
    }

    /// A photo with a lens is the same picture from the queue, while the lens is in use in the editor.
    private static func lensQueue(_ library: LibraryController) async throws {
        let editor = library.editor, exports = library.exports
        let out = folder!.appending(path: "Lens")
        func pixels(_ url: URL) -> Data? {
            CGImageSourceCreateWithURL(url as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }?
                .dataProvider?.data as Data?
        }
        let direct = try await editor.exportToTemporaryFile(format: .tiff16, colorSpace: .sRGB, quality: 0.9,
                                                            memorySafetyEnabled: true).first.flatMap(pixels)
        try await rendered(library)
        exports.capability.use(ExportDiagnosis(picturesPerSecond: 30, hasEnoughMemory: true))
        exports.capability.mode = .always
        let exposure = editor.params.enlarger.printExposure
        library.export(.open, request(to: out))
        var image = editor.renderedUIImage, pictures = 0, step = 0.0, wasShort = false
        let start = Date()
        while exports.isActive {
            step += 1
            editor.params.enlarger.printExposure = exposure * (1.2 + 0.2 * sin(step / 20))
            try await Task.sleep(for: .milliseconds(8))
            wasShort = wasShort || exports.isShortOfMemory
            if editor.renderedUIImage !== image { image = editor.renderedUIImage; pictures += 1 }
        }
        await exports.finished()
        note("lens: \(pictures) pictures in \(Date().timeIntervalSince(start)) s during the export, short of memory \(wasShort)")
        try check(exports.problems == nil, "a photo with a lens is exported in the background \(exports.problems ?? "")")
        let file = try FileManager.default.contentsOfDirectory(at: out, includingPropertiesForKeys: nil).first
        try check(direct != nil && file.flatMap(pixels) == direct, "and is the same picture as from a normal export")
        editor.params.enlarger.printExposure = exposure
        try await rendered(library)
        exports.capability.use(nil)
        exports.capability.mode = .automatic
    }

    private static func queue(_ library: LibraryController, _ workspace: Workspace, ids: [UUID]) async throws {
        let editor = library.editor, exports = library.exports, capability = exports.capability
        let out = folder!.appending(path: "Queue")
        func pixels(_ url: URL) -> Data? {
            CGImageSourceCreateWithURL(url as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }?
                .dataProvider?.data as Data?
        }
        func files() -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: out.path)) ?? []).sorted() }

        // What this Mac can do
        await capability.diagnose()
        guard let found = capability.diagnosis else { throw Failure(description: "no diagnosis") }
        note("diagnosis: \(found.picturesPerSecond) pictures/s, enough memory \(found.hasEnoughMemory)")
        try check(found.picturesPerSecond > 0, "the Mac is checked")
        try check(ExportCapability(defaults: defaults).diagnosis?.picturesPerSecond == found.picturesPerSecond, "and that is remembered")
        let good = ExportDiagnosis(picturesPerSecond: 30, hasEnoughMemory: true)
        let slow = ExportDiagnosis(picturesPerSecond: 5, hasEnoughMemory: true)

        // Choosing photos
        library.click(ids[2], modifiers: .command)
        try check(library.photos(in: .selected).map(\.id) == [ids[0], ids[2]] && library.index.selectedID == ids[0],
                  "⌘-click selects another photo")
        library.click(ids[2], modifiers: .command)
        library.click(ids[2], modifiers: .shift)
        library.click(ids[0], modifiers: .shift)
        library.click(ids[1], modifiers: .shift)
        try check(library.photos(in: .selected).count >= 2, "⇧-click selects a range")
        workspace.showsExport = true
        try await Task.sleep(for: .seconds(2))
        if let sheet = workspace.window?.attachedSheet { snapshot("20-export-range", window: sheet) }
        workspace.showsExport = false
        try await Task.sleep(for: .seconds(1))

        // Every photo, while the open one is changed
        try await rendered(library)
        let direct = try await editor.exportToTemporaryFile(format: .tiff16, colorSpace: .sRGB, quality: 0.9,
                                                            memorySafetyEnabled: true).first.flatMap(pixels)
        try await rendered(library)
        capability.use(good)
        capability.mode = .always
        library.flush()
        let exposure = editor.params.enlarger.printExposure
        library.export(.all, request(to: out))
        var image = editor.renderedUIImage, pictures = 0, stayedOpen = true, step = 0.0
        while exports.isActive {
            step += 1
            editor.params.enlarger.printExposure = exposure * (1.3 + 0.2 * sin(step / 20))
            try await Task.sleep(for: .milliseconds(8))
            if editor.renderedUIImage !== image { image = editor.renderedUIImage; pictures += 1 }
            stayedOpen = stayedOpen && library.canEdit
            if step == 30 { snapshot("21-exporting", workspace: workspace) }
        }
        await exports.finished()
        note("\(pictures) pictures in \(Int(step)) moves during the export")
        try check(stayedOpen && pictures > 0, "editing goes on during an export")
        try check(exports.problems == nil && files().count == 3, "every photo is exported")
        let first = files().first.map { pixels(out.appending(path: $0)) } ?? nil
        try check(direct != nil && first == direct, "the exported picture has the settings from when it was ordered")
        try check(!exports.warnsAboutSpeed, "no warning when the Mac is fast enough")
        library.flush()
        try check(library.photos(in: .changed).map(\.id) == [ids[0]], "only the photo changed since is due again")

        // Again: a number instead of overwriting
        library.export(.changed, request(to: out))
        await exports.finished()
        try check(files().count == 4 && files().contains { $0.hasPrefix("IMG_0001_SOLBE-2") }, "an existing file is not overwritten")
        try check(library.photos(in: .changed).isEmpty, "nothing is due after that")

        // Like the last time, without the sheet
        try check(exports.lastRequest == request(to: out) && ExportQueue(defaults: defaults).lastRequest == exports.lastRequest,
                  "the last export's settings are remembered")
        let before = files().count, selected = library.photos(in: .selected).count
        try check(library.exportLikeLastTime(), "⌥-click exports without the sheet")
        await exports.finished()
        try check(files().count == before + selected && exports.problems == nil, "the selected photos go to the same folder")
        let gone = folder!.appending(path: "Gone")
        library.export(.open, request(to: gone))
        try FileManager.default.removeItem(at: gone)
        await exports.finished()
        try check(exports.problems != nil && !library.exportLikeLastTime(), "a folder that is gone is reported")
        exports.problems = nil

        // The warning, and stopping
        capability.use(slow)
        try check(exports.warnsAboutSpeed, "forcing it on a slow Mac warns")
        library.export(.all, request(to: out))
        try await Task.sleep(for: .milliseconds(150))
        try check(library.canEdit, "and still lets the user edit")
        snapshot("22-warning", workspace: workspace)
        exports.stopAll()
        await exports.finished()
        try check(exports.jobs.contains { $0.state == .stopped } && !exports.isActive && exports.problems == nil, "an export can be stopped")

        // Auto on a slow Mac
        capability.mode = .automatic
        try check(!exports.warnsAboutSpeed, "no warning when editing stops instead")
        library.export(.open, request(to: out))
        try await wait("editing stops") { !library.canEdit || !exports.isActive }
        try check(!library.canEdit, "editing stops during an export on a slow Mac")
        snapshot("23-paused", workspace: workspace)
        await exports.finished()
        try check(library.canEdit, "and goes on afterwards")
        library.undo()
        for (name, view) in [("24-jobs", AnyView(ExportJobList(exports: exports))),
                             ("25-settings", AnyView(BackgroundExportSettings(capability: capability).frame(width: 292).padding(14)))] {
            let window = NSWindow(contentViewController: NSHostingController(
                rootView: view.background(DarkroomTheme.panel).environment(\.colorScheme, .dark)))
            window.isReleasedWhenClosed = false
            window.orderFront(nil)
            try await Task.sleep(for: .milliseconds(500))
            snapshot(name, window: window)
            window.close()
        }
        capability.use(good)
        try await rendered(library)
    }

    // MARK: - Helpers

    /// A digital scan as version 1 stored it: white point on, black point off.
    private static func version1Scan(of editor: EditorViewModel) throws -> Data {
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(editor.captureEdit())) as? [String: Any] ?? [:]
        var params = json["params"] as? [String: Any] ?? [:]
        var scanner = params["scanner"] as? [String: Any] ?? [:]
        for key in ["auto_levels", "white_level_shift", "black_level_shift", "negative_gamma_ratio"] { scanner[key] = nil }
        scanner["white_correction"] = true
        scanner["black_correction"] = false
        params["scanner"] = scanner
        json["params"] = params
        json["version"] = 1
        return try JSONSerialization.data(withJSONObject: json)
    }

    private enum PhotoReload {
        static func edits(root: URL, ids: [UUID]) -> [PhotoEdit?] {
            guard let store = try? PhotoLibraryStore(root: root) else { return ids.map { _ in nil } }
            return ids.map { id in
                (try? store.edit(for: id)).flatMap { $0 }.flatMap { try? PhotoEdit.read($0) }
            }
        }
    }

    private static func note(_ text: String) {
        log += text + "\n"
        print("[smoke] \(text)")
        fflush(stdout)
    }

    private static func check(_ condition: Bool, _ name: String) throws {
        guard condition else { throw Failure(description: name) }
        note("ok: \(name)")
    }

    private static func wait(_ name: String, seconds: Double = 60, until condition: () -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while !condition() {
            guard Date() < end else { throw Failure(description: "timed out: \(name)") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private static func loaded(_ id: UUID, _ library: LibraryController) async throws {
        try await wait("load") { library.loadedID == id && library.canEdit && !library.editor.isDecodingRAW }
        try check(library.index.selectedID == id, "opened \(library.selected?.name ?? "?")")
    }

    /// Saves the third photo's look and applies it to the second, which ends up unedited again.
    private static func stills(_ library: LibraryController, _ workspace: Workspace, ids: [UUID]) async throws {
        let editor = library.editor, gallery = library.gallery
        try check(gallery.stills.isEmpty && gallery.items == StillItem.standard, "the gallery starts empty")
        let before = editor.captureEdit()
        editor.selectedFilmStock = "kodak_vision3_500t"
        editor.params.enlarger.yFilterShift = 7
        editor.params.enlarger.printExposure = 1.9
        editor.params.filmRender.grain.agxParticleAreaUM2 *= 2
        editor.params.camera.exposureCompensationEV = 0.5
        editor.params.camera.lensBlurUM = 3
        editor.lensSettings.fNumber = 4
        editor.lensSettings.focusPoint = CGPoint(x: 0.2, y: 0.3)
        library.flush()
        let look = editor.captureEdit()
        workspace.sidebar = .gallery
        await library.saveStill()
        try check(editor.errorMessage == nil && gallery.stills.map(\.name) == ["A"], "a still is saved")
        let first = gallery.stills[0]
        try check(gallery.currentID == first.id, "the photo it came from has it")
        try check(first.colors.count == 4 && first.colors.allSatisfy { $0.count == 3 }, "a still has four colours")
        note("colours: \(first.colors.map { $0.map { Int($0 * 255) } })")
        func leads(_ patch: Int, _ channel: Int) -> Bool { first.colors[patch].max() == first.colors[patch][channel] }
        try check(leads(0, 2) && leads(1, 0) && leads(2, 0) && leads(3, 1), "they are blue, red, yellow and green")

        library.select(ids[1])
        try await loaded(ids[1], library)
        try check(gallery.currentID == nil, "another photo does not have it")
        let plain = editor.captureEdit()
        library.applyStill(first.id)
        let applied = editor.captureEdit()
        try check(editor.params.film.info.stock == "kodak_vision3_500t" && editor.params.enlarger.yFilterShift == 7
                  && editor.lensSettings.fNumber == 4, "a still brings film, colour and lens")
        try check(applied.params.enlarger.printExposure == plain.params.enlarger.printExposure
                  && applied.params.camera.exposureCompensationEV == plain.params.camera.exposureCompensationEV
                  && applied.raw.exposureEV == plain.raw.exposureEV, "exposure stays")
        try check(applied.params.filmRender.grain == look.params.filmRender.grain
                  && applied.params.filmRender.grain != plain.params.filmRender.grain, "grain is applied")
        try check(applied.params.camera.lensBlurUM == 3, "sharpness is applied")
        let colorOnly = try plain.applying(look, items: [.film, .color])
        try check(colorOnly.params.filmRender.grain == plain.params.filmRender.grain && colorOnly.lens == plain.lens
                  && colorOnly.params.filmRender.halation == look.params.filmRender.halation,
                  "without them, grain and lens stay and halation follows the new film")
        try check(editor.lensSettings.focusPoint == plain.lens.focusPoint, "the focus point stays")
        try check(applied.params.filmRender.halation == look.params.filmRender.halation
                  && applied.params.enlarger.mFilterNeutral == look.params.enlarger.mFilterNeutral,
                  "defaults follow the new film")
        try check(gallery.currentID == first.id, "the card is marked")
        try await rendered(library)
        snapshot("14-gallery", workspace: workspace)

        editor.params.enlarger.yFilterShift = 9
        library.flush()
        try check(gallery.currentID == nil, "changing a colour clears the mark")
        await library.saveStill()
        try check(gallery.stills.map(\.name) == ["A", "B"] && gallery.stills[1].colors != first.colors,
                  "a second still looks different")
        library.undo()
        try check(editor.captureEdit() == applied && gallery.currentID == first.id, "undo brings the mark back")
        library.setStillItem(.exposure, true)
        try check(gallery.currentID == nil, "the mark follows the chosen settings")
        library.applyStill(first.id)
        try check(editor.params.enlarger.printExposure == 1.9, "exposure is applied when chosen")
        library.setStillItem(.exposure, false)

        library.changeStill { try $0.rename(first.id, to: " CB ") }
        let second = gallery.stills[1].id
        await library.saveStill(replacing: second)
        try check(gallery.edits[second] == editor.captureEdit() && gallery.stills.count == 2, "a still can be replaced")
        try await Task.sleep(for: .milliseconds(300))
        snapshot("15-gallery-two", workspace: workspace)
        let items = NSWindow(contentViewController: NSHostingController(rootView: StillItemsView(library: library)))
        try await Task.sleep(for: .milliseconds(300))
        snapshot("16-gallery-items", window: items)
        let reopened = StillGallery(store: try PhotoLibraryStore(root: folder!.appending(path: "Library")), defaults: defaults)
        try check(reopened.stills == gallery.stills && reopened.edits == gallery.edits
                  && reopened.items == StillItem.standard, "stills are remembered")
        library.changeStill { try $0.remove(second) }
        try check(gallery.stills.map(\.name) == ["CB"], "a still can be deleted")

        // Leave both photos as they were.
        while library.canUndo { library.undo() }
        try check(library.index[ids[1]]?.isEdited == false, "undoing everything leaves the photo unedited")
        library.select(ids[2])
        try await loaded(ids[2], library)
        editor.applyEdit(before)
        library.flush()
        library.select(ids[1])
        try await loaded(ids[1], library)
        workspace.sidebar = .photos
    }

    /// Shows every page of a tab and checks that nothing is cut off.
    private static func pages(_ group: PaletteGroup, _ workspace: Workspace, name: String? = nil) async throws {
        workspace.open(group == .raw ? .film : .raw)
        try await Task.sleep(for: .milliseconds(200))
        workspace.open(group)
        try await Task.sleep(for: .milliseconds(600))
        for page in 1...workspace.pager.count {
            let room = workspace.paletteHeight - PaletteView.tabHeight - 18
            snapshot("4-\(name ?? group.rawValue)-\(page)", workspace: workspace)
            note("\(group.rawValue) page \(page) of \(workspace.pager.count): \(workspace.pager.tallest) of \(room) points")
            try check(workspace.pager.tallest > 0 && workspace.pager.tallest <= room, "\(group.rawValue) page \(page) fits")
            if workspace.pager.count > 1 { workspace.press(group) }
            try await Task.sleep(for: .milliseconds(500))
        }
    }

    private static func turnWheel(_ library: LibraryController, _ workspace: Workspace) async throws {
        PointerScrubView.movesPointer = false
        try await Task.sleep(for: .milliseconds(500))
        let editor = library.editor
        let wheels = scrubViews(in: workspace.window?.contentView).filter { $0.onNudge == nil }
        try check(wheels.count == 2, "print has two wheels")
        let wheel = wheels[0], side = wheel.bounds
        wheel.press(at: CGPoint(x: side.midX + side.width * 0.2, y: side.midY - side.height * 0.25))
        wheel.finish()
        try await Task.sleep(for: .milliseconds(300))
        let (y, m) = (editor.params.enlarger.yFilterShift, editor.params.enlarger.mFilterShift)
        note("the wheel gives Y \(y), M \(m)")
        try check(y > 1 && m > y, "right and up add yellow and magenta")
        let knob = wheel.knob(wheel.bounds)
        try check(abs(knob.x - side.midX - side.width * 0.2) < 2 && abs(knob.y - side.midY + side.height * 0.25) < 2,
                  "the wheel's knob comes to the pointer")
        wheel.press(at: CGPoint(x: 1, y: 1))
        wheel.finish()
        try check(editor.params.enlarger.yFilterShift == y, "pressing outside the wheel does nothing")
        try await rendered(library)
        snapshot("5-wheel", workspace: workspace)
        wheel.onReset()
        try await Task.sleep(for: .milliseconds(300))
        try check(editor.params.enlarger.yFilterShift == 0 && editor.params.enlarger.mFilterShift == 0, "a wheel can be reset")
    }

    private static func scrubViews(in view: NSView?) -> [PointerScrubView] {
        guard let view else { return [] }
        return (view as? PointerScrubView).map { [$0] } ?? view.subviews.flatMap { scrubViews(in: $0) }
    }

    private static func measured(_ library: LibraryController, _ workspace: Workspace) async throws {
        try await rendered(library)
        try await wait("scopes") { library.scopes.results.map(\.options) == workspace.scopes.map(\.options) }
        try check(library.scopes.results.allSatisfy { !$0.trace.pixels.isEmpty || !$0.trace.bins.isEmpty }, "scopes are measured")
    }

    private static func rendered(_ library: LibraryController) async throws {
        try await Task.sleep(for: .milliseconds(200))
        try await wait("render") {
            library.editor.renderState.hasRenderedImage && !library.editor.isRendering && !library.editor.isDecodingRAW
        }
        try await Task.sleep(for: .milliseconds(300))
    }

    private static func snapshot(_ name: String, workspace: Workspace) {
        if let window = workspace.window { snapshot(name, window: window) }
    }

    private static func snapshot(_ name: String, window: NSWindow) {
        guard let view = window.contentView, let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try? bitmap.representation(using: .png, properties: [:])?.write(to: folder!.appending(path: "\(name).png"))
    }

    /// The picture follows a moving setting, and what is left afterwards is the full, exact picture.
    private static func following(_ library: LibraryController) async throws {
        let editor = library.editor, before = editor.captureEdit()
        editor.previewLongEdge = 2560
        editor.scheduleRAWDecodeAndSimulate(immediate: true)
        try await rendered(library)
        let changes: [(String, (Double) -> Void)] = [
            ("print exposure", { editor.params.enlarger.printExposure = 1 + 0.4 * $0 }),
            ("halation", { editor.params.filmRender.halation.halationAmount = 1 + $0 }),
            ("RAW exposure", { editor.setProRAWExposureEV($0) }),
            ("RAW exposure and print together", {
                editor.setProRAWExposureEV(-0.5 * $0)
                editor.params.enlarger.printExposure = 1 - 0.3 * $0
            }),
        ]
        for (title, change) in changes {
            var shown = editor.renderedUIImage, pictures = 0, step = 0
            // Slow test machines need longer for three pictures, but they have to come while the setting still moves.
            let start = Date()
            while step < 150 || (pictures < 3 && Date().timeIntervalSince(start) < 20) {
                step += 1
                change(sin(Double(step) / 40))
                try await Task.sleep(for: .milliseconds(10))
                if editor.renderedUIImage !== shown { shown = editor.renderedUIImage; pictures += 1 }
            }
            let seconds = Date().timeIntervalSince(start)
            try await rendered(library)
            try check(pictures >= 3, "\(title): the picture follows the hand (\(pictures) pictures in \(String(format: "%.1f", seconds)) s)")
            guard let image = editor.renderedUIImage?.cgImage else { throw Failure(description: "no picture") }
            try check(max(image.width, image.height) == 2560, "\(title): the full size is back (\(image.width))")
            let pixels = image.dataProvider?.data as Data?
            MetalSimulationBackend.shared.releaseTransientResources()
            editor.scheduleRAWDecodeAndSimulate(immediate: true)
            try await rendered(library)
            try check(pixels != nil && pixels == editor.renderedUIImage?.cgImage?.dataProvider?.data as Data?,
                      "\(title): same pixels as a render from scratch")
        }
        editor.applyEdit(before)
        library.flush()
        try await rendered(library)
    }

    /// Opening a photo that was decoded ahead gives the same picture and edit as opening it directly.
    private static func preloaded(_ ids: [UUID], _ library: LibraryController) async throws {
        library.select(ids[0])
        try await loaded(ids[0], library)
        try await rendered(library)
        let pixels = library.editor.renderedUIImage?.cgImage?.dataProvider?.data as Data?
        let edit = library.editor.captureEdit()
        library.select(ids[1])
        try await loaded(ids[1], library)
        try await wait("neighbours") { library.isPreloaded(ids[2]) && (PhotoPreloader.capacity == 1 || library.isPreloaded(ids[0])) }
        library.select(ids[0])
        try await loaded(ids[0], library)
        try await rendered(library)
        try check(library.editor.captureEdit() == edit, "a photo opened ahead keeps its edit")
        try check(pixels != nil && pixels == library.editor.renderedUIImage?.cgImage?.dataProvider?.data as Data?,
                  "a photo opened ahead looks the same")
        library.select(ids[1])
        try await loaded(ids[1], library)
    }

    private static func writePhoto(_ number: Int, to url: URL) throws {
        let width = 3000, height = 2000
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw Failure(description: "test photo")
        }
        let hue = CGFloat(number) / 4
        let colors = [NSColor(hue: hue, saturation: 0.45, brightness: 0.95, alpha: 1).cgColor,
                      NSColor(hue: hue + 0.2, saturation: 0.6, brightness: 0.25, alpha: 1).cgColor] as CFArray
        let gradient = CGGradient(colorsSpace: space, colors: colors, locations: nil)!
        context.drawLinearGradient(gradient, start: CGPoint(x: 0, y: height), end: .zero, options: [])
        for i in 0..<8 {
            context.setFillColor(NSColor(hue: CGFloat(i) / 8, saturation: 0.7, brightness: 0.8, alpha: 1).cgColor)
            context.fillEllipse(in: CGRect(x: 200 + i * 330, y: 500 + (i % 3) * 330, width: 280, height: 280))
        }
        let properties: [CFString: Any] = [kCGImagePropertyExifDictionary: [
            kCGImagePropertyExifFocalLength: 6.8, kCGImagePropertyExifFNumber: 1.8,
            kCGImagePropertyExifFocalLenIn35mmFilm: 24,
        ] as [CFString: Any]]
        guard let image = context.makeImage(),
              let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw Failure(description: "test photo") }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw Failure(description: "test photo") }
    }
}
#endif
