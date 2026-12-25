import CoreGraphics
import CoreImage
import CryptoKit
import Foundation

// Where Neural Filters' result goes (the workspace's Output menu), and the Smart Filter they can be.
//
// As a Smart Filter the settings and the result are both kept in the document: the network's answer takes seconds
// to minutes, and the next Mac may not have the model. The result belongs to what it was made from. When that has
// changed (the layer was painted on, scaled, or a filter before it changed) the layer shows without it and says
// so, until it's run again: a stale picture would hide what the person has done since.

/// The workspace's Output menu.
public enum NeuralOutput: String, Codable, CaseIterable, Sendable {
    case currentLayer = "current-layer", newLayer = "new-layer", newLayerMasked = "new-layer-masked", smartFilter = "smart-filter", newDocument = "new-document"

    public var label: String {
        switch self {
        case .currentLayer: "Current Layer"
        case .newLayer: "New Layer"
        case .newLayerMasked: "New Layer Masked"
        case .smartFilter: "Smart Filter"
        case .newDocument: "New Document"
        }
    }
}

/// Neural Filters as a Smart Filter: the filters with their settings, and what they made.
public struct NeuralUse: Codable, Equatable, Hashable, Sendable {
    public var filters: [NeuralFilter]
    /// The result in the document's assets, in the document's own numbers.
    public var assetID: String?
    /// What it was made from.
    var key: String
    /// Where it was, in canvas px from the top left.
    var frame: CGRect

    init(filters: [NeuralFilter], assetID: String?, key: String, frame: CGRect) { self.filters = filters; self.assetID = assetID; self.key = key; self.frame = frame }

    static func validAsset(_ id: String) -> Bool { id.hasPrefix("neural-") && id.hasSuffix(".png") && !id.contains("/") && !id.contains("..") }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        filters = (try c.decodeIfPresent(LossyArray<NeuralFilter>.self, forKey: .filters))?.values ?? []
        key = (try? c.decodeIfPresent(String.self, forKey: .key)) ?? ""
        let f = (try? c.decodeIfPresent(CGRect.self, forKey: .frame)) ?? .zero, sound = [f.minX, f.minY, f.width, f.height].allSatisfy { $0.isFinite && abs($0) < 1e7 } && f.width > 0 && f.height > 0
        frame = sound ? f : .zero
        assetID = sound ? ((try? c.decodeIfPresent(String.self, forKey: .assetID)) ?? nil).flatMap { Self.validAsset($0) ? $0 : nil } : nil
    }

    public var label: String { filters.count == 1 ? filters[0].kind.label : "Neural Filters" }
    public var summary: String { filters.map { "\($0.kind.label) (\($0.summary))" }.joined(separator: "; ") }
}

public enum NeuralFilters {
    // MARK: What goes in

    /// What stops a layer from being the filters' input: it has no pixels of its own.
    public static func canRead(_ l: DocLayer) -> Bool { l.canHaveSmartFilters }

    /// The layer's area: its own bounds, the canvas for one that covers it.
    static func frame(_ l: DocLayer, in doc: PhotonDocument) -> CGRect {
        var bare = l
        bare.filters = []; bare.filterMask = nil
        guard let b = DocumentRenderer.bounds(of: bare, in: doc), b.width >= 1, b.height >= 1, b.minX.isFinite, b.minY.isFinite, b.width.isFinite, b.height.isFinite else { return doc.canvasRect }
        let f = b.insetBy(dx: 0.001, dy: 0.001).integral
        return LayerBaking.fits(f, doc.canvasRect) ? f : doc.canvasRect
    }

    /// The layer's pixels over its own area with `filters` run on them (its masks, styles and opacity aside).
    public static func read(_ l: DocLayer, filters: [SmartFilter], in doc: PhotonDocument, renderer: DocumentRenderer, maxEdge: CGFloat = .infinity) throws -> PixelAdjust.Pixels {
        let f = frame(l, in: doc)
        var x = l.ownPixels(filters: false)
        x.filters = filters.filter(\.enabled)
        // on a canvas of the layer's own size, so what is past the document's edges is there too
        let d = doc.holding([x]).canvas(on: f), k = min(1, maxEdge / max(f.width, f.height))
        guard let y = d.layer(l.id), let img = renderer.filterPreview(l.id, in: d, filters: y.filters, scale: k, rect: d.canvasRect) else { throw NeuralError.failed("“\(l.name)” has no pixels to work on.") }
        let e = img.extent
        return PixelAdjust.read(img.transformed(by: .init(translationX: -e.minX, y: -e.minY)), frame: f, maxEdge: .infinity, scale: k)
    }

    /// A layer's or the picture below it, measured for Harmonization and Color Transfer.
    public static func reference(layer l: DocLayer, in doc: PhotonDocument, renderer: DocumentRenderer) throws -> NeuralReference {
        let p = try read(l, filters: l.filters, in: doc, renderer: renderer, maxEdge: ColorStatistics.edge)
        guard let s = ColorStatistics(p) else { throw NeuralError.failed("“\(l.name)” has no pixels to take colors from.") }
        return NeuralReference(name: l.name, statistics: s)
    }
    public static func reference(file: URL) throws -> NeuralReference {
        let p = try PixelAdjust.read(file: file, maxEdge: ColorStatistics.edge)
        guard let s = ColorStatistics(p) else { throw NeuralError.failed("“\(file.lastPathComponent)” has no colors to take.") }
        return NeuralReference(name: file.lastPathComponent, statistics: s)
    }

    // MARK: What it was made from

    /// The layer's content, with the filters before this one, wherever the layer is.
    static func key(_ l: DocLayer, before i: Int, in doc: PhotonDocument) -> String {
        var c = l.content
        if var t = c.transform { t.x = 0; t.y = 0; c.transform = t }
        let e = JSONEncoder(); e.outputFormatting = .sortedKeys
        var h = SHA256()
        h.update(data: (try? e.encode(c)) ?? Data())
        h.update(data: (try? e.encode(l.filters.prefix(i).filter(\.enabled))) ?? Data())
        var place = "\(doc.canvas.colorSpace.rawValue)"
        // a layer that covers the canvas is as big as the canvas is
        if l.content.transform == nil { place += "|\(doc.canvas.width)x\(doc.canvas.height)" }
        h.update(data: Data(place.utf8))
        return h.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Whether filter `i`'s result is still the layer's.
    public static func isCurrent(_ l: DocLayer, at i: Int, in doc: PhotonDocument) -> Bool {
        guard l.filters.indices.contains(i), let u = l.filters[i].neural, u.assetID != nil else { return false }
        return u.key == key(l, before: i, in: doc)
    }

    /// Why a neural Smart Filter doesn't show; nil when it does.
    public static func notice(_ l: DocLayer, at i: Int, in doc: PhotonDocument) -> String? {
        guard l.filters.indices.contains(i), l.filters[i].kind == .neural else { return nil }
        guard l.filters[i].neural?.filters.isEmpty == false else { return "This filter came from a newer version of Photon." }
        return isCurrent(l, at: i, in: doc) ? nil : "The layer has changed since \(l.filters[i].label) was run, so it doesn't show. Double-click it and choose OK to run it again."
    }

    /// The kept result on the canvas at `scale`; nil when it isn't the layer's any more.
    static func image(_ f: SmartFilter, _ l: DocLayer, in doc: PhotonDocument, renderer: DocumentRenderer, scale: CGFloat, canvas: CGRect) -> CIImage? {
        guard let i = l.filters.firstIndex(where: { $0.id == f.id }), isCurrent(l, at: i, in: doc), let u = l.filters[i].neural, let id = u.assetID,
              let img = renderer.fileImage(renderer.package.assetURL(id), raw: true), img.extent.width >= 1, img.extent.height >= 1 else { return nil }
        // where the layer is now
        let H = CGFloat(doc.canvas.height)
        var at = u.frame
        if l.content.transform != nil { at.origin = frame(l, in: doc).origin }
        let to = CGRect(x: at.minX * scale, y: (H - at.maxY) * scale, width: at.width * scale, height: at.height * scale)
        let sx = to.width / img.extent.width, sy = to.height / img.extent.height
        let placed = sx < 0.75 || sy < 0.75
            ? img.clampedToExtent().applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: sy, kCIInputAspectRatioKey: sx / sy]).cropped(to: CGRect(origin: .zero, size: to.size)).transformed(by: .init(translationX: to.minX, y: to.minY))
            : img.transformed(by: CGAffineTransform(a: sx, b: 0, c: 0, d: sy, tx: to.minX, ty: to.minY))
        return placed.composited(over: CIImage(color: .clear).cropped(to: canvas)).cropped(to: canvas)
    }

    // MARK: What comes out

    /// What `output` can't be used for; nil = it can.
    public static func blocker(_ output: NeuralOutput, _ l: DocLayer) -> (any Error)? {
        guard canRead(l) else { return PixelAdjustError.noPixels(l.name) }
        switch output {
        case .currentLayer:
            guard let b = PixelAdjust.blocker(l) else { return nil }
            if case .smartObject = b { return NeuralError.failed("“\(l.name)” is a smart object, whose pixels can't be changed. Choose Smart Filter or New Layer as the output.") }
            return b
        case .smartFilter: return l.locks.all && !l.isBackground ? PixelAdjustError.locked(l.name) : nil
        default: return nil
        }
    }

    /// Runs the filters on layer `id` and puts the result where `output` says. `replacing`: the Smart Filter being run again.
    /// Returns the layer that has it. (New Document: `newDocument`.)
    @discardableResult
    public static func apply(_ filters: [NeuralFilter], to id: UUID, output: NeuralOutput, replacing: UUID? = nil, selection: Mask? = nil, in doc: inout PhotonDocument, renderer: DocumentRenderer,
                             models: NeuralModels = .current, progress: NeuralEngine.Progress? = nil, cancelled: (@Sendable () -> Bool)? = nil) throws -> UUID {
        guard let l = doc.layer(id) else { throw NeuralError.failed("No such layer.") }
        if let e = blocker(output, l) ?? NeuralEngine.refusal(filters, in: doc.canvas.colorSpace, models: models) { throw e }
        let space = doc.canvas.colorSpace, package = renderer.package
        switch output {
        case .newDocument: throw NeuralError.failed("A new document needs a place to go.")
        case .currentLayer:
            // the pixels without the layer's Smart Filters: they run on what this makes
            let p = try read(l, filters: [], in: doc, renderer: renderer)
            var r = try NeuralEngine.run(filters, on: p, space: space, models: models, progress: progress, cancelled: cancelled)
            if let sel = PixelAdjust.selection(selection, over: p, in: doc, package: package) { r.pixels = mix(p, r.pixels, sel) }
            try PixelAdjust.write(r.pixels, to: id, in: &doc, renderer: renderer)
            return id
        case .newLayer, .newLayerMasked:
            let p = try read(l, filters: l.filters, in: doc, renderer: renderer)
            var r = try NeuralEngine.run(filters, on: p, space: space, models: models, progress: progress, cancelled: cancelled)
            let sel = PixelAdjust.selection(selection, over: p, in: doc, package: package)
            var area = r.area
            if let sel { area = area.map { a in zip(a, sel).map(*) } ?? sel }
            // a new layer has only what changed; masked, all of it and the mask shows where
            if output == .newLayer, let area { for i in 0..<p.count { r.pixels.px[i * 4 + 3] *= area[i] } }
            guard let cg = DocumentPixels.cgImage(PixelAdjust.image(r.pixels), doc.canvas.pixelFormat) else { throw NeuralError.failed("Couldn't make the new layer's pixels.") }
            let f = p.frame
            var new = DocLayer(.paint(PaintContent(width: r.pixels.width, height: r.pixels.height, transform: LayerTransform(x: Double(f.midX), y: Double(f.midY)),
                                                   bitmapAssetID: try package.addAsset(image: cg, format: doc.canvas.pixelFormat))), name: name(filters))
            new.clipped = l.clipped
            if output == .newLayerMasked { new.mask = LayerMask(try mask(area, p, of: new, in: doc, package: package)) }
            doc.insert(new, above: id)
            return new.id
        case .smartFilter:
            let again = replacing.flatMap { r in l.filters.firstIndex { $0.id == r } }
            let at = again ?? l.filters.count, before = Array(l.filters.prefix(at))
            let p = try read(l, filters: before, in: doc, renderer: renderer)
            let r = try NeuralEngine.run(filters, on: p, space: space, models: models, progress: progress, cancelled: cancelled)
            let numbers = DocumentNumbers(space: space).encode(PixelAdjust.image(r.pixels))
            guard let cg = PlugInResults.bitmap(numbers, deep: doc.canvas.bitDepth > 8) else { throw NeuralError.failed("Couldn't keep the result.") }
            let asset = "neural-\(UUID().uuidString).png"
            try FileManager.default.createDirectory(at: package.assetsDirectory, withIntermediateDirectories: true)
            try DocumentPackage.writePNG(cg, to: package.assetURL(asset))
            let use = NeuralUse(filters: filters, assetID: asset, key: key(l, before: at, in: doc), frame: p.frame)
            doc.update(id) { x in
                if let again { x.filters[again].neural = use; return }
                x.filters.append(SmartFilter(neural: use))
                if x.filterMask == nil { x.filterMask = selection.map { LayerMask($0, linked: false) } ?? LayerMask(Mask(base: 1)) }
            }
            return id
        }
    }

    static func name(_ f: [NeuralFilter]) -> String { f.count == 1 ? f[0].kind.label : "Neural Filters" }

    private static func mix(_ a: PixelAdjust.Pixels, _ b: PixelAdjust.Pixels, _ sel: [Float]) -> PixelAdjust.Pixels {
        var o = PixelAdjust.mix(a, b, sel)
        // Super Zoom moves edges, so transparency mixes too
        for i in 0..<a.count { o.px[i * 4 + 3] = a.px[i * 4 + 3] + (b.px[i * 4 + 3] - a.px[i * 4 + 3]) * min(max(sel[i], 0), 1) }
        return o
    }

    /// `area` over the layer's frame as a layer mask; all of it shows where nil.
    private static func mask(_ area: [Float]?, _ p: PixelAdjust.Pixels, of l: DocLayer, in doc: PhotonDocument, package: DocumentPackage) throws -> Mask {
        let base = area == nil
        let W = doc.canvas.width, H = doc.canvas.height
        var out = [UInt8](repeating: base ? 255 : 0, count: W * H)
        if let area {
            let x0 = Int(p.frame.minX), y0 = Int(p.frame.minY)
            for y in max(0, y0)..<max(max(0, y0), min(H, y0 + p.height)) { for x in max(0, x0)..<max(max(0, x0), min(W, x0 + p.width)) {
                out[y * W + x] = UInt8(min(max(area[(y - y0) * p.width + x - x0], 0), 1) * 255 + 0.5)
            } }
        }
        guard !base else { return Mask(base: 1) }
        let sel = try DocumentSelection.frozenSelection(SubjectEngines.ciImage(SubjectEngines.greyImage(out, W, H)), into: package)
        return try DocumentSelection.mask(sel, in: DocumentMaskSpace(layer: l, in: doc), canvas: doc.size, package: package)
    }

    // MARK: New Document

    /// A document at `url` with only the result: Super Zoom's is the whole layer enlarged, the others' as big as the layer.
    public static func newDocument(_ filters: [NeuralFilter], from id: UUID, selection: Mask? = nil, at url: URL, in doc: PhotonDocument, renderer: DocumentRenderer,
                                   models: NeuralModels = .current, progress: NeuralEngine.Progress? = nil, cancelled: (@Sendable () -> Bool)? = nil) throws -> (document: PhotonDocument, package: DocumentPackage) {
        guard let l = doc.layer(id) else { throw NeuralError.failed("No such layer.") }
        if let e = blocker(.newDocument, l) ?? NeuralEngine.refusal(filters, in: doc.canvas.colorSpace, models: models) { throw e }
        guard !FileManager.default.fileExists(atPath: url.path) else { throw NeuralError.failed("“\(url.lastPathComponent)” is already there.") }
        let p = try read(l, filters: l.filters, in: doc, renderer: renderer)
        var r: PixelAdjust.Pixels
        if filters.count == 1, filters[0].kind == .superZoom {
            let z = filters[0]["zoom"], to = CGSize(width: (Double(p.width) * z).rounded(), height: (Double(p.height) * z).rounded())
            r = try NeuralEngine.zoomed(filters[0], p, to: to, part: CGRect(x: 0, y: 0, width: p.width, height: p.height), models, { progress?($0) }, cancelled)
        } else {
            r = try NeuralEngine.run(filters, on: p, space: doc.canvas.colorSpace, models: models, progress: progress, cancelled: cancelled).pixels
            if let sel = PixelAdjust.selection(selection, over: p, in: doc, package: renderer.package) { r = mix(p, r, sel) }
        }
        var d = PhotonDocument(canvas: doc.canvas)
        d.canvas.width = r.width; d.canvas.height = r.height
        guard let cg = DocumentPixels.cgImage(PixelAdjust.image(r), d.canvas.pixelFormat) else { throw NeuralError.failed("Couldn't make the new document's pixels.") }
        let package = DocumentPackage(directory: url)
        do {
            var layer = DocLayer(.paint(PaintContent(width: r.width, height: r.height, transform: .centred(in: d.canvas), bitmapAssetID: try package.addAsset(image: cg, format: d.canvas.pixelFormat))), name: "Layer 1")
            layer.visible = true
            d.layers = [layer]
            try package.write(d, preview: nil)
        } catch {
            try? FileManager.default.removeItem(at: url)          // our own half-made document
            throw error
        }
        return (d, package)
    }
}

extension SmartFilter {
    init(neural u: NeuralUse) {
        self.init(.neural)
        neural = u
    }
}
