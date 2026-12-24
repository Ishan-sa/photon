import AVFoundation
import AppKit
import PhotonCore
import SwiftUI

/// The clip open in the Loupe: playing, scrubbing, stepping, its trim, poster frame and captures.
/// Nothing in here changes the clip's file. In a harness run there is never any sound.
@MainActor @Observable final class VideoSession {
    static let shared = VideoSession()

    /// The clip's id (a virtual copy's own); nil when none is open.
    private(set) var id: URL?
    private(set) var info = VideoInfo()
    private(set) var isLoading = false
    private(set) var isPlaying = false
    /// The time of the frame on show, in seconds from the clip's beginning.
    private(set) var time = 0.0
    /// The gear: the frames to trim along, shown over the bar.
    var showsFrames = UserDefaults.standard.bool(forKey: "video.showsFrames") {
        didSet { UserDefaults.standard.set(showsFrames, forKey: "video.showsFrames"); if showsFrames { makeStrip() } }
    }
    private(set) var strip: [Int: CGImage] = [:]
    static let stripCount = 14
    private(set) var isCapturing = false
    var volume: Double = UserDefaults.standard.object(forKey: "video.volume") as? Double ?? 1 {
        didSet { UserDefaults.standard.set(volume, forKey: "video.volume"); if volume > 0 { muted = false }; sound() }
    }
    var muted = UserDefaults.standard.bool(forKey: "video.muted") { didSet { UserDefaults.standard.set(muted, forKey: "video.muted"); sound() } }

    @ObservationIgnored let screen = VideoScreen()
    @ObservationIgnored private(set) var player: AVPlayer?
    @ObservationIgnored private weak var model: LibraryModel?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var ended: NSObjectProtocol?
    @ObservationIgnored private var seekTo: Double?
    @ObservationIgnored private(set) var isSeeking = false
    /// Play begins at the beginning until the clip has been scrubbed or played.
    @ObservationIgnored private var isAtPoster = true
    @ObservationIgnored private var stripFor: URL?

    private init() { screen.onFrame = { [weak self] t in self?.showed(t) } }

    /// The seconds of the clip that are kept.
    var range: ClosedRange<Double> { (id.flatMap { model?.settings(for: $0) } ?? EditSettings()).clip.range(duration: info.duration) }
    var posterTime: Double { (id.flatMap { model?.settings(for: $0) } ?? EditSettings()).clip.posterTime(duration: info.duration) }

    // MARK: Opening

    /// Opens a clip on its poster frame; the file is looked at off the main thread.
    func open(_ item: PhotoItem, _ m: LibraryModel) {
        guard id != item.id else { return }
        close()
        model = m; id = item.id; isLoading = true
        generation += 1
        let token = generation, url = item.master
        Task.detached(priority: .userInitiated) {
            let p = VideoPlayback(url)
            await MainActor.run { if self.generation == token { self.opened(p) } }
        }
    }

    private func opened(_ p: VideoPlayback) {
        isLoading = false
        info = p.info
        guard p.info.isPlayable, let id, let model else { return }
        let item = AVPlayerItem(url: p.url)
        let out = AVPlayerItemVideoOutput(outputSettings: p.output)
        out.suppressesPlayerRendering = true
        item.add(out)
        item.audioTimePitchAlgorithm = .timeDomain
        let pl = AVPlayer(playerItem: item)
        pl.actionAtItemEnd = .pause
        pl.automaticallyWaitsToMinimizeStalling = false
        pl.preventsDisplaySleepDuringVideoPlayback = !LRSystem.harness
        player = pl
        sound()
        let e = model.settings(for: id)
        screen.open(p, out, settings: e)
        time = posterTime
        isAtPoster = true
        seek(to: time)
        ended = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reachedEnd() }
        }
        if showsFrames { makeStrip() }
    }

    func close() {
        generation += 1
        if let e = ended { NotificationCenter.default.removeObserver(e); ended = nil }
        player?.pause(); player?.replaceCurrentItem(with: nil); player = nil
        screen.close()
        id = nil; info = VideoInfo(); isPlaying = false; isLoading = false; time = 0; strip = [:]; stripFor = nil; seekTo = nil; isSeeking = false; isAtPoster = true
    }

    /// Automated runs are always silent, whatever the volume says.
    private func sound() {
        guard let p = player else { return }
        p.isMuted = LRSystem.harness || muted || volume <= 0
        p.volume = LRSystem.harness ? 0 : Float(volume)
        if LRSystem.harness { for t in p.currentItem?.tracks ?? [] where t.assetTrack?.mediaType == .audio { t.isEnabled = false } }
    }
    /// Whether anything could be heard (the harness checks it can't).
    var isSilent: Bool { player.map { $0.isMuted && $0.volume == 0 } ?? true }

    // MARK: Playing

    func toggle() { isPlaying ? pause() : play() }

    func play() {
        guard let p = player, info.isPlayable, !isPlaying else { return }
        sound()
        let r = range, frame = 1 / max(1, info.frameRate)
        p.currentItem?.forwardPlaybackEndTime = r.upperBound < info.duration - 0.0005 ? CMTime(seconds: r.upperBound, preferredTimescale: 90_000) : .invalid
        let start = isAtPoster || time >= r.upperBound - frame * 1.5 || time < r.lowerBound - frame ? r.lowerBound : nil
        isAtPoster = false
        isPlaying = true
        screen.set(playing: true)
        if let start {
            time = start
            seekTo = nil
            let token = generation
            p.seek(to: CMTime(seconds: start, preferredTimescale: 90_000), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
                DispatchQueue.main.async { MainActor.assumeIsolated { if let self, self.generation == token, self.isPlaying { self.player?.play() } } }
            }
        } else { p.play() }
    }

    func pause() {
        guard isPlaying else { return }
        player?.pause()
        isPlaying = false
        screen.set(playing: false)
    }

    private func reachedEnd() {
        guard isPlaying else { return }
        isPlaying = false
        screen.set(playing: false)
        time = range.upperBound
    }

    private func showed(_ t: Double) {
        guard id != nil, isPlaying || !isSeeking else { return }
        // (a scrub's readout is already where the pointer is)
        if isPlaying || abs(t - time) > 0.5 / max(1, info.frameRate) { time = isPlaying ? min(max(t, range.lowerBound), range.upperBound) : t }
    }

    /// The bar was dragged or clicked: the frame there, exactly. Only the latest place asked for is
    /// decoded, however fast the pointer goes.
    func scrub(to t: Double) {
        pause()
        isAtPoster = false
        let r = range
        time = min(max(t, r.lowerBound), max(r.lowerBound, r.upperBound - 0.5 / max(1, info.frameRate)))
        seek(to: time)
    }

    /// Any frame, also one that's trimmed away (the trim's ends while they're dragged).
    private func seek(to t: Double) {
        seekTo = min(max(0, t), max(0, info.duration - 0.5 / max(1, info.frameRate)))
        if !isSeeking { chase() }
    }

    private func chase() {
        guard let t = seekTo, let p = player else { return }
        seekTo = nil
        isSeeking = true
        let token = generation
        p.seek(to: CMTime(seconds: t, preferredTimescale: 90_000), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.generation == token else { return }
                    self.isSeeking = false
                    self.chase()
                }
            }
        }
    }

    /// One frame back or on.
    func step(_ n: Int) {
        guard info.isPlayable, info.frameRate > 0 else { return }
        pause()
        // from the middle of the frame on show to the middle of the next
        let f = info.frameRate, now = (time * f + 0.02).rounded(.down)
        scrub(to: (now + Double(n) + 0.5) / f)
        time = (time * f + 0.02).rounded(.down) / f
    }

    // MARK: Trim, poster, capture

    /// Drags of the trim's ends: between `beginTrim` and `endTrim`, one step in History.
    func beginTrim() { pause(); model?.beginChange() }
    func trim(start: Double? = nil, end: Double? = nil) {
        guard let model, id == model.currentID, info.isPlayable else { return }
        let d = info.duration, r = range, least = min(VideoEdits.shortest, d)
        var e = model.edit
        let a = start.map { min(max(0, $0), r.upperBound - least) } ?? r.lowerBound
        let b = end.map { max(min(d, $0), r.lowerBound + least) } ?? r.upperBound
        e.setTrim(start: a, end: b, duration: d)
        model.edit = e
        isAtPoster = false
        time = start != nil ? a : max(a, b - 1 / max(1, info.frameRate))
        seek(to: time)
    }
    func endTrim() { model?.endChange() }

    /// Set Poster Frame: the frame on show stands for the clip in the Grid and filmstrip.
    func setPoster() {
        guard let model, id == model.currentID, info.isPlayable else { return }
        let t = time
        model.change(label: "Set Poster Frame") { $0.clip.poster = t }
        model.catalog.showToast("Poster frame set at \(VideoInfo.clock(t, frameRate: info.frameRate))")
    }

    /// Capture Frame: the frame on show as a JPEG beside the clip, stacked with it.
    func capture() {
        guard let model, let id, let item = model.items.first(where: { $0.id == id }), info.isPlayable, !isCapturing else { return }
        pause()
        model.flushSaves()
        isCapturing = true
        let t = time, e = model.settings(for: id)
        Task {
            let r = await Task.detached(priority: .userInitiated) { Result { try VideoCapture.capture(id, at: t, settings: e) } }.value
            isCapturing = false
            switch r {
            case .success(let made):
                if let marks = made.clip, let f = model.catalog.set([(item, marks)]) { model.alert = f }
                model.join([(PhotoItem(master: made.photo), item.master)], select: false)
                model.catalog.showToast("Captured “\(made.photo.lastPathComponent)”")
            case .failure(let e): model.alert = e.localizedDescription
            }
        }
    }

    // MARK: The frames to trim along

    private func makeStrip() {
        guard let id, info.isPlayable, stripFor != id else { return }
        stripFor = id
        strip = [:]
        let url = VirtualCopy.master(of: id), token = generation
        Task.detached(priority: .userInitiated) {
            let s = VideoScrubber(url, maxPixel: 160)
            let stop = StripStop()
            s.strip(Self.stripCount, cancelled: { stop.isSet }) { i, cg in
                DispatchQueue.main.async { MainActor.assumeIsolated { if self.generation == token { self.strip[i] = cg } else { stop.set() } } }
            }
        }
    }
    private final class StripStop: @unchecked Sendable {
        private let lock = NSLock(); private var on = false
        var isSet: Bool { lock.withLock { on } }
        func set() { lock.withLock { on = true } }
    }
}
