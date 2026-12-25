import AVFoundation
import CoreImage
import Foundation

/// The Export dialog's Video section.
public struct VideoExportOptions: Codable, Equatable, Sendable {
    public enum Format: String, Codable, CaseIterable, Sendable {
        case h264, hevc, original
        public var label: String { switch self { case .h264: "H.264"; case .hevc: "HEVC"; case .original: "Original, unedited file" } }
    }
    public enum Quality: String, Codable, CaseIterable, Sendable {
        case max, high, medium, low
        public var label: String { rawValue.capitalized }
        /// What the dialog says under the menu.
        public var note: String {
            switch self {
            case .max: "As close to the source as possible."
            case .high: "Full HD at most, for the web and for television."
            case .medium: "720p at most, for sharing online and for tablets."
            case .low: "Small, for phones and slow connections."
            }
        }
        /// The largest frame (long and short edge) and bits a second in H.264; nil: the clip's own.
        var most: (long: CGFloat, short: CGFloat, bits: Double)? {
            switch self { case .max: nil; case .high: (1920, 1080, 22e6); case .medium: (1280, 720, 8e6); case .low: (480, 270, 1e6) }
        }
    }

    /// Include Video Files.
    public var include = true
    public var format: Format = .h264
    public var quality: Quality = .max
    public init(include: Bool = true, format: Format = .h264, quality: Quality = .max) { self.include = include; self.format = format; self.quality = quality }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func get<T: Decodable>(_ k: CodingKeys, _ d: T) -> T { ((try? c.decodeIfPresent(T.self, forKey: k)) ?? nil) ?? d }
        include = get(.include, true); format = get(.format, .h264); quality = get(.quality, .max)
    }

    /// A clip's exported file ends in this.
    public func fileExtension(for clip: URL) -> String { format == .original ? clip.pathExtension.lowercased() : "mp4" }

    /// What comes out of a clip: its size, frame rate and about how many bits a second.
    public struct Target: Equatable, Sendable {
        public var size: CGSize
        public var frameRate: Double
        public var bitRate: Double
        /// "1920 × 1080, 29.97 fps, 22 Mbps".
        public var label: String { VideoExportOptions.describe(size: size, frameRate: frameRate, bitRate: bitRate) }
    }

    public func target(for i: VideoInfo) -> Target {
        guard format != .original else { return Target(size: i.size, frameRate: i.frameRate, bitRate: i.bitRate) }
        let long = max(i.size.width, i.size.height), short = min(i.size.width, i.size.height)
        let k = quality.most.map { min(1, $0.long / max(1, long), $0.short / max(1, short)) } ?? 1
        // H.264 and HEVC store colour for squares of four pixels: even sizes only
        func even(_ v: CGFloat) -> CGFloat { max(2, (v * k / 2).rounded() * 2) }
        let size = CGSize(width: even(i.size.width), height: even(i.size.height))
        let rate = i.frameRate > 0 ? i.frameRate : 30
        // a small or slow clip needs no more than its pixels can use
        let useful = Double(size.width * size.height) * rate * 0.35
        var bits = quality.most.map { min($0.bits, useful) } ?? max(useful, i.bitRate * 1.1)
        if format == .hevc { bits *= 0.6 }
        return Target(size: size, frameRate: i.frameRate, bitRate: min(max(bits, 200_000), 240e6))
    }

    public static func describe(size: CGSize, frameRate: Double, bitRate: Double) -> String {
        var i = VideoInfo(); i.size = size; i.frameRate = frameRate
        let mb = bitRate / 1e6
        return [i.sizeLabel, i.frameRateLabel, bitRate > 0 ? (mb >= 10 ? "\(Int(mb.rounded())) Mbps" : String(format: "%.1f Mbps", mb)) : ""].filter { !$0.isEmpty }.joined(separator: ", ")
    }
}

extension ExportOptions {
    /// The Video section; not written while it's at its defaults, so older presets stay as they were.
    public var video: VideoExportOptions {
        get { videoOptions ?? VideoExportOptions() }
        set { videoOptions = newValue == VideoExportOptions() ? nil : newValue }
    }

    /// The extension `item` gets: a clip's is the Video section's.
    public func fileExtension(for item: PhotoItem) -> String {
        guard item.isVideo else { return fileExtension }
        let e = video.fileExtension(for: item.master)
        return uppercaseExtension ? e.uppercased() : e
    }
}

/// Writes a clip with its settings and trim to a new file.
public enum VideoExporter {
    static let context = CIContext(options: [.cacheIntermediates: false, .workingFormat: CIFormat.RGBAh, .name: "video export"])
    /// One at a time: each has the encoder and the GPU to itself, and memory for one clip's frames.
    static let turn = NSLock()

    private static let state = NSLock()
    nonisolated(unsafe) private static var now: (name: String, done: Double)?
    /// The clip being written and how far it is, from 0 to 1, for a progress line.
    public static var current: (name: String, done: Double)? { state.withLock { now } }

    public struct Output: Sendable { public var size: CGSize; public var duration: Double; public var frames: Int }

    /// What goes along about the recording; nil: all the clip's file says.
    public struct Facts: Sendable {
        public var captureDate: Date?, location: GPSLocation?
        public init(captureDate: Date? = nil, location: GPSLocation? = nil) { self.captureDate = captureDate; self.location = location }
        init(_ i: VideoInfo) { self.init(captureDate: i.captureDate, location: i.location) }
    }

    /// The clip to `out`, which must not exist. `progress` goes from 0 to 1. On an error, or when
    /// `cancelled` says so, what was written is removed.
    public static func write(_ clip: URL, _ settings: EditSettings, _ o: VideoExportOptions, to out: URL, facts: Facts? = nil,
                             progress: (Double) -> Void = { _ in }, cancelled: () -> Bool = { false }) throws -> Output {
        let a = VideoAsset(clip)
        if o.format == .original {
            // the file as it is, also one macOS has no decoder for
            guard FileManager.default.fileExists(atPath: clip.path) else { throw VideoError.problem(a.info.problem ?? "It isn't there any more.") }
            try FileManager.default.copyItem(at: clip, to: out)
            FileHygiene.dropAppleDouble(for: out)
            progress(1)
            return Output(size: a.info.size, duration: a.info.duration, frames: 0)
        }
        if let p = a.info.problem { throw VideoError.problem(p) }
        while !turn.lock(before: Date(timeIntervalSinceNow: 0.2)) { if cancelled() { throw VideoError.cancelled } }
        state.withLock { now = (clip.lastPathComponent, 0) }
        defer { state.withLock { now = nil }; turn.unlock() }
        do {
            return try StackRoom.offWorkers {
                try encode(a, settings.forVideo, o, to: out, facts: facts ?? Facts(a.info), progress: { p in state.withLock { now?.done = p }; progress(p) }, cancelled: cancelled)
            }
        } catch {
            try? FileManager.default.removeItem(at: out)
            throw error
        }
    }

    private static func encode(_ a: VideoAsset, _ e: EditSettings, _ o: VideoExportOptions, to out: URL, facts: Facts,
                               progress: (Double) -> Void, cancelled: () -> Bool) throws -> Output {
        let name = a.url.lastPathComponent, info = a.info
        guard let track = a.video else { throw VideoError.problem("\(name) has no picture.") }
        let target = o.target(for: info), kept = e.clip.range(duration: info.duration)
        let start = CMTime(seconds: kept.lowerBound, preferredTimescale: 90_000), end = CMTime(seconds: kept.upperBound, preferredTimescale: 90_000)
        let range = e.clip.isTrimmed ? CMTimeRange(start: start, end: end) : CMTimeRange(start: .zero, duration: .positiveInfinity)

        let reader = try AVAssetReader(asset: a.asset)
        reader.timeRange = range
        let deep = a.deep && o.format == .hevc
        let frames = AVAssetReaderTrackOutput(track: track, outputSettings: VideoFrames.output(a.color, deep: a.deep))
        frames.alwaysCopiesSampleData = false
        guard reader.canAdd(frames) else { throw VideoError.problem("macOS can't read the pictures in \(name).") }
        reader.add(frames)

        let writer = try AVAssetWriter(outputURL: out, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true
        // (putting the index first takes a second file, which would sit in the person's folder)
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("photon-video-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        writer.directoryForTemporaryFiles = scratch
        let W = Int(target.size.width), H = Int(target.size.height)
        var compression: [String: Any] = [AVVideoAverageBitRateKey: target.bitRate, AVVideoExpectedSourceFrameRateKey: max(1, target.frameRate.rounded()),
                                          AVVideoMaxKeyFrameIntervalDurationKey: 2]
        if o.format == .hevc { compression[AVVideoProfileLevelKey] = deep ? "HEVC_Main10_AutoLevel" : "HEVC_Main_AutoLevel" } else { compression[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel }
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: o.format == .hevc ? AVVideoCodecType.hevc : .h264, AVVideoWidthKey: W, AVVideoHeightKey: H,
            AVVideoColorPropertiesKey: a.color.properties, AVVideoCompressionPropertiesKey: compression])
        video.expectsMediaDataInRealTime = false
        video.mediaTimeScale = 90_000
        guard writer.canAdd(video) else { throw VideoError.problem("This Mac can't encode \(W) × \(H) in \(o.format.label).") }
        writer.add(video)
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: deep ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: W, kCVPixelBufferHeightKey as String: H,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](), kCVPixelBufferMetalCompatibilityKey as String: true])

        let buffers = try VideoBuffers(width: W, height: H, format: deep ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_32BGRA)

        // the sound: as it is when an MP4 can hold it, else encoded again
        var sound: (out: AVAssetReaderTrackOutput, input: AVAssetWriterInput)?
        if let t = a.audio, let f = (t.value(forKey: "formatDescriptions") as? [Any])?.first.map({ $0 as! CMFormatDescription }) {
            let same = CMFormatDescriptionGetMediaSubType(f) == kAudioFormatMPEG4AAC
            let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(f)?.pointee
            let channels = min(2, max(1, Int(asbd?.mChannelsPerFrame ?? 2)))
            let rate = [44100.0, 48000].min { abs($0 - (asbd?.mSampleRate ?? 48000)) < abs($1 - (asbd?.mSampleRate ?? 48000)) }!
            let from = AVAssetReaderTrackOutput(track: t, outputSettings: same ? nil : [AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
                                                                                        AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false, AVSampleRateKey: rate, AVNumberOfChannelsKey: channels])
            from.alwaysCopiesSampleData = false
            let to = AVAssetWriterInput(mediaType: .audio, outputSettings: same ? nil : [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate, AVNumberOfChannelsKey: channels,
                                                                                         AVEncoderBitRateKey: 128_000 * channels], sourceFormatHint: same ? f : nil)
            to.expectsMediaDataInRealTime = false
            if reader.canAdd(from), writer.canAdd(to) { reader.add(from); writer.add(to); sound = (from, to) }
        }
        writer.metadata = metadata(facts)

        guard reader.startReading() else { throw VideoError.problem(reader.error?.localizedDescription ?? "macOS can't read \(name).") }
        guard writer.startWriting() else { throw VideoError.problem(writer.error?.localizedDescription ?? "The new file couldn't be started.") }
        writer.startSession(atSourceTime: range.start)
        let space = a.color.space, bounds = CGRect(x: 0, y: 0, width: W, height: H)
        let long = max(target.size.width, target.size.height), length = max(0.001, kept.upperBound - kept.lowerBound)
        var written = 0, last = range.start, picture = true, tone = sound != nil, idle = 0
        func stop() { reader.cancelReading(); writer.cancelWriting() }
        while picture || tone {
            if cancelled() { stop(); throw VideoError.cancelled }
            guard writer.status == .writing else { let e = writer.error; stop(); throw e ?? VideoError.problem("The new file couldn't be written.") }
            var fed = false
            if picture, video.isReadyForMoreMediaData {
                fed = true
                try autoreleasepool {
                    guard let s = frames.copyNextSampleBuffer() else { picture = false; video.markAsFinished(); return }
                    guard let pb = CMSampleBufferGetImageBuffer(s) else { return }
                    let at = CMSampleBufferGetPresentationTimeStamp(s)
                    guard let made = buffers.next() else { stop(); throw VideoError.problem("There isn't enough memory for the clip's frames.") }
                    CVBufferSetAttachments(made, a.color.attachments, .shouldPropagate)
                    var img = Pipeline.render(SourceImage(frame: VideoFrames.UprightFrame.picture(pb, a), of: a.url), e, maxDimension: long)
                    if img.extent.size != bounds.size { img = img.transformed(by: CGAffineTransform(scaleX: bounds.width / img.extent.width, y: bounds.height / img.extent.height)) }
                    context.render(img, to: made, bounds: bounds, colorSpace: space)
                    if written > 0, at <= last { return }                       // two frames at one time: a writer takes one
                    guard adaptor.append(made, withPresentationTime: max(at, range.start)) else { let e = writer.error; stop(); throw e ?? VideoError.problem("A frame couldn't be written.") }
                    written += 1; last = at
                    if written % 5 == 0 { progress(min(0.99, max(0, (at - range.start).seconds / length))) }
                }
            }
            if tone, let sound, sound.input.isReadyForMoreMediaData {
                fed = true
                if let s = sound.out.copyNextSampleBuffer() {
                    if CMSampleBufferGetNumSamples(s) > 0, !sound.input.append(s) { let e = writer.error; stop(); throw e ?? VideoError.problem("The sound couldn't be written.") }
                } else { tone = false; sound.input.markAsFinished() }
            }
            if fed { idle = 0 } else { idle += 1; usleep(1000); if idle > 60_000 { stop(); throw VideoError.problem("The encoder stopped answering.") } }
        }
        if reader.status == .failed { let e = reader.error; writer.cancelWriting(); throw e ?? VideoError.problem("\(name) is damaged part of the way through.") }
        guard written > 0 else { writer.cancelWriting(); throw VideoError.problem("macOS can't read the pictures in \(name).") }
        writer.endSession(atSourceTime: e.clip.isTrimmed ? range.end : max(last, CMTime(seconds: info.duration, preferredTimescale: 90_000)))
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        done.wait()
        guard writer.status == .completed else { throw writer.error ?? VideoError.problem("The new file couldn't be finished.") }
        progress(1)
        return Output(size: target.size, duration: length, frames: written)
    }

    /// When and where it was recorded, for the new file. (An MP4 keeps these two of QuickTime's; it has
    /// no place AVFoundation writes for the camera.)
    static func metadata(_ facts: Facts) -> [AVMetadataItem] {
        func item(_ id: AVMetadataIdentifier, _ v: String) -> AVMetadataItem {
            let m = AVMutableMetadataItem()
            m.identifier = id; m.value = v as NSString; m.dataType = kCMMetadataBaseDataType_UTF8 as String
            return m
        }
        var out: [AVMetadataItem] = []
        if let d = facts.captureDate {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd'T'HH:mm:ssZ"
            let s = f.string(from: d)
            out += [item(.isoUserDataDate, s), item(.iTunesMetadataReleaseDate, s)]
        }
        if let l = facts.location {
            let s = String(format: "%+08.4f%+09.4f", l.latitude, l.longitude) + (l.altitude.map { String(format: "%+.1f", $0) } ?? "") + "/"
            out.append(item(.identifier3GPUserDataLocation, s))
        }
        return out
    }
}

/// Frames to draw into for a writer. Photon's own, not the ones the writer offers: those go the moment
/// the encoder gives up (it does on a busy Mac), also while one is being taken, and that's a crash.
final class VideoBuffers {
    private let pool: CVPixelBufferPool

    init(width: Int, height: Int, format: OSType) throws {
        var p: CVPixelBufferPool?
        CVPixelBufferPoolCreate(nil, nil, [
            kCVPixelBufferPixelFormatTypeKey: format, kCVPixelBufferWidthKey: width, kCVPixelBufferHeightKey: height,
            kCVPixelBufferIOSurfacePropertiesKey: [String: Any](), kCVPixelBufferMetalCompatibilityKey: true] as [CFString: Any] as CFDictionary, &p)
        guard let p else { throw VideoError.problem("There isn't enough memory for the clip's frames.") }
        pool = p
    }

    func next() -> CVPixelBuffer? {
        var b: CVPixelBuffer?
        return CVPixelBufferPoolCreatePixelBuffer(nil, pool, &b) == kCVReturnSuccess ? b : nil
    }
}

extension VideoColor {
    var attachments: CFDictionary {
        [kCVImageBufferColorPrimariesKey: primaries, kCVImageBufferTransferFunctionKey: transfer, kCVImageBufferYCbCrMatrixKey: matrix] as CFDictionary
    }
}

extension Exporter {
    /// A clip for `run`: written under a temporary name beside where it goes, then given its own.
    func exportClip(_ job: ExportJob, name: String, to folder: URL, existing: Existing, cancelled: () -> Bool, progress: (Double) -> Void = { _ in }) -> ExportResult {
        var result = ExportResult(name: name)
        var out = folder.appendingPathComponent(name)
        guard options.video.include else { result.error = "Left out: Include Video Files is off."; return result }
        if FileManager.default.fileExists(atPath: out.path) {
            if existing == .skip { result.error = "Skipped: a file with this name is already there."; return result }
            if existing == .rename {
                var used = ExportNaming.taken(in: folder)
                result.name = ExportNaming.free(out.deletingPathExtension().lastPathComponent, ext: out.pathExtension, used: &used)
                out = folder.appendingPathComponent(result.name)
            }
        }
        let own = Sidecar.metadata(for: job.item.id)
        let place = PhotoLocation.shown(job.item, own: own?.location)
        let hidden = options.stripLocation || place.map { privacy.hides($0.location) } ?? false
        let file = VideoInfo.read(job.item.master)
        if options.video.format == .original, hidden, file.location != nil {
            result.error = "Its file has a location in it, which Original, unedited file keeps. Choose H.264 or HEVC, or let the location go along."
            return result
        }
        let facts = VideoExporter.Facts(captureDate: options.metadata == .all || options.metadata == .allExceptCamera ? file.captureDate : nil,
                                        location: hidden || options.metadata == .copyrightOnly || options.metadata == .copyrightAndContact ? nil : place?.location)
        do {
            try SafeFiles.checkOutput(out, madeFrom: [job.item.master])
            var made: VideoExporter.Output?
            try SafeFiles.replacing(out) {
                made = try VideoExporter.write(job.item.master, job.settings, options.video, to: $0, facts: facts, progress: progress, cancelled: cancelled)
            }
            FileHygiene.dropAppleDouble(for: out)
            result.size = made?.size ?? .zero
            result.bytes = ((try? FileManager.default.attributesOfItem(atPath: out.path))?[.size] as? NSNumber)?.intValue ?? 0
        } catch { result.error = error.localizedDescription }
        return result
    }
}
