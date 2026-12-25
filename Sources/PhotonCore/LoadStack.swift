import CoreGraphics
import CoreImage
import Foundation

/// File ▸ Scripts ▸ Load Files into Stack…: one document with a layer per file, the first on top,
/// each named after its file. A photo comes in as it looks in Photon, edits included, as pixels at its
/// own size; a document or a layered file as its picture.
public enum LoadStack {
    public typealias Source = ContactSheet.Source
    public typealias Failed = ContactSheet.Failed

    public struct Made: Sendable {
        public var document: PhotonDocument
        public var package: DocumentPackage
        /// Top first, as the files were given.
        public var layers: [UUID]
        /// Files that couldn't be read.
        public var failed: [Failed]
        /// Layers that couldn't be lined up with the rest: they are where they were.
        public var unaligned: [String] = []
        /// Why nothing could be lined up, when that was so.
        public var notAligned: String?
        /// What the layers were lined up with, when they were.
        public var projection: AutoAlign.Projection?
        public var toned: [UUID] = []
        public var filled: UUID?
        public var selection: Mask?
    }

    /// The photos, documents and layered files among `urls`, with those of the folders among them, in name order.
    public static func sources(_ urls: [URL], subfolders: Bool = false) -> [URL] {
        func layered(_ u: URL) -> Bool { PhotoScanner.layeredExtensions.contains(u.pathExtension.lowercased()) }
        return urls.flatMap { u -> [URL] in
            var dir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: u.path, isDirectory: &dir) else { return ContactSheet.sources([u]) }
            if !dir.boolValue, layered(u) { return [u] }
            var out = ContactSheet.sources([u], subfolders: subfolders)
            if dir.boolValue, !DocumentPackage.isDocument(u) {
                let had = Set(out.map(\.path))
                let more = ((try? FileManager.default.contentsOfDirectory(at: u, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []).filter { layered($0) && !had.contains($0.path) }
                if !more.isEmpty { out = (out + more).sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending } }
            }
            return out
        }
    }

    /// A source ready to be a picture: its size, how it is stored, and the picture at that size.
    struct Opened {
        var size: CGSize, space: DocColorSpace, bits: Int, ppi: Double?, focal35: Double?
        var picture: () -> CIImage
    }

    static func open(_ s: Source) throws -> Opened {
        if s.open != nil || DocumentPackage.isDocument(s.url) {
            let p = s.open?.package ?? DocumentPackage(directory: s.url)
            let doc = try s.open?.document ?? p.read()
            return Opened(size: doc.size, space: doc.canvas.colorSpace, bits: doc.canvas.bitDepth, ppi: doc.canvas.ppi, focal35: nil) {
                DocumentRenderer(package: p).picture(doc, scale: 1)
            }
        }
        let src = try DocumentFactory.loadSource(VirtualCopy.master(of: s.url))
        let e = try Sidecar.loadOrXMP(for: s.url) ?? EditSettings(), r = e.resolved(src)
        let exif = src.properties[kCGImagePropertyExifDictionary] as? [CFString: Any]
        let focal = (exif?[kCGImagePropertyExifFocalLenIn35mmFilm] as? NSNumber)?.doubleValue
        return Opened(size: Pipeline.outputSize(src, r), space: DocumentFactory.colorSpace(for: src, edited: !e.isDefault), bits: DocumentFactory.depth(of: src),
                      ppi: DocumentFactory.ppi(of: src), focal35: focal.flatMap { $0 > 0 ? $0 : nil }) { Pipeline.render(src, r, maxDimension: nil) }
    }

    /// `package` is asked for once there is something to put in it. `progress` says how many files are
    /// in and returns false to stop, which throws `CancellationError`.
    public static func make(_ sources: [Source], align: Bool = false, smartObject: Bool = false, package: () throws -> DocumentPackage,
                            progress: (Int) -> Bool = { _ in true }) throws -> Made {
        var (made, focal) = try load(sources, package: package, progress: progress)
        let renderer = DocumentRenderer(package: made.package)
        if align {
            do { try lineUp(&made, .auto, allWays: false, focal35: focal, renderer: renderer) { !progress(sources.count) } }
            catch let e as AutoAlign.Failure { made.notAligned = e.localizedDescription }          // the stack is still wanted
        }
        if smartObject, let id = try LinkedAssets.convertToSmartObject(made.layers, in: &made.document, package: made.package) { made.layers = [id] }
        made.package.collectGarbage(keeping: made.document)
        return made
    }

    @discardableResult
    static func lineUp(_ made: inout Made, _ way: AutoAlign.Projection, allWays: Bool, focal35: Double?, renderer: DocumentRenderer, cancelled: () -> Bool) throws -> AutoAlign.Result {
        guard made.layers.count > 1 else { throw AutoAlign.Failure("It takes two or more pictures to align.") }
        let r = try AutoAlign.align(made.layers, projection: way, in: &made.document, renderer: renderer, allWays: allWays, focal35: focal35, cancelled: cancelled)
        made.projection = r.projection
        made.unaligned = r.unaligned.compactMap { made.document.layer($0)?.name }
        return r
    }

    static func load(_ sources: [Source], package make: () throws -> DocumentPackage, progress: (Int) -> Bool) throws -> (Made, focal35: Double?) {
        // what they are first: the document's size, profile and depth depend on all of them
        var opened: [(Source, Opened)] = [], failed: [Failed] = []
        for s in sources {
            guard progress(0) else { throw CancellationError() }
            do {
                let o = try autoreleasepool { try open(s) }
                guard o.size.width >= 1, o.size.height >= 1 else { throw DocExporter.Failure("It is empty.") }
                opened.append((s, o))
            } catch { failed.append(Failed(photo: s.url, why: error.localizedDescription)) }
        }
        guard let first = opened.first?.1 else {
            throw AutoAlign.Failure(failed.first.map { "None of the files could be read. \($0.photo.lastPathComponent): \($0.why)" } ?? "There are no files to load.")
        }
        var space = first.space
        if space.isCMYK || space.isLab { space = .workingRGB }                         // its picture, as RGB
        if space.isGray, opened.contains(where: { !$0.1.space.isGray }) { space = .workingRGB }
        let w = Int(opened.map { $0.1.size.width.rounded() }.max()!), h = Int(opened.map { $0.1.size.height.rounded() }.max()!)
        guard w <= 30_000, h <= 30_000 else { throw AutoAlign.Failure("The files are \(w) × \(h) px; a stack can be 30000 px each way.") }
        var doc = DocumentFactory.blank(width: w, height: h, ppi: first.ppi ?? 72, background: .transparent, colorSpace: space,
                                        bitDepth: opened.contains { $0.1.bits > 8 } ? 16 : 8)
        doc.layers = []
        let p = try make()
        try p.ensureFolders()
        var ids: [UUID] = []
        for (n, (s, o)) in opened.enumerated() {
            guard progress(n) else { throw CancellationError() }
            try autoreleasepool {
                guard let cg = DocumentPixels.cgImage(o.picture(), doc.canvas.pixelFormat) else {
                    failed.append(Failed(photo: s.url, why: "It couldn't be rendered.")); return
                }
                let t = LayerTransform(x: Double(cg.width) / 2, y: Double(cg.height) / 2)
                let l = DocLayer(.paint(PaintContent(width: cg.width, height: cg.height, transform: t,
                                                     bitmapAssetID: try p.addAsset(image: cg, format: doc.canvas.pixelFormat))), name: s.name)
                doc.layers.insert(l, at: 0)
                ids.append(l.id)
            }
        }
        guard !ids.isEmpty else { throw AutoAlign.Failure("None of the files could be read.") }
        return (Made(document: doc, package: p, layers: ids, failed: failed), first.focal35)
    }
}
