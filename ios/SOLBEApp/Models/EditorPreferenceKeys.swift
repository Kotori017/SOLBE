/// UserDefaults keys for export settings that persist across launches.
enum ExportPreferenceKeys {
    static let format = "export.format.v2"
    static let colorSpace = "export.colorSpace"
    static let quality = "export.quality"
    static let autoDownscaleHighRes = "export.autoDownscaleHighRes"
    static let memorySafetyGuard = "export.memorySafetyGuard"
    static let includeDepthMap = "export.includeDepthMap"
}

/// UserDefaults keys for film rendering preferences that persist across launches.
enum FilmPreferenceKeys {
    static let scannerModel = "scanner.model"
}

/// UserDefaults keys for persisting preferred depth engine defaults across launches.
enum LensPreferenceKeys {
    static let exportDepthVariant = "lens.exportDepthVariant.v1"
}
