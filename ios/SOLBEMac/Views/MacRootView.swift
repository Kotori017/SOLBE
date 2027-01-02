import PhotosUI
import SOLBELibrary
import SwiftUI

struct MacRootView: View {
    @Bindable var library: LibraryController
    @Bindable var workspace: Workspace
    @State private var pickedItems: [PhotosPickerItem] = []
    @State private var isDropTarget = false

    private var editor: EditorViewModel { library.editor }

    var body: some View {
        VStack(spacing: 0) {
            if !workspace.isPhotoOnly {
                topBar
                Rectangle().fill(DarkroomTheme.border).frame(height: 0.5)
            }
            GeometryReader { geo in workArea(geo.size) }
        }
        .background(DarkroomTheme.background)
        .background(EditObserver(library: library))
        .frame(minWidth: 940, minHeight: 600)
        .overlay {
            if isDropTarget {
                Rectangle().strokeBorder(DarkroomTheme.accent, lineWidth: 2).allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            Task { await library.add(urls) }
            return true
        } isTargeted: { isDropTarget = $0 }
        .onOpenURL { url in Task { await library.add([url]) } }
        .photosPicker(isPresented: $workspace.showsPhotosPicker, selection: $pickedItems, matching: .images,
                      preferredItemEncoding: .current, photoLibrary: .shared())
        .onChange(of: pickedItems) { _, items in
            guard !items.isEmpty else { return }
            pickedItems = []
            Task { await library.addFromPhotos(items) }
        }
        .modifier(Dialogs(library: library, workspace: workspace))
    }

    /// Photo list, photo and scopes side by side; the controls below them over the full width.
    private func workArea(_ size: CGSize) -> some View {
        let showsPanels = workspace.showsPanels && !workspace.isPhotoOnly
        return VStack(spacing: 0) {
            HStack(spacing: 0) {
                if showsPanels, workspace.showsFilmstrip {
                    SidebarView(library: library, workspace: workspace)
                    ResizeHandle(axis: .horizontal, value: $workspace.filmstripWidth,
                                 range: Workspace.filmstripWidths, direction: 1)
                }
                MacCanvasView(library: library, workspace: workspace)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                if showsPanels, editor.showHistogram {
                    ResizeHandle(axis: .horizontal, value: $workspace.scopesWidth, range: Workspace.scopesWidths)
                    // A small window keeps more room for the photo than for the scopes.
                    ScopePanel(library: library, workspace: workspace)
                        .frame(width: min(workspace.scopesWidth, size.width * 0.38))
                }
            }
            if showsPanels {
                if workspace.showsPalette {
                    ResizeHandle(axis: .vertical, value: $workspace.paletteHeight, range: Workspace.paletteHeights)
                } else {
                    Rectangle().fill(DarkroomTheme.border).frame(height: 1)
                }
                PaletteView(library: library, workspace: workspace, height: min(workspace.paletteHeight, size.height * 0.55))
            }
        }
    }

    // MARK: - Top bar

    private var topBar: some View {
        HStack(spacing: 14) {
            Menu {
                AddPhotoItems(library: library, workspace: workspace)
                Divider()
                Button { workspace.showsBenchmark = true } label: {
                    Label("Benchmark", systemImage: "gauge.with.dots.needle.67percent")
                }
                Button { workspace.showsAbout = true } label: { Label("About & Licenses", systemImage: "info.circle") }
            } label: {
                Text("Import")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(DarkroomTheme.textPrimary)
                    .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .disabled(library.isLocked)

            if let photo = library.selected {
                Text(photo.name)
                    .font(.system(size: 12))
                    .foregroundStyle(DarkroomTheme.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            if library.canEdit {
                Button { workspace.showsPhotoInfo = true } label: {
                    SourceTelemetryLabel(viewModel: editor).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .fixedSize()
                .accessibilityLabel("Photo Info")
            }
            Spacer(minLength: 4)

            SpeedWarning(exports: library.exports)
            ExportStatus(exports: library.exports)
            Button { library.canvas.isOriginalPinned.toggle() } label: {
                Text("Original")
                    .foregroundStyle(library.canvas.isOriginalPinned ? DarkroomTheme.accent : DarkroomTheme.textSecondary)
                    .contentShape(Rectangle())
            }
            .disabled(!library.canEdit)
            Button {
                DarkroomHaptics.detent()
                library.reset()
            } label: {
                Text("Reset").foregroundStyle(DarkroomTheme.textSecondary).contentShape(Rectangle())
            }
            .disabled(!library.canEdit)
            Button {
                // ⌥-click exports like the last time; without a last time the sheet opens.
                if !NSEvent.modifierFlags.contains(.option) || !library.exportLikeLastTime() { workspace.showsExport = true }
            } label: {
                Text("Export")
                    .fontWeight(.semibold)
                    .foregroundStyle(library.canExport ? DarkroomTheme.accent : DarkroomTheme.textMuted)
                    .contentShape(Rectangle())
            }
            .disabled(!library.canExport)
            .help("⌥-click: export with the previous settings")
        }
        .font(.system(size: 14, weight: .medium))
        .buttonStyle(.plain)
        .padding(.horizontal, 14)
        .frame(height: 40)
        .background(DarkroomTheme.background)
    }
}

/// Shared by the top bar's Import menu and the File menu.
struct AddPhotoItems: View {
    var library: LibraryController
    var workspace: Workspace

    var body: some View {
        Button { library.chooseFiles() } label: { Label("Add Photos…", systemImage: "folder") }
            .keyboardShortcut("o")
        Button { workspace.showsPhotosPicker = true } label: {
            Label("Photos Library", systemImage: "photo.on.rectangle.angled")
        }
        Button { library.addTestChart() } label: { Label("Test Chart", systemImage: "photo") }
    }
}

/// Watches the settings without redrawing the window on every slider step.
private struct EditObserver: View {
    var library: LibraryController

    var body: some View {
        Color.clear
            .onChange(of: library.editor.captureEdit()) { library.editChanged() }
            .onChange(of: library.editor.renderedUIImage.map(ObjectIdentifier.init)) { library.previewChanged() }
    }
}

private struct Dialogs: ViewModifier {
    @Bindable var library: LibraryController
    @Bindable var workspace: Workspace

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $workspace.showsExport) { ExportSheetView(viewModel: library.editor, library: library) }
            .sheet(isPresented: $workspace.showsPhotoInfo) {
                PhotoInfoSheetView(viewModel: library.editor).frame(width: 460, height: 560)
            }
            .sheet(isPresented: $workspace.showsAbout) { AboutSheetView().frame(width: 520, height: 600) }
            .sheet(isPresented: $workspace.showsBenchmark) {
                BenchmarkSheetView(viewModel: library.editor).frame(width: 560, height: 680)
            }
            .sheet(isPresented: $workspace.showsShortcuts) { ShortcutsSheet() }
            .confirmationDialog("Remove this photo from the list?", isPresented: Binding(
                get: { library.pendingRemoval != nil },
                set: { if !$0 { library.pendingRemoval = nil } }
            )) {
                Button("Remove", role: .destructive) {
                    if let id = library.pendingRemoval { library.remove(id) }
                    library.pendingRemoval = nil
                }
                Button("Cancel", role: .cancel) { library.pendingRemoval = nil }
            } message: {
                Text("Its edits will be deleted. The original photo is not changed.")
            }
            .alert("Error", isPresented: Binding(
                get: { library.editor.errorMessage != nil },
                set: { if !$0 { library.editor.errorMessage = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(library.editor.errorMessage ?? "")
            }
            .alert("Some Photos Could Not Be Exported", isPresented: Binding(
                get: { library.exports.problems != nil },
                set: { if !$0 { library.exports.problems = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(library.exports.problems ?? "")
            }
    }
}

/// Hairline between two panels that can be dragged to resize the second one, or with `direction` 1 the first.
struct ResizeHandle: View {
    let axis: Axis
    @Binding var value: CGFloat
    let range: ClosedRange<CGFloat>
    var direction: CGFloat = -1
    @State private var startValue: CGFloat?

    var body: some View {
        Rectangle()
            .fill(DarkroomTheme.border)
            .frame(width: axis == .horizontal ? 1 : nil, height: axis == .vertical ? 1 : nil)
            .overlay {
                Color.clear
                    .frame(width: axis == .horizontal ? 9 : nil, height: axis == .vertical ? 9 : nil)
                    .contentShape(Rectangle())
                    .pointerStyle(axis == .horizontal ? .columnResize : .rowResize)
                    .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                        .onChanged { drag in
                            let start = startValue ?? value
                            startValue = start
                            let delta = axis == .horizontal ? drag.translation.width : drag.translation.height
                            value = min(max(start + direction * delta, range.lowerBound), range.upperBound)
                        }
                        .onEnded { _ in startValue = nil })
            }
            .zIndex(1)
    }
}
