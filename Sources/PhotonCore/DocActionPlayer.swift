import CoreGraphics
import CoreImage
import Foundation
import ImageIO

/// A document an action plays on: the document, its current layer, and where Export steps write.
public struct DocActionContext {
    public var doc: PhotonDocument
    public var active: UUID?
    public let package: DocumentPackage?
    public let renderer: DocumentRenderer?
    /// Where Export steps write; nil = next to the document package (or skipped without one).
    public var exportFolder: URL?
    /// The file name Export steps use (without extension).
    public var exportName: String
    public var exported: [URL] = []
    /// Things worth telling (skipped steps…).
    public var notes: [String] = []

    public init(doc: PhotonDocument, active: UUID? = nil, package: DocumentPackage? = nil, renderer: DocumentRenderer? = nil,
                exportFolder: URL? = nil, exportName: String? = nil) {
        self.doc = doc
        self.active = active ?? doc.layers.last?.id
        self.package = package
        self.renderer = renderer ?? package.map { DocumentRenderer(package: $0) }
        self.exportFolder = exportFolder
        self.exportName = exportName ?? package?.directory.deletingPathExtension().lastPathComponent ?? "Untitled"
    }
}

public enum DocActionError: Error, LocalizedError, Equatable {
    case noLayer(String)
    case cantDelete
    case needsRenderer(String)
    case export(String)

    public var errorDescription: String? {
        switch self {
        case .noLayer(let r): "The object “\(r)” is not currently available."
        case .cantDelete: "The last layer can't be deleted."
        case .needsRenderer(let s): "\(s) needs the document's package."
        case .export(let s): "Couldn't export: \(s)"
        }
    }
}

/// Plays action steps on a document, each as Photoshop would (the app wraps each in a History step).
public enum DocActionPlayer {
    /// Every enabled step in order; `.stop` steps are passed over (the app pauses at them).
    public static func play(_ action: DocAction, _ ctx: inout DocActionContext) throws {
        for s in action.steps where s.enabled {
            if case .stop(let m) = s.command { ctx.notes.append("Stop: \(m)"); continue }
            try apply(s.command, &ctx)
        }
    }

    public static func resolve(_ ref: DocActionLayerRef, _ ctx: DocActionContext) throws -> UUID {
        switch ref {
        case .active:
            if let a = ctx.active, ctx.doc.layer(a) != nil { return a }
            guard let top = ctx.doc.layers.last else { throw DocActionError.noLayer("current layer") }
            return top.id
        case .named(let n):
            // the top-most layer with that name, in Layers-panel order
            if let l = DocumentLayerOps.displayOrder(ctx.doc).lazy.compactMap({ ctx.doc.layer($0) }).first(where: { $0.name == n }) { return l.id }
            throw DocActionError.noLayer("layer “\(n)”")
        case .top:
            guard let l = ctx.doc.layers.last else { throw DocActionError.noLayer("top layer") }
            return l.id
        case .bottom:
            guard let l = ctx.doc.layers.first else { throw DocActionError.noLayer("bottom layer") }
            return l.id
        }
    }

    /// A numbered default name ("Levels 1", "Layer 3") renumbers for the document it lands in.
    static func renumbered(_ l: DocLayer, in doc: PhotonDocument) -> String {
        let parts = l.name.split(separator: " ")
        guard parts.count >= 2, Int(parts.last!) != nil else { return l.name }
        let base = parts.dropLast().joined(separator: " ")
        if base == "Layer" { return doc.nextLayerName() }
        return DocumentLayerOps.numberedName(base, in: doc)
    }

    static func place(_ layer: DocLayer, _ p: DocActionLayerPlace, _ ctx: inout DocActionContext) throws {
        switch p {
        case .aboveActive:
            DocumentLayerOps.insertNew(layer, active: ctx.active.flatMap { ctx.doc.layer($0) != nil ? $0 : nil }, in: &ctx.doc)
        case .top:
            ctx.doc.layers.append(layer)
        case .bottom:
            ctx.doc.layers.insert(layer, at: ctx.doc.layers.first?.isBackground == true ? 1 : 0)
        case .above(let n):
            let id = try resolve(.named(n), ctx)
            ctx.doc.insert(layer, above: id)
        }
    }

    public static func apply(_ c: DocActionCommand, _ ctx: inout DocActionContext) throws {
        switch c {
        case .selectLayer(let r):
            ctx.active = try resolve(r, ctx)

        case .addLayer(let template, let p):
            if case .adjustment(let a) = template.content, !a.kind.available(in: ctx.doc.canvas) { throw NeedsColor(a.kind.label, in: ctx.doc.canvas.colorSpace) }
            var l = DocumentLayerOps.freshCopy(template)
            l.name = renumbered(template, in: ctx.doc)
            // a pixel layer recorded on another canvas (or written by hand) is an empty canvas-sized one here
            if case .paint(let p) = l.content, p.items.isEmpty, p.bitmapAssetID == nil,
               p.width != ctx.doc.canvas.width || p.height != ctx.doc.canvas.height {
                l.content = .paint(PaintContent(width: ctx.doc.canvas.width, height: ctx.doc.canvas.height, transform: .centred(in: ctx.doc.canvas)))
            }
            try place(l, p, &ctx)
            DocumentLayerOps.normalizeClipping(in: &ctx.doc)
            ctx.active = l.id

        case .duplicateLayer(let r):
            let id = try resolve(r, ctx)
            if let n = DocumentLayerOps.duplicate([id], in: &ctx.doc).last { ctx.active = n }

        case .deleteLayer(let r):
            let id = try resolve(r, ctx)
            guard DocumentLayerOps.canDelete([id], in: ctx.doc) else { throw DocActionError.cantDelete }
            ctx.active = DocumentLayerOps.delete([id], in: &ctx.doc)

        case .moveLayer(let r, let p):
            let id = try resolve(r, ctx)
            guard let l = ctx.doc.remove(id) else { return }
            try place(l, p, &ctx)
            DocumentLayerOps.normalizeClipping(in: &ctx.doc)

        case .setLayer(let r, let patch):
            let id = try resolve(r, ctx)
            ctx.doc.update(id) { patch.apply(to: &$0) }
            DocumentLayerOps.normalizeClipping(in: &ctx.doc)

        case .setProperties(let r, let kv):
            let id = try resolve(r, ctx)
            if let m = kv["blend"].flatMap(BlendMode.parse), !m.available(in: ctx.doc.canvas.colorSpace) { throw NeedsColor(m.label, in: ctx.doc.canvas.colorSpace) }
            var err: Error?
            ctx.doc.update(id) { l in
                for (k, v) in kv.sorted(by: { $0.key < $1.key }) {
                    do { try DocumentLayerOps.set(k, v, on: &l) } catch { err = error }
                }
            }
            if let err { throw err }

        case .imageSize(let w, let h, let ppi):
            let c = ctx.doc.canvas
            let width = max(1, w)
            let height = max(1, h ?? Int((Double(width) * Double(c.height) / Double(max(c.width, 1))).rounded()))
            ctx.doc = DocumentOps.resizeImage(ctx.doc, width: width, height: height)
            if let ppi { ctx.doc.canvas.ppi = ppi }

        case .canvasSize(let w, let h, let anchor, let color):
            let m = DocumentOps.canvasSizeRemap(ctx.doc, width: max(1, w), height: max(1, h), anchor: anchor)
            ctx.doc = m.apply(to: ctx.doc)
            if let color { try DocumentLayerOps.extendBackground(in: &ctx.doc, after: m, color: color, renderer: ctx.renderer) }

        case .rotateCanvas(let q, let fh, let fv):
            ctx.doc = DocumentOps.rotateCanvas(ctx.doc, quarterTurns: q, flipHorizontal: fh, flipVertical: fv)

        case .flatten:
            guard let r = ctx.renderer else { throw DocActionError.needsRenderer("Flatten Image") }
            ctx.active = try DocumentLayerOps.flatten(in: &ctx.doc, renderer: r)

        case .mergeVisible:
            guard let r = ctx.renderer else { throw DocActionError.needsRenderer("Merge Visible") }
            if let id = try DocumentLayerOps.mergeVisible(in: &ctx.doc, renderer: r) { ctx.active = id }

        case .stampVisible:
            guard let r = ctx.renderer else { throw DocActionError.needsRenderer("Stamp Visible") }
            ctx.active = try DocumentLayerOps.stampVisible(active: ctx.active, in: &ctx.doc, renderer: r)

        case .export(let f, let q, let edge):
            guard let r = ctx.renderer else { throw DocActionError.needsRenderer("Export") }
            let format = ExportOptions.Format(rawValue: f == "jpg" ? "jpeg" : f == "tif" ? "tiff" : f) ?? .jpeg
            guard let folder = ctx.exportFolder ?? ctx.package?.directory.deletingLastPathComponent() else {
                ctx.notes.append("Export skipped: the document has no folder.")
                return
            }
            let url = uniqueURL(folder.appendingPathComponent("\(ctx.exportName).\(format.fileExtension)"))
            try export(ctx.doc, renderer: r, format: format, quality: q, longEdge: edge, to: url)
            ctx.exported.append(url)

        case .stop(let m):
            ctx.notes.append("Stop: \(m)")

        case .unsupported(let l):
            ctx.notes.append("Skipped “\(l)” (not recordable).")
        }
    }

    // MARK: Export

    static func uniqueURL(_ u: URL) -> URL {
        let fm = FileManager.default
        guard fm.fileExists(atPath: u.path) else { return u }
        let dir = u.deletingLastPathComponent(), base = u.deletingPathExtension().lastPathComponent, ext = u.pathExtension
        var n = 2
        while fm.fileExists(atPath: dir.appendingPathComponent("\(base)-\(n).\(ext)").path) { n += 1 }
        return dir.appendingPathComponent("\(base)-\(n).\(ext)")
    }

    /// The flattened document (on white for JPEG/HEIC), long edge at most `longEdge`, written to `url`.
    public static func export(_ doc: PhotonDocument, renderer: DocumentRenderer, format: ExportOptions.Format, quality: Int,
                              longEdge: Int?, to url: URL) throws {
        let long = CGFloat(max(doc.canvas.width, doc.canvas.height))
        let scale = longEdge.map { min(1, CGFloat($0) / max(long, 1)) } ?? 1
        var img = renderer.picture(doc, scale: scale)
        let extent = CGRect(x: 0, y: 0, width: (CGFloat(doc.canvas.width) * scale).rounded(), height: (CGFloat(doc.canvas.height) * scale).rounded())
        img = img.cropped(to: extent)
        if format.isLossy { img = img.composited(over: CIImage(color: .white).cropped(to: extent)) }
        guard let cg = InkFiles.picture(doc, renderer: renderer, scale: scale, format: format) ?? renderer.cgImage(img, colorSpace: doc.canvas.lookSpace) else { throw DocActionError.export("the document couldn't be rendered") }
        let meta: [CFString: Any] = [kCGImagePropertyDPIWidth: doc.canvas.ppi, kCGImagePropertyDPIHeight: doc.canvas.ppi]
        let data = ImageWriter.encode(cg, format: format, quality: min(max(quality, 1), 100), metadata: meta)
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        } catch { throw DocActionError.export(error.localizedDescription) }
    }
}
