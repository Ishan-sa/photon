import AVFoundation
import CoreImage
import Foundation

/// Writes an .mp4 from frames drawn one at a time, with sound beside them: Render Video… (a document's
/// timeline) and Export Video Slideshow….
enum MovieWriter {
    struct Sound { var asset: AVAsset, mix: AVAudioMix? }

    struct Options {
        var size: CGSize, frameRate: Double, bitRate: Double
        var hevc = false
        /// Seconds: where the movie starts on its own clock (and in the sound).
        var start = 0.0
        var frames: Int
    }

    /// Frames are Rec. 709.
    static let color = VideoColor()

    /// `draw` fills a frame, or says false when it's the same as the one before. `out` must not exist; on an
    /// error, or when `cancelled` says so, what was written is removed.
    static func write(_ o: Options, sound from: Sound?, to out: URL, progress: (Double) -> Void, cancelled: () -> Bool,
                      draw: (Int, CVPixelBuffer) throws -> Bool) throws -> VideoExporter.Output {
        while !VideoExporter.turn.lock(before: Date(timeIntervalSinceNow: 0.2)) { if cancelled() { throw VideoError.cancelled } }
        defer { VideoExporter.turn.unlock() }
        do { return try StackRoom.offWorkers { try encode(o, from, to: out, progress: progress, cancelled: cancelled, draw: draw) } } catch {
            try? FileManager.default.removeItem(at: out)
            throw error
        }
    }

    private static func encode(_ o: Options, _ from: Sound?, to out: URL, progress: (Double) -> Void, cancelled: () -> Bool,
                               draw: (Int, CVPixelBuffer) throws -> Bool) throws -> VideoExporter.Output {
        let W = Int(o.size.width), H = Int(o.size.height), rate = o.frameRate, count = max(1, o.frames), end = o.start + Double(count) / rate
        let writer = try AVAssetWriter(outputURL: out, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("photon-video-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        writer.directoryForTemporaryFiles = scratch
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: o.hevc ? AVVideoCodecType.hevc : .h264, AVVideoWidthKey: W, AVVideoHeightKey: H, AVVideoColorPropertiesKey: color.properties,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: o.bitRate, AVVideoExpectedSourceFrameRateKey: max(1, rate.rounded()), AVVideoMaxKeyFrameIntervalDurationKey: 2,
                                              AVVideoProfileLevelKey: o.hevc ? "HEVC_Main_AutoLevel" : AVVideoProfileLevelH264HighAutoLevel] as [String: Any]])
        input.expectsMediaDataInRealTime = false
        input.mediaTimeScale = 90_000
        guard writer.canAdd(input) else { throw VideoError.problem("This Mac can't encode \(W) × \(H) in \(o.hevc ? "HEVC" : "H.264").") }
        writer.add(input)
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: W, kCVPixelBufferHeightKey as String: H,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](), kCVPixelBufferMetalCompatibilityKey as String: true])
        // Photon's own frames, not the writer's (see VideoBuffers)
        let buffers = try VideoBuffers(width: W, height: H, format: kCVPixelFormatType_32BGRA)

        var sound: (reader: AVAssetReader, out: AVAssetReaderAudioMixOutput, input: AVAssetWriterInput)?
        func at(_ s: Double, _ scale: CMTimeScale = 48_000) -> CMTime { CMTime(seconds: s, preferredTimescale: scale) }
        if let s = from, s.asset.duration.seconds > o.start {
            let r = try AVAssetReader(asset: s.asset)
            r.timeRange = CMTimeRange(start: at(o.start), end: at(end))
            let from = AVAssetReaderAudioMixOutput(audioTracks: s.asset.tracks(withMediaType: .audio), audioSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
                AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2])
            from.audioMix = s.mix
            from.alwaysCopiesSampleData = false
            let to = AVAssetWriterInput(mediaType: .audio, outputSettings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 256_000])
            to.expectsMediaDataInRealTime = false
            guard r.canAdd(from), writer.canAdd(to) else { throw VideoError.problem("The sound can't be written.") }
            r.add(from); writer.add(to)
            guard r.startReading() else { throw r.error ?? VideoError.problem("The sound can't be read.") }
            sound = (r, from, to)
        }

        guard writer.startWriting() else { throw writer.error ?? VideoError.problem("The new file couldn't be started.") }
        writer.startSession(atSourceTime: at(o.start, 90_000))
        var written = 0, tone = sound != nil, idle = 0, last: CVPixelBuffer?
        func stop() { sound?.reader.cancelReading(); writer.cancelWriting() }
        while written < count || tone {
            if cancelled() { stop(); throw VideoError.cancelled }
            guard writer.status == .writing else { let e = writer.error; stop(); throw e ?? VideoError.problem("The new file couldn't be written.") }
            var fed = false
            if written < count, input.isReadyForMoreMediaData {
                fed = true
                try autoreleasepool {
                    guard let next = buffers.next() else { stop(); throw VideoError.problem("There isn't enough memory for the movie's frames.") }
                    CVBufferSetAttachments(next, color.attachments, .shouldPropagate)
                    let new: Bool
                    do { new = try draw(written, next) } catch { stop(); throw error }
                    let made = new ? next : last ?? next
                    last = made
                    guard adaptor.append(made, withPresentationTime: at(o.start + Double(written) / rate, 90_000)) else {
                        let e = writer.error; stop(); throw e ?? VideoError.problem("A frame couldn't be written.")
                    }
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
                    if sound.reader.status == .failed { let e = sound.reader.error; stop(); throw e ?? VideoError.problem("The sound can't be read.") }
                    tone = false; sound.input.markAsFinished()
                }
            }
            if fed { idle = 0 } else { idle += 1; usleep(1000); if idle > 60_000 { stop(); throw VideoError.problem("The encoder stopped answering.") } }
        }
        writer.endSession(atSourceTime: at(end, 90_000))
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        done.wait()
        guard writer.status == .completed else { throw writer.error ?? VideoError.problem("The new file couldn't be finished.") }
        progress(1)
        return .init(size: o.size, duration: Double(count) / rate, frames: written)
    }
}
