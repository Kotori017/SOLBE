/// NaN-aware statistics for spectral tables and density curves.
public enum NanMath {
    public static func nanMean(_ values: [Double]) -> Double {
        var sum = 0.0
        var count = 0
        for v in values where !v.isNaN {
            sum += v
            count += 1
        }
        return count > 0 ? sum / Double(count) : .nan
    }

    /// Column-wise `np.nanmin(matrix, axis=0)` for `[row][col]` with 3 columns.
    public static func nanMinAxis0(_ matrix: [[Double]]) -> SIMD3<Double> {
        var m = SIMD3(Double.infinity, Double.infinity, Double.infinity)
        var found = SIMD3<Int>(0, 0, 0)
        for row in matrix where row.count >= 3 {
            for c in 0..<3 {
                let v = row[c]
                if !v.isNaN {
                    if v < m[c] { m[c] = v }
                    found[c] += 1
                }
            }
        }
        for c in 0..<3 where found[c] == 0 { m[c] = .nan }
        return m
    }

    /// Column-wise `np.nanmax(matrix, axis=0)` for `[row][col]` with 3 columns.
    public static func nanMaxAxis0(_ matrix: [[Double]]) -> SIMD3<Double> {
        var m = SIMD3(-Double.infinity, -Double.infinity, -Double.infinity)
        var found = SIMD3<Int>(0, 0, 0)
        for row in matrix where row.count >= 3 {
            for c in 0..<3 {
                let v = row[c]
                if !v.isNaN {
                    if v > m[c] { m[c] = v }
                    found[c] += 1
                }
            }
        }
        for c in 0..<3 where found[c] == 0 { m[c] = .nan }
        return m
    }

    /// Row-wise `np.nanmean(matrix, axis=1)` for `[row][col]`.
    public static func nanMeanAxis1(_ matrix: [[Double]]) -> [Double] {
        matrix.map { nanMean($0) }
    }
}
