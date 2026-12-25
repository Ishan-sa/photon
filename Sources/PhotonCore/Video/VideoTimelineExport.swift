import AVFoundation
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
        while !VideoExporter.turn.lock(before: Date(timeIntervalSinceNow: 0.2)) { if cancelled() { throw VideoError.cancelled } }
        defer { VideoExporter.turn.unlock() }
        do { return try StackRoom.offWorkers { try encode(doc, v, package, o, to: out, progress: progress, cancelled: cancelled) } } catch {
            try? FileManager.default.removeItem(at: out)
            throw error
        }
    }

    private static func encode(_ doc: PhotonDocument, _ v: VideoTimeline, _ package: DocumentPackage, _ o: RenderVideoOptions, to out: URL,
                               progress: (Double) -> Void, cancelled: () -> Bool) throws -> VideoExporter.Output {
        let target = o.target(doc), W = Int(target.size.width), H = Int(target.size.height), rate = target.frameRate
        let range = o.workArea ? v.workArea : 0...v.duration
        let length = range.upperBound - range.lowerBound, count = max(1, Int((length * rate - 0.001).rounded(.up)))

        let writer = try AVAssetWriter(outputURL: out, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("photon-video-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        writer.directoryForTemporaryFiles = scratch
        let color = VideoColor()                                                     // Rec. 709
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: o.format == .hevc ? AVVideoCodecType.hevc : .h264, AVVideoWidthKey: W, AVVideoHeightKey: H, AVVideoColorPropertiesKey: color.properties,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: target.bitRate, AVVideoExpectedSourceFrameRateKey: max(1, rate.rounded()), AVVideoMaxKeyFrameIntervalDurationKey: 2,
                                              AVVideoProfileLevelKey: o.format == .hevc ? "HEVC_Main_AutoLevel" : AVVideoProfileLevelH264HighAutoLevel] as [String: Any]])
        input.expectsMediaDataInRealTime = false
        input.mediaTimeScale = 90_000
        guard writer.canAdd(input) else { throw VideoError.problem("This Mac can't encode \(W) × \(H) in \(o.format.label).") }
        writer.add(input)
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: W, kCVPixelBufferHeightKey as String: H,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](), kCVPixelBufferMetalCompatibilityKey as String: true])
        // Photon's own frames, not the writer's (see VideoBuffers)
        let buffers = try VideoBuffers(width: W, height: H, format: kCVPixelFormatType_32BGRA)

        var sound: (reader: AVAssetReader, out: AVAssetReaderAudioMixOutput, input: AVAssetWriterInput)?
        func at(_ s: Double, _ scale: CMTimeScale = 48_000) -> CMTime { CMTime(seconds: s, preferredTimescale: scale) }
        if o.sound, let s = try TimelineSound(doc, package: package), s.composition.duration.seconds > range.lowerBound {
            let r = try AVAssetReader(asset: s.composition)
            r.timeRange = CMTimeRange(start: at(range.lowerBound), end: at(range.upperBound))
            let from = AVAssetReaderAudioMixOutput(audioTracks: s.composition.tracks(withMediaType: .audio), audioSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
                AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2])
            from.audioMix = s.mix
            from.alwaysCopiesSampleData = false
            let to = AVAssetWriterInput(mediaType: .audio, outputSettings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 256_000])
            to.expectsMediaDataInRealTime = false
            guard r.canAdd(from), writer.canAdd(to) else { throw VideoError.problem("The timeline's sound can't be written.") }
            r.add(from); writer.add(to)
            guard r.startReading() else { throw r.error ?? VideoError.problem("The timeline's sound can't be read.") }
            sound = (r, from, to)
        }

        guard writer.startWriting() else { throw writer.error ?? VideoError.problem("The new file couldn't be started.") }
        writer.startSession(atSourceTime: at(range.lowerBound, 90_000))
        // its own renderer: the canvas keeps what it has cached
        let renderer = DocumentRenderer(package: package)
        let bounds = CGRect(x: 0, y: 0, width: W, height: H), white = CIImage(color: .white).cropped(to: bounds)
        let scale = max(CGFloat(W) / CGFloat(doc.canvas.width), CGFloat(H) / CGFloat(doc.canvas.height))
        var written = 0, tone = sound != nil, idle = 0
        func stop() { sound?.reader.cancelReading(); writer.cancelWriting() }
        while written < count || tone {
            if cancelled() { stop(); throw VideoError.cancelled }
            guard writer.status == .writing else { let e = writer.error; stop(); throw e ?? VideoError.problem("The new file couldn't be written.") }
            var fed = false
            if written < count, input.isReadyForMoreMediaData {
                fed = true
                try autoreleasepool {
                    let t = range.lowerBound + Double(written) / rate
                    guard let made = buffers.next() else { stop(); throw VideoError.problem("There isn't enough memory for the movie's frames.") }
                    CVBufferSetAttachments(made, color.attachments, .shouldPropagate)
                    var img = renderer.render(doc.showing(time: t), scale: scale)
                    if img.extent.size != bounds.size { img = img.transformed(by: CGAffineTransform(scaleX: bounds.width / img.extent.width, y: bounds.height / img.extent.height)) }
                    VideoExporter.context.render(img.composited(over: white), to: made, bounds: bounds, colorSpace: color.space)
                    guard adaptor.append(made, withPresentationTime: at(t, 90_000)) else { let e = writer.error; stop(); throw e ?? VideoError.problem("A frame couldn't be written.") }
                    written += 1
                    if written == count { input.markAsFinished() }
                    progress(min(0.99, Double(written) / Double(count)))
                }
            }
            if tone, let sound, sound.input.isReadyForMoreMediaData {
                fed = true
                if let s = sound.out.copyNextSampleBuffer() {
                    if CMSampleBufferGetNumSamples(s) > 0, !sound.input.append(s) { let e = writer.error; stop(); throw e ?? VideoError.problem("The sound couldn't be written.") }
                } else {
                    if sound.reader.status == .failed { let e = sound.reader.error; stop(); throw e ?? VideoError.problem("The timeline's sound can't be read.") }
                    tone = false; sound.input.markAsFinished()
                }
            }
            if fed { idle = 0 } else { idle += 1; usleep(1000); if idle > 60_000 { stop(); throw VideoError.problem("The encoder stopped answering.") } }
        }
        writer.endSession(atSourceTime: at(range.lowerBound + Double(count) / rate, 90_000))
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        done.wait()
        guard writer.status == .completed else { throw writer.error ?? VideoError.problem("The new file couldn't be finished.") }
        progress(1)
        return .init(size: target.size, duration: Double(count) / rate, frames: written)
    }
}
