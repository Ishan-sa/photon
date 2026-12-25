import CoreGraphics
import Foundation
import ImageIO
import PhotonCore

/// A photo named by an agent, resolved the way the app sees it: the JPEG half of a RAW+JPEG
/// pair is edited through its RAW, so edits land in the sidecar the app reads. A virtual copy is
/// named by its id, `photo.ARW.copy-N` (no such file: its edits are in `photo.ARW.copy-N.photon.json`).
public struct PhotoRef: Sendable {
    public let item: PhotoItem
    public let requested: URL
    /// The image file the pixels come from.
    public var master: URL { item.master }
    /// What the edits belong to: the photo, or the virtual copy's id.
    public var id: URL { item.id }

    public static func resolve(_ path: String) throws -> PhotoRef {
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else {
            if let (photo, n) = VirtualCopy.parse(url), FileManager.default.fileExists(atPath: photo.path) {
                let base = try resolve(photo.path)
                guard VirtualCopy.indices(of: base.master).contains(n) else {
                    throw AgentError.notFound("\(base.master.lastPathComponent) has no virtual copy \(n) (list_copies shows them).")
                }
                return PhotoRef(item: base.item.virtualCopy(n), requested: url)
            }
            throw AgentError.notFound("No file at \(url.path).")
        }
        guard !isDir.boolValue else { throw AgentError.badArgument("\(url.path) is a folder; name a photo.") }
        let ext = url.pathExtension.lowercased()
        guard PhotoScanner.lists(ext) else {
            throw AgentError.badArgument("\(url.lastPathComponent) isn't a photo or video Photon opens (\(Self.supported)).")
        }
        let key = url.resolvingSymlinksInPath().path
        let items = (try? PhotoScanner.scan(url.deletingLastPathComponent())) ?? []
        if let it = items.first(where: { $0.master.resolvingSymlinksInPath().path == key || $0.companion?.resolvingSymlinksInPath().path == key }) {
            return PhotoRef(item: it, requested: url)
        }
        return PhotoRef(item: PhotoItem(master: url), requested: url)
    }

    /// The photo itself when this is a virtual copy.
    public var original: PhotoItem { PhotoItem(master: item.master, companion: item.companion) }

    static let supported = (PhotoScanner.rasterExtensions.sorted() + PhotoScanner.layeredExtensions.sorted() + PhotoScanner.rawExtensions.sorted() + PhotoScanner.videoExtensions.sorted()).joined(separator: ", ")

    public func settings() throws -> EditSettings {
        let e = try Sidecar.loadOrXMP(for: id) ?? EditSettings()
        Seen.current?[photo: id] = e
        return e
    }
    /// Saves the settings; the sidecar's snapshots are kept. If the app saved other edits since
    /// `settings()` read them, both are kept; a clash saves nothing and says so.
    public func save(_ e: EditSettings) throws {
        try checkVideo(e)
        try FileLock.hold(Sidecar.url(for: id)) {
            var out = e
            if let base = Seen.current?[photo: id], let now = Sidecar.peek(for: id), now != base {
                guard let both = SettingsMerge.merge(base: base, ours: e, theirs: now) else {
                    throw AgentError.badArgument("\(id.lastPathComponent) was edited in another program while this ran, in the same settings. Nothing was saved; run it again.")
                }
                out = both
            }
            try Sidecar.save(out, for: id)
            Seen.current?[photo: id] = out
        }
    }
    /// Settings that only photos have are refused on a clip, by name, rather than quietly left out.
    func checkVideo(_ e: EditSettings) throws {
        guard item.isVideo, let n = e.videoNote else { return }
        throw AgentError.badArgument("\(id.lastPathComponent) is a video: \(n)")
    }
    /// For a clip: its poster frame.
    public func source() throws -> SourceImage {
        try SourceImage(url: master, isRAW: item.isRAW, time: item.isVideo ? (try settings()).posterIfVideo(master) : nil)
    }

    /// Set when the agent named the JPEG of a pair: the edits went to the RAW.
    public var note: String? {
        requested.resolvingSymlinksInPath() == id.resolvingSymlinksInPath() ? nil
            : "\(requested.lastPathComponent) is the JPEG of a RAW+JPEG pair; Photon edits \(id.lastPathComponent)."
    }

    /// The settings in a sidecar without side effects (an unreadable file is left alone).
    static func peek(_ id: URL) -> EditSettings? {
        guard let d = try? Data(contentsOf: Sidecar.url(for: id)) else { return nil }
        return try? JSONDecoder().decode(EditSettings.self, from: d)
    }
}

// MARK: - Results

public struct ListedPhoto: Codable, Sendable {
    public var path: String
    public var name: String
    public var raw: Bool
    public var companion: String?
    /// Virtual copy number (its path is the copy's id).
    public var copy: Int?
    public var edited: Bool
    /// A clip's length in seconds (0 for one that can't be read); only clips have it.
    public var video: Double?
}

public struct LayerSummary: Codable, Sendable {
    public var index: Int
    public var id: String
    public var name: String
    public var kind: String
    public var visible: Bool
    public var opacity: Double
    public var blend: String
    public var mask: String?

    init(_ l: Layer, index: Int) {
        self.index = index
        id = l.id.uuidString
        name = l.name
        kind = l.adjustment.kind.rawValue
        visible = l.visible
        opacity = l.opacity
        blend = l.blend.rawValue
        mask = l.mask.flatMap { $0.isTrivial ? nil : MaskSpec.describe($0) }
        if case .retouch(let r) = l.adjustment { name += " (\(r.strokes.count) strokes, \(r.fills.count) fills)" }
    }
}

public struct PhotoInfo: Codable, Sendable {
    public var path: String
    public var note: String?
    /// For a virtual copy: its number and the photo it's a copy of.
    public var copy: Int?
    public var image: String
    public var copies: [Int]
    public var snapshots: Int
    public var companion: String?
    public var raw: Bool
    public var sidecar: String?
    /// Pixel size of the file, upright.
    public var width: Int
    public var height: Int
    /// Size after the photo's 90° turns (guide pixel coordinates use this).
    public var workingWidth: Int
    public var workingHeight: Int
    /// Full-resolution size an export starts from (after crop).
    public var outputWidth: Int
    public var outputHeight: Int
    /// RAW whose decoder has a lens profile for this camera and lens (lens.profile uses it).
    public var lensProfileSupported: Bool
    /// RAW only: the camera's white balance, and the one the current settings render with.
    public var asShotWhiteBalance: [String: Double]?
    public var whiteBalance: [String: Double]?
    public var camera: [String: String]
    /// What makes the file HDR (gainMap, hdrSpace, floatingPoint); nil for an SDR one.
    public var hdrFile: String?
    public var layers: [LayerSummary]
    public var settings: JSON
    /// Clips only: length, frame rate, codec, audio, trim, poster frame.
    public var video: JSON?
}

extension PhotoRef {
    func info() throws -> PhotoInfo {
        let src = try source()
        let e = try settings()
        let working = e.workingSize(src.size), out = Pipeline.outputSize(src, e)
        let side = Sidecar.url(for: id)
        return PhotoInfo(
            path: id.path, note: note, copy: item.copyIndex, image: master.path, copies: VirtualCopy.indices(of: master),
            snapshots: Sidecar.snapshots(for: id).count, companion: item.companion?.path, raw: item.isRAW,
            sidecar: FileManager.default.fileExists(atPath: side.path) ? side.path : nil,
            width: Int(src.size.width), height: Int(src.size.height),
            workingWidth: Int(working.width), workingHeight: Int(working.height),
            outputWidth: Int(out.width), outputHeight: Int(out.height),
            lensProfileSupported: src.lensCorrectionSupported,
            asShotWhiteBalance: src.asShotWhiteBalance.map { ["kelvin": $0.kelvin.rounded(), "tint": ($0.tint * 10).rounded() / 10] },
            whiteBalance: src.whiteBalance(e.light).map { ["kelvin": $0.kelvin.rounded(), "tint": ($0.tint * 10).rounded() / 10] },
            camera: Self.camera(src.properties), hdrFile: src.hdrKind?.rawValue,
            layers: e.layers.enumerated().map { LayerSummary($1, index: $0) },
            settings: try JSON(encoding: e), video: item.isVideo ? VideoTools.json(VideoInfo.read(master), e.clip) : nil)
    }

    static func camera(_ p: [CFString: Any]) -> [String: String] {
        var out: [String: String] = [:]
        let tiff = p[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        let exif = p[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        func put(_ k: String, _ v: Any?) {
            guard let v else { return }
            let s: String
            if let a = v as? [Any] { s = a.map { "\($0)" }.joined(separator: ", ") } else { s = "\(v)" }
            if !s.isEmpty { out[k] = s.trimmingCharacters(in: .whitespaces) }
        }
        put("make", tiff[kCGImagePropertyTIFFMake]); put("model", tiff[kCGImagePropertyTIFFModel])
        put("lens", exif[kCGImagePropertyExifLensModel]); put("date", exif[kCGImagePropertyExifDateTimeOriginal])
        put("iso", exif[kCGImagePropertyExifISOSpeedRatings]); put("fNumber", exif[kCGImagePropertyExifFNumber])
        put("exposureTime", exif[kCGImagePropertyExifExposureTime]); put("focalLength", exif[kCGImagePropertyExifFocalLength])
        return out
    }
}
