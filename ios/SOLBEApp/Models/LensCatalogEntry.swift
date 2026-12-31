import Foundation

/// Descriptor for a bundled or installed `.lenspack` optical profile.
struct LensCatalogEntry: Identifiable, Equatable, Sendable {
    let id: String
    let shortName: String
    let brand: String
    let cardTitle: String
    let fullName: String
    let focalLengthMM: Int
    /// 35mm-equivalent focal length used when auto-matching a lens to EXIF focal length.
    let focalLength35mmEquiv: Int
    let maxFNumber: Double
    let tag: String
    let apertureStops: [Double]

    init(
        id: String,
        shortName: String,
        brand: String,
        cardTitle: String,
        fullName: String,
        focalLengthMM: Int,
        focalLength35mmEquiv: Int? = nil,
        maxFNumber: Double,
        tag: String,
        apertureStops: [Double] = []
    ) {
        self.id = id
        self.shortName = shortName
        self.brand = brand
        self.cardTitle = cardTitle
        self.fullName = fullName
        self.focalLengthMM = focalLengthMM
        self.focalLength35mmEquiv = focalLength35mmEquiv ?? focalLengthMM
        self.maxFNumber = maxFNumber
        self.tag = tag
        self.apertureStops = apertureStops
    }

    static let bundledCatalog: [LensCatalogEntry] = [
        LensCatalogEntry(
            id: "hasselblad_hc_50_f35_ii",
            shortName: "HC 50",
            brand: "HASSELBLAD",
            cardTitle: "HC 50mm II",
            fullName: "Hasselblad HC 50mm f/3.5 II",
            focalLengthMM: 50,
            focalLength35mmEquiv: 31,
            maxFNumber: 2.173,
            tag: "31mm f2.2"
        ),
        LensCatalogEntry(
            id: "hasselblad_hc_80_f28",
            shortName: "HC 80",
            brand: "HASSELBLAD",
            cardTitle: "HC 80mm",
            fullName: "Hasselblad HC 80mm f/2.8",
            focalLengthMM: 80,
            focalLength35mmEquiv: 51,
            maxFNumber: 1.738,
            tag: "51mm f1.7"
        ),
        LensCatalogEntry(
            id: "hasselblad_hc_150_f32",
            shortName: "HC 150",
            brand: "HASSELBLAD",
            cardTitle: "HC 150mm",
            fullName: "Hasselblad HC 150mm f/3.2",
            focalLengthMM: 150,
            focalLength35mmEquiv: 93,
            maxFNumber: 1.986,
            tag: "93mm f2.0"
        ),
    ]

    static func entry(for id: String?) -> LensCatalogEntry? {
        guard let id else { return nil }
        return bundledCatalog.first { $0.id == id }
            ?? LensEmulationEngine.shared.availableCatalogEntries.first { $0.id == id }
    }

    static func installedEntry(id: String) -> LensCatalogEntry? {
        guard let url = LensPackStore.installedPackURL(id: id),
              let manifest = try? LensPackStore.validate(url),
              let focal = Int(exactly: manifest.lens.focalLengthMM.rounded()) else { return nil }
        let lens = manifest.lens
        let title = lens.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let shortName = title.count > 22 ? String(title.prefix(21)) + "…" : title
        return LensCatalogEntry(
            id: id, shortName: shortName, brand: String(id.prefix(18)), cardTitle: shortName,
            fullName: title, focalLengthMM: max(1, focal), maxFNumber: Double(lens.maxFNumber),
            tag: "\(max(1, focal))mm " + String(format: "f%.1f", lens.maxFNumber),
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
