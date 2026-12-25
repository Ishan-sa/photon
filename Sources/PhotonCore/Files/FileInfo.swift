import Foundation
import ImageIO

/// File ▸ File Info…: what a document says about itself. A document made from a photo starts with the
/// photo's; it goes into the files the document is exported to, and to and from a PSD, as XMP and IPTC.
public struct FileInfo: Codable, Equatable, Sendable {
    public enum CopyrightStatus: String, Codable, CaseIterable, Sendable {
        case unknown, copyrighted, publicDomain
        public var label: String {
            switch self {
            case .unknown: "Unknown"
            case .copyrighted: "Copyrighted"
            case .publicDomain: "Public Domain"
            }
        }
    }

    /// The text fields, by the name the commands use, with File Info's label, its pane and where XMP keeps them.
    public enum Field: String, CaseIterable, Codable, Sendable {
        case title, author, authorTitle, description, descriptionWriter, copyrightNotice, copyrightURL
        case headline, dateCreated, sublocation, city, state, country, credit, source, instructions, jobName, usageTerms
        case address, contactCity, contactState, postalCode, contactCountry, phone, email, website

        public var label: String {
            switch self {
            case .title: "Document Title"
            case .author: "Author"
            case .authorTitle: "Author Title"
            case .description: "Description"
            case .descriptionWriter: "Description Writer"
            case .copyrightNotice: "Copyright Notice"
            case .copyrightURL: "Copyright Info URL"
            case .headline: "Headline"
            case .dateCreated: "Date Created"
            case .sublocation: "Sublocation"
            case .city: "City"
            case .state: "State/Province"
            case .country: "Country"
            case .credit: "Credit Line"
            case .source: "Source"
            case .instructions: "Instructions"
            case .jobName: "Job Identifier"
            case .usageTerms: "Rights Usage Terms"
            case .address: "Address"
            case .contactCity: "City"
            case .contactState: "State/Province"
            case .postalCode: "Postal Code"
            case .contactCountry: "Country"
            case .phone: "Phone(s)"
            case .email: "Email(s)"
            case .website: "Website(s)"
            }
        }

        enum Kind { case text, language, list }
        var xmp: (path: String, kind: Kind) {
            switch self {
            case .title: ("dc:title", .language)
            case .author: ("dc:creator", .list)
            case .authorTitle: ("photoshop:AuthorsPosition", .text)
            case .description: ("dc:description", .language)
            case .descriptionWriter: ("photoshop:CaptionWriter", .text)
            case .copyrightNotice: ("dc:rights", .language)
            case .copyrightURL: ("xmpRights:WebStatement", .text)
            case .headline: ("photoshop:Headline", .text)
            case .dateCreated: ("photoshop:DateCreated", .text)
            case .sublocation: ("Iptc4xmpCore:Location", .text)
            case .city: ("photoshop:City", .text)
            case .state: ("photoshop:State", .text)
            case .country: ("photoshop:Country", .text)
            case .credit: ("photoshop:Credit", .text)
            case .source: ("photoshop:Source", .text)
            case .instructions: ("photoshop:Instructions", .text)
            case .jobName: ("photoshop:TransmissionReference", .text)
            case .usageTerms: ("xmpRights:UsageTerms", .language)
            case .address: ("CiAdrExtadr", .text)
            case .contactCity: ("CiAdrCity", .text)
            case .contactState: ("CiAdrRegion", .text)
            case .postalCode: ("CiAdrPcode", .text)
            case .contactCountry: ("CiAdrCtry", .text)
            case .phone: ("CiTelWork", .text)
            case .email: ("CiEmailWork", .text)
            case .website: ("CiUrlWork", .text)
            }
        }
        /// Part of the creator's contact info, which XMP keeps together.
        var isContact: Bool { !xmp.path.contains(":") }
    }

    private var texts: [String: String] = [:]
    public var keywords: [String] = [] { didSet { keywords = LibraryMetadata.cleanKeywords(keywords) } }
    /// Stars, 0…5.
    public var rating = 0 { didSet { rating = LibraryMetadata.clamp(rating) } }
    public var copyrightStatus = CopyrightStatus.unknown

    public init() {}

    public subscript(f: Field) -> String {
        get { texts[f.rawValue] ?? "" }
        set { texts[f.rawValue] = newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : newValue }
    }

    public var isEmpty: Bool { self == FileInfo() }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        texts = (try? c.decodeIfPresent([String: String].self, forKey: .texts)) ?? [:]
        keywords = LibraryMetadata.cleanKeywords((try? c.decodeIfPresent([String].self, forKey: .keywords)) ?? [])
        rating = LibraryMetadata.clamp((try? c.decodeIfPresent(Int.self, forKey: .rating)) ?? 0)
        copyrightStatus = (try? c.decodeIfPresent(CopyrightStatus.self, forKey: .copyrightStatus)) ?? .unknown
    }

    // MARK: XMP

    public init(xmp meta: CGImageMetadata) {
        func words(_ v: Any?) -> String? {
            if let s = v as? String { return s }
            if let n = v as? NSNumber { return n.stringValue }
            guard let l = v as? [Any], let first = l.first else { return nil }
            if CFGetTypeID(first as CFTypeRef) == CGImageMetadataTagGetTypeID() { return words(CGImageMetadataTagCopyValue(first as! CGImageMetadataTag)) }
            return words(first)
        }
        func value(_ path: String) -> Any? { CGImageMetadataCopyTagWithPath(meta, nil, path as CFString).flatMap { CGImageMetadataTagCopyValue($0) } }
        for f in Field.allCases where !f.isContact {
            let spoken = f.xmp.kind == .language ? CGImageMetadataCopyStringValueWithPath(meta, nil, (f.xmp.path + "[x-default]") as CFString) as String? : nil
            if let s = spoken ?? words(value(f.xmp.path)) { self[f] = s }
        }
        if let contact = value("Iptc4xmpCore:CreatorContactInfo") as? [String: Any] {
            for f in Field.allCases where f.isContact {
                guard let v = contact[f.xmp.path] ?? contact["Iptc4xmpCore:" + f.xmp.path] else { continue }
                if CFGetTypeID(v as CFTypeRef) == CGImageMetadataTagGetTypeID() { self[f] = words(CGImageMetadataTagCopyValue(v as! CGImageMetadataTag)) ?? "" } else { self[f] = words(v) ?? "" }
            }
        }
        if let l = value("dc:subject") as? [Any] { keywords = LibraryMetadata.cleanKeywords(l.compactMap { words([$0]) }) }
        rating = LibraryMetadata.clamp(words(value("xmp:Rating")).flatMap { Double($0) }.map { Int($0) } ?? 0)
        switch words(value("xmpRights:Marked"))?.lowercased() {
        case "true", "1": copyrightStatus = .copyrighted
        case "false", "0": copyrightStatus = .publicDomain
        default: break
        }
    }

    public init?(packet: Data) {
        guard let m = CGImageMetadataCreateFromXMPData(packet as CFData) else { return nil }
        self.init(xmp: m)
    }

    /// The whole of it as an XMP packet: a PSD's, and what an export's own metadata is joined with.
    public func packet() -> Data {
        func esc(_ s: String) -> String {
            let plain = String(String.UnicodeScalarView(s.unicodeScalars.filter { $0.value >= 32 || $0 == "\n" || $0 == "\t" }))      // XML has no place for the others
            return plain.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
        }
        var body = ""
        for f in Field.allCases where !f.isContact && !self[f].isEmpty {
            let (p, kind) = f.xmp, t = esc(self[f])
            switch kind {
            case .text: body += "<\(p)>\(t)</\(p)>\n"
            case .language: body += "<\(p)><rdf:Alt><rdf:li xml:lang=\"x-default\">\(t)</rdf:li></rdf:Alt></\(p)>\n"
            case .list: body += "<\(p)><rdf:Seq><rdf:li>\(t)</rdf:li></rdf:Seq></\(p)>\n"
            }
        }
        let contact = Field.allCases.filter { $0.isContact && !self[$0].isEmpty }
        if !contact.isEmpty {
            body += "<Iptc4xmpCore:CreatorContactInfo rdf:parseType=\"Resource\">\n" + contact.map { "<Iptc4xmpCore:\($0.xmp.path)>\(esc(self[$0]))</Iptc4xmpCore:\($0.xmp.path)>\n" }.joined()
                + "</Iptc4xmpCore:CreatorContactInfo>\n"
        }
        if !keywords.isEmpty { body += "<dc:subject><rdf:Bag>" + keywords.map { "<rdf:li>\(esc($0))</rdf:li>" }.joined() + "</rdf:Bag></dc:subject>\n" }
        if rating > 0 { body += "<xmp:Rating>\(rating)</xmp:Rating>\n" }
        if copyrightStatus != .unknown { body += "<xmpRights:Marked>\(copyrightStatus == .copyrighted ? "True" : "False")</xmpRights:Marked>\n" }
        return Data("""
        <?xpacket begin="\u{FEFF}" id="W5M0MpCehiHzreSzNTczkc9d"?>
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
        <rdf:Description rdf:about="" xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmlns:xmpRights="http://ns.adobe.com/xap/1.0/rights/" \
        xmlns:photoshop="http://ns.adobe.com/photoshop/1.0/" xmlns:Iptc4xmpCore="http://iptc.org/std/Iptc4xmpCore/1.0/xmlns/">
        \(body)</rdf:Description>
        </rdf:RDF></x:xmpmeta>
        <?xpacket end="w"?>
        """.utf8)
    }

    // MARK: Files

    /// What a photo says about itself: its marks and words here, else its `.xmp`'s and its own. nil: nothing.
    public static func of(_ photo: URL) -> FileInfo? {
        let file = VirtualCopy.master(of: photo)
        var info = FileInfo()
        if let src = CGImageSourceCreateWithURL(file as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
           let m = CGImageSourceCopyMetadataAtIndex(src, 0, nil) { info = FileInfo(xmp: m) }
        if let s = LibraryMetadataXMP.sidecar(for: file), let d = try? Data(contentsOf: s), let beside = FileInfo(packet: d) {
            for f in Field.allCases where !beside[f].isEmpty { info[f] = beside[f] }
            if beside.copyrightStatus != .unknown { info.copyrightStatus = beside.copyrightStatus }
        }
        let marks = LibraryMetadataXMP.shown(for: photo)
        info.rating = marks.rating
        if !marks.keywords.isEmpty { info.keywords = marks.keywords }
        for (text, f) in [(marks.texts.title, Field.title), (marks.texts.caption, .description), (marks.texts.creator, .author), (marks.texts.copyright, .copyrightNotice)] {
            if let text { info[f] = text }                      // an emptied one is taken away
        }
        return info.isEmpty ? nil : info
    }

    /// Puts it in an export's metadata: IPTC and TIFF for programs that read those, and the packet, which has all of it.
    func write(into props: inout [CFString: Any]) {
        guard !isEmpty else { return }
        func text(_ f: Field) -> String? { self[f].isEmpty ? nil : self[f] }
        PhotoTexts(title: text(.title), caption: text(.description), creator: text(.author), copyright: text(.copyrightNotice)).write(into: &props)
        var iptc = props[kCGImagePropertyIPTCDictionary] as? [CFString: Any] ?? [:]
        for (f, k) in [(Field.headline, kCGImagePropertyIPTCHeadline), (.city, kCGImagePropertyIPTCCity), (.state, kCGImagePropertyIPTCProvinceState),
                       (.country, kCGImagePropertyIPTCCountryPrimaryLocationName), (.sublocation, kCGImagePropertyIPTCSubLocation), (.credit, kCGImagePropertyIPTCCredit),
                       (.source, kCGImagePropertyIPTCSource), (.instructions, kCGImagePropertyIPTCSpecialInstructions), (.jobName, kCGImagePropertyIPTCOriginalTransmissionReference),
                       (.descriptionWriter, kCGImagePropertyIPTCWriterEditor)] {
            if let t = text(f) { iptc[k] = t }
        }
        if let t = text(.authorTitle) { iptc[kCGImagePropertyIPTCBylineTitle] = [t] }
        if !keywords.isEmpty { iptc[kCGImagePropertyIPTCKeywords] = keywords }
        if rating > 0 { iptc[kCGImagePropertyIPTCStarRating] = rating }
        props[kCGImagePropertyIPTCDictionary] = iptc.isEmpty ? nil : iptc
        props[ImageWriter.infoKey] = packet()
    }
}
