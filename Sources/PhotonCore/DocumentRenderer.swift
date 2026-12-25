import CoreGraphics
import CryptoKit
import CoreImage
import Foundation
import ImageIO

/// Composites a `PhotonDocument`.
///
/// Contract:
/// - `render` returns the canvas at `scale` (1 = full size) with extent origin (0,0) and size
///   canvas × scale, transparent where nothing is painted (the view draws the checkerboard).
/// - Rules follow the design doc: bottom to top; per layer content → erase → Fill → styles →
///   layer mask × vector mask → blend + Opacity; clipping sets; Pass Through vs isolated groups;
///   gamma-encoded blending; adjustment layers act on what is below them in their group/clip set.
/// - Image layers render through `Pipeline.render` from the package's asset, at the size their
///   transform needs, cached per (asset, settings, size).
///
/// Blending happens on sRGB-encoded, premultiplied values, so Normal at 50% of black over white is
/// 128 and Multiply is a × b on the 0…255 numbers, as in Photoshop. The output is linear light
/// again (Core Image's working space), ready for any CIContext.
///
/// Thread-safe: renders may run off the main thread, several at once. See `DocumentRenderCache`
/// for what is cached.
public final class DocumentRenderer: @unchecked Sendable {
    public let package: DocumentPackage
    let cache: DocumentRenderCache
    /// Renders one plane of a CMYK document (InkDocument.swift) for `root`; nil on every other renderer.
    let plane: InkPlane?
    private(set) weak var root: DocumentRenderer?
    private var planes: [InkPlane: DocumentRenderer] = [:]
    private let planeLock = NSLock()
    func planeRenderer(_ p: InkPlane) -> DocumentRenderer {
        planeLock.lock(); defer { planeLock.unlock() }
        if let hit = planes[p] { return hit }
        let made = DocumentRenderer(plane: p, of: self)
        planes[p] = made
        return made
    }
    private init(plane: InkPlane, of root: DocumentRenderer) {
        package = root.package; depth = root.depth; self.plane = plane; self.root = root
        cache = DocumentRenderCache(sharing: root.cache); clips = root.clips
    }
    /// Color Settings' blending for this renderer alone (tests); nil: Photon's own (`ColorBlending.current`).
    var colorBlending: ColorBlending?
    private var lastBlending: ColorBlending?
    private let blendingLock = NSLock()

    /// What to mix colours with now. A picture kept from before it changed (a nested document's) is let go.
    func blendingNow() -> ColorBlending {
        let b = colorBlending ?? root?.colorBlending ?? .current
        blendingLock.lock()
        let changed = lastBlending != nil && lastBlending != b
        lastBlending = b
        blendingLock.unlock()
        if changed { cache.removeAll() }
        return b
    }

    /// The frames of the clips on a video timeline.
    let clips: VideoLayerReader

    /// How deep this renderer sits inside nested smart objects (a document in a document…).
    let depth: Int
    /// Nested `.photon` smart objects: their renderer and document, by package path.
    private var nested: [String: (modified: Date?, doc: PhotonDocument, renderer: DocumentRenderer)] = [:]
    private let nestedLock = NSLock()
    private let flattenLock = NSLock()
    private var flattenedFiles: [String: URL] = [:]
    static let maxNesting = 4

    public convenience init(package: DocumentPackage) { self.init(package: package, depth: 0) }
    init(package: DocumentPackage, depth: Int) { self.package = package; self.depth = depth; plane = nil; cache = DocumentRenderCache(); clips = VideoLayerReader() }

    /// The whole canvas, composited.
    public func render(_ doc: PhotonDocument, scale: CGFloat) -> CIImage {
        let doc = doc.composed()                                     // the moment under the playhead (VideoTimeline.swift)
        if doc.canvas.hasPlanes, plane == nil { return inkPicture(doc, scale: scale, prefixCache: true).look }
        return DocumentRenderPass(self, doc, scale: scale, prefixCache: true).run()
    }

    /// Only some layers (merge down, stamp, thumbnails), composited on transparency. A group in
    /// `ids` comes with all its children; a group only some of whose children are listed keeps
    /// just those, without the group's own mask, opacity or blending.
    public func render(_ doc: PhotonDocument, layers ids: Set<UUID>, scale: CGFloat) -> CIImage {
        var d = doc.composed()
        d.layers = Self.filter(d.layers, ids)
        if doc.canvas.hasPlanes, plane == nil { return inkPicture(d, scale: scale, prefixCache: false).look }
        return DocumentRenderPass(self, d, scale: scale, prefixCache: false).run()
    }

    /// One layer's own content (before mask/blend), for the Layers panel thumbnail, fitted in `maxEdge`.
    /// nil for adjustment layers (the panel shows their icon).
    public func thumbnail(_ layerID: UUID, in doc: PhotonDocument, maxEdge: CGFloat) -> CGImage? {
        guard let l = doc.layer(layerID), maxEdge > 0 else { return nil }
        var scale: CGFloat = 1
        let raw: (DocumentRenderPass) -> CIImage?
        switch l.content {
        case .adjustment:
            return nil
        case .fill, .group:
            scale = min(1, maxEdge / CGFloat(max(doc.canvas.width, doc.canvas.height)))
            raw = { $0.content(l)?.placed }
        case .image where l.backgroundFills != nil, .paint where l.backgroundFills != nil:
            scale = min(1, maxEdge / CGFloat(max(doc.canvas.width, doc.canvas.height)))
            raw = { $0.content(l)?.placed }
        default:
            let size = Self.contentSize(of: l, in: doc)
            raw = { $0.raster(l, need: maxEdge / max(size.width, size.height, 1))?.image }
        }
        var img: CIImage
        if doc.canvas.hasPlanes, plane == nil {
            guard let p = inkPlanes(doc, scale: scale, raw) else { return nil }
            img = p.look
        } else {
            let pass = DocumentRenderPass(self, doc, scale: scale, prefixCache: false)
            guard let i = raw(pass) else { return nil }
            img = pass.decode(i)
        }
        let ext = img.extent
        guard ext.width > 0, ext.height > 0, !ext.isInfinite else { return nil }
        let f = min(1, maxEdge / max(ext.width, ext.height))
        img = img
            .transformed(by: CGAffineTransform(translationX: -ext.minX, y: -ext.minY).concatenating(CGAffineTransform(scaleX: f, y: f)))
        return cgImage(img.cropped(to: CGRect(x: 0, y: 0, width: (ext.width * f).rounded(), height: (ext.height * f).rounded())),
                       colorSpace: doc.canvas.colorSpace)
    }

    /// The layer's mask as rendered (grey, canvas extent at `scale`), for mask thumbnails and
    /// overlays. Shown even while the mask is disabled. nil when the layer has no layer mask.
    public func maskImage(_ layerID: UUID, in doc: PhotonDocument, scale: CGFloat) -> CIImage? {
        probe(layerID, in: doc, scale: scale).mask
    }

    /// The layer's vector mask as rendered (grey, canvas extent at `scale`), with its feather,
    /// density and invert. nil when the layer has none.
    public func vectorMaskImage(_ layerID: UUID, in doc: PhotonDocument, scale: CGFloat) -> CIImage? {
        probe(layerID, in: doc, scale: scale).vector
    }

    private func probe(_ id: UUID, in doc: PhotonDocument, scale: CGFloat) -> (mask: CIImage?, vector: CIImage?) {
        let inks = doc.canvas.hasPlanes && plane == nil
        let pass = DocumentRenderPass(inks ? planeRenderer(.cmy) : self, doc, scale: scale, prefixCache: false)
        if inks { pass.share = InkShare() }
        pass.probe = id
        _ = pass.composite(doc.layers, onto: pass.clear)
        return (pass.probedMask, pass.probedVector)
    }

    /// A rendered image as an 8-bit CGImage in the document's colour space (previews, thumbnails).
    public func cgImage(_ image: CIImage, colorSpace: DocColorSpace) -> CGImage? {
        if colorSpace.isGray { return DocumentPixels.cgImage(image, DocPixelFormat(space: colorSpace, bits: 8)) }
        return DocumentRenderer.context.createCGImage(image, from: image.extent.integral, format: .RGBA8, colorSpace: colorSpace.cgSpace)
    }

    /// A rendered image as a pixel layer stores it: the document's profile at its bit depth
    /// (merges, stamps, brush sources). Pass `doc.canvas.pixelFormat`.
    public func cgImage(_ image: CIImage, format: DocPixelFormat) -> CGImage? {
        DocumentPixels.cgImage(image, format)
    }

    /// Forget cached renders (after an asset changed on disk).
    /// Nested smart objects' renderers go too (their caches hold their own developed photos).
    public func invalidate() {
        cache.removeAll()
        clips.closeAll()
        nestedLock.lock()
        let children = nested.values.map(\.renderer)
        nested = [:]
        nestedLock.unlock()
        planeLock.lock(); let halves = Array(planes.values); planeLock.unlock()
        for p in halves { p.cache.removeAll() }
        for c in children { c.invalidate() }
    }

    public static let context = CIContext(options: [.cacheIntermediates: false])

    // MARK: Geometry helpers (shared with the tools)

    /// A layer's own content size in px: what its transform maps onto the canvas and what linked
    /// masks are normalised to. Measures point text, unlike `DocLayer.contentSize`.
    public static func contentSize(of l: DocLayer, in doc: PhotonDocument) -> CGSize {
        switch l.content {
        case .text(let t): LayerRaster.textSize(t, ppi: doc.canvas.ppi)
        case .shape(let s): shapeContentSize(s)
        default: l.contentSize(canvas: doc.canvas)
        }
    }

    /// The canvas-space bounds of a layer's content (nil for full-canvas kinds).
    public static func bounds(of l: DocLayer, in doc: PhotonDocument) -> CGRect? {
        guard let t = l.content.transform else { return nil }
        let b = t.bounds(content: contentSize(of: l, in: doc))
        return l.backgroundFills == nil ? b : b.union(doc.canvasRect)
    }

    /// Raster px per content px for type: quarter-octave steps up to 8× (so scaled-up text is
    /// drawn, not enlarged), kept under about 24 megapixels.
    static func textBucket(_ r: CGFloat, area: CGFloat) -> CGFloat {
        guard r.isFinite, r > 0 else { return 1 }
        let k = pow(2, (log2(r) * 4).rounded(.up) / 4)
        let cap = (24_000_000 / max(area, 1)).squareRoot()
        return max(min(k, 8, max(cap, 1.0 / 256)), 1.0 / 256)
    }

    static func shapeContentSize(_ s: ShapeContent) -> CGSize {
        let b = s.path.bounds
        return CGSize(width: max(b.width, 1), height: max(b.height, 1))
    }

    /// Raster px per content px to render at: steps of √2 rounded up, never above 1 (a layer's
    /// content never has more pixels than its own), so a zoom or scale change within a step
    /// reuses the cached raster and the final resample shrinks by less than √2.
    static func bucket(_ r: CGFloat) -> CGFloat {
        guard r.isFinite, r > 0 else { return 1 }
        if r >= 1 { return 1 }
        let k = (log2(r) * 2).rounded(.up) / 2
        return max(pow(2, k), 1.0 / 256)
    }

    static func filter(_ ls: [DocLayer], _ ids: Set<UUID>) -> [DocLayer] {
        var out: [DocLayer] = []
        var baseKept = false
        for l in ls {
            if ids.contains(l.id) {
                var c = l
                if c.clipped && !baseKept { c.clipped = false }   // its base isn't part of this render
                if !c.clipped { baseKept = true }
                out.append(c)
                continue
            }
            if !l.clipped { baseKept = false }
            guard case .group(var g) = l.content else { continue }
            let kids = filter(g.children, ids)
            guard !kids.isEmpty else { continue }
            g.children = kids
            g.passThrough = true
            var c = DocLayer(.group(g), name: l.name)
            c.id = l.id
            out.append(c)
            baseKept = true
        }
        return out
    }

    // MARK: Loading (cached)

    func source(_ assetID: String, url known: URL? = nil) -> DocumentRenderCache.Source? {
        let key = assetID as NSString
        if let hit = cache.sources.object(forKey: key) { return hit }
        if let f = VideoLayerFrame.parse(assetID) {
            let url = package.assetURL(f.asset)
            guard let img = clips.frame(url, at: f.seconds) else { return nil }
            let s = DocumentRenderCache.Source(SourceImage(frame: img, of: url))
            cache.sources.setObject(s, forKey: key)
            return s
        }
        let url = known ?? package.assetURL(assetID)
        let raw = PhotoScanner.rawExtensions.contains(url.pathExtension.lowercased())
        guard let src = try? SourceImage(url: url, isRAW: raw) else { return nil }
        let s = DocumentRenderCache.Source(src)
        cache.sources.setObject(s, forKey: key)
        return s
    }

    /// An image file; `raw` reads its numbers without colour management (frozen grey masks).
    func fileImage(_ url: URL, raw: Bool) -> CIImage? {
        let key = ((raw ? "raw:" : "cm:") + url.path) as NSString
        if let hit = cache.files.object(forKey: key) { return hit.image }
        guard let img = CIImage(contentsOf: url, options: raw ? [.colorSpace: NSNull()] : [:]) else { return nil }
        let out = img.transformed(by: CGAffineTransform(translationX: -img.extent.minX, y: -img.extent.minY))
        cache.files.setObject(.init(out), forKey: key)
        return out
    }

    /// A pixel layer's stored bitmap (DocumentPixels.swift: any depth, in its own profile).
    func bitmap(_ assetID: String?) -> CGImage? {
        guard let assetID else { return nil }
        let key = assetID as NSString
        if let hit = cache.bitmaps.object(forKey: key) { return hit.image }
        guard let cg = plane.flatMap({ package.inkBitmap(assetID)?[$0] }) ?? planeOf(assetID) ?? package.bitmap(assetID) else { return nil }
        cache.bitmaps.setObject(.init(cg), forKey: key)
        return cg
    }

    /// An asset without inks of its own (a picture stored as RGB) as this plane's numbers.
    private func planeOf(_ id: String) -> CGImage? {
        guard let plane, let cg = package.bitmap(id) else { return nil }
        let light = CIImage(cgImage: cg), profile = package.inkProfile ?? .working
        return DocumentPixels.cgImage(DocKernels.decode(profile.separate(light, plane)), DocPixelFormat(space: .sRGB, bits: cg.bitsPerComponent))
    }

    var maskLoader: (String) -> CIImage? {
        { [unowned self] id in
            let url = self.package.maskURL(MaskRasterPlacement.file(id))
            return (MaskRaster.live(url) ?? self.fileImage(url, raw: true)).map { MaskRasterPlacement.place($0, id) }
        }
    }
    var fillLoader: (String) -> CIImage? { { [unowned self] f in self.fileImage(self.package.assetURL(f), raw: false) } }

    /// An image layer's developed photo (linear, origin 0,0) at `bucket` raster px per content px.
    func developed(_ layerID: UUID, _ i: ImageContent, bucket rb: CGFloat, in space: DocColorSpace = .sRGB) -> CIImage? {
        if let root { return root.developed(layerID, i, bucket: rb, in: space) }          // both planes read one photo
        // linked and nested smart objects (LinkedAssets.swift): keyed by the file's date too
        var url = LinkedAssets.url(i, package: package)
        var srcKey = i.linkedPath.map { "\($0)@\(i.linkedModified?.timeIntervalSinceReferenceDate ?? 0)" } ?? i.assetID
        if LinkedAssets.hasLayers(url) {
            // Camera Raw settings on a smart object made of layers work on its flattened picture
            guard i.settings != EditSettings() else { return nestedDocument(url, i, bucket: rb) }
            guard let flat = flattened(url, stack: i.stackMode) else { return nil }
            srcKey = flat.path
            url = flat
        }
        let sh = cache.settingsHash(layerID, i.settings)
        // a CMYK document takes a CMYK file's own inks (InkPlaced.swift); edits in Photon are made in RGB
        let inks = space.isCMYK && i.settings.isDefault ? space.ink : nil
        let key = "\(srcKey)|\(sh)|\(rb)|\(i.pixelWidth)x\(i.pixelHeight)\(inks.map { "|" + $0.id } ?? "")" as NSString
        if let hit = cache.developed.object(forKey: key) { return hit.image }
        guard let src = source(srcKey, url: url) else { return nil }
        src.lock.lock()
        let e = i.settings
        let full = Pipeline.outputSize(src.image, e)
        let k = rb * CGFloat(max(i.pixelWidth, 1)) / max(full.width, 1)
        let maxDim: CGFloat? = k >= 0.999 ? nil : max(8, (k * max(src.image.size.width, src.image.size.height)).rounded(.up))
        let img = Self.develop(src.image, e, maxDimension: maxDim, fill: fillLoader)
        cache.count(develop: true)
        // rendered while the source is locked: its recipe depends on the decoder's current state
        var (out, cost) = DocumentRenderCache.materialize(img, context: Self.context)
        src.lock.unlock()
        guard out.extent.width >= 1, out.extent.height >= 1 else { return nil }
        if let inks, let own = InkFiles.placed(url, size: out.extent.size, in: inks) {
            let (kept, more) = Self.materialize(own)
            out.carriedInk = kept
            cost += more
        }
        cache.developed.setObject(.init(out), forKey: key, cost: max(cost, 1))
        if VideoLayerFrame.parse(srcKey) != nil { cache.onlyVideoFrame(layerID, key, source: srcKey as NSString) }
        return out
    }

    /// A nested (or linked) `.photon` smart object: that document's composite (linear, origin 0,0)
    /// at `bucket` raster px per content px, rendered by its own renderer and cached by the
    /// document's modification date.
    func nestedDocument(_ url: URL, _ i: ImageContent, bucket rb: CGFloat) -> CIImage? {
        guard depth < Self.maxNesting else { return nil }
        let modified = LinkedAssets.modified(url)
        let key = "doc|\(url.path)|\(modified?.timeIntervalSinceReferenceDate ?? 0)|\(rb)|\(i.pixelWidth)x\(i.pixelHeight)|\(i.stackMode?.rawValue ?? "")" as NSString
        if let hit = cache.developed.object(forKey: key) { return hit.image }
        guard let (d, child) = nestedEntry(url, modified) else { return nil }
        let k = rb * CGFloat(max(i.pixelWidth, 1)) / CGFloat(max(d.canvas.width, 1))
        let img: CIImage
        if let mode = i.stackMode {
            guard let whole = child.stackPicture(mode, d, url, modified) else { return nil }
            img = LayerStack.scaled(whole, k)
        } else { img = child.render(d, scale: k) }
        cache.count(develop: true)
        var (out, cost) = DocumentRenderCache.materialize(img, context: Self.context)
        if let ink = img.carriedInk {                    // a CMYK or Lab document inside one: its own numbers
            let (kept, more) = Self.materialize(ink)
            out.carriedInk = kept
            cost += more
        }
        guard out.extent.width >= 1, out.extent.height >= 1 else { return nil }
        cache.developed.setObject(.init(out), forKey: key, cost: max(cost, 1))
        return out
    }

    /// A picture's planes, drawn and kept.
    private static func materialize(_ ink: InkPicture) -> (InkPicture, Int) {
        let c = DocumentRenderCache.materialize(ink.cmy, context: context)
        let k = ink.k === ink.cmy ? (c.0, 0) : DocumentRenderCache.materialize(ink.k, context: context)
        return (InkPicture(cmy: c.0, k: k.0, profile: ink.profile), c.1 + k.1)
    }

    /// The nested document at `url` and its renderer, read again when the file changed.
    private func nestedEntry(_ url: URL, _ modified: Date?) -> (PhotonDocument, DocumentRenderer)? {
        nestedLock.lock(); defer { nestedLock.unlock() }
        if let e = nested[url.path], LinkedAssets.same(e.modified, modified) { return (e.1, e.renderer) }
        guard let p = try? LinkedAssets.layered(url), let d = try? p.read() else { return nil }
        let r: DocumentRenderer
        if let old = nested[url.path]?.renderer, old.package.directory == p.directory { r = old } else { r = DocumentRenderer(package: p, depth: depth + 1) }
        r.invalidate()
        nested[url.path] = (modified, d, r)
        return (d, r)
    }

    /// A nested (or linked) `.photon` smart object flattened at full size into a temporary PNG, in
    /// its own profile and depth: the "photo" Camera Raw develops. Made again when it changes.
    public func flattened(_ url: URL, stack: StackMode? = nil) -> URL? {
        guard depth < Self.maxNesting else { return nil }
        let modified = LinkedAssets.modified(url)
        let stamp = "\(url.standardizedFileURL.path)|\(modified?.timeIntervalSinceReferenceDate ?? 0)" + (stack.map { "|" + $0.rawValue } ?? "")
        let name = SHA256.hash(data: Data(stamp.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("photon-smart-objects", isDirectory: true)
        let out = dir.appendingPathComponent(name + ".png")
        flattenLock.lock(); defer { flattenLock.unlock() }
        if FileManager.default.fileExists(atPath: out.path) { return out }
        guard let (d, child) = nestedEntry(url, modified),
              let img = stack == nil ? child.render(d, scale: 1) : child.stackPicture(stack!, d, url, modified),
              let cg = child.cgImage(img, format: d.canvas.pixelFormat) else { return nil }
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try SafeFiles.replacing(out) { try DocumentPackage.writePNG(cg, to: $0) }
        } catch { return nil }
        let kept = url.path + (stack.map { "|" + $0.rawValue } ?? "")
        if let old = flattenedFiles[kept], old != out { try? FileManager.default.removeItem(at: old) }
        flattenedFiles[kept] = out
        return out
    }

    /// `Pipeline.render`, with Remove fills read from the package's assets rather than beside
    /// the photo (fills come into a document with its photo).
    static func develop(_ src: SourceImage, _ e: EditSettings, maxDimension: CGFloat?, fill: (String) -> CIImage?) -> CIImage {
        let hasFills = e.layers.contains { if case .retouch(let r) = $0.adjustment { return !r.fills.isEmpty }; return false }
        guard hasFills else { return Pipeline.render(src, e, maxDimension: maxDimension) }
        var img = Pipeline.develop(src, e, maxDimension: maxDimension)
        img = applyPhotoLayers(img, e.layers, subjectKey: Pipeline.subjectKey(src, e), fill: fill)
        img = Detail.sharpen(img, e.detail, scale: Pipeline.detailScale(img, src, e))
        if !e.crop.isFull { img = Pipeline.applyCrop(img, e.crop) }
        return HDR.finish(Effects.apply(img, e.effects, scale: Pipeline.detailScale(img, src, e, cropped: true)), e.hdr, .sdr)
    }

    /// `Pipeline.applyLayers` with fills from `fill`.
    static func applyPhotoLayers(_ base: CIImage, _ layers: [Layer], subjectKey: String, fill: (String) -> CIImage?) -> CIImage {
        let ext = base.extent
        var out = base
        let subject = { SubjectMasker.mask(for: base, key: subjectKey) }
        for layer in layers where layer.visible && layer.opacity > 0 {
            let top: CIImage
            if case .retouch(let r) = layer.adjustment {
                top = placeFills(Retouch(strokes: r.strokes).apply(to: out, load: fill), r.fills, load: fill).cropped(to: ext)
            } else {
                top = layer.adjustment.applied(toPhoto: out).cropped(to: ext)
            }
            let m = layer.mask.flatMap { $0.isTrivial ? nil : MaskRenderer.render($0, base: base, subject: subject, key: subjectKey) }
            out = Pipeline.mixLayer(layer, top, over: out, mask: m, extent: ext)
        }
        return out
    }

    /// Remove's fill patches placed on `img` (as `Retouch.applyFills`, files from `load`).
    static func placeFills(_ img: CIImage, _ fills: [FillPatch], load: (String) -> CIImage?) -> CIImage {
        var out = img
        let ext = img.extent
        for f in fills {
            guard var patch = load(f.file), patch.extent.width > 0, patch.extent.height > 0 else { continue }
            if f.turns % 4 != 0 { patch = Pipeline.turn(patch, f.turns) }
            let r = CGRect(x: ext.minX + CGFloat(f.x) * ext.width, y: ext.minY + (1 - CGFloat(f.y + f.h)) * ext.height,
                           width: CGFloat(f.w) * ext.width, height: CGFloat(f.h) * ext.height)
            let placed = patch
                .transformed(by: CGAffineTransform(scaleX: r.width / patch.extent.width, y: r.height / patch.extent.height))
                .transformed(by: CGAffineTransform(translationX: r.minX, y: r.minY))
            out = placed.composited(over: out).cropped(to: ext)
        }
        return out
    }
}

// MARK: - One render

extension DocumentRenderer {
    static func paintKey(_ kind: String, _ p: PaintContent, _ items: ArraySlice<PaintItem>, _ w: Int, _ h: Int, _ format: DocPixelFormat) -> Int {
        var hh = Hasher()
        hh.combine(kind); hh.combine(items); hh.combine(p.bitmapAssetID); hh.combine(p.width); hh.combine(w); hh.combine(h); hh.combine(format)
        return hh.finalize()
    }

    /// A pixel layer's own pixels (its bitmap and everything painted on it) at `w` × `h`, kept from
    /// one call to the next. With a stroke on top of what was drawn already (being painted, or just
    /// added), it starts from that picture instead of every stroke the layer has had.
    func paintPicture(_ p: PaintContent, w: Int, h: Int, format: DocPixelFormat) -> CGImage? {
        if format.space.hasPlanes, plane == nil { return inkPaint(p, w: w, h: h, format: format) }
        return painted(p, p.items[...], w, h, format)?.bitmap
    }
    func paintBitmap(_ p: PaintContent, w: Int, h: Int, format: DocPixelFormat, tile: ((PatternFill) -> CGImage?)?) -> CGImage? {
        painted(p, p.items[...], w, h, format, tile: tile)?.bitmap
    }

    /// The same for the compositor. Layers that show one bitmap (a duplicated layer) must also share
    /// one `CIImage` of it: with one each, Core Image takes the two for one picture in the plan it
    /// keeps of a drawing, and uses that plan again once one of them has been painted on, whose
    /// paint is then missing (SharedPictureTests).
    func paintImage(_ p: PaintContent, w: Int, h: Int, format: DocPixelFormat, tile: ((PatternFill) -> CGImage?)? = nil) -> CIImage? {
        painted(p, p.items[...], w, h, format, tile: tile)?.image
    }

    private func painted(_ p: PaintContent, _ items: ArraySlice<PaintItem>, _ w: Int, _ h: Int, _ format: DocPixelFormat,
                         tile: ((PatternFill) -> CGImage?)? = nil) -> DocumentRenderCache.Box? {
        let k = "\(Self.paintKey("paint", p, items, w, h, format))" as NSString
        if let hit = cache.drawn.object(forKey: k), hit.bitmap != nil { return hit }
        var before: CGImage?
        if items.count > 1 || p.bitmapAssetID != nil, !items.isEmpty {
            let under = Self.paintKey("paint", p, items.dropLast(), w, h, format)
            before = cache.drawn.object(forKey: "\(under)" as NSString)?.bitmap
            if before == nil, cache.wanted.again(under) { before = painted(p, items.dropLast(), w, h, format, tile: tile)?.bitmap }
            if before != nil { cache.countPaintResume() }
        }
        var part = p
        part.items = Array(before != nil ? items.suffix(1) : items)
        let cg = LayerRaster.paint(part, w: w, h: h, wide: format.wide, bitmap: before ?? bitmap(p.bitmapAssetID), assets: package.assetsDirectory,
                                   source: { self.bitmap($0) }, tile: tile, space: format.space) { m in
            let base = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0)).cropped(to: CGRect(x: 0, y: 0, width: w, height: h))
            let grey = MaskRenderer.render(m, base: base, subject: nil, rasters: self.maskLoader)
            if format.wide { return SelectionBitmap(grey, width: w, height: h, deep: true).cgImage }        // a soft edge has more than 256 steps
            return LayerRaster.grayCG(grey, context: Self.context)
        }
        cache.countDraw()
        guard let cg else { return nil }
        let out = DocumentRenderCache.Box(LayerRaster.encoded(cg), bitmap: cg)
        cache.drawn.setObject(out, forKey: k, cost: max(w * h * (format.wide ? 8 : 4), 1))
        return out
    }
}

/// One composite of one document at one scale. Images are encoded premultiplied until `run`
/// decodes the finished canvas.
final class DocumentRenderPass {
    unowned let r: DocumentRenderer
    let doc: PhotonDocument
    let s: CGFloat
    let canvas: CGRect
    let usePrefix: Bool
    let blending: ColorBlending
    var cache: DocumentRenderCache { r.cache }

    /// Set to record one layer's masks while compositing (`maskImage`).
    var probe: UUID?
    var probedMask: CIImage?
    var probedVector: CIImage?

    /// Shallow knockout stops: the backdrop each enclosing isolated group or clipping set started
    /// from (innermost last). Pass Through groups add none (AdvancedBlending.swift).
    var knockoutScopes: [CIImage] = []

    /// Deep knockout's stop: the Background layer alone, or transparency when there is none.
    private(set) lazy var deepStop: CIImage = {
        guard let bg = doc.layers.first, bg.isBackground, bg.visible else { return clear }
        return compositeLayerBody(bg, onto: clear)
    }()

    func knockoutStop(_ k: AdvancedBlending.Knockout) -> CIImage {
        k == .shallow ? knockoutScopes.last ?? deepStop : deepStop
    }

    init(_ r: DocumentRenderer, _ doc: PhotonDocument, scale: CGFloat, prefixCache: Bool) {
        self.r = r; self.doc = doc; self.s = max(scale, 1e-4); self.usePrefix = prefixCache
        blending = r.blendingNow()
        canvas = CGRect(x: 0, y: 0, width: CGFloat(doc.canvas.width) * self.s, height: CGFloat(doc.canvas.height) * self.s)
    }

    // A CMYK document's passes (InkDocument.swift): what the two tell each other, how often this one
    // came by a layer, and what it runs to find out, if that is all it is for.
    var share: InkShare?
    var visits: [String: Int] = [:]
    var goal: InkShare.Key?
    var reachedGoal = false

    var clear: CIImage { CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0)).cropped(to: canvas) }

    func run() -> CIImage {
        decode(compositeTop(doc.layers)).cropped(to: canvas)
    }

    /// The finished canvas in the document's numbers.
    func numbers() -> CIImage { compositeTop(doc.layers).cropped(to: canvas) }

    // MARK: Layer lists

    /// The top level, resuming from the cached composite below the layer being edited.
    func compositeTop(_ layers: [DocLayer]) -> CIImage {
        guard usePrefix, probe == nil, !layers.isEmpty,
              canvas.width * canvas.height <= CGFloat(DocumentRenderCache.maxMaterializedPixels) else {
            return composite(layers, onto: clear)
        }
        var hashes: [Int] = []
        var running = Hasher()
        running.combine(s); running.combine(doc.canvas); running.combine(blending)
        running.combine(doc.globalLightAngle); running.combine(doc.globalLightAltitude)   // layer styles use it
        for l in layers {
            cache.hash(l, into: &running)
            hashes.append(running.finalize())
        }
        // a boundary may not split a clipping set
        func boundary(_ b: Int) -> Bool { b == layers.count || !layers[b].clipped }
        var start = 0
        var acc = clear
        for b in stride(from: layers.count, through: 1, by: -1) where boundary(b) {
            if let hit = cache.prefixes.object(forKey: NSNumber(value: hashes[b - 1])) {
                start = b; acc = hit.image; cache.count(develop: false); break
            }
        }
        let hot = cache.hotIndex(hashes)
        func store(_ b: Int, _ img: CIImage) -> CIImage {
            let (m, cost) = DocumentRenderCache.materialize(img, context: DocumentRenderer.context)
            guard cost > 0 else { return img }
            let out = m.cropped(to: canvas)
            cache.prefixes.setObject(.init(out), forKey: NSNumber(value: hashes[b - 1]), cost: cost)
            return out
        }
        acc = composite(layers, onto: acc, from: start) { i, a in
            // the layer at `hot` is the one changing between renders: keep what is below it
            if let hot, i == hot, i > start, boundary(i) { return store(i, a) }
            return a
        }
        if let hot, hot == layers.count, start < layers.count { acc = store(layers.count, acc) }
        return acc
    }

    /// Composites `layers` (bottom to top) onto `acc`, honouring clipping sets unless told not to
    /// (the clipped layers of a set composite among themselves). `willComposite` sees the
    /// composite before each unit.
    func composite(_ layers: [DocLayer], onto start: CIImage, from first: Int = 0, ignoreClipping: Bool = false,
                   willComposite: ((Int, CIImage) -> CIImage)? = nil) -> CIImage {
        var acc = start
        var i = first
        while i < layers.count, !reachedGoal {
            if let f = willComposite { acc = f(i, acc) }
            var j = i + 1
            if !ignoreClipping { while j < layers.count, layers[j].clipped { j += 1 } }
            acc = j > i + 1 ? clipSet(layers[i], Array(layers[(i + 1)..<j]), onto: acc) : compositeLayer(layers[i], onto: acc)
            i = j
        }
        return acc
    }

    func isVisible(_ l: DocLayer) -> Bool {
        if l.visible { return true }
        guard let probe, l.isGroup else { return false }
        return DocumentRenderPass.contains(l, probe)   // probing: reach the layer inside a hidden group
    }

    static func contains(_ l: DocLayer, _ id: UUID) -> Bool {
        l.children.contains { $0.id == id || contains($0, id) }
    }

    /// One layer (not a clipping set) onto `acc`, then Advanced Blending ▸ Channels.
    func compositeLayer(_ l: DocLayer, onto acc: CIImage) -> CIImage {
        let out = StackRoom.with { compositeLayerBody(l, onto: acc) }          // a group's layers, or a document's, are inside this
        guard l.visible, let b = channelsHere(l.advancedBlending), !b.allChannels else { return out }
        return DocKernels.channels(acc, out, b, extent: canvas)
    }

    func compositeLayerBody(_ l: DocLayer, onto acc: CIImage) -> CIImage {
        record(l, below: acc)
        guard isVisible(l) else { return acc }
        if case .group(let g) = l.content, let a = g.artboard { return compositeArtboard(l, g, a, onto: acc) }   // ArtboardRender.swift
        switch l.content {
        case .adjustment(let a):
            return adjust(l, a, onto: acc)
        case .group(let g) where g.passThrough:
            // Children composite straight onto what is below; the group's mask and Opacity × Fill
            // then mix between before and after. Layer styles come from the group's own merged
            // content (as Photoshop computes a group's fx): the ones behind go under it, the
            // others over it, all at Opacity only, so Fill 0 keeps them, as on any layer.
            let m = masks(l, below: acc, content: nil)
            var below = acc
            var fx = StyleStack()
            if l.hasActiveStyles, let c = content(l) {
                fx = styleStack(l, DocKernels.scale(c.placed, by: m), footprint: canvas, below: acc)
                below = applyStyleColors(fx.behind, onto: below, opacity: l.opacity)
            }
            let after = composite(g.children, onto: below)
            if !fx.interior.isEmpty, let c = content(l) {
                // Overlays and inner effects colour the group's pixels whole, and its soft edges then
                // fade both together (as on a layer: see `place`).
                let shape = DocKernels.scale(c.placed, by: m), grey = DocKernels.alphaToGrey(shape)
                let under = applyStyleColors(fx.behind, onto: acc)
                let own = composite(g.children, onto: under)
                var full = FXKernels.apply("fxUnfade", canvas, [under, m == nil ? own : DocKernels.mix(under, own, mask: m, opacity: 1, extent: canvas), shape])
                if l.fill < 1 { full = mixColors(under, full, mask: nil, opacity: l.fill) }
                full = applyStyleColors(fx.interior(within: shape), onto: full)
                let a = applyStyleColors(fx.top, onto: mixColors(under, full, mask: grey, opacity: 1))
                return l.opacity >= 1 ? a : mixColors(acc, a, mask: nil, opacity: l.opacity)
            }
            let k = l.opacity * l.fill
            let mixed = m == nil && k >= 1 ? after : mixColors(below, after, mask: m, opacity: k)
            return applyStyleColors(fx.overContent, onto: mixed, opacity: l.opacity)
        default:
            guard let out = output(l, below: acc) else { return acc }
            return place(out, l, onto: acc)
        }
    }

    /// A base layer and the clipped layers directly above it: the clipped layers paint onto the
    /// base, limited to its alpha, and the set blends in with the base's blend mode and opacity
    /// (Blend Clipped Layers as Group, Photoshop's default; see `clipSetUngrouped` for off).
    func clipSet(_ base: DocLayer, _ clipped: [DocLayer], onto acc: CIImage) -> CIImage {
        record(base, below: acc)
        guard isVisible(base) else {
            if probe != nil { for c in clipped { record(c, below: acc) } }
            return acc
        }
        if case .adjustment = base.content {
            // Photoshop: an adjustment layer's "pixels" are its masks. The clipped layers
            // composite onto the adjusted backdrop and show only where the base reveals, at the
            // base's Opacity (its Fill only fades the adjustment itself).
            let adjusted = compositeLayer(base, onto: acc)
            let after = composite(clipped, onto: adjusted, ignoreClipping: true)
            let m = masks(base, below: acc, content: nil)
            if m == nil, base.opacity >= 1 { return after }
            return mixColors(adjusted, after, mask: m, opacity: base.opacity)
        }
        let adv = base.blending
        if !adv.blendClippedAsGroup { return clipSetUngrouped(base, clipped, onto: acc) }
        guard let out = output(base, below: acc) else { return acc }
        // Knockout: the base (and so the set) punches through to its stop
        var backdrop = acc
        if let shape = out.knockoutShape {
            backdrop = mixColors(acc, knockoutStop(adv.knockout), mask: shape, opacity: 1)
        }
        var set: CIImage
        if adv.blendInteriorAsGroup, !out.styles.interior.isEmpty {
            // Blend Interior Effects as Group: the effects are part of the base's pixels, at Fill
            let merged = rgbGamma.map { DocKernels.fromBlend(mergeInterior(out.inBlend($0)), $0) } ?? mergeInterior(out)
            set = DocKernels.clipBackdrop(merged, fill: base.fill)
        } else {
            set = DocKernels.clipBackdrop(out.masked, fill: base.fill)
        }
        knockoutScopes.append(set)          // a clipped layer's Shallow knockout stops at the base
        set = composite(clipped, onto: set, ignoreClipping: true)
        knockoutScopes.removeLast()
        if let line = ownStroke(base, below: acc) { set = DocKernels.blend(line, onto: set, mode: .normal, opacity: 1, extent: canvas) }
        if !adv.blendInteriorAsGroup {
            // the base's overlays and inner effects cover the clipped layers too (measured on Photoshop's own files)
            set = applyStyleColors(out.styles.interior(within: out.fxShape), onto: set)
        }
        set = DocKernels.alphaMul(set, out.masked)
        let bi = blendIfMask(base, out.masked, below: backdrop)
        let gamma = blendsAsText(base) ? nil : rgbGamma
        let result = gamma.map { g in
            DocKernels.fromBlend(placeSet(DocKernels.toBlend(set, g), base, out.inBlend(g), onto: DocKernels.toBlend(acc, g), backdrop: DocKernels.toBlend(backdrop, g), blendIf: bi), g)
        } ?? placeSet(set, base, out, onto: acc, backdrop: backdrop, blendIf: bi)
        return DocKernels.channels(acc, result, channelsHere(adv) ?? adv, extent: canvas)
    }

    /// A clipping set, put together, onto the composite, with its base's blend mode, Opacity and effects.
    private func placeSet(_ set: CIImage, _ base: DocLayer, _ out: Output, onto acc: CIImage, backdrop: CIImage, blendIf bi: CIImage?) -> CIImage {
        let result: CIImage
        if out.styles.isEmpty, out.knockoutShape == nil {
            result = blendsAsText(base) ? DocKernels.blendText(set, onto: acc, opacity: base.opacity, mask: bi, gamma: blending.textGamma, extent: canvas)
                : DocKernels.blend(set, onto: acc, mode: base.blend, opacity: base.opacity, mask: bi, seed: DocKernels.seed(for: base.id), picked: picked(base, set, acc, base.blend), lab: isLab, light: isLight, extent: canvas)
        } else {
            guard base.opacity > 0 else { return acc }
            var a = applyStyles(out.styles.behind, onto: backdrop)
            a = blendsAsText(base) ? DocKernels.blendText(set, onto: a, opacity: 1, mask: bi, gamma: blending.textGamma, extent: canvas)
                : DocKernels.blend(set, onto: a, mode: base.blend, opacity: 1, mask: bi, seed: DocKernels.seed(for: base.id), picked: picked(base, set, a, base.blend), lab: isLab, light: isLight, extent: canvas)
            a = applyStyles(out.styles.top, onto: a)
            result = base.opacity >= 1 ? a : DocKernels.mix(acc, a, mask: nil, opacity: base.opacity, extent: canvas)
        }
        return result
    }

    /// Advanced Blending with the channels this plane of a CMYK document has.
    func channelsHere(_ b: AdvancedBlending?) -> AdvancedBlending? {
        guard var b else { return nil }
        guard plane == .k else { b.black = nil; return b }
        let on = b.black != false
        b.red = on; b.green = on; b.blue = on
        return b
    }

    /// A shape's own stroke by itself: Photoshop draws it over the layers clipped to the shape.
    func ownStroke(_ l: DocLayer, below acc: CIImage) -> CIImage? {
        guard case .shape(var s) = l.content, let st = s.stroke, st.width > 0, s.fill != nil else { return nil }
        s.fill = nil
        var line = l
        line.content = .shape(s); line.styles = []
        return output(line, below: acc)?.masked
    }

    /// Blend Clipped Layers as Group off: the base composites on its own, then each clipped layer
    /// blends in its own mode straight onto the composite, limited to the base's shape (its
    /// pixels × masks) at the base's Opacity.
    func clipSetUngrouped(_ base: DocLayer, _ clipped: [DocLayer], onto acc: CIImage) -> CIImage {
        guard let out = output(base, below: acc) else {
            if probe != nil { for c in clipped { record(c, below: acc) } }
            return acc
        }
        var a = DocKernels.channels(acc, place(out, base, onto: acc), channelsHere(base.blending) ?? base.blending, extent: canvas)
        let shape = DocKernels.alphaToGrey(out.masked)
        knockoutScopes.append(a)
        for c in clipped {
            let next = compositeLayer(c, onto: a)
            a = mixColors(a, next, mask: shape, opacity: base.opacity)
        }
        knockoutScopes.removeLast()
        return a
    }

    // MARK: One layer

    struct Output {
        /// Content × masks, before Fill (encoded premultiplied, canvas extent): what is drawn.
        var masked: CIImage
        /// Layer styles, in their groups (see LayerStyleRender.swift).
        var styles: StyleStack
        /// What shapes the effects (alpha; Transparency Shapes Layer off: the masks alone).
        var fxShape: CIImage
        /// Knockout's shape (grey), nil without a knockout.
        var knockoutShape: CIImage?
    }

    struct StyleImage {
        var image: CIImage
        var blend: BlendMode
        var opacity: Double
    }

    func output(_ l: DocLayer, below acc: CIImage) -> Output? {
        guard var c = content(l) else { return nil }
        c = smartFiltered(l, c, below: acc)   // smart filters (SmartFilterRender.swift)
        let adv = l.blending
        // a mask that "hides effects" no longer shapes them: it hides the layer and its effects
        let lm = layerMask(l, below: acc, content: c, force: false)
        let vm = vectorMask(l, content: c, force: false)
        let shapeMask = Self.product(adv.layerMaskHidesEffects ? nil : lm, adv.vectorMaskHidesEffects ? nil : vm)
        let hideMask = Self.product(adv.layerMaskHidesEffects ? lm : nil, adv.vectorMaskHidesEffects ? vm : nil)
        let shaped = DocKernels.scale(c.space != nil && (shapeMask != nil || hideMask != nil || l.hasActiveStyles) ? edged(c.placed) : c.placed, by: shapeMask)
        let masked = DocKernels.scale(shaped, by: hideMask)
        // Transparency Shapes Layer off: effects and knockout spread over the whole layer
        let fxSource = adv.transparencyShapesLayer ? shaped : DocKernels.scale(DocKernels.white(canvas), by: shapeMask)
        let footprint = adv.transparencyShapesLayer && c.space != nil ? c.placed.extent : canvas
        var fx = l.hasActiveStyles ? styleStack(l, fxSource, footprint: footprint, below: acc) : StyleStack()
        if let hideMask { fx = fx.masked(by: hideMask) }
        let fxShape = DocKernels.scale(fxSource, by: hideMask)
        let ko = adv.knockout == .none ? nil : DocKernels.alphaToGrey(fxShape)
        return Output(masked: masked, styles: fx, fxShape: fxShape, knockoutShape: ko)
    }

    /// A placed layer with a pixel of nothing around it, for masks and effects. Without it Core
    /// Image can lose the edge of an enlarged picture it reads more than once (an Inner Shadow, or
    /// two masked copies in one place) and repeat its outermost pixels across the whole canvas.
    func edged(_ img: CIImage) -> CIImage {
        let e = img.extent
        guard !e.isNull, !e.isEmpty, !e.isInfinite, !e.contains(canvas) else { return img }
        return img.composited(over: CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0)).cropped(to: e.insetBy(dx: -1, dy: -1).integral))
    }

    /// Two grey masks multiplied (nil = reveal all).
    static func product(_ a: CIImage?, _ b: CIImage?) -> CIImage? {
        switch (a, b) {
        case (let a?, let b?): DocKernels.maskMul(a, b)
        case (let a?, nil): a
        case (nil, let b?): b
        default: nil
        }
    }

    /// Blend Interior Effects as Group: the interior effects painted onto the layer's own pixels,
    /// in the layer's shape (encoded premultiplied), before Fill and the blend mode.
    func mergeInterior(_ out: Output) -> CIImage {
        let solid = DocKernels.clipBackdrop(out.masked, fill: 1)
        return DocKernels.alphaMul(applyStyles(out.styles.interior(within: out.fxShape), onto: solid), out.fxShape)
    }

    /// Content at Fill in its blend mode (through Blend If); with styles, the styles behind, the
    /// content and the styles over it make one stack that Opacity then fades (Photoshop's fx).
    /// Knockout swaps the backdrop for its stop inside the layer's shape first; Blend Interior
    /// Effects as Group merges the interior effects into the content before it blends.
    func place(_ out: Output, _ l: DocLayer, onto acc: CIImage) -> CIImage {
        guard l.opacity > 0 else { return acc }
        let adv = l.blending
        var base = acc
        if let shape = out.knockoutShape {
            base = mixColors(acc, knockoutStop(adv.knockout), mask: shape, opacity: 1)
        }
        // Blend If: This Layer tests the layer's own pixels, Underlying what it blends onto
        let bi = blendIfMask(l, out.masked, below: base)
        guard let g = blendsAsText(l) ? nil : rgbGamma else { return stack(out, l, onto: acc, base: base, blendIf: bi) }
        return DocKernels.fromBlend(stack(out.inBlend(g), l, onto: DocKernels.toBlend(acc, g), base: DocKernels.toBlend(base, g), blendIf: bi), g)
    }

    /// `place`'s mixing: every picture given is in the numbers colours mix in. `base`: `acc` with Knockout's hole.
    private func stack(_ out: Output, _ l: DocLayer, onto acc: CIImage, base: CIImage, blendIf bi: CIImage?) -> CIImage {
        let adv = l.blending
        let seed = DocKernels.seed(for: l.id)
        guard !out.styles.isEmpty || out.knockoutShape != nil else {
            if blendsAsText(l) { return DocKernels.blendText(out.masked, onto: acc, opacity: l.fill * l.opacity, mask: bi, gamma: blending.textGamma, extent: canvas) }
            return DocKernels.blendLayer(out.masked, onto: acc, mode: l.blend, fill: l.fill, opacity: l.opacity, mask: bi, seed: seed, picked: picked(l, out.masked, acc, l.blend), lab: isLab, light: isLight, extent: canvas)
        }
        let merge = adv.blendInteriorAsGroup && !out.styles.interior.isEmpty
        // Photoshop fades a text layer's effects by its Opacity twice, and in the text's gamma
        let text = blendsAsText(l), k = text ? l.opacity : 1
        func faded(_ a: CIImage) -> CIImage {
            if l.opacity >= 1 { return a }
            if text { return DocKernels.mixText(acc, a, shape: DocKernels.constant(l.opacity, l.opacity, l.opacity, extent: canvas), gamma: blending.textGamma, extent: canvas) }
            return DocKernels.mix(acc, a, mask: nil, opacity: l.opacity, extent: canvas)
        }
        var a = applyStyles(out.styles.behind, onto: base, opacity: k, asText: text)
        if !merge, !out.styles.interior.isEmpty, l.blend != .dissolve {
            // content and interior effects at full strength, then the layer's shape fades them as one
            let full = FXKernels.apply("fxWithin", canvas, [out.masked, out.fxShape])
            var inner = DocKernels.blendLayer(full, onto: a, mode: l.blend, fill: l.fill, opacity: 1, mask: bi, seed: seed, picked: picked(l, full, a, l.blend), lab: isLab, light: isLight, extent: canvas)
            inner = applyStyles(out.styles.interior(within: out.fxShape), onto: inner, opacity: k)
            let shape = DocKernels.alphaToGrey(out.fxShape)
            a = text ? DocKernels.mixText(a, inner, shape: shape, gamma: blending.textGamma, extent: canvas) : DocKernels.mix(a, inner, mask: shape, opacity: 1, extent: canvas)
            return faded(applyStyles(out.styles.top, onto: a, opacity: k, asText: text))
        }
        let own = merge ? mergeInterior(out) : out.masked
        a = text ? DocKernels.blendText(own, onto: a, opacity: l.fill, mask: bi, gamma: blending.textGamma, extent: canvas)
            : DocKernels.blendLayer(own, onto: a, mode: l.blend, fill: l.fill, opacity: 1, mask: bi, seed: seed, picked: picked(l, own, a, l.blend), lab: isLab, light: isLight, extent: canvas)
        return faded(applyStyles(merge ? out.styles.top : out.styles.overContent, onto: a, opacity: k, asText: text))
    }

    /// Adjustment layers act on the composite below (inside their group or clipping set).
    func adjust(_ l: DocLayer, _ a: Adjustment, onto acc: CIImage) -> CIImage {
        let k = l.opacity * l.fill
        guard k > 0 else { return acc }
        let g = rgbGamma, m = masks(l, below: acc, content: nil), done = adjusted(a, l, acc)
        let out = DocKernels.adjustMix(g.map { DocKernels.toBlend(acc, $0) } ?? acc, g.map { DocKernels.toBlend(done, $0) } ?? done, mask: m, opacity: k, mode: l.blend,
                                       seed: DocKernels.seed(for: l.id), lab: isLab, light: isLight, extent: canvas)
        return g.map { DocKernels.fromBlend(out, $0) } ?? out
    }

    // MARK: Layer styles

    // Rendered in LayerStyleRender.swift (`styleStack`, `applyStyles`, `blendIfMask`).

    // MARK: Content

    struct Content {
        /// On the canvas (encoded premultiplied, canvas extent).
        var placed: CIImage
        /// nil: the content's own space is the canvas.
        var space: Space?
    }

    struct Space {
        /// The layer's content box (where linked masks live) in raster pixels (y up).
        var box: CGRect
        /// Raster pixels → canvas pixels at the render scale (both y up).
        var toCanvas: CGAffineTransform
        /// Content px → canvas px (both top-left origin), at 100%.
        var contentToCanvas: CGAffineTransform
        /// An image layer's own developed pixels (linear, raster space), for masks that read the image.
        var own: CIImage?
        /// Skew / Distort / Perspective: raster px → canvas px at scale (both y up), projective.
        /// `toCanvas` is then only its affine part.
        var projective: Matrix3?
        /// …and content px → canvas px (top-left origin), at 100%.
        var contentProjective: Matrix3?
        /// Warp: the content goes through a patch before the placement (`toCanvas` is then only
        /// the placement's affine part, `contentProjective` the placement).
        var warp: SpaceWarp?

        /// An image in raster space (a linked mask) placed on the canvas `extent`.
        func toCanvas(_ img: CIImage, extent: CGRect) -> CIImage {
            if let w = warp {
                return DocPatchWarp.apply(img, mesh: w.patch, uvToSource: w.uvToRaster, contentToOutput: w.P,
                                          domain: CGRect(x: 0, y: 0, width: 1, height: 1), extent: extent, sourceRect: box)
            }
            guard let P = projective else { return TurnedPicture.place(img, toCanvas, extent: extent) }
            return DocWarp.apply(img, P, extent: extent, sourceRect: box)
        }

        /// The canvas (`img`, at scale) seen in raster space, over `box`.
        func fromCanvas(_ img: CIImage) -> CIImage {
            if let w = warp {
                return DocPatchWarp.pull(img, mesh: w.patch, destToUV: w.uvToRaster.inverted(), contentToSource: w.P, extent: box)
            }
            // all of `box`, however little of it is on the canvas: a mask is fitted to this image's extent
            let whole = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0)).cropped(to: box)
            let seen = projective.map { DocWarp.apply(img, $0.inverse(), extent: box) } ?? TurnedPicture.place(img, toCanvas.inverted(), extent: box)
            return seen.composited(over: whole).cropped(to: box)
        }

        /// Covers only part of the canvas in a non-affine way (a mask there is black elsewhere).
        var isBent: Bool { projective != nil || warp != nil }
    }

    /// A warped layer's maps (see WarpRender.swift).
    struct SpaceWarp {
        /// The patch in content px.
        var patch: WarpMesh
        /// Warped content px → canvas CI px at scale.
        var P: Matrix3
        /// uv → raster px.
        var uvToRaster: CGAffineTransform
        /// The content box, px.
        var size: CGSize
    }

    struct Raster {
        /// Encoded premultiplied, origin (0,0).
        var image: CIImage
        /// The content px this raster covers (may extend past the content box, e.g. a stroke).
        var rect: CGRect
        /// The content box size.
        var size: CGSize
        var transform: LayerTransform
        var own: CIImage?
    }

    func content(_ l: DocLayer) -> Content? {
        switch l.content {
        case .adjustment:
            return nil
        case .fill(let f):
            return Content(placed: fillImage(f.kind, box: canvas, k: s), space: nil)
        case .group:
            // an isolated group: its layers' Shallow knockout stops at its bottom
            knockoutScopes.append(clear)
            defer { knockoutScopes.removeLast() }
            return Content(placed: composite(l.children, onto: clear), space: nil)
        case .image, .paint, .text, .shape:
            // type or a shape from a PSD, still as it came: Photoshop's own pixels, in the content's own
            // space (where its masks are), PSDType.swift and PSDShape.swift
            if let t = l.content.placement, let p = l.content.psdPixels,
               let id = p.bitmapAssetID, FileManager.default.fileExists(atPath: r.package.assetURL(id).path) {
                var x = l
                x.content = .paint(p)
                guard var out = self.content(x) else { return nil }
                let size = DocumentRenderer.contentSize(of: l, in: doc), k = max(s, 1.0 / 64)
                let blank = CIImage(color: .clear).cropped(to: CGRect(x: 0, y: 0, width: max(1, (size.width * k).rounded(.up)), height: max(1, (size.height * k).rounded(.up))))
                out.space = placed(Raster(image: blank, rect: CGRect(origin: .zero, size: size), size: size, transform: t, own: nil)).space
                return out
            }
            guard let t = l.content.placement,
                  var ras = raster(l, need: s * Self.placementScale(t, content: DocumentRenderer.contentSize(of: l, in: doc))) else { return nil }
            ras.transform = t   // with Warp Text
            return filled(l, placed(ras))
        }
    }

    /// Places a raster on the canvas with its layer transform.
    func placed(_ ras: Raster) -> Content {
        let R = ras.rect
        let w = ras.image.extent.width, h = ras.image.extent.height
        let rx = w / max(R.width, 1e-6), ry = h / max(R.height, 1e-6)
        // raster (y up) → content px (top-left) → canvas px (top-left) → canvas at scale (y up)
        let toContent = CGAffineTransform(a: 1 / rx, b: 0, c: 0, d: -1 / ry, tx: R.minX, ty: R.maxY)
        let A = ras.transform.affine(content: ras.size)
        let toCI = CGAffineTransform(a: s, b: 0, c: 0, d: -s, tx: 0, ty: s * CGFloat(doc.canvas.height))
        let M = toContent.concatenating(A).concatenating(toCI)
        let box = CGRect(x: -R.minX * rx, y: (R.maxY - ras.size.height) * ry, width: ras.size.width * rx, height: ras.size.height * ry)
        if let W = ras.transform.warpMesh(content: ras.size), ras.size.width > 0, ras.size.height > 0 {
            // Warp: the content through its patch, then the placement (projective when distorted)
            let Hc = ras.transform.homography(content: ras.size)
            let P = Matrix3(toCI) * Hc
            let Wpx = W.scaled(to: ras.size)
            let uvToRaster = CGAffineTransform(scaleX: ras.size.width, y: ras.size.height).concatenating(toContent.inverted())
            let dom = CGRect(x: R.minX / ras.size.width, y: R.minY / ras.size.height,
                             width: R.width / ras.size.width, height: R.height / ras.size.height).insetBy(dx: -0.002, dy: -0.002)
            let img = DocPatchWarp.apply(ras.image, mesh: Wpx, uvToSource: uvToRaster, contentToOutput: P, domain: dom, extent: canvas)
            return Content(placed: img, space: Space(box: box, toCanvas: M, contentToCanvas: A, own: ras.own, contentProjective: Hc,
                                                      warp: SpaceWarp(patch: Wpx, P: P, uvToRaster: uvToRaster, size: ras.size)))
        }
        if ras.transform.isDistorted {
            // Skew / Distort / Perspective: the content's rectangle onto its quad, projectively
            let Hc = ras.transform.homography(content: ras.size)
            let P = Matrix3(toCI) * Hc * Matrix3(toContent)
            let img = DocWarp.apply(ras.image, P, extent: canvas)
            return Content(placed: img, space: Space(box: box, toCanvas: M, contentToCanvas: A, own: ras.own,
                                                      projective: P, contentProjective: Hc))
        }
        let img = TurnedPicture.place(ras.image, M, extent: canvas)
        return Content(placed: img, space: Space(box: box, toCanvas: M, contentToCanvas: A, own: ras.own))
    }

    /// Canvas px per content px the placement needs at most (perspective magnifies one side).
    static func placementScale(_ t: LayerTransform, content: CGSize) -> CGFloat {
        if let W = t.warpMesh(content: content) {
            // a warp stretches some of the content (the outer edge of an arc…)
            let st = W.maxStretch()
            var u = t; u.warp = nil
            return placementScale(u, content: content) * CGFloat(min(max(st.u, st.v, 1), 8))
        }
        let base = CGFloat(max(abs(t.scaleX), abs(t.scaleY)))
        guard t.isDistorted, content.width > 0, content.height > 0 else { return base }
        let q = t.corners(content: content)
        func len(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x - b.x, a.y - b.y) }
        return max(len(q[0], q[1]) / content.width, len(q[3], q[2]) / content.width,
                   len(q[0], q[3]) / content.height, len(q[1], q[2]) / content.height, base)
    }

    /// A transformable layer's content at about `need` raster px per content px (bucketed).
    func raster(_ l: DocLayer, need: CGFloat) -> Raster? {
        let rb = DocumentRenderer.bucket(need)
        switch l.content {
        case .image(let i):
            guard let developed = r.developed(l.id, i, bucket: rb, in: doc.canvas.colorSpace) else { return nil }
            let dev = ColorReinterpretation.apply(developed, i.reinterpret)     // Assign Profile
            var enc = encode(dev)
            // a smart object made of layers in this document's own inks keeps them
            if let plane, i.reinterpret == nil, let own = developed.carriedInk, own.profile.id == inks.id { enc = plane == .k ? own.k : own.cmy }
            if !i.erase.isEmpty {
                enc = DocKernels.erase(enc, MaskRenderer.vector(i.erase.map { MaskItem(.add, .stroke($0)) }, extent: dev.extent))
            }
            for a in i.eraseAreas ?? [] {                                       // Background and Magic Eraser
                let m = MaskRenderer.render(a.area, base: CIImage(color: .black).cropped(to: dev.extent), subject: nil, rasters: r.maskLoader)
                enc = DocKernels.erase(enc, a.opacity.map { DocKernels.scale(m, by: nil, $0) } ?? m)
            }
            let size = i.contentSize
            return Raster(image: enc, rect: CGRect(origin: .zero, size: size), size: size, transform: i.transform, own: dev)

        case .paint(let p):
            let size = CGSize(width: max(p.width, 1), height: max(p.height, 1))
            let w = max(1, Int((size.width * rb).rounded(.up))), h = max(1, Int((size.height * rb).rounded(.up)))
            let wide = plane != nil ? doc.canvas.bitDepth >= 16 : doc.canvas.pixelFormat.wide
            let cost = w * h * (wide ? 8 : 4)
            if plane != nil {
                // drawn in the plane's numbers from the start
                let own = planeFormat
                return Raster(image: r.paintImage(numbers(p), w: w, h: h, format: own, tile: { [unowned self] in planeTile($0) }) ?? CIImage.empty(),
                              rect: CGRect(origin: .zero, size: size), size: size, transform: p.transform, own: nil)
            }
            func drawnPaint() -> CIImage { r.paintImage(p, w: w, h: h, format: doc.canvas.pixelFormat) ?? CIImage.empty() }
            // in the document's numbers for good: left as a recipe, Core Image may enlarge first and
            // convert after, which is off along soft edges
            let img = !hasOwnNumbers ? drawnPaint() : drawn(DocumentRenderer.paintKey("paint-own", p, p.items[...], w, h, doc.canvas.pixelFormat), cost: cost) {
                DocumentRenderCache.materialize(fromDrawn(drawnPaint()), context: DocumentRenderer.context).0
            }
            return Raster(image: img, rect: CGRect(origin: .zero, size: size), size: size, transform: p.transform, own: nil)

        case .text(let content):
            let t = numbers(content)
            // vector type: drawn at the scale it is shown at (above 100% too), never resampled up
            let lay = TypeLayout.cached(t, ppi: doc.canvas.ppi)
            let size = lay.size
            var rect = lay.rasterRect
            var key = t
            key.transform = LayerTransform(x: 0, y: 0)
            key.warp = nil   // the warp bends the drawn text afterwards
            var hh = Hasher()
            let wide = doc.canvas.pixelFormat.wide
            if let on = onPixels(t, size: size, rect: rect, need: need) {
                let A = t.transform.affine(content: size), line = lay.lineSnap(A) == nil ? nil : TypeLayout.down(A)
                hh.combine("text on pixels"); hh.combine(key); hh.combine(doc.canvas.ppi); hh.combine(wide)
                hh.combine(on.w); hh.combine(on.h)
                for v in [on.to.a, on.to.d, on.to.tx, on.to.ty] + (line.map { [$0.scale, $0.offset - $0.offset.rounded(.down)] } ?? []) { hh.combine((v * 4096).rounded()) }
                let img = drawn(hh.finalize(), cost: on.w * on.h * (wide ? 8 : 4)) {
                    LayerRaster.text(t, ppi: doc.canvas.ppi, w: on.w, h: on.h, to: on.to, placed: A, wide: wide)
                }
                return Raster(image: img, rect: on.rect, size: size, transform: t.transform, own: nil)
            }
            let rt = DocumentRenderer.textBucket(need, area: rect.width * rect.height)
            // whole pixels of the picture: its edge falls between two otherwise, and the letters are stretched to it
            rect.size = CGSize(width: (rect.width * rt).rounded(.up) / rt, height: (rect.height * rt).rounded(.up) / rt)
            hh.combine("text"); hh.combine(key); hh.combine(doc.canvas.ppi); hh.combine(rt); hh.combine(wide)
            let img = drawn(hh.finalize(), cost: Int(rect.width * rect.height * rt * rt * (wide ? 8 : 4))) {
                LayerRaster.text(t, ppi: doc.canvas.ppi, rect: rect, r: rt, wide: wide)
            }
            return Raster(image: img, rect: rect, size: size, transform: t.transform, own: nil)

        case .shape(let sh):
            let size = DocumentRenderer.shapeContentSize(sh)
            let b = sh.path.bounds
            var norm = sh
            if hasOwnNumbers, let st = sh.stroke { norm.stroke?.color = numbers(st.color) }
            norm.path = sh.path.applying(CGAffineTransform(translationX: -b.minX, y: -b.minY))   // content box at (0,0)
            let pad = LayerRaster.shapePad(sh)
            let rect = CGRect(x: -pad, y: -pad, width: size.width + 2 * pad, height: size.height + 2 * pad)
            // vectors: sharp when the placement scales them up (shapes agent)
            let rb = DocumentRenderer.vectorBucket(need, area: rect.width * rect.height)
            var hh = Hasher()
            let wide = doc.canvas.pixelFormat.wide
            hh.combine("shape"); hh.combine(norm.path); hh.combine(sh.fill); hh.combine(norm.stroke); hh.combine(rb); hh.combine(doc.canvas.pixelFormat)
            let img = drawn(hh.finalize(), cost: Int(rect.width * rect.height * rb * rb * 8)) {
                let out = LayerRaster.shape(norm, rect: rect, r: rb, wide: wide)
                let ext = CGRect(x: 0, y: 0, width: out.w, height: out.h)
                let clear = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0)).cropped(to: ext)
                var fill = clear
                if let fm = out.fill, let f = sh.fill {
                    let box = CGRect(x: pad * rb, y: pad * rb, width: size.width * rb, height: size.height * rb)
                    // over clear: the raster must cover all of `ext`, or `placed` would stretch it
                    fill = DocKernels.scale(fillImage(f.kind, box: box, k: rb).cropped(to: ext), by: LayerRaster.encoded(fm)).composited(over: clear)
                }
                let all = out.stroke.map { $0.composited(over: fill) } ?? fill
                return DocumentRenderCache.materialize(all, context: DocumentRenderer.context).0
            }
            return Raster(image: img, rect: rect, size: size, transform: sh.transform, own: nil)

        default:
            return nil
        }
    }

    /// Type that stands upright, or is flipped or turned by quarters, is drawn on the very pixels it's
    /// shown on, not on its own and then moved between them, which softens it: the picture's size, what
    /// takes content px to it (y up) and the content px it covers. nil: turned otherwise, bent or too big.
    private func onPixels(_ t: TextContent, size: CGSize, rect: CGRect, need: CGFloat) -> (w: Int, h: Int, to: CGAffineTransform, rect: CGRect)? {
        let tr = t.transform
        guard t.warp == nil, !tr.isWarped, !tr.isDistorted, abs(need - s * Self.placementScale(tr, content: size)) < 1e-9 * max(need, 1) else { return nil }
        let A = tr.affine(content: size)
        guard TypeLayout.down(A) != nil else { return nil }
        var m = A.concatenating(CGAffineTransform(a: s, b: 0, c: 0, d: -s, tx: 0, ty: s * CGFloat(doc.canvas.height)))
        // drawn upright: a flip or quarter turn afterwards takes whole pixels to whole pixels
        func sign(_ v: CGFloat) -> CGFloat { v < 0 ? -1 : 1 }
        let turn = abs(m.a) > abs(m.b) ? CGAffineTransform(a: sign(m.a), b: 0, c: 0, d: -sign(m.d), tx: 0, ty: 0)
                                       : CGAffineTransform(a: 0, b: sign(m.b), c: -sign(m.c), d: 0, tx: 0, ty: 0)
        m = m.concatenating(turn.inverted())
        let on = rect.applying(m)
        guard on.width * on.height <= 24_000_000, abs(on.midX) < 1e7, abs(on.midY) < 1e7 else { return nil }
        let px = on.integral
        guard px.width >= 1, px.height >= 1 else { return nil }
        return (Int(px.width), Int(px.height), m.concatenating(CGAffineTransform(translationX: -px.minX, y: -px.minY)), px.applying(m.inverted()))
    }

    private func drawn(_ key: Int, cost: Int, _ make: () -> CIImage) -> CIImage {
        let k = "\(key)" as NSString
        if let hit = cache.drawn.object(forKey: k) { return hit.image }
        let img = make()
        cache.countDraw()
        cache.drawn.setObject(.init(img), forKey: k, cost: max(cost, 1))
        return img
    }

    /// A fill layer's colour, gradient or pattern (gradients span `box`; patterns tile from its
    /// top-left at `k` image px per canvas/content px), encoded, over `box`.
    func fillImage(_ kind: FillContent.Kind, box: CGRect, k: CGFloat = 1) -> CIImage {
        switch kind {
        case .solid(let own):
            { c in DocKernels.constant(c.r, c.g, c.b, extent: box) }(numbers(own))
        case .gradient(let g): LayerRaster.gradient(numbers(g), box: box, extent: box)
        case .pattern(let p):
            if let own = ownTile(p) {
                PatternTiles.image(p, tile: own, box: box, k: k)
            } else if let tile = PatternTiles.tile(p, assets: r.package.assetsDirectory) {
                fromDrawn(PatternTiles.image(p, tile: tile, box: box, k: k))
            } else {
                DocKernels.constant(0, 0, 0, 0, extent: box)
            }
        }
    }

    // MARK: Masks

    /// Layer mask × vector mask on the canvas, honouring `enabled`; nil = reveal all.
    func masks(_ l: DocLayer, below acc: CIImage, content c: Content?) -> CIImage? {
        let a = layerMask(l, below: acc, content: c, force: false)
        let v = vectorMask(l, content: c, force: false)
        switch (a, v) {
        case (let a?, let v?): return DocKernels.maskMul(a, v)
        case (let a?, nil): return a
        case (nil, let v?): return v
        default: return nil
        }
    }

    /// The layer mask on the canvas. Linked masks live in the content box and follow the layer's
    /// transform; unlinked ones live on the canvas. Masks that read the image read the layer's own
    /// pixels on image layers and the composite below on every other kind.
    func layerMask(_ l: DocLayer, below acc: CIImage, content c: Content?, force: Bool) -> CIImage? {
        guard let lm = l.mask, lm.enabled || force else { return nil }
        if lm.mask.isTrivial && lm.feather <= 0 { return force ? DocKernels.white(canvas) : nil }
        let readsAI = lm.mask.items.contains {
            switch $0.shape { case .subject, .sky, .background, .people, .object: true; default: false }
        }
        var key = ""
        if readsAI { var h = Hasher(); h.combine(l.id); cache.hashContent(l, into: &h); key = "doc-\(h.finalize())" }
        var m: CIImage
        if lm.linked, let sp = c?.space {
            let base = (sp.own ?? sp.fromCanvas(readsPicture(lm.mask) ? seen(acc, l) : decode(acc))).cropped(to: sp.box)
            m = sp.toCanvas(MaskRenderer.render(lm.mask, base: base, subject: { SubjectMasker.mask(for: base, key: key) }, key: key, rasters: r.maskLoader)
                .clampedToExtent(), extent: canvas)
            // a distorted or warped layer's mask covers only its quad (the layer has no pixels elsewhere)
            if sp.isBent { m = m.composited(over: CIImage(color: .black)).cropped(to: canvas) }
        } else {
            // the whole canvas (a placed layer's own extent is only its footprint): the mask's space
            let base = (c?.space?.own != nil ? readsPicture(lm.mask) ? seen(c!.placed, l, "placed") : decode(c!.placed) : readsPicture(lm.mask) ? seen(acc, l) : decode(acc)).composited(over: clear).cropped(to: canvas)
            m = MaskRenderer.render(lm.mask, base: base, subject: { SubjectMasker.mask(for: base, key: key) }, key: key, rasters: r.maskLoader)
        }
        if lm.feather > 0 {
            m = m.clampedToExtent().applyingGaussianBlur(sigma: lm.feather * Double(s)).cropped(to: canvas)
        }
        return m
    }

    /// The vector mask on the canvas: path in content px (linked) or canvas px (unlinked).
    /// Drawn only over the path's bounds (black elsewhere) and cached by path, placement and
    /// size, so documents with many vector masks neither redraw them nor hold canvas-sized
    /// bitmaps for small shapes.
    func vectorMask(_ l: DocLayer, content c: Content?, force: Bool) -> CIImage? {
        guard let vm = l.vectorMask, vm.enabled || force else { return nil }
        let t = vm.linked ? (c?.space?.contentToCanvas ?? .identity) : .identity
        // path → canvas px at scale (top-left); a distorted layer's linked path goes through its homography
        let path: VectorPath
        if vm.linked, let w = c?.space?.warp, let Hc = c?.space?.contentProjective {
            // warped: through the patch (content px → warped content px), then the placement
            let W = w.patch, size = w.size
            let bent = vm.path.mapped { p in W.point(Double(p.x / max(size.width, 1e-9)), Double(p.y / max(size.height, 1e-9))) }
            path = bent.applying(Matrix3(CGAffineTransform(scaleX: s, y: s)) * Hc)
        } else if vm.linked, let Hc = c?.space?.contentProjective {
            path = vm.path.applying(Matrix3(CGAffineTransform(scaleX: s, y: s)) * Hc)
        } else {
            path = vm.path.applying(t.concatenating(CGAffineTransform(scaleX: s, y: s)))
        }
        let H = canvas.height
        let box = path.isEmpty ? .null
            : path.bounds.insetBy(dx: -1, dy: -1).intersection(CGRect(origin: .zero, size: canvas.size)).integral
        var m: CIImage
        if box.isNull || box.isEmpty {
            m = CIImage(color: CIColor(red: 0, green: 0, blue: 0)).cropped(to: canvas)
        } else {
            let w = Int(box.width), h = Int(box.height)
            var hh = Hasher()
            hh.combine("vmask"); hh.combine(path); hh.combine(box.minX); hh.combine(box.minY); hh.combine(w); hh.combine(h)
            let tile = drawn(hh.finalize(), cost: w * h) {
                let local = CGAffineTransform(translationX: -box.minX, y: -box.minY)
                guard let cg = LayerRaster.pathMask(path, w: w, h: h, transform: local) else {
                    return CIImage(color: CIColor(red: 0, green: 0, blue: 0)).cropped(to: CGRect(x: 0, y: 0, width: w, height: h))
                }
                return LayerRaster.encoded(cg)
            }
            // tile (y up, origin 0,0) → its place on the canvas (CI y up)
            m = tile.transformed(by: CGAffineTransform(translationX: box.minX, y: H - box.maxY))
                .composited(over: CIImage(color: CIColor(red: 0, green: 0, blue: 0)))
                .cropped(to: canvas)
        }
        if vm.feather > 0 {
            m = m.clampedToExtent().applyingGaussianBlur(sigma: vm.feather * Double(s)).cropped(to: canvas)
        }
        return DocKernels.maskFinish(m, invert: vm.invert, density: vm.density)
    }

    /// `maskImage` / `vectorMaskImage`: records the probed layer's masks as it is reached.
    func record(_ l: DocLayer, below acc: CIImage) {
        guard let probe, l.id == probe else { return }
        let c = content(l)
        probedMask = l.mask == nil ? nil : layerMask(l, below: acc, content: c, force: true)
        probedVector = l.vectorMask == nil ? nil : vectorMask(l, content: c, force: true)
    }
}
