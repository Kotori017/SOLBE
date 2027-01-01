import CoreGraphics
import Observation
import SpektrafilmCore
import SwiftUI

/// The lens controls of the open photo. Changes go straight to the main canvas; there is no Apply step.
@MainActor
@Observable
final class LensSession {
    private(set) var studio: LensStudioViewModel?
    var isPickingFocus = false

    @ObservationIgnored private var commitTask: Task<Void, Never>?
    /// The controls hold a change the editor does not have yet.
    @ObservationIgnored private var hasPendingCommit = false

    /// Creates the controls for the current photo, or keeps them when they already belong to it.
    func open(for editor: EditorViewModel) {
        guard editor.isLensEmulationAvailable else { close(); return }
        if let studio, studio.snapshot.sourceRevision == editor.sourceRevision { return }
        close()
        guard let snapshot = editor.makeLensStudioSnapshot() else { return }
        let studio = LensStudioViewModel(snapshot: snapshot, autoSelectsLens: false, rendersPreview: false)
        self.studio = studio
        studio.start()
    }

    /// Another photo was opened while the lens controls were not on screen.
    func closeIfOutdated(for editor: EditorViewModel) {
        if let studio, studio.snapshot.sourceRevision != editor.sourceRevision { close() }
    }

    func close() {
        hasPendingCommit = false
        commitTask?.cancel()
        commitTask = nil
        studio?.cancelTasks()
        studio = nil
        isPickingFocus = false
    }

    func commitPending(to editor: EditorViewModel) {
        if hasPendingCommit { commit(to: editor) }
    }

    func draftChanged(in editor: EditorViewModel) {
        guard let studio, studio.draft != editor.lensSettings else { return }
        hasPendingCommit = true
        guard commitTask == nil else { return }
        // Collects the changes of one screen update; the editor renders one picture at a time.
        commitTask = Task { [weak self, weak editor] in
            try? await Task.sleep(for: .milliseconds(12))
            guard !Task.isCancelled, let self, let editor else { return }
            self.commitTask = nil
            // One depth estimate is already running; its result triggers the commit.
            if let studio = self.studio, studio.draft.isActive, studio.isPreparingDepth { return }
            self.commit(to: editor)
        }
    }

    func depthChanged(in editor: EditorViewModel) {
        guard let studio, let texture = studio.currentDepthTexture, let key = studio.currentDepthKey else { return }
        editor.cacheDepthTexture(texture, for: key)
        commitPending(to: editor)
    }

    private func commit(to editor: EditorViewModel) {
        hasPendingCommit = false
        commitTask?.cancel()
        commitTask = nil
        guard let studio, studio.snapshot.sourceRevision == editor.sourceRevision else { return }
        if let texture = studio.currentDepthTexture, let key = studio.currentDepthKey {
            editor.cacheDepthTexture(texture, for: key)
        }
        guard studio.draft != editor.lensSettings else { return }
        if !studio.draft.isActive { isPickingFocus = false }
        editor.commitLensSettings(studio.draft, depthTexture: studio.currentDepthTexture,
                                  depthKey: studio.currentDepthKey, resolvedFocusMeters: nil)
    }

    /// Follows undo, paste and reset.
    func settingsChanged(in editor: EditorViewModel) {
        guard let studio, studio.snapshot.sourceRevision == editor.sourceRevision,
              studio.draft != editor.lensSettings else { return }
        hasPendingCommit = false
        commitTask?.cancel()
        commitTask = nil
        studio.syncDraft(editor.lensSettings)
        if !studio.draft.isActive { isPickingFocus = false }
    }

    // MARK: - Focus point

    /// The focus point is stored relative to the whole photo; the canvas shows the film crop of it.
    func setFocus(atCropPoint point: CGPoint, editor: EditorViewModel) {
        let crop = Self.cropRect(editor)
        studio?.setFocusPoint(CGPoint(x: crop.minX + point.x * crop.width, y: crop.minY + point.y * crop.height))
    }

    /// nil when the crop cuts the focus point off.
    func focusInCrop(editor: EditorViewModel) -> CGPoint? {
        guard let studio, studio.draft.isActive else { return nil }
        let crop = Self.cropRect(editor)
        let point = CGPoint(x: (studio.draft.focusPoint.x - crop.minX) / crop.width,
                            y: (studio.draft.focusPoint.y - crop.minY) / crop.height)
        return (0...1).contains(point.x) && (0...1).contains(point.y) ? point : nil
    }

    private static func cropRect(_ editor: EditorViewModel) -> CGRect {
        let width = editor.nativeWidth, height = editor.nativeHeight
        guard let ratio = editor.params.io.filmAspectRatio, width > 0, height > 0 else {
            return CGRect(x: 0, y: 0, width: 1, height: 1)
        }
        let crop = ratio.cropRect(width: width, height: height)
        return CGRect(x: Double(crop.x) / Double(width), y: Double(crop.y) / Double(height),
                      width: Double(crop.width) / Double(width), height: Double(crop.height) / Double(height))
    }
}
