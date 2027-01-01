import SwiftUI

/// The iPhone's control tabs, stacked in one column that opens and closes section by section.
struct InspectorView: View {
    @Bindable var library: LibraryController
    @Bindable var workspace: Workspace

    private var editor: EditorViewModel { library.editor }

    var body: some View {
        GeometryReader { geo in panel(height: geo.size.height) }
            .background(DarkroomTheme.panel)
            .onChange(of: lensKey, initial: true) { updateLens() }
            .onChange(of: library.lens.studio?.draft) { library.lens.draftChanged(in: editor) }
            .onChange(of: library.lens.studio?.currentDepthKey) { library.lens.depthChanged(in: editor) }
            .onChange(of: editor.lensSettings) { library.lens.settingsChanged(in: editor) }
    }

    private func panel(height: CGFloat) -> some View {
        VStack(spacing: 0) {
            if editor.showHistogram {
                ScopePanel(library: library, workspace: workspace, maxHeight: height * 0.6)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(InspectorGroup.allCases) { group in
                            section(group).id(group)
                            line
                        }
                    }
                    .environment(\.controlScroll, proxy)
                }
                .onChange(of: workspace.revealedGroup, initial: true) { _, group in
                    guard let group else { return }
                    workspace.revealedGroup = nil
                    // Wait for the opened section to be laid out.
                    DispatchQueue.main.async { withAnimation { proxy.scrollTo(group, anchor: .top) } }
                }
            }
            .disabled(!library.canEdit)
            .opacity(library.canEdit ? 1 : 0.45)
        }
    }

    private var line: some View {
        Rectangle().fill(DarkroomTheme.border).frame(height: 0.5)
    }

    private func isFilmOnly(_ group: InspectorGroup) -> Bool {
        group == .effects || group == .print || group == .scanner
    }

    private func section(_ group: InspectorGroup) -> some View {
        let isOpen = workspace.openGroups.contains(group)
        let isBypassed = editor.bypassFilmSimulation && isFilmOnly(group)
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                DarkroomHaptics.tick()
                withAnimation(.easeOut(duration: 0.16)) {
                    if isOpen { workspace.openGroups.remove(group) } else { workspace.openGroups.insert(group) }
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .rotationEffect(.degrees(isOpen ? 90 : 0))
                    Text(group.title)
                        .font(.system(size: 12, weight: isOpen ? .semibold : .medium, design: .monospaced))
                        .textCase(.uppercase)
                        .tracking(0.8)
                    if group == .lens, editor.lensSettings.isActive {
                        Circle().fill(DarkroomTheme.accent).frame(width: 5, height: 5)
                    }
                    Spacer()
                }
                .foregroundStyle(isOpen ? DarkroomTheme.textPrimary : DarkroomTheme.textSecondary)
                .opacity(isBypassed && !isOpen ? 0.72 : 1)
                .padding(.horizontal, 16)
                .frame(minHeight: 40)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isOpen {
                VStack(alignment: .leading, spacing: 12) {
                    if isBypassed { FilmBypassNotice() }
                    content(group)
                        .opacity(isBypassed ? 0.45 : 1)
                        .allowsHitTesting(!isBypassed)
                }
                .padding(.horizontal, 16)
                .padding(.top, 4)
                .padding(.bottom, 18)
            }
        }
    }

    @ViewBuilder private func content(_ group: InspectorGroup) -> some View {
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
        LensKey(isOpen: workspace.openGroups.contains(.lens),
                isAvailable: library.canEdit && editor.isLensEmulationAvailable, revision: editor.sourceRevision)
    }

    private func updateLens() {
        let key = lensKey
        if key.isOpen, key.isAvailable {
            library.lens.open(for: editor)
        } else if !key.isOpen {
            library.lens.commitPending(to: editor)
            library.lens.close()
        }
    }

    @ViewBuilder private var lens: some View {
        if editor.originalUIImage != nil, !editor.isDecodingRAW, !editor.hasOpticalEXIF {
            Text("Lens unavailable · Missing optical EXIF")
                .font(DarkroomFont.note)
                .foregroundStyle(DarkroomTheme.textSecondary)
        } else if let studio = library.lens.studio {
            if studio.draft.isActive {
                DarkroomToggle(title: "Choose focus on the photo", isOn: Binding(
                    get: { library.lens.isPickingFocus },
                    set: { library.lens.isPickingFocus = $0 }
                ))
            }
            LensStudioView(editorViewModel: editor, studioVM: studio)
                .id(ObjectIdentifier(studio))
        } else {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity)
        }
    }
}
