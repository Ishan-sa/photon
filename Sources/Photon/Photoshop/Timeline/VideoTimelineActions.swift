import AppKit
import PhotonCore
import SwiftUI
import UniformTypeIdentifiers

extension DocumentModel {
    /// One step of the video timeline: it stops playing, and what can't be done is said.
    func videoStep(_ label: String, _ body: (inout PhotonDocument) throws -> Void) {
        TimelinePlayer.shared.stop()
        frameStep(label, body)
    }

    func createVideoTimeline() { videoStep("Create Video Timeline") { try $0.createVideoTimeline() } }
    func deleteVideoTimeline() { videoStep("Delete Timeline") { $0.deleteVideoTimeline() } }
    func convertToFrameAnimation() { videoStep("Convert to Frame Animation") { try $0.convertToFrameAnimation() } }
    func convertToVideoTimeline() {
        var lost: [String] = []
        videoStep("Convert to Video Timeline") { lost = try $0.convertToVideoTimeline() }
        if !lost.isEmpty { DocumentSession.shared.alert = lost.joined(separator: "\n") }
    }

    /// Where the playhead is: while it plays, where it has got to.
    var playhead: Double { TimelinePlayer.shared.shown(self) ?? document.video?.time ?? 0 }

    /// Moves the playhead. As in Photoshop that isn't a History step.
    func movePlayhead(_ t: Double) {
        TimelinePlayer.shared.stop()
        guard !isInGesture, let v = document.video else { return }
        NudgeBurst.finish(self); CoalescedEdits.finish(self)
        if transformState.isActive { commitTransform() }
        if v.snap(t) != v.time { refresh { $0.setTime(t) } }
    }
    func stepPlayhead(_ frames: Int) { if let v = document.video { movePlayhead(v.time + Double(frames) / v.frameRate) } }
    func playheadToEnd() { if let v = document.video { movePlayhead(v.lastFrame) } }

    /// The keyframe of the property before or after the playhead.
    func goToKeyframe(_ id: UUID, _ p: VideoTimeline.Property, next: Bool) {
        guard let v = document.video, let times = v[id]?.times(p) else { return }
        let half = v.frame / 2
        if let t = next ? times.first(where: { $0 > v.time + half }) : times.last(where: { $0 < v.time - half }) { movePlayhead(t) }
    }
    func toggleStopwatch(_ id: UUID, _ p: VideoTimeline.Property) {
        let on = document.video?[id]?.animates(p) != true
        videoStep(on ? "Enable Keyframe Animation" : "Disable Keyframe Animation") { try $0.setStopwatch(id, p, on) }
    }
    /// The diamond between the arrows: a keyframe at the playhead, or that one gone.
    func toggleKeyframe(_ id: UUID, _ p: VideoTimeline.Property) {
        guard let v = document.video, let k = v[id] else { return }
        if k.times(p).contains(where: { abs($0 - v.time) < v.frame / 2 }) { videoStep("Delete Keyframe") { try $0.editKeyframe(id, p, at: v.time) } }
        else { videoStep("Add Keyframe") { try $0.addKeyframe(id, p) } }
    }

    func splitAtPlayhead() {
        guard let id = activeLayerID else { NSSound.beep(); return }
        var made: UUID?
        videoStep("Split at Playhead") { made = try $0.splitAtPlayhead(id) }
        if let made { selectedLayerIDs = [made] }
    }
    /// Move & Trim ▸ Trim Start at Playhead, Trim End at Playhead.
    func trimAtPlayhead(start: Bool) {
        guard let id = activeLayerID, let v = document.video else { NSSound.beep(); return }
        videoStep(start ? "Trim Start at Playhead" : "Trim End at Playhead") { d in
            guard v[id]?.covers(v.time) == true else { throw VideoTimelineError.playheadOutside(d.layer(id)?.name ?? "") }
            if start { try d.trimBar(id, start: v.time) } else { try d.trimBar(id, end: v.time + v.frame) }
        }
    }
    /// Move & Trim ▸ Move Layer In Point to Playhead, Move Layer End Point to Playhead.
    func moveBarToPlayhead(end: Bool) {
        guard let id = activeLayerID, let v = document.video, let k = v[id] else { NSSound.beep(); return }
        videoStep(end ? "Move Layer End Point to Playhead" : "Move Layer In Point to Playhead") { try $0.moveBar(id, to: end ? max(0, v.time - (k.end - k.start)) : v.time) }
    }

    /// The work area's beginning or end at the playhead; nil: back to the whole timeline.
    func setWorkArea(start: Bool?) {
        videoStep(start == nil ? "Clear Work Area" : start! ? "Set Start of Work Area" : "Set End of Work Area") { d in
            guard let v = d.video else { return }
            switch start {
            case nil: d.video!.workStart = nil; d.video!.workEnd = nil
            case true?: d.video!.workStart = v.time; if let e = v.workEnd, e <= v.time { d.video!.workEnd = nil }
            case false?: d.video!.workEnd = v.time + v.frame; if let s = v.workStart, s > v.time { d.video!.workStart = nil }
            }
        }
    }

    // MARK: Clips and sound

    /// Layer ▸ Video Layers ▸ New Video Layer from File…, and the panel's Add Media….
    func chooseVideoLayer() {
        guard let u = Self.choose([.movie], "Choose clips to add as video layers") else { return }
        Task { for f in u { await addVideoLayer(f) } }
    }
    func chooseAudio() {
        guard let u = Self.choose([.audio, .movie], "Choose sounds to add to the timeline") else { return }
        Task { for f in u { await addAudio(f) } }
    }
    private static func choose(_ types: [UTType], _ message: String) -> [URL]? {
        guard !QuietRun.on else { return nil }
        let p = NSOpenPanel()
        p.allowedContentTypes = types; p.allowsMultipleSelection = true; p.canChooseDirectories = false
        p.prompt = "Add"; p.message = message
        return p.runModal() == .OK ? p.urls : nil
    }

    /// The clip is copied into the document away from the main thread, then its layer goes above the active one.
    func addVideoLayer(_ file: URL) async {
        let canvas = document.canvas, pkg = package
        switch await Task.detached(priority: .userInitiated, operation: { Result { try BroughtClip(file, canvas: canvas, into: pkg) } }).value {
        case .failure(let e): DocumentSession.shared.alert = e.localizedDescription
        case .success(let c):
            var made: UUID?
            let above = activeLayerID
            videoStep("New Video Layer") { made = try $0.place(c, above: above) }
            if let made { selectedLayerIDs = [made] }
            if !TimelineUI.isShowing { TimelineUI.toggle() }
        }
    }
    func addAudio(_ file: URL) async {
        let pkg = package
        switch await Task.detached(priority: .userInitiated, operation: { Result { try VideoTimeline.Audio(file, into: pkg) } }).value {
        case .failure(let e): DocumentSession.shared.alert = e.localizedDescription
        case .success(let a): videoStep("Add Audio") { try $0.place(a) }
        }
    }
    func deleteAudio(_ id: UUID) { videoStep("Delete Audio Clip") { $0.video?.audio.removeAll { $0.id == id }; if let t = $0.video?.time { $0.setTime(t) } } }
}
