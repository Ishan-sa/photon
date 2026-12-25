import AVFoundation
import CoreGraphics
import Foundation

/// Makes short clips for the tests, the in-app checks and photon-cli's own. Every frame says which
/// one it is (a strip of eight black or white squares along the top, the frame's number in binary)
/// above patches of known colours, so a frame that's one off, or a colour that's off, is seen.
public enum VideoSynth {
    public struct Options: Sendable {
        public var size = CGSize(width: 320, height: 180)
        public var frameRate = 30
        public var seconds = 2.0
        public var codec: AVVideoCodecType = .h264
        public var sound = false
        /// How a camera held sideways marks its clip: clockwise degrees to stand it up.
        public var turn = 0
        public var captureDate: Date?
        public var location: String?
        public var camera: String?
        /// Moves shapes about, for something to look at and to encode.
        public var busy = false
        /// "HDR": marked as Hybrid Log-Gamma, in 10 bits.
        public var hdr = false
        /// A key frame every so many frames.
        public var keyframes = 30
        public init() {}
    }

    /// The patches' colours (sRGB-like numbers, as they're put in the clip), left to right.
    public static let patches: [(r: Double, g: Double, b: Double)] = [(0.75, 0.75, 0.75), (0.5, 0.5, 0.5), (0.25, 0.25, 0.25), (0.7, 0.3, 0.25), (0.3, 0.6, 0.3), (0.25, 0.35, 0.7)]

    struct Failure: LocalizedError { var errorDescription: String? }

    public static func write(to url: URL, _ o: Options = Options()) throws { try StackRoom.offWorkers { try made(url, o) } }

    private static func made(_ url: URL, _ o: Options) throws {
        try? FileManager.default.removeItem(at: url)
        let type: AVFileType = switch url.pathExtension.lowercased() { case "mp4": .mp4; case "m4v": .m4v; default: .mov }
        let w = try AVAssetWriter(outputURL: url, fileType: type)
        let W = Int(o.size.width), H = Int(o.size.height)
        var settings: [String: Any] = [AVVideoCodecKey: o.hdr ? AVVideoCodecType.hevc : o.codec, AVVideoWidthKey: W, AVVideoHeightKey: H,
                                       AVVideoColorPropertiesKey: o.hdr ? [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_2020, AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_2100_HLG, AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_2020] : VideoColor().properties]
        if o.hdr {
            settings[AVVideoCompressionPropertiesKey] = [AVVideoProfileLevelKey: "HEVC_Main10_AutoLevel", AVVideoMaxKeyFrameIntervalKey: o.keyframes]
        } else if o.codec == .h264 || o.codec == .hevc {
            settings[AVVideoCompressionPropertiesKey] = [AVVideoMaxKeyFrameIntervalKey: o.keyframes, AVVideoAverageBitRateKey: max(600_000, W * H * o.frameRate / 6)]
        }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = false
        input.transform = CGAffineTransform(rotationAngle: CGFloat(o.turn) * .pi / 180)
        let pool = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: W, kCVPixelBufferHeightKey as String: H,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:]])
        w.add(input)
        let buffers = try VideoBuffers(width: W, height: H, format: kCVPixelFormatType_32BGRA)
        var sound: AVAssetWriterInput?
        if o.sound {
            let a = AVAssetWriterInput(mediaType: .audio, outputSettings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 96000])
            a.expectsMediaDataInRealTime = false
            w.add(a)
            sound = a
        }
        func item(_ id: AVMetadataIdentifier, _ v: String) -> AVMetadataItem {
            let m = AVMutableMetadataItem()
            m.identifier = id; m.value = v as NSString; m.dataType = kCMMetadataBaseDataType_UTF8 as String
            return m
        }
        var meta: [AVMetadataItem] = []
        if let d = o.captureDate {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd'T'HH:mm:ssZ"
            meta.append(item(.quickTimeMetadataCreationDate, f.string(from: d)))
        }
        if let l = o.location { meta.append(item(.quickTimeMetadataLocationISO6709, l)) }
        if let c = o.camera { meta.append(item(.quickTimeMetadataModel, c)) }
        w.metadata = meta
        guard w.startWriting() else { throw w.error ?? Failure(errorDescription: "The clip couldn't be started.") }
        w.startSession(atSourceTime: .zero)
        let frames = max(1, Int((o.seconds * Double(o.frameRate)).rounded()))
        let last = frames * 48000 / o.frameRate
        var n = 0, spoken = 0, idle = 0
        // whichever of the two the writer has room for, or it waits for the other for ever
        while n < frames || (sound != nil && spoken < last) {
            guard w.status == .writing, idle < 20_000 else { throw w.error ?? Failure(errorDescription: "The clip couldn't be written.") }
            var fed = false
            if n < frames, input.isReadyForMoreMediaData {
                try autoreleasepool {
                    guard let pb = buffers.next() else { throw Failure(errorDescription: "No memory for a frame.") }
                    draw(n, o, into: pb)
                    let tags = o.hdr ? [kCVImageBufferColorPrimariesKey: kCVImageBufferColorPrimaries_ITU_R_2020, kCVImageBufferTransferFunctionKey: kCVImageBufferTransferFunction_ITU_R_2100_HLG]
                        : [kCVImageBufferColorPrimariesKey: kCVImageBufferColorPrimaries_ITU_R_709_2, kCVImageBufferTransferFunctionKey: kCVImageBufferTransferFunction_ITU_R_709_2]
                    CVBufferSetAttachments(pb, tags as CFDictionary, .shouldPropagate)
                    guard pool.append(pb, withPresentationTime: CMTime(value: CMTimeValue(n * 600 / o.frameRate), timescale: 600)) else { throw w.error ?? Failure(errorDescription: "Frame \(n) couldn't be written.") }
                }
                n += 1; fed = true
                if n == frames { input.markAsFinished() }
            }
            if let sound, spoken < last, sound.isReadyForMoreMediaData {
                let count = min(4800, last - spoken)
                guard sound.append(try tone(from: spoken, count: count)) else { throw w.error ?? Failure(errorDescription: "The sound couldn't be written.") }
                spoken += count; fed = true
                if spoken >= last { sound.markAsFinished() }
            }
            if fed { idle = 0 } else { idle += 1; usleep(1000) }
        }
        w.endSession(atSourceTime: CMTime(value: CMTimeValue(frames * 600 / o.frameRate), timescale: 600))
        let done = DispatchSemaphore(value: 0)
        w.finishWriting { done.signal() }
        done.wait()
        guard w.status == .completed else { throw w.error ?? Failure(errorDescription: "The clip couldn't be finished.") }
    }

    /// Frame `n` as it lies in the file.
    static func draw(_ n: Int, _ o: Options, into pb: CVPixelBuffer) {
        CVPixelBufferLockBaseAddress(pb, []); defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        let W = CVPixelBufferGetWidth(pb), H = CVPixelBufferGetHeight(pb)
        guard let c = CGContext(data: CVPixelBufferGetBaseAddress(pb), width: W, height: H, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pb),
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return }
        let w = CGFloat(W), h = CGFloat(H)
        c.setFillColor(red: 0.4, green: 0.4, blue: 0.4, alpha: 1); c.fill(CGRect(x: 0, y: 0, width: w, height: h))
        // the number, most significant first, along the top (Core Graphics counts up from the bottom)
        for b in 0..<8 {
            let on: CGFloat = n >> (7 - b) & 1 == 1 ? 1 : 0
            c.setFillColor(red: on, green: on, blue: on, alpha: 1)
            c.fill(CGRect(x: w * CGFloat(b) / 8, y: h * 0.75, width: w / 8, height: h * 0.25))
        }
        for (i, p) in patches.enumerated() {
            c.setFillColor(red: p.r, green: p.g, blue: p.b, alpha: 1)
            c.fill(CGRect(x: w * CGFloat(i) / CGFloat(patches.count), y: 0, width: w / CGFloat(patches.count), height: h * 0.4))
        }
        guard o.busy else { return }
        for k in 0..<12 {
            let t = CGFloat(n) / CGFloat(o.frameRate) * (0.4 + CGFloat(k) * 0.07) + CGFloat(k)
            c.setFillColor(red: 0.5 + 0.5 * sin(CGFloat(k)), green: 0.5 + 0.5 * sin(CGFloat(k) + 2), blue: 0.5 + 0.5 * sin(CGFloat(k) + 4), alpha: 0.8)
            let r = h * 0.09
            c.fillEllipse(in: CGRect(x: w * (0.5 + 0.45 * sin(t)) - r, y: h * (0.57 + 0.08 * cos(t * 1.3)) - r, width: 2 * r, height: 2 * r))
        }
    }

    /// The number of a frame, read back from its picture (any size, upright as filmed); nil when it can't be told.
    public static func number(of cg: CGImage) -> Int? {
        guard let px = pixels(cg) else { return nil }
        var n = 0
        for b in 0..<8 {
            let v = px((CGFloat(b) + 0.5) / 8, 0.125)
            let l = (v.r + v.g + v.b) / 3
            guard l < 0.35 || l > 0.65 else { return nil }
            n = n << 1 | (l > 0.5 ? 1 : 0)
        }
        return n
    }

    /// A patch's colour in a picture of the clip, 0…1 in sRGB.
    public static func patch(_ i: Int, of cg: CGImage) -> (r: Double, g: Double, b: Double)? {
        pixels(cg).map { $0((CGFloat(i) + 0.5) / CGFloat(patches.count), 0.8) }
    }

    /// Reads a picture's pixels at a place given in fractions from the top left, in sRGB.
    static func pixels(_ cg: CGImage) -> ((CGFloat, CGFloat) -> (r: Double, g: Double, b: Double))? {
        let W = cg.width, H = cg.height
        var px = [UInt8](repeating: 0, count: W * H * 4)
        guard let c = CGContext(data: &px, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        c.draw(cg, in: CGRect(x: 0, y: 0, width: W, height: H))
        let copy = px
        return { x, y in
            let i = (min(H - 1, max(0, Int(y * CGFloat(H)))) * W + min(W - 1, max(0, Int(x * CGFloat(W))))) * 4
            return (Double(copy[i]) / 255, Double(copy[i + 1]) / 255, Double(copy[i + 2]) / 255)
        }
    }

    /// A tenth of a second of a quiet tone.
    private static func tone(from start: Int, count: Int) throws -> CMSampleBuffer {
        var d = AudioStreamBasicDescription(mSampleRate: 48000, mFormatID: kAudioFormatLinearPCM, mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
                                            mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: 2, mBitsPerChannel: 16, mReserved: 0)
        var f: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: &d, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &f)
        var samples = [Int16](repeating: 0, count: count * 2)
        for i in 0..<count { let v = Int16(3000 * sin(Double(start + i) * 2 * .pi * 440 / 48000)); samples[2 * i] = v; samples[2 * i + 1] = v }
        var block: CMBlockBuffer?
        CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: count * 4, blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: count * 4, flags: 0, blockBufferOut: &block)
        guard let block, let f else { throw Failure(errorDescription: "No memory for the sound.") }
        CMBlockBufferReplaceDataBytes(with: samples, blockBuffer: block, offsetIntoDestination: 0, dataLength: count * 4)
        var s: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block, formatDescription: f, sampleCount: count,
                                                             presentationTimeStamp: CMTime(value: CMTimeValue(start), timescale: 48000), packetDescriptions: nil, sampleBufferOut: &s)
        guard let s else { throw Failure(errorDescription: "The sound couldn't be made.") }
        return s
    }
}
