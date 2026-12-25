import CoreGraphics
import CoreImage
import Foundation

// Photoshop's video timeline (Window ▸ Timeline ▸ Create Video Timeline). Each layer has a bar: from
// when to when it shows, keyframes for its transform, opacity and style, and a fade at either end. A
// video layer is an image layer whose track has a clip: the layer keeps the clip's first picture (its
// poster), and the compositor puts the frame under the playhead in its place. Audio tracks lie below.
//
// The document's layers always have the keyframed values of the moment the playhead is at (as with a
// frame animation's current frame), so everything else works on them as usual, and an edit there makes
// a keyframe (`followVideo`, called with every edit). What the playhead changes besides (bars, fades,
// clip frames) is put on when the document is drawn (`composed`, called by DocumentRenderer), so the
// canvas and every export show the moment the playhead is at. Shared by the app and photon-cli
// (`doc video-timeline`). The movie is written by Video/VideoTimelineExport.swift.

public struct VideoTimeline: Codable, Equatable, Sendable {
    /// Seconds; times this close are the same frame.
    static let near = 0.0005

    public struct Key<Value: Codable & Equatable & Sendable>: Codable, Equatable, Sendable {
        /// On the timeline, seconds.
        public var time: Double
        public var value: Value
        /// Hold Interpolation: the value stays until the next keyframe instead of going there evenly.
        public var hold = false
        public init(_ time: Double, _ value: Value, hold: Bool = false) { self.time = time; self.value = value; self.hold = hold }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            time = VideoTimeline.valid(try c.decode(Double.self, forKey: .time)); value = try c.decode(Value.self, forKey: .value)
            hold = ((try? c.decodeIfPresent(Bool.self, forKey: .hold)) ?? nil) ?? false
        }
    }

    public enum Property: String, Codable, CaseIterable, Sendable {
        case transform, opacity, style
        public var label: String { switch self { case .transform: "Transform"; case .opacity: "Opacity"; case .style: "Style" } }
    }

    /// A video layer's clip.
    public struct Media: Codable, Equatable, Sendable {
        /// The clip in the package, and the layer's own picture, which it stands for. When the layer's
        /// content becomes something else (rasterized, replaced), it is a still again.
        public var asset: String, poster: String
        /// Where in the clip the bar begins, and how long the clip is, seconds.
        public var sourceStart = 0.0, length: Double
        public var hasSound = false
        /// 0…1.
        public var volume = 1.0
        public var mute = false
        public init(asset: String, poster: String, length: Double, hasSound: Bool) { self.asset = asset; self.poster = poster; self.length = length; self.hasSound = hasSound }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            asset = try c.decode(String.self, forKey: .asset); poster = try c.decode(String.self, forKey: .poster)
            length = VideoTimeline.valid(try c.decode(Double.self, forKey: .length))
            sourceStart = VideoTimeline.valid((try? c.decodeIfPresent(Double.self, forKey: .sourceStart)) ?? 0)
            hasSound = ((try? c.decodeIfPresent(Bool.self, forKey: .hasSound)) ?? nil) ?? false
            volume = VideoTimeline.unit((try? c.decodeIfPresent(Double.self, forKey: .volume)) ?? 1)
            mute = ((try? c.decodeIfPresent(Bool.self, forKey: .mute)) ?? nil) ?? false
        }
    }

    public struct Track: Codable, Equatable, Sendable, Identifiable {
        /// The layer's.
        public var id: UUID
        /// The bar, seconds: it shows from `start` until just before `end`.
        public var start: Double, end: Double
        /// In order of time; none = the stopwatch is off.
        public var transform: [Key<LayerTransform>] = []
        public var opacity: [Key<Double>] = []
        public var style: [Key<[LayerStyle]>] = []
        /// The Fade transition at either end, seconds.
        public var fadeIn = 0.0, fadeOut = 0.0
        public var media: Media?
        public init(id: UUID, start: Double, end: Double) { self.id = id; self.start = start; self.end = end }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            func num(_ k: CodingKeys) -> Double { VideoTimeline.valid(((try? c.decodeIfPresent(Double.self, forKey: k)) ?? nil) ?? 0) }
            func keys<V>(_ k: CodingKeys) -> [Key<V>] { (((try? c.decodeIfPresent(LossyArray<Key<V>>.self, forKey: k)) ?? nil)?.values ?? []).sorted { $0.time < $1.time } }
            id = try c.decode(UUID.self, forKey: .id)
            start = num(.start); end = num(.end)
            transform = keys(.transform); opacity = keys(.opacity); style = keys(.style)
            fadeIn = num(.fadeIn); fadeOut = num(.fadeOut)
            media = (try? c.decodeIfPresent(Media.self, forKey: .media)) ?? nil
        }

        public func covers(_ t: Double) -> Bool { t >= start - near && t < end - near }
        /// How much of the layer the fades leave at `t`, 0…1: none in the first frame of a fade in.
        public func fade(at t: Double) -> Double {
            var k = 1.0
            if fadeIn > 0 { k = min(k, (t - start) / fadeIn) }
            if fadeOut > 0 { k = min(k, (end - t) / fadeOut) }
            return max(0, k)
        }
        public func times(_ p: Property) -> [Double] { switch p { case .transform: transform.map(\.time); case .opacity: opacity.map(\.time); case .style: style.map(\.time) } }
        public func animates(_ p: Property) -> Bool { !times(p).isEmpty }
        public func holds(_ p: Property, at t: Double) -> Bool {
            func h<V>(_ k: [Key<V>]) -> Bool { k.first { abs($0.time - t) < near }?.hold ?? false }
            return switch p { case .transform: h(transform); case .opacity: h(opacity); case .style: h(style) }
        }
        mutating func shift(_ by: Double) {
            start += by; end += by
            for i in transform.indices { transform[i].time += by }
            for i in opacity.indices { opacity[i].time += by }
            for i in style.indices { style[i].time += by }
        }
    }

    /// An audio track's clip.
    public struct Audio: Codable, Equatable, Sendable, Identifiable {
        public var id = UUID()
        public var name: String
        public var asset: String
        public var start: Double, end: Double
        public var sourceStart = 0.0, length: Double
        public var volume = 1.0
        public var mute = false
        public var fadeIn = 0.0, fadeOut = 0.0
        public init(name: String, asset: String, start: Double, length: Double) { self.name = name; self.asset = asset; self.start = start; end = start + length; self.length = length }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            func num(_ k: CodingKeys) -> Double { VideoTimeline.valid(((try? c.decodeIfPresent(Double.self, forKey: k)) ?? nil) ?? 0) }
            id = ((try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? nil) ?? UUID()
            asset = try c.decode(String.self, forKey: .asset)
            name = ((try? c.decodeIfPresent(String.self, forKey: .name)) ?? nil) ?? "Audio"
            start = num(.start); end = num(.end); sourceStart = num(.sourceStart); length = num(.length); fadeIn = num(.fadeIn); fadeOut = num(.fadeOut)
            volume = VideoTimeline.unit((try? c.decodeIfPresent(Double.self, forKey: .volume)) ?? 1)
            mute = ((try? c.decodeIfPresent(Bool.self, forKey: .mute)) ?? nil) ?? false
        }
    }

    /// Set Timeline Frame Rate…
    public var frameRate = 30.0
    /// The playhead, seconds.
    public var time = 0.0
    public var tracks: [Track]
    public var audio: [Audio] = []
    /// The work area; nil = all of it.
    public var workStart: Double?, workEnd: Double?

    public init(tracks: [Track]) { self.tracks = tracks }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tracks = ((try? c.decodeIfPresent(LossyArray<Track>.self, forKey: .tracks)) ?? nil)?.values ?? []
        audio = ((try? c.decodeIfPresent(LossyArray<Audio>.self, forKey: .audio)) ?? nil)?.values ?? []
        frameRate = Self.valid(frameRate: ((try? c.decodeIfPresent(Double.self, forKey: .frameRate)) ?? nil) ?? 30)
        time = Self.valid(((try? c.decodeIfPresent(Double.self, forKey: .time)) ?? nil) ?? 0)
        workStart = ((try? c.decodeIfPresent(Double.self, forKey: .workStart)) ?? nil).map { Self.valid($0) }
        workEnd = ((try? c.decodeIfPresent(Double.self, forKey: .workEnd)) ?? nil).map { Self.valid($0) }
    }

    /// The longest timeline, seconds.
    public static let longest = 10_800.0
    static func valid(_ t: Double) -> Double { t.isFinite ? min(max(t, 0), longest) : 0 }
    static func unit(_ v: Double) -> Double { v.isFinite ? min(max(v, 0), 1) : 1 }
    public static func valid(frameRate r: Double) -> Double { r.isFinite ? min(max(r, 1), 60) : 30 }

    public var frame: Double { 1 / frameRate }
    /// The frame nearest to `t`.
    public func snap(_ t: Double) -> Double { (Self.valid(t) * frameRate).rounded() / frameRate }
    /// Where the last bar or sound ends.
    public var duration: Double { max(frame, tracks.map(\.end).max() ?? 0, audio.map(\.end).max() ?? 0) }
    public var frameCount: Int { max(1, Int((duration * frameRate - 0.001).rounded(.up))) }
    public var lastFrame: Double { Double(frameCount - 1) / frameRate }
    /// What Render Video's Work Area is.
    public var workArea: ClosedRange<Double> {
        let a = min(workStart ?? 0, lastFrame), b = min(workEnd ?? duration, duration)
        return a...max(b, a + frame)
    }
    public subscript(_ id: UUID) -> Track? { tracks.first { $0.id == id } }

    /// "0:00:02:15", hours, minutes, seconds and frames, as the panel has it.
    public func timecode(_ t: Double) -> String {
        let per = max(1, Int(frameRate.rounded())), n = Int((t * frameRate).rounded()), s = n / per
        return String(format: "%d:%02d:%02d:%02d", s / 3600, s / 60 % 60, s % 60, n % per)
    }
}

extension VideoTimeline.Key {
    /// The value at `t`: the first keyframe's before it, the last one's after it.
    static func at(_ t: Double, _ keys: [Self], _ mix: (Value, Value, Double) -> Value) -> Value? {
        var before: Int?
        for (i, k) in keys.enumerated() where k.time <= t + VideoTimeline.near { before = i }
        guard let i = before else { return keys.first?.value }
        guard i + 1 < keys.count, !keys[i].hold else { return keys[i].value }
        let k = (t - keys[i].time) / max(keys[i + 1].time - keys[i].time, 1e-9)
        return k <= 0 ? keys[i].value : mix(keys[i].value, keys[i + 1].value, k)
    }

    static func put(_ v: Value, at t: Double, in keys: inout [Self]) {
        if let i = keys.firstIndex(where: { abs($0.time - t) < VideoTimeline.near }) { keys[i].value = v; return }
        keys.insert(Self(t, v), at: keys.firstIndex { $0.time > t } ?? keys.count)
    }
}

/// A video layer's picture at one moment, as the asset the compositor asks for: "<clip>#<time>".
enum VideoLayerFrame {
    static func id(_ asset: String, at seconds: Double) -> String { "\(asset)#\(Int((seconds * 90_000).rounded()))" }
    static func parse(_ id: String) -> (asset: String, seconds: Double)? {
        guard let i = id.lastIndex(of: "#"), let n = Int(id[id.index(after: i)...]) else { return nil }
        return (String(id[..<i]), Double(n) / 90_000)
    }
}

public enum VideoTimelineError: Error, LocalizedError, Equatable {
    case none, exists, noLayers, mode(String), noTrack(String), noTransform(String), playheadOutside(String), hasClips, tooManyFrames(Int), group(String), noKeyframe
    public var errorDescription: String? {
        switch self {
        case .none: "The document has no video timeline. Create one in the Timeline panel first."
        case .exists: "The document has a timeline already."
        case .noLayers: "The document needs layers to make a timeline from."
        case .mode(let m): "\(m) documents have one layer and no timeline. Change the mode in Image ▸ Mode first."
        case .noTrack(let n): "“\(n)” isn't on the timeline."
        case .noTransform(let n): "“\(n)” has no position to animate."
        case .playheadOutside(let n): "The playhead isn't over “\(n)”."
        case .hasClips: "A frame animation can't hold a video layer's frames or sound. Rasterize or delete the video layers and audio tracks first."
        case .tooManyFrames(let n): "That would be \(n) frames; a frame animation takes 1,000 at most. Lower the timeline's frame rate or shorten it."
        case .group(let n): "“\(n)” is a group. Split the layers in it instead."
        case .noKeyframe: "There's no keyframe there."
        }
    }
}

extension PhotonDocument {
    // MARK: Making one

    /// Create Video Timeline: every layer gets a bar of five seconds, as Photoshop gives a still.
    public mutating func createVideoTimeline(seconds: Double = 5) throws {
        if canvas.isFlat { throw VideoTimelineError.mode(canvas.modeName) }
        guard video == nil, animation == nil else { throw VideoTimelineError.exists }
        guard !layers.isEmpty else { throw VideoTimelineError.noLayers }
        video = VideoTimeline(tracks: allLayers.map { .init(id: $0.id, start: 0, end: seconds) })
    }

    public mutating func deleteVideoTimeline() { video = nil }

    /// Convert to Video Timeline: each frame lasts its delay (No delay: one frame of video), and what
    /// changes from frame to frame becomes keyframes that hold. Returns what couldn't come along.
    @discardableResult
    public mutating func convertToVideoTimeline() throws -> [String] {
        guard let a = animation else { throw FrameError.none }
        guard video == nil else { throw VideoTimelineError.exists }
        var v = VideoTimeline(tracks: []), at: [Double] = [], t = 0.0
        for f in a.frames { at.append(t); t = v.snap(t + max(f.delay, v.frame)) }
        var lost: [String] = []
        let now = Dictionary(layerStates.map { ($0.id, $0) }, uniquingKeysWith: { x, _ in x })
        for l in allLayers {
            guard let own = now[l.id] else { continue }
            let states = a.frames.map { $0[l.id] ?? own }
            var k = VideoTimeline.Track(id: l.id, start: 0, end: t)
            func keys<V: Equatable>(_ values: [V]) -> [VideoTimeline.Key<V>] {
                guard values.contains(where: { $0 != values[0] }) else { return [] }
                return values.indices.filter { $0 == 0 || values[$0] != values[$0 - 1] }.map { .init(at[$0], values[$0], hold: true) }
            }
            k.transform = keys(states.map { $0.transform ?? .identityForKeys }).filter { _ in own.transform != nil }
            k.style = keys(states.map(\.styles))
            if states.contains(where: { $0.visible != states[0].visible }) || states[0].visible && states.contains(where: { $0.opacity != states[0].opacity }) {
                k.opacity = keys(states.map { $0.visible ? $0.opacity : 0 })
                update(l.id) { $0.visible = true }
            }
            if states.contains(where: { $0.visible && ($0.blend != own.blend || $0.fill != own.fill || $0.blendIf != own.blendIf || $0.advancedBlending != own.advancedBlending || $0.passThrough != own.passThrough) }) { lost.append(l.name) }
            v.tracks.append(k)
        }
        let start = at[a.currentIndex]
        animation = nil
        v.time = start
        video = v
        putKeyframes()
        return lost.isEmpty ? [] : ["Blending and Fill that changed from frame to frame (\(lost.joined(separator: ", "))) stay as the current frame had them."]
    }

    /// Convert to Frame Animation: a frame for each video frame, ones that look the same made one.
    public mutating func convertToFrameAnimation() throws {
        guard let v = video else { throw VideoTimelineError.none }
        guard v.audio.isEmpty, !v.tracks.contains(where: { clip(of: $0) != nil }) else { throw VideoTimelineError.hasClips }
        let n = v.frameCount
        guard n <= 1000 else { throw VideoTimelineError.tooManyFrames(n) }
        var frames: [FrameAnimation.Frame] = [], lengths: [Int] = [], current = 0
        for i in 0..<n {
            let s = showing(time: Double(i) / v.frameRate).composed().layerStates
            if let last = frames.last, last.layers == s { lengths[lengths.count - 1] += 1 } else { frames.append(.init(layers: s)); lengths.append(1) }
            if Double(i) / v.frameRate <= v.time + VideoTimeline.near { current = frames.count - 1 }
        }
        for i in frames.indices { frames[i].delay = FrameAnimation.valid(delay: Double(lengths[i]) / v.frameRate) }
        video = nil
        animation = FrameAnimation(frames: frames, current: frames[current].id)
        try selectFrame(frames[current].id)
    }

    // MARK: The playhead

    /// Moves the playhead: the layers get their keyframed values of that moment.
    public mutating func setTime(_ t: Double) {
        guard let v = video else { return }
        video?.time = min(v.snap(t), v.lastFrame)
        putKeyframes()
    }

    /// The document with the playhead at `t`, which may lie between two frames (playing, exports).
    public func showing(time t: Double) -> PhotonDocument {
        var d = self
        d.video?.time = VideoTimeline.valid(t)
        d.putKeyframes()
        return d
    }

    mutating func putKeyframes() {
        guard let v = video else { return }
        for k in v.tracks where !k.transform.isEmpty || !k.opacity.isEmpty || !k.style.isEmpty {
            update(k.id) { l in
                if let x = VideoTimeline.Key.at(v.time, k.transform, { $0.tweened(to: $1, $2) }), l.content.transform != nil { l.content.transform = x }
                if let x = VideoTimeline.Key.at(v.time, k.opacity, { Tween.mix($0, $1, $2) }) { l.opacity = x }
                if let x = VideoTimeline.Key.at(v.time, k.style, { LayerStyle.tween($0, $1, $2) }) { l.styles = x }
            }
        }
    }

    /// The clip `k`'s layer shows; nil once the layer is something else.
    public func clip(of k: VideoTimeline.Track) -> VideoTimeline.Media? {
        guard let m = k.media, case .image(let i)? = layer(k.id)?.content, i.linkedPath == nil, i.assetID == m.poster else { return nil }
        return m
    }

    /// The document as the playhead has it: layers past their bars hidden, fades and the clips' frames
    /// put on. Without a timeline, itself.
    func composed() -> PhotonDocument {
        guard let v = video else { return self }
        var d = self
        d.video = nil
        for k in v.tracks {
            d.update(k.id) { l in
                guard k.covers(v.time) else { l.visible = false; return }
                let f = k.fade(at: v.time)
                if f < 1 { l.opacity *= f }
                if let m = k.media, case .image(var i) = l.content, i.linkedPath == nil, i.assetID == m.poster {
                    i.assetID = VideoLayerFrame.id(m.asset, at: m.sourceStart + v.time - k.start)
                    l.content = .image(i)
                }
            }
        }
        return d
    }

    // MARK: Bars

    private mutating func track(_ id: UUID, _ body: (inout VideoTimeline.Track, VideoTimeline) throws -> Void) throws {
        guard let v = video else { throw VideoTimelineError.none }
        guard let i = v.tracks.firstIndex(where: { $0.id == id }) else { throw VideoTimelineError.noTrack(layer(id)?.name ?? "The layer") }
        try body(&video!.tracks[i], v)
        settleTime()
    }

    /// The playhead stays on the timeline.
    mutating func settleTime() {
        guard let v = video else { return }
        if v.time > v.lastFrame { video!.time = v.lastFrame }
        putKeyframes()
    }

    /// Moves a bar, its keyframes with it, so that it begins at `start`.
    public mutating func moveBar(_ id: UUID, to start: Double) throws {
        try track(id) { k, v in k.shift(v.snap(start) - k.start) }
    }

    /// Trims or lengthens a bar at either end. A clip can't show more than there is of it.
    public mutating func trimBar(_ id: UUID, start: Double? = nil, end: Double? = nil) throws {
        let live = video?[id].flatMap(clip(of:)) != nil
        try track(id) { k, v in
            if let start {
                var s = min(v.snap(start), k.end - v.frame)
                if live, let m = k.media { s = max(s, k.start - m.sourceStart) }
                s = max(0, s)
                if let from = k.media?.sourceStart { k.media!.sourceStart = max(0, from + s - k.start) }
                k.start = s
            }
            if let end {
                var e = max(v.snap(end), k.start + v.frame)
                if live, let m = k.media { e = min(e, k.start + max(v.frame, m.length - m.sourceStart)) }
                k.end = e
            }
            k.fadeIn = min(k.fadeIn, k.end - k.start); k.fadeOut = min(k.fadeOut, k.end - k.start - k.fadeIn)
        }
    }

    /// The Fade transition at a bar's ends, seconds (0 = none); together at most the bar.
    public mutating func setFade(_ id: UUID, in a: Double? = nil, out b: Double? = nil) throws {
        try track(id) { k, v in
            let most = k.end - k.start
            if let a { k.fadeIn = min(v.snap(a), most) }
            if let b { k.fadeOut = min(v.snap(b), most) }
            if k.fadeIn + k.fadeOut > most { if a != nil { k.fadeOut = most - k.fadeIn } else { k.fadeIn = most - k.fadeOut } }
        }
    }

    /// Split at Playhead: the layer ends there, and a copy of it with the rest goes above it.
    @discardableResult
    public mutating func splitAtPlayhead(_ id: UUID) throws -> UUID {
        guard let v = video else { throw VideoTimelineError.none }
        guard let l = layer(id), let k = v[id] else { throw VideoTimelineError.noTrack(layer(id)?.name ?? "The layer") }
        guard !l.isGroup else { throw VideoTimelineError.group(l.name) }
        guard v.time > k.start + VideoTimeline.near, v.time < k.end - VideoTimeline.near else { throw VideoTimelineError.playheadOutside(l.name) }
        guard let new = DocumentLayerOps.duplicate([id], in: &self).first else { throw VideoTimelineError.noTrack(l.name) }
        var a = k, b = k
        a.end = v.time; a.fadeOut = 0; a.fadeIn = min(a.fadeIn, a.end - a.start)
        b.id = new; b.start = v.time; b.fadeIn = 0; b.fadeOut = min(b.fadeOut, b.end - b.start)
        b.media?.sourceStart += v.time - k.start
        guard let i = v.tracks.firstIndex(where: { $0.id == id }) else { return new }
        video!.tracks[i] = a
        video!.tracks.removeAll { $0.id == new }
        video!.tracks.insert(b, at: i + 1)
        return new
    }

    // MARK: Audio tracks

    private mutating func sound(_ id: UUID, _ body: (inout VideoTimeline.Audio, VideoTimeline) -> Void) throws {
        guard let v = video else { throw VideoTimelineError.none }
        guard let i = v.audio.firstIndex(where: { $0.id == id }) else { throw VideoTimelineError.noTrack("The audio clip") }
        body(&video!.audio[i], v)
        settleTime()
    }

    public mutating func moveAudio(_ id: UUID, to start: Double) throws {
        try sound(id) { a, v in let by = v.snap(start) - a.start; a.start += by; a.end += by }
    }

    public mutating func trimAudio(_ id: UUID, start: Double? = nil, end: Double? = nil) throws {
        try sound(id) { a, v in
            if let start {
                let s = max(0, a.start - a.sourceStart, min(v.snap(start), a.end - v.frame))
                a.sourceStart += s - a.start; a.start = s
            }
            if let end { a.end = min(max(v.snap(end), a.start + v.frame), a.start + max(v.frame, a.length - a.sourceStart)) }
            a.fadeIn = min(a.fadeIn, a.end - a.start); a.fadeOut = min(a.fadeOut, a.end - a.start - a.fadeIn)
        }
    }

    public mutating func setAudioFade(_ id: UUID, in i: Double? = nil, out o: Double? = nil) throws {
        try sound(id) { a, _ in
            let most = a.end - a.start
            if let i { a.fadeIn = min(max(0, i), most) }
            if let o { a.fadeOut = min(max(0, o), most) }
            if a.fadeIn + a.fadeOut > most { if i != nil { a.fadeOut = most - a.fadeIn } else { a.fadeIn = most - a.fadeOut } }
        }
    }

    // MARK: Keyframes

    /// The stopwatch: on puts a keyframe at the playhead, off takes all of that property's away.
    public mutating func setStopwatch(_ id: UUID, _ p: VideoTimeline.Property, _ on: Bool) throws {
        guard on != (video?[id]?.animates(p) ?? false) else { return }
        if on { try addKeyframe(id, p) } else { try track(id) { k, _ in switch p { case .transform: k.transform = []; case .opacity: k.opacity = []; case .style: k.style = [] } } }
    }

    /// A keyframe at the playhead with what the layer has now.
    public mutating func addKeyframe(_ id: UUID, _ p: VideoTimeline.Property) throws {
        guard let l = layer(id) else { throw VideoTimelineError.noTrack("The layer") }
        if p == .transform, l.content.transform == nil || l.isBackground { throw VideoTimelineError.noTransform(l.name) }
        try track(id) { k, v in
            switch p {
            case .transform: if let t = l.content.transform { VideoTimeline.Key.put(t, at: v.time, in: &k.transform) }
            case .opacity: VideoTimeline.Key.put(l.opacity, at: v.time, in: &k.opacity)
            case .style: VideoTimeline.Key.put(l.styles, at: v.time, in: &k.style)
            }
        }
    }

    /// Changes the keyframe at `t`: takes it away (`to` and `hold` nil), moves it, or sets how it goes on.
    public mutating func editKeyframe(_ id: UUID, _ p: VideoTimeline.Property, at t: Double, to: Double? = nil, hold: Bool? = nil) throws {
        try track(id) { k, v in
            func edit<V>(_ keys: inout [VideoTimeline.Key<V>]) throws {
                guard let i = keys.firstIndex(where: { abs($0.time - t) < max(VideoTimeline.near, v.frame / 2) }) else { throw VideoTimelineError.noKeyframe }
                var key = keys.remove(at: i)
                guard to != nil || hold != nil else { return }
                if let hold { key.hold = hold }
                if let to { key.time = v.snap(to); keys.removeAll { abs($0.time - key.time) < VideoTimeline.near } }
                keys.insert(key, at: keys.firstIndex { $0.time > key.time } ?? keys.count)
            }
            switch p { case .transform: try edit(&k.transform); case .opacity: try edit(&k.opacity); case .style: try edit(&k.style) }
        }
    }

    // MARK: The timeline's settings

    public mutating func setFrameRate(_ r: Double) throws {
        guard var v = video else { throw VideoTimelineError.none }
        v.frameRate = VideoTimeline.valid(frameRate: r)
        for i in v.tracks.indices {
            var k = v.tracks[i]
            k.start = v.snap(k.start); k.end = max(v.snap(k.end), k.start + v.frame)
            for j in k.transform.indices { k.transform[j].time = v.snap(k.transform[j].time) }
            for j in k.opacity.indices { k.opacity[j].time = v.snap(k.opacity[j].time) }
            for j in k.style.indices { k.style[j].time = v.snap(k.style[j].time) }
            v.tracks[i] = k
        }
        v.time = v.snap(v.time)
        video = v
        settleTime()
    }

    // MARK: Keeping up with edits

    /// After an edit of the layers: what has a stopwatch gets a keyframe at the playhead, new layers get
    /// a bar (a copy of a video layer its clip and all), and layers that are gone lose theirs.
    mutating func followVideo(from old: PhotonDocument) {
        guard var v = video, v == old.video, canvas == old.canvas, layers != old.layers else { return }
        let was = Dictionary(old.allLayers.map { ($0.id, $0) }, uniquingKeysWith: { x, _ in x }), now = allLayers
        let moves = contentMoves(from: old), end = v.duration
        for i in v.tracks.indices {
            let id = v.tracks[i].id
            guard let b = was[id], let n = now.first(where: { $0.id == id }) else { continue }
            if let m = moves[id] { for j in v.tracks[i].transform.indices { if let t = m.carry(v.tracks[i].transform[j].value) { v.tracks[i].transform[j].value = t } } }
            if v.tracks[i].animates(.transform), let t = n.content.transform, t != b.content.transform { VideoTimeline.Key.put(t, at: v.time, in: &v.tracks[i].transform) }
            if v.tracks[i].animates(.opacity), n.opacity != b.opacity { VideoTimeline.Key.put(n.opacity, at: v.time, in: &v.tracks[i].opacity) }
            if v.tracks[i].animates(.style), n.styles != b.styles { VideoTimeline.Key.put(n.styles, at: v.time, in: &v.tracks[i].style) }
        }
        for l in now where v[l.id] == nil {
            var k = VideoTimeline.Track(id: l.id, start: 0, end: end)
            if case .image(let i) = l.content, let from = old.video?.tracks.first(where: { $0.media?.poster == i.assetID }) { k = from; k.id = l.id }
            v.tracks.append(k)
        }
        let ids = Set(now.map(\.id))
        v.tracks.removeAll { !ids.contains($0.id) }
        video = v
        settleTime()
    }

    /// The timeline after a change of the canvas that `change` makes to a document: the keyframes'
    /// transforms and styles go through it one by one.
    func carriedVideo(_ change: (PhotonDocument) -> PhotonDocument) -> VideoTimeline? {
        guard var v = video else { return nil }
        var plain = self
        plain.video = nil; plain.animation = nil; plain.comps = []; plain.lastState = nil; plain.compLook = nil
        for n in 0..<(v.tracks.map { max($0.transform.count, $0.style.count) }.max() ?? 0) {
            var d = plain
            for k in v.tracks { d.update(k.id) { l in
                if n < k.transform.count { l.content.transform = k.transform[n].value }
                if n < k.style.count { l.styles = k.style[n].value }
            } }
            let out = change(d)
            for i in v.tracks.indices {
                guard let l = out.layer(v.tracks[i].id) else { continue }
                if n < v.tracks[i].transform.count, let t = l.content.transform { v.tracks[i].transform[n].value = t }
                if n < v.tracks[i].style.count { v.tracks[i].style[n].value = l.styles }
            }
        }
        return v
    }
}

extension VideoTimeline {
    /// For turning layers into pixels: only the clips, each at the frame under the playhead (its nearest
    /// one past the ends of the bar), without fades, which stay on the layer.
    func still() -> VideoTimeline? {
        var v = self
        v.audio = []; v.workStart = nil; v.workEnd = nil
        v.tracks = tracks.filter { $0.media != nil }.map { k in
            var k = k
            k.transform = []; k.opacity = []; k.style = []; k.fadeIn = 0; k.fadeOut = 0
            if time < k.start { k.start = time }
            k.end = max(k.end, time + frame)
            return k
        }
        return v.tracks.isEmpty ? nil : v
    }
}

extension LayerTransform {
    /// Stands in for a layer without a transform while a frame animation is read.
    static let identityForKeys = LayerTransform(x: 0, y: 0)
}
