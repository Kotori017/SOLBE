import SwiftUI

/// The iPhone's control tabs below the photo. The sections of the chosen tab stand side by side.
struct PaletteView: View {
    static let tabHeight: CGFloat = 36

    @Bindable var library: LibraryController
    @Bindable var workspace: Workspace
    /// Height of the open palette, tabs included.
    let height: CGFloat

    private var editor: EditorViewModel { library.editor }
    private var pager: PalettePager { workspace.pager }

    var body: some View {
        VStack(spacing: 0) {
            tabs
            if workspace.showsPalette {
                Rectangle().fill(DarkroomTheme.border).frame(height: 0.5)
                controls.frame(height: height - Self.tabHeight)
            }
        }
        .background(DarkroomTheme.panel)
        .onChange(of: lensKey, initial: true) { updateLens() }
        .onChange(of: library.lens.studio?.draft) { library.lens.draftChanged(in: editor) }
        .onChange(of: library.lens.studio?.currentDepthKey) { library.lens.depthChanged(in: editor) }
        .onChange(of: editor.lensSettings) { library.lens.settingsChanged(in: editor) }
    }

    // MARK: - Tabs

    private var tabs: some View {
        HStack(spacing: 2) {
            ForEach(PaletteGroup.allCases) { tab($0) }
            Spacer()
            if workspace.showsPalette {
                if workspace.group == .lens, library.lens.studio?.draft.isActive == true { focusButton }
                if pager.count > 1 { pageControl }
            }
            Button { workspace.togglePalette() } label: {
                HStack(spacing: 6) {
                    Image(systemName: workspace.showsPalette ? "chevron.down" : "chevron.up")
                        .font(.system(size: 9, weight: .semibold))
                    Text(workspace.showsPalette ? "Hide Palette" : "Show Palette").font(DarkroomFont.note)
                }
                .foregroundStyle(DarkroomTheme.textSecondary)
                .frame(maxHeight: .infinity)
                .padding(.horizontal, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Show or Hide Controls  (Tab)")
        }
        .padding(.horizontal, 8)
        .frame(height: Self.tabHeight)
    }

    private func tab(_ group: PaletteGroup) -> some View {
        let isOpen = workspace.group == group && workspace.showsPalette
        return Button {
            DarkroomHaptics.tick()
            workspace.press(group)
        } label: {
            HStack(spacing: 6) {
                Text(group.title)
                    .font(.system(size: 12, weight: isOpen ? .semibold : .medium, design: .monospaced))
                    .textCase(.uppercase)
                    .tracking(0.8)
                if group == .lens, editor.lensSettings.isActive {
                    Circle().fill(DarkroomTheme.accent).frame(width: 5, height: 5)
                }
            }
            .foregroundStyle(isOpen ? DarkroomTheme.textPrimary : DarkroomTheme.textSecondary)
            .opacity(isBypassed(group) && !isOpen ? 0.72 : 1)
            .padding(.horizontal, 14)
            .frame(maxHeight: .infinity)
            .overlay(alignment: .bottom) {
                if isOpen { Rectangle().fill(DarkroomTheme.accent).frame(height: 2) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOpen ? .isSelected : [])
    }

    private var pageControl: some View {
        HStack(spacing: 2) {
            Text("Page \(pager.page + 1) of \(pager.count)")
                .font(DarkroomFont.note)
                .foregroundStyle(DarkroomTheme.textSecondary)
                .padding(.trailing, 4)
            ForEach(0..<pager.count, id: \.self) { page in
                Button { pager.page = page } label: {
                    Circle()
                        .fill(page == pager.page ? DarkroomTheme.accent : DarkroomTheme.textMuted)
                        .frame(width: 7, height: 7)
                        .frame(width: 18)
                        .frame(maxHeight: .infinity)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Page \(page + 1) of \(pager.count)")
            }
        }
        .padding(.horizontal, 8)
        .help("Previous / Next Page  (Page Up / Page Down)")
    }

    private var focusButton: some View {
        let isOn = library.lens.isPickingFocus
        return Button { library.lens.isPickingFocus.toggle() } label: {
            Label("Choose focus on the photo", systemImage: "scope")
                .font(DarkroomFont.note)
                .foregroundStyle(isOn ? DarkroomTheme.accent : DarkroomTheme.textSecondary)
                .frame(maxHeight: .infinity)
                .padding(.horizontal, 8)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    // MARK: - Controls

    private func isBypassed(_ group: PaletteGroup) -> Bool {
        editor.bypassFilmSimulation && (group == .effects || group == .print || group == .scanner)
    }

    private var controls: some View {
        let isBypassed = isBypassed(workspace.group)
        return GeometryReader { geo in
            content(workspace.group)
                .environment(\.paletteSize, CGSize(width: geo.size.width, height: max(geo.size.height - 18, 60)))
                .padding(.top, 12)
                .opacity(isBypassed ? 0.35 : 1)
                .allowsHitTesting(!isBypassed)
                .overlay {
                    if isBypassed { FilmBypassNotice().frame(maxWidth: 420) }
                }
        }
        .clipped()
        .id(workspace.group)
        .environment(pager)
        .disabled(!library.canEdit)
        .opacity(library.canEdit ? 1 : 0.45)
    }

    @ViewBuilder private func content(_ group: PaletteGroup) -> some View {
        switch group {
        case .raw: ProRAWTabView(viewModel: editor)
        case .film: FilmTabView(viewModel: editor)
        case .lens: lens
        case .effects: EffectsTabView(viewModel: editor)
        case .print: PrintTabView(viewModel: editor)
        case .scanner: ScannerTabView(viewModel: editor)
        }
    }

    // MARK: - Lens

    /// Everything that decides whether, and for which image, the lens controls exist.
    private struct LensKey: Equatable { var isOpen: Bool; var isAvailable: Bool; var revision: Int }

    private var lensKey: LensKey {
        LensKey(isOpen: workspace.group == .lens,
                isAvailable: library.canEdit && editor.isLensEmulationAvailable, revision: editor.sourceRevision)
    }

    private func updateLens() {
        let key = lensKey
        if key.isOpen, key.isAvailable {
            library.lens.open(for: editor)
        } else if !key.isOpen {
            // Kept for the way back, so looking at another tab does not estimate the depth again.
            library.lens.isPickingFocus = false
            library.lens.commitPending(to: editor)
            library.lens.closeIfOutdated(for: editor)
        }
    }

    @ViewBuilder private var lens: some View {
        if editor.originalUIImage != nil, !editor.isDecodingRAW, !editor.hasOpticalEXIF {
            Text("Lens unavailable · Missing optical EXIF")
                .font(DarkroomFont.note)
                .foregroundStyle(DarkroomTheme.textSecondary)
                .padding(.horizontal, PaletteMetrics.margin)
        } else if let studio = library.lens.studio {
            LensStudioView(editorViewModel: editor, studioVM: studio)
                .id(ObjectIdentifier(studio))
        } else {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity)
        }
    }
}
