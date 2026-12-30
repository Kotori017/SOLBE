import Foundation
import simd

/// Print viewing glare matching `spektrafilm.model.glare`.
public enum Glare {

    public static func addGlare(
        _ xyz: DoubleImage,
        illuminantXYZ: SIMD3<Double>,
        glare: GlareParams?,
        seed: UInt64? = 42
    ) -> DoubleImage {
        guard let glare, glare.active, glare.percent > 0.0 else {
            return xyz
        }
        let amount = computeRandomGlareAmount(
            amount: glare.percent,
            roughness: glare.roughness,
            blur: glare.blur,
            width: xyz.width,
            height: xyz.height,
            seed: seed
        )
        var out = xyz.data
        let n = xyz.pixelCount
        for p in 0..<n {
            let g = amount[p]
            let idx = p * 3
            out[idx] += g * illuminantXYZ.x
            out[idx + 1] += g * illuminantXYZ.y
            out[idx + 2] += g * illuminantXYZ.z
        }
        return DoubleImage(width: xyz.width, height: xyz.height, channels: 3, data: out)
    }

    public static func computeRandomGlareAmount(
        amount: Double,
        roughness: Double,
        blur: Double,
        width: Int,
        height: Int,
        seed: UInt64? = 42
    ) -> [Double] {
        var rng = SeededRNG(seed: seed ?? UInt64.random(in: 0...UInt64.max))
        let n = width * height
        let std = roughness * amount
        var glare = [Double](repeating: 0.0, count: n)
        for i in 0..<n {
            glare[i] = rng.nextLognormal(mean: amount, std: std)
        }
        if blur > 0.0 {
            glare = Diffusion.fastGaussianFilter2D(glare, width: width, height: height, sigma: blur)
        }
        for i in 0..<n {
            glare[i] /= 100.0
        }
        return glare
    }
}
