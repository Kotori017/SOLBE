import AppKit
import SwiftUI

@main
struct SOLBEMacApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Window("SOLBE", id: "main") {
            MacRootView(library: delegate.library, workspace: delegate.workspace)
                .preferredColorScheme(.dark)
                .tint(DarkroomTheme.accent)
                .background(WindowReader { delegate.windowAppeared($0) })
        }
        .windowStyle(.titleBar)
        .windowToolbarStyle(.unifiedCompact)
        .defaultSize(width: 1440, height: 900)
        .commands { MacCommands(library: delegate.library, workspace: delegate.workspace) }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let library: LibraryController
    let workspace: Workspace
    private let keys = KeyMonitor()

    override init() {
        // SwiftUI may create views before launch finishes, so the models exist from the start.
        let editor = EditorViewModel()
        editor.showHistogram = UserDefaults.standard.object(forKey: "mac.showsHistogram") as? Bool ?? true
        #if DEBUG
        if let folder = SmokeTest.folder {
            library = LibraryController(editor: editor, root: folder.appending(path: "Library"),
                                        defaults: SmokeTest.defaults)
            workspace = Workspace(defaults: SmokeTest.defaults)
            super.init()
            return
        }
        #endif
        library = LibraryController(editor: editor)
        workspace = Workspace()
        super.init()
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        keys.start(library: library, workspace: workspace)
        library.openSelection()
        #if DEBUG
        if SmokeTest.folder == nil { library.diagnoseWhenCalm() }
        #else
        library.diagnoseWhenCalm()
        #endif
        #if DEBUG
        if PerfTest.isEnabled, SmokeTest.folder != nil {
            PerfTest.run(library: library, workspace: workspace)
        } else if SmokeTest.folder != nil {
            SmokeTest.run(library: library, workspace: workspace)
        }
        #endif
    }

    func windowAppeared(_ window: NSWindow) {
        guard workspace.window !== window else { return }
        workspace.window = window
        NotificationCenter.default.addObserver(forName: NSWindow.didExitFullScreenNotification, object: window,
                                               queue: .main) { [weak workspace] _ in
            MainActor.assumeIsolated { workspace?.didExitFullScreen() }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        library.saveAll()
        UserDefaults.standard.set(library.editor.showHistogram, forKey: "mac.showsHistogram")
        guard library.exports.isActive else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = String(localized: "Photos are still being exported.")
        alert.informativeText = String(localized: "Quitting now stops the export.")
        alert.addButton(withTitle: String(localized: "Continue Export"))
        alert.addButton(withTitle: String(localized: "Quit"))
        guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
        library.exports.stopAll()
        return .terminateNow
    }
}

/// Hands over the window a view was placed in.
private struct WindowReader: NSViewRepresentable {
    let onWindow: @MainActor (NSWindow) -> Void

    final class Probe: NSView {
        var onWindow: (@MainActor (NSWindow) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { onWindow?(window) }
        }
    }

    func makeNSView(context: Context) -> Probe {
        let view = Probe()
        view.onWindow = onWindow
        return view
    }

    func updateNSView(_ view: Probe, context: Context) {}
}
