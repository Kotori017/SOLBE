import SOLBELibrary
import SwiftUI

/// The photo list in the left panel.
struct FilmstripView: View {
    @Bindable var library: LibraryController
    var workspace: Workspace

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                LazyVStack(spacing: 6) {
                    ForEach(library.index.photos) { photo in
                        FilmstripCell(library: library, photo: photo, width: workspace.filmstripWidth - 24)
                            .id(photo.id)
                    }
                }
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity)
            }
            .scrollIndicators(.automatic)
            .onChange(of: library.index.selectedID, initial: true) { _, id in
                guard let id else { return }
                withAnimation(.easeOut(duration: 0.18)) { proxy.scrollTo(id, anchor: .center) }
            }
        }
    }
}

/// Fit, 100% and 200%, on the canvas.
struct ZoomButtons: View {
    var library: LibraryController

    private var canvas: CanvasModel { library.canvas }

    var body: some View {
        HStack(spacing: 4) {
            zoomButton(Text("Fit"), isOn: !canvas.isZoomed) { canvas.setZoom(1, editor: library.editor) }
            ForEach([100, 200], id: \.self) { percent in
                zoomButton(Text(verbatim: "\(percent)%"), isOn: canvas.isZoomed && canvas.percent == percent) {
                    canvas.setZoom(canvas.actualSizeZoom * CGFloat(percent) / 100, editor: library.editor)
                }
            }
        }
        .disabled(library.loadedID == nil)
    }

    private func zoomButton(_ title: Text, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            title
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 7)
                .frame(height: 26)
                .foregroundStyle(isOn ? DarkroomTheme.accent : DarkroomTheme.textPrimary)
                .background(isOn ? DarkroomTheme.accentMuted : Color.black.opacity(0.62), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct FilmstripCell: View {
    @Bindable var library: LibraryController
    let photo: PhotoRecord
    let width: CGFloat

    private var isSelected: Bool { library.index.selectedID == photo.id }
    private var isPicked: Bool { library.selection.picked.contains(photo.id) }

    var body: some View {
        let image = library.thumbnails[photo.id]
        Button { library.click(photo.id, modifiers: NSEvent.modifierFlags) } label: {
            ZStack {
                DarkroomTheme.card
                if let image {
                    Image(decorative: image, scale: 1).resizable().scaledToFit()
                } else {
                    Image(systemName: "photo").foregroundStyle(DarkroomTheme.textMuted)
                }
            }
            .frame(width: width, height: width * 0.7)
            .overlay(alignment: .bottomTrailing) {
                if library.problems[photo.id] != nil {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11)).foregroundStyle(DarkroomTheme.accent).padding(4)
                        .accessibilityLabel("The original file was not found")
                } else if photo.isEdited {
                    Circle().fill(DarkroomTheme.accent).frame(width: 6, height: 6)
                        .shadow(color: .black, radius: 1).padding(5)
                        .accessibilityLabel("Modified")
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous)
                .strokeBorder(isSelected ? DarkroomTheme.accent : isPicked ? DarkroomTheme.textPrimary.opacity(0.75) : DarkroomTheme.border,
                              lineWidth: isSelected || isPicked ? 2 : 0.5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(photo.name)
        .accessibilityLabel(photo.name)
        .accessibilityAddTraits(isSelected || isPicked ? .isSelected : [])
        .task(id: image == nil) { await library.requestThumbnail(photo.id) }
        .contextMenu {
            if library.isOriginalInFinder(photo.id) {
                Button("Show in Finder") { library.revealInFinder(photo.id) }
                Button("Locate File…") { library.locate(photo.id) }
                Divider()
            }
            Button("Remove from List…") { library.pendingRemoval = photo.id }
        }
        .disabled(library.isLocked)
    }
}
