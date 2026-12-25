import AVFoundation
import CoreGraphics
import CoreImage
import Foundation

// Clips and sounds on a document's video timeline (VideoTimeline.swift): bringing them in, and their
// frames for the compositor.

/// Reads the frames of a document's clips. Playing and exporting ask for one after the other, so each
/// clip's reader stays open and goes on; a jump opens it anew.
final class VideoLayerReader: @unchecked Sendable {
    private final class Open {
        let clip: VideoAsset
        var reader: AVAssetReader?, output: AVAssetReaderTrackOutput?
        var now: (at: Double, pixels: CVPixelBuffer)?, next: (at: Double, pixels: CVPixelBuffer)?
        init(_ url: URL) { clip = VideoAsset(url) }
        func close() { reader?.cancelReading(); reader = nil; output = nil; now = nil; next = nil }
        deinit { reader?.cancelReading() }
    }
    private let lock = NSLock()
    private var open: [String: Open] = [:]
    /// How often a clip was opened at a place (for tests).
    private(set) var seeks = 0

    /// The frame on show `seconds` into the clip; its last one past the end.
    func frame(_ url: URL, at seconds: Double) -> CIImage? {
        lock.lock(); defer { lock.unlock() }
        return StackRoom.offWorkers { shown(url, at: seconds) }
    }

    private func shown(_ url: URL, at seconds: Double) -> CIImage? {
        let o = open[url.path] ?? Open(url)
        open[url.path] = o
        guard o.clip.info.isPlayable else { return nil }
        let t = min(max(0, seconds), max(0, o.clip.info.duration - 0.5 / max(1, o.clip.info.frameRate))) + 0.0005
        if o.reader == nil || o.now.map({ $0.at > t }) ?? true || t - (o.next?.at ?? o.now?.at ?? 0) > 1 { start(o, at: t) }
        while let n = o.next, n.at <= t { o.now = n; o.next = read(o) }
        if let n = o.now, n.at <= t { return VideoFrames.UprightFrame.picture(n.pixels, o.clip) }
        // (a clip with odd times: the slow way)
        o.close()
        return try? VideoFrames.frame(o.clip, at: seconds)
    }

    private func start(_ o: Open, at t: Double) {
        o.close()
        seeks += 1
        guard let track = o.clip.video, let r = try? AVAssetReader(asset: o.clip.asset) else { return }
        let out = AVAssetReaderTrackOutput(track: track, outputSettings: VideoFrames.output(o.clip.color, deep: o.clip.deep))
        out.alwaysCopiesSampleData = false
        guard r.canAdd(out) else { return }
        r.add(out)
        // from a little before: the frame on show at `t` began earlier
        r.timeRange = CMTimeRange(start: CMTime(seconds: max(0, t - 0.25), preferredTimescale: 90_000), duration: .positiveInfinity)
        guard r.startReading() else { return }
        o.reader = r; o.output = out
        o.next = read(o)
    }

    private func read(_ o: Open) -> (at: Double, pixels: CVPixelBuffer)? {
        while let s = o.output?.copyNextSampleBuffer() {
            if let pb = CMSampleBufferGetImageBuffer(s) { return (CMSampleBufferGetPresentationTimeStamp(s).seconds, pb) }
        }
        return nil
    }

    func closeAll() { lock.lock(); open = [:]; lock.unlock() }
}

/// A clip copied into a document's package, not on its timeline yet. (Copying a long one takes a while,
/// so it's done apart from `place`, away from the main thread.)
public struct BroughtClip: Sendable {
    public let layer: DocLayer
    let media: VideoTimeline.Media
    let seconds: Double

    public init(_ file: URL, canvas: DocCanvas, into package: DocumentPackage) throws {
        let clip = VideoAsset(file), info = clip.info
        if let p = info.problem { throw VideoError.problem(p) }
        let first = try VideoFrames.frame(clip, at: 0)
        guard let cg = VideoExporter.context.createCGImage(first, from: first.extent, format: .RGBA8, colorSpace: CGColorSpace(name: clip.color.isWide ? CGColorSpace.displayP3 : CGColorSpace.sRGB)!) else {
            throw VideoError.problem("macOS can't read the pictures in \(file.lastPathComponent).")
        }
        let poster = try package.addAsset(image: cg, format: .asGiven), asset = try package.addAsset(copying: file)
        var t = LayerTransform.centred(in: canvas)
        let k = min(1, Double(canvas.width) / Double(cg.width), Double(canvas.height) / Double(cg.height))
        t.scaleX = k; t.scaleY = k
        layer = DocLayer(.image(ImageContent(assetID: poster, originalName: file.lastPathComponent, pixelWidth: cg.width, pixelHeight: cg.height, transform: t)),
                         name: file.deletingPathExtension().lastPathComponent)
        seconds = VideoTimeline.valid(info.duration)
        media = .init(asset: asset, poster: poster, length: seconds, hasSound: clip.audio != nil)
    }
}

extension VideoTimeline.Audio {
    /// A sound file, or a clip's sound, copied into a document's package.
    public init(_ file: URL, into package: DocumentPackage) throws {
        guard FileManager.default.fileExists(atPath: file.path) else { throw VideoError.problem("\(file.lastPathComponent) isn't there any more.") }
        let a = VideoAsset(file)
        guard a.audio != nil, a.info.duration > 0 else { throw VideoError.problem("macOS finds no sound it can read in \(file.lastPathComponent).") }
        self.init(name: file.deletingPathExtension().lastPathComponent, asset: try package.addAsset(copying: file), start: 0, length: VideoTimeline.valid(a.info.duration))
    }
}

extension PhotonDocument {
    /// Add Media…, New Video Layer from File…: the clip as a layer above `above` (nil = on top), its bar
    /// beginning at `start` (nil = the playhead). It's copied into the document, fitted inside the canvas.
    /// Without a timeline the document gets one, as long as the clip.
    @discardableResult
    public mutating func addVideoLayer(_ file: URL, above: UUID? = nil, start: Double? = nil, into package: DocumentPackage) throws -> UUID {
        if canvas.isFlat { throw VideoTimelineError.mode(canvas.modeName) }
        guard animation == nil else { throw VideoTimelineError.exists }
        return try place(BroughtClip(file, canvas: canvas, into: package), above: above, start: start)
    }

    @discardableResult
    public mutating func place(_ c: BroughtClip, above: UUID? = nil, start: Double? = nil) throws -> UUID {
        if canvas.isFlat { throw VideoTimelineError.mode(canvas.modeName) }
        guard animation == nil else { throw VideoTimelineError.exists }
        let l = c.layer, fresh = video == nil
        if fresh { video = VideoTimeline(tracks: allLayers.map { .init(id: $0.id, start: 0, end: c.seconds) }) }
        if let above, let at = location(of: above) {
            var sibs = children(of: at.parent)
            sibs.insert(l, at: at.index + 1)
            setChildren(of: at.parent, sibs)
        } else { layers.append(l) }
        let from = video!.snap(start ?? video!.time)
        let frames = max(1, (c.seconds * video!.frameRate + 0.01).rounded(.down))
        var track = VideoTimeline.Track(id: l.id, start: from, end: from + frames / video!.frameRate)
        track.media = c.media
        video!.tracks.append(track)
        if fresh { for i in video!.tracks.indices { video!.tracks[i].end = track.end } }
        settleTime()
        return l.id
    }

    /// Add Audio…: a sound file, or a clip's sound, on a track of its own.
    @discardableResult
    public mutating func addAudio(_ file: URL, start: Double? = nil, into package: DocumentPackage) throws -> UUID {
        guard video != nil else { throw VideoTimelineError.none }
        return try place(VideoTimeline.Audio(file, into: package), start: start)
    }

    @discardableResult
    public mutating func place(_ sound: VideoTimeline.Audio, start: Double? = nil) throws -> UUID {
        guard let v = video else { throw VideoTimelineError.none }
        var s = sound
        let from = v.snap(start ?? v.time)
        s.end += from - s.start; s.start = from
        video!.audio.append(s)
        return s.id
    }
}

/// All the sound of a timeline as one thing to play or to read.
public struct TimelineSound: @unchecked Sendable {
    public let composition: AVMutableComposition
    public let mix: AVMutableAudioMix

    /// nil: the timeline is silent.
    public init?(_ doc: PhotonDocument, package: DocumentPackage) throws {
        guard let v = doc.video else { return nil }
        struct Piece { var asset: String, start: Double, end: Double, from: Double, volume: Double, fadeIn: Double, fadeOut: Double }
        var pieces: [Piece] = []
        // (a layer that's hidden, or in a hidden group, is silent too)
        func walk(_ ls: [DocLayer]) {
            for l in ls where l.visible {
                if let k = v[l.id], let m = doc.clip(of: k), m.hasSound, !m.mute, m.volume > 0 {
                    pieces.append(Piece(asset: m.asset, start: k.start, end: min(k.end, k.start + m.length - m.sourceStart), from: m.sourceStart, volume: m.volume, fadeIn: k.fadeIn, fadeOut: k.fadeOut))
                }
                walk(l.children)
            }
        }
        walk(doc.layers)
        for a in v.audio where !a.mute && a.volume > 0 {
            pieces.append(Piece(asset: a.asset, start: a.start, end: min(a.end, a.start + a.length - a.sourceStart), from: a.sourceStart, volume: a.volume, fadeIn: a.fadeIn, fadeOut: a.fadeOut))
        }
        pieces = pieces.filter { $0.end - $0.start > 0.001 }
        guard !pieces.isEmpty else { return nil }
        composition = AVMutableComposition(); mix = AVMutableAudioMix()
        var all: [AVMutableAudioMixInputParameters] = []
        func at(_ s: Double) -> CMTime { CMTime(seconds: s, preferredTimescale: 48_000) }
        for p in pieces {
            let clip = VideoAsset(package.assetURL(p.asset))
            guard let from = clip.audio, let to = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
                throw VideoError.problem("A sound of the timeline can't be read any more.")
            }
            try to.insertTimeRange(CMTimeRange(start: at(p.from), duration: at(p.end - p.start)), of: from, at: at(p.start))
            let q = AVMutableAudioMixInputParameters(track: to)
            q.setVolume(Float(p.volume), at: .zero)
            let long = p.end - p.start, i = min(p.fadeIn, long), o = min(p.fadeOut, long - i)
            if i > 0 { q.setVolumeRamp(fromStartVolume: 0, toEndVolume: Float(p.volume), timeRange: CMTimeRange(start: at(p.start), end: at(p.start + i))) }
            if o > 0 { q.setVolumeRamp(fromStartVolume: Float(p.volume), toEndVolume: 0, timeRange: CMTimeRange(start: at(p.end - o), end: at(p.end))) }
            all.append(q)
        }
        mix.inputParameters = all
    }
}
