import CoreGraphics
import Foundation
import ImageIO

// People: the faces on a photo, who they are, and the Metadata Working Group's face regions other apps
// (Lightroom, Bridge, digiKam) read and write in XMP.
//
// Faces Photon finds are kept in its library folder (`FaceIndex`). What somebody says about them goes with the
// photo, in the sidecar's `metadata`: a name, a region drawn by hand, "that's not a face". A name is one of the
// photo's keywords, as in Lightroom: take the keyword off the photo and the face has no name again.

/// A face somebody named, drew or took away.
public struct PhotoFace: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: UUID
    /// Where it is on the photo the way up its file says, before any edit: 0–1 from the top left.
    public var x: Double, y: Double, w: Double, h: Double
    public var name: String?
    /// Drawn by hand, or read from the photo's XMP.
    public var drawn: Bool
    /// Not a face, or one nobody wants to see: kept so it isn't found again.
    public var removed: Bool

    public init(id: UUID = UUID(), rect: CGRect, name: String? = nil, drawn: Bool = false, removed: Bool = false) {
        func r(_ v: CGFloat) -> Double { (min(max(Double(v), 0), 1) * 1e5).rounded() / 1e5 }
        self.id = id; x = r(rect.minX); y = r(rect.minY); w = r(rect.width); h = r(rect.height)
        self.name = name; self.drawn = drawn; self.removed = removed
    }

    public var rect: CGRect { CGRect(x: x, y: y, width: w, height: h) }

    private enum CodingKeys: String, CodingKey { case id, x, y, w, h, name, drawn, removed }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(UUID.self, forKey: .id)) ?? UUID()
        x = try c.decode(Double.self, forKey: .x); y = try c.decode(Double.self, forKey: .y)
        w = try c.decode(Double.self, forKey: .w); h = try c.decode(Double.self, forKey: .h)
        name = try? c.decodeIfPresent(String.self, forKey: .name)
        drawn = (try? c.decodeIfPresent(Bool.self, forKey: .drawn)) ?? false
        removed = (try? c.decodeIfPresent(Bool.self, forKey: .removed)) ?? false
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(x, forKey: .x); try c.encode(y, forKey: .y); try c.encode(w, forKey: .w); try c.encode(h, forKey: .h)
        try c.encodeIfPresent(name, forKey: .name)
        if drawn { try c.encode(drawn, forKey: .drawn) }
        if removed { try c.encode(removed, forKey: .removed) }
    }
}

public enum FaceRects {
    /// How much two places are the same: 0–1.
    public static func overlap(_ a: CGRect, _ b: CGRect) -> Double {
        let i = a.intersection(b)
        guard !i.isNull, a.width > 0, b.width > 0 else { return 0 }
        let n = Double(i.width * i.height)
        return n / (Double(a.width * a.height) + Double(b.width * b.height) - n)
    }

    private static func box(_ a: CGPoint, _ b: CGPoint) -> CGRect { CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y)) }
    /// A place in the file's stored pixels → on the photo the way up it's shown, and back.
    static func upright(_ r: CGRect, _ orientation: Int) -> CGRect {
        box(SensorGeometry.oriented(r.origin, orientation), SensorGeometry.oriented(CGPoint(x: r.maxX, y: r.maxY), orientation))
    }
    static func stored(_ r: CGRect, _ orientation: Int) -> CGRect {
        box(SensorGeometry.unoriented(r.origin, orientation), SensorGeometry.unoriented(CGPoint(x: r.maxX, y: r.maxY), orientation))
    }

    /// Where a place on the photo is once it's edited and cropped: nil when most of it isn't there any more.
    /// `size`: the photo's, the way up its file says.
    public static func edited(_ r: CGRect, size: CGSize, _ e: EditSettings) -> CGRect? {
        let g = SensorGeometry(size: size, orientation: 1, e)
        let c = [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.minX, y: r.maxY), CGPoint(x: r.maxX, y: r.maxY)].map(g.photo)
        var b = CGRect(x: c.map(\.x).min()!, y: c.map(\.y).min()!, width: 0, height: 0)
        b.size = CGSize(width: c.map(\.x).max()! - b.minX, height: c.map(\.y).max()! - b.minY)
        if !e.crop.isFull { b = CGRect(x: (b.minX - e.crop.x) / e.crop.w, y: (b.minY - e.crop.y) / e.crop.h, width: b.width / e.crop.w, height: b.height / e.crop.h) }
        let seen = b.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard !seen.isNull, seen.width * seen.height >= b.width * b.height * 0.5 else { return nil }
        return seen
    }

    /// A box dragged on the edited photo (uncropped) → on the photo as its file has it.
    public static func original(_ r: CGRect, size: CGSize, _ e: EditSettings) -> CGRect {
        let g = SensorGeometry(size: size, orientation: 1, e)
        let c = [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.minX, y: r.maxY), CGPoint(x: r.maxX, y: r.maxY)].map(g.sensor)
        let b = CGRect(x: c.map(\.x).min()!, y: c.map(\.y).min()!, width: c.map(\.x).max()! - c.map(\.x).min()!, height: c.map(\.y).max()! - c.map(\.y).min()!)
        return b.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
    }
}

extension LibraryMetadata {
    /// A face's name, while the photo has it as a keyword.
    public func name(of f: PhotoFace) -> String? {
        guard !f.removed, let n = f.name else { return nil }
        let k = KeywordList.key(n)
        return keywords.first { KeywordList.key($0) == k }
    }

    /// Everybody named on the photo.
    public var people: [String] { Self.cleanKeywords(faces.compactMap { name(of: $0) }) }

    private mutating func dropKeyword(_ name: String?) {
        guard let name, !faces.contains(where: { self.name(of: $0).map(KeywordList.key) == KeywordList.key(name) }) else { return }
        keywords.removeAll { KeywordList.key($0) == KeywordList.key(name) }
    }

    /// Says who a face is (nil: nobody), and puts the name among the keywords.
    public mutating func setName(_ name: String?, of id: UUID, at rect: CGRect) {
        let new = name.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
        let i = faces.firstIndex { $0.id == id }
        let old = i.flatMap { self.name(of: faces[$0]) }
        if let i {
            faces[i].name = new; faces[i].removed = false
        } else if new != nil {
            faces.append(PhotoFace(id: id, rect: rect, name: new))
        }
        if old.map(KeywordList.key) != new.map(KeywordList.key) { dropKeyword(old) }
        if let new { keywords += [new] }
    }

    /// Takes a face away: its name goes, and it isn't found again.
    public mutating func removeFace(_ id: UUID, at rect: CGRect) {
        if let i = faces.firstIndex(where: { $0.id == id }) {
            let old = self.name(of: faces[i])
            faces[i].name = nil; faces[i].removed = true
            dropKeyword(old)
        } else {
            faces.append(PhotoFace(id: id, rect: rect, removed: true))
        }
    }

    /// Keywords renamed or taken away (`KeywordPhotos`), on the faces too.
    public mutating func rename(_ names: [String: String?]) {
        for i in faces.indices { if let n = faces[i].name, let to = names[KeywordList.key(n)] { faces[i].name = to } }
        keywords = KeywordPhotos.changed(keywords, names)
    }
}

// MARK: - XMP

/// Face regions in XMP, as the Metadata Working Group's guidelines have them (`mwg-rs:Regions`): each a centre
/// and a size, in fractions of the file's stored pixels, whatever its Orientation tag says.
public enum FaceRegionsXMP {
    static let ns = "http://www.metadataworkinggroup.com/schemas/regions/", area = "http://ns.adobe.com/xmp/sType/Area#", dim = "http://ns.adobe.com/xap/1.0/sType/Dimensions#"

    private static func fields(_ t: CGImageMetadataTag) -> [String: Any] { CGImageMetadataTagCopyValue(t) as? [String: Any] ?? [:] }
    private static func sub(_ v: Any?) -> [String: Any] {
        guard let v, CFGetTypeID(v as CFTypeRef) == CGImageMetadataTagGetTypeID() else { return [:] }
        return fields(v as! CGImageMetadataTag)
    }
    private static func string(_ v: Any?) -> String? {
        guard let v else { return nil }
        if let s = v as? String { return s }
        guard CFGetTypeID(v as CFTypeRef) == CGImageMetadataTagGetTypeID() else { return nil }
        return CGImageMetadataTagCopyValue(v as! CGImageMetadataTag) as? String
    }

    /// The faces in some XMP. Focus points, bar codes and pets aren't people.
    /// `photo`: the file they're about; without it, the XMP's own word on its orientation goes.
    public static func read(_ meta: CGImageMetadata, of photo: URL? = nil) -> [PhotoFace] {
        let items = list(meta)
        guard !items.isEmpty else { return [] }
        var o = (CGImageMetadataCopyStringValueWithPath(meta, nil, "tiff:Orientation" as CFString) as String?).flatMap { Int($0) } ?? 1
        if let photo {
            let s = shape(of: photo)
            o = s.orientation
            // regions of a picture of another shape: it's been cropped since by something that left them behind
            if let tag = CGImageMetadataCopyTagWithPath(meta, nil, "mwg-rs:Regions" as CFString), case let d = sub(fields(tag)["AppliedToDimensions"]),
               let w = string(d["w"]).flatMap(Double.init), let h = string(d["h"]).flatMap(Double.init), w > 0, h > 0, s.size.width > 0, s.size.height > 0,
               abs(w / h / Double(s.size.width / s.size.height) - 1) > 0.03 { return [] }
        }
        return items.compactMap { t in
            let f = fields(t), a = sub(f["Area"])
            guard string(f["Type"]) ?? "Face" == "Face", string(a["unit"]) ?? "normalized" == "normalized",
                  let x = string(a["x"]).flatMap(Double.init), let y = string(a["y"]).flatMap(Double.init), x.isFinite, y.isFinite else { return nil }
            let d = string(a["d"]).flatMap(Double.init)                                  // a circle
            guard let w = string(a["w"]).flatMap(Double.init) ?? d, let h = string(a["h"]).flatMap(Double.init) ?? d, w > 0, h > 0, w <= 1, h <= 1 else { return nil }
            let r = CGRect(x: x - w / 2, y: y - h / 2, width: w, height: h).intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
            guard !r.isNull, r.width > 0.001, r.height > 0.001 else { return nil }
            let name = string(f["Name"])?.trimmingCharacters(in: .whitespacesAndNewlines)
            return face(r, name: name.flatMap { $0.isEmpty ? nil : $0 }, orientation: o)
        }
    }

    /// A region in the file's stored pixels, as a face on the photo.
    static func face(_ r: CGRect, name: String?, orientation o: Int) -> PhotoFace { PhotoFace(id: stableID(r, name), rect: FaceRects.upright(r, o), name: name, drawn: true) }

    private static func list(_ meta: CGImageMetadata) -> [CGImageMetadataTag] {
        guard let tag = CGImageMetadataCopyTagWithPath(meta, nil, "mwg-rs:Regions" as CFString), let l = fields(tag)["RegionList"],
              CFGetTypeID(l as CFTypeRef) == CGImageMetadataTagGetTypeID() else { return [] }
        return CGImageMetadataTagCopyValue(l as! CGImageMetadataTag) as? [CGImageMetadataTag] ?? []
    }

    /// A photo's stored size and its Orientation tag.
    static func shape(of photo: URL) -> (size: CGSize, orientation: Int) {
        guard let src = CGImageSourceCreateWithURL(photo as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else { return (.zero, 1) }
        let o = (p[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        return (CGSize(width: (p[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue ?? 0, height: (p[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue ?? 0), (1...8).contains(o) ? o : 1)
    }

    /// What goes into a photo's own XMP: the faces with a name, and the drawn ones.
    static func regions(_ m: LibraryMetadata, of photo: URL) -> [Region] {
        let o = shape(of: photo).orientation
        return m.faces.compactMap { f in
            let n = m.name(of: f)
            return f.removed || (n == nil && !f.drawn) ? nil : Region(rect: FaceRects.stored(f.rect, o), name: n)
        }
    }

    /// The faces an export shows, where they are in it. Only the named; not somebody whose keyword stays home.
    static func regions(_ m: LibraryMetadata, on size: CGSize, _ e: EditSettings, keywords: KeywordList) -> [Region] {
        m.faces.compactMap { f in
            guard let n = m.name(of: f), keywords[n]?.export ?? true, let r = FaceRects.edited(f.rect, size: size, e) else { return nil }
            return Region(rect: r, name: n)
        }
    }

    /// Whether some XMP says something else about the faces. No for XMP with regions of other kinds (focus points, pets): that's left as it is.
    static func differ(_ xmp: Data, _ regions: [Region]) -> Bool {
        guard let meta = CGImageMetadataCreateFromXMPData(xmp as CFData) else { return true }
        let tags = list(meta)
        if tags.contains(where: { string(fields($0)["Type"]) ?? "Face" != "Face" }) { return false }
        let there = tags.map { t -> Region in
            let f = fields(t), a = sub(f["Area"]), v = ["x", "y", "w", "h"].map { string(a[$0]).flatMap(Double.init) ?? 0 }
            return Region(rect: CGRect(x: v[0] - v[2] / 2, y: v[1] - v[3] / 2, width: v[2], height: v[3]), name: string(f["Name"]))
        }
        return there.count != regions.count || zip(there, regions).contains { $0.name ?? "" != $1.name ?? "" || FaceRects.overlap($0.rect, $1.rect) < 0.99 }
    }

    /// The same region has the same id every time the file is read.
    private static func stableID(_ r: CGRect, _ name: String?) -> UUID {
        var h: [UInt64] = [0xcbf29ce484222325, 0x84222325cbf29ce4]
        for b in String(format: "%.5f %.5f %.5f %.5f ", r.minX, r.minY, r.width, r.height).utf8 + Array((name ?? "").utf8) {
            h[0] = (h[0] ^ UInt64(b)) &* 0x100000001b3; h[1] = (h[1] ^ UInt64(b &+ 7)) &* 0x100000001b3
        }
        var u = h.withUnsafeBytes { $0.load(as: uuid_t.self) }
        u.6 = (u.6 & 0x0f) | 0x80; u.8 = (u.8 & 0x3f) | 0x80
        return UUID(uuid: u)
    }

    /// One face to write: where it is in the picture's stored pixels, and who.
    public struct Region: Equatable, Sendable {
        public var rect: CGRect, name: String?
        public init(rect: CGRect, name: String?) { self.rect = rect; self.name = name }
    }

    private static func number(_ v: Double) -> String { String(format: "%.5f", v) }
    private static func escape(_ v: String) -> String {
        v.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }

    /// `<mwg-rs:Regions>…`, with its namespaces.
    static func element(_ regions: [Region], size: CGSize) -> String {
        var s = "<mwg-rs:Regions xmlns:mwg-rs=\"\(ns)\" xmlns:stDim=\"\(dim)\" xmlns:stArea=\"\(area)\" rdf:parseType=\"Resource\">\n"
        s += "    <mwg-rs:AppliedToDimensions stDim:w=\"\(Int(size.width))\" stDim:h=\"\(Int(size.height))\" stDim:unit=\"pixel\"/>\n    <mwg-rs:RegionList>\n     <rdf:Bag>\n"
        for r in regions {
            s += "      <rdf:li>\n       <rdf:Description\(r.name.map { " mwg-rs:Name=\"\(escape($0))\"" } ?? "") mwg-rs:Type=\"Face\">\n"
            s += "        <mwg-rs:Area stArea:x=\"\(number(r.rect.midX))\" stArea:y=\"\(number(r.rect.midY))\" stArea:w=\"\(number(r.rect.width))\" stArea:h=\"\(number(r.rect.height))\" stArea:unit=\"normalized\"/>\n"
            s += "       </rdf:Description>\n      </rdf:li>\n"
        }
        return s + "     </rdf:Bag>\n    </mwg-rs:RegionList>\n   </mwg-rs:Regions>"
    }

    /// An XMP packet with only the regions, for ImageIO to merge into a picture.
    static func packet(_ regions: [Region], size: CGSize) -> Data {
        Data("""
        <x:xmpmeta xmlns:x="adobe:ns:meta/">
         <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
          <rdf:Description rdf:about="">
           \(element(regions, size: size))
          </rdf:Description>
         </rdf:RDF>
        </x:xmpmeta>
        """.utf8)
    }

    /// An `.xmp` file's text with these regions in place of its own (none: without any). Nil when there's nowhere to put them.
    static func updating(_ xml: String, _ regions: [Region], size: CGSize) -> String? {
        var s = xml
        // as an element with things in it, an empty one, or one with all of it in attributes
        for p in ["(?s)\\s*<mwg-rs:Regions\\b(?:[^>\"']|\"[^\"]*\"|'[^']*')*(?<!/)>.*?</mwg-rs:Regions>", "(?s)\\s*<mwg-rs:Regions\\b(?:[^>\"']|\"[^\"]*\"|'[^']*')*/>"] {
            while let r = s.range(of: p, options: .regularExpression) { s.removeSubrange(r) }
        }
        guard !regions.isEmpty else { return s }
        guard let start = s.range(of: "<rdf:Description") else { return nil }
        var quote: Character?, i = start.upperBound
        while i < s.endIndex {
            let c = s[i]
            if let q = quote { if c == q { quote = nil } } else if c == "\"" || c == "'" { quote = c } else if c == ">" { break }
            i = s.index(after: i)
        }
        guard i < s.endIndex else { return nil }
        let e = "\n   " + element(regions, size: size)
        if s[s.index(before: i)] == "/" {
            s.replaceSubrange(s.index(before: i)...i, with: ">" + e + "\n  </rdf:Description>")
        } else {
            s.insert(contentsOf: e, at: s.index(after: i))
        }
        return s
    }
}
