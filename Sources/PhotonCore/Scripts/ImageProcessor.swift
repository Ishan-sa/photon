import CoreGraphics
import CoreImage
import Foundation
import ImageIO

/// File ▸ Scripts ▸ Image Processor: every photo or document as a JPEG, a PSD and a TIFF, any or all of
/// them, each kind in its own folder (JPEG, PSD, TIFF). The files they're made from stay as they are, and
/// a name that's taken gets a number.
public struct ImageProcessor: Codable, Equatable, Sendable {
    /// Resize to Fit: the picture inside these pixels, its proportions kept. A smaller one is enlarged.
    public struct Fit: Codable, Equatable, Sendable {
        public var on = false
        public var width = 1024, height = 1024
        public init(on: Bool = false, width: Int = 1024, height: Int = 1024) { self.on = on; self.width = width; self.height = height }

        func size(for c: DocCanvas) -> (Int, Int)? { on ? FitImage(width: width, height: height, dontEnlarge: false).size(for: c) : nil }
    }

    public enum Kind: String, Codable, CaseIterable, Sendable {
        case jpeg, psd, tiff
        /// The folder its files go in.
        public var folder: String { rawValue.uppercased() }
        var ext: String { self == .jpeg ? "jpg" : self == .tiff ? "tif" : "psd" }
    }

    // File Type, as the dialog opens in Photoshop
    public var jpeg = true
    /// 0–12.
    public var quality = 5
    public var jpegFit = Fit()
    public var convertToSRGB = false
    public var psd = false
    public var psdFit = Fit()
    public var maximizeCompatibility = true
    public var tiff = false
    public var tiffFit = Fit()
    public var lzw = false
    // Preferences
    /// Written in each file; empty keeps what the photo says.
    public var copyright = ""
    public var includeICC = true

    public init() {}

    public var kinds: [Kind] { [jpeg ? .jpeg : nil, psd ? .psd : nil, tiff ? .tiff : nil].compactMap { $0 } }

    public var problem: String? {
        if kinds.isEmpty { return "Choose at least one file type." }
        if !(0...12).contains(quality) { return "The JPEG quality is 0 to 12." }
        for f in [jpeg ? jpegFit : nil, psd ? psdFit : nil, tiff ? tiffFit : nil].compactMap({ $0 }) where f.on {
            if !FitImage.sizes.contains(f.width) || !FitImage.sizes.contains(f.height) { return "Resize to Fit is 1 to 30,000 pixels each way." }
        }
        return nil
    }

    /// Photoshop's 0–12 on the scale Photon's JPEGs go by.
    public static func jpegQuality(_ q: Int) -> Int { 50 + Int((Double(min(max(q, 0), 12)) * 50 / 12).rounded()) }

    public struct Made: Sendable {
        public var source: URL
        public var files: [URL] = []
        /// What the PSD couldn't keep, and Stop steps the action has.
        public var notes: [String] = []
        public var error: String?
    }

    /// Where a source's files go: its own folder, or `folder`, with the folders it was in under `root` when they're kept.
    public struct Destination: Sendable {
        /// nil: Save in same location.
        public var folder: URL?
        /// Keep folder structure: the folder the sources were listed from.
        public var root: URL?
        public init(_ folder: URL? = nil, keeping root: URL? = nil) { self.folder = folder; self.root = root }

        func folder(for u: URL, home: URL?) throws -> URL {
            guard let folder else {
                guard let home else { throw DocExporter.Failure("It has never been saved, so it has no folder of its own. Choose one.") }
                return home
            }
            let own = u.standardizedFileURL.deletingLastPathComponent()
            guard let root else { return folder }
            let a = root.standardizedFileURL.pathComponents, b = own.pathComponents
            guard b.count >= a.count, Array(b.prefix(a.count)) == a else { return folder }
            return b.dropFirst(a.count).reduce(folder) { $0.appendingPathComponent($1, isDirectory: true) }
        }
    }

    /// Does `sources` one after another; one that fails is told of and the rest go on. `progress` says how
    /// many are done and returns false to stop.
    public func run(_ sources: [ContactSheet.Source], to: Destination, action: DocAction? = nil, progress: (Int) -> Bool = { _ in true }) throws -> [Made] {
        if let problem { throw DocExporter.Failure(problem) }
        var out: [Made] = []
        for (n, s) in sources.enumerated() {
            guard progress(n) else { throw CancellationError() }
            autoreleasepool {
                var m = Made(source: s.url)
                do { try process(s, to: to, action: action, &m) } catch { m.error = error.localizedDescription }
                out.append(m)
            }
        }
        _ = progress(sources.count)
        return out
    }

    private func process(_ s: ContactSheet.Source, to: Destination, action: DocAction?, _ m: inout Made) throws {
        let o = try OpenedSource(s)
        let folder = try to.folder(for: s.url, home: o.home)
        if let action {                                        // Photoshop runs it before saving
            var ctx = DocActionContext(doc: o.doc, package: o.package, exportFolder: folder, exportName: o.stem)
            try DocActionPlayer.play(action, &ctx)
            o.doc = ctx.doc
            m.files += ctx.exported; m.notes += ctx.notes
        }
        for k in kinds {
            let dir = folder.appendingPathComponent(k.folder, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            var doc = o.doc
            if let (w, h) = (k == .jpeg ? jpegFit : k == .psd ? psdFit : tiffFit).size(for: doc.canvas) { doc = DocumentOps.resizeImage(doc, width: w, height: h) }
            m.files.append(try save(doc, k, from: o, in: dir, notes: &m.notes))
        }
    }

    /// Writes `doc` in `dir` under its source's name, or that and a number.
    func save(_ doc: PhotonDocument, _ k: Kind, from o: OpenedSource, in dir: URL, notes: inout [String]) throws -> URL {
        let large = k == .psd && PSDExport.needsLarge(doc.canvas)
        let url = DocActionPlayer.uniqueURL(dir.appendingPathComponent(o.stem).appendingPathExtension(large ? "psb" : k.ext))
        try SafeFiles.checkOutput(url, madeFrom: o.originals)
        let renderer = DocumentRenderer(package: o.package)
        if k == .psd {
            notes += try PSDExport.write(doc, renderer: renderer, to: url, copyright: copyright, profile: includeICC, compatible: maximizeCompatibility).notes
        } else {
            if k == .tiff, doc.canvas.isFloat, !copyright.isEmpty { notes.append("\(url.lastPathComponent): a 32-bit TIFF is written without the copyright notice.") }
            try picture(doc, k, renderer, facts: o.photo).write(to: url, options: .atomic)
        }
        return url
    }

    /// A JPEG or TIFF of the flattened document, with the photo's own metadata.
    private func picture(_ doc: PhotonDocument, _ k: Kind, _ renderer: DocumentRenderer, facts: URL) throws -> Data {
        var o = ExportOptions()
        o.format = k == .jpeg ? .jpeg : .tiff
        o.bitDepth = k == .jpeg ? 8 : doc.canvas.bitDepth
        o.convertsInk = k == .jpeg && convertToSRGB
        let cg: CGImage?
        if k == .tiff, doc.canvas.isFloat {
            o.colorProfile = .sRGB
            cg = nil
        } else if doc.canvas.isCMYK, o.convertsInk != true {
            cg = DocExporter.render(doc, renderer: renderer, width: doc.canvas.width, options: o)
        } else {
            var img = renderer.picture(doc, scale: 1)
            if doc.canvas.isFloat { img = (doc.canvas.floatPreview ?? FloatPreview()).shown(img) }
            if k == .jpeg { img = img.composited(over: CIImage(color: .white).cropped(to: img.extent)) }
            let space = k == .jpeg && convertToSRGB ? DocColorSpace.sRGB : doc.canvas.lookSpace
            cg = o.bitDepth == 16 ? renderer.cgImage(img, format: DocPixelFormat(space: space, bits: 16)) : renderer.cgImage(img, colorSpace: space)
        }
        guard let cg else {
            guard doc.canvas.isFloat else { throw DocExporter.Failure("The document couldn't be rendered.") }
            let data = try FloatFiles.encoded(doc, renderer: renderer, format: .tiff, scale: 1, profile: .sRGB).data
            return includeICC ? data : Self.withoutProfile(data)
        }
        var props = Self.metadata(facts)
        props.merge(DocExporter.metadata(doc, size: CGSize(width: cg.width, height: cg.height))) { $1 }
        if !copyright.isEmpty { PhotoTexts(copyright: copyright).write(into: &props) }
        let data = ImageWriter.encode(cg, format: o.format, quality: Self.jpegQuality(quality), metadata: props, tiffCompression: lzw ? 5 : 1)
        return includeICC ? data : Self.withoutProfile(data)
    }

    /// The photo's camera, lens, date and words, without what belongs to its own pixels.
    static func metadata(_ photo: URL) -> [CFString: Any] {
        guard let src = CGImageSourceCreateWithURL(photo as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else { return [:] }
        var out: [CFString: Any] = [:]
        for k in [kCGImagePropertyExifDictionary, kCGImagePropertyIPTCDictionary, kCGImagePropertyGPSDictionary, kCGImagePropertyTIFFDictionary, kCGImagePropertyExifAuxDictionary] { out[k] = p[k] }
        if var t = out[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            for k in [kCGImagePropertyTIFFOrientation, kCGImagePropertyTIFFCompression, kCGImagePropertyTIFFPhotometricInterpretation, kCGImagePropertyTIFFXResolution, kCGImagePropertyTIFFYResolution,
                      kCGImagePropertyTIFFResolutionUnit, kCGImagePropertyTIFFTileWidth, kCGImagePropertyTIFFTileLength] { t[k] = nil }
            out[kCGImagePropertyTIFFDictionary] = t
        }
        if var e = out[kCGImagePropertyExifDictionary] as? [CFString: Any] {
            for k in [kCGImagePropertyExifPixelXDimension, kCGImagePropertyExifPixelYDimension, kCGImagePropertyExifColorSpace] { e[k] = nil }
            out[kCGImagePropertyExifDictionary] = e
        }
        PhotoTexts.inFiles(photo).write(into: &out)
        return out
    }

    /// The same file with its ICC profile taken out: a JPEG's APP2 segments, a TIFF's tag 34675.
    static func withoutProfile(_ d: Data) -> Data {
        var b = [UInt8](d)
        guard b.count > 8 else { return d }
        if b[0] == 0xFF, b[1] == 0xD8 {
            var out = Array(b[0..<2]), p = 2
            while p + 4 <= b.count, b[p] == 0xFF, b[p + 1] != 0xDA {
                let end = min(p + 2 + (Int(b[p + 2]) << 8 | Int(b[p + 3])), b.count)
                let isICC = b[p + 1] == 0xE2 && end - p > 16 && b[(p + 4)..<(p + 15)].elementsEqual("ICC_PROFILE".utf8)
                if !isICC { out += b[p..<end] }
                p = end
            }
            return Data(out + b[p...])
        }
        let little = b[0] == 0x49
        func n(_ at: Int, _ size: Int) -> Int { (0..<size).reduce(0) { $0 | Int(b[at + $1]) << (8 * (little ? $1 : size - 1 - $1)) } }
        guard n(2, 2) == 42 else { return d }
        let ifd = n(4, 4)
        guard ifd + 2 <= b.count else { return d }
        let count = n(ifd, 2), end = ifd + 2 + count * 12
        guard end + 4 <= b.count, let at = (0..<count).map({ ifd + 2 + $0 * 12 }).first(where: { n($0, 2) == 34675 }) else { return d }
        // the profile's own bytes go blank, and the tags after it move up one
        let length = n(at + 4, 4), from = n(at + 8, 4)
        if length > 4, from + length <= b.count { for i in from..<(from + length) { b[i] = 0 } }
        for i in at..<(end + 4 - 12) { b[i] = b[i + 12] }
        for i in (end + 4 - 12)..<(end + 4) { b[i] = 0 }
        for i in 0..<2 { b[ifd + i] = UInt8(truncatingIfNeeded: (count - 1) >> (8 * (little ? i : 1 - i))) }
        return Data(b)
    }
}

extension PSDExport {
    /// A PSD with a copyright notice of its own, without its profile, or without the picture of all its
    /// layers together (Maximize Compatibility off: smaller, and blank or wrong in programs that don't read layers well).
    static func write(_ doc: PhotonDocument, renderer: DocumentRenderer, to url: URL, copyright: String, profile: Bool, compatible: Bool) throws -> Report {
        try autoreleasepool {
            var (f, report) = try file(doc, renderer: renderer, large: isLarge(url))
            if !profile { f.resources.removeAll { $0.id == 0x040F } }
            if !copyright.isEmpty {
                let m = CGImageMetadataCreateMutable()
                CGImageMetadataSetValueWithPath(m, nil, "dc:rights" as CFString, copyright as CFString)
                CGImageMetadataSetValueWithPath(m, nil, "xmpRights:Marked" as CFString, "True" as CFString)
                if let x = CGImageMetadataCreateXMPData(m, nil) as Data? { f.resources.append((0x0424, x)) }
                f.resources.append((0x040A, Data([1])))                                    // the © beside its name in Photoshop
            }
            if !compatible, !f.layers.isEmpty, f.depth <= 16 {
                f.composite = blank(f, lab: doc.canvas.isLab)
                if let i = f.resources.firstIndex(where: { $0.id == 0x0421 }), f.resources[i].data.count > 4 { f.resources[i].data[4] = 0 }     // version info: it has no real merged picture
            }
            try f.write(to: url)
            report.bytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
            MemoryRelief.soon()
            return report
        }
    }

    /// White, run-length encoded.
    private static func blank(_ f: PSDFile, lab: Bool) -> Data {
        let bytes = f.width * f.depth / 8
        func row(_ v: UInt8) -> [UInt8] {
            stride(from: 0, to: bytes, by: 128).flatMap { at -> [UInt8] in
                let n = min(128, bytes - at)
                return n == 1 ? [0, v] : [UInt8(257 - n), v]
            }
        }
        let count = UInt32(row(255).count).bigEndian
        var out = Data([0, 1])
        withUnsafeBytes(of: count) { c in
            let size = f.large ? Array(c) : Array(c.suffix(2))
            for _ in 0..<(f.height * f.channels) { out.append(contentsOf: size) }
        }
        for c in 0..<f.channels {
            let r = row(lab && (c == 1 || c == 2) ? 128 : 255)                     // Lab's a and b are neutral in the middle
            for _ in 0..<f.height { out.append(contentsOf: r) }
        }
        return out
    }
}
