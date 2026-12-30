import Foundation

/// Errors thrown while loading or validating film and print profiles.
public enum ProfileRepositoryError: Error, LocalizedError {
    case missingProfilesDirectory
    case profileNotFound(String)
    case invalidProfile(String, String)

    public var errorDescription: String? {
        switch self {
        case .missingProfilesDirectory:
            return "Could not locate bundled profile JSON files in SpektrafilmCore resources."
        case .profileNotFound(let stock):
            return "Film/print profile '\(stock)' was not found."
        case .invalidProfile(let stock, let reason):
            return "Invalid profile '\(stock)': \(reason)"
        }
    }
}

/// High-level grouping for film and print stocks shown in the UI.
public enum StockCategory: String, CaseIterable, Codable, Sendable, Identifiable {
    case negative
    case positive
    case cine
    case print

    public var id: String { rawValue }

    public var displayTitle: String {
        switch self {
        case .negative: return "Color Negative"
        case .positive: return "Slide / Positive"
        case .cine: return "Motion Picture"
        case .print: return "Print Paper & Cine Print"
        }
    }
}

/// Lightweight metadata summary for stock pickers and menus.
public struct ProfileSummary: Identifiable, Hashable, Sendable {
    public let stock: String
    public let name: String
    public let category: StockCategory
    public let type: String
    public let support: String
    public let stage: String
    public let use: String
    public let antihalation: String
    public let targetPrint: String?
    public let referenceIlluminant: String
    public let viewingIlluminant: String

    public var id: String { stock }

    public init(profile: Profile, category: StockCategory) {
        self.stock = profile.info.stock
        self.name = profile.info.name.isEmpty ? Self.fallbackDisplayName(for: profile.info.stock) : profile.info.name
        self.category = category
        self.type = profile.info.type
        self.support = profile.info.support
        self.stage = profile.info.stage
        self.use = profile.info.use
        self.antihalation = profile.info.antihalation
        self.targetPrint = profile.info.targetPrint
        self.referenceIlluminant = profile.info.referenceIlluminant
        self.viewingIlluminant = profile.info.viewingIlluminant
    }

    public static func fallbackDisplayName(for stock: String) -> String {
        stock
            .split(separator: "_")
            .map { part in
                let s = String(part)
                if s.hasPrefix("push") { return s.capitalized }
                return s.prefix(1).uppercased() + s.dropFirst()
            }
            .joined(separator: " ")
    }
}

/// Loads and indexes all bundled Spektrafilm film and print profiles.
public final class ProfileRepository: Sendable {
    public static let shared: ProfileRepository = {
        do {
            return try ProfileRepository(bundle: .module)
        } catch {
            fatalError("Failed to initialize Spektrafilm ProfileRepository: \(error)")
        }
    }()

    public let profilesByStock: [String: Profile]
    public let allProfileSlugs: [String]
    public let filmProfiles: [Profile]
    public let printProfiles: [Profile]
    public let filmSummaries: [ProfileSummary]
    public let printSummaries: [ProfileSummary]

    public init(bundle: Bundle? = nil) throws {
        let resolvedBundle = bundle ?? .module
        let urls = SpektrafilmResourceLocator.urls(
            forResourcesWithExtension: "json",
            subdirectory: "profiles",
            in: resolvedBundle
        )
        guard !urls.isEmpty else {
            throw ProfileRepositoryError.missingProfilesDirectory
        }

        let decoder = JSONDecoder()
        var loaded: [String: Profile] = [:]
        for url in urls {
            let data = try Data(contentsOf: url)
            let profile = try decoder.decode(Profile.self, from: data)
            let slug = url.deletingPathExtension().lastPathComponent
            try Self.validate(profile: profile, stock: slug)
            loaded[profile.info.stock.isEmpty ? slug : profile.info.stock] = profile
        }

        self.profilesByStock = loaded
        self.allProfileSlugs = loaded.keys.sorted()

        let sortedProfiles = self.allProfileSlugs.compactMap { loaded[$0] }
        let films = sortedProfiles
            .filter { $0.isFilming }
            .sorted { Self.sortOrder($0) < Self.sortOrder($1) }
        let prints = sortedProfiles
            .filter { $0.isPrinting }
            .sorted { Self.sortOrder($0) < Self.sortOrder($1) }

        self.filmProfiles = films
        self.printProfiles = prints
        self.filmSummaries = films.map { ProfileSummary(profile: $0, category: Self.category(for: $0)) }
        self.printSummaries = prints.map { ProfileSummary(profile: $0, category: Self.category(for: $0)) }
    }

    public func profile(named stock: String) throws -> Profile {
        guard let profile = profilesByStock[stock] else {
            throw ProfileRepositoryError.profileNotFound(stock)
        }
        return profile
    }

    public func profileIfPresent(named stock: String) -> Profile? {
        profilesByStock[stock]
    }

    public func displayName(for stock: String) -> String {
        guard let profile = profilesByStock[stock] else {
            return ProfileSummary.fallbackDisplayName(for: stock)
        }
        return profile.info.name.isEmpty
            ? ProfileSummary.fallbackDisplayName(for: stock)
            : profile.info.name
    }

    public func filmProfiles(in category: StockCategory) -> [Profile] {
        filmProfiles.filter { Self.category(for: $0) == category }
    }

    public func filmSummaries(in category: StockCategory) -> [ProfileSummary] {
        filmSummaries.filter { $0.category == category }
    }

    public func groupedFilmSummaries() -> [(category: StockCategory, items: [ProfileSummary])] {
        let order: [StockCategory] = [.negative, .positive, .cine]
        return order.compactMap { category in
            let items = filmSummaries(in: category)
            return items.isEmpty ? nil : (category, items)
        }
    }

    public static func category(for profile: Profile) -> StockCategory {
        if profile.isPrinting { return .print }
        if profile.isCine { return .cine }
        if profile.isPositive { return .positive }
        return .negative
    }

    private static func sortOrder(_ profile: Profile) -> (Int, String) {
        let cat = category(for: profile)
        let rank: Int
        switch cat {
        case .negative: rank = 0
        case .positive: rank = 1
        case .cine: rank = 2
        case .print: rank = profile.isPaper ? 0 : 1
        }
        let label = profile.info.name.isEmpty ? profile.info.stock : profile.info.name
        return (rank, label.lowercased())
    }

    private static func validate(profile: Profile, stock: String) throws {
        let d = profile.data
        guard !d.wavelengths.isEmpty else {
            throw ProfileRepositoryError.invalidProfile(stock, "empty wavelengths")
        }
        guard d.logExposure.count == d.densityCurves.count else {
            throw ProfileRepositoryError.invalidProfile(stock, "log_exposure/density_curves count mismatch")
        }
        guard d.logSensitivity.count == d.wavelengths.count,
              d.channelDensity.count == d.wavelengths.count,
              d.baseDensity.count == d.wavelengths.count,
              d.midscaleNeutralDensity.count == d.wavelengths.count else {
            throw ProfileRepositoryError.invalidProfile(stock, "spectral array length mismatch")
        }
    }
}
