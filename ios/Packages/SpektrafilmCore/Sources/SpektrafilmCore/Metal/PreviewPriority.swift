import Foundation

/// Lets previews go first while a photo is exported in the background.
internal final class PreviewPriority: @unchecked Sendable {
    /// Previews follow each other this closely while a setting moves.
    private static let calmSeconds = 0.025
    /// Longest wait before each GPU pass, so an export gets on even while a setting keeps moving.
    private static let longestWait = 0.08

    private let lock = NSLock()
    private var active = 0
    private var lastEnd = 0.0

    func begin() { lock.withLock { active += 1 } }

    func end() {
        lock.withLock {
            active -= 1
            lastEnd = ProcessInfo.processInfo.systemUptime
        }
    }

    private var isCalm: Bool {
        lock.withLock { active == 0 && ProcessInfo.processInfo.systemUptime - lastEnd > Self.calmSeconds }
    }

    /// Blocks the exporting thread, like waiting for its GPU work does, until no preview is being made.
    func giveWay() {
        let end = ProcessInfo.processInfo.systemUptime + Self.longestWait
        while !isCalm, ProcessInfo.processInfo.systemUptime < end { usleep(2_000) }
    }
}
