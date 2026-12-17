import CoreGraphics
import CoreImage
import Foundation

/// File ▸ Save a Copy as PSD: a Photon document as a layered Photoshop file (Adobe's PSD format,
/// 8-bit RGB, up to 30,000 px a side).
///
/// One layer record per Photon layer, bottom to top, with its name (Pascal and 'luni'), visibility,
/// Opacity, Fill ('iOpa'), blend mode, clipping, layer mask (the rendered mask as channel -2, with
/// its default colour and disabled flag), vector mask ('vmsk') and groups as 'lsct' sections.
/// Pixel kinds (image, paint, text, shape, gradient fills and the Background) are their own content
/// rendered on transparency, cropped to their bounds. Adjustments Photoshop has become real
/// adjustment layers (PSDAdjustments); Light & Color and Retouch are baked into a pixel layer named
/// "… (rasterized)". Layer styles are baked into their layer's pixels (with its masks). The merged
/// image at the end is `DocumentRenderer.render(doc, scale: 1)`.
public enum PSDExport {
    public struct Report: Equatable, Sendable {
        public var width = 0, height = 0
        /// Layer records written (groups count once; their end markers don't).
        public var layers = 0
        /// Adjustment layers baked into pixels (no Photoshop counterpart).
        public var rasterized: [String] = []
        /// Layers whose styles were baked into their pixels (with their masks).
        public var bakedStyles: [String] = []
        /// Other things Photoshop won't get (Blend If, group styles…).
        public var notes: [String] = []
        public var bytes = 0
    }

    /// The document as PSD bytes.
    public static func data(_ doc: PhotonDocument, renderer: DocumentRenderer) throws -> (Data, Report) {
        let c = doc.canvas
        guard c.width <= PSDFile.maxSide, c.height <= PSDFile.maxSide else { throw PSDError.tooLarge(c.width, c.height) }
        let b = Builder(doc, renderer)
        b.emit(doc.layers, topLevel: true)
        var f = PSDFile(width: c.width, height: c.height)
        f.layers = b.records
        f.resources = resources(doc)
        let comp = b.composite()
        f.composite = comp.data
        f.channels = comp.channels
        f.mergedTransparency = comp.channels == 4
        let data = f.write()
        var r = b.report
        r.width = c.width; r.height = c.height; r.bytes = data.count
        return (data, r)
    }

    @discardableResult
    public static func write(_ doc: PhotonDocument, renderer: DocumentRenderer, to url: URL) throws -> Report {
        let (d, r) = try data(doc, renderer: renderer)
        try d.write(to: url, options: .atomic)
        return r
    }

    static func resources(_ doc: PhotonDocument) -> [(id: Int, data: Data)] {
        var res = PSDBytes()
        let fixed = UInt32(min(max(doc.canvas.ppi, 1), 30_000) * 65536)
        res.u32(fixed); res.u16(1); res.u16(1); res.u32(fixed); res.u16(1); res.u16(1)
        var version = PSDBytes()
        version.u32(1); version.u8(1); version.unicode("Photon"); version.unicode("Photon"); version.u32(1)
        var out: [(Int, Data)] = [(0x03ED, res.data), (0x0421, version.data)]
        if let icc = doc.canvas.colorSpace.cgSpace.copyICCData() as Data? { out.append((0x040F, icc)) }
        out.append((0x0422, exifResolution(doc.canvas.ppi)))
        return out
    }

    /// EXIF data 1 (a TIFF header and one IFD): X/Y resolution in inches. ImageIO (Preview, Quick
    /// Look) takes a PSD's resolution from here rather than from 0x03ED.
    static func exifResolution(_ ppi: Double) -> Data {
        var b = PSDBytes()
        b.bytes(Array("MM".utf8)); b.u16(42); b.u32(8)
        b.u16(3)
        let data = UInt32(8 + 2 + 3 * 12 + 4)
        b.u16(0x011A); b.u16(5); b.u32(1); b.u32(data)
        b.u16(0x011B); b.u16(5); b.u32(1); b.u32(data + 8)
        b.u16(0x0128); b.u16(3); b.u32(1); b.u16(2); b.u16(0)
        b.u32(0)
        let num = UInt32(min(max(ppi, 1), 30_000) * 10_000)
        for _ in 0..<2 { b.u32(num); b.u32(10_000) }
        return b.data
    }

    // MARK: -

    final class Builder {
        let doc: PhotonDocument
        let renderer: DocumentRenderer
        let space: CGColorSpace
        let W: Int, H: Int
        var records: [PSDLayerRecord] = []
        var report = Report()
        private var nextID = 2

        /// Rows rendered at once when a layer or the composite is encoded in bands.
        static let bandRows = 512
        /// Regions up to this many pixels render in one go and are trimmed to their pixels.
        static let trimLimit = 48_000_000

        init(_ doc: PhotonDocument, _ renderer: DocumentRenderer) {
            self.doc = doc; self.renderer = renderer
            space = doc.canvas.colorSpace.cgSpace
            W = doc.canvas.width; H = doc.canvas.height
        }

        var canvasRect: PSDFile.Rect { PSDFile.Rect(top: 0, left: 0, bottom: H, right: W) }

        func emit(_ layers: [DocLayer], topLevel: Bool) {
            for (i, l) in layers.enumerated() {
                emitLayer(l, background: topLevel && i == 0 && l.isBackground)
            }
        }

        // MARK: Records

        func base(_ l: DocLayer, name: String? = nil) -> PSDLayerRecord {
            var r = PSDLayerRecord()
            r.name = name ?? l.name
            r.opacity = Self.byte(l.opacity)
            r.clipping = l.clipped ? 1 : 0
            r.blendKey = PSDBlend.key(l.blend)
            r.flags = 0x08 | (l.visible ? 0 : 0x02)
            var luni = PSDBytes(); luni.unicode(r.name)
            r.blocks.append(PSDFile.Block(key: "luni", data: luni.data))
            var id = PSDBytes(); id.u32(UInt32(nextID)); nextID += 1
            r.blocks.append(PSDFile.Block(key: "lyid", data: id.data))
            return r
        }

        static func byte(_ v: Double) -> UInt8 { UInt8((min(max(v, 0), 1) * 255).rounded()) }

        func fillBlock(_ v: Double) -> PSDFile.Block {
            var b = PSDBytes(); b.u8(Self.byte(v)); b.zeros(3)
            return PSDFile.Block(key: "iOpa", data: b.data)
        }

        func emptyChannels(alpha: Bool = true) -> [PSDFile.Channel] {
            (alpha ? [-1, 0, 1, 2] : [0, 1, 2]).map { PSDFile.Channel(id: $0, data: Data([0, 0])) }
        }

        /// Adds the layer's mask (channel -2) and vector mask to a record.
        func addMasks(_ l: DocLayer, to r: inout PSDLayerRecord) {
            if l.mask != nil, let (md, ch) = maskChannel(l) {
                r.mask = md
                r.channels.append(ch)
            }
            if let vm = l.vectorMask, let blk = vectorMaskBlock(vm, l) { r.blocks.append(blk) }
        }

        func emitLayer(_ l: DocLayer, background: Bool) {
            if l.blendIf != nil { report.notes.append("“\(l.name)”: Blend If isn't saved in the PSD.") }
            switch l.content {
            case .group(let g):
                var div = PSDLayerRecord()
                div.name = "</Layer group>"
                div.flags = 0x18
                div.channels = emptyChannels()
                var luni = PSDBytes(); luni.unicode(div.name)
                var sect = PSDBytes(); sect.u32(3)
                div.blocks = [PSDFile.Block(key: "luni", data: luni.data), PSDFile.Block(key: "lsct", data: sect.data)]
                records.append(div)
                emit(g.children, topLevel: false)
                var r = base(l)
                r.flags = 0x18 | (l.visible ? 0 : 0x02)
                if g.passThrough { r.blendKey = "pass" }
                r.channels = emptyChannels()
                var s = PSDBytes(); s.u32(g.collapsed ? 2 : 1); s.key("8BIM"); s.key(r.blendKey); s.u32(0)
                r.blocks.append(PSDFile.Block(key: "lsct", data: s.data))
                r.blocks.append(fillBlock(l.fill))
                addMasks(l, to: &r)
                if l.hasActiveStyles { report.notes.append("“\(l.name)”: a group's layer styles aren't saved in the PSD.") }
                records.append(r)
                report.layers += 1

            case .adjustment(let a):
                if case .solidColor(let c) = a {
                    solidFill(l, c)
                } else if let blocks = PSDAdjustments.blocks(a) {
                    var r = base(l)
                    r.flags = 0x18 | (l.visible ? 0 : 0x02)
                    r.channels = emptyChannels()
                    r.blocks.insert(contentsOf: blocks, at: 0)
                    r.blocks.append(fillBlock(l.fill))
                    addMasks(l, to: &r)
                    records.append(r)
                    report.layers += 1
                } else {
                    bakeAdjustment(l)
                }

            case .fill(let f):
                if !background, !l.hasActiveStyles, case .solid(let c) = f.kind {
                    solidFill(l, c)
                } else {
                    pixelLayer(l, background: background)
                }

            default:
                pixelLayer(l, background: background)
            }
        }

        /// A Solid Color fill layer ('SoCo') with its colour as full-canvas pixels.
        func solidFill(_ l: DocLayer, _ c: RGB) {
            var r = base(l)
            r.rect = canvasRect
            let v = Self.encode(c, space: space)
            r.channels = [(-1, 255), (0, v.0), (1, v.1), (2, v.2)].map { PSDFile.Channel(id: $0.0, data: Self.constantPlane($0.1, w: W, h: H)) }
            r.blocks.insert(PSDAdjustments.soco(c), at: 0)
            r.blocks.append(fillBlock(l.fill))
            addMasks(l, to: &r)
            records.append(r)
            report.layers += 1
        }

        /// The colour's 8-bit numbers in the document's space (Photon's RGB is the document's own numbers).
        static func encode(_ c: RGB, space: CGColorSpace) -> (UInt8, UInt8, UInt8) {
            (byte(c.r), byte(c.g), byte(c.b))
        }

        static func constantPlane(_ v: UInt8, w: Int, h: Int) -> Data {
            let row = PackBits.encode([UInt8](repeating: v, count: w))
            var b = PSDBytes()
            b.u16(1)
            for _ in 0..<h { b.u16(UInt16(row.count)) }
            for _ in 0..<h { b.bytes(row) }
            return b.data
        }

        // MARK: Pixel layers

        /// A pixel layer of the layer's own content. With layer styles, the styles and masks are
        /// baked in (Fill too); otherwise the masks are written as masks and Fill as 'iOpa'.
        func pixelLayer(_ l: DocLayer, background: Bool) {
            let bake = l.hasActiveStyles
            var m = l
            m.visible = true; m.opacity = 1; m.blend = .normal; m.clipped = false; m.blendIf = nil
            if !bake { m.mask = nil; m.vectorMask = nil; m.fill = 1; m.styles = [] }
            var d = doc
            d.update(l.id) { $0 = m }
            let img = renderer.render(d, layers: [l.id], scale: 1)
            let region = bake || background ? canvasRect : self.region(of: l)
            var r = base(l)
            let px = encodePixels(img, region: region, trim: !background, alpha: !background)
            r.rect = px.rect
            r.channels = px.channels
            if background {
                r.flags |= 0x01
            } else {
                r.blocks.append(fillBlock(bake ? 1 : l.fill))
                if bake {
                    report.bakedStyles.append(l.name)
                } else {
                    addMasks(l, to: &r)
                }
            }
            records.append(r)
            report.layers += 1
        }

        /// Light & Color and Retouch: the composite below them in their group (or clipping set),
        /// adjusted, as a pixel layer that covers what it changes.
        func bakeAdjustment(_ l: DocLayer) {
            guard let loc = doc.location(of: l.id) else { return }
            let sibs = doc.children(of: loc.parent)
            var ids = Set(sibs[0...loc.index].map(\.id))
            ids.insert(l.id)
            var d = doc
            d.update(l.id) { $0.visible = true }
            let img = renderer.render(d, layers: ids, scale: 1)
            var r = base(l, name: l.name + " (rasterized)")
            r.opacity = 255; r.blendKey = "norm"; r.clipping = 0
            let px = encodePixels(img, region: canvasRect, trim: true, alpha: true)
            r.rect = px.rect
            r.channels = px.channels
            records.append(r)
            report.layers += 1
            report.rasterized.append(l.name)
        }

        /// Where a layer's pixels can be: its content's bounds (with room for strokes, glyph
        /// overhangs and antialiasing) on the canvas.
        func region(of l: DocLayer) -> PSDFile.Rect {
            guard let b = DocumentRenderer.bounds(of: l, in: doc) else { return canvasRect }
            var pad: CGFloat = 2
            let t = l.content.transform
            let k = CGFloat(max(abs(t?.scaleX ?? 1), abs(t?.scaleY ?? 1)))
            switch l.content {
            case .shape(let s): pad += LayerRaster.shapePad(s) * k
            case .text: pad += max(b.width, b.height) * 0.15 + 8
            default: break
            }
            let r = b.insetBy(dx: -pad, dy: -pad).intersection(CGRect(x: 0, y: 0, width: W, height: H))
            guard !r.isNull, !r.isEmpty else { return PSDFile.Rect() }
            let i = r.integral
            return PSDFile.Rect(top: Int(i.minY), left: Int(i.minX), bottom: Int(i.maxY), right: Int(i.maxX))
        }

        /// Renders `region` (canvas px, top-left) of `img` as 8-bit RGBA, premultiplied, rows top first.
        func renderRows(_ img: CIImage, _ rect: PSDFile.Rect) -> [UInt8] {
            let w = rect.width, h = rect.height
            var buf = [UInt8](repeating: 0, count: w * h * 4)
            let ci = CGRect(x: rect.left, y: H - rect.bottom, width: w, height: h)
            DocumentRenderer.context.render(img, toBitmap: &buf, rowBytes: w * 4, bounds: ci, format: .RGBA8, colorSpace: space)
            return buf
        }

        /// The layer's channels (-1, 0, 1, 2, or 0, 1, 2 without alpha) over `region`, trimmed to
        /// its painted pixels when it is small enough to render at once.
        func encodePixels(_ img: CIImage, region: PSDFile.Rect, trim: Bool, alpha: Bool) -> (rect: PSDFile.Rect, channels: [PSDFile.Channel]) {
            guard !region.isEmpty else { return (PSDFile.Rect(), emptyChannels(alpha: alpha)) }
            var rect = region
            var whole: [UInt8]?
            if trim, region.width * region.height <= Self.trimLimit {
                let buf = renderRows(img, region)
                let w = region.width
                var minX = w, maxX = -1, minY = region.height, maxY = -1
                for y in 0..<region.height {
                    let o = y * w * 4
                    for x in 0..<w where buf[o + x * 4 + 3] != 0 {
                        if x < minX { minX = x }; if x > maxX { maxX = x }
                        if y < minY { minY = y }; if y > maxY { maxY = y }
                    }
                }
                guard maxX >= 0 else { return (PSDFile.Rect(), emptyChannels(alpha: alpha)) }
                rect = PSDFile.Rect(top: region.top + minY, left: region.left + minX, bottom: region.top + maxY + 1, right: region.left + maxX + 1)
                if rect == region {
                    whole = buf
                } else {
                    // copy out the trimmed rows
                    let tw = rect.width
                    var t = [UInt8](repeating: 0, count: tw * rect.height * 4)
                    for y in 0..<rect.height {
                        let src = ((minY + y) * w + minX) * 4
                        t.replaceSubrange((y * tw * 4)..<((y + 1) * tw * 4), with: buf[src..<(src + tw * 4)])
                    }
                    whole = t
                }
            }
            let w = rect.width
            var builders = (0..<4).map { _ in PSDChannelBuilder(rows: rect.height) }
            var rows = [[UInt8]](repeating: [UInt8](repeating: 0, count: w), count: 4)
            func take(_ buf: [UInt8], rowsIn n: Int) {
                for y in 0..<n {
                    let o = y * w * 4
                    for x in 0..<w {
                        let a = buf[o + x * 4 + 3]
                        rows[0][x] = a
                        for c in 0..<3 {
                            let v = buf[o + x * 4 + c]
                            rows[c + 1][x] = a == 0 ? 0 : a == 255 ? v : UInt8(min(255, (Int(v) * 255 + Int(a) / 2) / Int(a)))
                        }
                    }
                    for c in 0..<4 { builders[c].append(rows[c]) }
                }
            }
            if let whole {
                take(whole, rowsIn: rect.height)
            } else {
                var y = rect.top
                while y < rect.bottom {
                    let n = min(Self.bandRows, rect.bottom - y)
                    take(renderRows(img, PSDFile.Rect(top: y, left: rect.left, bottom: y + n, right: rect.right)), rowsIn: n)
                    y += n
                }
            }
            let ids = alpha ? [-1, 0, 1, 2] : [0, 1, 2]
            let chans = ids.map { id in PSDFile.Channel(id: id, data: builders[id + 1].layerChannelData) }
            return (rect, chans)
        }

        // MARK: Masks

        /// The rendered layer mask as channel -2, cropped to where it differs from its default colour.
        func maskChannel(_ l: DocLayer) -> (PSDFile.MaskData, PSDFile.Channel)? {
            guard let lm = l.mask, let img = renderer.maskImage(l.id, in: doc, scale: 1) else { return nil }
            var grey = [UInt8](repeating: 0, count: W * H)
            var y = 0
            while y < H {
                let n = min(Self.bandRows, H - y)
                var buf = [UInt8](repeating: 0, count: W * n * 4)
                DocumentRenderer.context.render(img, toBitmap: &buf, rowBytes: W * 4, bounds: CGRect(x: 0, y: H - y - n, width: W, height: n),
                                                format: .RGBA8, colorSpace: nil)
                for i in 0..<(W * n) { grey[y * W + i] = buf[i * 4] }
                y += n
            }
            func bbox(_ def: UInt8) -> PSDFile.Rect? {
                var minX = W, maxX = -1, minY = H, maxY = -1
                for yy in 0..<H {
                    let o = yy * W
                    var rowAny = false
                    for x in 0..<W where grey[o + x] != def {
                        rowAny = true
                        if x < minX { minX = x }; if x > maxX { maxX = x }
                    }
                    if rowAny { if yy < minY { minY = yy }; maxY = yy }
                }
                return maxX < 0 ? nil : PSDFile.Rect(top: minY, left: minX, bottom: maxY + 1, right: maxX + 1)
            }
            let white = bbox(255), black = bbox(0)
            let def: UInt8
            let rect: PSDFile.Rect
            switch (white, black) {
            case (nil, _): def = 255; rect = PSDFile.Rect()
            case (_, nil): def = 0; rect = PSDFile.Rect()
            case (let w?, let b?):
                if w.width * w.height <= b.width * b.height { def = 255; rect = w } else { def = 0; rect = b }
            }
            var md = PSDFile.MaskData()
            md.rect = rect
            md.defaultColor = def
            md.flags = lm.enabled ? 0 : 0x02
            var bld = PSDChannelBuilder(rows: rect.height)
            for yy in rect.top..<max(rect.top, rect.bottom) {
                let o = yy * W
                grey.withUnsafeBufferPointer { p in bld.append(UnsafeBufferPointer(rebasing: p[(o + rect.left)..<(o + rect.right)])) }
            }
            return (md, PSDFile.Channel(id: -2, data: bld.layerChannelData))
        }

        /// 'vmsk': the vector mask's path in canvas coordinates, normalised (Photoshop's path records).
        func vectorMaskBlock(_ vm: VectorMask, _ l: DocLayer) -> PSDFile.Block? {
            var path = vm.path
            if vm.linked, let t = l.content.transform {
                let size = DocumentRenderer.contentSize(of: l, in: doc)
                path = t.isDistorted ? path.applying(t.homography(content: size)) : path.applying(t.affine(content: size))
            }
            var b = PSDBytes()
            b.u32(3)
            b.u32((vm.invert ? 1 : 0) | (vm.linked ? 0 : 2) | (vm.enabled ? 0 : 4))
            b.data.append(PSDVectorPath.records(path, width: W, height: H))
            if vm.feather > 0 || vm.density < 1 {
                report.notes.append("“\(l.name)”: the vector mask's feather and density aren't saved in the PSD.")
            }
            return PSDFile.Block(key: "vmsk", data: b.data)
        }

        // MARK: Composite

        /// The merged image (RLE): R, G, B and, when anything is transparent, its alpha. Colour is
        /// matted on white where transparent, as Photoshop stores it.
        func composite() -> (data: Data, channels: Int) {
            let img = renderer.render(doc, scale: 1)
            var b = (0..<4).map { _ in PSDChannelBuilder(rows: H) }
            var rows = [[UInt8]](repeating: [UInt8](repeating: 0, count: W), count: 4)
            var y = 0
            while y < H {
                let n = min(Self.bandRows, H - y)
                let buf = renderRows(img, PSDFile.Rect(top: y, left: 0, bottom: y + n, right: W))
                for yy in 0..<n {
                    let o = yy * W * 4
                    for x in 0..<W {
                        let a = buf[o + x * 4 + 3]
                        for c in 0..<3 { rows[c][x] = UInt8(min(255, Int(buf[o + x * 4 + c]) + 255 - Int(a))) }
                        rows[3][x] = a
                    }
                    for c in 0..<4 { b[c].append(rows[c]) }
                }
                y += n
            }
            let n = b[3].allEqual ? 3 : 4
            var out = PSDBytes()
            out.u16(1)
            for c in 0..<n { for k in b[c].counts { out.u16(k) } }
            for c in 0..<n { out.bytes(b[c].packed) }
            return (out.data, n)
        }
    }
}

/// Photoshop's path records (vector masks): Bézier knots in coordinates normalised to the canvas.
enum PSDVectorPath {
    static func fixed(_ v: Double) -> Int { Int((v * 16_777_216).rounded()) }

    static func records(_ path: VectorPath, width: Int, height: Int) -> Data {
        var b = PSDBytes()
        b.u16(6); b.zeros(24)                                // path fill rule
        b.u16(8); b.u16(0); b.zeros(22)                      // initial fill rule: start empty
        let W = Double(width), H = Double(height)
        for (i, sp) in path.subpaths.enumerated() where !sp.nodes.isEmpty {
            b.u16(sp.closed ? 0 : 3)
            b.u16(UInt16(sp.nodes.count))
            let op: Int = switch sp.operation { case .combine: 1; case .subtract: 2; case .intersect: 3; case .exclude: 0 }
            b.i16(i == 0 && sp.operation != .combine ? 1 : op)
            b.u16(1); b.u32(0); b.u32(0); b.zeros(10)
            for n in sp.nodes {
                let linked = n.kind == .smooth
                b.u16(sp.closed ? (linked ? 1 : 2) : (linked ? 4 : 5))
                for p in [n.inHandle, n.anchor, n.outHandle] {
                    b.i32(fixed(Double(p.y) / H)); b.i32(fixed(Double(p.x) / W))
                }
            }
        }
        return b.data
    }

    /// Path records → a path in canvas px.
    static func read(_ data: Data, width: Int, height: Int) -> VectorPath {
        var c = PSDCursor(data)
        var subs: [VectorPath.Subpath] = []
        var current: VectorPath.Subpath?
        var left = 0
        let W = Double(width), H = Double(height)
        func flush() { if let s = current, !s.nodes.isEmpty { subs.append(s) }; current = nil }
        while c.remaining >= 26 {
            guard let sel = try? c.u16() else { break }
            let start = c.pos
            switch sel {
            case 0, 3:
                flush()
                let n = Int((try? c.u16()) ?? 0)
                let op = (try? c.i16()) ?? 1
                let operation: PathOperation = switch op { case 0: .exclude; case 2: .subtract; case 3: .intersect; default: .combine }
                current = VectorPath.Subpath(nodes: [], closed: sel == 0, operation: operation)
                left = n
            case 1, 2, 4, 5:
                var pts: [CGPoint] = []
                for _ in 0..<3 {
                    let y = Double((try? c.i32()) ?? 0) / 16_777_216, x = Double((try? c.i32()) ?? 0) / 16_777_216
                    pts.append(CGPoint(x: x * W, y: y * H))
                }
                if current != nil, left > 0 {
                    current!.nodes.append(PathNode(pts[1], in: pts[0], out: pts[2], kind: sel == 1 || sel == 4 ? .smooth : .corner))
                    left -= 1
                }
            default:
                break
            }
            c.pos = start + 24
        }
        flush()
        return VectorPath(subpaths: subs)
    }
}
