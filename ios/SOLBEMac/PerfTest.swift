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
        workspace.showsPalette = true
        workspace.open(.print)
        editor.showHistogram = true
        try? await Task.sleep(for: .seconds(1))
        workspace.window?.setContentSize(NSSize(width: 1440, height: 860))
        try? await Task.sleep(for: .seconds(1))
        await library.add([SmokeTest.folder!.appending(path: "Input", directoryHint: .isDirectory)])
        let ids = library.index.photos.map(\.id)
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
