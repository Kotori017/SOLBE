import AppKit
import Observation
import SOLBELibrary
import SwiftUI

enum InspectorGroup: String, CaseIterable, Identifiable {
    case raw, film, lens, effects, print, scanner

    var id: String { rawValue }

    /// Titles of the iPhone tabs; the lens has its own screen there.
    var title: LocalizedStringKey {
        switch self {
        case .raw: return DarkroomTab.proraw.title
        case .film: return DarkroomTab.film.title
        case .lens: return "Lens"
        case .effects: return DarkroomTab.effects.title
        case .print: return DarkroomTab.print.title
        case .scanner: return DarkroomTab.scanner.title
        }
    }
}

/// Which panels are open. Remembered between launches.
@MainActor
@Observable
final class Workspace {
    private enum Key {
        static let inspector = "mac.showsInspector", filmstrip = "mac.showsFilmstrip"
        static let inspectorWidth = "mac.inspectorWidth", filmstripHeight = "mac.filmstripHeight"
        static let groups = "mac.openGroups", scopes = "mac.scopes"
    }

    static let inspectorWidths: ClosedRange<CGFloat> = 300...480
    static let filmstripHeights: ClosedRange<CGFloat> = 72...160

    var showsInspector: Bool { didSet { defaults.set(showsInspector, forKey: Key.inspector) } }
    var showsFilmstrip: Bool { didSet { defaults.set(showsFilmstrip, forKey: Key.filmstrip) } }
    var inspectorWidth: CGFloat { didSet { defaults.set(Double(inspectorWidth), forKey: Key.inspectorWidth) } }
    var filmstripHeight: CGFloat { didSet { defaults.set(Double(filmstripHeight), forKey: Key.filmstripHeight) } }
    var openGroups: Set<InspectorGroup> {
        didSet { defaults.set(openGroups.map(\.rawValue).sorted(), forKey: Key.groups) }
    }
    /// One or two scopes, top first.
    var scopes: [ScopeSlot] {
        didSet { defaults.set(try? JSONEncoder().encode(scopes), forKey: Key.scopes) }
    }
    /// Group to scroll to; cleared by the inspector.
    var revealedGroup: InspectorGroup?
    private(set) var isPhotoOnly = false

    var showsExport = false
    var showsPhotoInfo = false
    var showsAbout = false
    var showsBenchmark = false
    var showsShortcuts = false
    var showsPhotosPicker = false

    @ObservationIgnored weak var window: NSWindow?
    @ObservationIgnored private var enteredFullScreen = false
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaults.register(defaults: [
            Key.inspector: true, Key.filmstrip: true, Key.inspectorWidth: 360.0, Key.filmstripHeight: 96.0,
            Key.groups: [InspectorGroup.film.rawValue],
        ])
        showsInspector = defaults.bool(forKey: Key.inspector)
        showsFilmstrip = defaults.bool(forKey: Key.filmstrip)
        let width = CGFloat(defaults.double(forKey: Key.inspectorWidth))
        inspectorWidth = min(max(width, Self.inspectorWidths.lowerBound), Self.inspectorWidths.upperBound)
        let height = CGFloat(defaults.double(forKey: Key.filmstripHeight))
        filmstripHeight = min(max(height, Self.filmstripHeights.lowerBound), Self.filmstripHeights.upperBound)
        openGroups = Set((defaults.stringArray(forKey: Key.groups) ?? []).compactMap(InspectorGroup.init))
        let saved = defaults.data(forKey: Key.scopes).flatMap { try? JSONDecoder().decode([ScopeSlot].self, from: $0) } ?? []
        scopes = saved.isEmpty ? [ScopeSlot(.histogram), ScopeSlot(.vectorscope)] : Array(saved.prefix(2))
    }

    func open(_ group: InspectorGroup) {
        leavePhotoOnly()
        showsInspector = true
        openGroups.insert(group)
        revealedGroup = group
    }

    /// Adds the scope that is not shown yet.
    func addScope() {
        guard scopes.count < 2 else { return }
        scopes.append(ScopeSlot(scopes.first?.options.kind == .vectorscope ? .histogram : .vectorscope))
    }

    /// Closing the last one hides the scopes; H brings it back.
    func closeScope(_ id: UUID, editor: EditorViewModel) {
        if scopes.count > 1 { scopes.removeAll { $0.id == id } } else { editor.showHistogram = false }
    }

    func togglePanels() {
        let show = !(showsInspector || showsFilmstrip)
        showsInspector = show
        showsFilmstrip = show
    }

    func togglePhotoOnly() {
        if isPhotoOnly { leavePhotoOnly(); return }
        isPhotoOnly = true
        if let window, !window.styleMask.contains(.fullScreen) {
            enteredFullScreen = true
            window.toggleFullScreen(nil)
        }
    }

    func leavePhotoOnly() {
        guard isPhotoOnly else { return }
        isPhotoOnly = false
        if enteredFullScreen, let window, window.styleMask.contains(.fullScreen) { window.toggleFullScreen(nil) }
        enteredFullScreen = false
    }

    /// The green button or Mission Control ended full screen.
    func didExitFullScreen() {
        enteredFullScreen = false
        isPhotoOnly = false
    }
}
