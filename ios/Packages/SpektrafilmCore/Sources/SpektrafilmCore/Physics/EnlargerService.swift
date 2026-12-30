import Foundation

/// Enlarger dichroic filtering and midgray balance state matching `spektrafilm.runtime.services.filter_enlarger_source`.
public final class EnlargerService {
    public var densitySpectralMidgray: [Double]?
    public var densitySpectralMidgrayComp: [Double]?
    public var printExposureCompensation: Bool
    public var enlarger: EnlargerParams

    public init(enlarger: EnlargerParams) {
        self.printExposureCompensation = enlarger.printExposureCompensation
        self.enlarger = enlarger
    }

    public static func colorEnlarger(lightSource: [Double], filterCCValues: SIMD3<Double>) -> [Double] {
        let dichroics = FilterRepository.shared.customDichroics
        let t0 = pow(10.0, -(filterCCValues.x / 100.0))
        let t1 = pow(10.0, -(filterCCValues.y / 100.0))
        let t2 = pow(10.0, -(filterCCValues.z / 100.0))
        let oneMinusT0 = 1.0 - t0
        let oneMinusT1 = 1.0 - t1
        let oneMinusT2 = 1.0 - t2

        let count = min(lightSource.count, dichroics.count)
        var out = [Double](repeating: 0.0, count: count)
        for wl in 0..<count {
            let d = dichroics[wl]
            let f0 = 1.0 - (1.0 - d[0]) * oneMinusT0
            let f1 = 1.0 - (1.0 - d[1]) * oneMinusT1
            let f2 = 1.0 - (1.0 - d[2]) * oneMinusT2
            out[wl] = lightSource[wl] * (f0 * f1 * f2)
        }
        return out
    }

    public func enlargerFilteredIlluminant(_ lightSource: [Double]) -> [Double] {
        let cc = SIMD3(
            enlarger.cFilterNeutral,
            enlarger.mFilterNeutral + enlarger.mFilterShift,
            enlarger.yFilterNeutral + enlarger.yFilterShift
        )
        return Self.colorEnlarger(lightSource: lightSource, filterCCValues: cc)
    }

    public func enlargerNeutralIlluminant(_ lightSource: [Double]) -> [Double] {
        let cc = SIMD3(
            enlarger.cFilterNeutral,
            enlarger.mFilterNeutral,
            enlarger.yFilterNeutral
        )
        return Self.colorEnlarger(lightSource: lightSource, filterCCValues: cc)
    }

    public func preflashFilteredIlluminant(_ lightSource: [Double]) -> [Double] {
        let cc = SIMD3(
            enlarger.cFilterNeutral,
            enlarger.mFilterNeutral + enlarger.preflashMFilterShift,
            enlarger.yFilterNeutral + enlarger.preflashYFilterShift
        )
        return Self.colorEnlarger(lightSource: lightSource, filterCCValues: cc)
    }
}
