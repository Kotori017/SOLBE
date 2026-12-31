import OpticalBokehKit
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

struct LensStudioView: View {
    @Bindable var editorViewModel: EditorViewModel
    #if os(iOS)
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    #endif

    @State internal var studioVM: LensStudioViewModel
    @State internal var showOpticalCharacter = false
    @State internal var showModelImporter = false
    @State internal var pendingDeletion: LensStudioViewModel.InstalledItem?
    /// "Imported Data" starts folded each time Lens Studio opens.
    @State internal var isInstalledDataCollapsed = true

    internal func quickFStops(for minF: Double) -> [Double] {
        var stops: [Double] = [minF]
        for s in [1.4, 2.0, 2.8, 4.0, 5.6] where s > minF + 0.05 {
            stops.append(s)
        }
        return stops
    }

    internal func formatFNumber(_ f: Double) -> String {
        f < 1.0 ? String(format: "f/%.2f", f) : String(format: "f/%.1f", f)
    }

    init(editorViewModel: EditorViewModel, snapshot: EditorViewModel.LensStudioInputSnapshot) {
        self.editorViewModel = editorViewModel
        self._studioVM = State(initialValue: LensStudioViewModel(snapshot: snapshot))
    }

    #if os(macOS)
    /// The Mac shows only the controls, inside its inspector; the main canvas shows the photo.
    init(editorViewModel: EditorViewModel, studioVM: LensStudioViewModel) {
        self.editorViewModel = editorViewModel
        self._studioVM = State(initialValue: studioVM)
    }

    var body: some View {
        withDialogs(controlsContent)
    }
    #else
    var body: some View {
        withDialogs(studio)
        .preferredColorScheme(.dark)
        .onAppear {
            studioVM.start()
        }
        .onDisappear {
            studioVM.cancelTasks()
            editorViewModel.scheduleExportDepthPreload()
        }
    }

    private var studio: some View {
        VStack(spacing: 0) {
            topBar
            Rectangle()
                .fill(DarkroomTheme.border)
                .frame(height: 0.5)
            workspace
            if editorViewModel.isPreparingExportDepth {
                Text("Export · Preparing H+…")
                    .font(DarkroomFont.note)
                    .foregroundStyle(DarkroomTheme.textSecondary)
                    .padding(.vertical, 4)
            }
        }
        .background(DarkroomTheme.background.ignoresSafeArea())
    }
    #endif

    private func withDialogs(_ content: some View) -> some View {
        content
        .fileImporter(
            isPresented: $showModelImporter,
            allowedContentTypes: DepthModelStore.importContentTypes,
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case .success(let urls):
                studioVM.importDepthModel(from: urls)
            case .failure(let error):
                studioVM.errorMessage = DepthModelStore.describe(error)
            }
        }
        .alert("Error", isPresented: Binding(
            get: { studioVM.errorMessage != nil },
            set: { if !$0 { studioVM.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(studioVM.errorMessage ?? "")
        }
    }

    #if os(iOS)
    // MARK: - Top Bar

    private var topBar: some View {
        HStack(spacing: 12) {
            Button {
                DarkroomHaptics.tick()
                if let depthTex = studioVM.currentDepthTexture,
                   let depthKey = studioVM.currentDepthKey {
                    editorViewModel.cacheDepthTexture(depthTex, for: depthKey)
                }
                dismiss()
            } label: {
                Text("Cancel")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(DarkroomTheme.textSecondary)
                    .padding(.vertical, 4)
            }
            .buttonStyle(.plain)

            Spacer(minLength: 4)

            VStack(spacing: 1) {
                Text(headerTitle)
                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                    .tracking(0.6)
                    .foregroundStyle(studioVM.draft.isActive ? DarkroomTheme.textPrimary : DarkroomTheme.textSecondary)
                    .lineLimit(1)
                Text("RAW LENS EMULATION")
                    .font(.system(size: 9, weight: .medium, design: .monospaced))
                    .tracking(0.8)
                    .foregroundStyle(DarkroomTheme.textMuted)
            }

            Spacer(minLength: 4)

            Button {
                DarkroomHaptics.detent()
                guard studioVM.canApply else { return }
                editorViewModel.commitLensSettings(
                    studioVM.draft,
                    depthTexture: studioVM.currentDepthTexture,
                    depthKey: studioVM.currentDepthKey,
                    resolvedFocusMeters: studioVM.resolvedFocusMeters
                )
                dismiss()
            } label: {
                Text("Done")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(DarkroomTheme.accent)
                    .padding(.vertical, 4)
            }
            .buttonStyle(.plain)
            .disabled(!studioVM.canApply)
            .opacity(studioVM.canApply ? 1 : 0.45)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(DarkroomTheme.background)
    }

    private var headerTitle: String {
        guard let entry = studioVM.draft.selectedEntry else {
            return String(localized: "Lens off")
        }
        return "\(entry.shortName) · \(formatFNumber(studioVM.draft.fNumber))"
    }

    // MARK: - Responsive Workspace

    private var workspace: some View {
        GeometryReader { geo in
            if horizontalSizeClass == .regular || verticalSizeClass == .compact {
                HStack(spacing: 0) {
                    LensStudioCanvasView(studioVM: studioVM)
                        .clipped()
                        .contentShape(Rectangle())
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    Rectangle()
                        .fill(DarkroomTheme.border)
                        .frame(width: 0.5)
                    controlsPanel
                        .frame(width: horizontalSizeClass == .regular ? 370 : min(340, geo.size.width * 0.42))
                }
            } else {
                VStack(spacing: 0) {
                    LensStudioCanvasView(studioVM: studioVM)
                        .clipped()
                        .contentShape(Rectangle())
                        .frame(height: max(230, geo.size.height * 0.49))
                    Rectangle()
                        .fill(DarkroomTheme.border)
                        .frame(height: 0.5)
                    controlsPanel
                        .frame(maxHeight: .infinity)
                }
            }
        }
    }
    #endif
}
