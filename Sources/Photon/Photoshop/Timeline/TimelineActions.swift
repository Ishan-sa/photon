import AppKit
import PhotonCore
import SwiftUI

/// The Timeline panel's state that isn't in the document: which frames are picked, and Copy Frames.
@MainActor @Observable final class TimelineUI {
    static let shared = TimelineUI()
    private var picked: [UUID: Set<UUID>] = [:]
    var copied: [FrameAnimation.Frame] = []

    /// The selected frames: always with the current one.
    func selection(_ doc: DocumentModel) -> Set<UUID> {
        guard let a = doc.document.animation else { return [] }
        let s = (picked[doc.id] ?? []).intersection(a.frames.map(\.id))
        return s.contains(a.current) ? s : [a.current]
    }
    func select(_ ids: Set<UUID>, _ doc: DocumentModel) { picked[doc.id] = ids }

    static var isShowing: Bool { WorkspaceController.shared.layout.timelineVisible }
    static func toggle() { WorkspaceController.shared.update(animated: false) { $0.timelineVisible.toggle() } }
}

extension DocumentModel {
    var pickedFrames: Set<UUID> { TimelineUI.shared.selection(self) }

    /// One step of the panel: it stops playing, and what can't be done is said.
    func frameStep(_ label: String, select: ((PhotonDocument) -> Set<UUID>)? = nil, _ body: (inout PhotonDocument) throws -> Void) {
        FramePlayer.shared.stop()
        var failed: Error?
        change(label: label) { d in
            let was = d
            do { try body(&d) } catch { failed = error; d = was }
        }
        if let failed { DocumentSession.shared.alert = failed.localizedDescription; return }
        TimelineUI.shared.select(select?(document) ?? pickedFrames, self)
    }

    func createFrameAnimation() { frameStep("Create Frame Animation") { $0.createFrameAnimation() } }
    func deleteFrameAnimation() { frameStep("Delete Animation") { $0.deleteFrameAnimation() } }

    /// Shows a frame. As in Photoshop that isn't a History step.
    func selectFrame(_ id: UUID, adding: Bool = false, range: Bool = false) {
        FramePlayer.shared.stop()
        guard !isInGesture, let a = document.animation, let j = a.frames.firstIndex(where: { $0.id == id }) else { return }
        NudgeBurst.finish(self); CoalescedEdits.finish(self)
        if transformState.isActive { commitTransform() }
        var s = pickedFrames
        var show = id
        if range { let i = a.currentIndex; s = Set(a.frames[min(i, j)...max(i, j)].map(\.id)); show = a.current }
        else if adding { if s.contains(id), s.count > 1 { s.remove(id); show = a.frames.first { s.contains($0.id) }!.id } else { s.insert(id) } }
        else { s = [id] }
        if show != a.current { refresh { try? $0.selectFrame(show) } }
        TimelineUI.shared.select(s, self)
    }

    func stepFrame(_ by: Int) {
        guard let a = document.animation else { return }
        let n = a.frames.count
        selectFrame(a.frames[((a.currentIndex + by) % n + n) % n].id)
    }
    func goToFrame(first: Bool) { if let a = document.animation, let f = first ? a.frames.first : a.frames.last { selectFrame(f.id) } }
    func selectAllFrames() { if let a = document.animation { FramePlayer.shared.stop(); TimelineUI.shared.select(Set(a.frames.map(\.id)), self) } }

    func newFrame() {
        let from = pickedFrames
        var made: [UUID] = []
        frameStep("New Frame", select: { _ in Set(made) }) { made = try $0.newFrames(from: from) }
    }
    func deletePickedFrames() {
        let ids = pickedFrames
        frameStep("Delete Frame", select: { $0.animation.map { [$0.current] } ?? [] }) { try $0.deleteFrames(ids) }
    }
    func moveFrames(_ ids: Set<UUID>, to index: Int) { frameStep("Move Frame") { try $0.moveFrames(ids, to: index) } }
    func reversePickedFrames() {
        let ids = pickedFrames
        frameStep("Reverse Frames") { try $0.reverseFrames(ids.count > 1 ? ids : []) }
    }
    func copyFrames() { if let a = document.animation { let ids = pickedFrames; TimelineUI.shared.copied = a.frames.filter { ids.contains($0.id) } } }
    func pasteFrames(_ how: PhotonDocument.FramePaste) {
        let ids = pickedFrames, c = TimelineUI.shared.copied
        var made: [UUID] = []
        frameStep("Paste Frame", select: { _ in Set(made) }) { made = try $0.pasteFrames(c, how, at: ids) }
    }
    func setFrameDelay(_ s: Double) {
        let ids = pickedFrames
        frameStep("Set Frame Delay") { d in for i in d.animation?.frames.indices ?? 0..<0 where ids.contains(d.animation!.frames[i].id) { d.animation!.frames[i].delay = FrameAnimation.valid(delay: s) } }
    }
    func setFrameDisposal(_ v: FrameAnimation.Disposal) {
        let ids = pickedFrames
        frameStep("Set Frame Disposal") { d in for i in d.animation?.frames.indices ?? 0..<0 where ids.contains(d.animation!.frames[i].id) { d.animation!.frames[i].disposal = v } }
    }
    func setLooping(_ n: Int) { frameStep("Set Looping Options") { $0.animation?.loops = min(9999, max(0, n)) } }
    func tweenFrames(_ o: TweenOptions) {
        let ids = pickedFrames
        var made: [UUID] = []
        frameStep("Tween", select: { _ in ids.union(made) }) { made = try $0.tween(ids, o) }
    }
    func makeFramesFromLayers() { frameStep("Make Frames From Layers", select: { $0.animation.map { [$0.current] } ?? [] }) { try $0.makeFramesFromLayers() } }
    func flattenFramesIntoLayers() { let r = renderer; frameStep("Flatten Frames Into Layers") { try $0.flattenFramesIntoLayers(renderer: r) } }
    func matchLayers(_ parts: LayerComp.Parts) {
        let ids = Set(selectedLayerIDs)
        frameStep("Match Layer Across Frames") { try $0.matchLayers(ids, parts) }
    }
    func frameOption(_ label: String, _ path: WritableKeyPath<FrameAnimation, Bool>) { frameStep(label) { $0.animation?[keyPath: path].toggle() } }
}
