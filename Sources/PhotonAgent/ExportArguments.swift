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
        "max_kb": prop("integer", "JPEG, HEIC and AVIF: keep the file under this size (quality drops first, then pixels). 50 or more."),
        "color_profile": prop("string", "sRGB (default), displayP3, adobeRGB or proPhotoRGB.", ["enum": .array(ExportOptions.ColorProfile.allCases.map { .string($0.rawValue) })]),
        "bit_depth": prop("integer", "PNG and TIFF: 8 or 16 bits per component (photos: 16 by default; documents: 8). TIFF from a 32 Bits/Channel document: 32 (its default), 16 or 8."),
        "existing": prop("string", "When a file with that name is already there: rename (default: numbers the new one), replace (never an original or a photo with edits) or skip.", ["enum": ["rename", "replace", "skip"]]),
    ]

    /// The Export dialog's other settings, for photos.
    static let photos: [String: JSON] = [
        "megapixels": prop("number", "Or resize to this many megapixels."), "percent": prop("number", "Or resize to this percentage of the photo's size."),
        "fit": prop("string", "Or resize to fit a box, WIDTHxHEIGHT px (1080x1920)."),
        "enlarge": prop("boolean", "Lets a size make photos larger (default: Don't Enlarge)."),
        "resolution": prop("number", "Pixels per inch written in the file (default 300)."),
        "name_template": prop("string", "File name without extension, with tokens: \(FileNameTemplate.Token.allCases.map { "{\($0.rawValue)}" }.joined(separator: " ")). {seq:3} pads to 001, {date:yyyy-MM-dd} sets the date's form."),
        "name_text": prop("string", "Custom text, for {text}."), "start_number": prop("integer", "The first {seq} (default 1)."),
        "sharpen_for": prop("string", "Output sharpening: none (default), screen, matte or glossy.", ["enum": ["none", "screen", "matte", "glossy"]]),
        "sharpen_amount": prop("string", "low, standard (default) or high.", ["enum": ["low", "standard", "high"]]),
        "metadata": prop("string", "What goes along: all (default), allExceptCamera, copyrightAndContact or copyrightOnly.", ["enum": .array(ExportMetadata.allCases.map { .string($0.rawValue) })]),
        "video": prop("string", "Video clips: h264 (default), hevc, original (the file as recorded, without trim or settings) or none (left out).", ["enum": ["h264", "hevc", "original", "none"]]),
        "video_quality": prop("string", "Video clips: max (default, the clip's own size), high (1920 × 1080), medium (1280 × 720) or low (480 × 270).", ["enum": ["max", "high", "medium", "low"]]),
        "remove_people": prop("boolean", "Remove the names of people shown."),
        "hdr_output": prop("boolean", "HDR Output: photos edited in HDR (the hdr command) keep what's brighter than SDR white. JPEG, HEIC and AVIF with a gain map, PNG in 16-bit PQ, TIFF in 32-bit float."),
        "maximize_compatibility": prop("boolean", "With hdr_output, HEIC and AVIF: an SDR picture with a gain map, which looks right everywhere (default true); false: the HDR picture alone."),
    ]

    static func applyPhotos(_ a: Arguments, to o: inout ExportOptions) throws {
        let sizes = ["long_edge", "short_edge", "width", "height", "megapixels", "percent", "fit"].filter { a.has($0) }
        guard sizes.count <= 1 else { throw AgentError.badArgument("Give one size: \(sizes.joined(separator: " or ")).") }
        if let m = try a.optDouble("megapixels") { try Operations.checkRange("megapixels", m, 0.01...512); o.resize = .megapixels; o.megapixels = m }
        if let p = try a.optDouble("percent") { try Operations.checkRange("percent", p, 1...1000); o.resize = .percentage; o.percentage = p }
        if let f = try a.optString("fit") {
            let n = f.lowercased().split(separator: "x").map { Int($0.trimmingCharacters(in: .whitespaces)) ?? 0 }
            guard n.count == 2, n.allSatisfy({ (16...30000).contains($0) }) else { throw AgentError.badArgument("“fit” is WIDTHxHEIGHT in pixels, as 1080x1920.") }
            o.resize = .widthHeight; o.resizeValue = n[0]; o.resizeHeight = n[1]
        }
        if a.has("enlarge") { o.enlarge = try a.bool("enlarge") }
        if let r = try a.optDouble("resolution") { try Operations.checkRange("resolution", r, 1...4800); o.resolution = r }
        if let t = try a.optString("name_template") { o.naming = FileNameTemplate(t, text: o.naming?.text ?? "", start: o.naming?.start ?? 1) }
        for k in ["name_text", "start_number"] where a.has(k) && o.naming == nil { throw AgentError.badArgument("“\(k)” goes with name_template.") }
        if let t = try a.optString("name_text") { o.naming?.text = t }
        if let n = try a.optInt("start_number") {
            guard n >= 0 else { throw AgentError.badArgument("“start_number” is 0 or more.") }
            o.naming?.start = n
        }
        if let p = o.naming?.problem { throw AgentError.badArgument(p) }
        if let s = try a.optString("sharpen_for")?.lowercased() {
            if s == "none" { o.sharpening = nil } else {
                guard let m = OutputSharpening.Medium(rawValue: s) else { throw AgentError.badArgument("“sharpen_for” is none, screen, matte or glossy.") }
                o.sharpening = OutputSharpening(m, o.sharpening?.amount ?? .standard)
            }
        }
        if let s = try a.optString("sharpen_amount")?.lowercased() {
            guard let v = OutputSharpening.Amount(rawValue: s) else { throw AgentError.badArgument("“sharpen_amount” is low, standard or high.") }
            guard o.sharpening != nil else { throw AgentError.badArgument("“sharpen_amount” goes with sharpen_for.") }
            o.sharpening?.amount = v
        }
        if let m = try a.optString("metadata") {
            guard let v = ExportMetadata.allCases.first(where: { $0.rawValue.caseInsensitiveCompare(m) == .orderedSame }) else {
                throw AgentError.badArgument("“metadata” is \(ExportMetadata.allCases.map(\.rawValue).joined(separator: ", ")).")
            }
            o.metadata = v
        }
        if a.has("hdr_output") { o.hdr = try a.bool("hdr_output") ? o.hdr ?? HDRExport() : nil }
        if a.has("maximize_compatibility") {
            guard o.hdr != nil else { throw AgentError.badArgument("“maximize_compatibility” goes with hdr_output.") }
            o.hdr?.maximizeCompatibility = try a.bool("maximize_compatibility")
        }
        if let v = try a.optString("video")?.lowercased() {
            o.video.include = v != "none"
            if v != "none" {
                guard let f = VideoExportOptions.Format(rawValue: v == "h.264" ? "h264" : v) else { throw AgentError.badArgument("“video” is h264, hevc, original or none.") }
                o.video.format = f
            }
        }
        if let q = try a.optString("video_quality")?.lowercased() {
            guard let v = VideoExportOptions.Quality(rawValue: q) else { throw AgentError.badArgument("“video_quality” is max, high, medium or low.") }
            guard o.video.include, o.video.format != .original else { throw AgentError.badArgument("“video_quality” goes with video h264 or hevc.") }
            o.video.quality = v
        }
        if a.has("remove_people") { o.removePeople = try a.bool("remove_people") }
    }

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
            guard o.format.isLossy else { throw AgentError.badArgument("“max_kb” goes with JPEG, HEIC or AVIF: \(o.format.label) files can't be made to fit a size.") }
            guard kb >= 50 else { throw AgentError.badArgument("“max_kb” is 50 or more.") }
            o.maxKB = kb
        }
        if let c = try a.optString("color_profile") {
            guard let v = ExportOptions.ColorProfile.allCases.first(where: { $0.rawValue.caseInsensitiveCompare(c) == .orderedSame }) else { throw AgentError.badArgument("“color_profile” is sRGB, displayP3, adobeRGB or proPhotoRGB.") }
            o.colorProfile = v
        }
        if let b = try a.optInt("bit_depth") {
            guard b == 8 || b == 16 || b == 32 && o.format == .tiff else { throw AgentError.badArgument("“bit_depth” is 8 or 16 (32 for a TIFF from a 32 Bits/Channel document).") }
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
