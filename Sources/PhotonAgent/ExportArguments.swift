import Foundation
import ImageIO
import PhotonCore

/// The export dialogs' settings as tool arguments, shared by `export` (photos) and `doc export`.
enum ExportArguments {
    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON {
        var o = extra
        o["type"] = type
        o["description"] = .string(description)
        return .object(o)
    }

    /// Size, colour and file size, for both.
    static let common: [String: JSON] = [
        "short_edge": prop("integer", "Or resize so the shortest side is this many pixels."),
        "width": prop("integer", "Or resize to this width, px."), "height": prop("integer", "Or resize to this height, px. Exports never enlarge."),
        "max_kb": prop("integer", "JPEG and HEIC: keep the file under this size (quality drops first, then pixels). 50 or more."),
        "color_profile": prop("string", "sRGB (default), displayP3, adobeRGB or proPhotoRGB.", ["enum": .array(ExportOptions.ColorProfile.allCases.map { .string($0.rawValue) })]),
        "bit_depth": prop("integer", "PNG and TIFF: 8 or 16 bits per component (photos: 16 by default; documents: 8)."),
        "existing": prop("string", "When a file with that name is already there: rename (default: numbers the new one), replace (never an original or a photo with edits) or skip.", ["enum": ["rename", "replace", "skip"]]),
    ]

    static let watermark: [String: JSON] = [
        "watermark_corner": prop("string", "bottomRight (default), bottomLeft, topRight, topLeft or center.", ["enum": .array(WatermarkStyle.Corner.allCases.map { .string($0.rawValue) })]),
        "watermark_size": prop("number", "Its width, % of the photo's: 2–50 (default 12)."), "watermark_opacity": prop("number", "10–100 % (default 100)."),
    ]

    static func quality(_ a: Arguments, _ def: Int) throws -> Int {
        let q = try a.optInt("quality") ?? def
        guard (1...100).contains(q) else { throw AgentError.badArgument("“quality” is 1…100, got \(q).") }
        return q
    }

    /// `longEdge`: this tool's name for the long edge (long_edge, or size).
    static func apply(_ a: Arguments, longEdge: String, to o: inout ExportOptions) throws {
        o.quality = try quality(a, o.quality)
        let sizes: [(String, ExportOptions.Resize)] = [(longEdge, .longEdge), ("short_edge", .shortEdge), ("width", .width), ("height", .height)].filter { a.has($0.0) }
        guard sizes.count <= 1 else { throw AgentError.badArgument("Give one size: \(sizes.map(\.0).joined(separator: " or ")). The other side follows.") }
        if let (k, r) = sizes.first, let v = try a.optInt(k) {
            guard (16...30000).contains(v) else { throw AgentError.badArgument("“\(k)” is 16…30000 px, got \(v).") }
            o.resize = r
            o.resizeValue = v
        }
        if let kb = try a.optInt("max_kb") {
            guard o.format.isLossy else { throw AgentError.badArgument("“max_kb” goes with JPEG or HEIC: \(o.format.label) files can't be made to fit a size.") }
            guard kb >= 50 else { throw AgentError.badArgument("“max_kb” is 50 or more.") }
            o.maxKB = kb
        }
        if let c = try a.optString("color_profile") {
            guard let v = ExportOptions.ColorProfile.allCases.first(where: { $0.rawValue.caseInsensitiveCompare(c) == .orderedSame }) else { throw AgentError.badArgument("“color_profile” is sRGB, displayP3, adobeRGB or proPhotoRGB.") }
            o.colorProfile = v
        }
        if let b = try a.optInt("bit_depth") {
            guard b == 8 || b == 16 else { throw AgentError.badArgument("“bit_depth” is 8 or 16.") }
            guard !o.format.isLossy || b == 8 else { throw AgentError.badArgument("“bit_depth” 16 goes with PNG or TIFF: \(o.format.label) files have 8.") }
            o.bitDepth = b
        }
    }

    static func watermark(_ a: Arguments) throws -> WatermarkStyle? {
        guard let p = try a.optString("watermark") else {
            if let k = watermark.keys.sorted().first(where: { a.has($0) }) { throw AgentError.badArgument("“\(k)” goes with a watermark: the picture to place.") }
            return nil
        }
        var w = WatermarkStyle(imagePath: Operations.path(p).path)
        if let c = try a.optString("watermark_corner") {
            guard let v = WatermarkStyle.Corner.allCases.first(where: { $0.rawValue.caseInsensitiveCompare(c) == .orderedSame }) else {
                throw AgentError.badArgument("“watermark_corner” is \(WatermarkStyle.Corner.allCases.map(\.rawValue).joined(separator: ", ")).")
            }
            w.corner = v
        }
        if let s = try a.optDouble("watermark_size") { try Operations.checkRange("watermark_size", s, 2...50); w.size = s / 100 }
        if let s = try a.optDouble("watermark_opacity") { try Operations.checkRange("watermark_opacity", s, 10...100); w.opacity = s / 100 }
        return w
    }

    static func existing(_ a: Arguments) throws -> Exporter.Existing {
        guard let e = try a.optString("existing") else { return .rename }
        guard let v = Exporter.Existing(rawValue: e) else { throw AgentError.badArgument("“existing” is rename, replace or skip.") }
        return v
    }

    /// Where one file goes: `url`, or `name 2`, `name 3`… beside a file that's to be kept; nil to skip it.
    /// `separator`: “ 2” as exports are numbered, or “-2” for a name Photon made up itself.
    static func place(_ url: URL, _ existing: Exporter.Existing, separator: String = " ") -> URL? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return url }
        switch existing {
        case .replace: return url
        case .skip: return nil
        case .rename:
            let dir = url.deletingLastPathComponent(), stem = url.deletingPathExtension().lastPathComponent, ext = url.pathExtension
            var n = 2, u = url
            repeat { u = dir.appendingPathComponent("\(stem)\(separator)\(n)" + (ext.isEmpty ? "" : ".\(ext)")); n += 1 } while fm.fileExists(atPath: u.path)
            return u
        }
    }

    /// Several files into `folder`: `write` puts them in a hidden folder beside where they go, and
    /// each then takes its place by `existing`. Returns where they are, and the ones skipped.
    static func deliver(_ existing: Exporter.Existing, to folder: URL, madeFrom sources: [URL], _ write: (URL) throws -> [URL]) throws -> (files: [URL?], skipped: [URL]) {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let tmp = folder.appendingPathComponent(".photon-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tmp) }
        let made = try write(tmp), wanted = made.map { folder.appendingPathComponent($0.lastPathComponent) }
        for w in wanted { try SafeFiles.checkOutput(w, madeFrom: sources) }          // all of them, before any is moved
        var out: [URL?] = [], skipped: [URL] = []
        for (from, w) in zip(made, wanted) {
            guard let url = place(w, existing) else { skipped.append(w); out.append(nil); continue }
            if fm.fileExists(atPath: url.path) { try SafeFiles.replacing(url) { try fm.moveItem(at: from, to: $0) } } else { try fm.moveItem(at: from, to: url) }
            out.append(url)
        }
        return (out, skipped)
    }

    static let existingProp = common["existing"]!

    /// Previews and masks go over an older one of theirs without asking, but never over a
    /// photograph: a file with a camera's data in it, edited or not.
    static func checkPreview(_ out: URL, madeFrom sources: [URL]) throws {
        try SafeFiles.checkOutput(out, madeFrom: sources)
        guard FileManager.default.fileExists(atPath: out.path), let s = CGImageSourceCreateWithURL(out as CFURL, nil),
              let p = CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as? [CFString: Any] else { return }
        let tiff = p[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:], exif = p[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        if tiff[kCGImagePropertyTIFFModel] != nil || exif[kCGImagePropertyExifDateTimeOriginal] != nil || exif[kCGImagePropertyExifExposureTime] != nil {
            throw AgentError.badArgument("\(out.lastPathComponent) is a photograph, so a preview won't replace it. Choose another name.")
        }
    }
}
