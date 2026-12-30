import Foundation

public enum EDRSliderMapping {
    private static let exponent = 4.9
    private static let normalization = expm1(exponent)

    public static func amount(forPosition position: Double) -> Double {
        2.0 * (expm1(exponent * position) / normalization)
    }

    public static func position(forAmount amount: Double) -> Double {
        log1p(amount * normalization / 2.0) / exponent
    }
}
