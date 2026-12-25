import CoreImage
import Foundation

/// File ▸ Export ▸ Render Video…: the document's timeline as an H.264 or HEVC movie.
public struct RenderVideoOptions: Equatable, Sendable {
    public var format = VideoExportOptions.Format.h264
    public var quality = VideoExportOptions.Quality.high
    /// px; nil = Document Size.
    public var width: Int?, height: Int?
    /// nil = the timeline's.
    public var frameRate: Double?
    /// Range: Work Area instead of All Frames.
    public var workArea = false
    public var sound = true
    public init() {}

    /// The movie's size (even numbers: colour is stored for squares of four pixels) and bits a second.
    public func target(_ doc: PhotonDocument) -> VideoExportOptions.Target {
        let c = doc.canvas
        func even(_ v: Double) -> CGFloat { CGFloat(max(2, (v / 2).rounded() * 2)) }
        let w = even(Double(width ?? height.map { $0 * c.width / max(1, c.height) } ?? c.width)), h = even(Double(height ?? width.map { $0 * c.height / max(1, c.width) } ?? c.height))
        let rate = VideoTimeline.valid(frameRate: frameRate ?? doc.video?.frameRate ?? 30)
        // bits a pixel, by quality
        let per = switch quality { case .max: 0.35; case .high: 0.18; case .medium: 0.09; case .low: 0.04 }
        let bits = Double(w * h) * rate * per * (format == .hevc ? 0.6 : 1)
        return .init(size: CGSize(width: w, height: h), frameRate: rate, bitRate: min(max(bits, 200_000), 240e6))
    }

    /// Why this can't be written; nil = it can.
    public func problem(_ doc: PhotonDocument) -> String? {
        let s = target(doc).size, long = max(s.width, s.height), short = min(s.width, s.height)
        let most: (CGFloat, CGFloat) = format == .hevc ? (8192, 4320) : (4096, 2304)
        guard long <= most.0, short <= most.1 else {
            return "\(Int(s.width)) × \(Int(s.height)) is too large for \(format.label), which takes \(Int(most.0)) × \(Int(most.1)) at most. Render it smaller\(format == .h264 && long <= 8192 && short <= 4320 ? ", or as HEVC" : "")."
        }
        return nil
    }
}

public enum VideoTimelineExporter {
    /// The movie to `out` (.mp4), which must not exist. Transparent parts become white, as in every
    /// file without transparency. On an error, or when `cancelled` says so, what was written is removed.
    public static func write(_ doc: PhotonDocument, package: DocumentPackage, _ o: RenderVideoOptions = RenderVideoOptions(), to out: URL,
                             progress: (Double) -> Void = { _ in }, cancelled: () -> Bool = { false }) throws -> VideoExporter.Output {
        var doc = doc
        if doc.animation != nil { try doc.convertToVideoTimeline() }                 // a frame animation, once through
        guard let v = doc.video else { throw VideoTimelineError.none }
        guard o.format != .original else { throw VideoError.problem("Choose H.264 or HEVC.") }
        if let p = o.problem(doc) { throw VideoError.problem(p) }
        let target = o.target(doc), rate = target.frameRate, range = o.workArea ? v.workArea : 0...v.duration
        let length = range.upperBound - range.lowerBound, count = max(1, Int((length * rate - 0.001).rounded(.up)))
        let sound = o.sound ? try TimelineSound(doc, package: package) : nil
        // its own renderer: the canvas keeps what it has cached
        let renderer = DocumentRenderer(package: package)
        let bounds = CGRect(origin: .zero, size: target.size), white = CIImage(color: .white).cropped(to: bounds)
        let scale = max(bounds.width / CGFloat(doc.canvas.width), bounds.height / CGFloat(doc.canvas.height))
        return try MovieWriter.write(.init(size: target.size, frameRate: rate, bitRate: target.bitRate, hevc: o.format == .hevc, start: range.lowerBound, frames: count),
                                     sound: sound.map { .init(asset: $0.composition, mix: $0.mix) }, to: out, progress: progress, cancelled: cancelled) { i, made in
            var img = renderer.render(doc.showing(time: range.lowerBound + Double(i) / rate), scale: scale)
            if img.extent.size != bounds.size { img = img.transformed(by: CGAffineTransform(scaleX: bounds.width / img.extent.width, y: bounds.height / img.extent.height)) }
            VideoExporter.context.render(img.composited(over: white), to: made, bounds: bounds, colorSpace: MovieWriter.color.space)
            return true
        }
    }
}
