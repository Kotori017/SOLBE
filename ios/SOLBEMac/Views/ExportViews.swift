import SOLBELibrary
import SwiftUI

extension ExportScope {
    var title: LocalizedStringKey {
        switch self {
        case .open: return "Open Photo"
        case .selected: return "Selected Photos"
        case .changed: return "Changed Since Last Export"
        case .edited: return "All Edited Photos"
        case .all: return "All Photos in the List"
        }
    }
}

/// Which photos the export is for, with how many each choice means.
struct ExportScopeSection: View {
    var library: LibraryController
    @Binding var scope: ExportScope

    var body: some View {
        DarkroomSection(title: "Photos to Export", showTopDivider: false) {
            VStack(spacing: 0) {
                ForEach(ExportScope.allCases, id: \.self) { choice in row(choice) }
            }
            if scope != .open {
                Text("Each photo is exported with its own settings. Files with the same name are numbered.")
                    .font(DarkroomFont.note)
                    .foregroundStyle(DarkroomTheme.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func row(_ choice: ExportScope) -> some View {
        let count = library.photos(in: choice).count
        let isOn = scope == choice
        return Button { scope = choice } label: {
            HStack(spacing: 9) {
                Image(systemName: isOn ? "circle.inset.filled" : "circle")
                    .foregroundStyle(isOn ? DarkroomTheme.accent : DarkroomTheme.textMuted)
                Text(choice.title)
                    .foregroundStyle(isOn ? DarkroomTheme.textPrimary : DarkroomTheme.textSecondary)
                Spacer(minLength: 8)
                Text("\(count) photos").monospacedDigit().foregroundStyle(DarkroomTheme.textMuted)
            }
            .font(.system(size: 12, weight: .medium))
            .frame(height: 27)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(count == 0)
        .opacity(count == 0 ? 0.45 : 1)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// The folder photos are exported to. The icon opens the dialog to choose another one.
struct ExportFolderRow: View {
    @Binding var folder: URL?

    private var isMissing: Bool { folder.map { !ExportRequest.isFolder($0) } ?? false }

    var body: some View {
        HStack(spacing: 10) {
            Button {
                if let chosen = ExportDestinationPanel.chooseFolder(from: folder) { folder = chosen }
            } label: {
                Image(systemName: "folder")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(DarkroomTheme.textPrimary)
                    .frame(width: 34, height: 30)
                    .background(DarkroomTheme.card, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(DarkroomTheme.borderStrong, lineWidth: 0.5)
                    }
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Choose the Export Folder")
            .accessibilityLabel("Choose the Export Folder")
            if let folder {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: (folder.path as NSString).abbreviatingWithTildeInPath)
                        .foregroundStyle(DarkroomTheme.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(Text(verbatim: folder.path))
                    if isMissing { Text("The export folder was not found.").foregroundStyle(DarkroomTheme.accent) }
                }
            } else {
                Text("No export folder chosen yet").foregroundStyle(DarkroomTheme.textMuted)
            }
            Spacer(minLength: 0)
        }
        .font(.system(size: 12))
    }
}

/// Auto, always on or always off, and what the benchmark says about this Mac.
struct BackgroundExportSettings: View {
    @Bindable var capability: ExportCapability

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            DarkroomSegmentedPicker(
                options: [
                    (value: BackgroundExportMode.automatic, label: String(localized: "Auto")),
                    (value: .always, label: String(localized: "Always On")),
                    (value: .never, label: String(localized: "Always Off")),
                ],
                selection: $capability.mode
            )
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(status)
                    .font(DarkroomFont.note)
                    .foregroundStyle(DarkroomTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if capability.isDiagnosing {
                    ProgressView().controlSize(.mini)
                } else {
                    Button("Check Again") { Task { await capability.diagnose() } }
                        .buttonStyle(.plain)
                        .font(DarkroomFont.note)
                        .foregroundStyle(DarkroomTheme.accent)
                        .fixedSize()
                }
            }
        }
    }

    private var status: String {
        if capability.isDiagnosing { return String(localized: "Checking how fast this Mac is…") }
        guard let diagnosis = capability.diagnosis else { return String(localized: "This Mac has not been checked yet.") }
        let speed = Int(diagnosis.picturesPerSecond.rounded())
        var text: String
        if !diagnosis.isFastEnough {
            text = String(localized: "Editing may slow down while photos are exported (\(speed) pictures a second; 15 are smooth).")
        } else if !diagnosis.hasEnoughMemory {
            text = String(localized: "Memory may run short when editing while photos are exported.")
        } else {
            return String(localized: "This Mac is fast enough to edit while photos are exported (\(speed) pictures a second).")
        }
        if capability.mode == .automatic { text += " " + String(localized: "Editing stops during an export.") }
        return text
    }
}

/// Shown only while background export is forced on and editing may slow down.
struct SpeedWarning: View {
    var exports: ExportQueue
    @State private var isOpen = false

    var body: some View {
        if exports.warnsAboutSpeed {
            Button { isOpen = true } label: {
                Label("May Slow Down", systemImage: "gauge.with.dots.needle.67percent")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(DarkroomTheme.accent)
                    .padding(.horizontal, 7)
                    .frame(height: 22)
                    .background(DarkroomTheme.accentMuted, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                    .contentShape(Rectangle())
            }
            .fixedSize()
            .popover(isPresented: $isOpen, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Edit While Exporting").font(DarkroomFont.section).foregroundStyle(DarkroomTheme.textPrimary)
                    if exports.isShortOfMemory {
                        Text("The photo being exported needs more memory than is free.")
                            .font(DarkroomFont.note).foregroundStyle(DarkroomTheme.accent)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    BackgroundExportSettings(capability: exports.capability)
                }
                .padding(14)
                .frame(width: 320)
                .background(DarkroomTheme.panel)
            }
        }
    }
}

/// Progress in the top bar; a click lists the photos.
struct ExportStatus: View {
    var exports: ExportQueue
    @State private var isOpen = false

    var body: some View {
        if exports.isActive {
            Button { isOpen.toggle() } label: {
                HStack(spacing: 7) {
                    ProgressRing(value: exports.progress)
                    Text(verbatim: "\(min(exports.doneCount + 1, exports.jobs.count)) / \(exports.jobs.count)").monospacedDigit()
                    if exports.blocksEditing { Text("Editing is paused").foregroundStyle(DarkroomTheme.textMuted) }
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(DarkroomTheme.textPrimary)
                .contentShape(Rectangle())
            }
            .fixedSize()
            .accessibilityLabel("Exporting")
            .popover(isPresented: $isOpen, arrowEdge: .bottom) { ExportJobList(exports: exports) }
        } else if exports.justFinished {
            Label("\(exports.succeededCount) exported", systemImage: "checkmark")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(DarkroomTheme.textSecondary)
                .fixedSize()
        }
    }
}

private struct ProgressRing: View {
    let value: Double

    var body: some View {
        ZStack {
            Circle().stroke(DarkroomTheme.borderStrong, lineWidth: 2.5)
            Circle().trim(from: 0, to: max(0.03, min(value, 1)))
                .stroke(DarkroomTheme.accent, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: 14, height: 14)
    }
}

struct ExportJobList: View {
    var exports: ExportQueue

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Export").font(DarkroomFont.section).foregroundStyle(DarkroomTheme.textPrimary)
                Spacer()
                if exports.isActive {
                    Button("Stop All") { exports.stopAll() }
                        .buttonStyle(.plain)
                        .font(DarkroomFont.action)
                        .foregroundStyle(DarkroomTheme.accent)
                }
            }
            .padding(.bottom, 8)
            ScrollView {
                LazyVStack(spacing: 0) { ForEach(exports.jobs) { row($0) } }
            }
            .frame(height: min(CGFloat(exports.jobs.count) * 38, 300))
        }
        .padding(14)
        .frame(width: 320)
        .background(DarkroomTheme.panel)
    }

    private func row(_ job: ExportJob) -> some View {
        HStack(spacing: 9) {
            icon(job).frame(width: 16)
            VStack(alignment: .leading, spacing: 2) {
                Text(job.name).font(.system(size: 12, weight: .medium)).foregroundStyle(DarkroomTheme.textPrimary)
                    .lineLimit(1).truncationMode(.middle)
                if let detail = detail(job) {
                    Text(detail).font(.system(size: 10)).foregroundStyle(DarkroomTheme.textMuted).lineLimit(1)
                }
            }
            Spacer(minLength: 6)
            if job.isOpen {
                Button { exports.stop(job.id) } label: {
                    Image(systemName: "xmark").font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(DarkroomTheme.textSecondary).frame(width: 22, height: 22).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Stop")
            }
        }
        .frame(height: 38)
    }

    @ViewBuilder private func icon(_ job: ExportJob) -> some View {
        switch job.state {
        case .waiting: Image(systemName: "clock").foregroundStyle(DarkroomTheme.textMuted)
        case .running: ProgressRing(value: exports.runningProgress)
        case .done: Image(systemName: "checkmark").foregroundStyle(DarkroomTheme.textSecondary)
        case .stopped: Image(systemName: "minus").foregroundStyle(DarkroomTheme.textMuted)
        case .failed: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(DarkroomTheme.accent)
        }
    }

    private func detail(_ job: ExportJob) -> String? {
        switch job.state {
        case .waiting: return String(localized: "Waiting")
        case .running:
            let stage = exports.exporter.exportStageText
            return stage.isEmpty ? String(localized: "Decoding Photo…") : stage
        case .done: return job.note
        case .stopped: return String(localized: "Stopped")
        case .failed(let message): return message
        }
    }
}
