import AppKit
import SwiftUI

/// Menu bar. Shortcuts without ⌘ are run by `KeyMonitor`; their key is part of the title.
struct MacCommands: Commands {
    var library: LibraryController
    var workspace: Workspace

    private var hasPhoto: Bool { library.loadedID != nil }

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("About & Licenses") { workspace.showsAbout = true }
        }
        CommandGroup(replacing: .newItem) {
            AddPhotoItems(library: library, workspace: workspace).disabled(library.isLocked)
            Divider()
            Button("Export…") { workspace.showsExport = true }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(!library.canExport)
            Button("Export with Previous Settings") {
                if !library.exportLikeLastTime() { workspace.showsExport = true }
            }
            .keyboardShortcut("e", modifiers: [.command, .shift, .option])
            .disabled(!library.canExport)
            Divider()
            Button("Remove from List…  (Delete)") { library.pendingRemoval = library.index.selectedID }
                .disabled(library.index.selectedID == nil || library.isLocked)
        }
        CommandGroup(replacing: .undoRedo) {
            Button("Undo") { if !Self.sendToText("undo:") { library.undo() } }
                .keyboardShortcut("z")
            Button("Redo") { if !Self.sendToText("redo:") { library.redo() } }
                .keyboardShortcut("z", modifiers: [.command, .shift])
        }
        CommandGroup(after: .pasteboard) {
            Divider()
            Button("Copy Settings") { library.copyEdit() }
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .disabled(!library.canEdit)
            Button("Paste Settings") { library.pasteEdit() }
                .keyboardShortcut("v", modifiers: [.command, .shift])
                .disabled(!library.canEdit || library.copiedEdit == nil)
            Button("Save Still") {
                workspace.sidebar = .gallery
                Task { await library.saveStill() }
            }
            .keyboardShortcut("g", modifiers: [.command, .option])
            .disabled(!library.canEdit)
            Button("Reset") { library.reset() }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(!library.canEdit)
        }
        CommandGroup(before: .toolbar) {
            Button("Show Original  (\\ ¥)") { library.canvas.isOriginalPinned.toggle() }.disabled(!hasPhoto)
            Button("Fit / 100%  (Z)") { library.canvas.toggleActualSize(editor: library.editor) }.disabled(!hasPhoto)
            Button("Zoom In") { zoom(by: 1.25) }.keyboardShortcut("+").disabled(!hasPhoto)
            Button("Zoom Out") { zoom(by: 0.8) }.keyboardShortcut("-").disabled(!hasPhoto)
            Divider()
            Button("Show or Hide Controls  (Tab)") { workspace.togglePalette() }
            Button("Show or Hide Photo List") { workspace.toggleFilmstrip() }
            Button("Show or Hide All Panels  (⇧Tab)") { workspace.togglePanels() }
            Button("Fullscreen Preview  (F)") { workspace.togglePhotoOnly() }
            Button("Scopes  (H)") { library.editor.showHistogram.toggle() }
            Divider()
            Button("Previous Page  (Page Up)") { workspace.pager.page -= 1 }
            Button("Next Page  (Page Down)") { workspace.pager.page += 1 }
            ForEach(Array(PaletteGroup.allCases.enumerated()), id: \.element) { number, group in
                Button(group.title) { workspace.press(group) }
                    .keyboardShortcut(KeyEquivalent(Character("\(number + 1)")))
            }
            Divider()
        }
        CommandMenu("Photo") {
            Button("Previous Photo  (←)") { library.selectNeighbour(-1) }
            Button("Next Photo  (→)") { library.selectNeighbour(1) }
            Divider()
            Button("Photo Info") { workspace.showsPhotoInfo = true }.disabled(!library.canEdit)
            Button("Show in Finder") {
                if let id = library.index.selectedID { library.revealInFinder(id) }
            }
            .disabled(library.index.selectedID == nil)
        }
        CommandGroup(replacing: .help) {
            Button("Keyboard Shortcuts") { workspace.showsShortcuts = true }.keyboardShortcut("/")
            Button("Benchmark") { workspace.showsBenchmark = true }
        }
    }

    private func zoom(by factor: CGFloat) {
        library.canvas.setZoom(library.canvas.zoom * factor, editor: library.editor)
    }

    /// While a number is being typed, ⌘Z belongs to the text field.
    private static func sendToText(_ action: String) -> Bool {
        guard NSApp.keyWindow?.firstResponder is NSText else { return false }
        return NSApp.sendAction(Selector((action)), to: nil, from: nil)
    }
}
