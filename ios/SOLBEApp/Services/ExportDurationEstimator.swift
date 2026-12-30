import Foundation
import OpticalBokehKit

/// Self-calibrating per-stage EWMA duration predictor for full-resolution photo exports.
///
/// Tracks actual wall-clock durations for each active pipeline stage (decode,
/// Depth Pro 2, bokeh + LaMa, film simulation, encode/save) and drives a live
/// total remaining-time countdown across the entire export.
final class ExportDurationEstimator: @unchecked Sendable {
    static let shared = ExportDurationEstimator()

    enum Stage: Hashable, Sendable {
        case decode(isHighRes: Bool)
        case depth(variant: DepthPro2ModelVariant, resolutionTier: Int?)
        case bokeh(isHighRes: Bool)
        case film(isHighRes: Bool)
        case encode

        var storageKey: String {
            switch self {
            case .decode(let hi):
                return "decode_\(hi ? "hi" : "std")"
            case .depth(let variant, let tier):
                return "depth_\(variant.rawValue)_t\(tier ?? 2048)"
            case .bokeh(let hi):
                return "bokeh_layered_lama_\(hi ? "hi" : "std")"
            case .film(let hi):
                return "film_\(hi ? "hi" : "std")"
            case .encode:
                return "encode"
            }
        }

        var defaultPriorSeconds: Double {
            switch self {
            case .decode(let hi):
                return hi ? 1.2 : 0.7
            case .depth(let variant, let tier):
                return DepthInferenceDurationPredictor.shared.expectedDuration(
                    variant: variant,
                    resolutionTier: tier
                )
            case .bokeh(let hi):
                return hi ? 28.5 : 9.0
            case .film(let hi):
                return hi ? 2.4 : 0.8
            case .encode:
                return 0.8
            }
        }
    }

    private let lock = NSLock()
    private let defaults: UserDefaults
    private let keyPrefix = "Spektrafilm.ExportDurationEWMA.v1."

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func expectedDuration(for stage: Stage) -> Double {
        if case .depth(let variant, let tier) = stage {
            return DepthInferenceDurationPredictor.shared.expectedDuration(
                variant: variant,
                resolutionTier: tier
            )
        }
        let key = keyPrefix + stage.storageKey
        lock.lock()
        let stored = defaults.double(forKey: key)
        lock.unlock()
        if stored >= 0.15 && stored <= 600.0 {
            return stored
        }
        return stage.defaultPriorSeconds
    }

    func recordDuration(_ actualSeconds: Double, for stage: Stage) {
        guard actualSeconds.isFinite, actualSeconds >= 0.1, actualSeconds <= 600.0 else { return }
        if case .depth(let variant, let tier) = stage {
            DepthInferenceDurationPredictor.shared.recordDuration(
                actualSeconds,
                variant: variant,
                resolutionTier: tier
            )
            return
        }
        let key = keyPrefix + stage.storageKey
        let prior = stage.defaultPriorSeconds
        lock.lock()
        let prev = defaults.double(forKey: key)
        let updated: Double
        if prev < 0.1 {
            updated = (actualSeconds > prior * 3.0)
                ? (0.25 * actualSeconds + 0.75 * prior)
                : (0.75 * actualSeconds + 0.25 * prior)
        } else {
            let alpha = (actualSeconds > prev * 2.5) ? 0.25 : 0.55
            updated = alpha * actualSeconds + (1.0 - alpha) * prev
        }
        defaults.set(min(max(updated, 0.15), 600.0), forKey: key)
        lock.unlock()
    }

    /// Live session tracking active export stages and emitting smooth total remaining seconds.
    final class Session: @unchecked Sendable {
        private let estimator: ExportDurationEstimator
        private let stages: [Stage]
        private let expectedByStage: [Double]
        private let lock = NSLock()
        private var currentIndex: Int = 0
        private var stageStartTime: CFAbsoluteTime
        private var stageFraction: Double = 0.0
        private var finished = false
        private var timer: DispatchSourceTimer?

        init(
            estimator: ExportDurationEstimator = .shared,
            stages: [Stage],
            onUpdate: @escaping @Sendable (_ remainingSeconds: Int?) -> Void
        ) {
            self.estimator = estimator
            self.stages = stages
            self.expectedByStage = stages.map { estimator.expectedDuration(for: $0) }
            self.stageStartTime = CFAbsoluteTimeGetCurrent()

            let queue = DispatchQueue(label: "com.spektrafilm.export.durationTimer", qos: .utility)
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now(), repeating: .milliseconds(250), leeway: .milliseconds(40))
            t.setEventHandler { [weak self] in
                guard let self else { return }
                let rem = self.computeRemainingSeconds()
                onUpdate(rem)
            }
            self.timer = t
            t.resume()
        }

        func beginStage(_ stage: Stage) {
            let now = CFAbsoluteTimeGetCurrent()
            var finishedStage: (Stage, Double)?
            lock.lock()
            if !finished, let nextIdx = stages.firstIndex(of: stage), nextIdx != currentIndex {
                if currentIndex < stages.count {
                    finishedStage = (stages[currentIndex], now - stageStartTime)
                }
                currentIndex = nextIdx
                stageStartTime = now
                stageFraction = 0.0
            }
            lock.unlock()
            if let (prev, dur) = finishedStage {
                estimator.recordDuration(dur, for: prev)
            }
        }

        func updateStageProgress(_ fraction: Double) {
            let clamped = min(max(fraction, 0.0), 1.0)
            lock.lock()
            if clamped > stageFraction {
                stageFraction = clamped
            }
            lock.unlock()
        }

        /// Marks the session finished; records the active stage duration only when `completed` is true.
        func finish(completed: Bool) {
            let now = CFAbsoluteTimeGetCurrent()
            var lastStage: (Stage, Double)?
            var activeTimer: DispatchSourceTimer?
            lock.lock()
            if !finished {
                finished = true
                if completed, currentIndex < stages.count {
                    lastStage = (stages[currentIndex], now - stageStartTime)
                }
                activeTimer = timer
                timer = nil
            }
            lock.unlock()
            activeTimer?.cancel()
            if let (stage, dur) = lastStage {
                estimator.recordDuration(dur, for: stage)
            }
        }

        private func computeRemainingSeconds() -> Int? {
            let now = CFAbsoluteTimeGetCurrent()
            lock.lock()
            guard !finished, currentIndex < stages.count else {
                lock.unlock()
                return nil
            }
            let idx = currentIndex
            let elapsed = max(now - stageStartTime, 0.0)
            let frac = stageFraction
            let expected = expectedByStage[idx]
            var futureTotal = 0.0
            if idx + 1 < expectedByStage.count {
                for i in (idx + 1)..<expectedByStage.count {
                    futureTotal += expectedByStage[i]
                }
            }
            lock.unlock()

            let currentRem: Double
            if frac >= 0.12 && frac < 0.99 && elapsed >= 0.6 {
                // Blend EWMA prior with live observed pace once meaningful stage progress exists.
                let paceRem = elapsed * (1.0 - frac) / frac
                let ewmaRem = max(expected - elapsed, 0.0)
                let paceWeight = min(max((frac - 0.12) / 0.35, 0.0), 0.75)
                currentRem = paceWeight * paceRem + (1.0 - paceWeight) * ewmaRem
            } else {
                currentRem = max(expected - elapsed, 0.0)
            }

            let totalRem = currentRem + futureTotal
            guard totalRem > 0.5 else { return nil }
            return max(1, Int(totalRem.rounded(.up)))
        }
    }
}
