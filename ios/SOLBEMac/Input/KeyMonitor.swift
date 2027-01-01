import AppKit
import SOLBELibrary

/// Runs the shortcuts that need no ⌘ while the main window is in front and nothing is being typed.
@MainActor
final class KeyMonitor {
    private var monitor: Any?

    func start(library: LibraryController, workspace: Workspace) {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let isHandled = MainActor.assumeIsolated {
                Self.handle(event, library: library, workspace: workspace)
            }
            return isHandled ? nil : event
        }
    }

    private static func handle(_ event: NSEvent, library: LibraryController, workspace: Workspace) -> Bool {
        guard let window = workspace.window, event.window === window, window.attachedSheet == nil else { return false }
        let characters = event.charactersIgnoringModifiers ?? ""
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])

        // ⌘+ is on the = key of US keyboards.
        if modifiers == .command, characters == "=" {
            library.canvas.setZoom(library.canvas.zoom * 1.25, editor: library.editor)
            return true
        }
        guard let command = KeyCommand.resolve(
            keyCode: event.keyCode, characters: characters, shift: modifiers.contains(.shift),
            hasOtherModifiers: !modifiers.subtracting(.shift).isEmpty,
            isEditingText: window.firstResponder is NSText
        ) else { return false }

        switch command {
        case .previousPhoto, .nextPhoto, .nudge: break
        default: if event.isARepeat { return true }
        }
        return run(command, library: library, workspace: workspace)
    }

    /// Returns false when the key should go on to whatever else wants it.
    @discardableResult
    static func run(_ command: KeyCommand, library: LibraryController, workspace: Workspace) -> Bool {
        switch command {
        case .previousPhoto: library.selectNeighbour(-1)
        case .nextPhoto: library.selectNeighbour(1)
        case .toggleOriginal: library.canvas.isOriginalPinned.toggle()
        case .toggleZoom: library.canvas.toggleActualSize(editor: library.editor)
        case .toggleHistogram: library.editor.showHistogram.toggle()
        case .toggleInspector: workspace.togglePalette()
        case .togglePanels: workspace.togglePanels()
        case .togglePhotoOnly: workspace.togglePhotoOnly()
        case .leavePhotoOnly:
            if library.lens.isPickingFocus { library.lens.isPickingFocus = false; return true }
            guard workspace.isPhotoOnly else { return false }
            workspace.leavePhotoOnly()
        case .removePhoto:
            guard let id = library.index.selectedID else { return false }
            library.pendingRemoval = id
        case .previousPage, .nextPage:
            guard workspace.isShowing(workspace.group) else { return false }
            workspace.pager.page += command == .nextPage ? 1 : -1
        case .nudge(let direction, let isLarge):
            return library.canEdit && SliderUnderPointer.nudge(direction, isLarge: isLarge)
        }
        return true
    }
}
