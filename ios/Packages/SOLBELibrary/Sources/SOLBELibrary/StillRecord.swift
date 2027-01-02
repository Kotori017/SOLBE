import Foundation

/// A saved look that can be applied to other photos.
public struct StillRecord: Codable, Identifiable, Equatable, Sendable {
    public static let currentVersion = 1

    public private(set) var version = Self.currentVersion
    public let id: UUID
    public var name: String
    public let created: Date
    /// sRGB, 0...1.
    public var colors: [[Double]]
    /// The edit as its own file format, which has its own version.
    public var edit: Data

    public init(id: UUID = UUID(), name: String, created: Date = Date(), colors: [[Double]], edit: Data) {
        self.id = id
        self.name = name
        self.created = created
        self.colors = colors
        self.edit = edit
    }

    /// A, B … Z, AA, AB …, the first that is not taken.
    public static func nextName(after names: [String]) -> String {
        let taken = Set(names)
        var number = 1
        while true {
            var name = "", rest = number
            while rest > 0 {
                name = String(UnicodeScalar(UInt8(65 + (rest - 1) % 26))) + name
                rest = (rest - 1) / 26
            }
            if !taken.contains(name) { return name }
            number += 1
        }
    }
}
