import Foundation
import ImageIO

/// Ratings and colour labels other apps (Lightroom, Bridge, Capture One, the camera) left in XMP:
/// a `.xmp` sidecar next to a RAW, or XMP embedded in a JPEG, DNG, HEIC or TIFF. Photon reads them
/// for photos it has no metadata of its own for. It writes back only to a `.xmp` sidecar that
/// already exists next to a RAW, and only `xmp:Rating` and `xmp:Label`, leaving the rest as it is.
public enum LibraryMetadataXMP {
    /// The `.xmp` sidecar next to a photo, if there is one: `IMG_1.xmp` (Lightroom's name) or `IMG_1.CR3.xmp`.
    public static func sidecar(for photo: URL) -> URL? {
        let fm = FileManager.default
        let dir = photo.deletingLastPathComponent()
        let stem = photo.deletingPathExtension().lastPathComponent
        for name in [stem + ".xmp", stem + ".XMP", photo.lastPathComponent + ".xmp", photo.lastPathComponent + ".XMP"] {
            let u = dir.appendingPathComponent(name)
            if fm.fileExists(atPath: u.path) { return u }
        }
        return nil
    }

    /// The XMP rating, label and reject (a rating of -1, Bridge's "Rejected") for a photo: its
    /// `.xmp` sidecar first, then XMP inside the file, then inside its RAW+JPEG partner.
    /// nil when none of them has any.
    public static func read(_ photo: URL, companion: URL? = nil) -> LibraryMetadata? {
        if let s = sidecar(for: photo), let d = try? Data(contentsOf: s), let m = parse(xmp: d) { return m }
        if let m = embedded(photo) { return m }
        if let c = companion, let m = embedded(c) { return m }
        return nil
    }

    /// The photo's marks as the library shows them: what Photon saved, else what its XMP says (its
    /// JPEG partner's too). Anything that adds to a photo's marks starts from these: a first
    /// `metadata` object of Photon's own replaces the XMP's rating, label and keywords.
    public static func shown(for id: URL) -> LibraryMetadata {
        if let m = Sidecar.metadata(for: id) { return m }
        guard VirtualCopy.parse(id) == nil else { return LibraryMetadata() }
        var partner: URL?
        if PhotoScanner.rawExtensions.contains(id.pathExtension.lowercased()), !LibraryPreferences.separateJPEGs {
            let dir = id.deletingLastPathComponent(), stem = id.deletingPathExtension().lastPathComponent
            partner = PhotoScanner.companionPreference.flatMap { [$0, $0.uppercased()] }.map { dir.appendingPathComponent(stem + "." + $0) }
                .first { FileManager.default.fileExists(atPath: $0.path) }
        }
        return read(id, companion: partner) ?? LibraryMetadata()
    }

    /// The rating and label in an XMP packet (nil when it has neither).
    public static func parse(xmp data: Data) -> LibraryMetadata? {
        guard let meta = CGImageMetadataCreateFromXMPData(data as CFData) else { return nil }
        return values(meta)
    }

    static func embedded(_ url: URL) -> LibraryMetadata? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let meta = CGImageSourceCopyMetadataAtIndex(src, 0, nil) else { return nil }
        return values(meta)
    }

    static func values(_ meta: CGImageMetadata) -> LibraryMetadata? {
        let rating = CGImageMetadataCopyStringValueWithPath(meta, nil, "xmp:Rating" as CFString) as String?
        let label = CGImageMetadataCopyStringValueWithPath(meta, nil, "xmp:Label" as CFString) as String?
        let keywords = subjects(meta)
        guard rating != nil || label != nil || !keywords.isEmpty else { return nil }
        var m = LibraryMetadata(label: ColorLabel(xmp: label), keywords: keywords)
        if let r = rating.flatMap({ Double($0.trimmingCharacters(in: .whitespaces)) }), r.isFinite {       // "nan" and "inf" parse too
            if r < 0 { m.flag = .reject } else { m.rating = Int(min(r, 5).rounded()) }
        }
        return m
    }

    /// The keywords Lightroom and Bridge write (`dc:subject`, a bag of strings).
    static func subjects(_ meta: CGImageMetadata) -> [String] {
        guard let tag = CGImageMetadataCopyTagWithPath(meta, nil, "dc:subject" as CFString),
              let value = CGImageMetadataTagCopyValue(tag) else { return [] }
        if let list = value as? [CGImageMetadataTag] {
            return list.compactMap { CGImageMetadataTagCopyValue($0) as? String }
        }
        if let list = value as? [String] { return list }
        if let one = value as? String { return [one] }
        return []
    }

    /// Writes the rating and label into the RAW's existing `.xmp` sidecar. Does nothing (false)
    /// for non-RAW photos, when there is no `.xmp`, or when it already holds these values. Throws
    /// when the file can't be read or written, or the change wouldn't leave valid XMP (the file is
    /// then left untouched).
    @discardableResult
    public static func write(_ m: LibraryMetadata, toSidecarOf photo: URL) throws -> Bool {
        guard PhotoScanner.rawExtensions.contains(photo.pathExtension.lowercased()), let file = sidecar(for: photo) else { return false }
        let data = try Data(contentsOf: file)
        guard let xml = String(data: data, encoding: .utf8) else { throw CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: file.path]) }
        if let now = parse(xmp: data), now.rating == m.rating, now.label == m.label { return false }
        guard let out = updating(xml, rating: m.rating, label: m.label), let outData = out.data(using: .utf8),
              let check = parse(xmp: outData), check.rating == m.rating, check.label == m.label else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: file.path])
        }
        try FileHygiene.write(outData, to: file)
        return true
    }

    /// The XMP text with `xmp:Rating` and `xmp:Label` set (label removed for none). Each is changed
    /// where it already is (attribute or element); otherwise added as an attribute to the
    /// `rdf:Description` that declares the `xmp` namespace, or to the first one (declaring it).
    static func updating(_ xml: String, rating: Int, label: ColorLabel) -> String? {
        var s = xml
        guard set("xmp:Rating", to: String(rating), in: &s) else { return nil }
        guard set("xmp:Label", to: label.xmpValue, in: &s) else { return nil }
        return s
    }

    private static func escape(_ v: String) -> String {
        v.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;").replacingOccurrences(of: "<", with: "&lt;")
    }

    /// Sets (or with nil removes) one simple property. False when there's nowhere to put it.
    private static func set(_ name: String, to value: String?, in s: inout String) -> Bool {
        let n = NSRegularExpression.escapedPattern(for: name)
        // attribute form: xmp:Rating="3"
        if let r = s.range(of: "\\s+\(n)\\s*=\\s*(\"[^\"]*\"|'[^']*')", options: .regularExpression) {
            s.replaceSubrange(r, with: value.map { " \(name)=\"\(escape($0))\"" } ?? "")
            return true
        }
        // element form: <xmp:Rating>3</xmp:Rating>
        if let r = s.range(of: "<\(n)>[^<]*</\(n)>", options: .regularExpression) {
            s.replaceSubrange(r, with: value.map { "<\(name)>\(escape($0))</\(name)>" } ?? "")
            return true
        }
        guard let value else { return true }        // nothing to remove
        let xmpNS = "xmlns:xmp=\"http://ns.adobe.com/xap/1.0/\""
        // the Description start tag to add to: the one declaring xmlns:xmp, else the first
        var starts: [Range<String.Index>] = []
        var from = s.startIndex
        while let r = s.range(of: "<rdf:Description", range: from..<s.endIndex) { starts.append(r); from = r.upperBound }
        func tagEnd(after r: Range<String.Index>) -> String.Index? {
            var quote: Character?
            var i = r.upperBound
            while i < s.endIndex {
                let c = s[i]
                if let q = quote { if c == q { quote = nil } } else if c == "\"" || c == "'" { quote = c } else if c == ">" { return i }
                i = s.index(after: i)
            }
            return nil
        }
        let declaring = starts.first { r in tagEnd(after: r).map { s[r.lowerBound..<$0].contains("xmlns:xmp=") } ?? false }
        guard let target = declaring ?? starts.first, var end = tagEnd(after: target) else { return false }
        if end > s.startIndex, s[s.index(before: end)] == "/" { end = s.index(before: end) }
        let attr = (declaring == nil ? "\n    \(xmpNS)" : "") + "\n    \(name)=\"\(escape(value))\""
        s.insert(contentsOf: attr, at: end)
        return true
    }
}
