import AVFoundation
import CoreImage
import Foundation

public enum VideoError: LocalizedError {
    case problem(String)
    case cancelled
    public var errorDescription: String? { switch self { case .problem(let s): s; case .cancelled: "Cancelled." } }
}

/// Single frames of a clip.
public enum VideoFrames {
    /// How frames are asked for, for one picture, for playing and for exporting alike, so that all of
    /// them have the same colours.
    static func output(_ c: VideoColor, deep: Bool = false) -> [String: Any] {
        [kCVPixelBufferPixelFormatTypeKey as String: deep ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
         kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](), kCVPixelBufferMetalCompatibilityKey as String: true,
         AVVideoColorPropertiesKey: c.properties, AVVideoAllowWideColorKey: true]
    }

    /// The output settings for playing `url` (an AVPlayerItemVideoOutput's).
    public static func playerOutput(_ url: URL) -> [String: Any] {
        let a = VideoAsset(url)
        return output(a.color, deep: a.deep)
    }

    /// The frame on show at `seconds`, whole and upright. Decodes from the key frame before it, so
    /// it takes tens of milliseconds, and nothing of it is kept.
    public static func frame(_ url: URL, at seconds: Double) throws -> CIImage { try frame(VideoAsset(url), at: seconds) }

    static func frame(_ a: VideoAsset, at seconds: Double) throws -> CIImage {
        if let p = a.info.problem { throw VideoError.problem(p) }
        // (asked for the very end: the last frame)
        let last = max(0, a.info.duration - 0.5 / max(1, a.info.frameRate))
        let t = min(max(0, seconds.isFinite ? seconds : 0), last)
        for back in [0, 0.1, 1, t] where back <= t || back == 0 {
            if let pb = try StackRoom.offWorkers({ try read(a, from: t - back, until: t) }) { return UprightFrame.picture(pb, a) }
        }
        throw VideoError.problem("macOS can't read the pictures in \(a.url.lastPathComponent).")
    }

    /// The last frame beginning at or before `until`, reading from `from`.
    private static func read(_ a: VideoAsset, from: Double, until: Double) throws -> CVPixelBuffer? {
        guard let track = a.video else { return nil }
        let r = try AVAssetReader(asset: a.asset)
        let out = AVAssetReaderTrackOutput(track: track, outputSettings: output(a.color, deep: a.deep))
        out.alwaysCopiesSampleData = false
        guard r.canAdd(out) else { return nil }
        r.add(out)
        r.timeRange = CMTimeRange(start: CMTime(seconds: from, preferredTimescale: 90_000), duration: .positiveInfinity)
        guard r.startReading() else { return nil }
        defer { r.cancelReading() }
        var best: CVPixelBuffer?
        while let s = out.copyNextSampleBuffer() {
            guard let pb = CMSampleBufferGetImageBuffer(s) else { continue }
            if best != nil, CMSampleBufferGetPresentationTimeStamp(s).seconds > until + 0.0005 { break }
            best = pb
        }
        return best
    }

    /// Turns frames upright, in square pixels.
    enum UprightFrame {
        static func picture(_ pb: CVPixelBuffer, _ a: VideoAsset) -> CIImage { picture(pb, natural: a.naturalSize, orientation: a.orientation) }
        static func picture(_ pb: CVPixelBuffer, natural: CGSize, orientation: CGImagePropertyOrientation) -> CIImage {
            var i = CIImage(cvPixelBuffer: pb)
            if natural.width > 0, natural.height > 0, abs(i.extent.width - natural.width) > 0.5 || abs(i.extent.height - natural.height) > 0.5 {
                i = i.transformed(by: CGAffineTransform(scaleX: natural.width / i.extent.width, y: natural.height / i.extent.height))
                    .cropped(to: CGRect(origin: .zero, size: natural))
            }
            if orientation != .up { i = i.oriented(orientation) }
            return i.transformed(by: CGAffineTransform(translationX: -i.extent.minX, y: -i.extent.minY))
        }
    }

    /// A small picture of the clip at `seconds` (or near it when `exact` is off, which is quicker), upright.
    public static func thumbnail(_ url: URL, at seconds: Double, maxPixel: Int, exact: Bool = true) -> CGImage? {
        VideoScrubber(url, maxPixel: maxPixel, exact: exact).picture(at: seconds)
    }

    /// Where the poster frame of a photo's id is, as saved.
    public static func savedPoster(_ id: URL) -> Double? { Sidecar.peek(for: id)?.video.map { $0.poster ?? $0.trimStart ?? 0 } }
}

/// Small pictures of one clip, one after another: the Grid's hover-scrub, the strip in the trim bar.
/// The clip stays open between them; only the picture asked for is in memory.
public final class VideoScrubber: @unchecked Sendable {
    public let info: VideoInfo
    private let generator: AVAssetImageGenerator
    private let url: URL

    public init(_ url: URL, maxPixel: Int, exact: Bool = false) {
        let a = VideoAsset(url)
        info = a.info; self.url = url
        generator = AVAssetImageGenerator(asset: a.asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxPixel, height: maxPixel)
        self.exact = exact
    }

    /// Whether the pictures are the very frames asked for, or the nearest that are quick to decode. For the thread
    /// that asks for the pictures.
    public var exact: Bool {
        get { generator.requestedTimeToleranceBefore == .zero }
        set {
            let slack = newValue ? CMTime.zero : CMTime(seconds: 0.5, preferredTimescale: 600)
            generator.requestedTimeToleranceBefore = slack; generator.requestedTimeToleranceAfter = slack
        }
    }

    /// The picture at `seconds`; nil when it can't be read. Waits for it: not for the main thread.
    public func picture(at seconds: Double) -> CGImage? {
        guard info.isPlayable else { return nil }
        let last = max(0, info.duration - 0.5 / max(1, info.frameRate))
        final class Box: @unchecked Sendable { var image: CGImage? }
        let box = Box()
        StackRoom.offWorkers {
            let done = DispatchSemaphore(value: 0)
            generator.generateCGImageAsynchronously(for: CMTime(seconds: min(max(0, seconds), last), preferredTimescale: 90_000)) { cg, _, _ in box.image = cg; done.signal() }
            done.wait()
        }
        return box.image
    }

    /// The same with a clip's settings.
    public func picture(at seconds: Double, _ settings: EditSettings) -> CGImage? {
        guard let cg = picture(at: seconds) else { return nil }
        var e = settings.forVideo
        e.video = nil
        guard !e.isDefault else { return cg }
        let img = Pipeline.render(SourceImage(frame: CIImage(cgImage: cg), of: url), e, maxDimension: CGFloat(max(cg.width, cg.height)))
        return DevelopedThumbnail.draw(img, context: DevelopedThumbnail.context)
    }

    /// Several, evenly spread over `range`.
    public func strip(_ count: Int, over range: ClosedRange<Double>? = nil, cancelled: () -> Bool = { false }, each: (Int, CGImage) -> Void) {
        let r = range ?? 0...info.duration
        for i in 0..<max(0, count) {
            if cancelled() { return }
            autoreleasepool { if let p = picture(at: r.lowerBound + (r.upperBound - r.lowerBound) * (Double(i) + 0.5) / Double(count)) { each(i, p) } }
        }
    }

    deinit { generator.cancelAllCGImageGeneration() }
}

/// A clip being played: turns the player's frames into the pictures the pipeline works on.
public struct VideoPlayback: Sendable {
    public let info: VideoInfo
    let natural: CGSize
    let orientation: CGImagePropertyOrientation
    public let url: URL
    let color: VideoColor
    let deep: Bool

    public init(_ url: URL) {
        let a = VideoAsset(url)
        self.url = url; info = a.info; natural = a.naturalSize; orientation = a.orientation; color = a.color; deep = a.deep
    }

    /// An AVPlayerItemVideoOutput's settings.
    public var output: [String: Any] { VideoFrames.output(color, deep: deep) }

    /// The frame with the clip's settings, its long edge `maxDimension`.
    public func developed(_ pb: CVPixelBuffer, _ e: EditSettings, maxDimension: CGFloat) -> CIImage {
        Pipeline.render(SourceImage(frame: VideoFrames.UprightFrame.picture(pb, natural: natural, orientation: orientation), of: url), e.forVideo, maxDimension: maxDimension)
    }
}
