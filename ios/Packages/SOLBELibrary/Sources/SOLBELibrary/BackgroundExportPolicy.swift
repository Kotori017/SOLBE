import Foundation

public enum BackgroundExportMode: String, CaseIterable, Sendable {
    case automatic, always, never
}

/// What the benchmark found out about this Mac.
public struct ExportDiagnosis: Codable, Equatable, Sendable {
    public static let currentVersion = 1
    public static let smoothPicturesPerSecond = 15.0

    public var version = Self.currentVersion
    public var date: Date
    /// Previews a second while a setting moved and a photo was exported.
    public var picturesPerSecond: Double
    public var hasEnoughMemory: Bool

    public init(date: Date = Date(), picturesPerSecond: Double, hasEnoughMemory: Bool) {
        self.date = date
        self.picturesPerSecond = picturesPerSecond
        self.hasEnoughMemory = hasEnoughMemory
    }

    public var isFastEnough: Bool { picturesPerSecond >= Self.smoothPicturesPerSecond }
    public var isGood: Bool { isFastEnough && hasEnoughMemory }
}

public enum BackgroundExportPolicy {
    /// Whether editing goes on while a photo is exported. An unknown Mac counts as too slow.
    public static func allowsEditing(_ mode: BackgroundExportMode, diagnosis: ExportDiagnosis?, photoFitsMemory: Bool) -> Bool {
        switch mode {
        case .always: return true
        case .never: return false
        case .automatic: return diagnosis?.isGood == true && photoFitsMemory
        }
    }

    /// Whether to warn that editing may slow down. Only possible when the user insists.
    public static func warns(_ mode: BackgroundExportMode, diagnosis: ExportDiagnosis?, isShortOfMemory: Bool) -> Bool {
        mode == .always && (diagnosis?.isGood == false || isShortOfMemory)
    }
}
