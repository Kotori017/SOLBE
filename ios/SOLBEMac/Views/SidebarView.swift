import SOLBELibrary
import SwiftUI

/// The left panel: the photo list or the saved stills.
struct SidebarView: View {
    var library: LibraryController
    @Bindable var workspace: Workspace

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                tab("Photos", .photos)
                tab("Gallery", .gallery)
            }
            .frame(height: 30)
            Rectangle().fill(DarkroomTheme.border).frame(height: 0.5)
            switch workspace.sidebar {
            case .photos: FilmstripView(library: library, workspace: workspace)
            case .gallery: GalleryView(library: library, width: workspace.filmstripWidth)
            }
        }
        .frame(width: workspace.filmstripWidth)
        .frame(maxHeight: .infinity)
        .background(DarkroomTheme.panel)
    }

    private func tab(_ title: LocalizedStringKey, _ tab: SidebarTab) -> some View {
        let isOn = workspace.sidebar == tab
        return Button { workspace.sidebar = tab } label: {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .foregroundStyle(isOn ? DarkroomTheme.accent : DarkroomTheme.textSecondary)
                .padding(.horizontal, 2)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .bottom) {
                    if isOn { Rectangle().fill(DarkroomTheme.accent).frame(height: 1.5) }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

private struct GalleryView: View {
    var library: LibraryController
    let width: CGFloat
    @State private var showsItems = false
    @State private var renamed: UUID?
    @State private var name = ""
    @State private var removed: UUID?

    private var gallery: StillGallery { library.gallery }
    private var cardWidth: CGFloat { min(width - 30, 180) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                Button { Task { await library.saveStill() } } label: {
                    Label("Save Still", systemImage: "plus")
                        .font(.system(size: 11, weight: .medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .frame(maxWidth: .infinity, minHeight: 24)
                        .background(DarkroomTheme.card, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                        .contentShape(Rectangle())
                }
                .disabled(!library.canEdit)
                .help("Save Still")
                Button { showsItems.toggle() } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 11))
                        .frame(width: 24, height: 24)
                        .background(DarkroomTheme.card, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                        .contentShape(Rectangle())
                }
                .help("Gallery Settings")
                .accessibilityLabel("Gallery Settings")
                .popover(isPresented: $showsItems, arrowEdge: .trailing) { StillItemsView(library: library) }
            }
            .buttonStyle(.plain)
            .foregroundStyle(DarkroomTheme.textPrimary)
            .padding(8)

            if gallery.stills.isEmpty {
                Text("Save the look of a photo here and apply it to others.")
                    .font(DarkroomFont.note)
                    .foregroundStyle(DarkroomTheme.textMuted)
                    .multilineTextAlignment(.center)
                    .padding(12)
                Spacer(minLength: 0)
            } else {
                ScrollView(.vertical) {
                    LazyVStack(spacing: cardWidth * 0.15) {
                        ForEach(gallery.stills) { card($0) }
                    }
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .alert("Rename Still", isPresented: Binding(get: { renamed != nil }, set: { if !$0 { renamed = nil } })) {
            TextField("Name", text: $name)
            Button("OK") {
                if let renamed { library.changeStill { try $0.rename(renamed, to: name) } }
                renamed = nil
            }
            Button("Cancel", role: .cancel) { renamed = nil }
        }
        .confirmationDialog("Delete this still?", isPresented: Binding(
            get: { removed != nil }, set: { if !$0 { removed = nil } }
        )) {
            Button("Delete", role: .destructive) {
                if let removed { library.changeStill { try $0.remove(removed) } }
                removed = nil
            }
            Button("Cancel", role: .cancel) { removed = nil }
        } message: {
            Text("Photos it was applied to stay as they are.")
        }
    }

    private func card(_ still: StillRecord) -> some View {
        Button { library.applyStill(still.id) } label: {
            StillCard(still: still, width: cardWidth, isCurrent: gallery.currentID == still.id && library.loadedID != nil)
        }
        .buttonStyle(.plain)
        .help(still.name)
        .contextMenu {
            Button("Rename…") {
                name = still.name
                renamed = still.id
            }
            Button("Replace with Current Settings") { Task { await library.saveStill(replacing: still.id) } }
                .disabled(!library.canEdit)
            Divider()
            Button("Delete…") { removed = still.id }
        }
    }
}

/// Four colours and a short name; an orange frame marks the still the photo has.
private struct StillCard: View {
    let still: StillRecord
    let width: CGFloat
    let isCurrent: Bool

    var body: some View {
        // Proportions of a card 300 wide.
        let unit = width / 300
        ZStack {
            RoundedRectangle(cornerRadius: 24 * unit, style: .continuous).fill(Color(white: 0.2))
            HStack(spacing: 9 * unit) {
                ForEach(still.colors.indices, id: \.self) { index in
                    let color = still.colors[index]
                    Capsule()
                        .fill(color.count == 3 ? Color(.sRGB, red: color[0], green: color[1], blue: color[2]) : .clear)
                        .frame(width: 24 * unit, height: 46 * unit)
                }
            }
            .padding(20 * unit)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            Text(verbatim: still.name)
                .font(.system(size: 45 * unit))
                .foregroundStyle(Color(white: 0.58))
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .padding(.horizontal, 16 * unit)
                .padding(.bottom, 14 * unit)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        }
        .frame(width: width, height: 182 * unit)
        .overlay {
            if isCurrent {
                RoundedRectangle(cornerRadius: 36 * unit, style: .continuous)
                    .strokeBorder(DarkroomTheme.accent, lineWidth: max(1.5, 6 * unit))
                    .padding(-12 * unit)
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(still.name)
        .accessibilityAddTraits(isCurrent ? [.isButton, .isSelected] : .isButton)
    }
}

/// The gallery's own settings, shared by all stills: what applying one changes.
struct StillItemsView: View {
    var library: LibraryController

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Gallery Settings").font(DarkroomFont.section).foregroundStyle(DarkroomTheme.textPrimary)
            Text("Settings that every still applies").font(DarkroomFont.note).foregroundStyle(DarkroomTheme.textSecondary)
                .padding(.bottom, 4)
            ForEach(StillItem.allCases) { item in
                DarkroomToggle(title: item.title, isOn: Binding(
                    get: { library.gallery.items.contains(item) },
                    set: { library.setStillItem(item, $0) }
                ))
            }
            Text("Stills keep all settings. What is off here stays as it is on the photo.")
                .font(DarkroomFont.note)
                .foregroundStyle(DarkroomTheme.textMuted)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 4)
        }
        .padding(14)
        .frame(width: 270)
        .background(DarkroomTheme.panel)
    }
}
