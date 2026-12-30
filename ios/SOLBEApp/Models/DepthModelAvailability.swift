import Foundation

/// Depth Pro 2 depth choice: S (preview) or a single-pass H+ resolution tier.
enum LensDepthVariant: String, CaseIterable, Codable, Sendable, Equatable {
    /// Fast live preview.
    case small
    /// Depth Pro 2 H+ 2048 tier, single pass.
    case huge2048
    case huge2560

    /// H+ long edge. S uses its single built-in tier.
    var resolutionTier: Int? {
        switch self {
        case .small: return nil
        case .huge2048: return 2048
        case .huge2560: return 2560
        }
    }

    /// One-line explanation shown under export depth pickers.
    var exportHint: String {
        switch self {
        case .small: return "Depth Pro 2 S"
        case .huge2048: return String(localized: "H+ 2048: single-pass 2048px depth for export.")
        case .huge2560: return String(localized: "H+ 2560: single-pass 2560px depth for export.")
        }
    }

    var shortLabel: String {
        switch self {
        case .small: return "S"
        case .huge2048: return "H+ 2048"
        case .huge2560: return "H+ 2560"
        }
    }
}

struct DepthModelAvailability: Sendable {
    let variants: [LensDepthVariant]

    var hasSmall: Bool { variants.contains(.small) }
    var hasHuge: Bool { variants.contains(.huge2048) || variants.contains(.huge2560) }

    var importError: LensEmulationError? {
        switch (hasSmall, hasHuge) {
        case (true, true): return nil
        case (false, true): return .missingDepthModels("S")
        case (true, false): return .missingDepthModels("H+")
        case (false, false): return .missingDepthModels("S + H+")
        }
    }

    var exportChoices: [LensDepthVariant] {
        importError == nil ? variants.filter { $0 != .small } : []
    }

    func exportVariant(for requested: LensDepthVariant) -> LensDepthVariant {
        // Keep an installed H+ tier selected while S is being reimported.
        if requested != .small, variants.contains(requested) { return requested }
        return variants.first { $0 != .small } ?? .huge2048
    }
}
