import Foundation
import Metal
import Observation
import SOLBELibrary
import SpektrafilmCore

/// Whether photos can be exported while another one is being edited: the user's choice and what a short benchmark says.
@MainActor
@Observable
final class ExportCapability {
    private enum Key { static let mode = "mac.backgroundExport", diagnosis = "mac.exportDiagnosis" }

    /// Memory the editor and its previews need besides an export.
    nonisolated static let editorBytes = 1 << 30
    /// The sample that is exported: as large as a 24 MP photo.
    private nonisolated static let sampleSize = (width: 6000, height: 4000)

    var mode: BackgroundExportMode { didSet { defaults.set(mode.rawValue, forKey: Key.mode) } }
    private(set) var diagnosis: ExportDiagnosis? {
        didSet { defaults.set(try? JSONEncoder().encode(diagnosis), forKey: Key.diagnosis) }
    }
    private(set) var isDiagnosing = false
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var task: Task<Void, Never>?

    init(defaults: UserDefaults) {
        self.defaults = defaults
        mode = defaults.string(forKey: Key.mode).flatMap(BackgroundExportMode.init) ?? .automatic
        let saved = defaults.data(forKey: Key.diagnosis).flatMap { try? JSONDecoder().decode(ExportDiagnosis.self, from: $0) }
        diagnosis = saved?.version == ExportDiagnosis.currentVersion ? saved : nil
    }

    func allowsEditing(photoFitsMemory: Bool) -> Bool {
        BackgroundExportPolicy.allowsEditing(mode, diagnosis: diagnosis, photoFitsMemory: photoFitsMemory)
    }

    func warns(isShortOfMemory: Bool) -> Bool {
        BackgroundExportPolicy.warns(mode, diagnosis: diagnosis, isShortOfMemory: isShortOfMemory)
    }

    func use(_ diagnosis: ExportDiagnosis?) { self.diagnosis = diagnosis }

    /// Exports a sample while a preview is dragged, and keeps the result.
    func diagnose() async {
        if let task { return await task.value }
        isDiagnosing = true
        let task = Task {
            let speed = await Self.picturesPerSecond()
            let needed = Self.sampleSize.width * Self.sampleSize.height * EditorViewModel.exportBytesPerPixel + Self.editorBytes
            diagnosis = ExportDiagnosis(picturesPerSecond: speed, hasEnoughMemory: needed < ProcessMemoryBudget.available())
        }
        self.task = task
        await task.value
        self.task = nil
        isDiagnosing = false
    }

    /// 0 when the film cannot be computed on this Mac's GPU.
    private nonisolated static func picturesPerSecond() async -> Double {
        let exporter = MetalSimulationBackend.background, editor = MetalSimulationBackend.shared
        guard let device = exporter.metalDevice, let sample = makeSample(device) else { return 0 }
        var params = await EditorViewModel.makeDefaultParams()
        params.io.inputColorSpace = ExportColorSpace.displayP3.rawValue
        params.io.inputCCTFDecoding = false
        let base = params
        let preview = makePreview()
        // Compile the shaders first; that happens once per launch.
        guard (try? await editor.simulate(image: preview, params: base)) != nil else { return 0 }

        let clock = ProcessInfo.processInfo
        let export = Task.detached(priority: .userInitiated) {
            let result = try? await exporter.simulateTexture(inputTexture: sample, params: base, stageHandler: { _ in })
            exporter.releaseTransientResources()
            return result != nil
        }
        let isDone = Flag()
        let watcher = Task.detached { _ = await export.value; isDone.raise() }
        // Like a hand on a slider: a film setting changes the negative, a print setting only the print.
        let start = clock.systemUptime
        var pictures = 0
        var changed = base
        while !isDone.isUp, clock.systemUptime - start < 8 {
            if pictures % 2 == 0 {
                changed.camera.exposureCompensationEV = 0.3 * sin(Double(pictures) / 5)
            } else {
                changed.enlarger.printExposure = base.enlarger.printExposure * (1 + 0.2 * sin(Double(pictures) / 5))
            }
            guard (try? await editor.simulate(image: preview, params: changed, filmInputID: "diagnosis", stageHandler: nil)) != nil else { break }
            pictures += 1
        }
        let seconds = clock.systemUptime - start
        export.cancel()
        _ = await watcher.value
        return Double(pictures) / max(seconds, 0.001)
    }

    private nonisolated static func makePreview() -> ImageBuffer {
        let width = LivePreview.draftLongEdge, height = width * 2 / 3
        var data = [Float](repeating: 0, count: width * height * 3)
        for y in 0..<height {
            for x in 0..<width {
                let i = (y * width + x) * 3
                data[i] = Float(x) / Float(width)
                data[i + 1] = Float(y) / Float(height)
                data[i + 2] = 0.3
            }
        }
        return ImageBuffer(width: width, height: height, channels: 3, data: data)
    }

    private nonisolated static func makeSample(_ device: MTLDevice) -> MTLTexture? {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float, width: sampleSize.width, height: sampleSize.height, mipmapped: false
        )
        descriptor.storageMode = .shared
        descriptor.usage = [.shaderRead, .shaderWrite]
        guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
        let row = (0..<sampleSize.width).flatMap { x -> [Float16] in
            let light = Float16(x) / Float16(sampleSize.width)
            return [light, 0.3, 1 - light, 1]
        }
        row.withUnsafeBytes { bytes in
            for y in 0..<sampleSize.height {
                texture.replace(region: MTLRegionMake2D(0, y, sampleSize.width, 1), mipmapLevel: 0,
                                withBytes: bytes.baseAddress!, bytesPerRow: bytes.count)
            }
        }
        return texture
    }
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isUp: Bool { lock.withLock { value } }
    func raise() { lock.withLock { value = true } }
}
