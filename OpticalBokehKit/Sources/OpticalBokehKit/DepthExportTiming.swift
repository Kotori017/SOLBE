import CoreML
import Foundation
import os

/// Measurements for one export, including stages that were skipped by cache reuse.
public final class DepthExportTiming: @unchecked Sendable {
    public enum Stage: String, CaseIterable {
        case input, catalog, load, pack, prediction, postprocess

        var signpostName: StaticString {
            switch self {
            case .input: "Depth input"
            case .catalog: "Depth compile and MIL lookup"
            case .load: "Depth Core ML load"
            case .pack: "Depth tensor pack"
            case .prediction: "Depth prediction"
            case .postprocess: "Depth postprocess and release"
            }
        }
    }

    private struct Measurement {
        var nanoseconds: UInt64
        var available: String
        var status: String
    }

    private static let signposter = OSSignposter(subsystem: "com.spektrafilm.app", category: "DepthExport")
    private let lock = NSLock()
    private var measurements: [Stage: Measurement] = [:]
    private var model = "unknown"
    private var slot = "unknown"
    private var computeUnits = "unknown"

    public init() {}

    public func identify(model: String, computeUnits: MLComputeUnits) {
        lock.withLock {
            self.model = model
            self.computeUnits = switch computeUnits {
            case .all: "all"
            case .cpuOnly: "cpuOnly"
            case .cpuAndGPU: "cpuAndGPU"
            case .cpuAndNeuralEngine: "cpuAndNeuralEngine"
            @unknown default: String(computeUnits.rawValue)
            }
        }
    }

    func identify(slot: String) {
        lock.withLock { self.slot = slot.isEmpty ? "main" : slot }
    }

    private static var available: String {
        #if os(iOS)
        String(os_proc_available_memory())
        #else
        "unavailable"
        #endif
    }

    public func markPreviewReused(textureLabel: String?) {
        lock.withLock {
            let prefix = "DepthPro2.MetricDepthMeters("
            if let textureLabel, textureLabel.hasPrefix(prefix), textureLabel.hasSuffix(")") {
                let name = String(textureLabel.dropFirst(prefix.count).dropLast())
                slot = name.isEmpty ? "main" : name
            }
            for stage in Stage.allCases {
                measurements[stage] = Measurement(nanoseconds: 0, available: Self.available, status: "preview-reused")
            }
        }
    }

    func markCached(_ stage: Stage) {
        lock.withLock {
            measurements[stage] = Measurement(nanoseconds: 0, available: Self.available, status: "cached")
        }
    }

    public static func measure<T>(_ timing: DepthExportTiming?, _ stage: Stage, _ work: () throws -> T) rethrows -> T {
        guard let timing else { return try work() }
        let signposter = Self.signposter
        let interval = signposter.beginInterval(stage.signpostName, id: signposter.makeSignpostID())
        let start = DispatchTime.now().uptimeNanoseconds
        var status = "ok"
        defer {
            let elapsed = DispatchTime.now().uptimeNanoseconds - start
            signposter.endInterval(stage.signpostName, interval)
            timing.lock.withLock {
                let prior = timing.measurements[stage]
                timing.measurements[stage] = Measurement(
                    nanoseconds: (prior?.nanoseconds ?? 0) + elapsed,
                    available: Self.available,
                    status: prior?.status == "failed" ? "failed" : status
                )
            }
        }
        do {
            return try work()
        } catch {
            status = "failed"
            throw error
        }
    }

    public var logLines: [String] {
        lock.withLock {
            guard !measurements.isEmpty else { return [] }
            return Stage.allCases.map { stage in
                let measurement = measurements[stage]
                let milliseconds = Double(measurement?.nanoseconds ?? 0) / 1_000_000
                return "Depth.\(stage.rawValue) \(String(format: "%.2f", milliseconds)) ms model=\(model) slot=\(slot) computeUnits=\(computeUnits) availableBytes=\(measurement?.available ?? Self.available) status=\(measurement?.status ?? "not-run")"
            }
        }
    }
}
