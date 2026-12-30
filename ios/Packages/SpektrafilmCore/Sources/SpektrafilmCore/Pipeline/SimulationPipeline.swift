import CoreFoundation
import Foundation

/// Canonical tap identifiers for the Spektrafilm simulation topology.
public enum PipelineTap {
    public static let rgbIn      = "rgb_in"
    public static let rgbPre     = "rgb_pre"
    public static let logEFilm   = "log_e_film"
    public static let cmyFilm    = "cmy_film"
    public static let logEPrint  = "log_e_print"
    public static let cmyPrint   = "cmy_print"
    public static let rgbOut     = "rgb_out"
}

public enum SimulationPipelineError: Error, LocalizedError {
    case unreachableTap(inject: String, collect: String)
    case unsupportedRGBToRawMethod(String)

    public var errorDescription: String? {
        switch self {
        case .unreachableTap(let inject, let collect):
            return "No pipeline node path reaches tap '\(collect)' from '\(inject)'."
        case .unsupportedRGBToRawMethod(let method):
            return "Unsupported rgb_to_raw method: '\(method)'."
        }
    }
}

// MARK: - SimulationPipeline

/// Tap-based Spektrafilm simulation orchestrator (`Double` CPU reference path) conforming to `SimulationBackend`.
public final class SimulationPipeline: SimulationBackend, @unchecked Sendable {
    public let name = "CPU (Double)"

    private struct Node {
        let reads: String
        let writes: String
        let label: String
        let run: (DoubleImage) throws -> DoubleImage
    }

    private let lock = NSLock()
    private var params: RuntimePhotoParams
    private var resizeService: ResizingService
    private var lutService: SpectralLUTService
    private var enlargerService: EnlargerService
    private var colorReferenceService: ColorReferenceService
    private var filmingStage: FilmingStage
    private var printingStage: PrintingStage
    private var scanningStage: ScanningStage

    public private(set) var timings: [String: Double] = [:]
    public private(set) var lastElapsedTime: Double = 0.0

    public init(params: RuntimePhotoParams) {
        self.params = params
        self.resizeService = ResizingService(io: params.io, filmFormatMM: params.camera.filmFormatMM)
        self.lutService = SpectralLUTService(lutResolution: params.settings.lutResolution)
        self.enlargerService = EnlargerService(enlarger: params.enlarger)
        self.colorReferenceService = ColorReferenceService(
            film: params.film,
            filmRender: params.filmRender,
            printProfile: params.print,
            printRender: params.printRender,
            blackCorrection: params.scanner.blackCorrection,
            whiteCorrection: params.scanner.whiteCorrection,
            blackLevel: params.scanner.blackLevel,
            whiteLevel: params.scanner.whiteLevel,
            ioParams: params.io
        )
        self.filmingStage = FilmingStage(
            film: params.film,
            filmRender: params.filmRender,
            camera: params.camera,
            io: params.io,
            settings: params.settings,
            lutService: self.lutService,
            resizeService: self.resizeService,
            enlargerService: self.enlargerService,
            colorReferenceService: self.colorReferenceService
        )
        self.printingStage = PrintingStage(
            film: params.film,
            filmRender: params.filmRender,
            printProfile: params.print,
            printRender: params.printRender,
            enlarger: params.enlarger,
            settings: params.settings,
            lutService: self.lutService,
            enlargerService: self.enlargerService,
            resizeService: self.resizeService,
            colorReferenceService: self.colorReferenceService
        )
        self.scanningStage = ScanningStage(
            film: params.film,
            filmRender: params.filmRender,
            printProfile: params.print,
            printRender: params.printRender,
            scanner: params.scanner,
            camera: params.camera,
            io: params.io,
            settings: params.settings,
            lutService: self.lutService,
            enlargerService: self.enlargerService,
            resizeService: self.resizeService,
            colorReferenceService: self.colorReferenceService
        )
    }

    /// Convenience init for `SimulationBackend` reuse with per-call params.
    public convenience init() throws {
        let defaultParams = try ParamsBuilder.createParams()
        self.init(params: defaultParams)
    }

    public func update(params newParams: RuntimePhotoParams) {
        lock.lock()
        defer { lock.unlock() }
        let cachedLUTService = self.lutService
        self.params = newParams
        self.resizeService = ResizingService(io: newParams.io, filmFormatMM: newParams.camera.filmFormatMM)
        self.enlargerService = EnlargerService(enlarger: newParams.enlarger)
        self.colorReferenceService = ColorReferenceService(
            film: newParams.film,
            filmRender: newParams.filmRender,
            printProfile: newParams.print,
            printRender: newParams.printRender,
            blackCorrection: newParams.scanner.blackCorrection,
            whiteCorrection: newParams.scanner.whiteCorrection,
            blackLevel: newParams.scanner.blackLevel,
            whiteLevel: newParams.scanner.whiteLevel,
            ioParams: newParams.io
        )
        self.filmingStage = FilmingStage(
            film: newParams.film,
            filmRender: newParams.filmRender,
            camera: newParams.camera,
            io: newParams.io,
            settings: newParams.settings,
            lutService: cachedLUTService,
            resizeService: self.resizeService,
            enlargerService: self.enlargerService,
            colorReferenceService: self.colorReferenceService
        )
        self.printingStage = PrintingStage(
            film: newParams.film,
            filmRender: newParams.filmRender,
            printProfile: newParams.print,
            printRender: newParams.printRender,
            enlarger: newParams.enlarger,
            settings: newParams.settings,
            lutService: cachedLUTService,
            enlargerService: self.enlargerService,
            resizeService: self.resizeService,
            colorReferenceService: self.colorReferenceService
        )
        self.scanningStage = ScanningStage(
            film: newParams.film,
            filmRender: newParams.filmRender,
            printProfile: newParams.print,
            printRender: newParams.printRender,
            scanner: newParams.scanner,
            camera: newParams.camera,
            io: newParams.io,
            settings: newParams.settings,
            lutService: cachedLUTService,
            enlargerService: self.enlargerService,
            resizeService: self.resizeService,
            colorReferenceService: self.colorReferenceService
        )
    }

    public func process(
        _ image: DoubleImage,
        inject: String? = nil,
        collect: String? = nil
    ) throws -> DoubleImage {
        lock.lock()
        defer { lock.unlock() }

        let injectTap = inject ?? params.taps.inject ?? PipelineTap.rgbIn
        let collectTap = collect ?? params.taps.collect ?? PipelineTap.rgbOut

        timings.removeAll(keepingCapacity: true)
        lutService.timings.removeAll(keepingCapacity: true)

        let totalStart = CFAbsoluteTimeGetCurrent()
        defer {
            lastElapsedTime = CFAbsoluteTimeGetCurrent() - totalStart
            for (k, v) in lutService.timings {
                timings[k] = v
            }
        }

        let topology = buildTopology()
        var state: [String: DoubleImage] = [injectTap: image]
        if let direct = state[collectTap] {
            return direct
        }
        for node in topology {
            if let input = state[node.reads] {
                let t0 = CFAbsoluteTimeGetCurrent()
                let output = try node.run(input)
                let elapsed = CFAbsoluteTimeGetCurrent() - t0
                timings[node.label, default: 0.0] += elapsed
                state[node.writes] = output
                if let result = state[collectTap] {
                    return result
                }
            }
        }
        throw SimulationPipelineError.unreachableTap(inject: injectTap, collect: collectTap)
    }

    // MARK: - SimulationBackend Conformance

    public func simulate(image: ImageBuffer, params: RuntimePhotoParams) async throws -> SimulationResult {
        try await simulate(image: image, params: params, inject: nil, collect: nil)
    }

    public func simulate(
        image: ImageBuffer,
        params: RuntimePhotoParams,
        inject: String?,
        collect: String?
    ) async throws -> SimulationResult {
        update(params: params)
        let doubleIn = DoubleImage(imageBuffer: image)
        filmingStage.autoExposureEV = nil
        let doubleOut = try process(doubleIn, inject: inject, collect: collect)
        return SimulationResult(
            image: doubleOut.toImageBuffer(),
            timings: timings,
            totalElapsedTime: lastElapsedTime,
            backendName: name,
            metadata: [
                "film": params.film.info.stock,
                "print": params.print.info.stock,
                "scan_film": params.io.scanFilm ? "true" : "false",
            ],
            autoExposureEV: filmingStage.autoExposureEV
        )
    }

    // MARK: - Topology

    private func buildTopology() -> [Node] {
        var nodes: [Node] = [
            Node(reads: PipelineTap.rgbIn, writes: PipelineTap.rgbPre, label: "preprocess") { [self] img in
                let exposed = filmingStage.autoExposure(img)
                return resizeService.cropAndRescale(exposed)
            },
            Node(reads: PipelineTap.rgbPre, writes: PipelineTap.logEFilm, label: "filming.expose") { [self] img in
                try filmingStage.expose(img)
            },
            Node(reads: PipelineTap.logEFilm, writes: PipelineTap.cmyFilm, label: "filming.develop") { [self] img in
                filmingStage.develop(img)
            },
        ]
        if params.io.scanFilm {
            nodes.append(
                Node(reads: PipelineTap.cmyFilm, writes: PipelineTap.rgbOut, label: "scanning.scan_film") { [self] img in
                    scanningStage.scan(img)
                }
            )
        } else {
            nodes.append(contentsOf: [
                Node(reads: PipelineTap.cmyFilm, writes: PipelineTap.logEPrint, label: "printing.expose") { [self] img in
                    printingStage.expose(img)
                },
                Node(reads: PipelineTap.logEPrint, writes: PipelineTap.cmyPrint, label: "printing.develop") { [self] img in
                    printingStage.develop(img)
                },
                Node(reads: PipelineTap.cmyPrint, writes: PipelineTap.rgbOut, label: "scanning.scan_print") { [self] img in
                    scanningStage.scan(img)
                },
            ])
        }
        return nodes
    }
}
