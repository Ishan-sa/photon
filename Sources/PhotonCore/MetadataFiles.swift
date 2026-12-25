import Foundation
import ImageIO

/// Lightroom's Metadata ▸ Save Metadata to File and Read Metadata from File: what Photon keeps about a photo,
/// written where Lightroom, Bridge and Camera Raw look for it, and taken from there again.
///
/// Photon writes the `.xmp` beside the photo, never the photo: `IMG_1.xmp` for a RAW, as Lightroom does. For any
/// other photo it's `IMG_1.JPG.xmp`, which Photon and Bridge-like tools read; Lightroom only looks inside those files.
public enum MetadataFiles {
    // MARK: Saving

    public struct Saved: Equatable, Sendable {
        public var file: URL
        /// Whether the file said something else before (or wasn't there).
        public var changed: Bool
        /// Develop settings that have no place in it.
        public var left: [String]
    }

    public enum Problem: Error, LocalizedError, Equatable {
        case virtualCopy(String), unreadable(String), nothing(String)
        public var errorDescription: String? {
            switch self {
            case .virtualCopy(let n): "\(n) is a virtual copy: the .xmp beside the photo is the photo's own."
            case .unreadable(let n): "\(n) isn't XMP Photon can read, so it was left as it is."
            case .nothing(let n): "\(n) has no metadata in it or beside it."
            }
        }
    }

    /// Where a photo's goes: the `.xmp` it has, else a new one. Never one that's another photo's.
    public static func file(for photo: URL) -> URL {
        let beside = photo.deletingLastPathComponent().appendingPathComponent(photo.lastPathComponent + ".xmp", isDirectory: false)
        if PhotoScanner.rawExtensions.contains(photo.pathExtension.lowercased()) {
            return LibraryMetadataXMP.sidecar(for: photo) ?? photo.deletingPathExtension().appendingPathExtension("xmp")
        }
        guard let there = LibraryMetadataXMP.sidecar(for: photo) else { return beside }
        let shared = there.lastPathComponent.lowercased() == photo.deletingPathExtension().lastPathComponent.lowercased() + ".xmp"
        guard shared, !PhotoScanner.isVideo(photo) else { return there }
        // IMG_1.xmp with an IMG_1.ARW there is the RAW's
        let stem = photo.deletingPathExtension().lastPathComponent.lowercased()
        let hasRAW = ((try? FileManager.default.contentsOfDirectory(atPath: photo.deletingLastPathComponent().path)) ?? []).contains {
            ($0 as NSString).deletingPathExtension.lowercased() == stem && PhotoScanner.rawExtensions.contains(($0 as NSString).pathExtension.lowercased())
        }
        return hasRAW ? beside : there
    }

    /// Writes a photo's marks, texts and develop settings into its `.xmp`; the rest of one that's there stays.
    /// `settings`: nil for a clip, or a photo whose settings aren't to be written.
    @discardableResult
    public static func save(_ item: PhotoItem, marks: LibraryMetadata, settings: EditSettings?, keywords list: KeywordList = KeywordList(), now: Date = Date()) throws -> Saved {
        guard !item.isVirtualCopy else { throw Problem.virtualCopy(item.id.lastPathComponent) }
        let photo = item.master, file = file(for: photo)
        return try FileLock.hold(file) {
            let old = FileManager.default.fileExists(atPath: file.path) ? try Data(contentsOf: file) : nil
            guard let (data, left) = packet(photo, marks: marks, settings: settings, keywords: list, into: old, date: nil) else { throw Problem.unreadable(file.lastPathComponent) }
            // the same as what's there, whoever wrote it: its date isn't touched either
            if let old, says(old) == says(data) { return Saved(file: file, changed: false, left: left) }
            guard let (dated, _) = packet(photo, marks: marks, settings: settings, keywords: list, into: old, date: now) else { throw Problem.unreadable(file.lastPathComponent) }
            try SafeFiles.replacing(file) { try dated.write(to: $0) }
            return Saved(file: file, changed: true, left: left)
        }
    }

    /// Everything an XMP packet says, however it's laid out (ImageIO writes it in another order each time).
    static func says(_ xmp: Data) -> Set<String>? {
        guard let meta = CGImageMetadataCreateFromXMPData(xmp as CFData) else { return nil }
        var out: Set<String> = []
        // (its own way through everything doesn't go into lists)
        func add(_ v: Any?, _ path: String) {
            if let l = v as? [Any] { for (i, x) in l.enumerated() { add(x, "\(path)[\(i)]") } }
            else if let d = v as? [String: Any] { for (k, x) in d { add(x, "\(path)/\(k)") } }
            else if let v, CFGetTypeID(v as CFTypeRef) == CGImageMetadataTagGetTypeID() { add(CGImageMetadataTagCopyValue(v as! CGImageMetadataTag), path) }
            else if let v { out.insert("\(path)=\(v)") }
        }
        for t in CGImageMetadataCopyTags(meta) as? [CGImageMetadataTag] ?? [] {
            add(t, "\(CGImageMetadataTagCopyNamespace(t) as String? ?? "")\(CGImageMetadataTagCopyName(t) as String? ?? "")")
        }
        return out
    }

    static func packet(_ photo: URL, marks m: LibraryMetadata, settings: EditSettings?, keywords list: KeywordList, into old: Data?, date: Date?) -> (Data, left: [String])? {
        let meta: CGMutableImageMetadata
        if let old {
            guard let r = CGImageMetadataCreateFromXMPData(old as CFData), let c = CGImageMetadataCreateMutableCopy(r) else { return nil }
            meta = c
        } else { meta = CGImageMetadataCreateMutable() }
        func set(_ path: String, _ prefix: String, _ ns: String, _ type: CGImageMetadataType, _ value: Any?) {
            guard let value else { CGImageMetadataRemoveTagWithPath(meta, nil, path as CFString); return }
            CGImageMetadataRegisterNamespaceForPrefix(meta, ns as CFString, prefix as CFString, nil)
            let name = path.split(separator: ":").last.map(String.init) ?? path
            guard let t = CGImageMetadataTagCreate(ns as CFString, prefix as CFString, name as CFString, type, value as CFTypeRef) else { return }
            CGImageMetadataSetTagWithPath(meta, nil, path as CFString, t)
        }
        let dc = kCGImageMetadataNamespaceDublinCore as String
        set("dc:subject", "dc", dc, .arrayUnordered, m.keywords.isEmpty ? nil : m.keywords)
        let paths = list.exported(m.keywords).hierarchy
        set("lr:hierarchicalSubject", "lr", "http://ns.adobe.com/lightroom/1.0/", .arrayUnordered, paths.isEmpty ? nil : paths)
        // a text nobody set in Photon is the file's own: left as it is
        if let v = m.texts.creator { set("dc:creator", "dc", dc, .arrayOrdered, v.isEmpty ? nil : [v]) }
        for (path, v) in [("dc:title", m.texts.title), ("dc:description", m.texts.caption), ("dc:rights", m.texts.copyright)] {
            guard let v else { continue }
            if v.isEmpty { set(path, "dc", dc, .string, nil) } else { setText(path, v, in: meta) }
        }
        var left: [String] = []
        if let settings, let about = LightroomDevelop.Photo(photo, isRAW: PhotoScanner.rawExtensions.contains(photo.pathExtension.lowercased()), shown: nil) {
            left = XMPDevelopWriter.put(settings, into: meta, photo: about)
        }
        if let date { set("xmp:MetadataDate", "xmp", kCGImageMetadataNamespaceXMPBasic as String, .string, ISO8601DateFormatter().string(from: date)) }
        // (something has to be in it for the texts below to go beside)
        CGImageMetadataSetValueWithPath(meta, nil, "xmp:Rating" as CFString, String(m.rating) as CFString)
        guard let made = CGImageMetadataCreateXMPData(meta, nil) as Data?, let xml = String(data: made, encoding: .utf8),
              var out = LibraryMetadataXMP.updating(old.map { keeping($0, in: xml, but: m.texts) } ?? xml, rating: m.rating, label: m.label, location: m.location) else { return nil }
        let regions = FaceRegionsXMP.regions(m, of: photo)
        if FaceRegionsXMP.differ(Data(out.utf8), regions) { out = FaceRegionsXMP.updating(out, regions, size: FaceRegionsXMP.shape(of: photo).size) ?? out }
        let data = Data(out.utf8)
        return CGImageMetadataCreateFromXMPData(data as CFData) == nil ? nil : (data, left)
    }

    /// `xml` with the texts in other languages that `old` has: macOS 26 loses them when the default one is set.
    /// Whatever it wrote instead, the text is written again whole. One that was cleared goes in every language.
    static func keeping(_ old: Data, in xml: String, but texts: PhotoTexts) -> String {
        var out = xml
        for (name, new) in [("title", texts.title), ("description", texts.caption), ("rights", texts.copyright)] {
            guard let new, !new.isEmpty else { continue }
            let others = languages(name, in: old).filter { $0.language != "x-default" }
            guard !others.isEmpty else { continue }
            let want = [(language: "x-default", text: new)] + others
            func said(_ l: [(language: String, text: String)]) -> [String] { l.map { "\($0.language)=\($0.text)" }.sorted() }
            if said(languages(name, in: Data(out.utf8))) == said(want) { continue }
            let whole = "<dc:\(name)><rdf:Alt>" + want.map { "<rdf:li xml:lang=\"\(LibraryMetadataXMP.escape($0.language))\">\(LibraryMetadataXMP.escape($0.text))</rdf:li>" }.joined() + "</rdf:Alt></dc:\(name)>"
            if let r = out.range(of: "<dc:\(name)(\\s[^>]*)?/>|<dc:\(name)(\\s[^>]*)?>[\\s\\S]*?</dc:\(name)>", options: .regularExpression) {
                out.replaceSubrange(r, with: whole)
                continue
            }
            // as an attribute, or not there at all: it goes in a Description of its own
            if let r = out.range(of: "\\sdc:\(name)\\s*=\\s*(\"[^\"]*\"|'[^']*')", options: .regularExpression) { out.removeSubrange(r) }
            guard let end = out.range(of: "</rdf:RDF>", options: .backwards) else { continue }
            out.insert(contentsOf: "<rdf:Description rdf:about=\"\" xmlns:dc=\"http://purl.org/dc/elements/1.1/\">\(whole)</rdf:Description>", at: end.lowerBound)
        }
        return out
    }

    /// A Dublin Core text in each language a packet has it in.
    static func languages(_ name: String, in xmp: Data) -> [(language: String, text: String)] {
        guard let doc = try? XMLDocument(data: xmp, options: [.nodeLoadExternalEntitiesNever, .nodePreserveWhitespace]),
              let found = try? doc.nodes(forXPath: "//*[local-name()='\(name)']/*/*[local-name()='li']") else { return [] }
        return found.compactMap { n in
            // (its XPath knows no namespace-uri())
            guard let e = n as? XMLElement, (e.parent?.parent as? XMLElement)?.uri == kCGImageMetadataNamespaceDublinCore as String, let l = e.attribute(forName: "xml:lang")?.stringValue else { return nil }
            return (l, e.stringValue ?? "")
        }
    }

    /// A text in its default language; the ones in other languages stay.
    private static func setText(_ path: String, _ v: String, in meta: CGMutableImageMetadata) {
        let place = (path + "[x-default]") as CFString
        if CGImageMetadataCopyStringValueWithPath(meta, nil, place) != nil { CGImageMetadataSetValueWithPath(meta, nil, place, v as CFString); return }
        // (one made with CGImageMetadataTagCreate, or set by its path where there's none, is written empty: it has to come out of a packet)
        let packet = """
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"><rdf:Description rdf:about="" xmlns:dc="http://purl.org/dc/elements/1.1/">\
        <\(path)><rdf:Alt><rdf:li xml:lang="x-default">-</rdf:li></rdf:Alt></\(path)></rdf:Description></rdf:RDF></x:xmpmeta>
        """
        guard let one = CGImageMetadataCreateFromXMPData(Data(packet.utf8) as CFData).flatMap({ CGImageMetadataCreateMutableCopy($0) }) else { return }
        CGImageMetadataSetValueWithPath(one, nil, place, v as CFString)
        guard let tag = CGImageMetadataCopyTagWithPath(one, nil, path as CFString) else { return }
        CGImageMetadataSetTagWithPath(meta, nil, path as CFString, tag)
    }

    // MARK: Reading

    public struct Found: Equatable, Sendable {
        public var marks: LibraryMetadata
        /// nil: the files have no develop settings, and the photo keeps the ones it has. Masks, Point Color and
        /// the rest that Photon doesn't write are the photo's own unless the files have some.
        public var settings: EditSettings?
    }

    /// What a photo's `.xmp`, else the photo itself, says, over what Photon has (`own`). The flag, Quick Collection
    /// and stack stay: XMP has no place for them. nil when the files say nothing, so nothing is ever cleared by a photo without any.
    public static func read(_ item: PhotoItem, over own: LibraryMetadata, settings now: EditSettings = EditSettings()) -> Found? {
        guard !item.isVirtualCopy else { return nil }
        let photo = item.master, beside = LibraryMetadataXMP.sidecar(for: photo)
        // an .xmp that can be read is the whole word on it, also with no rating or keywords in it
        let whole = beside.flatMap { try? Data(contentsOf: $0) }.flatMap { CGImageMetadataCreateFromXMPData($0 as CFData) } != nil
        let marks = LibraryMetadataXMP.read(photo, companion: item.companion)
        let settings = PhotoScanner.isVideo(photo) ? nil : XMPDevelop.settings(for: photo).map {
            XMPDevelopWriter.reading($0, XMPDevelop.tree(for: photo), over: now, isRAW: PhotoScanner.rawExtensions.contains(photo.pathExtension.lowercased()))
        }
        guard whole || marks != nil || settings != nil || !PhotoTexts.inFiles(photo).isEmpty else { return nil }
        var m = own
        m.texts = PhotoTexts(); m.location = nil                // the files' own show through
        if whole || marks != nil {
            let x = marks ?? LibraryMetadata()
            m.rating = x.rating; m.label = x.label; m.keywords = x.keywords
            if x.flag == .reject { m.flag = .reject }
            // regions a file doesn't have (Lightroom can leave them out) stay with the photo
            if !x.faces.isEmpty { m.faces = x.faces + own.faces.filter { f in !x.faces.contains { FaceRects.overlap($0.rect, f.rect) > 0.3 } } }
        }
        return Found(marks: m, settings: settings)
    }
}
