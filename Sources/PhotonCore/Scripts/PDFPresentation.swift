import CoreGraphics
import CoreImage
import CoreText
import Foundation

/// File ▸ Automate ▸ PDF Presentation: pictures as the pages of one PDF, each page as large as its picture
/// is printed. With Include, lines under the picture on the background. Save As ▸ Presentation opens full
/// screen, turns its own pages and moves from one to the next with a transition.
public struct PDFPresentation: Codable, Equatable, Sendable {
    public enum Background: String, Codable, CaseIterable, Sendable {
        case white, gray, black
        public var label: String { rawValue.capitalized }
        var level: CGFloat { self == .white ? 1 : self == .gray ? 0.5 : 0 }
        var text: CGFloat { self == .black ? 1 : 0 }
    }
    /// Photoshop's Include, in its order. Annotations aren't here: a Photon document's notes stay in it.
    public enum Include: String, Codable, CaseIterable, Sendable {
        case filename, `extension`, title, description, author, copyright, exif
        public var label: String { self == .exif ? "EXIF Info" : rawValue.capitalized }
    }
    /// Photoshop's Transition menu.
    public enum Transition: String, Codable, CaseIterable, Sendable {
        case none, blindsHorizontal, blindsVertical, boxIn, boxOut, dissolve, glitterDown, glitterRight, glitterRightDown, random
        case splitHorizontalIn, splitHorizontalOut, splitVerticalIn, splitVerticalOut, wipeDown, wipeLeft, wipeRight, wipeUp

        public var label: String {
            rawValue.reduce(into: "") { s, c in if c.isUppercase { s += " " }; s.append(s.isEmpty ? Character(c.uppercased()) : c) }
        }
        public var cliName: String { rawValue.reduce(into: "") { s, c in if c.isUppercase { s += "-" }; s += c.lowercased() } }

        /// The page's /Trans. Angles go against the clock from pointing right.
        var pdf: String? {
            switch self {
            case .none, .random: nil
            case .blindsHorizontal: "/S /Blinds /Dm /H"
            case .blindsVertical: "/S /Blinds /Dm /V"
            case .boxIn: "/S /Box /M /I"
            case .boxOut: "/S /Box /M /O"
            case .dissolve: "/S /Dissolve"
            case .glitterDown: "/S /Glitter /Di 270"
            case .glitterRight: "/S /Glitter /Di 0"
            case .glitterRightDown: "/S /Glitter /Di 315"
            case .splitHorizontalIn: "/S /Split /Dm /H /M /I"
            case .splitHorizontalOut: "/S /Split /Dm /H /M /O"
            case .splitVerticalIn: "/S /Split /Dm /V /M /I"
            case .splitVerticalOut: "/S /Split /Dm /V /M /O"
            case .wipeDown: "/S /Wipe /Di 270"
            case .wipeLeft: "/S /Wipe /Di 180"
            case .wipeRight: "/S /Wipe /Di 0"
            case .wipeUp: "/S /Wipe /Di 90"
            }
        }
    }

    public var background = Background.white
    public var include: Set<Include> = []
    /// Points.
    public var fontSize = 12.0
    /// Save As: Presentation; off, Multi-Page Document.
    public var presentation = false
    /// Advance Every … Seconds; nil waits for a click.
    public var advance: Double? = 5
    public var transition = Transition.none
    /// 0–12, for the pictures' JPEGs.
    public var quality = 10

    public init() {}

    public var problem: String? {
        guard fontSize.isFinite, fontSize >= 4, fontSize <= 200 else { return "The font size is 4 to 200 points." }
        if presentation, let a = advance, !a.isFinite || a < 1 || a > 3600 { return "Pages advance every 1 to 3,600 seconds." }
        guard (0...12).contains(quality) else { return "The quality is 0 to 12." }
        return nil
    }

    public struct Made: Sendable {
        public var url: URL
        public var pages = 0
        public var failed: [SourceFailure] = []
    }

    /// Writes the PDF. A source that can't be read is left out. `progress` says how many are done and
    /// returns false to stop.
    public func run(_ sources: [ContactSheet.Source], to url: URL, progress: (Int) -> Bool = { _ in true }) throws -> Made {
        if let problem { throw DocExporter.Failure(problem) }
        try SafeFiles.checkOutput(url, madeFrom: sources.map(\.url))
        var made = Made(url: url)
        let data = NSMutableData()
        var first = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let consumer = CGDataConsumer(data: data), let pdf = CGContext(consumer: consumer, mediaBox: &first, [kCGPDFContextCreator: "Photon"] as CFDictionary) else {
            throw DocExporter.Failure("The PDF couldn't be made.")
        }
        for (n, s) in sources.enumerated() {
            guard progress(n) else { throw CancellationError() }
            autoreleasepool {
                do { try page(s, pdf); made.pages += 1 } catch { made.failed.append(SourceFailure(file: s.url, why: error.localizedDescription)) }
            }
        }
        pdf.closePDF()
        guard progress(sources.count) else { throw CancellationError() }
        guard made.pages > 0 else { throw DocExporter.Failure("None of the pictures could be read." + (made.failed.first.map { " \($0.file.lastPathComponent): \($0.why)" } ?? "")) }
        var out = data as Data
        if presentation {
            let pages = (0..<made.pages).map { _ in transition == .random ? Transition.allCases.filter { $0.pdf != nil }.randomElement()! : transition }
            guard let p = PDFSlides.adding(to: out, advance: advance, transitions: pages.map(\.pdf)) else { throw DocExporter.Failure("The presentation's page turning couldn't be added.") }
            out = p
        }
        try out.write(to: url, options: .atomic)
        return made
    }

    /// The lines under a picture.
    func lines(_ s: OpenedSource) -> [String] {
        var out: [String] = []
        let name = s.name as NSString
        if include.contains(.filename) { out.append(include.contains(.extension) ? s.name : name.deletingPathExtension) } else if include.contains(.extension), !name.pathExtension.isEmpty { out.append(name.pathExtension) }
        let words = [Include.title, .description, .author, .copyright].filter(include.contains)
        if !words.isEmpty {
            let own = Sidecar.metadata(for: s.photo)?.texts ?? PhotoTexts(), t = own.over(PhotoTexts.inFiles(s.photo))
            for w in words {
                let v = w == .title ? t.title : w == .description ? t.caption : w == .author ? t.creator : t.copyright
                if let v, !v.isEmpty { out.append(v) }
            }
        }
        if include.contains(.exif) {
            let item = PhotoItem(master: s.photo)
            for c in [Slideshow.Caption.date, .equipment, .exposure] {
                let v = c.text(item, number: 1, of: 1, custom: "")
                if !v.isEmpty { out.append(v) }
            }
        }
        return out
    }

    private func page(_ s: ContactSheet.Source, _ pdf: CGContext) throws {
        let o = try OpenedSource(s, borrowing: true), doc = o.doc, r = DocumentRenderer(package: o.package), c = doc.canvas
        let cg: CGImage
        if let ink = InkFiles.picture(doc, renderer: r, format: .jpeg) { cg = ink } else {
            var img = r.picture(doc, scale: 1)
            if c.isFloat { img = (c.floatPreview ?? FloatPreview()).shown(img) }
            let ground = CIImage(color: CIColor(red: background.level, green: background.level, blue: background.level, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!) ?? .white)
            img = img.composited(over: ground.cropped(to: CGRect(origin: .zero, size: doc.size)))
            guard let p = r.cgImage(img, colorSpace: c.lookSpace) else { throw DocExporter.Failure("It couldn't be drawn.") }
            cg = p
        }
        // as a JPEG inside the PDF, so the file stays small enough to send
        let jpeg = ImageWriter.encode(cg, format: .jpeg, quality: ImageProcessor.jpegQuality(quality), metadata: [:])
        let picture = CGDataProvider(data: jpeg as CFData).flatMap { CGImage(jpegDataProviderSource: $0, decode: nil, shouldInterpolate: true, intent: .defaultIntent) } ?? cg
        let k = 72 / max(c.ppi, 1), w = Double(c.width) * k, h = Double(c.height) * k
        let words = lines(o), step = (fontSize * 1.35).rounded(.up), under = words.isEmpty ? 0 : step * Double(words.count) + fontSize
        var box = CGRect(x: 0, y: 0, width: w, height: h + under)
        pdf.beginPDFPage([kCGPDFContextMediaBox: Data(bytes: &box, count: MemoryLayout<CGRect>.size)] as CFDictionary)
        pdf.setFillColor(gray: background.level, alpha: 1)
        pdf.fill(box)
        pdf.draw(picture, in: CGRect(x: 0, y: under, width: w, height: h))
        let font = CTFontCreateWithName("Helvetica" as CFString, fontSize, nil)
        let attrs = [kCTFontAttributeName: font, kCTForegroundColorAttributeName: CGColor(gray: background.text, alpha: 1)] as CFDictionary
        func line(_ s: String) -> CTLine { CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, s as CFString, attrs)!) }
        for (i, s) in words.enumerated() {
            let one = line(s.replacingOccurrences(of: "\n", with: " ")), shown = CTLineCreateTruncatedLine(one, max(w - fontSize, 1), .end, line("…")) ?? one
            pdf.textPosition = CGPoint(x: (w - CTLineGetTypographicBounds(shown, nil, nil, nil)) / 2, y: under - fontSize / 2 - step * Double(i) - fontSize)
            CTLineDraw(shown, pdf)
        }
        pdf.endPDFPage()
    }
}

/// Full screen, page durations and transitions in a PDF Quartz wrote. It has no way to ask for them, so
/// they're added as the format lets any program change a file: new versions of the pages and the catalog
/// after its end, and a table that says where they are.
enum PDFSlides {
    static func adding(to pdf: Data, advance: Double?, transitions: [String?]) -> Data? {
        let b = [UInt8](pdf)
        func find(_ s: String, from: Int = 0, last: Bool = false) -> Int? {
            let r = pdf.range(of: Data(s.utf8), options: last ? .backwards : [], in: (pdf.startIndex + from)..<pdf.endIndex)
            return r.map { $0.lowerBound - pdf.startIndex }
        }
        /// The number at `at`, spaces before it passed over, and where it ends.
        func number(_ at: Int) -> (Int, Int)? {
            var p = at, v = 0
            while p < b.count, [32, 10, 13].contains(b[p]) { p += 1 }
            let from = p
            while p < b.count, (48...57).contains(b[p]), p - from < 15 { v = v * 10 + Int(b[p]) - 48; p += 1 }
            return p > from ? (v, p) : nil
        }
        guard let sx = find("startxref", last: true), let (table, _) = number(sx + 9), table + 4 < b.count, b[table..<(table + 4)].elementsEqual("xref".utf8),
              let trailer = find("trailer", from: table) else { return nil }
        // object number → where it is
        var at: [Int: Int] = [:], p = table + 4
        while p < trailer, let (first, a) = number(p), let (count, z) = number(a) {
            p = z
            while p < b.count, [32, 10, 13].contains(b[p]) { p += 1 }
            for i in 0..<count {
                guard p + 20 <= b.count, let (offset, _) = number(p) else { return nil }
                if b[p + 17] == UInt8(ascii: "n") { at[first + i] = offset }
                p += 20
            }
        }
        /// An object's dictionary, from << to its >>.
        func dictionary(_ id: Int) -> (text: [UInt8], body: Range<Int>)? {
            guard let o = at[id], let from = find("<<", from: o), from - o < 40 else { return nil }
            var q = from, depth = 0
            while q + 1 < b.count {
                if b[q] == 60, b[q + 1] == 60 { depth += 1; q += 2; continue }
                if b[q] == 62, b[q + 1] == 62 { depth -= 1; q += 2; if depth == 0 { return (Array(b[from..<q]), from..<q) }; continue }
                if b[q] == 40 {                                                    // a string: ( … ) with \) inside
                    var open = 1; q += 1
                    while q < b.count, open > 0 { if b[q] == 92 { q += 1 } else if b[q] == 40 { open += 1 } else if b[q] == 41 { open -= 1 }; q += 1 }
                    continue
                }
                q += 1
            }
            return nil
        }
        func reference(_ key: String, in d: [UInt8]) -> Int? {
            guard let r = Data(d).range(of: Data(key.utf8)) else { return nil }
            let tail = String(decoding: d[r.upperBound...].prefix(24), as: UTF8.self)
            return Int(tail.trimmingCharacters(in: .whitespaces).prefix { $0.isNumber })
        }
        let trail = Array(b[trailer..<sx])
        guard let root = reference("/Root", in: trail), let catalog = dictionary(root),
              let tree = reference("/Pages", in: catalog.text) else { return nil }
        // the pages in order, going down the tree
        func pages(_ id: Int, _ deep: Int = 0) -> [Int]? {
            guard deep < 40, let d = dictionary(id) else { return nil }
            guard let kids = Data(d.text).range(of: Data("/Kids".utf8)) else { return [id] }
            guard let end = d.text[kids.upperBound...].firstIndex(of: UInt8(ascii: "]")) else { return nil }
            let list = String(decoding: d.text[kids.upperBound..<end], as: UTF8.self).split { !$0.isNumber }.compactMap { Int($0) }
            var out: [Int] = []
            for i in stride(from: 0, to: list.count, by: 2) { guard let k = pages(list[i], deep + 1) else { return nil }; out += k }
            return out
        }
        guard let order = pages(tree), order.count == transitions.count else { return nil }

        var out = b, new: [(Int, Int)] = []
        if out.last != 10 { out.append(10) }
        func put(_ id: Int, _ d: [UInt8], _ more: String) {
            new.append((id, out.count))
            out += Array("\(id) 0 obj\n".utf8) + d.dropLast(2) + Array(" \(more) >>\nendobj\n".utf8)
        }
        for (id, t) in zip(order, transitions) {
            guard let d = dictionary(id) else { return nil }
            let words = [advance.map { "/Dur " + String(format: "%g", $0) }, t.map { "/Trans << /Type /Trans /D 1 \($0) >>" }].compactMap { $0 }
            if !words.isEmpty { put(id, d.text, words.joined(separator: " ")) }
        }
        put(root, catalog.text, "/PageMode /FullScreen /ViewerPreferences << /NonFullScreenPageMode /UseNone >>")
        let here = out.count
        out += Array("xref\n0 1\n0000000000 65535 f \n".utf8)
        for (id, o) in new.sorted(by: { $0.0 < $1.0 }) { out += Array("\(id) 1\n\(String(format: "%010d", o)) 00000 n \n".utf8) }
        // the old trailer's own words again, and where its table is
        guard let from = Data(trail).range(of: Data("<<".utf8)), let to = Data(trail).range(of: Data(">>".utf8), options: .backwards) else { return nil }
        out += Array("trailer\n".utf8) + trail[from.lowerBound..<to.lowerBound] + Array(" /Prev \(table) >>\nstartxref\n\(here)\n%%EOF\n".utf8)
        return Data(out)
    }
}
