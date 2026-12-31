import SOLBELibrary
import SwiftUI

/// The photo, as large as the window allows, with the iPhone canvas's status pills and buttons.
struct MacCanvasView: View {
    @Bindable var library: LibraryController
    var workspace: Workspace
    @Environment(\.displayScale) private var displayScale

    private var editor: EditorViewModel { library.editor }
    private var canvas: CanvasModel { library.canvas }
    private var hasPhoto: Bool { library.loadedID != nil && editor.originalUIImage != nil }
    private var problem: LibraryController.Problem? { library.index.selectedID.flatMap { library.problems[$0] } }
    private var showsDepth: Bool {
        library.lens.studio?.showDepthOverlay == true && library.lens.studio?.depthOverlayImage != nil
    }

    private var image: UIImage? {
        if canvas.showsOriginal { return editor.originalUIImage }
        if showsDepth { return library.lens.studio?.depthOverlayImage }
        return editor.renderedUIImage ?? editor.originalUIImage
    }

    /// Full-resolution size of what is on screen; the original is not cropped to the film format.
    private var photoSize: CGSize {
        guard hasPhoto else { return .zero }
        let frame = editor.nativeFilmFrameDimensions
        if canvas.showsOriginal || showsDepth || frame.width <= 0 {
            return CGSize(width: editor.nativeWidth, height: editor.nativeHeight)
        }
        return CGSize(width: frame.width, height: frame.height)
    }

    private struct Layout: Equatable { var view: CGSize; var photo: CGSize; var scale: CGFloat }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                DarkroomTheme.background
                if library.index.photos.isEmpty {
                    emptyState
                } else if let problem {
                    problemNotice(problem)
                } else if hasPhoto, let image {
                    photo(image, in: geo.size)
                } else {
                    ProgressView().tint(DarkroomTheme.accent)
                }
                if problem == nil, !library.index.photos.isEmpty { overlays }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
            .onChange(of: Layout(view: geo.size, photo: photoSize, scale: displayScale), initial: true) { _, layout in
                canvas.layout(viewSize: layout.view, photoSize: layout.photo,
                              displayScale: layout.scale, editor: editor)
            }
        }
    }

    @ViewBuilder private func photo(_ image: UIImage, in size: CGSize) -> some View {
        let fitted = CanvasGeometry.fittedSize(image: photoSize, in: size)
        Image(uiImage: image)
            .resizable()
            .interpolation(.high)
            .frame(width: fitted.width * canvas.zoom, height: fitted.height * canvas.zoom)
            .position(x: size.width / 2 + canvas.offset.width, y: size.height / 2 + canvas.offset.height)
            .accessibilityLabel(library.selected?.name ?? "")
        CanvasInputView(canvas: canvas, editor: editor, onPick: pickHandler)
        if !canvas.showsOriginal, !showsDepth, library.lens.studio != nil,
           workspace.openGroups.contains(.lens), workspace.showsInspector, !workspace.isPhotoOnly,
           let focus = library.lens.focusInCrop(editor: editor) {
            FocusReticle(isPulsing: library.lens.isPickingFocus, focusMeters: editor.resolvedFocusDistanceMeters)
                .position(CanvasGeometry.viewPoint(for: focus, image: photoSize, in: size,
                                                   zoom: canvas.zoom, offset: canvas.offset))
                .allowsHitTesting(false)
        }
    }

    private var pickHandler: ((CGPoint) -> Void)? {
        guard library.canEdit, library.lens.isPickingFocus, !canvas.showsOriginal, !showsDepth else { return nil }
        return { point in
            guard let uv = CanvasGeometry.normalizedPoint(at: point, image: canvas.photoSize, in: canvas.viewSize,
                                                          zoom: canvas.zoom, offset: canvas.offset) else { return }
            DarkroomHaptics.tick()
            library.lens.setFocus(atCropPoint: uv, editor: editor)
        }
    }

    // MARK: - Overlays

    private var overlays: some View {
        VStack {
            HStack(alignment: .top) {
                status.padding(10)
                Spacer()
                if editor.showHistogram, !workspace.showsInspector || workspace.isPhotoOnly, !canvas.showsOriginal {
                    HistogramView(data: editor.histogram).padding(10)
                }
            }
            .allowsHitTesting(false)
            Spacer()
            HStack(spacing: 8) {
                if hasPhoto {
                    HUDButton(symbol: canvas.showsOriginal ? "eye.fill" : "eye", isOn: canvas.showsOriginal,
                              label: "Show Original") { canvas.isOriginalPinned.toggle() }
                    if let studio = library.lens.studio, studio.hasDepth {
                        HUDButton(symbol: "square.stack.3d.down.right", isOn: studio.showDepthOverlay,
                                  label: "Toggle Depth Map") { studio.toggleDepthOverlay() }
                    }
                }
                Spacer()
                if isMagnified { note("Magnified preview") }
                if canvas.isZoomed {
                    Button { canvas.setZoom(1, editor: editor) } label: { noteText(Text(verbatim: "\(canvas.percent)%")) }
                        .buttonStyle(.plain)
                        .help("Fit")
                }
                HUDButton(symbol: "chart.bar.fill", isOn: editor.showHistogram, label: "Histogram") {
                    editor.showHistogram.toggle()
                }
                if hasPhoto {
                    HUDButton(
                        symbol: workspace.isPhotoOnly ? "arrow.down.right.and.arrow.up.left"
                            : "arrow.up.left.and.arrow.down.right",
                        isOn: workspace.isPhotoOnly,
                        label: workspace.isPhotoOnly ? "Exit Fullscreen" : "Fullscreen Preview"
                    ) { workspace.togglePhotoOnly() }
                }
            }
            .padding(10)
        }
    }

    @ViewBuilder private var status: some View {
        if canvas.showsOriginal {
            DarkroomBadge(text: "Original", color: DarkroomTheme.accent)
        } else if editor.isDownloadingRAWResources {
            DarkroomStatusPill(text: "Downloading RAW Model…")
        } else if editor.isDecodingRAW {
            DarkroomStatusPill(text: editor.sourceKind.isRAW && library.canEdit ? "Decoding RAW…" : "Preparing photo…")
        } else if let stage = library.lens.studio?.depthStage {
            DarkroomStatusPill(text: stage == .preparing
                ? "Preview · \(library.lens.studio?.previewModel ?? "") · Preparing input…"
                : "Preview · \(library.lens.studio?.previewModel ?? "") · Estimating depth…")
        } else if showsDepth {
            DarkroomBadge(text: "Depth Map", color: DarkroomTheme.rawBlue)
        } else if editor.isApplyingLens {
            DarkroomStatusPill(text: "Applying Lens…")
        } else if let text = editor.renderTimingLabel, hasPhoto {
            DarkroomTimingPill(text: text, isRendering: editor.isRendering)
        }
    }

    /// The preview has fewer pixels than the screen area it covers.
    private var isMagnified: Bool {
        guard canvas.isZoomed, !editor.isDecodingRAW, !editor.isRendering, let image else { return false }
        return image.size.width < canvas.fittedSize.width * canvas.zoom * displayScale * 0.95
    }

    private func note(_ text: LocalizedStringKey) -> some View { noteText(Text(text)) }

    private func noteText(_ text: Text) -> some View {
        text
            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
            .monospacedDigit()
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Color.black.opacity(0.62), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            .foregroundStyle(DarkroomTheme.textPrimary)
            .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous)
                .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.5))
    }

    // MARK: - Nothing to show

    private var emptyState: some View {
        message(symbol: "film.stack", title: "No Image Loaded", detail: "Drop photos or a folder here, or press ⌘O") {
            Button("Add Photos…") { library.chooseFiles() }
        }
    }

    private func problemNotice(_ problem: LibraryController.Problem) -> some View {
        message(
            symbol: "exclamationmark.triangle",
            title: problem == .missing ? "The original file was not found" : "This photo could not be opened",
            detail: problem == .missing ? "It may have been moved, or its drive is not connected. Your edits are kept."
                : "The file may be damaged or in an unsupported format."
        ) {
            if let id = library.index.selectedID, library.isOriginalInFinder(id) {
                Button("Locate File…") { library.locate(id) }
            }
        }
    }

    private func message(symbol: String, title: LocalizedStringKey, detail: LocalizedStringKey,
                         @ViewBuilder action: () -> some View) -> some View {
        VStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 38)).foregroundStyle(DarkroomTheme.textMuted)
            Text(title).font(DarkroomFont.action).foregroundStyle(DarkroomTheme.textPrimary)
            Text(detail).font(DarkroomFont.note).foregroundStyle(DarkroomTheme.textSecondary)
                .multilineTextAlignment(.center)
            action()
        }
        .padding(32)
    }
}

/// Small square button on the canvas, drawn like the iPhone's.
struct HUDButton: View {
    let symbol: String
    let isOn: Bool
    let label: LocalizedStringKey
    let action: () -> Void

    var body: some View {
        Button {
            DarkroomHaptics.tick()
            action()
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .medium))
                .frame(width: 28, height: 26)
                .background(isOn ? DarkroomTheme.accentMuted : Color.black.opacity(0.62),
                            in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                .foregroundStyle(isOn ? DarkroomTheme.accent : DarkroomTheme.textPrimary)
                .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .strokeBorder(isOn ? DarkroomTheme.accent.opacity(0.55) : Color.white.opacity(0.16), lineWidth: 0.5))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .help(label)
    }
}
