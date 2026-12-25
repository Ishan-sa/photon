import AppKit
import AVFoundation
import PhotonCore
import SwiftUI

/// Plays a document's video timeline on the canvas, with its sound. The document isn't touched while it
/// runs: the canvas is given the moment to draw (`DocumentModel.shownDocument`), frames it has no time
/// for are left out, and the playhead goes where it stops. An edit to the document stops it.
/// An automated run (`QuietRun.on`) never makes a player, so it can't make a sound.
@MainActor @Observable final class TimelinePlayer {
    static let shared = TimelinePlayer()

    /// The moment on screen while it plays, seconds.
    private(set) var time = 0.0
    private(set) var playing = false
    /// The panel's Mute Audio Playback and Loop Playback.
    var muted = false { didSet { sound?.isMuted = muted } }
    var loops = false
    /// Whether there's a player for the sound (the harness checks that there isn't).
    var hasSound: Bool { sound != nil }
    @ObservationIgnored private weak var doc: DocumentModel?
    @ObservationIgnored private var expected = -1
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var sound: AVPlayer?

    /// The moment the canvas shows of `doc` while it plays, or nil for the document itself.
    func shown(_ d: DocumentModel) -> Double? { playing && doc === d && d.revision == expected ? time : nil }
    func isPlaying(_ d: DocumentModel) -> Bool { playing && doc === d }

    func toggle(_ d: DocumentModel) { if isPlaying(d) { stop() } else { play(d) } }

    /// Plays from the playhead, or from the beginning when that's at the end. `timed`: false in checks,
    /// which call `show(at:)` themselves.
    func play(_ d: DocumentModel, timed: Bool = true) {
        stop()
        FramePlayer.shared.stop()
        guard let v = d.document.video, v.frameCount > 1 else { return }
        if d.transformState.isActive { d.commitTransform() }
        doc = d
        playing = true
        let from = v.time >= v.lastFrame - v.frame / 2 ? 0 : v.time
        put(from)
        guard timed else { return }
        start(d, at: from)
        task = Task { [weak self] in
            var base = ContinuousClock.now - .seconds(from)
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(v.frame / 2))
                guard !Task.isCancelled, let self, self.playing else { return }
                // the sound leads while there is some; past its end, the clock
                if let s = self.sound, s.timeControlStatus == .playing { base = ContinuousClock.now - .seconds(s.currentTime().seconds) }
                else if self.sound?.timeControlStatus == .waitingToPlayAtSpecifiedRate { base = ContinuousClock.now - .seconds(self.time); continue }
                let gone = ContinuousClock.now - base
                if !self.show(at: Double(gone.components.seconds) + Double(gone.components.attoseconds) / 1e18) { return }
                if self.time == 0, self.loops { base = ContinuousClock.now; self.sound?.pause(); if let d = self.doc { self.start(d, at: 0) } }
            }
        }
    }

    private func start(_ d: DocumentModel, at t: Double) {
        sound = nil
        guard !QuietRun.on, let s = try? TimelineSound(d.document, package: d.package), s.composition.duration.seconds > t else { return }
        let item = AVPlayerItem(asset: s.composition)
        item.audioMix = s.mix
        let p = AVPlayer(playerItem: item)
        p.isMuted = muted
        p.seek(to: CMTime(seconds: t, preferredTimescale: 48_000), toleranceBefore: .zero, toleranceAfter: .zero)
        p.play()
        sound = p
    }

    /// The frame at `t`; false when it's over, or the document changed.
    @discardableResult func show(at t: Double) -> Bool {
        guard playing, let d = doc, let v = d.document.video, d.revision == expected else { stop(); return false }
        if t >= v.duration - 0.0005 {
            guard loops else { put(v.lastFrame); stop(); return false }
            put(0)
            return true
        }
        let f = (max(0, t) * v.frameRate + 0.001).rounded(.down) / v.frameRate
        if f != time { put(f) }
        return true
    }

    func stop() {
        task?.cancel(); task = nil
        sound?.pause(); sound = nil
        guard playing else { return }
        let d = doc, t = time, same = d?.revision == expected
        playing = false; doc = nil
        guard let d else { return }
        if same, d.document.video?.time != t { d.refresh { $0.setTime(t) } } else { d.redraw() }
    }

    private func put(_ t: Double) {
        guard let d = doc else { return }
        time = t
        expected = d.revision + 1
        d.redraw()
    }
}
