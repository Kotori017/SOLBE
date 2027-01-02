#if DEBUG
import AppKit
import SpektrafilmCore

/// `SOLBE --smoke-test <folder> --perf`: measures how quickly the window follows the hand, with the photos in
/// `<folder>/Input`, and prints the numbers. Build with optimisation on; a debug build says little about speed.
@MainActor
enum PerfTest {
    nonisolated static let isEnabled = CommandLine.arguments.contains("--perf")

    private struct Usage {
        var cpu: Double, wall: Double
        static func now() -> Usage {
            var usage = rusage()
            getrusage(RUSAGE_SELF, &usage)
            func seconds(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1e6 }
            return Usage(cpu: seconds(usage.ru_utime) + seconds(usage.ru_stime), wall: ProcessInfo.processInfo.systemUptime)
        }
    }

    static func run(library: LibraryController, workspace: Workspace) {
        Task {
            await steps(library: library, workspace: workspace)
            exit(0)
        }
    }

    private static func steps(library: LibraryController, workspace: Workspace) async {
        let editor = library.editor
        if CommandLine.arguments.contains("--perf-background") { return await background(library, workspace) }
        workspace.showsPalette = true
        workspace.open(.print)
        editor.showHistogram = true
        try? await Task.sleep(for: .seconds(1))
        workspace.window?.setContentSize(NSSize(width: 1440, height: 860))
        try? await Task.sleep(for: .seconds(1))
        await library.add([SmokeTest.folder!.appending(path: "Input", directoryHint: .isDirectory)])
        let ids = library.index.photos.map(\.id)
        for id in ids {
            await export(id, library)
        }
        decodes()
        if CommandLine.arguments.contains("--perf-export") { return }
        for id in ids {
            library.select(id)
            await settled(library)
            let name = library.selected?.name ?? "?"
            print("[perf] \(name) native \(editor.nativeWidth)x\(editor.nativeHeight) preview \(editor.decodedPreviewLongEdge)")
            editor.params.enlarger.printExposure *= 1.001
            await settled(library)
            print("[perf] \(name) one full render: \(editor.renderTimingLabel ?? "?")")
            for (title, change) in changes(editor) { await drag("\(name) \(title)", library, change) }
            // What a large or Retina window asks for.
            for longEdge in [2560, 3840] {
                editor.previewLongEdge = longEdge
                editor.scheduleRAWDecodeAndSimulate(immediate: true)
                await settled(library)
                editor.params.enlarger.printExposure *= 1.001
                await settled(library)
                let stages = editor.live.stageTimings.sorted { $0.value > $1.value }.prefix(5)
                    .map { String(format: "%@ %.0f", $0.key, $0.value * 1000) }.joined(separator: ", ")
                print("[perf] \(name) at \(longEdge): \(editor.renderTimingLabel ?? "?") (\(stages))")
                for (title, change) in changes(editor) { await drag("\(name) at \(longEdge) \(title)", library, change) }
            }
            library.undo()
            await settled(library)
        }
        for round in 1...2 {
            for id in ids { await open(id, library, "round \(round)") }
        }
        fflush(stdout)
    }

    private static func changes(_ editor: EditorViewModel) -> [(String, (Double) -> Void)] {
        [
            ("print exposure", { editor.params.enlarger.printExposure = 1 + 0.4 * $0 }),
            ("camera exposure", { editor.params.camera.exposureCompensationEV = $0 }),
            ("halation", { editor.params.filmRender.halation.halationAmount = 1 + $0 }),
            ("Y/M wheel", { editor.params.enlarger.yFilterShift = 20 * $0 }),
            ("saturation", { editor.proRAWParams.saturation = 1 + 0.5 * $0 }),
            ("RAW exposure", { editor.setProRAWExposureEV(editor.initialFilmEV + $0) }),
        ]
    }

    /// Changes a setting every 8 ms for 1.5 s, like a hand on a slider.
    private static func drag(_ title: String, _ library: LibraryController, _ change: (Double) -> Void) async {
        let editor = library.editor
        let start = Usage.now()
        var image = editor.renderedUIImage, frames = 0, longestStall = 0.0, first: Double?, last = start.wall
        for step in 0..<Int.max {
            let now = ProcessInfo.processInfo.systemUptime
            longestStall = max(longestStall, now - last)
            last = now
            guard now - start.wall < 1.5 else { break }
            if editor.renderedUIImage !== image {
                image = editor.renderedUIImage
                frames += 1
                if first == nil { first = now - start.wall }
            }
            change(sin(Double(step) / 40))
            try? await Task.sleep(for: .milliseconds(8))
        }
        let end = Usage.now()
        await settled(library)
        let done = settledAt - end.wall
        print(String(format: "[perf] %@: %.1f pictures/s, first after %.0f ms, sharp %.0f ms after the hand stops, longest stall %.0f ms, CPU %.0f %%",
                     title, Double(frames) / 1.5, (first ?? .nan) * 1000, done * 1000, longestStall * 1000,
                     (end.cpu - start.cpu) / (end.wall - start.wall) * 100))
    }

    /// How well the window follows the hand while photos are exported, and what that costs the export.
    private static func background(_ library: LibraryController, _ workspace: Workspace) async {
        let editor = library.editor, exports = library.exports
        workspace.window?.setContentSize(NSSize(width: 1440, height: 860))
        for _ in 1...3 {
            await exports.capability.diagnose()
            print("[perf] diagnosis: \(exports.capability.diagnosis!)")
        }
        exports.capability.mode = .always
        try? await Task.sleep(for: .seconds(1))
        await library.add([SmokeTest.folder!.appending(path: "Input", directoryHint: .isDirectory)])
        let count = library.index.photos.count
        let request = ExportRequest(format: .jpeg, colorSpace: .displayP3, quality: 0.94, downscales: false, limitsMemory: true,
                                    includesDepthMap: false, destination: .folder(SmokeTest.folder!))
        await settled(library)
        func clock() -> Double { ProcessInfo.processInfo.systemUptime }
        var start = clock()
        library.export(.all, request)
        await exports.finished()
        print(String(format: "[perf] %d exports alone: %.1f s", count, clock() - start))
        for (title, change) in changes(editor) {
            await drag("\(title), no export", library, change)
            start = clock()
            library.export(.all, request)
            while exports.isActive { await drag("\(title), exporting", library, change) }
            print(String(format: "[perf] %d exports during that: %.1f s", count, clock() - start))
        }
        fflush(stdout)
    }

    /// Full-size exports in every format, with the time spent in each step.
    private static func export(_ id: UUID, _ library: LibraryController) async {
        library.select(id)
        await settled(library)
        let editor = library.editor
        for (format, round) in [(ExportFormat.jpeg, 1), (.jpeg, 2), (.heic, 1), (.tiff16, 1), (.png16, 1), (.jpeg, 3)] {
            try? await Task.sleep(for: .seconds(1))
            // The last one as from the export sheet, a few seconds after it opened.
            if round == 3 {
                editor.prepareExport(memorySafetyEnabled: true)
                try? await Task.sleep(for: .seconds(4))
            }
            defer { if round == 3 { editor.cancelPreparedExport() } }
            let start = ProcessInfo.processInfo.systemUptime
            var steps: [(String, Double)] = []
            let watcher = Task {
                while !Task.isCancelled {
                    let text = editor.exportStageText.components(separatedBy: " · ")[0]
                    if text != steps.last?.0, !text.isEmpty { steps.append((text, ProcessInfo.processInfo.systemUptime)) }
                    try? await Task.sleep(for: .milliseconds(2))
                }
            }
            do {
                let urls = try await editor.exportToTemporaryFile(format: format, colorSpace: .displayP3, quality: 0.94,
                                                                  memorySafetyEnabled: true)
                let end = ProcessInfo.processInfo.systemUptime
                watcher.cancel()
                let size = (try? urls.first?.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                print(String(format: "[perf] export %@ %@ #%d: %.0f ms, %.1f MB", library.selected?.name ?? "?",
                             format.rawValue, round, (end - start) * 1000, Double(size) / 1e6))
                for (i, step) in steps.enumerated() {
                    let next = i + 1 < steps.count ? steps[i + 1].1 : end
                    print(String(format: "[perf]     %5.0f ms %@", (next - step.1) * 1000, step.0))
                }
            } catch {
                watcher.cancel()
                print("[perf] export \(format) failed: \(error)")
            }
            await settled(library)
        }
    }

    /// How long a RAW decode takes by size, and how far scaling the light is from a real exposure change.
    private static func decodes() {
        let url = SmokeTest.folder!.appending(path: "Input/A.dng")
        func decode(_ ev: Double, _ edge: Int, _ edr: Double = 0) -> (ImageBuffer, Double)? {
            let start = ProcessInfo.processInfo.systemUptime
            guard let image = try? ProRAWDecoder.decode(url: url, params: ProRAWDecodeParams(exposureEV: ev, extendedDynamicRangeAmount: edr),
                                                        maxLongEdge: edge, preferLatestDecoder: false).buffer else { return nil }
            return (image, ProcessInfo.processInfo.systemUptime - start)
        }
        for edge in [640, 1280, 2560, 3840] {
            _ = decode(0, edge)
            let times = (1...4).compactMap { decode(0.1 * Double($0), edge)?.1 }
            print("[perf] decode \(edge): " + times.map { String(format: "%.0f", $0 * 1000) }.joined(separator: " ") + " ms")
        }
        for edr in [0.0, 2.0] {
            guard let base = decode(0, 1280, edr)?.0 else { continue }
            for ev in [-2.0, -1, -0.3, 0.3, 1, 2] {
                guard let real = decode(ev, 1280, edr)?.0 else { continue }
                let gain = Float(pow(2, ev))
                var errors: [Float] = []
                for i in stride(from: 0, to: real.data.count, by: 7) {
                    errors.append(abs(base.data[i] * gain - real.data[i]) / max(abs(real.data[i]), 0.01))
                }
                errors.sort()
                print(String(format: "[perf] EDR %.0f, %+.1f EV: error median %.4f, 90%% %.4f, 99%% %.4f, max value %.3f / %.3f", edr, ev,
                             errors[errors.count / 2], errors[errors.count * 9 / 10], errors[errors.count * 99 / 100],
                             base.data.max() ?? 0, real.data.max() ?? 0))
            }
        }
    }

    private static func open(_ id: UUID, _ library: LibraryController, _ title: String) async {
        try? await Task.sleep(for: .seconds(1.5))
        let start = ProcessInfo.processInfo.systemUptime
        library.select(id)
        while library.loadedID != id { try? await Task.sleep(for: .milliseconds(2)) }
        let shown = ProcessInfo.processInfo.systemUptime - start
        while library.editor.renderedUIImage == nil { try? await Task.sleep(for: .milliseconds(2)) }
        let ready = ProcessInfo.processInfo.systemUptime - start
        print(String(format: "[perf] open %@ %@: photo after %.0f ms, film look after %.0f ms",
                     library.selected?.name ?? "?", title, shown * 1000, ready * 1000))
    }

    /// Until nothing has been in progress for a tenth of a second; that time is not counted.
    private static var settledAt = 0.0

    private static func settled(_ library: LibraryController) async {
        var calm = 0
        let end = ProcessInfo.processInfo.systemUptime + 60
        while calm < 50, ProcessInfo.processInfo.systemUptime < end {
            let editor = library.editor
            let isBusy = editor.isRendering || editor.isDecodingRAW || !editor.renderState.hasRenderedImage
                || library.loadedID != library.index.selectedID
            calm = isBusy ? 0 : calm + 1
            if calm <= 1 { settledAt = ProcessInfo.processInfo.systemUptime }
            try? await Task.sleep(for: .milliseconds(2))
        }
    }
}
#endif
