import CoreGraphics
import CoreImage
import Foundation

/// Generative Fill, Generative Expand and Generate Image on a document, and what a Generative
/// Layer's Properties do. Each returns the document as it is afterwards, so the app takes it as one
/// History step; nothing is changed when it throws or is cancelled. Shared by the app and
/// photon-cli / photon-mcp.
public enum GenerativeDocument {
    /// Why a document can't take one, or nil. The modes are listed: one Photon learns later is
    /// refused until it's known to work.
    public static func refusal(_ canvas: DocCanvas) -> GenerativeError? {
        let fine: [DocColorSpace] = [.sRGB, .displayP3, .adobeRGB, .proPhotoRGB, .grayGamma22, .grayGamma18]
        return fine.contains(canvas.colorSpace) && !canvas.isFlat ? nil : .mode(canvas.modeLabel)
    }

    public struct Made: Sendable {
        public var doc: PhotonDocument
        public var layer: UUID
        /// How many variations came back.
        public var count: Int
    }

    /// The Generative Layer's name: the prompt, or the command.
    static func name(_ prompt: String?, _ kind: GenerativeLayer.Kind, in d: PhotonDocument) -> String {
        let plain = switch kind { case .fill: "Generative Fill"; case .expand: "Generative Expand"; case .image: "Generate Image" }
        let t = prompt?.split(whereSeparator: \.isNewline).joined(separator: " ") ?? ""
        return d.uniqueName(t.isEmpty ? plain : t.count > 40 ? t.prefix(39).trimmingCharacters(in: .whitespaces) + "…" : t)
    }

    // MARK: Generative Fill and Expand

    /// Fills `selection` on a new Generative Layer above `active`, masked by it.
    public static func fill(_ selection: Mask, request q: GenerativeRequest, kind: GenerativeLayer.Kind = .fill, active: UUID?,
                            in doc: PhotonDocument, renderer: DocumentRenderer) async throws -> Made {
        if let no = refusal(doc.canvas) { throw no }
        try q.check()
        let pkg = renderer.package, W = doc.size.width, H = doc.size.height, rasters = DocumentSelection.rasters(pkg)
        let grey = DocumentSelection.image(selection, width: doc.canvas.width, height: doc.canvas.height, rasters: rasters)
        guard let s = ContentAwareFillOp.bounds(of: grey, canvas: doc.size), !s.isEmpty else { throw GenerativeError.noSelection }
        // a very big area is worked smaller
        let first = GenerativeWork.box(around: s, in: doc.canvasRect, engine: q.engine)
        let k = min(1, (GenerativeWork.mostPixels / max(1, first.width * first.height)).squareRoot())
        let w = max(1, (W * k).rounded()), h = max(1, (H * k).rounded()), kx = w / W, ky = h / H
        let picture = renderer.render(doc, layers: ContentAwareDocument.visibleIDs(upTo: active, in: doc), scale: k)
        let work = try GenerativeWork(picture: picture, selection: k < 1 ? DocumentSelection.image(selection, width: Int(w), height: Int(h), rasters: rasters) : grey,
                                      height: h, bounds: s.applying(CGAffineTransform(scaleX: kx, y: ky)), area: CGRect(x: 0, y: 0, width: w, height: h),
                                      engine: q.engine, format: doc.canvas.pixelFormat)
        var images = try await work.run(q.engine, prompt: q.prompt, count: q.count), c = work.content
        if k < 1 {
            // back in the canvas's own pixels, so the mask's edge falls exactly on the selection's
            let whole = CGRect(x: c.minX / kx, y: c.minY / ky, width: c.width / kx, height: c.height / ky).integral.intersection(doc.canvasRect)
            images = try images.map { try enlarged($0, from: c, to: whole, kx, ky, doc.canvas.pixelFormat) }
            c = whole
        }
        let made = try variations(images, prompt: q.prompt, engine: q.engine.id, in: doc, pkg)
        try Task.checkCancellation()
        let place = LayerTransform(x: Double(c.midX), y: Double(c.midY))
        var layer = DocLayer(.paint(PaintContent(width: Int(c.width), height: Int(c.height), transform: place, bitmapAssetID: made[0].assetID)),
                             name: name(q.prompt, kind, in: doc))
        layer.generative = GenerativeLayer(kind: kind, variations: made)
        var d = doc
        let id = DocumentLayerOps.insertNew(layer, active: active, in: &d)
        try DocumentSelection.maskFromSelection(selection, hide: false, layer: id, in: &d, package: pkg)
        return Made(doc: d, layer: id, count: made.count)
    }

    /// `cg`, which covers `c` of a canvas made smaller by `kx`, `ky`, as the `whole` part of the real one.
    private static func enlarged(_ cg: CGImage, from c: CGRect, to whole: CGRect, _ kx: CGFloat, _ ky: CGFloat, _ f: DocPixelFormat) throws -> CGImage {
        // from the bottom, as Core Image counts
        let x = c.minX / kx - whole.minX, y = whole.maxY - c.maxY / ky
        let big = CIImage(cgImage: cg).samplingLinear().clampedToExtent().transformed(by: CGAffineTransform(a: 1 / kx, b: 0, c: 0, d: 1 / ky, tx: x, ty: y))
            .cropped(to: CGRect(origin: .zero, size: whole.size))
        guard let out = DocumentPixels.cgImage(big, f) else { throw InpaintError.badResult }
        return out
    }

    static func variations(_ images: [CGImage], prompt: String?, engine: String, in doc: PhotonDocument, _ pkg: DocumentPackage) throws -> [GenerativeLayer.Variation] {
        guard !images.isEmpty else { throw InpaintError.badResult }
        return try images.map { .init(assetID: try pkg.addAsset(image: $0, format: doc.canvas.pixelFormat), prompt: prompt, engine: engine) }
    }

    // MARK: More variations

    /// Generate again for a Generative Layer, where it is now: the new variations join the others and
    /// the first of them shows. `similar`: like the one that shows, rather than from nothing
    /// (Generate Similar).
    public static func more(_ id: UUID, request q: GenerativeRequest, similar: Bool = false, in doc: PhotonDocument, renderer: DocumentRenderer) async throws -> Made {
        if let no = refusal(doc.canvas) { throw no }
        guard let l = doc.layer(id) else { throw GenerativeError.notGenerative("The layer") }
        guard l.isGenerative, let g = l.generative, case .paint(let p) = l.content else { throw GenerativeError.notGenerative(l.name) }
        try q.check()
        let pkg = renderer.package, size = p.contentSize
        let images: [CGImage]
        if g.kind == .image, !similar {
            guard let prompt = q.prompt else { throw GenerativeError.needsPrompt("Generate Image") }
            guard let e = q.engine as? any TextToImageEngine else { throw GenerativeError.noPrompt(q.engine.name) }
            images = try await pictures(prompt, engine: e, size: size, content: size, count: q.count, format: doc.canvas.pixelFormat)
        } else {
            if similar, !q.engine.acceptsPrompt { throw InpaintError.engine("\(q.engine.name) can't make a similar one: that takes an engine with a prompt.") }
            guard !p.transform.isDistorted, p.transform.warpMesh(content: size) == nil else { throw GenerativeError.bent(l.name) }
            images = try await place(l, p, similar: similar, in: doc, renderer: renderer, engine: q.engine)
                .run(q.engine, prompt: similar ? likeThis(q.prompt) : q.prompt, count: q.count)
        }
        let made = try variations(images, prompt: q.prompt, engine: q.engine.id, in: doc, pkg)
        try Task.checkCancellation()
        var d = doc
        d.update(id) { x in
            x.generative?.variations += made
            show(made[0].assetID, &x)
        }
        return Made(doc: d, layer: id, count: made.count)
    }

    /// `made`, worked out for `old`, put into the document as it is now: what an engine sent back is
    /// paid for, so it isn't thrown away because a layer was renamed meanwhile. Nil when it no longer
    /// fits: the canvas changed, or the layer it was for has gone.
    public static func landing(_ made: Made, from old: PhotonDocument, in now: PhotonDocument) -> PhotonDocument? {
        if now == old { return made.doc }
        guard now.canvas == old.canvas, let l = made.doc.layer(made.layer), let g = l.generative else { return nil }
        var d = now
        guard old.layer(made.layer) != nil else {
            // a new layer: above the one it was made above, or on top
            let below = made.doc.layers.firstIndex { $0.id == l.id }.flatMap { $0 > 0 ? made.doc.layers[$0 - 1].id : nil }
            _ = DocumentLayerOps.insertNew(l, active: below.flatMap { d.layer($0)?.id } ?? d.layers.last?.id, in: &d)
            return d
        }
        guard let mine = now.layer(made.layer), mine.isGenerative, case .paint(let a) = mine.content, case .paint(let b) = l.content, a.contentSize == b.contentSize,
              let shown = l.variation else { return nil }
        let have = Set(mine.generative?.variations.map(\.id) ?? []), was = Set(old.layer(made.layer)?.generative?.variations.map(\.id) ?? [])
        d.update(made.layer) { x in
            x.generative?.variations += g.variations.filter { !was.contains($0.id) && !have.contains($0.id) }
            show(shown.assetID, &x)
        }
        return d
    }

    static func likeThis(_ prompt: String?) -> String {
        (prompt.map { $0 + ". " } ?? "") + "Make another version of what is in the masked area now: the same subject and style, different in the details."
    }

    /// The picture around a Generative Layer in its own pixels, whatever was done to its place.
    private static func place(_ l: DocLayer, _ p: PaintContent, similar: Bool, in doc: PhotonDocument, renderer: DocumentRenderer,
                              engine: any InpaintEngine) throws -> GenerativeWork {
        let size = p.contentSize, h = size.height, H = doc.size.height, own = CGRect(origin: .zero, size: size)
        let a = p.transform.affine(content: size)
        guard abs(a.a * a.d - a.b * a.c) > 1e-9 else { throw GenerativeError.bent(l.name) }
        // the layer's pixels → the canvas's, both as Core Image counts them (from the bottom)
        let up = { (h: CGFloat) in CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: h) }
        let back = up(h).concatenating(a).concatenating(up(H)).inverted()
        var below = doc
        // what it lies on; for a similar one, itself too, whole
        below.update(l.id) { if similar { $0.opacity = 1; $0.fill = 1; $0.blend = .normal; $0.styles = []; $0.visible = true } else { $0.visible = false } }
        let ids = l.generative?.kind == .image ? [l.id] : ContentAwareDocument.visibleIDs(upTo: l.id, in: below)
        let picture = renderer.render(below, layers: ids, scale: 1).cropped(to: doc.canvasRect).transformed(by: back)
        let white = CIImage(color: .white).cropped(to: own)
        let hole: CIImage
        if let m = l.mask, !m.mask.isTrivial {
            let r = DocumentSelection.rasters(renderer.package)
            hole = m.linked ? DocumentSelection.image(m.mask, width: p.width, height: p.height, rasters: r)
                : DocumentSelection.image(m.mask, width: doc.canvas.width, height: doc.canvas.height, rasters: r).transformed(by: back)
        } else { hole = white }
        let inside = hole.composited(over: CIImage(color: .black).cropped(to: own)).cropped(to: own)
        guard let s = ContentAwareFillOp.bounds(of: inside, canvas: size), !s.isEmpty else { throw GenerativeError.noSelection }
        return try GenerativeWork(picture: picture, selection: inside, height: h, bounds: s, area: doc.canvasRect.applying(a.inverted()).integral, engine: engine,
                                  inside: own, format: doc.canvas.pixelFormat)
    }

    // MARK: Choosing and deleting

    static func show(_ asset: String, _ l: inout DocLayer) {
        guard case .paint(var p) = l.content else { return }
        p.bitmapAssetID = asset
        l.content = .paint(p)
    }

    /// Shows variation `n` (from 0).
    public static func select(_ n: Int, of id: UUID, in d: inout PhotonDocument) throws {
        guard let l = d.layer(id), l.isGenerative, let g = l.generative else { throw GenerativeError.notGenerative(d.layer(id)?.name ?? "The layer") }
        guard g.variations.indices.contains(n) else { throw GenerativeError.noVariation(n + 1) }
        d.update(id) { show(g.variations[n].assetID, &$0) }
    }

    /// Deletes variation `n` (from 0); the next one shows if it was showing.
    public static func delete(_ n: Int, of id: UUID, in d: inout PhotonDocument) throws {
        guard let l = d.layer(id), let shown = l.variationIndex, var g = l.generative else { throw GenerativeError.notGenerative(d.layer(id)?.name ?? "The layer") }
        guard g.variations.indices.contains(n) else { throw GenerativeError.noVariation(n + 1) }
        guard g.variations.count > 1 else { throw GenerativeError.lastVariation }
        g.variations.remove(at: n)
        let left = g
        d.update(id) { x in
            x.generative = left
            if shown == n { show(left.variations[min(n, left.variations.count - 1)].assetID, &x) }
        }
    }

    // MARK: Generate Image

    /// A picture from words on a new Generative Layer above `active`, shaped like `size` and as big as
    /// fits the canvas.
    public static func image(_ prompt: String, size: CGSize, count: Int = GenerativeEngines.usual, engine: any TextToImageEngine, active: UUID?,
                             in doc: PhotonDocument, renderer: DocumentRenderer) async throws -> Made {
        if let no = refusal(doc.canvas) { throw no }
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw GenerativeError.needsPrompt("Generate Image") }
        let k = min(doc.size.width / max(size.width, 1), doc.size.height / max(size.height, 1))
        let box = CGSize(width: size.width * k, height: size.height * k)
        let images = try await pictures(text, engine: engine, size: box, content: nil, count: count, format: doc.canvas.pixelFormat)
        let made = try variations(images, prompt: text, engine: engine.id, in: doc, renderer.package)
        try Task.checkCancellation()
        let w = images[0].width, h = images[0].height
        let place = LayerTransform(x: Double(doc.size.width / 2), y: Double(doc.size.height / 2), scaleX: Double(box.width) / Double(w), scaleY: Double(box.height) / Double(h))
        var layer = DocLayer(.paint(PaintContent(width: w, height: h, transform: place, bitmapAssetID: made[0].assetID)), name: name(text, .image, in: doc))
        layer.generative = GenerativeLayer(kind: .image, variations: made)
        var d = doc
        let id = DocumentLayerOps.insertNew(layer, active: active, in: &d)
        return Made(doc: d, layer: id, count: made.count)
    }

    /// The engine's pictures in the document's pixels, cut to the shape of `size` from the middle, all
    /// `content` big (nil: as big as the first one came).
    static func pictures(_ prompt: String, engine: any TextToImageEngine, size: CGSize, content: CGSize?, count: Int, format f: DocPixelFormat) async throws -> [CGImage] {
        try Task.checkCancellation()
        let got = try await engine.generate(prompt: prompt, width: max(1, Int(size.width.rounded())), height: max(1, Int(size.height.rounded())), count: max(1, count))
        guard let a = got.first else { throw InpaintError.badResult }
        let shape = max(size.width, 1) / max(size.height, 1)
        let W = min(CGFloat(a.width), CGFloat(a.height) * shape)
        let out = content ?? CGSize(width: max(1, W.rounded()), height: max(1, (W / shape).rounded()))
        return try got.prefix(max(1, count)).map { cg in
            let img = CIImage(cgImage: cg), w = CGFloat(cg.width), h = CGFloat(cg.height), k = max(out.width / w, out.height / h)
            let r = CGRect(origin: .zero, size: out)
            let put = img.clampedToExtent().transformed(by: CGAffineTransform(a: k, b: 0, c: 0, d: k, tx: (out.width - w * k) / 2, ty: (out.height - h * k) / 2)).cropped(to: r)
            guard let own = DocumentPixels.cgImage(abs(k - 1) < 1e-6 && w == out.width && h == out.height ? img : put, f) else { throw InpaintError.badResult }
            return own
        }
    }

}

/// Generate Image's shapes.
public enum GenerativeShape: String, CaseIterable, Identifiable, Sendable {
    case square, landscape, portrait, widescreen, vertical
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .square: "Square (1:1)"
        case .landscape: "Landscape (4:3)"
        case .portrait: "Portrait (3:4)"
        case .widescreen: "Widescreen (16:9)"
        case .vertical: "Vertical (9:16)"
        }
    }
    public var aspect: Double {
        switch self { case .square: 1; case .landscape: 4.0 / 3; case .portrait: 3.0 / 4; case .widescreen: 16.0 / 9; case .vertical: 9.0 / 16 }
    }
    /// The size with this long side, px.
    public func size(long: Int) -> (width: Int, height: Int) {
        let l = Double(max(1, long))
        return aspect >= 1 ? (Int(l), max(1, Int((l / aspect).rounded()))) : (max(1, Int((l * aspect).rounded())), Int(l))
    }
}
