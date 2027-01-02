import SOLBELibrary
import SwiftUI

/// Up to two scopes beside the photo, filling the height between them.
struct ScopePanel: View {
    var library: LibraryController
    @Bindable var workspace: Workspace

    private var editor: EditorViewModel { library.editor }

    private struct Input: Equatable {
        var image: ObjectIdentifier?
        var options: [ScopeOptions]
    }

    private var image: CGImage? { library.canEdit ? editor.renderedUIImage?.cgImage : nil }

    var body: some View {
        GeometryReader { geo in
            let isSplit = workspace.scopes.count > 1, first = geo.size.height * workspace.scopeSplit
            VStack(spacing: 0) {
                ForEach($workspace.scopes) { $slot in
                    let isFirst = slot.id == workspace.scopes.first?.id
                    ScopeCard(slot: $slot, library: library, workspace: workspace, result: result(for: slot.id))
                        .frame(height: isSplit && isFirst ? first : nil)
                    if isSplit, isFirst {
                        ResizeHandle(axis: .vertical, value: Binding(
                            get: { first }, set: { workspace.scopeSplit = $0 / max(geo.size.height, 1) }
                        ), range: (geo.size.height * 0.2)...(geo.size.height * 0.8), direction: 1)
                    }
                }
            }
        }
        .background(DarkroomTheme.panel)
        .onChange(of: Input(image: image.map { ObjectIdentifier($0) }, options: workspace.scopes.map(\.options)),
                  initial: true) {
            library.scopes.measure(image, options: workspace.scopes.map(\.options))
        }
    }

    private func result(for id: UUID) -> ScopeModel.Result? {
        guard let index = workspace.scopes.firstIndex(where: { $0.id == id }),
              library.scopes.results.indices.contains(index) else { return nil }
        return library.scopes.results[index]
    }
}

private struct ScopeCard: View {
    static let headerHeight: CGFloat = 26

    @Binding var slot: ScopeSlot
    var library: LibraryController
    var workspace: Workspace
    let result: ScopeModel.Result?
    @State private var showsOptions = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Menu {
                    Picker("Scope", selection: $slot.options.kind) {
                        ForEach(ScopeKind.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } label: {
                    HStack(spacing: 4) {
                        Text(slot.options.kind.title).font(DarkroomFont.section)
                        Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
                    }
                    .foregroundStyle(DarkroomTheme.textSecondary)
                    .contentShape(Rectangle())
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                if slot.options.kind == .vectorscope, slot.options.zooms2x {
                    Text(verbatim: "2×").font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(DarkroomTheme.accent)
                }
                Spacer()
                if workspace.scopes.count < 2 {
                    button("plus", "Add Scope") { workspace.addScope() }
                }
                button("slider.horizontal.3", "Scope Options") { showsOptions.toggle() }
                    .popover(isPresented: $showsOptions, arrowEdge: .leading) { ScopeOptionsView(options: $slot.options) }
                button("xmark", "Close Scope") { workspace.closeScope(slot.id, editor: library.editor) }
            }
            .frame(height: Self.headerHeight)
            ScopePlot(options: slot.options, result: result, library: library)
                .frame(maxHeight: .infinity)
        }
        .padding(.horizontal, 14)
        .padding(.top, 2)
        .padding(.bottom, 12)
    }

    private func button(_ symbol: String, _ label: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(DarkroomTheme.textSecondary)
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }
}

/// Follows the pointer without redrawing the panel around it.
private struct ScopePlot: View {
    let options: ScopeOptions
    let result: ScopeModel.Result?
    var library: LibraryController

    private var pointer: (color: SIMD3<Float>, u: Double)? {
        guard result != nil, let point = library.canvas.pointer, !library.canvas.showsOriginal,
              library.lens.studio?.showDepthOverlay != true, let frame = library.scopes.frame else { return nil }
        return (frame.color(u: point.x, v: point.y), Double(point.x))
    }

    var body: some View {
        ScopeView(options: options, result: result, space: library.scopes.frame?.space ?? .displayP3, pointer: pointer)
    }
}

extension ScopeKind {
    var title: LocalizedStringKey {
        switch self {
        case .histogram: return "Histogram"
        case .waveform: return "Waveform"
        case .parade: return "Parade"
        case .vectorscope: return "Vectorscope"
        case .chromaticity: return "CIE Chromaticity"
        }
    }
}
