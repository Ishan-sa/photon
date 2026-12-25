import CoreGraphics
import CoreImage
import Foundation
import ImageIO

// File ▸ Export ▸ Layers to Files…: each layer as a file of its own. The kinds of file and their
// options are here too, for the other exports that write pictures.

/// A kind of picture file, with the options that kind has.
public struct LayerFileOptions: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case bmp, jpeg, pdf, psd, targa, tiff, png8, png24
        public var label: String {
            switch self {
            case .bmp: "BMP"
            case .jpeg: "JPEG"
            case .pdf: "PDF"
            case .psd: "PSD"
            case .targa: "Targa"
            case .tiff: "TIFF"
            case .png8: "PNG-8"
            case .png24: "PNG-24"
            }
        }
        public var fileExtension: String {
            switch self {
            case .bmp, .pdf, .psd: rawValue
            case .jpeg: "jpg"
            case .targa: "tga"
            case .tiff: "tif"
            case .png8, .png24: "png"
            }
        }
        /// It can be transparent where the picture is.
        public var holdsTransparency: Bool { self != .jpeg && self != .psd }
        /// It can carry an ICC profile.
        public var holdsProfile: Bool { self != .bmp && self != .targa }

        /// "jpg", "png-24", "tga"…
        public static func parse(_ s: String) -> Kind? {
            switch s.lowercased().replacingOccurrences(of: "-", with: "") {
            case "jpg", "jpeg": .jpeg
            case "png", "png24": .png24
            case "tif", "tiff": .tiff
            case "tga", "targa": .targa
            case let k: Kind(rawValue: k)
            }
        }
    }

    public enum Compression: String, Codable, CaseIterable, Sendable {
        case none, lzw, zip
        public var label: String { self == .none ? "None" : rawValue.uppercased() }
        var tiff: Int { self == .none ? 1 : self == .lzw ? 5 : 8 }
    }

    public var kind = Kind.jpeg
    /// 0–12: JPEG, and PDF with JPEG encoding.
    public var quality = 8
    /// Off: what's transparent is white.
    public var transparency = true
    /// PNG.
    public var interlaced = false
    public var includeICC = true
    /// TIFF's Image Compression.
    public var compression = Compression.lzw
    /// PDF's encoding: JPEG, or ZIP, which loses nothing.
    public var pdfJPEG = true
    /// PSD: Maximize Compatibility.
    public var maximizeCompatibility = true

    public init(_ kind: Kind = .jpeg) { self.kind = kind }

    var isTransparent: Bool { transparency && kind.holdsTransparency && !(kind == .pdf && pdfJPEG) }

    /// Writes `doc` flattened (a PSD keeps its layers) to `url`. Returns what the file couldn't keep.
    func write(_ doc: PhotonDocument, renderer: DocumentRenderer, to url: URL) throws -> [String] {
        if kind == .psd { return try PSDExport.write(doc, renderer: renderer, to: url, copyright: "", profile: includeICC, compatible: maximizeCompatibility).notes }
        try data(doc, renderer: renderer).write(to: url, options: .atomic)
        return []
    }

    /// The file's bytes; not for a PSD.
    func data(_ doc: PhotonDocument, renderer: DocumentRenderer) throws -> Data {
        if kind == .tiff, doc.canvas.isFloat {
            let d = try FloatFiles.encoded(doc, renderer: renderer, format: .tiff, scale: 1, profile: .sRGB).data
            return includeICC ? d : ImageProcessor.withoutProfile(d)
        }
        guard let cg = Self.picture(doc, renderer: renderer, inks: kind == .jpeg || kind == .tiff || kind == .pdf, deep: kind == .tiff, transparent: isTransparent) else {
            throw DocExporter.Failure("The picture couldn't be drawn.")
        }
        let meta: [CFString: Any] = [kCGImagePropertyDPIWidth: doc.canvas.ppi, kCGImagePropertyDPIHeight: doc.canvas.ppi]
        switch kind {
        case .jpeg, .tiff:
            let d = ImageWriter.encode(cg, format: kind == .jpeg ? .jpeg : .tiff, quality: ImageProcessor.jpegQuality(quality), metadata: meta, tiffCompression: compression.tiff)
            return includeICC ? d : ImageProcessor.withoutProfile(d)
        case .pdf:
            return try PicturePDF.data([.init(cg, ppi: doc.canvas.ppi)], jpeg: pdfJPEG ? quality : nil, includeICC: includeICC)
        case .png24:
            let d = ImageWriter.encode(cg, format: .png, quality: 100, metadata: meta.merging([kCGImagePropertyPNGDictionary: [kCGImagePropertyPNGInterlaceType: interlaced ? 1 : 0]]) { $1 })
            // for sRGB, ImageIO writes a word that says so and no profile
            return includeICC ? cg.colorSpace.map { PNGProfile.adding($0, to: PNGProfile.without(d)) } ?? d : PNGProfile.without(d)
        case .png8:
            var s = WebSettings(format: .png8)
            s.colors = 256; s.transparency = isTransparent; s.interlaced = interlaced; s.matte = nil
            let space = cg.colorSpace?.model == .rgb ? cg.colorSpace! : CGColorSpace(name: CGColorSpace.sRGB)!
            let d = try WebOptimize.encode(cg, s, space: space).data
            return includeICC ? PNGProfile.adding(space, to: d) : d
        case .bmp, .targa:
            let out = NSMutableData()
            guard let dest = CGImageDestinationCreateWithData(out, (kind == .bmp ? "com.microsoft.bmp" : "com.truevision.tga-image") as CFString, 1, nil) else {
                throw DocExporter.Failure("macOS can't write \(kind.label) files.")
            }
            CGImageDestinationAddImage(dest, cg, meta as CFDictionary)
            guard CGImageDestinationFinalize(dest) else { throw DocExporter.Failure("The \(kind.label) file couldn't be made.") }
            return out as Data
        case .psd: throw DocExporter.Failure("A PSD isn't a picture of one layer.")
        }
    }

    /// The flattened document in its own profile. `inks`: a CMYK document's as they are. `deep`: with
    /// the document's 16 bits, when it has them.
    static func picture(_ doc: PhotonDocument, renderer: DocumentRenderer, scale: CGFloat = 1, inks: Bool, deep: Bool = false, transparent: Bool, space: DocColorSpace? = nil) -> CGImage? {
        let bits = deep && doc.canvas.bitDepth >= 16 ? 16 : 8
        if inks, doc.canvas.isCMYK { return InkFiles.flattened(doc, renderer: renderer, scale: scale, bits: bits, alpha: transparent) }
        var img = renderer.picture(doc, scale: scale)
        if doc.canvas.isFloat { img = (doc.canvas.floatPreview ?? FloatPreview()).shown(img) }
        if !transparent { img = img.composited(over: CIImage(color: .white).cropped(to: img.extent)) }
        let space = space ?? doc.canvas.lookSpace
        return bits == 16 ? renderer.cgImage(img, format: DocPixelFormat(space: space, bits: 16)) : renderer.cgImage(img, colorSpace: space)
    }
}

/// A PNG's ICC profile.
enum PNGProfile {
    private static func chunks(_ d: Data) -> [(type: String, bytes: Data)]? {
        let b = [UInt8](d)
        guard b.count > 8, b[0] == 0x89, b[1] == 0x50 else { return nil }
        var out: [(String, Data)] = [], p = 8
        while p + 12 <= b.count {
            let n = Int(b[p]) << 24 | Int(b[p + 1]) << 16 | Int(b[p + 2]) << 8 | Int(b[p + 3])
            guard n >= 0, p + 12 + n <= b.count else { return nil }
            out.append((String(decoding: b[(p + 4)..<(p + 8)], as: UTF8.self), Data(b[p..<(p + 12 + n)])))
            p += 12 + n
        }
        return out
    }

    /// The same file with nothing said about its colours.
    static func without(_ d: Data) -> Data {
        guard let c = chunks(d) else { return d }
        return c.filter { !["iCCP", "sRGB", "gAMA", "cHRM"].contains($0.type) }.reduce(into: d.prefix(8)) { $0.append($1.bytes) }
    }

    /// The same file with `space`'s profile, for one written without any.
    static func adding(_ space: CGColorSpace, to d: Data) -> Data {
        guard let icc = space.copyICCData() as Data?, let c = chunks(d), let first = c.first else { return d }
        var out = Data(d.prefix(8))
        out.append(first.bytes)
        WebEncoders.chunk(&out, "iCCP", Data("ICC profile".utf8) + [0, 0] + WebEncoders.zlib([UInt8](icc)))
        for x in c.dropFirst() { out.append(x.bytes) }
        return out
    }
}

/// File ▸ Export ▸ Layers to Files….
public struct LayersToFiles: Codable, Equatable, Sendable {
    /// File Name Prefix.
    public var prefix = ""
    public var visibleOnly = false
    /// Each file only as big as what its layer shows.
    public var trim = false
    public var file = LayerFileOptions()
    public init() {}

    public struct Made: Sendable {
        public var files: [URL] = []
        /// Layers left out and what the files couldn't keep.
        public var notes: [String] = []
    }

    /// The layers that get a file, top first: groups' own layers, one by one.
    public func layers(_ doc: PhotonDocument) -> [DocLayer] {
        func walk(_ ls: [DocLayer]) -> [DocLayer] {
            ls.reversed().flatMap { l -> [DocLayer] in
                if visibleOnly, !l.visible { return [] }
                return l.isGroup ? walk(l.children) : [l]
            }
        }
        return walk(doc.layers)
    }

    /// `doc` with only `id` to see. The groups it is in stay, with their masks and opacity.
    static func alone(_ id: UUID, in doc: PhotonDocument) -> PhotonDocument {
        func pick(_ ls: [DocLayer]) -> DocLayer? {
            for var l in ls {
                if l.id == id { l.visible = true; l.clipped = false; return l }
                if case .group(var g) = l.content, let kid = pick(g.children) {
                    g.children = [kid]
                    g.artboard?.background = .transparent
                    l.content = .group(g); l.visible = true; l.clipped = false
                    return l
                }
            }
            return nil
        }
        return doc.holding(pick(doc.layers).map { [$0] } ?? [])
    }

    /// Writes the files into `folder` as `<prefix>_0000_<layer>.<ext>`, numbered from the top layer. The document isn't changed.
    public func run(_ doc: PhotonDocument, renderer: DocumentRenderer, to folder: URL, progress: (Int) -> Bool = { _ in true }) throws -> Made {
        guard (0...12).contains(file.quality) else { throw DocExporter.Failure("The quality is 0 to 12.") }
        let doc = doc.composed(), list = layers(doc)
        guard !list.isEmpty else { throw DocExporter.Failure(visibleOnly ? "No layer is visible." : "The document has no layers.") }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var out = Made(), taken = Set<String>(), number = 0
        for (i, l) in list.enumerated() {
            guard progress(i) else { throw CancellationError() }
            if case .adjustment = l.content { out.notes.append("“\(l.name)” is an adjustment layer: it has no picture of its own."); continue }
            try autoreleasepool {
                var d = Self.alone(l.id, in: doc)
                if trim {
                    guard let r = DocumentOps.contentRect(d, renderer: renderer, basis: .transparent) else {
                        out.notes.append("“\(l.name)” shows nothing, so there's nothing to trim it to."); return
                    }
                    d = DocumentOps.crop(d, to: r)
                }
                let ext = file.kind == .psd && PSDExport.needsLarge(d.canvas) ? "psb" : file.kind.fileExtension
                let stem = (prefix.isEmpty ? "" : prefix + "_") + String(format: "%04d_", number) + l.name.components(separatedBy: .newlines).joined(separator: " ")
                let name = SafeFiles.uniqueName(String(ArtboardOps.fileName(stem).prefix(200)), ext: ext, taken: &taken)
                let url = folder.appendingPathComponent(name).appendingPathExtension(ext)
                try SafeFiles.checkOutput(url, madeFrom: doc.sourceFiles)
                out.notes += try file.write(d, renderer: renderer, to: url).map { "\(url.lastPathComponent): \($0)" }
                out.files.append(url)
                number += 1
            }
        }
        _ = progress(list.count)
        return out
    }
}
