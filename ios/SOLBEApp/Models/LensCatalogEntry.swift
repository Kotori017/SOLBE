import Foundation

/// Descriptor for a bundled or installed `.lenspack` optical profile.
struct LensCatalogEntry: Identifiable, Equatable, Sendable {
    let id: String
    let shortName: String
    let brand: String
    let stripeRGB: UInt32?
    let cardTitle: String
    let fullName: String
    let focalLengthMM: Int
    /// 35mm-equivalent focal length used when auto-matching a lens to EXIF focal length.
    let focalLength35mmEquiv: Int
    let maxFNumber: Double
    private let apertureScale: Double
    let showsEquivalentAperture: Bool
    let hasRealAperture: Bool
    let tag: String
    /// Selectable apertures as full-frame equivalents, widest first. Never empty.
    let apertureStops: [Double]

    init(
        id: String,
        shortName: String,
        brand: String,
        stripeRGB: UInt32? = nil,
        cardTitle: String,
        fullName: String,
        focalLengthMM: Int,
        focalLength35mmEquiv: Int? = nil,
        maxFNumber: Double,
        realMaxFNumber: Double?,
        sameFocalLength: Bool = false,
        tag: String,
        apertureStops: [Double] = []
    ) {
        self.id = id
        self.shortName = shortName
        self.brand = brand
        self.stripeRGB = stripeRGB
        self.cardTitle = cardTitle
        self.fullName = fullName
        self.focalLengthMM = focalLengthMM
        self.focalLength35mmEquiv = focalLength35mmEquiv ?? focalLengthMM
        self.maxFNumber = maxFNumber
        self.apertureScale = realMaxFNumber.map { $0 / maxFNumber } ?? 1
        self.showsEquivalentAperture = !sameFocalLength
        self.hasRealAperture = realMaxFNumber != nil
        self.tag = tag
        self.apertureStops = apertureStops.isEmpty ? Self.standardStops(from: maxFNumber) : apertureStops
    }

    static func standardStops(from maxFNumber: Double) -> [Double] {
        [maxFNumber] + [1.4, 2.0, 2.8, 4.0, 5.6].filter { $0 > maxFNumber + 0.05 }
    }

    /// The selectable stop fewest exposure stops away from `fNumber`; a tie goes to the wider one.
    func nearestStop(to fNumber: Double) -> Double {
        apertureStops.min { abs(log2($0 / fNumber)) < abs(log2($1 / fNumber)) } ?? maxFNumber
    }

    static let bundledCatalog: [LensCatalogEntry] = [
        LensCatalogEntry(
            id: "hasselblad_hc_50_f35_ii",
            shortName: "HC 50",
            brand: "HASSELBLAD",
            cardTitle: "HC 50mm F3.5 II",
            fullName: "Hasselblad HC 50mm f/3.5 II",
            focalLengthMM: 50,
            focalLength35mmEquiv: 31,
            maxFNumber: 2.173,
            realMaxFNumber: 3.5,
            tag: "645 · 31mm"
        ),
        LensCatalogEntry(
            id: "hasselblad_hc_80_f28",
            shortName: "HC 80",
            brand: "HASSELBLAD",
            cardTitle: "HC 80mm F2.8",
            fullName: "Hasselblad HC 80mm f/2.8",
            focalLengthMM: 80,
            focalLength35mmEquiv: 51,
            maxFNumber: 1.738,
            realMaxFNumber: 2.8,
            tag: "645 · 51mm"
        ),
        LensCatalogEntry(
            id: "hasselblad_hc_150_f32",
            shortName: "HC 150",
            brand: "HASSELBLAD",
            cardTitle: "HC 150mm F3.2",
            fullName: "Hasselblad HC 150mm f/3.2",
            focalLengthMM: 150,
            focalLength35mmEquiv: 93,
            maxFNumber: 1.986,
            realMaxFNumber: 3.2,
            tag: "645 · 93mm"
        ),
    ]

    static func entry(for id: String?) -> LensCatalogEntry? {
        guard let id else { return nil }
        return bundledCatalog.first { $0.id == id }
            ?? LensEmulationEngine.shared.availableCatalogEntries.first { $0.id == id }
    }

    func apertureLabel(_ equivalent: Double) -> String {
        Self.formatFNumber(equivalent * apertureScale)
    }

    static func formatFNumber(_ f: Double) -> String {
        String(format: f < 1 ? "f/%.2f" : "f/%.1f", f)
    }

    private static let sensorFormats: [(radius: ClosedRange<Float>, name: String)] = [
        (7.5...8.5, "1-inch"), (10.3...11.3, "M4/3"), (13.0...14.6, "APS-C"),
        (16.2...17.4, "APS-H"), (21.0...22.3, "Full Frame"), (26.5...28.0, "44×33"),
        (32.5...35.5, "645"), (38.5...40.5, "6×6"), (43.5...46.0, "6×7"),
        (49.0...52.0, "6×9"), (74.0...80.0, "4×5"), (152.0...162.0, "8×10"),
    ]

    private static func sensorName(format: String?, radius: Float?) -> String? {
        if let name = format?.trimmingCharacters(in: .whitespacesAndNewlines),
           (1...12).contains(name.count), name.rangeOfCharacter(from: .controlCharacters) == nil {
            return name
        }
        guard let radius, radius > 0, let diameter = Int(exactly: (2 * radius).rounded()) else { return nil }
        return sensorFormats.first { $0.radius.contains(radius) }?.name ?? "⌀\(diameter)mm"
    }

    private static func cardName(_ title: String, shortName: String, aperture: Float) -> String {
        let pattern = #"(?i)(?:(?<![a-z])|(?<=mm))f\s*/?\s*\d+(?:\.\d+)?"#
        if let range = title.range(of: pattern, options: .regularExpression) {
            if shortName.contains(title[range]) { return shortName }
            return "\(title[..<range.lowerBound].prefix(21))… \(title[range])"
        }
        var number = String(format: "%.2f", aperture)
        while number.last == "0" { number.removeLast() }
        if number.last == "." { number.removeLast() }
        return "\(shortName) F\(number)"
    }

    static func installedEntry(id: String) -> LensCatalogEntry? {
        guard let url = LensPackStore.installedPackURL(id: id),
              let manifest = try? LensPackStore.validate(url),
              let focal = Int(exactly: manifest.lens.focalLengthMM.rounded()) else { return nil }
        let lens = manifest.lens
        let brand = lens.brand?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let stripeRGB = lens.accentColor.flatMap { color -> UInt32? in
            guard color.first == "#", color.utf8.count == 7,
                  color.dropFirst().allSatisfy(\.isHexDigit) else { return nil }
            return UInt32(color.dropFirst(), radix: 16)
        }
        let real = manifest.realLens
        let sameFocalLength = real?.focalLengthMM?.rounded() == lens.focalLengthMM.rounded()
        let sensor = sensorName(format: real?.format, radius: real?.imageCircleRadiusMM)
        let focalTag = "\(max(1, focal))mm"
        let tag = sensor.map { sameFocalLength ? $0 : "\($0) · \(focalTag)" } ?? focalTag
        let aperture = real?.maxFNumber.flatMap { $0 > 0 ? $0 : nil }
        let title = lens.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let shortName = title.count > 22 ? String(title.prefix(21)) + "…" : title
        return LensCatalogEntry(
            id: id, shortName: shortName, brand: String((brand.isEmpty ? id : brand).prefix(18)),
            stripeRGB: stripeRGB,
            cardTitle: cardName(title, shortName: shortName, aperture: aperture ?? lens.maxFNumber),
            fullName: title, focalLengthMM: max(1, focal), maxFNumber: Double(lens.maxFNumber),
            realMaxFNumber: aperture.map(Double.init), sameFocalLength: sameFocalLength,
            tag: tag,
            apertureStops: manifest.atlas.fNumbers.map(Double.init)
        )
    }

    /// Selects the lens whose nominal 35mm-equivalent focal length is closest (in optical FoV ratio) to the photo's EXIF focal length.
    static func closest(
        toFocalLength35mmEquiv focalLength35mm: Double,
        in entries: [LensCatalogEntry]
    ) -> LensCatalogEntry? {
        let f = max(focalLength35mm, 1.0)
        return entries.min { a, b in
            let da = abs(log(Double(a.focalLength35mmEquiv) / f))
            let db = abs(log(Double(b.focalLength35mmEquiv) / f))
            if abs(da - db) > 1e-6 {
                return da < db
            }
            return a.focalLength35mmEquiv < b.focalLength35mmEquiv
        }
    }
}
