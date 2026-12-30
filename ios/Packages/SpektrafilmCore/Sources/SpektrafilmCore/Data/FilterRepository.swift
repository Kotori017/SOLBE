import Foundation

public enum FilterRepositoryError: Error, LocalizedError {
    case missingResource(String)
    case malformedCSV(String)

    public var errorDescription: String? {
        switch self {
        case .missingResource(let name):
            return "Missing bundled filter resource '\(name)'."
        case .malformedCSV(let path):
            return "Malformed filter CSV at '\(path)'."
        }
    }
}

public enum DichroicBrand: String, CaseIterable, Codable, Sendable {
    case custom
    case thorlabs
    case edmundOptics = "edmund_optics"
    case durstDigitalLight = "durst_digital_light"
}

/// Loads neutral print filter tables and dichroic / heat-absorbing / lens transmission filters,
/// interpolating CSV spectra onto the standard 81 wavelengths (`380...780` nm, 5 nm step) with Akima 1D splines.
public final class FilterRepository: Sendable {
    public static let shared: FilterRepository = {
        do {
            return try FilterRepository(bundle: .module)
        } catch {
            fatalError("Failed to initialize Spektrafilm FilterRepository: \(error)")
        }
    }()

    public let wavelengths: [Double]
    /// Mapping: `printStock -> illuminant -> filmStock -> [C, M, Y]`.
    public let neutralPrintFilters: [String: [String: [String: [Double]]]]
    public let customDichroics: [[Double]]
    public let thorlabsDichroics: [[Double]]
    public let edmundOpticsDichroics: [[Double]]
    public let durstDigitalLightDichroics: [[Double]]
    public let schottKG1: [Double]
    public let schottKG3: [Double]
    public let schottKG5: [Double]
    public let canon24f28IS: [Double]

    public init(bundle: Bundle? = nil, wavelengths: [Double]? = nil) throws {
        let resolvedBundle = bundle ?? .module
        let resolvedWavelengths = wavelengths ?? SpectralTables.shared.wavelengths
        self.wavelengths = resolvedWavelengths

        guard let npfURL = SpektrafilmResourceLocator.url(
            forResource: "neutral_print_filters",
            withExtension: "json",
            subdirectory: "filters",
            in: resolvedBundle
        ) else {
            throw FilterRepositoryError.missingResource("filters/neutral_print_filters.json")
        }
        let npfData = try Data(contentsOf: npfURL)
        self.neutralPrintFilters = try JSONDecoder().decode(
            [String: [String: [String: [Double]]]].self,
            from: npfData
        )

        self.customDichroics = Self.createCombinedDichroicFilter(wavelengths: resolvedWavelengths)
        self.thorlabsDichroics = try Self.loadDichroicFilters(
            brand: "thorlabs",
            wavelengths: resolvedWavelengths,
            bundle: resolvedBundle
        )
        self.edmundOpticsDichroics = try Self.loadDichroicFilters(
            brand: "edmund_optics",
            wavelengths: resolvedWavelengths,
            bundle: resolvedBundle
        )
        self.durstDigitalLightDichroics = try Self.loadDichroicFilters(
            brand: "durst_digital_light",
            wavelengths: resolvedWavelengths,
            bundle: resolvedBundle
        )

        self.schottKG1 = try Self.loadSingleFilter(
            name: "KG1",
            brand: "schott",
            type: "heat_absorbing",
            percentTransmittance: false,
            wavelengths: resolvedWavelengths,
            bundle: resolvedBundle
        )
        self.schottKG3 = try Self.loadSingleFilter(
            name: "KG3",
            brand: "schott",
            type: "heat_absorbing",
            percentTransmittance: false,
            wavelengths: resolvedWavelengths,
            bundle: resolvedBundle
        )
        self.schottKG5 = try Self.loadSingleFilter(
            name: "KG5",
            brand: "schott",
            type: "heat_absorbing",
            percentTransmittance: false,
            wavelengths: resolvedWavelengths,
            bundle: resolvedBundle
        )
        self.canon24f28IS = try Self.loadSingleFilter(
            name: "canon_24_f28_is",
            brand: "canon",
            type: "lens_transmission",
            percentTransmittance: true,
            wavelengths: resolvedWavelengths,
            bundle: resolvedBundle
        )
    }

    public func neutralPrintFilter(
        printStock: String,
        illuminant: String,
        filmStock: String
    ) -> (c: Double, m: Double, y: Double)? {
        guard let values = neutralPrintFilters[printStock]?[illuminant]?[filmStock],
              values.count >= 3 else {
            return nil
        }
        return (values[0], values[1], values[2])
    }

    public func dichroicFilters(brand: DichroicBrand) -> [[Double]] {
        switch brand {
        case .custom: return customDichroics
        case .thorlabs: return thorlabsDichroics
        case .edmundOptics: return edmundOpticsDichroics
        case .durstDigitalLight: return durstDigitalLightDichroics
        }
    }

    public static func createCombinedDichroicFilter(
        wavelengths: [Double],
        transitions: [Double] = [12, 8, 8, 8],
        edges: [Double] = [516, 500, 610, 607]
    ) -> [[Double]] {
        wavelengths.map { wl in
            let c = 0.5 * (-erf((wl - edges[3]) / transitions[3])) + 0.5
            let mRaw = wl <= 550.0
                ? -erf((wl - edges[1]) / transitions[1])
                : erf((wl - edges[2]) / transitions[2])
            let m = 0.5 * mRaw + 0.5
            let y = 0.5 * erf((wl - edges[0]) / transitions[0]) + 0.5
            return [c, m, y]
        }
    }

    private static func loadDichroicFilters(
        brand: String,
        wavelengths: [Double],
        bundle: Bundle
    ) throws -> [[Double]] {
        let channels = ["c", "m", "y"]
        var cols: [[Double]] = []
        for ch in channels {
            let sub = "filters/dichroics/\(brand)"
            let name = "filter_\(ch)"
            guard let url = SpektrafilmResourceLocator.url(
                forResource: name,
                withExtension: "csv",
                subdirectory: sub,
                in: bundle
            ) else {
                throw FilterRepositoryError.missingResource("\(sub)/\(name).csv")
            }
            let (xs, ys) = try parseCSV(url: url, scale: 100.0)
            cols.append(akimaInterpolate(x: xs, y: ys, xi: wavelengths))
        }
        return wavelengths.indices.map { idx in
            [cols[0][idx], cols[1][idx], cols[2][idx]]
        }
    }

    private static func loadSingleFilter(
        name: String,
        brand: String,
        type: String,
        percentTransmittance: Bool,
        wavelengths: [Double],
        bundle: Bundle
    ) throws -> [Double] {
        let sub = "filters/\(type)/\(brand)"
        guard let url = SpektrafilmResourceLocator.url(
            forResource: name,
            withExtension: "csv",
            subdirectory: sub,
            in: bundle
        ) else {
            throw FilterRepositoryError.missingResource("\(sub)/\(name).csv")
        }
        let scale = percentTransmittance ? 100.0 : 1.0
        let (xs, ys) = try parseCSV(url: url, scale: scale)
        return akimaInterpolate(x: xs, y: ys, xi: wavelengths)
    }

    /// Parses comma-separated `wavelength,value`, sorting by wavelength and deduplicating identical x
    /// (keeping first occurrence, matching `np.unique(..., return_index=True)`).
    private static func parseCSV(url: URL, scale: Double) throws -> ([Double], [Double]) {
        let text = try String(contentsOf: url, encoding: .utf8)
        var pairs: [(x: Double, y: Double, index: Int)] = []
        var lineIndex = 0
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            let parts = trimmed.split(separator: ",")
            guard parts.count >= 2,
                  let x = Double(parts[0].trimmingCharacters(in: .whitespaces)),
                  let y = Double(parts[1].trimmingCharacters(in: .whitespaces)) else {
                throw FilterRepositoryError.malformedCSV(url.path)
            }
            pairs.append((x, y / scale, lineIndex))
            lineIndex += 1
        }
        guard pairs.count >= 2 else {
            throw FilterRepositoryError.malformedCSV(url.path)
        }

        pairs.sort { a, b in
            if a.x == b.x { return a.index < b.index }
            return a.x < b.x
        }

        var xs: [Double] = []
        var ys: [Double] = []
        xs.reserveCapacity(pairs.count)
        ys.reserveCapacity(pairs.count)
        var lastX: Double?
        for pair in pairs {
            if let lx = lastX, pair.x == lx { continue }
            xs.append(pair.x)
            ys.append(pair.y)
            lastX = pair.x
        }
        return (xs, ys)
    }

    /// Matches `scipy.interpolate.Akima1DInterpolator(x, y)(xi)` (`method="akima"`, `extrapolate=False`).
    static func akimaInterpolate(x: [Double], y: [Double], xi: [Double]) -> [Double] {
        let n = x.count
        precondition(n == y.count && n >= 2)

        if n == 2 {
            let slope = (y[1] - y[0]) / (x[1] - x[0])
            return xi.map { val in
                if val < x[0] || val > x[1] { return .nan }
                return y[0] + slope * (val - x[0])
            }
        }

        // Segment slopes m[0 ..< n-1], plus 2 extrapolated slopes on each end (total n + 3).
        var m = [Double](repeating: 0, count: n + 3)
        for i in 0..<(n - 1) {
            m[i + 2] = (y[i + 1] - y[i]) / (x[i + 1] - x[i])
        }
        m[1] = 2.0 * m[2] - m[3]
        m[0] = 2.0 * m[1] - m[2]
        m[n + 1] = 2.0 * m[n] - m[n - 1]
        m[n + 2] = 2.0 * m[n + 1] - m[n]

        // Differences of adjacent slopes
        var dm = [Double](repeating: 0, count: n + 2)
        for i in 0..<(n + 2) {
            dm[i] = abs(m[i + 1] - m[i])
        }

        // Derivatives t[0 ..< n]
        var t = [Double](repeating: 0, count: n)
        for i in 0..<n {
            let f1 = dm[i + 2]
            let f2 = dm[i]
            let f12 = f1 + f2
            if f12 > 0.0 {
                t[i] = (f1 * m[i + 1] + f2 * m[i + 2]) / f12
            } else {
                t[i] = 0.5 * (m[i + 1] + m[i + 2])
            }
        }

        return xi.map { val in
            if val < x[0] || val > x[n - 1] {
                return .nan
            }
            if val == x[n - 1] {
                return y[n - 1]
            }
            // Binary search for interval i such that x[i] <= val < x[i+1]
            var lo = 0
            var hi = n - 2
            while lo < hi {
                let mid = (lo + hi + 1) / 2
                if x[mid] <= val {
                    lo = mid
                } else {
                    hi = mid - 1
                }
            }
            let i = lo
            let dx = x[i + 1] - x[i]
            let mi = m[i + 2]
            let c0 = y[i]
            let c1 = t[i]
            let c2 = (3.0 * mi - 2.0 * t[i] - t[i + 1]) / dx
            let c3 = (t[i] + t[i + 1] - 2.0 * mi) / (dx * dx)
            let h = val - x[i]
            return c0 + h * (c1 + h * (c2 + h * c3))
        }
    }
}
