import AVFoundation
import CoreGraphics
import CoreImage
import Foundation

/// File ▸ Import ▸ Video Frames to Layers…: a new document with a layer for each frame of a clip, the
/// first at the bottom, and a frame animation of them if wanted.
///
/// The clip is read once, front to back; a frame goes into the document's package before the next one
/// is decoded, so a long clip needs memory for one frame. It needs room on the disk, and that is looked
/// at after the first frame.
public struct VideoFramesToLayers: Codable, Equatable, Sendable {
    /// Selected Range Only, seconds; nil = from the beginning, to the end.
    public var start: Double?
    public var end: Double?
    /// Limit To Every N Frames.
    public var every = 1
    /// Make Frame Animation.
    public var makeAnimation = true
    public init() {}

    /// As many layers as a document made this way gets.
    public static let maxLayers = 1000
    /// Every frame of an animation keeps how each layer is: more than this and saving takes too long.
    public static let maxAnimation = 300

    public struct Made: Sendable {
        public var document: PhotonDocument
        public var package: DocumentPackage
        /// Bottom first: the order of the frames.
        public var layers: [UUID]
        /// When each of them is on in the clip, seconds.
        public var times: [Double]
        public var notes: [String] = []
        /// As the commands that make a document of files hand it over; the first frame's layer selected.
        public var opened: LoadStack.Made {
            var m = LoadStack.Made(document: document, package: package, layers: layers, failed: [])
            m.filled = layers.first; m.notAligned = notes.isEmpty ? nil : notes.joined(separator: "\n")
            return m
        }
    }

    public func problem(_ i: VideoInfo) -> String? {
        if let p = i.problem { return p }
        if every < 1 { return "Every how many frames is 1 or more." }
        if let s = start, !s.isFinite || s < 0 || s >= max(i.duration, 0.001) { return "The range starts after the clip ends." }
        if let e = end, !e.isFinite || e <= (start ?? 0) { return "The range ends before it starts." }
        return nil
    }

    /// About how many layers it makes.
    public func count(_ i: VideoInfo) -> Int {
        let s = start ?? 0, e = min(end ?? i.duration, i.duration)
        return max(1, Int((max(0, e - s) * max(i.frameRate, 1) / Double(max(every, 1)) - 0.01).rounded(.up)))
    }

    /// `package` is asked for once there is a frame to put in it. `progress` says how many frames are in,
    /// and returns false to stop, which throws `CancellationError`.
    public func run(_ url: URL, package make: () throws -> DocumentPackage, progress: (Int) -> Bool = { _ in true }) throws -> Made {
        let a = VideoAsset(url)
        if let p = problem(a.info) { throw VideoError.problem(p) }
        guard let track = a.video else { throw VideoError.problem("There are no pictures in \(url.lastPathComponent).") }
        let expected = count(a.info)
        guard expected <= Self.maxLayers + 1 else {
            throw VideoError.problem("That is about \(expected) layers, and a document made from a clip can have \(Self.maxLayers). Choose a shorter range, or every \((expected * every + Self.maxLayers - 1) / Self.maxLayers) frames.")
        }
        return try StackRoom.offWorkers {
            let r = try AVAssetReader(asset: a.asset)
            let out = AVAssetReaderTrackOutput(track: track, outputSettings: VideoFrames.output(a.color, deep: a.deep))
            out.alwaysCopiesSampleData = false
            guard r.canAdd(out) else { throw VideoError.problem("macOS can't read the pictures in \(url.lastPathComponent).") }
            r.add(out)
            let from = start ?? 0, until = end ?? .infinity, slack = 0.25 / max(a.info.frameRate, 1)
            // a little before, for the frame that is on when the range begins
            if from > 0 { r.timeRange = CMTimeRange(start: CMTime(seconds: max(0, from - 1), preferredTimescale: 90_000), duration: .positiveInfinity) }
            guard r.startReading() else { throw VideoError.problem("macOS can't read the pictures in \(url.lastPathComponent).") }
            defer { r.cancelReading() }

            var doc = PhotonDocument(canvas: DocCanvas(width: 1, height: 1, ppi: 72)), p: DocumentPackage?
            var times: [Double] = [], n = 0, last = 0.0, notes: [String] = [], stopped = false
            func add(_ pb: CVPixelBuffer, _ t: Double) throws {
                last = t
                defer { n += 1 }
                guard n % every == 0 else { return }
                guard times.count < Self.maxLayers else { notes.append("The clip goes on: a document made from one has at most \(Self.maxLayers) layers."); stopped = true; return }
                guard progress(times.count) else { throw CancellationError() }
                let img = VideoFrames.UprightFrame.picture(pb, a)
                let wide = a.color.isWide, w = Int(img.extent.width.rounded()), h = Int(img.extent.height.rounded())
                guard let cg = VideoExporter.context.createCGImage(img, from: CGRect(x: 0, y: 0, width: w, height: h), format: .RGBA8, colorSpace: CGColorSpace(name: wide ? CGColorSpace.displayP3 : CGColorSpace.sRGB)!) else {
                    throw VideoError.problem("A frame of \(url.lastPathComponent) couldn't be drawn.")
                }
                if p == nil {
                    doc = DocumentFactory.blank(width: w, height: h, ppi: 72, background: .transparent, colorSpace: wide ? .displayP3 : .sRGB, bitDepth: 8)
                    doc.layers = []
                    p = try make()
                    try p!.ensureFolders()
                }
                let id = try p!.addAsset(image: cg, format: doc.canvas.pixelFormat)
                if times.isEmpty { try Self.room(for: expected, like: p!.assetURL(id)) }
                times.append(t)
                doc.layers.append(DocLayer(.paint(PaintContent(width: cg.width, height: cg.height, transform: LayerTransform(x: Double(w) / 2, y: Double(h) / 2), bitmapAssetID: id)), name: "Layer \(times.count)"))
            }
            // the frame that is on when the range begins started before it
            var held: (CVPixelBuffer, Double)?
            while !stopped, let s = out.copyNextSampleBuffer() {
                try autoreleasepool {
                    guard let pb = CMSampleBufferGetImageBuffer(s) else { return }
                    let t = CMSampleBufferGetPresentationTimeStamp(s).seconds
                    if t <= from + slack, from > 0 { held = (pb, t); return }
                    if let h = held { held = nil; if t > from + slack { try add(h.0, h.1) } }
                    guard t < until - slack else { stopped = true; return }
                    try add(pb, t)
                }
            }
            if let h = held { try add(h.0, h.1) }
            if r.status == .failed { throw VideoError.problem("\(url.lastPathComponent) can't be read past \(VideoInfo.clock(last)): \(r.error?.localizedDescription ?? "it is damaged").") }
            guard let p, !times.isEmpty else { throw VideoError.problem("There are no frames in that range.") }
            for i in doc.layers.indices.dropLast() { doc.layers[i].visible = false }
            if makeAnimation, times.count > 1 {
                if times.count <= Self.maxAnimation {
                    try doc.makeFramesFromLayers()
                    // hundredths of a second that add up to the clip's time
                    let frame = 1 / max(a.info.frameRate, 1), ends = times.dropFirst() + [min(max(last + frame, times.last! + frame), max(until, times.last! + 0.01))]
                    func hundredths(_ t: Double) -> Double { ((t - times[0]) * 100).rounded() }
                    for (i, e) in ends.enumerated() { doc.animation?.frames[i].delay = FrameAnimation.valid(delay: max(1, hundredths(e) - hundredths(times[i])) / 100) }
                } else { notes.append("No frame animation was made: that takes \(Self.maxAnimation) frames or fewer. Every layer is there.") }
            }
            _ = progress(times.count)
            return Made(document: doc, package: p, layers: doc.layers.map(\.id), times: times, notes: notes)
        }
    }

    /// The frames to come are about as big as the first; the disk keeps 2 GB for everything else.
    private static func room(for n: Int, like first: URL) throws {
        guard let bytes = (try? FileManager.default.attributesOfItem(atPath: first.path))?[.size] as? Int,
              let free = (try? first.deletingLastPathComponent().resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage, free > 0 else { return }
        let need = Int64(bytes) * Int64(n)
        guard need > free - 2_000_000_000 else { return }
        let f = ByteCountFormatter()
        throw VideoError.problem("\(n) frames take about \(f.string(fromByteCount: need)), and the disk has \(f.string(fromByteCount: free)) free. Choose a shorter range or fewer frames.")
    }
}
