import Foundation
import Metal

/// Diagnostic per-stage GPU timer (tests / benchmarks only).
///
/// When attached to `OpticalBokehRenderer.debugStageProfiler`, the renderer commits a separate command buffer
/// at every labelled section boundary. Each section's GPU time is the span between the previous command
/// buffer's `gpuEndTime` and its own (command buffers on one queue execute in order), so gaps between
/// command buffers are charged to the section that follows them. The extra commits add a little overhead,
/// so the sum is slightly above an unprofiled render.
final class GPUStageProfiler: @unchecked Sendable {
    struct Entry: Sendable {
        let label: String
        let milliseconds: Double
    }

    private let lock = NSLock()
    private var currentLabel = "setup"
    private var buffers: [(label: String, buffer: MTLCommandBuffer)] = []

    init() {}

    /// Label charged to the command buffer being encoded right now.
    var label: String {
        get { lock.withLock { currentLabel } }
        set { lock.withLock { currentLabel = newValue } }
    }

    /// Records a command buffer that is about to be committed under the current label.
    func record(_ buffer: MTLCommandBuffer) {
        lock.withLock { buffers.append((currentLabel, buffer)) }
    }

    func reset() {
        lock.withLock {
            buffers.removeAll()
            currentLabel = "setup"
        }
    }

    /// Per-command-buffer timings in submission order. Call after the last command buffer has completed.
    func entries() -> [Entry] {
        let snapshot = lock.withLock { buffers }
        var result: [Entry] = []
        var previousEnd: CFTimeInterval?
        for (label, buffer) in snapshot {
            let start = buffer.gpuStartTime
            let end = buffer.gpuEndTime
            guard end > 0 else { continue }
            let begin = previousEnd.map { max($0, start) } ?? start
            result.append(Entry(label: label, milliseconds: max(end - begin, 0) * 1000.0))
            previousEnd = end
        }
        return result
    }

    /// Sums `entries()` by a key derived from each label, sorted by descending time.
    func totals(by key: (String) -> String) -> [Entry] {
        var sums: [String: Double] = [:]
        for e in entries() { sums[key(e.label), default: 0] += e.milliseconds }
        return sums.map { Entry(label: $0.key, milliseconds: $0.value) }.sorted { $0.milliseconds > $1.milliseconds }
    }
}
