import AppKit
import Observation
import SOLBELibrary
import SwiftUI

enum PaletteGroup: String, CaseIterable, Identifiable {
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

/// What the left panel lists.
enum SidebarTab: String { case photos, gallery }

/// Which panels are open. Remembered between launches.
@MainActor
@Observable
final class Workspace {
    private enum Key {
        static let palette = "mac.showsPalette", filmstrip = "mac.showsFilmstrip"
        static let paletteHeight = "mac.paletteHeight", filmstripWidth = "mac.filmstripWidth"
        static let scopesWidth = "mac.scopesWidth", scopeSplit = "mac.scopeSplit"
        static let group = "mac.paletteGroup", scopes = "mac.scopes", sidebar = "mac.sidebarTab"
    }

    static let paletteHeights: ClosedRange<CGFloat> = 200...480
    static let filmstripWidths: ClosedRange<CGFloat> = 90...220
    static let scopesWidths: ClosedRange<CGFloat> = 260...620

    /// The controls below the photo; their tabs stay visible while this is off.
    var showsPalette: Bool { didSet { defaults.set(showsPalette, forKey: Key.palette) } }
    var showsFilmstrip: Bool { didSet { defaults.set(showsFilmstrip, forKey: Key.filmstrip) } }
    var sidebar: SidebarTab { didSet { defaults.set(sidebar.rawValue, forKey: Key.sidebar) } }
    /// Off while ⇧Tab leaves only the photo and the top bar.
    private(set) var showsPanels = true
    var paletteHeight: CGFloat { didSet { defaults.set(Double(paletteHeight), forKey: Key.paletteHeight) } }
    var filmstripWidth: CGFloat { didSet { defaults.set(Double(filmstripWidth), forKey: Key.filmstripWidth) } }
    var scopesWidth: CGFloat { didSet { defaults.set(Double(scopesWidth), forKey: Key.scopesWidth) } }
    /// Share of the height the first of two scopes takes.
    var scopeSplit: CGFloat { didSet { defaults.set(Double(scopeSplit), forKey: Key.scopeSplit) } }
    var group: PaletteGroup {
        didSet {
            defaults.set(group.rawValue, forKey: Key.group)
            pager.tab = group.rawValue
        }
    }
    let pager = PalettePager()
    /// One or two scopes, top first.
    var scopes: [ScopeSlot] {
        didSet { defaults.set(try? JSONEncoder().encode(scopes), forKey: Key.scopes) }
    }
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
            Key.palette: true, Key.filmstrip: true, Key.paletteHeight: 324.0, Key.filmstripWidth: 122.0,
            Key.scopesWidth: 400.0, Key.scopeSplit: 0.44,
        ])
        func size(_ key: String, _ range: ClosedRange<CGFloat>) -> CGFloat {
            min(max(CGFloat(defaults.double(forKey: key)), range.lowerBound), range.upperBound)
        }
        showsPalette = defaults.bool(forKey: Key.palette)
        showsFilmstrip = defaults.bool(forKey: Key.filmstrip)
        sidebar = defaults.string(forKey: Key.sidebar).flatMap(SidebarTab.init) ?? .photos
        paletteHeight = size(Key.paletteHeight, Self.paletteHeights)
        filmstripWidth = size(Key.filmstripWidth, Self.filmstripWidths)
        scopesWidth = size(Key.scopesWidth, Self.scopesWidths)
        scopeSplit = size(Key.scopeSplit, 0.2...0.8)
        group = defaults.string(forKey: Key.group).flatMap(PaletteGroup.init) ?? .film
        let saved = defaults.data(forKey: Key.scopes).flatMap { try? JSONDecoder().decode([ScopeSlot].self, from: $0) } ?? []
        scopes = saved.isEmpty ? [ScopeSlot(.histogram), ScopeSlot(.vectorscope)] : Array(saved.prefix(2))
        pager.tab = group.rawValue
    }

    func open(_ group: PaletteGroup) {
        leavePhotoOnly()
        showsPanels = true
        showsPalette = true
        self.group = group
    }

    /// The tab and its shortcut: opens the group, or turns the page when it is open already.
    func press(_ group: PaletteGroup) {
        if isShowing(group) { pager.advance() } else { open(group) }
    }

    /// The controls of this group are on screen.
    func isShowing(_ group: PaletteGroup) -> Bool {
        self.group == group && showsPalette && showsPanels && !isPhotoOnly
    }

    /// While everything is hidden, Tab brings the panels back with the palette open.
    func togglePalette() {
        showsPalette = showsPanels ? !showsPalette : true
        showsPanels = true
    }

    func toggleFilmstrip() {
        showsFilmstrip = showsPanels ? !showsFilmstrip : true
        showsPanels = true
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

    func togglePanels() { showsPanels.toggle() }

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
