import CoreGraphics
import CoreImage
import Foundation

// File ▸ Export ▸ Color Lookup Tables…: what the document's adjustment layers do to a colour, as a
// table other programs read. An even grid of colours goes through the layers as a picture would, with
// 16 bits, in the document's own numbers: the ones Color Lookup and other programs' LUTs work on.

public struct ColorLUTExport: Codable, Equatable, Sendable {
    public enum Format: String, Codable, CaseIterable, Sendable {
        case threeDL = "3dl", cube, csp, icc
        public var label: String { self == .icc ? "ICC Profile" : rawValue.uppercased() }
        public var fileExtension: String { rawValue }
    }

    /// The Quality pop-up: grid points a side.
    public enum Quality: Int, CaseIterable, Sendable {
        case low = 16, medium = 32, high = 64, maximum = 256
        public var label: String { switch self { case .low: "Low"; case .medium: "Medium"; case .high: "High"; case .maximum: "Maximum" } }
    }

    public static let gridRange = 2...256

    public var description = ""
    public var copyright = ""
    /// Points a side of the table.
    public var gridPoints = 32
    public var formats: Set<Format> = Set(Format.allCases)
    /// Use File Extension Lower Case.
    public var lowercaseExtension = true
    public init() {}

    /// Why `doc` can't be exported at all; nil when it can.
    public static func problem(_ doc: PhotonDocument) -> String? {
        guard doc.canvas.isRGB, !doc.canvas.isFlat, !doc.canvas.isMultichannel else { return "A lookup table maps red, green and blue: change the document's mode to RGB Color first." }
        if doc.canvas.isFloat { return "A lookup table goes from black to white, and a 32-bit document's light doesn't stop there: change it to 16 or 8 bits first." }
        return doc.allLayers.contains { if case .adjustment = $0.content { return true }; return false } ? nil : "The document has no adjustment layers to export."
    }

    // MARK: The layers

    /// The document with only what a table can hold, and what was left out of it.
    static func pointwise(_ doc: PhotonDocument) -> (doc: PhotonDocument, notes: [String], count: Int, pictures: Int) {
        var notes: [String] = [], count = 0, other = 0
        func walk(_ ls: [DocLayer], top: Bool) -> [DocLayer] {
            var out: [DocLayer] = []
            var base: DocLayer?, picture: UUID?                // the layer clipped ones are on; the lowest one with a picture
            for var l in ls {
                if !l.clipped { base = l }
                guard l.visible else { continue }
                if l.mask.map({ $0.enabled && !$0.mask.isTrivial }) == true || l.vectorMask != nil {
                    var named = false
                    if case .adjustment = l.content { named = true }
                    if l.isGroup, holdsAdjustments(l) { named = true }
                    if named { notes.append("“\(l.name)”: its mask is left out, since a table can't tell where in the picture a colour is.") }
                }
                l.mask = nil; l.vectorMask = nil; l.styles = []; l.filters = []; l.filterMask = nil
                switch l.content {
                case .group(var g):
                    g.children = walk(g.children, top: false)
                    guard !g.children.isEmpty else { continue }
                    if !g.passThrough { notes.append("“\(l.name)”: its layers work on everything below the group here, as with Pass Through.") }
                    g.passThrough = true; g.artboard = nil
                    l.content = .group(g); l.clipped = false
                    out.append(l)
                case .adjustment(var a):
                    if l.clipped {
                        // clipped to the picture itself it changes the picture; to a layer over it, only that layer
                        var onPicture = false
                        if let base, case .adjustment = base.content { onPicture = base.visible } else { onPicture = base == nil || top && base?.id == picture }
                        guard onPicture else { notes.append("“\(l.name)” is left out: it is clipped to “\(base?.name ?? "a layer")” and changes only that."); continue }
                        l.clipped = false
                    }
                    if case .retouch = a { notes.append("“\(l.name)” is left out: it moves pixels about."); continue }
                    if case .develop(var d) = a, d.light.texture != 0 || d.light.clarity != 0 || d.light.dehaze != 0 || d.light.highlights != 0 || d.light.shadows != 0 {
                        if d.light.texture != 0 || d.light.clarity != 0 || d.light.dehaze != 0 {
                            notes.append("“\(l.name)”: Texture, Clarity and Dehaze are left out, since they go by what is around a pixel.")
                            d.light.texture = 0; d.light.clarity = 0; d.light.dehaze = 0
                            a = .develop(d)
                        }
                        if d.light.highlights != 0 || d.light.shadows != 0 {
                            notes.append("“\(l.name)”: Highlights and Shadows are left out, since they go by what is around a pixel.")
                            d.light.highlights = 0; d.light.shadows = 0
                            a = .develop(d)
                        }
                    }
                    if case .colorLookup(var c) = a { c.dither = false; a = .colorLookup(c) }
                    if l.blend == .dissolve { notes.append("“\(l.name)”: Dissolve is random, so it counts as Normal."); l.blend = .normal }
                    l.content = .adjustment(a)
                    out.append(l)
                    count += 1
                default:
                    if picture != nil || !top { other += 1 }
                    if picture == nil, !l.clipped { picture = l.id }
                }
            }
            return out
        }
        var d = doc.composed().holding([])
        d.layers = walk(doc.composed().layers, top: true)
        d.source = nil
        return (d, notes, count, other)
    }

    private static func holdsAdjustments(_ l: DocLayer) -> Bool {
        l.children.contains { c in if case .adjustment = c.content { return c.visible }; return holdsAdjustments(c) }
    }

    /// The layers' effect on `size`³ even colours, red changing fastest, 0…1.
    static func table(_ adjustments: PhotonDocument, size n: Int, renderer: DocumentRenderer) throws -> [Float] {
        // wrapped into a picture that isn't too wide
        let across = max(1, Int(Double(n).squareRoot().rounded(.up))), down = (n + across - 1) / across, w = n * across, h = n * down
        var px = [UInt16](repeating: 65535, count: w * h * 4)
        func offset(_ r: Int, _ g: Int, _ b: Int) -> Int { ((b / across * n + g) * w + b % across * n + r) * 4 }
        for b in 0..<n { for g in 0..<n { for r in 0..<n {
            let o = offset(r, g, b)
            px[o] = UInt16((Double(r) * 65535 / Double(n - 1)).rounded()); px[o + 1] = UInt16((Double(g) * 65535 / Double(n - 1)).rounded()); px[o + 2] = UInt16((Double(b) * 65535 / Double(n - 1)).rounded())
        } } }
        var canvas = DocCanvas(width: w, height: h, ppi: 72, colorSpace: adjustments.canvas.colorSpace, bitDepth: 16)
        canvas.floatPreview = nil
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue)
        let bytes = px.withUnsafeBytes { Data($0) }
        guard let provider = CGDataProvider(data: bytes as CFData),
              let grid = CGImage(width: w, height: h, bitsPerComponent: 16, bitsPerPixel: 64, bytesPerRow: w * 8, space: canvas.colorSpace.cgSpace, bitmapInfo: info, provider: provider,
                                 decode: nil, shouldInterpolate: false, intent: .defaultIntent) else { throw DocExporter.Failure("The table couldn't be made.") }
        let id = try renderer.package.addAsset(image: grid, format: canvas.pixelFormat)
        defer { try? FileManager.default.removeItem(at: renderer.package.assetURL(id)) }
        var d = adjustments
        d.canvas = canvas
        d.layers.insert(DocLayer(.paint(PaintContent(width: w, height: h, transform: .centred(in: canvas), bitmapAssetID: id)), name: "Grid"), at: 0)
        guard let cg = renderer.cgImage(renderer.render(d, scale: 1), format: canvas.pixelFormat),
              let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 16, bytesPerRow: w * 8, space: cg.colorSpace ?? canvas.colorSpace.cgSpace, bitmapInfo: info.rawValue) else {
            throw DocExporter.Failure("The adjustment layers couldn't be drawn.")
        }
        c.setBlendMode(.copy); c.interpolationQuality = .none
        c.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let out = c.data?.assumingMemoryBound(to: UInt16.self) else { throw DocExporter.Failure("The table couldn't be read.") }
        var values = [Float](repeating: 0, count: n * n * n * 3)
        for b in 0..<n { for g in 0..<n { for r in 0..<n {
            let o = offset(r, g, b), i = (r + n * (g + n * b)) * 3
            for k in 0..<3 { values[i + k] = Float(out[o + k]) / 65535 }
        } } }
        return values
    }

    // MARK: Writing

    public struct Made: Sendable {
        public var files: [URL] = []
        /// How many layers with a picture of their own, other than the lowest, were left out.
        public var pictures = 0
        public var picturesNote: String? {
            pictures > 0 ? "\(pictures) layer\(pictures == 1 ? "" : "s") with a picture, type or fill of \(pictures == 1 ? "its" : "their") own \(pictures == 1 ? "is" : "are") left out: only adjustment layers go in a table." : nil
        }
        public var notes: [String] = []
    }

    /// Writes `<name>.cube` and the others into `folder`.
    public func run(_ doc: PhotonDocument, renderer: DocumentRenderer, to folder: URL, name: String, progress: (Int) -> Bool = { _ in true }) throws -> Made {
        if let p = Self.problem(doc) { throw DocExporter.Failure(p) }
        guard Self.gridRange.contains(gridPoints) else { throw DocExporter.Failure("A table has 2 to 256 grid points a side.") }
        guard !formats.isEmpty else { throw DocExporter.Failure("Choose at least one format.") }
        let (d, notes, count, pictures) = Self.pointwise(doc)
        guard count > 0 else { throw DocExporter.Failure((["No adjustment layer can go in a table."] + notes).joined(separator: "\n")) }
        var made = Made()
        made.notes = notes; made.pictures = pictures
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let title = description.isEmpty ? name : description, stem = ArtboardOps.fileName(name)
        var table: (n: Int, values: [Float])?
        for (i, f) in Format.allCases.filter(formats.contains).enumerated() {
            guard progress(i) else { throw CancellationError() }
            // an ICC profile counts its grid points in one byte
            let n = f == .icc ? min(gridPoints, 255) : gridPoints
            if table?.n != n { table = (n, try Self.table(d, size: n, renderer: renderer)) }
            if f == .icc, n != gridPoints { made.notes.append("The ICC profile has 255 grid points, the most one can have.") }
            let url = folder.appendingPathComponent(stem).appendingPathExtension(lowercaseExtension ? f.fileExtension : f.fileExtension.uppercased())
            try SafeFiles.checkOutput(url, madeFrom: doc.sourceFiles)
            try autoreleasepool {
                try Self.data(table!.values, size: n, f, title: title, copyright: copyright).write(to: url, options: .atomic)
            }
            made.files.append(url)
        }
        _ = progress(formats.count)
        return made
    }

    /// `values`: red changing fastest, 0…1.
    static func data(_ values: [Float], size n: Int, _ f: Format, title: String, copyright: String) -> Data {
        switch f {
        case .cube: cube(values, n, title, copyright)
        case .threeDL: threeDL(values, n, title, copyright)
        case .csp: csp(values, n, title, copyright)
        case .icc: icc(values, n, title, copyright)
        }
    }

    private static func line(_ s: String) -> String { s.components(separatedBy: .newlines).joined(separator: " ").replacingOccurrences(of: "\"", with: "'") }

    /// "0.123457" without going through String(format:) for every number of a big table.
    private static func put(_ v: Float, into d: inout [UInt8]) {
        var x = Int((Double(min(max(v, 0), 1)) * 1_000_000).rounded())
        d.append(UInt8(48 + x / 1_000_000)); d.append(46)
        x %= 1_000_000
        var k = 100_000
        while k > 0 { d.append(UInt8(48 + x / k % 10)); k /= 10 }
    }

    private static func triples(_ values: [Float]) -> [UInt8] {
        var d: [UInt8] = []
        d.reserveCapacity(values.count * 9)
        for i in stride(from: 0, to: values.count, by: 3) {
            put(values[i], into: &d); d.append(32); put(values[i + 1], into: &d); d.append(32); put(values[i + 2], into: &d); d.append(10)
        }
        return d
    }

    /// Adobe's Cube LUT 1.0.
    private static func cube(_ v: [Float], _ n: Int, _ title: String, _ copyright: String) -> Data {
        var d = Data("# Created by Photon\n\(copyright.isEmpty ? "" : "# \(line(copyright))\n")TITLE \"\(line(title))\"\nLUT_3D_SIZE \(n)\nDOMAIN_MIN 0.0 0.0 0.0\nDOMAIN_MAX 1.0 1.0 1.0\n".utf8)
        d.append(contentsOf: triples(v))
        return d
    }

    /// Lustre's: a line of 10-bit input points, then 12-bit colours, blue changing fastest.
    private static func threeDL(_ v: [Float], _ n: Int, _ title: String, _ copyright: String) -> Data {
        let mesh = (0..<n).map { String(Int((Double($0) * 1023 / Double(n - 1)).rounded())) }.joined(separator: " ")
        var d = Array("# Created by Photon\n# \(line(title))\n\(copyright.isEmpty ? "" : "# \(line(copyright))\n")\(mesh)\n".utf8)
        d.reserveCapacity(v.count * 5)
        for r in 0..<n { for g in 0..<n { for b in 0..<n {
            let i = (r + n * (g + n * b)) * 3
            for k in 0..<3 { d.append(contentsOf: String(Int((v[i + k] * 4095).rounded())).utf8); d.append(k == 2 ? 10 : 32) }
        } } }
        return Data(d)
    }

    /// Cinespace's, version 1.0: straight curves in front, red changing fastest.
    private static func csp(_ v: [Float], _ n: Int, _ title: String, _ copyright: String) -> Data {
        var d = Data(("CSPLUTV100\n3D\n\nBEGIN METADATA\n\"\(line(title))\"\n\(copyright.isEmpty ? "" : "\"\(line(copyright))\"\n")END METADATA\n\n"
            + String(repeating: "2\n0.0 1.0\n0.0 1.0\n", count: 3) + "\n\(n) \(n) \(n)\n").utf8)
        d.append(contentsOf: triples(v))
        return d
    }

    /// An ICC 2.4 device link, RGB to RGB: a 16-bit table between straight curves.
    private static func icc(_ v: [Float], _ n: Int, _ title: String, _ copyright: String) -> Data {
        func u16(_ x: Int) -> [UInt8] { [UInt8(x >> 8 & 255), UInt8(x & 255)] }
        func u32(_ x: Int) -> [UInt8] { [UInt8(x >> 24 & 255), UInt8(x >> 16 & 255), UInt8(x >> 8 & 255), UInt8(x & 255)] }
        func sig(_ s: String) -> [UInt8] { Array(s.utf8) }
        func ascii(_ s: String) -> [UInt8] { line(s).replacingOccurrences(of: "©", with: "(c)").unicodeScalars.map { $0.isASCII ? UInt8($0.value) : 63 } + [0] }
        /// textDescriptionType: ASCII, Unicode, and an empty Macintosh name.
        func desc(_ s: String) -> [UInt8] {
            let a = ascii(s), u = Array(line(s).utf16) + [0]
            return sig("desc") + u32(0) + u32(a.count) + a + u32(0) + u32(u.count) + u.flatMap { u16(Int($0)) } + u16(0) + [0] + [UInt8](repeating: 0, count: 67)
        }
        var lut = sig("mft2") + u32(0) + [3, 3, UInt8(n), 0]
        for i in 0..<9 { lut += u32(i % 4 == 0 ? 65536 : 0) }                      // no matrix
        lut += u16(2) + u16(2)
        let straight = u16(0) + u16(65535)
        lut += straight + straight + straight
        lut.reserveCapacity(lut.count + v.count * 2 + 12)
        for r in 0..<n { for g in 0..<n { for b in 0..<n {                         // blue fastest
            let i = (r + n * (g + n * b)) * 3
            for k in 0..<3 { let x = Int((min(max(v[i + k], 0), 1) * 65535).rounded()); lut.append(UInt8(x >> 8)); lut.append(UInt8(x & 255)) }
        } } }
        lut += straight + straight + straight
        // what the link was made of: the document's profile in and out
        let step = sig("appl") + sig("none") + [UInt8](repeating: 0, count: 8) + u32(0) + desc("Photon") + desc("RGB")
        let tags: [(String, [UInt8])] = [
            ("desc", desc(title)), ("cprt", sig("text") + u32(0) + ascii(copyright.isEmpty ? "No copyright, use freely" : copyright)),
            ("A2B0", lut), ("pseq", sig("pseq") + u32(0) + u32(2) + step + step),
        ]
        var table = u32(tags.count), body: [UInt8] = []
        let start = 128 + 4 + tags.count * 12
        for (name, bytes) in tags {
            table += sig(name) + u32(start + body.count) + u32(bytes.count)
            body += bytes + [UInt8](repeating: 0, count: (4 - bytes.count % 4) % 4)
        }
        let now = Calendar(identifier: .gregorian).dateComponents(in: TimeZone(identifier: "UTC")!, from: Date())
        var head = u32(start + body.count) + u32(0) + u32(0x0240_0000) + sig("link") + sig("RGB ") + sig("RGB ")
        head += [now.year, now.month, now.day, now.hour, now.minute, now.second].flatMap { u16($0 ?? 0) }
        head += sig("acsp") + sig("APPL") + u32(0) + u32(0) + u32(0) + u32(0) + u32(0) + u32(0)      // platform, flags, maker, model, attributes, intent
        head += u32(0xF6D6) + u32(0x10000) + u32(0xD32D)                          // D50
        head += u32(0)                                                             // creator
        head += [UInt8](repeating: 0, count: 128 - head.count)
        return Data(head + table + body)
    }
}
