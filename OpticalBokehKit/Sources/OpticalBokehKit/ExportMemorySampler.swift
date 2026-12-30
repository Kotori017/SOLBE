import Darwin
import Foundation

/// High-level pipeline stage category used for color-coding and grouping export memory traces.
public enum ExportMemoryStageCategory: String, Sendable, Codable, CaseIterable, Hashable {
    case decode
    case depth
    case coreML
    case c4
    case lama
    case layered
    case bokeh
    case film
    case encode
    case save
    case other

    /// Concise default chart label for the stage vertical marker.
    public var shortLabel: String {
        switch self {
        case .decode: return "Decode"
        case .depth: return "Depth"
        case .coreML: return "Core ML"
        case .c4: return "C4"
        case .lama: return "LaMa"
        case .layered: return "Layered"
        case .bokeh: return "Bokeh"
        case .film: return "Film"
        case .encode: return "Encode"
        case .save: return "Save"
        case .other: return "Work"
        }
    }
}

/// Headroom warning state derived from `footprint` vs `footprint + os_proc_available_memory()`.
public enum ExportMemoryWarningLevel: String, Sendable, Codable, Equatable {
    case normal
    case caution
    case critical
}

/// One timestamped memory sample captured during an export.
public struct ExportMemorySample: Sendable, Equatable, Identifiable {
    public let id: Int
    public let elapsedSeconds: Double
    public let footprintMB: Double
    /// Remaining allocatable memory from `os_proc_available_memory()` in MiB (`0` when unknown).
    public let availableMB: Double
    /// Index into `ExportMemoryTraceSnapshot.stageMarks` active when this sample was taken.
    public let stageIndex: Int
    public let stageLabel: String
    public let stageCategory: ExportMemoryStageCategory

    public init(
        id: Int,
        elapsedSeconds: Double,
        footprintMB: Double,
        availableMB: Double,
        stageIndex: Int,
        stageLabel: String,
        stageCategory: ExportMemoryStageCategory
    ) {
        self.id = id
        self.elapsedSeconds = elapsedSeconds
        self.footprintMB = footprintMB
        self.availableMB = availableMB
        self.stageIndex = stageIndex
        self.stageLabel = stageLabel
        self.stageCategory = stageCategory
    }

    /// Estimated Jetsam limit (`footprint + available`) in MiB, or `nil` if `availableMB` is unavailable.
    public var limitMB: Double? {
        availableMB > 0 ? (footprintMB + availableMB) : nil
    }
}

/// Vertical rule marker indicating when an export stage began.
public struct ExportMemoryStageMark: Sendable, Equatable, Identifiable {
    public let id: Int
    public let elapsedSeconds: Double
    public let label: String
    public let category: ExportMemoryStageCategory

    public init(id: Int, elapsedSeconds: Double, label: String, category: ExportMemoryStageCategory) {
        self.id = id
        self.elapsedSeconds = elapsedSeconds
        self.label = label
        self.category = category
    }
}

/// Peak memory summary for one recorded stage in an export run.
public struct ExportMemoryStagePeak: Sendable, Equatable, Identifiable {
    public let id: Int
    public let label: String
    public let category: ExportMemoryStageCategory
    public let startSeconds: Double
    public let peakMB: Double
    public let sampleCount: Int

    public init(
        id: Int,
        label: String,
        category: ExportMemoryStageCategory,
        startSeconds: Double,
        peakMB: Double,
        sampleCount: Int
    ) {
        self.id = id
        self.label = label
        self.category = category
        self.startSeconds = startSeconds
        self.peakMB = peakMB
        self.sampleCount = sampleCount
    }
}

/// Immutable snapshot of an in-progress or completed export memory trace, ready for Swift Charts & logging.
public struct ExportMemoryTraceSnapshot: Sendable, Equatable {
    public let pipelineLabel: String
    public let samples: [ExportMemorySample]
    public let stageMarks: [ExportMemoryStageMark]
    public let stagePeaks: [ExportMemoryStagePeak]
    public let currentMB: Double
    public let peakMB: Double
    public let peakSample: ExportMemorySample?
    /// Current remaining memory in MiB (`nil` on platforms where `os_proc_available_memory()` returns 0).
    public let availableMB: Double?
    /// Estimated process memory limit (`currentMB + availableMB`) in MiB, or `nil` if unavailable.
    public let limitMB: Double?
    public let elapsedSeconds: Double
    public let isFinished: Bool

    public init(
        pipelineLabel: String,
        samples: [ExportMemorySample],
        stageMarks: [ExportMemoryStageMark],
        stagePeaks: [ExportMemoryStagePeak],
        currentMB: Double,
        peakMB: Double,
        peakSample: ExportMemorySample?,
        availableMB: Double?,
        limitMB: Double?,
        elapsedSeconds: Double,
        isFinished: Bool
    ) {
        self.pipelineLabel = pipelineLabel
        self.samples = samples
        self.stageMarks = stageMarks
        self.stagePeaks = stagePeaks
        self.currentMB = currentMB
        self.peakMB = peakMB
        self.peakSample = peakSample
        self.availableMB = availableMB
        self.limitMB = limitMB
        self.elapsedSeconds = elapsedSeconds
        self.isFinished = isFinished
    }

    /// Headroom warning level based on remaining memory and fraction of the estimated limit.
    public var warningLevel: ExportMemoryWarningLevel {
        guard let avail = availableMB, let limit = limitMB, limit > 0 else {
            return .normal
        }
        let ratio = currentMB / limit
        if avail < 300.0 || ratio >= 0.88 {
            return .critical
        }
        if avail < 650.0 || ratio >= 0.74 {
            return .caution
        }
        return .normal
    }

    /// Compact, copy-ready summary of total duration, overall peak, and per-stage peaks.
    public func formattedStagePeaksLog() -> String {
        var lines: [String] = []
        let headerPrefix = pipelineLabel.isEmpty ? "Memory" : "Memory (\(pipelineLabel))"
        if let limit = limitMB, limit > 0 {
            let minHeadroom = samples.compactMap { $0.availableMB > 0 ? $0.availableMB : nil }.min()
            if let minH = minHeadroom {
                lines.append(String(
                    format: "%@ Peak: %.0f MB | Min Free: %.0f MB | Budget: ~%.0f MB | Time: %.1fs",
                    headerPrefix, peakMB, minH, limit, elapsedSeconds
                ))
            } else {
                lines.append(String(
                    format: "%@ Peak: %.0f MB | Budget: ~%.0f MB | Time: %.1fs",
                    headerPrefix, peakMB, limit, elapsedSeconds
                ))
            }
        } else {
            lines.append(String(
                format: "%@ Peak: %.0f MB | Time: %.1fs",
                headerPrefix, peakMB, elapsedSeconds
            ))
        }
        if !stagePeaks.isEmpty {
            let parts = stagePeaks.map { String(format: "%@ %.0f MB", $0.label, $0.peakMB) }
            lines.append("Stage Peaks: " + parts.joined(separator: " | "))
        }
        return lines.joined(separator: "\n")
    }
}

/// Lightweight, thread-safe memory sampler for full-resolution exports.
///
/// Captures `phys_footprint` and `os_proc_available_memory()` on a low-overhead utility timer (~100 ms),
/// caps memory usage via peak-preserving decimation, and throttles UI snapshot callbacks (~200 ms) so
/// export throughput is unaffected.
public final class ExportMemorySampler: @unchecked Sendable {
    public struct Reading: Sendable, Equatable {
        public let footprintMB: Double
        public let availableMB: Double

        public init(footprintMB: Double, availableMB: Double) {
            self.footprintMB = footprintMB
            self.availableMB = availableMB
        }
    }

    private let lock = NSLock()
    private let timerQueue = DispatchQueue(label: "com.spektrafilm.export.memorySampler", qos: .utility)
    private let sampleIntervalSeconds: Double
    private let publishIntervalSeconds: Double
    private let maxSamples: Int
    private let clock: @Sendable () -> Double
    private let memoryReader: @Sendable () -> Reading

    private var timer: DispatchSourceTimer?
    private var isRunning = false
    private var startTime: Double = 0
    private var lastPublishTime: Double = -Double.greatestFiniteMagnitude
    private var pipelineLabel: String = ""
    private var onUpdate: (@Sendable (ExportMemoryTraceSnapshot) -> Void)?

    private var nextSampleID: Int = 0
    private var samples: [ExportMemorySample] = []
    private var stageMarks: [ExportMemoryStageMark] = []
    private var stagePeakValues: [Double] = []
    private var stageSampleCounts: [Int] = []
    private var peakSample: ExportMemorySample?

    public init(
        sampleIntervalSeconds: Double = 0.10,
        publishIntervalSeconds: Double = 0.20,
        maxSamples: Int = 360,
        clock: @escaping @Sendable () -> Double = { CFAbsoluteTimeGetCurrent() },
        memoryReader: @escaping @Sendable () -> Reading = { ExportMemorySampler.readProcessMemory() }
    ) {
        self.sampleIntervalSeconds = max(sampleIntervalSeconds, 0.02)
        self.publishIntervalSeconds = max(publishIntervalSeconds, 0.0)
        self.maxSamples = max(maxSamples, 16)
        self.clock = clock
        self.memoryReader = memoryReader
    }

    deinit {
        lock.lock()
        let activeTimer = timer
        timer = nil
        lock.unlock()
        activeTimer?.cancel()
    }

    /// Current process physical memory footprint in MiB (`task_vm_info.phys_footprint`).
    public static func currentPhysFootprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.stride / MemoryLayout<natural_t>.stride)
        let kr = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), intPtr, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return 0 }
        return Double(info.phys_footprint) / (1024.0 * 1024.0)
    }

    /// Reads current `phys_footprint` and `os_proc_available_memory()` in MiB.
    public static func readProcessMemory() -> Reading {
        let footprint = Self.currentPhysFootprintMB()
        #if os(iOS) || os(tvOS) || os(watchOS) || os(visionOS)
        let availBytes = os_proc_available_memory()
        let availMB = availBytes > 0 ? Double(availBytes) / (1024.0 * 1024.0) : 0.0
        #else
        let availMB = 0.0
        #endif
        return Reading(footprintMB: footprint, availableMB: availMB)
    }

    /// Begins sampling on a background timer and emits an initial snapshot immediately.
    public func start(
        pipelineLabel: String = "",
        initialStage: (label: String, category: ExportMemoryStageCategory)? = ("Decode", .decode),
        startTimer: Bool = true,
        onUpdate: (@Sendable (ExportMemoryTraceSnapshot) -> Void)? = nil
    ) {
        let snapshotToEmit: ExportMemoryTraceSnapshot
        let callback: (@Sendable (ExportMemoryTraceSnapshot) -> Void)?

        lock.lock()
        timer?.cancel()
        timer = nil

        self.pipelineLabel = pipelineLabel
        self.onUpdate = onUpdate
        self.startTime = clock()
        self.lastPublishTime = startTime
        self.isRunning = true
        self.nextSampleID = 0
        self.samples.removeAll(keepingCapacity: true)
        self.stageMarks.removeAll(keepingCapacity: true)
        self.stagePeakValues.removeAll(keepingCapacity: true)
        self.stageSampleCounts.removeAll(keepingCapacity: true)
        self.peakSample = nil

        if let initialStage {
            stageMarks.append(ExportMemoryStageMark(
                id: 0,
                elapsedSeconds: 0.0,
                label: initialStage.label,
                category: initialStage.category
            ))
            stagePeakValues.append(0.0)
            stageSampleCounts.append(0)
        }

        _ = appendSampleLocked(now: startTime)
        snapshotToEmit = makeSnapshotLocked(isFinished: false)
        callback = onUpdate

        if startTimer {
            let t = DispatchSource.makeTimerSource(queue: timerQueue)
            let intervalNs = UInt64((sampleIntervalSeconds * 1_000_000_000.0).rounded())
            t.schedule(
                deadline: .now() + .nanoseconds(Int(intervalNs)),
                repeating: .nanoseconds(Int(intervalNs)),
                leeway: .milliseconds(15)
            )
            t.setEventHandler { [weak self] in
                self?.recordSampleNow(forcePublish: false)
            }
            timer = t
            t.resume()
        }
        lock.unlock()

        callback?(snapshotToEmit)
    }

    /// Marks the start of a new pipeline stage. Consecutive duplicate `(label, category)` marks are ignored.
    public func markStage(_ label: String? = nil, category: ExportMemoryStageCategory) {
        let resolvedLabel = label.flatMap { $0.isEmpty ? nil : $0 } ?? category.shortLabel
        var snapshotToEmit: ExportMemoryTraceSnapshot?
        var callback: (@Sendable (ExportMemoryTraceSnapshot) -> Void)?

        lock.lock()
        guard isRunning else {
            lock.unlock()
            return
        }
        if let last = stageMarks.last, last.label == resolvedLabel && last.category == category {
            lock.unlock()
            return
        }
        let now = clock()
        let elapsed = max(0.0, now - startTime)
        let markID = stageMarks.count
        stageMarks.append(ExportMemoryStageMark(
            id: markID,
            elapsedSeconds: elapsed,
            label: resolvedLabel,
            category: category
        ))
        stagePeakValues.append(0.0)
        stageSampleCounts.append(0)
        _ = appendSampleLocked(now: now)
        if now - lastPublishTime >= min(publishIntervalSeconds, 0.05) || publishIntervalSeconds == 0 {
            lastPublishTime = now
            snapshotToEmit = makeSnapshotLocked(isFinished: false)
            callback = onUpdate
        }
        lock.unlock()

        if let snap = snapshotToEmit {
            callback?(snap)
        }
    }

    /// Captures one sample synchronously (used by the timer and deterministic tests).
    @discardableResult
    public func recordSampleNow(forcePublish: Bool = false) -> ExportMemoryTraceSnapshot? {
        var snapshotToEmit: ExportMemoryTraceSnapshot?
        var callback: (@Sendable (ExportMemoryTraceSnapshot) -> Void)?
        let currentSnap: ExportMemoryTraceSnapshot

        lock.lock()
        guard isRunning else {
            lock.unlock()
            return nil
        }
        let now = clock()
        _ = appendSampleLocked(now: now)
        currentSnap = makeSnapshotLocked(isFinished: false)
        if forcePublish || (now - lastPublishTime >= publishIntervalSeconds) {
            lastPublishTime = now
            snapshotToEmit = currentSnap
            callback = onUpdate
        }
        lock.unlock()

        if let snap = snapshotToEmit {
            callback?(snap)
        }
        return currentSnap
    }

    /// Returns the current snapshot without modifying state.
    public func currentSnapshot() -> ExportMemoryTraceSnapshot {
        lock.lock()
        defer { lock.unlock() }
        return makeSnapshotLocked(isFinished: !isRunning)
    }

    /// Stops sampling, captures a final sample, emits the finished snapshot, and returns it.
    @discardableResult
    public func stop() -> ExportMemoryTraceSnapshot {
        let finalSnapshot: ExportMemoryTraceSnapshot
        let callback: (@Sendable (ExportMemoryTraceSnapshot) -> Void)?
        let activeTimer: DispatchSourceTimer?

        lock.lock()
        activeTimer = timer
        timer = nil
        if isRunning {
            let now = clock()
            _ = appendSampleLocked(now: now)
            isRunning = false
        }
        finalSnapshot = makeSnapshotLocked(isFinished: true)
        callback = onUpdate
        onUpdate = nil
        lock.unlock()

        activeTimer?.cancel()
        callback?(finalSnapshot)
        return finalSnapshot
    }

    // MARK: - Private Locked Helpers

    private func appendSampleLocked(now: Double) -> ExportMemorySample {
        let reading = memoryReader()
        let elapsed = max(0.0, now - startTime)
        let activeStageIdx: Int
        let activeLabel: String
        let activeCategory: ExportMemoryStageCategory
        if let lastMark = stageMarks.last {
            activeStageIdx = lastMark.id
            activeLabel = lastMark.label
            activeCategory = lastMark.category
        } else {
            activeStageIdx = 0
            activeLabel = ExportMemoryStageCategory.other.shortLabel
            activeCategory = .other
            stageMarks.append(ExportMemoryStageMark(id: 0, elapsedSeconds: 0, label: activeLabel, category: activeCategory))
            stagePeakValues.append(0.0)
            stageSampleCounts.append(0)
        }

        let sample = ExportMemorySample(
            id: nextSampleID,
            elapsedSeconds: elapsed,
            footprintMB: max(0.0, reading.footprintMB),
            availableMB: max(0.0, reading.availableMB),
            stageIndex: activeStageIdx,
            stageLabel: activeLabel,
            stageCategory: activeCategory
        )
        nextSampleID += 1
        samples.append(sample)

        if activeStageIdx < stagePeakValues.count {
            stagePeakValues[activeStageIdx] = max(stagePeakValues[activeStageIdx], sample.footprintMB)
            stageSampleCounts[activeStageIdx] += 1
        }
        if peakSample == nil || sample.footprintMB >= peakSample!.footprintMB {
            peakSample = sample
        }

        if samples.count > maxSamples {
            decimateSamplesLocked()
        }
        return sample
    }

    /// Reduces `samples` below `maxSamples` while preserving first, last, peak, and stage-boundary points.
    private func decimateSamplesLocked() {
        let count = samples.count
        guard count > maxSamples else { return }

        let peakID = peakSample?.id
        var kept: [ExportMemorySample] = []
        kept.reserveCapacity((count / 2) + 8)

        for i in 0..<count {
            let s = samples[i]
            let isEdge = (i == 0) || (i == count - 1)
            let isPeak = (s.id == peakID)
            let isStageBoundary: Bool = {
                if i > 0 && samples[i - 1].stageIndex != s.stageIndex { return true }
                if i + 1 < count && samples[i + 1].stageIndex != s.stageIndex { return true }
                return false
            }()
            if isEdge || isPeak || isStageBoundary || (i % 2 == 0) {
                kept.append(s)
            }
        }
        // Fallback hard cap if almost every sample was a stage boundary
        if kept.count > maxSamples {
            let strideStep = max(2, kept.count / (maxSamples - 2))
            var trimmed: [ExportMemorySample] = []
            trimmed.reserveCapacity(maxSamples)
            for (idx, s) in kept.enumerated() {
                if idx == 0 || idx == kept.count - 1 || s.id == peakID || idx % strideStep == 0 {
                    trimmed.append(s)
                }
            }
            samples = trimmed
        } else {
            samples = kept
        }
    }

    private func makeSnapshotLocked(isFinished: Bool) -> ExportMemoryTraceSnapshot {
        let latest = samples.last
        let curMB = latest?.footprintMB ?? 0.0
        let pkMB = peakSample?.footprintMB ?? curMB
        let availMB: Double? = (latest?.availableMB ?? 0.0) > 0 ? latest?.availableMB : nil
        let limitMB: Double? = availMB.map { curMB + $0 }
        let elapsed = latest?.elapsedSeconds ?? 0.0

        var peaks: [ExportMemoryStagePeak] = []
        peaks.reserveCapacity(stageMarks.count)
        for (idx, mark) in stageMarks.enumerated() {
            let pk = idx < stagePeakValues.count ? stagePeakValues[idx] : 0.0
            let cnt = idx < stageSampleCounts.count ? stageSampleCounts[idx] : 0
            if cnt > 0 {
                peaks.append(ExportMemoryStagePeak(
                    id: mark.id,
                    label: mark.label,
                    category: mark.category,
                    startSeconds: mark.elapsedSeconds,
                    peakMB: pk,
                    sampleCount: cnt
                ))
            }
        }

        return ExportMemoryTraceSnapshot(
            pipelineLabel: pipelineLabel,
            samples: samples,
            stageMarks: stageMarks,
            stagePeaks: peaks,
            currentMB: curMB,
            peakMB: pkMB,
            peakSample: peakSample,
            availableMB: availMB,
            limitMB: limitMB,
            elapsedSeconds: elapsed,
            isFinished: isFinished
        )
    }
}
