#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation

/// How far a knob moves for a movement of the pointer: a small fraction of it when slow, over half of it when fast.
public struct ScrubResponse: Sendable {
    public static let slowGain = 0.04, fastGain = 0.6
    /// Pointer speed in points per second at which the gain is halfway between the two.
    public static let middleSpeed = 2800.0

    private var lastTime: TimeInterval?
    private var speed = 0.0

    public init() {}

    public static func gain(speed: Double) -> Double {
        let ratio = max(speed, 0) / middleSpeed, square = ratio * ratio
        return slowGain + (fastGain - slowGain) * square / (1 + square)
    }

    /// `time` is the event's timestamp, so a slow redraw does not count as a slow hand.
    public mutating func movement(dx: CGFloat, dy: CGFloat = 0, time: TimeInterval) -> CGSize {
        // A pause before the event says nothing about this movement's speed, hence the upper limit.
        let interval = lastTime.map { min(max(time - $0, 1.0 / 250), 0.1) } ?? 1.0 / 60
        let current = Double((dx * dx + dy * dy).squareRoot()) / interval
        // Smoothed over two or three events; whole-point movements would make the gain jump otherwise.
        speed = lastTime == nil ? current : speed + (current - speed) * 0.4
        lastTime = time
        let gain = CGFloat(Self.gain(speed: speed))
        return CGSize(width: dx * gain, height: dy * gain)
    }
}
