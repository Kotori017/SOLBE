import Foundation
import Observation
import SOLBELibrary
import SpektrafilmCore

/// The saved stills and which of their settings are applied.
@MainActor
@Observable
final class StillGallery {
    private static let itemsKey = "mac.stillItems"

    private(set) var stills: [StillRecord] = []
    private(set) var edits: [UUID: PhotoEdit] = [:]
    /// The still whose settings the photo on screen has.
    var currentID: UUID?
    /// What applying a still changes. Remembered between launches.
    var items: Set<StillItem> {
        didSet { defaults.set(items.map(\.rawValue).sorted(), forKey: Self.itemsKey) }
    }

    @ObservationIgnored private let store: PhotoLibraryStore
    @ObservationIgnored private let defaults: UserDefaults

    init(store: PhotoLibraryStore, defaults: UserDefaults) {
        self.store = store
        self.defaults = defaults
        items = defaults.stringArray(forKey: Self.itemsKey).map { Set($0.compactMap(StillItem.init)) } ?? StillItem.standard
        for still in store.stills() {
            guard let edit = try? PhotoEdit.read(still.edit) else { continue }
            stills.append(still)
            edits[still.id] = edit
        }
    }

    subscript(id: UUID) -> StillRecord? { stills.first { $0.id == id } }

    func save(_ edit: PhotoEdit, replacing id: UUID? = nil) async throws {
        let colors = try await Self.colors(of: edit)
        let data = try JSONEncoder().encode(edit)
        if let id {
            try change(id) {
                $0.colors = colors
                $0.edit = data
            }
            edits[id] = edit
            currentID = id
        } else {
            let still = StillRecord(name: StillRecord.nextName(after: stills.map(\.name)), colors: colors, edit: data)
            try store.save(still)
            stills.append(still)
            edits[still.id] = edit
            currentID = still.id
        }
    }

    func rename(_ id: UUID, to name: String) throws {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty { try change(id) { $0.name = name } }
    }

    func remove(_ id: UUID) throws {
        try store.removeStill(id)
        stills.removeAll { $0.id == id }
        edits[id] = nil
        if currentID == id { currentID = nil }
    }

    /// Finds the still that would change nothing on a photo with this edit.
    func match(_ edit: PhotoEdit) {
        func isApplied(_ id: UUID) -> Bool {
            edits[id].flatMap { try? edit.applying($0, items: items) } == edit
        }
        if let currentID, isApplied(currentID) { return }
        currentID = items.isEmpty ? nil : stills.first { isApplied($0.id) }?.id
    }

    private func change(_ id: UUID, _ body: (inout StillRecord) -> Void) throws {
        guard let position = stills.firstIndex(where: { $0.id == id }) else { return }
        var still = stills[position]
        body(&still)
        try store.save(still)
        stills[position] = still
    }

    // MARK: - Colours on the card

    /// Linear sRGB blue, red, yellow and green, the same for every still so that cards can be compared. Black, grey
    /// and white next to them give an automatic scanner something to set its levels by.
    private static let patches: [SIMD3<Float>] = [
        [0.06, 0.22, 0.55], [0.48, 0.03, 0.03], [0.72, 0.48, 0.06], [0.06, 0.32, 0.12],
        [0.01, 0.01, 0.01], [0.18, 0.18, 0.18], [0.85, 0.85, 0.85],
    ]

    private static func colors(of edit: PhotoEdit) async throws -> [[Double]] {
        let plain = EditorViewModel.makeDefaultParams()
        let blank = PhotoEdit(params: plain, raw: ProRAWDecodeParams(), bypassesFilm: false, bypassTone: nil,
                              lens: LensEmulationSettings())
        let look = try blank.applying(edit, items: [.film, .color])
        var params = try look.resolvedParams(live: plain)
        params.io.inputColorSpace = "sRGB"
        params.io.inputCCTFDecoding = false
        params.io.outputColorSpace = "sRGB"
        params.io.outputCCTFEncoding = true
        params.io.filmAspectRatio = nil
        params.debug.deactivateSpatialEffects = true
        params.debug.deactivateStochasticEffects = true
        params = ParamsBuilder.digestParams(params, applyStocksSpecifics: false)

        let size = 16, width = size * patches.count
        let saturation = Float(edit.raw.saturation)
        let colors = patches.map { color -> SIMD3<Float> in
            let luminance = color.x * 0.2126 + color.y * 0.7152 + color.z * 0.0722
            let gray = SIMD3<Float>(repeating: luminance)
            return pointwiseMax(gray + (color - gray) * saturation, .zero)
        }
        var data: [Float] = []
        for _ in 0..<size {
            for x in 0..<width { data += [colors[x / size].x, colors[x / size].y, colors[x / size].z] }
        }
        let input = ImageBuffer(width: width, height: size, data: data)
        func sample(_ image: ImageBuffer, _ encode: (Double) -> Double) -> [[Double]] {
            (0..<4).map { patch in
                let x = (Double(patch) + 0.5) / Double(patches.count) * Double(image.width)
                let start = (image.height / 2 * image.width + Int(x)) * image.channels
                return (0..<3).map { encode(Double(image.data[start + $0])) }
            }
        }
        if look.bypassesFilm {
            return sample(input) { $0 <= 0.0031308 ? $0 * 12.92 : 1.055 * pow($0, 1 / 2.4) - 0.055 }
        }
        return sample(try await MetalSimulationBackend.shared.simulate(image: input, params: params).image) {
            min(max($0, 0), 1)
        }
    }
}
