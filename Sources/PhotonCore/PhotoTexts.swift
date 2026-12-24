import Foundation
import ImageIO

/// The words with a photo (Lightroom's Metadata panel): title, caption, creator and copyright. nil: what
/// the photo's own file says; empty: taken away. Kept with the photo's marks, and written into its exports.
public struct PhotoTexts: Codable, Equatable, Hashable, Sendable {
    public var title: String?
    public var caption: String?
    public var creator: String?
    public var copyright: String?

    public init(title: String? = nil, caption: String? = nil, creator: String? = nil, copyright: String? = nil) {
        self.title = title; self.caption = caption; self.creator = creator; self.copyright = copyright
    }

    public var isEmpty: Bool { self == PhotoTexts() }

    /// The fields in Lightroom's order, with its names.
    public static let fields: [(name: String, path: WritableKeyPath<PhotoTexts, String?>)] = [
        ("Title", \.title), ("Caption", \.caption), ("Copyright", \.copyright), ("Creator", \.creator),
    ]

    /// These, and for the ones that aren't set `other`'s.
    public func over(_ other: PhotoTexts) -> PhotoTexts {
        var t = self
        for f in Self.fields where t[keyPath: f.path] == nil { t[keyPath: f.path] = other[keyPath: f.path] }
        return t
    }

    /// Only what differs from `other` (what a photo's file already says needs no keeping).
    public func different(from other: PhotoTexts) -> PhotoTexts {
        var t = self
        for f in Self.fields where (t[keyPath: f.path] ?? "") == (other[keyPath: f.path] ?? "") { t[keyPath: f.path] = nil }
        return t
    }

    // MARK: Files

    /// What the photo's `.xmp`, else the photo itself, says.
    public static func inFiles(_ photo: URL) -> PhotoTexts {
        let beside = LibraryMetadataXMP.sidecar(for: photo).flatMap { try? Data(contentsOf: $0) }.flatMap { CGImageMetadataCreateFromXMPData($0 as CFData) }.map(PhotoTexts.init(xmp:)) ?? PhotoTexts()
        guard let src = CGImageSourceCreateWithURL(photo as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let meta = CGImageSourceCopyMetadataAtIndex(src, 0, nil) else { return beside }
        return beside.over(PhotoTexts(xmp: meta))
    }

    public init(xmp meta: CGImageMetadata) {
        func text(_ path: String) -> String? {
            func words(_ v: Any?) -> String? {
                if let s = v as? String { return s }
                if let l = v as? [CGImageMetadataTag] { return l.first.flatMap { words(CGImageMetadataTagCopyValue($0)) } }
                if let l = v as? [Any] { return words(l.first) }
                return nil
            }
            // the text in its default language, or the first of a list
            let s = (CGImageMetadataCopyStringValueWithPath(meta, nil, (path + "[x-default]") as CFString) as String?)
                ?? CGImageMetadataCopyTagWithPath(meta, nil, path as CFString).flatMap { words(CGImageMetadataTagCopyValue($0)) }
            return s.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        }
        self.init(title: text("dc:title"), caption: text("dc:description"), creator: text("dc:creator"), copyright: text("dc:rights"))
    }

    /// Puts them in an export's metadata, over the original's.
    func write(into props: inout [CFString: Any]) {
        guard !isEmpty else { return }
        var iptc = props[kCGImagePropertyIPTCDictionary] as? [CFString: Any] ?? [:], tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        func set(_ v: String?, _ i: CFString, _ t: CFString?, list: Bool = false) {
            guard let v else { return }
            iptc[i] = v.isEmpty ? nil : list ? [v] as Any : v
            if let t { tiff[t] = v.isEmpty ? nil : v }
        }
        set(title, kCGImagePropertyIPTCObjectName, nil)
        set(caption, kCGImagePropertyIPTCCaptionAbstract, kCGImagePropertyTIFFImageDescription)
        set(creator, kCGImagePropertyIPTCByline, kCGImagePropertyTIFFArtist, list: true)
        set(copyright, kCGImagePropertyIPTCCopyrightNotice, kCGImagePropertyTIFFCopyright)
        props[kCGImagePropertyIPTCDictionary] = iptc.isEmpty ? nil : iptc
        props[kCGImagePropertyTIFFDictionary] = tiff.isEmpty ? nil : tiff
    }
}
