#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation

/// Maps a pair of values in -1...1 onto a disc and back. Near the centre, and along both axes, nothing changes;
/// the corners, where both values are at their limits, land on the rim.
public enum WheelMapping {
    public static func disc(_ pair: CGPoint) -> CGPoint {
        let x = min(max(pair.x, -1), 1), y = min(max(pair.y, -1), 1)
        return CGPoint(x: x * (1 - y * y / 2).squareRoot(), y: y * (1 - x * x / 2).squareRoot())
    }

    public static func pair(_ disc: CGPoint) -> CGPoint {
        let point = confined(disc), difference = point.x * point.x - point.y * point.y
        func side(_ value: CGFloat, _ sign: CGFloat) -> CGFloat {
            let base = 2 + sign * difference, offset = 2 * CGFloat(2).squareRoot() * value
            let result = (max(base + offset, 0).squareRoot() - max(base - offset, 0).squareRoot()) / 2
            return min(max(result, -1), 1)
        }
        return CGPoint(x: side(point.x, 1), y: side(point.y, -1))
    }

    /// The nearest point of the disc.
    public static func confined(_ point: CGPoint) -> CGPoint {
        let length = (point.x * point.x + point.y * point.y).squareRoot()
        return length > 1 ? CGPoint(x: point.x / length, y: point.y / length) : point
    }
}
