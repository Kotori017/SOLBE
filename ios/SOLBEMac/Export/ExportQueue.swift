import CryptoKit
import Foundation
import Observation
import SOLBELibrary
import SpektrafilmCore

/// What the export sheet was set to.
struct ExportRequest: Codable, Equatable {
    var format: ExportFormat
    var colorSpace: ExportColorSpace
    var quality: Double
    var downscales: Bool
    var limitsMemory: Bool
    var includesDepthMap: Bool
    var folder: URL

    /// False once the folder was deleted or its disk is gone.
    var hasFolder: Bool { Self.isFolder(folder) }

    static func isFolder(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }
}

/// One photo to export, with its file and edit as they were when the export was ordered.
struct ExportJob: Identifiable {
    enum State: Equatable {
        case waiting, running, done, stopped
        case failed(String)
    }

    let id = UUID()
    let photoID: UUID
    let name: String
    /// nil when the original was not found.
    var source: URL?
    /// A copy made for this job, deleted afterwards.
    var ownsSource = false
    /// nil for a photo that was never edited.
    var edit: PhotoEdit?
    /// Names the edit, "" for an unedited photo.
    var digest = ""
    /// Known before it starts, such as an edit that cannot be read.
    var problem: String?
    let request: ExportRequest
    /// The full-size picture the export sheet has read already.
    var ahead: ExportAhead?
    fileprivate(set) var state = State.waiting
    fileprivate(set) var note: String?

    var isOpen: Bool { state == .waiting || state == .running }
}

/// Exports photos one after the other, next to the editor when this Mac can take it.
@MainActor
@Observable
final class ExportQueue {
    private(set) var jobs: [ExportJob] = []
    /// Editing stops while this is on.
    private(set) var blocksEditing = false
    /// The photo being exported needs more memory than is free.
    private(set) var isShortOfMemory = false
    /// What went wrong, shown once when everything is done.
    var problems: String?
    /// True for a few seconds after the last photo.
    private(set) var justFinished = false

    /// Where and how the last photos were exported.
    private(set) var lastRequest: ExportRequest? {
        didSet { defaults.set(try? JSONEncoder().encode(lastRequest), forKey: Self.lastRequestKey) }
    }
    private static let lastRequestKey = "mac.lastExport"
    @ObservationIgnored private let defaults: UserDefaults

    let capability: ExportCapability
    /// Loads and exports the photos; its progress is the running job's.
    let exporter = EditorViewModel(isExporter: true)

    @ObservationIgnored var willBlockEditing: () -> Void = {}
    @ObservationIgnored var didExport: (_ job: ExportJob) -> Void = { _ in }
    @ObservationIgnored private var runner: Task<Void, Never>?
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var finishedTask: Task<Void, Never>?

    init(defaults: UserDefaults) {
        self.defaults = defaults
        capability = ExportCapability(defaults: defaults)
        lastRequest = defaults.data(forKey: Self.lastRequestKey)
            .flatMap { try? JSONDecoder().decode(ExportRequest.self, from: $0) }
        // The preview is not looked at, so the smallest one will do.
        exporter.previewLongEdge = EditorViewModel.minPreviewLongEdge
    }

    var isActive: Bool { jobs.contains(where: \.isOpen) }
    var running: ExportJob? { jobs.first { $0.state == .running } }
    var doneCount: Int { jobs.count { !$0.isOpen } }
    var succeededCount: Int { jobs.count { $0.state == .done } }
    /// Editing may slow down although background export is on.
    var warnsAboutSpeed: Bool { capability.warns(isShortOfMemory: isShortOfMemory) }

    /// 0…1 for the photo being exported.
    var runningProgress: Double { exporter.isExporting ? exporter.exportProgress : 0 }

    /// 0…1 over all jobs of this run.
    var progress: Double {
        guard !jobs.isEmpty else { return 0 }
        return (Double(doneCount) + (running == nil ? 0 : runningProgress)) / Double(jobs.count)
    }

    static func digest(of edit: PhotoEdit) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let data = try? encoder.encode(edit) else { return UUID().uuidString }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    func add(_ new: [ExportJob]) {
        guard let request = new.last?.request else { return }
        lastRequest = request
        if !isActive { jobs = [] }
        finishedTask?.cancel()
        justFinished = false
        jobs += new
        if runner == nil { runner = Task { await run() } }
    }

    func stop(_ id: UUID) {
        guard let i = jobs.firstIndex(where: { $0.id == id }) else { return }
        if jobs[i].state == .running {
            work?.cancel()
            exporter.cancelPendingLoad()
        } else if jobs[i].state == .waiting {
            end(i, .stopped)
        }
    }

    func stopAll() {
        for i in jobs.indices where jobs[i].state == .waiting { end(i, .stopped) }
        if let running { stop(running.id) }
    }

    /// Until every job is done.
    func finished() async { await runner?.value }

    private func end(_ i: Int, _ state: ExportJob.State) {
        jobs[i].state = state
        jobs[i].ahead = nil
        if jobs[i].ownsSource, let source = jobs[i].source { try? FileManager.default.removeItem(at: source) }
    }

    private func run() async {
        if capability.mode == .automatic, capability.diagnosis == nil { await capability.diagnose() }
        while let job = jobs.first(where: { $0.state == .waiting }) {
            set(job.id) { $0.state = .running }
            // Otherwise it stays as it is until the photo's size is known.
            if !capability.allowsEditing(photoFitsMemory: true) { setBlocking(true) }
            var state = ExportJob.State.done
            let work = Task {
                do {
                    try await export(job)
                } catch {
                    state = Task.isCancelled || error is CancellationError ? .stopped
                        : .failed(EditorViewModel.userMessage(for: error))
                }
            }
            self.work = work
            await work.value
            self.work = nil
            if state == .done { didExport(job) }
            if let i = jobs.firstIndex(where: { $0.id == job.id }) { end(i, state) }
        }
        setBlocking(false)
        isShortOfMemory = false
        runner = nil
        report()
    }

    private func set(_ id: UUID, _ change: (inout ExportJob) -> Void) {
        if let i = jobs.firstIndex(where: { $0.id == id }) { change(&jobs[i]) }
    }

    private func setBlocking(_ blocks: Bool) {
        guard blocks != blocksEditing else { return }
        if blocks { willBlockEditing() }
        blocksEditing = blocks
    }

    private func report() {
        let failed = jobs.compactMap { job -> String? in
            guard case .failed(let message) = job.state else { return nil }
            return "\(job.name): \(message)"
        }
        if !failed.isEmpty {
            let more = failed.count > 8 ? ["…"] : []
            problems = (failed.prefix(8) + more).joined(separator: "\n")
        }
        guard succeededCount > 0 else { return }
        justFinished = true
        finishedTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            if !Task.isCancelled { self?.justFinished = false }
        }
    }

    private func export(_ job: ExportJob) async throws {
        if let problem = job.problem { throw ExportProblem(message: problem) }
        guard let source = job.source else {
            throw ExportProblem(message: String(localized: "The original file was not found"))
        }
        exporter.errorMessage = nil
        let isLoaded = await exporter.importFromFileURL(source, policy: job.edit.map(LoadEditPolicy.restore) ?? .defaults)
        try Task.checkCancellation()
        guard isLoaded else { throw ExportProblem(message: exporter.errorMessage) }

        let fits = Self.fitsMemory(exporter)
        isShortOfMemory = !fits
        setBlocking(!capability.allowsEditing(photoFitsMemory: fits))
        exporter.exportAhead = job.ahead?.moved(to: exporter.committedSourceID)
        defer { exporter.cancelPreparedExport() }

        let request = job.request
        let depthMap = request.includesDepthMap && exporter.lensSettings.isActive
        let urls = try await exporter.exportToTemporaryFile(
            format: request.format, colorSpace: request.colorSpace, quality: request.quality,
            autoDownscaleHighRes: request.downscales, memorySafetyEnabled: request.limitsMemory, includeDepthMap: depthMap
        )
        let name = job.name
        // Another disk can take seconds.
        try await Task.detached(priority: .userInitiated) {
            guard request.hasFolder else {
                throw ExportProblem(message: String(localized: "The export folder was not found."))
            }
            let target = ExportNaming.freeURL(in: request.folder, name: name, extension: request.format.fileExtension) {
                FileManager.default.fileExists(atPath: $0.path)
            }
            try ExportDestinationPanel.move(urls, to: target)
        }.value
        set(job.id) { $0.note = exporter.lastExportNotice }
    }

    /// Room for the full-size picture with all its steps, and some for the editor.
    private static func fitsMemory(_ exporter: EditorViewModel) -> Bool {
        let hasLens = exporter.lensSettings.isActive
        let pixels = exporter.nativeWidth * exporter.nativeHeight
        var needed = pixels * (hasLens ? EditorViewModel.exportBytesPerPixelWithLayeredLens : EditorViewModel.exportBytesPerPixel)
        // Depth and background models.
        if hasLens { needed += 5 << 30 }
        return needed + ExportCapability.editorBytes < ProcessMemoryBudget.available()
    }
}

private struct ExportProblem: LocalizedError {
    let message: String?
    var errorDescription: String? { message ?? String(localized: "The photo could not be opened.") }
}
