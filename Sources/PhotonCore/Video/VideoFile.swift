import AVFoundation
import CoreImage
import CoreLocation
import Foundation

extension PhotoScanner {
    /// The clips Photon lists next to photos. Whether one opens depends on what's in it: AVFoundation
    /// reads H.264, HEVC and ProRes in all of these, and says so when it can't (`VideoInfo.problem`).
    public static let videoExtensions: Set<String> = ["mov", "mp4", "m4v", "avi", "mts", "m2ts"]

    public static func isVideo(_ url: URL) -> Bool { videoExtensions.contains(url.pathExtension.lowercased()) }
    /// Whether Photon lists files of this extension (lower case) at all.
    public static func lists(_ ext: String) -> Bool { rasterExtensions.contains(ext) || rawExtensions.contains(ext) || videoExtensions.contains(ext) || layeredExtensions.contains(ext) }
}

extension PhotoItem {
    /// A clip rather than a photo. (Of its file: a virtual copy of a clip is one too.)
    public var isVideo: Bool { PhotoScanner.isVideo(master) }
}

/// What a clip's file says about itself: the Metadata panel, the duration badge, the Export dialog.
public struct VideoInfo: Equatable, Sendable {
    /// In seconds.
    public var duration: Double = 0
    /// Upright, in square pixels.
    public var size: CGSize = .zero
    public var frameRate: Double = 0
    /// "H.264", "HEVC", "Apple ProRes 422"…
    public var codec: String?
    /// "AAC, 48 kHz, stereo"; nil for a silent clip.
    public var audio: String?
    /// When it was recorded, as the camera wrote it.
    public var captureDate: Date?
    public var location: GPSLocation?
    public var camera: String?
    /// Bits a second, picture and sound.
    public var bitRate: Double = 0
    /// High dynamic range (HLG or PQ): Photon shows and exports it in standard range.
    public var isHDR = false
    /// Why it can't be shown, in words for the person; nil when it can.
    public var problem: String?

    public init() {}

    public var isPlayable: Bool { problem == nil }

    /// Reads it from the file, without decoding a frame. Never throws: `problem` says what's wrong.
    public static func read(_ url: URL) -> VideoInfo { VideoAsset(url).info }

    // MARK: In words

    /// "0:07", "12:30", "1:02:03": the badge on a thumbnail.
    public static func clock(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "0:00" }
        let s = Int(min(seconds, 359_999).rounded())
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }

    /// "0:07.12": minutes, seconds and the frame in that second, for the player's readout.
    public static func clock(_ seconds: Double, frameRate: Double) -> String {
        let fps = frameRate > 0 ? frameRate : 30
        let t = seconds.isFinite ? max(0, seconds) : 0
        // the frame it's on (a time a hair before a frame's start is that frame)
        let whole = Int(t + 0.0005), frame = min(Int(ceil(fps)) - 1, max(0, Int((t - Double(whole) + 0.0005) * fps)))
        return (whole >= 3600 ? String(format: "%d:%02d:%02d", whole / 3600, whole / 60 % 60, whole % 60) : String(format: "%d:%02d", whole / 60, whole % 60))
            + String(format: ".%02d", frame)
    }

    /// "23.976 fps", "25 fps".
    public var frameRateLabel: String {
        guard frameRate > 0 else { return "" }
        return (frameRate.formatted(.number.precision(.fractionLength(0...(abs(frameRate - frameRate.rounded()) < 0.02 ? 0 : 3))).locale(Locale(identifier: "en_US_POSIX")))) + " fps"
    }
    public var sizeLabel: String { "\(Int(size.width)) × \(Int(size.height))" }
}

/// A clip opened for reading: its tracks, how its picture lies, and the colours it's in.
///
/// Everything is read through key-value coding: the accessors that wait are marked as deprecated for
/// Swift, whose replacements can only be awaited, and these are called on worker threads that a
/// decoder must not have to wait for (a wait on Swift's own small pool of threads could last forever).
final class VideoAsset: @unchecked Sendable {
    let url: URL
    let asset: AVURLAsset
    let video: AVAssetTrack?
    let audio: AVAssetTrack?
    let info: VideoInfo
    /// How the picture is turned to stand upright.
    let orientation: CGImagePropertyOrientation
    /// As the frames lie in the file, in square pixels.
    let naturalSize: CGSize
    let color: VideoColor
    /// More than 8 bits a channel.
    let deep: Bool

    init(_ url: URL) {
        self.url = url
        asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: false])
        var i = VideoInfo()
        let tracks = StackRoom.offWorkers { [asset] in (asset.value(forKey: "tracks") as? [AVAssetTrack]) ?? [] }
        // a cover picture or a second angle isn't the clip: the first one that's on
        let v = tracks.first { $0.mediaType == .video && (($0.value(forKey: "enabled") as? Bool) ?? true) } ?? tracks.first { $0.mediaType == .video }
        let a = tracks.first { $0.mediaType == .audio && (($0.value(forKey: "enabled") as? Bool) ?? true) }
        video = v; audio = a
        let format = v.flatMap { ($0.value(forKey: "formatDescriptions") as? [Any])?.first }.map { $0 as! CMFormatDescription }
        let natural = (v?.value(forKey: "naturalSize") as? NSValue)?.sizeValue ?? .zero
        naturalSize = CGSize(width: abs(natural.width).rounded(), height: abs(natural.height).rounded())
        let t = (v?.value(forKey: "preferredTransform") as? NSValue).map(Self.transform) ?? .identity
        orientation = Self.orientation(t)
        let turned = orientation.rawValue >= 5
        i.size = turned ? CGSize(width: naturalSize.height, height: naturalSize.width) : naturalSize
        let d = (asset.value(forKey: "duration") as? NSValue)?.timeValue ?? .zero
        i.duration = d.isNumeric && d.seconds.isFinite ? max(0, d.seconds) : 0
        if let r = v?.value(forKey: "nominalFrameRate") as? NSNumber, r.doubleValue.isFinite, r.doubleValue > 0 { i.frameRate = r.doubleValue }
        for t in [v, a] { if let r = t?.value(forKey: "estimatedDataRate") as? NSNumber, r.doubleValue.isFinite { i.bitRate += max(0, r.doubleValue) } }
        i.codec = format.map { Self.codecName(CMFormatDescriptionGetMediaSubType($0)) }
        i.audio = a.flatMap { ($0.value(forKey: "formatDescriptions") as? [Any])?.first }.map { Self.audioName($0 as! CMFormatDescription) }
        color = VideoColor(format)
        i.isHDR = color.sourceIsHDR
        let ext = format.flatMap { CMFormatDescriptionGetExtensions($0) as? [CFString: Any] } ?? [:]
        deep = (ext[kCMFormatDescriptionExtension_BitsPerComponent] as? Int ?? 8) > 8 || color.sourceIsHDR
        Self.metadata(asset, into: &i)
        if !FileManager.default.fileExists(atPath: url.path) {
            i.problem = "\(url.lastPathComponent) isn't there any more."
        } else if v == nil || i.size.width < 1 || i.size.height < 1 || i.size.width > 16384 || i.size.height > 16384 {
            i.problem = a != nil ? "\(url.lastPathComponent) has sound but no picture that macOS can read."
                : "macOS can't read \(url.lastPathComponent): it is damaged, or in a format (\(url.pathExtension.uppercased())) it has no decoder for."
        } else if i.duration <= 0 {
            i.problem = "\(url.lastPathComponent) is empty: it has no frames."
        } else if (v?.value(forKey: "decodable") as? Bool) == false || (v?.value(forKey: "playable") as? Bool) == false {
            i.problem = "macOS has no decoder for \(url.lastPathComponent) (\(i.codec ?? "an unknown format"))."
        }
        info = i
    }

    private static func transform(_ v: NSValue) -> CGAffineTransform {
        var t = CGAffineTransform.identity
        guard String(cString: v.objCType).hasPrefix("{CGAffineTransform") else { return t }
        v.getValue(&t, size: MemoryLayout<CGAffineTransform>.size)
        return t
    }

    /// The quarter turn (and mirroring) nearest to a track's transform, which is measured downwards.
    static func orientation(_ t: CGAffineTransform) -> CGImagePropertyOrientation {
        func s(_ v: CGFloat) -> Int { abs(v) < 0.5 ? 0 : v > 0 ? 1 : -1 }
        switch (s(t.a), s(t.b), s(t.c), s(t.d)) {
        case (0, 1, -1, 0): return .right
        case (-1, 0, 0, -1): return .down
        case (0, -1, 1, 0): return .left
        case (-1, 0, 0, 1): return .upMirrored
        case (1, 0, 0, -1): return .downMirrored
        case (0, 1, 1, 0): return .leftMirrored
        case (0, -1, -1, 0): return .rightMirrored
        default: return .up
        }
    }

    static func codecName(_ c: FourCharCode) -> String {
        switch c {
        case kCMVideoCodecType_H264, FourCharCode("avc3"): "H.264"
        case kCMVideoCodecType_HEVC, FourCharCode("hev1"), kCMVideoCodecType_HEVCWithAlpha, kCMVideoCodecType_DolbyVisionHEVC: "HEVC"
        case kCMVideoCodecType_AppleProRes422: "Apple ProRes 422"
        case kCMVideoCodecType_AppleProRes422HQ: "Apple ProRes 422 HQ"
        case kCMVideoCodecType_AppleProRes422LT: "Apple ProRes 422 LT"
        case kCMVideoCodecType_AppleProRes422Proxy: "Apple ProRes 422 Proxy"
        case kCMVideoCodecType_AppleProRes4444: "Apple ProRes 4444"
        case kCMVideoCodecType_AppleProRes4444XQ: "Apple ProRes 4444 XQ"
        case kCMVideoCodecType_JPEG, FourCharCode("mjpg"), FourCharCode("MJPG"): "Motion JPEG"
        case kCMVideoCodecType_MPEG4Video: "MPEG-4"
        case kCMVideoCodecType_MPEG2Video: "MPEG-2"
        case kCMVideoCodecType_AV1: "AV1"
        case kCMVideoCodecType_VP9: "VP9"
        default: name(of: c)
        }
    }

    /// Four letters when they are letters, so a damaged file puts nothing odd in the panel.
    private static func name(of c: FourCharCode) -> String {
        let b = [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: c >> UInt32($0)) }
        guard b.allSatisfy({ $0 >= 32 && $0 < 127 }) else { return "Unknown" }
        return String(decoding: b, as: UTF8.self).trimmingCharacters(in: .whitespaces)
    }

    static func audioName(_ f: CMFormatDescription) -> String {
        let codec: String
        switch CMFormatDescriptionGetMediaSubType(f) {
        case kAudioFormatMPEG4AAC, kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_LD, kAudioFormatMPEG4AAC_ELD: codec = "AAC"
        case kAudioFormatLinearPCM: codec = "Linear PCM"
        case kAudioFormatAppleLossless: codec = "Apple Lossless"
        case kAudioFormatAC3: codec = "AC-3"
        case kAudioFormatEnhancedAC3: codec = "E-AC-3"
        case kAudioFormatMPEGLayer3: codec = "MP3"
        case kAudioFormatOpus: codec = "Opus"
        case let c: codec = name(of: c)
        }
        guard let d = CMAudioFormatDescriptionGetStreamBasicDescription(f)?.pointee, d.mSampleRate > 0 else { return codec }
        let khz = d.mSampleRate / 1000
        let channels = switch d.mChannelsPerFrame { case 1: "mono"; case 2: "stereo"; case let n: "\(n) channels" }
        return "\(codec), \(khz == khz.rounded() ? "\(Int(khz))" : String(format: "%.1f", khz)) kHz, \(channels)"
    }

    /// The date, place and camera it was recorded with: QuickTime's keys first, which carry the time zone.
    private static func metadata(_ asset: AVAsset, into i: inout VideoInfo) {
        let items = (asset.value(forKey: "metadata") as? [AVMetadataItem]) ?? []
        func string(_ ids: [AVMetadataIdentifier]) -> String? {
            for id in ids {
                if let m = items.first(where: { $0.identifier == id }), let s = (m.value(forKey: "value") as? String) ?? (m.value(forKey: "stringValue") as? String) {
                    let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !t.isEmpty { return t }
                }
            }
            return nil
        }
        if let s = string([.quickTimeMetadataCreationDate, .commonIdentifierCreationDate, .quickTimeUserDataCreationDate, .isoUserDataDate, .iTunesMetadataReleaseDate]) { i.captureDate = date(s) }
        if i.captureDate == nil, let c = asset.value(forKey: "creationDate") as? AVMetadataItem { i.captureDate = (c.value(forKey: "dateValue") as? Date) ?? (c.value(forKey: "stringValue") as? String).flatMap(date) }
        // a camera whose clock was never set writes 1904 or 1970
        if let d = i.captureDate, d.timeIntervalSince1970 < 86400 * 366 { i.captureDate = nil }
        let make = string([.quickTimeMetadataMake, .commonIdentifierMake, .quickTimeUserDataMake]), model = string([.quickTimeMetadataModel, .commonIdentifierModel, .quickTimeUserDataModel])
        i.camera = model.map { m in make.map { m.lowercased().hasPrefix($0.lowercased()) ? m : "\($0) \(m)" } ?? m } ?? make
        if let s = string([.quickTimeMetadataLocationISO6709, .commonIdentifierLocation, .quickTimeUserDataLocationISO6709, .identifier3GPUserDataLocation]) { i.location = location(s) }
    }

    /// "2024-05-01T18:30:12+0200", with or without a colon in the zone, or without a zone.
    static func date(_ s: String) -> Date? {
        for f in ["yyyy-MM-dd'T'HH:mm:ssZZZZZ", "yyyy-MM-dd'T'HH:mm:ssZ", "yyyy-MM-dd'T'HH:mm:ss.SSSZ", "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd"] {
            let d = DateFormatter()
            d.locale = Locale(identifier: "en_US_POSIX"); d.dateFormat = f
            if let x = d.date(from: s) { return x }
        }
        return nil
    }

    /// "+48.8577+002.295+035/" (ISO 6709).
    static func location(_ s: String) -> GPSLocation? {
        guard let form = try? Regex<Substring>("[+-][0-9]+(?:\\.[0-9]+)?") else { return nil }
        let n = s.matches(of: form).compactMap { Double($0.output) }
        guard n.count >= 2, abs(n[0]) <= 90, abs(n[1]) <= 180, n[0] != 0 || n[1] != 0 else { return nil }
        return GPSLocation(latitude: n[0], longitude: n[1], altitude: n.count > 2 ? n[2] : nil)
    }
}

extension FourCharCode {
    init(_ s: StaticString) { self = s.withUTF8Buffer { $0.prefix(4).reduce(0) { $0 << 8 | FourCharCode($1) } } }
}

/// The colours a clip's frames are read in and written back with: the clip's own when it's in
/// standard range; high dynamic range (HLG, PQ) comes down to Rec. 709, so that a photo's settings
/// mean the same on it.
struct VideoColor: Equatable, Sendable {
    var primaries = AVVideoColorPrimaries_ITU_R_709_2
    var transfer = AVVideoTransferFunction_ITU_R_709_2
    var matrix = AVVideoYCbCrMatrix_ITU_R_709_2
    var sourceIsHDR = false

    init() {}
    init(_ f: CMFormatDescription?) {
        guard let e = f.flatMap({ CMFormatDescriptionGetExtensions($0) as? [CFString: Any] }) else { return }
        let p = e[kCMFormatDescriptionExtension_ColorPrimaries] as? String, t = e[kCMFormatDescriptionExtension_TransferFunction] as? String
        let m = e[kCMFormatDescriptionExtension_YCbCrMatrix] as? String
        if t == kCVImageBufferTransferFunction_ITU_R_2100_HLG as String || t == kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String { sourceIsHDR = true; return }
        // (a clip in Rec. 2020 without HDR is rare; it comes down to 709 too)
        guard let p, [AVVideoColorPrimaries_ITU_R_709_2, AVVideoColorPrimaries_SMPTE_C, AVVideoColorPrimaries_P3_D65, AVVideoColorPrimaries_EBU_3213].contains(p) else { return }
        primaries = p
        if let m, [AVVideoYCbCrMatrix_ITU_R_709_2, AVVideoYCbCrMatrix_ITU_R_601_4].contains(m) { matrix = m }
    }

    /// Wider than sRGB, whose primaries are Rec. 709's.
    var isWide: Bool { primaries == AVVideoColorPrimaries_P3_D65 }

    var properties: [String: String] {
        [AVVideoColorPrimariesKey: primaries, AVVideoTransferFunctionKey: transfer, AVVideoYCbCrMatrixKey: matrix]
    }

    /// Core Image's name for them.
    var space: CGColorSpace {
        let a = [kCVImageBufferColorPrimariesKey: primaries, kCVImageBufferTransferFunctionKey: transfer, kCVImageBufferYCbCrMatrixKey: matrix] as CFDictionary
        return CVImageBufferCreateColorSpaceFromAttachments(a)?.takeRetainedValue() ?? CGColorSpace(name: CGColorSpace.itur_709)!
    }
}
