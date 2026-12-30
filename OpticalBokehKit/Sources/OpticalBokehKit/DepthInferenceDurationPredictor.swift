import Foundation

/// Self-calibrating duration and smooth progress predictor for single-pass Core ML depth inference.
///
/// Core ML `MLModel.prediction(from:)` does not emit intermediate progress callbacks during a single
/// forward pass. This predictor:
/// 1. Starts from hardware-agnostic initial priors per `(variant, resolutionTier)`.
/// 2. Persists an EWMA of actual measured inference times in `UserDefaults` so from the 2nd run onward
///    the estimate adapts to the user's exact device (iPhone / Mac).
/// 3. Damps extreme first-run cold-compile outliers (`> 3× prior`) so a one-time Core ML compilation
///    spike does not distort warm-run estimates.
/// 4. Drives a smooth linear-then-asymptotic progress curve (`0 → 0.90` linear, then asymptotic to `0.98`)
///    so the progress bar never freezes and never reaches 100% prematurely.
public final class DepthInferenceDurationPredictor: @unchecked Sendable {
    public static let shared = DepthInferenceDurationPredictor()

    private let lock = NSLock()
    private let defaults: UserDefaults
    private let keyPrefix = "OpticalBokehKit.DepthDurationEWMA.v1."

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    private func storageKey(variant: DepthPro2ModelVariant, resolutionTier: Int?) -> String {
        let defaultTier = variant == .small ? 512 : 2048
        let tier = resolutionTier ?? defaultTier
        return "\(keyPrefix)\(variant.rawValue)_t\(tier)"
    }

    /// Initial prior in seconds before any real measurement has been recorded on this device.
    private func defaultPriorSeconds(variant: DepthPro2ModelVariant) -> Double {
        switch variant {
        case .small:
            return 0.3
        case .hugeDual: return 24.0
        }
    }

    /// Current expected wall-clock inference duration in seconds for `(variant, resolutionTier)`.
    public func expectedDuration(variant: DepthPro2ModelVariant, resolutionTier: Int?) -> Double {
        let key = storageKey(variant: variant, resolutionTier: resolutionTier)
        lock.lock()
        let stored = defaults.double(forKey: key)
        lock.unlock()
        if stored >= 0.3 && stored <= 600.0 {
            return stored
        }
        return defaultPriorSeconds(variant: variant)
    }

    /// Records an actual completed inference duration (in seconds) and updates the persisted EWMA.
    public func recordDuration(_ actualSeconds: Double, variant: DepthPro2ModelVariant, resolutionTier: Int?) {
        guard actualSeconds.isFinite, actualSeconds >= 0.2, actualSeconds <= 600.0 else { return }
        let key = storageKey(variant: variant, resolutionTier: resolutionTier)
        let prior = defaultPriorSeconds(variant: variant)

        lock.lock()
        let prev = defaults.double(forKey: key)
        let updated: Double
        if prev < 0.2 {
            // First measurement on this device: damp extreme cold-compile outliers (> 3× prior).
            if actualSeconds > prior * 3.0 {
                updated = 0.25 * actualSeconds + 0.75 * prior
            } else {
                updated = 0.75 * actualSeconds + 0.25 * prior
            }
        } else {
            // Subsequent warm runs: responsive EWMA, still guarding against sudden thermal/compile spikes.
            let alpha = (actualSeconds > prev * 2.5) ? 0.25 : 0.60
            updated = alpha * actualSeconds + (1.0 - alpha) * prev
        }
        defaults.set(min(max(updated, 0.3), 600.0), forKey: key)
        lock.unlock()
    }

    /// Smooth progress fraction in `[0, 0.98]`:
    /// - Linear for `elapsed / expected <= 0.90` (matches the countdown timer intuitively).
    /// - Asymptotic toward `0.98` if inference exceeds the predicted duration.
    public static func predictedFraction(elapsed: Double, expected: Double) -> Double {
        let e = max(elapsed, 0.0)
        let expDur = max(expected, 0.5)
        let ratio = e / expDur
        if ratio <= 0.90 {
            return max(0.0, ratio)
        }
        let excess = ratio - 0.90
        return min(0.98, 0.90 + 0.08 * (1.0 - exp(-excess * 1.6)))
    }

    /// Estimated remaining seconds (`nil` once elapsed exceeds expected duration).
    public static func estimatedRemainingSeconds(elapsed: Double, expected: Double) -> Int? {
        let rem = expected - elapsed
        guard rem > 0.5 else { return nil }
        return max(1, Int(rem.rounded(.up)))
    }

    /// Thread-safe handle returned by `startProgressTicker`; guarantees no callback fires after `cancel()`.
    public final class ProgressTickerHandle: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false
        private let timer: DispatchSourceTimer

        fileprivate init(timer: DispatchSourceTimer) {
            self.timer = timer
        }

        fileprivate var isCancelled: Bool {
            lock.lock()
            defer { lock.unlock() }
            return cancelled
        }

        public func cancel() {
            lock.lock()
            let already = cancelled
            cancelled = true
            lock.unlock()
            if !already {
                timer.cancel()
            }
        }
    }

    /// Starts a periodic background timer emitting predicted progress `(fraction, elapsed, remainingSeconds)`.
    /// Always cancel the returned handle when inference completes or throws.
    public func startProgressTicker(
        variant: DepthPro2ModelVariant,
        resolutionTier: Int?,
        interval: TimeInterval = 0.25,
        handler: @escaping @Sendable (_ fraction: Double, _ elapsed: Double, _ remainingSeconds: Int?) -> Void
    ) -> ProgressTickerHandle {
        let expected = expectedDuration(variant: variant, resolutionTier: resolutionTier)
        let start = CFAbsoluteTimeGetCurrent()
        let queue = DispatchQueue(label: "com.opticalbokehkit.depth.progressTicker", qos: .utility)
        let timer = DispatchSource.makeTimerSource(queue: queue)
        let handle = ProgressTickerHandle(timer: timer)
        let ms = max(50, Int((interval * 1000.0).rounded()))
        timer.schedule(deadline: .now(), repeating: .milliseconds(ms), leeway: .milliseconds(40))
        timer.setEventHandler {
            guard !handle.isCancelled else { return }
            let elapsed = CFAbsoluteTimeGetCurrent() - start
            let frac = Self.predictedFraction(elapsed: elapsed, expected: expected)
            let rem = Self.estimatedRemainingSeconds(elapsed: elapsed, expected: expected)
            guard !handle.isCancelled else { return }
            handler(frac, elapsed, rem)
        }
        timer.resume()
        return handle
    }
}
