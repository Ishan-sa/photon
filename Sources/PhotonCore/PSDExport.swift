import CoreGraphics
import CoreImage
import Foundation

/// File ▸ Save a Copy as PSD: a Photon document as a layered Photoshop file (Adobe's PSD format,
/// 8- or 16-bit RGB, Grayscale or CMYK, up to 30,000 px a side), or as a PSB (300,000 px a side, any size).
///
/// One layer record per Photon layer, bottom to top, with its name (Pascal and 'luni'), visibility,
/// Opacity, Fill ('iOpa'), blend mode, clipping, layer mask (the rendered mask as channel -2, with
/// its default colour and disabled flag), vector mask ('vmsk') and groups as 'lsct' sections.
/// Pixel kinds (image, paint, text, shape, gradient fills and the Background) are their own content
/// rendered on transparency, cropped to their bounds. Adjustments Photoshop has become real
/// adjustment layers (PSDAdjustments); Light & Color and Retouch are baked into a pixel layer named
/// "… (rasterized)". Layer styles go as Photoshop layer effects ('lfx2', PSDEffects); ones Photoshop
/// can't hold are baked into their layer's pixels (with its masks). The merged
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
        /// Layers whose styles went as Photoshop layer effects ('lfx2').
        public var effects: [String] = []
        /// Layers written as pixels that stay editable in Photon: type, smart objects, smart filters,
        /// gradient and pattern fills, shapes with a pattern fill (the Background isn't listed).
        public var pixels: [String] = []
        /// Type layers that went as Photoshop's own type (PSDType.swift).
        public var type: [String] = []
        /// Other things Photoshop won't get (group styles…).
        public var notes: [String] = []
        public var bytes = 0
    }

    /// The document as PSD bytes (`large`: PSB).
    public static func data(_ doc: PhotonDocument, renderer: DocumentRenderer, large: Bool = false) throws -> (Data, Report) {
        let (f, report) = try file(doc, renderer: renderer, large: large)
        let raw = f.layers.reduce(f.composite.count) { $0 + $1.channels.reduce(0) { $0 + $1.data.count } }
        guard large || raw < PSDFile.maxBytes else { throw PSDError.tooManyBytes(raw) }
        let data = f.write()
        var r = report
        r.bytes = data.count
        return (data, r)
    }

    /// The PSD's parts (each layer's channels and the composite encoded, not yet one file).
    static func file(_ doc: PhotonDocument, renderer: DocumentRenderer, large: Bool = false) throws -> (PSDFile, Report) {
        if doc.video != nil {                                                       // VideoTimeline.swift: the moment under the playhead
            let (f, made) = try file(doc.composed(), renderer: renderer, large: large)
            var r = made
            r.notes.append("The video timeline isn't saved in the PSD: its layers are as they are at \(doc.video!.timecode(doc.video!.time)), without keyframes, clips and sound.")
            return (f, r)
        }
        let c = doc.canvas
        let most = PSDFile.maxSide(large: large)
        guard c.width <= most, c.height <= most else { throw PSDError.tooLarge(c.width, c.height) }
        if c.isFlat { return try PSDSpecial.file(doc, renderer: renderer, large: large) }        // PSDSpecial.swift
        if c.isGray, !PSDEffects.grayscale { return try PSDEffects.$grayscale.withValue(true) { try file(doc, renderer: renderer, large: large) } }
        let b = Builder(doc, renderer, large: large)
        b.emit(doc.layers, topLevel: true)
        var f = PSDFile(width: c.width, height: c.height)
        f.depth = b.bits
        f.colorMode = c.isGray ? 1 : c.isCMYK ? 4 : c.isLab ? 9 : 3
        if let d = c.duotone { f.colorMode = 8; f.modeData = PSDDuotone.data(d) }
        f.large = large
        f.layers = b.records
        f.resources = resources(doc, layerIDs: b.layerIDs) + PSDEffects.globalLightResources(doc) + b.linkResources() + PSDExtras.guides(doc) + PSDNotes.counts(doc)
        if let c = PSDLayerComps.resource(doc) { f.resources.append((PSDLayerComps.resourceID, c)) }
        if let a = PSDFrames.resource(doc) { f.resources.append((PSDFrames.resourceID, a)) }
        if let r = PSDType.resource(b.typeRecord(f)) {                               // PSDType.swift
            f.resources.append((PSDType.recordResource, r))
            f.resourceNames[PSDType.recordResource] = PSDType.recordName
        }
        if b.keepsEngine, let id = doc.psdText, let d = try? Data(contentsOf: renderer.package.assetURL(id)) {
            f.globalBlocks.append(PSDFile.Block(key: PSDType.engineKey, data: d))
        }
        if let p = FloatPSD.preview(doc) {
            f.resources.append((FloatPSD.previewResource, p))
            f.resourceNames[FloatPSD.previewResource] = FloatPSD.previewName
        }
        for p in PSDExtras.paths(doc) {
            f.resources.append((p.id, p.data))
            if !p.name.isEmpty { f.resourceNames[p.id] = p.name }
        }
        if let patt = PSDEffects.pattBlock(b.effectPatterns, assets: renderer.package.assetsDirectory) { f.globalBlocks.append(patt) }
        if let notes = PSDNotes.block(doc) { f.globalBlocks.append(notes) }
        let alphas = PSDChannels.fitting(doc, colors: b.colors.count)
        let comp = b.composite(alphas)
        f.composite = comp.data
        f.channels = comp.channels
        f.mergedTransparency = comp.transparency
        f.resources += PSDChannels.resources(alphas, merged: comp.transparency)      // PSDChannels.swift
        var r = b.report
        r.notes += b.lostSettings
        if !doc.dataSets.isEmpty || !doc.variables.isEmpty { r.notes.append("The variables and data sets aren't saved in the PSD.") }
        if doc.measurementScale != nil { r.notes.append("The measurement scale isn't saved in the PSD.") }
        let left = doc.savedSelections.dropFirst(alphas.count)
        if !left.isEmpty { r.notes.append("A PSD has at most \(PSDChannels.most) channels: \(left.map(\.name).joined(separator: ", ")) left out.") }
        let looks = doc.comps.filter(\.appearance).map(\.name)
        if !looks.isEmpty { r.notes.append("The layer comps keep which layers show and where they are; their appearance (\(looks.joined(separator: ", "))) isn't saved in the PSD.") }
        r.notes += PSDFrames.notes(doc)
        r.width = c.width; r.height = c.height
        return (f, r)
    }

    /// A file named .psb is written in the Large Document Format.
    public static func isLarge(_ url: URL) -> Bool { url.pathExtension.lowercased() == "psb" }
    /// Whether a document this size only fits in a PSB.
    public static func needsLarge(_ c: DocCanvas) -> Bool { max(c.width, c.height) > PSDFile.maxSide }

    /// Writes the PSD (or PSB, by the file's name) straight into the file (see `PSDFile.write(to:)`); the autorelease pool
    /// gives back the encoding's temporaries now rather than whenever the calling thread drains.
    @discardableResult
    public static func write(_ doc: PhotonDocument, renderer: DocumentRenderer, to url: URL) throws -> Report {
        try autoreleasepool {
            let (f, report) = try file(doc, renderer: renderer, large: isLarge(url))
            try f.write(to: url)
            var r = report
            r.bytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
            MemoryRelief.soon()           // the encoded layers and composite: give their memory back
            return r
        }
    }

    /// File Info, as an XMP packet.
    static let xmpResource = 0x0424

    static func resources(_ doc: PhotonDocument, layerIDs: [UUID: Int] = [:]) -> [(id: Int, data: Data)] {
        var res = PSDBytes()
        let fixed = UInt32(min(max(doc.canvas.ppi, 1), 30_000) * 65536)
        res.u32(fixed); res.u16(1); res.u16(1); res.u32(fixed); res.u16(1); res.u16(1)
        var version = PSDBytes()
        version.u32(1); version.u8(1); version.unicode("Photon"); version.unicode("Photon"); version.u32(1)
        var out: [(Int, Data)] = [(0x03ED, res.data), (0x0421, version.data)]
        if !doc.canvas.isLab, let icc = (doc.canvas.isFloat ? doc.canvas.isGray ? CGColorSpace(name: CGColorSpace.linearGray)! : doc.canvas.colorSpace.lightSpace : doc.canvas.colorSpace.fileSpace).copyICCData() as Data? { out.append((0x040F, icc)) }
        out.append((0x0422, exifResolution(doc.canvas.ppi)))
        if let i = doc.fileInfo, !i.isEmpty { out.append((xmpResource, i.packet())) }
        out.append((PSDSlices.resourceID, PSDSlices.resource(doc, layerIDs: layerIDs)))      // slices (PSDSlices.swift)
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
        /// The file's colour channels: red, green, blue; a Grayscale document's one; or C, M, Y, K.
        let colors: [Int]
        let W: Int, H: Int
        /// The file's bits per channel: the document's (8, 16 or 32: Float32/FloatPSD.swift). 16-bit channels are big-endian
        /// samples, RLE-packed by row bytes as the PSD format allows.
        let bits: Int
        /// A PSB: row byte counts take 4 bytes.
        let large: Bool
        var records: [PSDLayerRecord] = []
        var report = Report()
        private var nextID = 2
        /// Patterns the layer effects use (written as the global 'Patt' block).
        var effectPatterns: [PatternFill] = []
        /// Each layer's 'lyid'.
        var layerIDs: [UUID: Int] = [:]
        /// Linked layers by their record's 'lyid'.
        var links: [UInt32: (UUID?, Bool)] = [:]

        /// Resources 1026 / 1072: each record's link (LayerLinks.swift).
        func linkResources() -> [(id: Int, data: Data)] {
            guard !links.isEmpty else { return [] }
            return PSDLinks.resources(records.map { r in
                guard let b = r.blocks.first(where: { $0.key == "lyid" }), b.data.count >= 4 else { return (nil, true) }
                let n = b.data.prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
                return links[n].map { (link: $0.0, enabled: $0.1) } ?? (nil, true)
            })
        }

        /// Rows rendered at once when a layer or the composite is encoded in bands.
        static let bandRows = 512
        /// Regions up to this many pixels render in one go and are trimmed to their pixels.
        static let trimLimit = 48_000_000

        init(_ doc: PhotonDocument, _ renderer: DocumentRenderer, large: Bool) {
            self.doc = doc; self.renderer = renderer; self.large = large
            space = doc.canvas.colorSpace.cgSpace
            colors = doc.canvas.isGray ? [0] : doc.canvas.isCMYK ? [0, 1, 2, 3] : [0, 1, 2]
            W = doc.canvas.width; H = doc.canvas.height
            bits = doc.canvas.bitDepth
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
            if l.link != nil { links[UInt32(nextID)] = (l.link, !l.linkDisabled) }   // LayerLinks.swift
            if let b = PSDLayerComps.block(l, layerID: nextID, in: doc) { r.blocks.append(b) }
            layerIDs[l.id] = nextID
            var id = PSDBytes(); id.u32(UInt32(nextID)); nextID += 1
            r.blocks.append(PSDFile.Block(key: "lyid", data: id.data))
            // Blending Options: Blend If as the blending ranges, Advanced Blending as its blocks
            if l.blendIf != nil || doc.canvas.isGray || doc.canvas.hasPlanes { r.blendingRanges = ranges(l.blendIf) }
            r.blocks += PSDBlending.blocks(l.advancedBlending)
            r.blocks += PSDExtras.blocks(l)
            if l.locks.transparency { r.flags |= 0x01 }
            return r
        }

        static func byte(_ v: Double) -> UInt8 { UInt8((min(max(v, 0), 1) * 255).rounded()) }

        func fillBlock(_ v: Double) -> PSDFile.Block {
            var b = PSDBytes(); b.u8(Self.byte(v)); b.zeros(3)
            return PSDFile.Block(key: "iOpa", data: b.data)
        }

        func ranges(_ b: BlendIf?) -> Data { PSDBlending.ranges(b, gray: doc.canvas.isGray, ink: doc.canvas.isCMYK) }

        func emptyChannels(alpha: Bool = true) -> [PSDFile.Channel] {
            ((alpha ? [-1] : []) + colors).map { PSDFile.Channel(id: $0, data: Data([0, 0])) }
        }

        /// Adds the layer's mask (channel -2) and vector mask to a record.
        /// `frame`: the canvas px the layer's pixels were drawn over (the canvas, and more when it
        /// sticks out).
        func addMasks(_ l: DocLayer, to r: inout PSDLayerRecord, frame: CGRect? = nil) {
            if let lm = l.mask, let (md, ch) = maskChannel(l, frame: frame ?? doc.canvasRect) {
                r.mask = md
                r.channels.append(ch)
                if !lm.linked { unlinkedMasks.append(l.name) }
                if lm.mask.items.contains(where: { if case .raster = $0.shape { false } else { true } }) { pixelMasks.append(l.name) }
            }
            if let vm = l.vectorMask, let blk = vectorMaskBlock(vm, l) {
                r.blocks.append(blk)
                if vm.feather > 0 || vm.density < 1 {
                    if r.mask == nil { r.mask = PSDFile.MaskData() }
                    if vm.density < 1 { r.mask!.vectorDensity = vm.density }
                    if vm.feather > 0 { r.mask!.vectorFeather = vm.feather }
                }
            }
        }

        /// What Photon keeps editable in a layer whose pixels go into the PSD.
        static func editable(_ l: DocLayer) -> Bool {
            if l.hasActiveSmartFilters || l.isGenerative { return true }
            switch l.content {
            case .text, .image, .shape, .fill: return true
            default: return false
            }
        }

        func emitLayer(_ l: DocLayer, background: Bool) {
            switch l.content {
            case .group(let g):
                var div = PSDLayerRecord()
                div.name = "</Layer group>"
                div.flags = 0x18
                div.channels = emptyChannels()
                if doc.canvas.isGray || doc.canvas.hasPlanes { div.blendingRanges = ranges(nil) }
                var luni = PSDBytes(); luni.unicode(div.name)
                var sect = PSDBytes(); sect.u32(3)
                div.blocks = [PSDFile.Block(key: "luni", data: luni.data), PSDFile.Block(key: "lsct", data: sect.data)]
                records.append(div)
                emit(g.children, topLevel: false)
                var r = base(l)
                r.flags = 0x18 | (l.visible ? 0 : 0x02) | (l.locks.transparency ? 0x01 : 0)
                // Pass Through lives in the section divider; the record says Normal, as Photoshop writes it
                if g.passThrough { r.blendKey = "norm" }
                r.channels = emptyChannels()
                var s = PSDBytes(); s.u32(g.collapsed ? 2 : 1); s.key("8BIM"); s.key(g.passThrough ? "pass" : r.blendKey); s.u32(0)
                r.blocks.append(PSDFile.Block(key: "lsct", data: s.data))
                if let a = g.artboard { r.blocks.append(PSDArtboard.block(PSDExtras.numbers(a, doc.canvas.colorSpace))) }        // artboards (PSDArtboards.swift)
                r.blocks.append(fillBlock(l.fill))
                addMasks(l, to: &r)
                if !l.styles.isEmpty, PSDEffects.representable(l.styles) {
                    r.blocks += PSDEffects.blocks(PSDExtras.numbers(l.styles, doc.canvas.colorSpace), group: true, patterns: &effectPatterns)      // layer effects (PSDEffects.swift)
                    report.effects.append(l.name)
                } else if l.hasActiveStyles {
                    report.notes.append("“\(l.name)”: a group's layer styles aren't saved in the PSD.")
                }
                records.append(r)
                report.layers += 1

            case .adjustment(let a):
                if case .solidColor(let c) = a {
                    solidFill(l, c)
                } else if let blocks = PSDAdjustments.blocks(a.recoloured { DocumentPixels.documentNumbers($0, in: self.doc.canvas.colorSpace) }, ink: doc.canvas.isCMYK) {
                    var r = base(l)
                    r.flags = 0x18 | (l.visible ? 0 : 0x02) | (l.locks.transparency ? 0x01 : 0)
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
                if !background, !l.hasActiveStyles || PSDEffects.representable(l.styles), case .solid(let c) = f.kind {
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
            r.flags = 0x18 | (l.visible ? 0 : 0x02) | (l.locks.transparency ? 0x01 : 0)
            r.rect = canvasRect
            let n = DocumentPixels.documentNumbers(c, in: doc.canvas.colorSpace)
            // a CMYK file's numbers are 1 − ink, as the document's planes are
            let light = bits == 32 ? DocumentPixels.lightNumbers(c, in: doc.canvas.colorSpace) : nil
            let values = light.map { [$0.r, $0.g, $0.b] } ?? n.ink.map { $0.values.map { 1 - $0 } } ?? [n.r, n.g, n.b]
            r.channels = ([(-1, 1.0)] + values.enumerated().map { ($0.offset, $0.element) }).filter { $0.0 < colors.count }.map { id, v in
                PSDFile.Channel(id: id, data: bits == 32 ? FloatPSD.constant(Float(id < 0 ? 1 : v), w: W, h: H) : bits == 16 ? Self.constantPlane16(UInt16((min(max(v, 0), 1) * 65535).rounded()), w: W, h: H, wide: large)
                                                         : Self.constantPlane(Self.byte(v), w: W, h: H, wide: large))
            }
            r.blocks.insert(PSDAdjustments.soco(DocumentPixels.documentNumbers(c, in: doc.canvas.colorSpace)), at: 0)
            r.blocks.append(fillBlock(l.fill))
            addMasks(l, to: &r)
            r.blocks += PSDEffects.blocks(PSDExtras.numbers(l.styles, doc.canvas.colorSpace), patterns: &effectPatterns)
            if !l.styles.isEmpty { report.effects.append(l.name) }
            records.append(r)
            report.layers += 1
        }

        /// A 16-bit plane of one value (big-endian samples, RLE by row bytes).
        static func constantPlane16(_ v: UInt16, w: Int, h: Int, wide: Bool) -> Data {
            var raw = [UInt8](repeating: 0, count: w * 2)
            for x in 0..<w { raw[x * 2] = UInt8(v >> 8); raw[x * 2 + 1] = UInt8(v & 0xFF) }
            let row = PackBits.encode(raw)
            var b = PSDBytes()
            b.u16(1)
            for _ in 0..<h { if wide { b.u32(UInt32(row.count)) } else { b.u16(UInt16(row.count)) } }
            for _ in 0..<h { b.bytes(row) }
            return b.data
        }

        static func constantPlane(_ v: UInt8, w: Int, h: Int, wide: Bool) -> Data {
            let row = PackBits.encode([UInt8](repeating: v, count: w))
            var b = PSDBytes()
            b.u16(1)
            for _ in 0..<h { if wide { b.u32(UInt32(row.count)) } else { b.u16(UInt16(row.count)) } }
            for _ in 0..<h { b.bytes(row) }
            return b.data
        }

        // MARK: Pixel layers

        /// A pixel layer of the layer's own content. With layer styles, the styles and masks are
        /// baked in (Fill too); otherwise the masks are written as masks and Fill as 'iOpa'.
        func pixelLayer(_ l: DocLayer, background: Bool) {
            // styles Photoshop has go as layer effects ('lfx2'); the others are baked in
            let bake = l.hasActiveStyles && (background || !PSDEffects.representable(l.styles))
            var m = l
            m.visible = true; m.opacity = 1; m.blend = .normal; m.clipped = false; m.blendIf = nil
            // the pixels alone: knockout and channels act when Photoshop blends them ('knko', 'brst')
            var ab = m.blending; ab.knockout = .none; ab.red = true; ab.green = true; ab.blue = true; ab.black = nil; m.blending = ab
            if !bake { m.mask = nil; m.vectorMask = nil; m.fill = 1; m.styles = [] }
            var d = doc
            d.update(l.id) { $0 = m }
            // without an artboard's background behind it, nor its edge: 'artb' says both
            for i in d.layers.indices where d.layers[i].isArtboard {
                if case .group(var g) = d.layers[i].content { g.artboard = nil; d.layers[i].content = .group(g) }
            }
            // over the canvas and whatever the layer has past it, which Photoshop keeps too
            let frame = bake || background ? doc.canvasRect : LayerBaking.frame(of: [m], in: doc)
            let img = renderer.render(d.canvas(on: frame), layers: [l.id], scale: 1)
            // a Background that leaves canvas uncovered can't be Photoshop's Background (it has no transparency)
            let background = background && covers(img)
            let region = bake || background ? canvasRect : self.region(of: l, in: frame)
            var r = base(l)
            window = frame
            let px = encodePixels(img, region: region, trim: !background, alpha: !background)
            window = doc.canvasRect
            r.rect = px.rect
            r.channels = px.channels
            if background {
                r.flags |= 0x01
            } else {
                r.blocks.append(fillBlock(bake ? 1 : l.fill))
                if bake {
                    report.bakedStyles.append(l.name)
                } else {
                    r.blocks += PSDEffects.blocks(PSDExtras.numbers(l.styles, doc.canvas.colorSpace), patterns: &effectPatterns)
                    if !l.styles.isEmpty { report.effects.append(l.name) }
                    addMasks(l, to: &r, frame: frame)
                    if let shape = shapeBlocks(l) {
                        r.blocks.insert(contentsOf: shape, at: 0)
                        r.flags |= 0x10
                    }
                    if case .text(let t) = l.content, l.filters.isEmpty, let type = typeBlock(t) {
                        r.blocks.insert(type, at: 0)
                        report.type.append(l.name)
                    }
                    if case .text(let t) = l.content, l.filters.isEmpty, t.psdOffset == nil || (t.path != nil && !keepsEngine) {
                        typeLayers.append((records.count, l.name, t))
                    }
                }
                if Self.editable(l), !r.blocks.contains(where: { $0.key == "SoCo" || $0.key == PSDShape.fillKey || $0.key == PSDType.key }) { report.pixels.append(l.name) }
            }
            records.append(r)
            report.layers += 1
        }

        // MARK: Type (PSDType.swift)

        /// Type layers for Photon's own record: their place in `records`, name and text.
        private var typeLayers: [(Int, String, TextContent)] = []
        /// All type is still as it came from a PSD, so that file's text engine data goes back with it.
        lazy var keepsEngine: Bool = doc.psdText != nil && doc.allLayers.allSatisfy {
            if case .text(let t) = $0.content { return t.psdOffset != nil && t.psd?.block != nil }
            return true
        }

        func typeBlock(_ t: TextContent) -> PSDFile.Block? {
            if let by = t.psdOffset, let id = t.psd?.block, t.path == nil || keepsEngine, let d = try? Data(contentsOf: renderer.package.assetURL(id)) {
                return PSDFile.Block(key: PSDType.key, data: PSDType.moved(d, by: by))
            }
            return PSDType.block(t, ppi: doc.canvas.ppi, space: doc.canvas.colorSpace).map { PSDFile.Block(key: PSDType.key, data: $0) }
        }

        func typeRecord(_ f: PSDFile) -> PSDType.Record {
            var r = PSDType.Record()
            for (i, name, t) in typeLayers where f.layers.indices.contains(i) {
                guard let sum = PSDType.sum(f.layers[i], f) else { continue }
                var t = t
                t.psd = nil
                r.layers.append(.init(name: name, rect: PSDType.rect(f.layers[i].rect), sum: sum, text: t))
            }
            r.styles = doc.typeStyles
            return r
        }

        /// A solid shape without a stroke as Photoshop's shape layer: a Solid Color fill ('SoCo')
        /// whose vector mask ('vmsk') is the outline (the pixels stay for other readers).
        func shapeBlocks(_ l: DocLayer) -> [PSDFile.Block]? {
            guard case .shape(let s) = l.content, s.fill != nil || s.stroke != nil,
                  l.vectorMask == nil, l.filters.isEmpty, !s.transform.isDistorted, !s.transform.isWarped, !s.path.isEmpty else { return nil }
            let b = s.path.bounds
            let path = s.path.applying(CGAffineTransform(translationX: -b.minX, y: -b.minY))
                .applying(s.transform.affine(content: DocumentRenderer.shapeContentSize(s)))
            var v = PSDBytes()
            v.u32(3); v.u32(0)
            v.data.append(PSDVectorPath.records(path, width: W, height: H))
            var out: [PSDFile.Block]?
            if s.stroke == nil, case .solid(let c)? = s.fill?.kind {
                out = [PSDAdjustments.soco(DocumentPixels.documentNumbers(c, in: doc.canvas.colorSpace)), PSDFile.Block(key: "vmsk", data: v.data)]
            } else {
                // a stroke is in canvas px there: one the layer's scale stretches unevenly has no width
                let kx = abs(s.transform.scaleX), ky = abs(s.transform.scaleY)
                guard s.stroke == nil || abs(kx - ky) < 1e-3 * max(kx, ky) else { return nil }
                var st = PSDExtras.numbers(s.stroke, doc.canvas.colorSpace)
                st?.width *= kx
                // a gradient turns and flips with the shape here, not there
                if case .gradient? = s.fill?.kind, s.transform.rotation != 0 || s.transform.scaleX < 0 || s.transform.scaleY < 0 { return nil }
                out = PSDShape.blocks(fill: PSDExtras.numbers(s.fill, doc.canvas.colorSpace), stroke: st, path: v.data, ppi: doc.canvas.ppi)
            }
            if out != nil, s.live != nil { liveShapes.append(l.name) }
            return out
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
            // Photoshop does have Color Lookup; why it's baked all the same is in ColorLookup.swift
            report.rasterized.append(l.name)
            if case .adjustment(.colorLookup) = l.content { report.notes.append(PSDColorLookup.note(l.name)) }
        }

        /// Where a layer's pixels can be: its content's bounds (with room for strokes, glyph
        /// overhangs and antialiasing) on the canvas.
        func region(of l: DocLayer, in frame: CGRect) -> PSDFile.Rect {
            // smart filters (blurs…) and warped type reach past the content's box: render the canvas, then trim
            if !l.filters.isEmpty { return canvasRect }
            if let p = l.content.psdPixels {                   // Photoshop's pixels, wherever they reach
                let b = CGRect(x: p.transform.x - Double(p.width) / 2, y: p.transform.y - Double(p.height) / 2, width: Double(p.width), height: Double(p.height))
                    .insetBy(dx: -1, dy: -1).intersection(doc.canvasRect.union(frame)).integral
                return b.isNull ? PSDFile.Rect() : PSDFile.Rect(top: Int(b.minY), left: Int(b.minX), bottom: Int(b.maxY), right: Int(b.maxX))
            }
            if case .text(let t) = l.content {
                if t.warp != nil || t.isOnPath { return canvasRect }
            }
            guard let b = DocumentRenderer.bounds(of: l, in: doc) else { return canvasRect }
            var pad: CGFloat = 2
            let t = l.content.transform
            let k = CGFloat(max(abs(t?.scaleX ?? 1), abs(t?.scaleY ?? 1)))
            switch l.content {
            case .shape(let s): pad += LayerRaster.shapePad(s) * k
            case .text: pad += max(b.width, b.height) * 0.15 + 8
            default: break
            }
            let r = b.insetBy(dx: -pad, dy: -pad).intersection(frame)
            guard !r.isNull, !r.isEmpty else { return PSDFile.Rect() }
            let i = r.integral
            return PSDFile.Rect(top: Int(i.minY), left: Int(i.minX), bottom: Int(i.maxY), right: Int(i.maxX))
        }

        /// True when `img` (canvas extent) is opaque all over.
        func covers(_ img: CIImage) -> Bool {
            let full = CGRect(x: 0, y: 0, width: W, height: H)
            let over = img.composited(over: CIImage(color: .clear)).cropped(to: full)
            guard let f = CIFilter(name: "CIAreaMinimumAlpha", parameters: [kCIInputImageKey: over, kCIInputExtentKey: CIVector(cgRect: full)])?.outputImage
            else { return true }
            var px = [Float](repeating: 0, count: 4)
            DocumentRenderer.context.render(f, toBitmap: &px, rowBytes: 16, bounds: CGRect(origin: f.extent.origin, size: CGSize(width: 1, height: 1)),
                                            format: .RGBAf, colorSpace: nil)
            return px[3] > 0.997
        }

        /// The canvas px the image being encoded was rendered over (its origin and size).
        lazy var window: CGRect = doc.canvasRect
        /// A canvas rect in that image (Core Image's y-up).
        func inWindow(_ r: PSDFile.Rect) -> CGRect {
            CGRect(x: CGFloat(r.left) - window.minX, y: window.maxY - CGFloat(r.bottom), width: CGFloat(r.width), height: CGFloat(r.height))
        }

        /// A rendered image on its way to the document's numbers (a Grayscale document's are worked out here).
        private func numbers(_ img: CIImage) -> (image: CIImage, space: CGColorSpace?) {
            doc.canvas.colorSpace.gray.map { ($0.encode(img), nil) } ?? (img, space)
        }

        /// The pictures whose rows make the file's channels: the image, or a CMYK document's two planes.
        private func pictures(_ img: CIImage) -> [(image: CIImage, space: CGColorSpace?)] {
            guard let ink = doc.canvas.colorSpace.ink else { return [numbers(img)] }
            let p = img.ink(as: ink)
            return ink.isLab ? [(p.cmy, nil)] : [(p.cmy, nil), (p.k, nil)]
        }

        /// Renders `region` (canvas px, top-left) of `img` as 8-bit RGBA, premultiplied, rows top first.
        func renderRows(_ n: (image: CIImage, space: CGColorSpace?), _ rect: PSDFile.Rect) -> MappedRows<UInt8> {
            let w = rect.width, h = rect.height
            let buf = MappedRows<UInt8>(count: w * h * 4)
            let ci = inWindow(rect)
            DocumentRenderer.context.render(n.image, toBitmap: buf.raw, rowBytes: w * 4, bounds: ci, format: .RGBA8, colorSpace: n.space)
            return buf
        }

        /// The layer's channels (-1, 0, 1, 2, or 0, 1, 2 without alpha) over `region`, trimmed to
        /// its painted pixels when it is small enough to render at once.
        func encodePixels(_ img: CIImage, region: PSDFile.Rect, trim: Bool, alpha: Bool) -> (rect: PSDFile.Rect, channels: [PSDFile.Channel]) {
            guard !region.isEmpty else { return (PSDFile.Rect(), emptyChannels(alpha: alpha)) }
            if bits == 32 { return encodePixelsFloat(img, region: region, trim: trim, alpha: alpha) }
            if bits == 16 { return encodePixels16(img, region: region, trim: trim, alpha: alpha) }
            var builders = (0..<4).map { _ in PSDChannelBuilder(rows: region.height) }
            var black = (0..<4).map { _ in PSDChannelBuilder(rows: region.height) }      // a CMYK document's K plane, split the same way
            var rect = region
            if trim, region.width * region.height <= Self.trimLimit {
                let pics = pictures(img)
                let buf = renderRows(pics[0], region)
                guard let box = buf.withUnsafeBufferPointer({ Self.alphaBox($0.baseAddress!, w: region.width, h: region.height) }) else {
                    return (PSDFile.Rect(), emptyChannels(alpha: alpha))
                }
                rect = PSDFile.Rect(top: region.top + box.top, left: region.left + box.left,
                                    bottom: region.top + box.bottom, right: region.left + box.right)
                buf.withUnsafeBufferPointer { p in
                    let start = p.baseAddress! + (box.top * region.width + box.left) * 4
                    Self.split(start, rowBytes: region.width * 4, w: rect.width, rows: rect.height, matte: false, into: &builders)
                }
                if pics.count > 1 {
                    renderRows(pics[1], rect).withUnsafeBufferPointer { p in
                        Self.split(p.baseAddress!, rowBytes: rect.width * 4, w: rect.width, rows: rect.height, matte: false, into: &black)
                    }
                }
            } else {
                var y = rect.top
                while y < rect.bottom {
                    let n = min(Self.bandRows, rect.bottom - y)
                    for (i, pic) in pictures(img).enumerated() {
                        let buf = renderRows(pic, PSDFile.Rect(top: y, left: rect.left, bottom: y + n, right: rect.right))
                        buf.withUnsafeBufferPointer { p in
                            if i == 0 { Self.split(p.baseAddress!, rowBytes: rect.width * 4, w: rect.width, rows: n, matte: false, into: &builders) }
                            else { Self.split(p.baseAddress!, rowBytes: rect.width * 4, w: rect.width, rows: n, matte: false, into: &black) }
                        }
                    }
                    y += n
                }
            }
            builders.append(black[1])
            let ids = (alpha ? [-1] : []) + colors
            let chans = ids.map { id in PSDFile.Channel(id: id, data: builders[id + 1].layerChannelData(wide: large)) }
            return (rect, chans)
        }

        // MARK: 16 bits

        /// Renders `region` as 16-bit RGBA, premultiplied, rows top first.
        func renderRows16(_ n: (image: CIImage, space: CGColorSpace?), _ rect: PSDFile.Rect) -> MappedRows<UInt16> {
            let w = rect.width, h = rect.height
            let buf = MappedRows<UInt16>(count: w * h * 4)
            let ci = inWindow(rect)
            DocumentRenderer.context.render(n.image, toBitmap: buf.raw, rowBytes: w * 8, bounds: ci, format: .RGBA16, colorSpace: n.space)
            return buf
        }

        func encodePixels16(_ img: CIImage, region: PSDFile.Rect, trim: Bool, alpha: Bool) -> (rect: PSDFile.Rect, channels: [PSDFile.Channel]) {
            var builders = (0..<4).map { _ in PSDChannelBuilder(rows: region.height) }
            var black = (0..<4).map { _ in PSDChannelBuilder(rows: region.height) }      // a CMYK document's K plane, split the same way
            var rect = region
            if trim, region.width * region.height <= Self.trimLimit {
                let pics = pictures(img)
                let buf = renderRows16(pics[0], region)
                guard let box = buf.withUnsafeBufferPointer({ Self.alphaBox16($0.baseAddress!, w: region.width, h: region.height) }) else {
                    return (PSDFile.Rect(), emptyChannels(alpha: alpha))
                }
                rect = PSDFile.Rect(top: region.top + box.top, left: region.left + box.left,
                                    bottom: region.top + box.bottom, right: region.left + box.right)
                buf.withUnsafeBufferPointer { p in
                    let start = p.baseAddress! + (box.top * region.width + box.left) * 4
                    Self.split16(start, rowElements: region.width * 4, w: rect.width, rows: rect.height, matte: false, into: &builders)
                }
                if pics.count > 1 {
                    renderRows16(pics[1], rect).withUnsafeBufferPointer { p in
                        Self.split16(p.baseAddress!, rowElements: rect.width * 4, w: rect.width, rows: rect.height, matte: false, into: &black)
                    }
                }
            } else {
                var y = rect.top
                while y < rect.bottom {
                    let n = min(Self.bandRows, rect.bottom - y)
                    for (i, pic) in pictures(img).enumerated() {
                        let buf = renderRows16(pic, PSDFile.Rect(top: y, left: rect.left, bottom: y + n, right: rect.right))
                        buf.withUnsafeBufferPointer { p in
                            if i == 0 { Self.split16(p.baseAddress!, rowElements: rect.width * 4, w: rect.width, rows: n, matte: false, into: &builders) }
                            else { Self.split16(p.baseAddress!, rowElements: rect.width * 4, w: rect.width, rows: n, matte: false, into: &black) }
                        }
                    }
                    y += n
                }
            }
            builders.append(black[1])
            let ids = (alpha ? [-1] : []) + colors
            return (rect, ids.map { id in PSDFile.Channel(id: id, data: builders[id + 1].layerChannelData(wide: large)) })
        }

        static func alphaBox16(_ p: UnsafePointer<UInt16>, w: Int, h: Int) -> PSDFile.Rect? {
            var minX = w, maxX = -1, minY = h, maxY = -1
            for y in 0..<h {
                let row = p + y &* w &* 4
                var first = -1, last = -1
                for x in 0..<w where row[x &* 4 &+ 3] != 0 { if first < 0 { first = x }; last = x }
                if first >= 0 {
                    if first < minX { minX = first }; if last > maxX { maxX = last }
                    if y < minY { minY = y }; maxY = y
                }
            }
            return maxX < 0 ? nil : PSDFile.Rect(top: minY, left: minX, bottom: maxY + 1, right: maxX + 1)
        }

        /// 16-bit premultiplied RGBA rows → alpha, red, green, blue channel rows of big-endian
        /// samples (colour unpremultiplied, or matted on white with `matte`).
        static func split16(_ p: UnsafePointer<UInt16>, rowElements: Int, w: Int, rows n: Int, matte: Bool, neutral: Bool = false, into b: inout [PSDChannelBuilder]) {
            let planes = UnsafeMutablePointer<UInt8>.allocate(capacity: w * 8)
            defer { planes.deallocate() }
            @inline(__always) func put(_ c: Int, _ x: Int, _ v: Int) {
                let o = c &* w &* 2 &+ x &* 2
                planes[o] = UInt8(truncatingIfNeeded: v >> 8); planes[o &+ 1] = UInt8(truncatingIfNeeded: v)
            }
            for y in 0..<n {
                let row = p + y &* rowElements
                for x in 0..<w {
                    let px = row + x &* 4
                    let a = Int(px[3])
                    put(0, x, a)
                    for c in 0..<3 {
                        let v = Int(px[c])
                        let out: Int
                        if matte { out = min(65535, v &+ (neutral && c > 0 ? ((65535 &- a) &* 32896 &+ 32767) / 65535 : 65535 &- a)) }
                        else if a == 65535 { out = v }
                        else if a == 0 { out = 0 }
                        else { out = min(65535, (v &* 65535 &+ a / 2) / a) }
                        put(c &+ 1, x, out)
                    }
                }
                for c in 0..<4 { b[c].append(planes + c * w * 2, w * 2) }
            }
        }

        /// The box (in `w`×`h` RGBA pixels) holding every pixel whose alpha isn't 0; nil when none.
        static func alphaBox(_ p: UnsafePointer<UInt8>, w: Int, h: Int) -> PSDFile.Rect? {
            var minX = w, maxX = -1, minY = h, maxY = -1
            var y = 0
            while y < h {
                let row = p + y &* w &* 4
                var x = 0, first = -1, last = -1
                while x < w { if row[x &* 4 &+ 3] != 0 { if first < 0 { first = x }; last = x }; x &+= 1 }
                if first >= 0 {
                    if first < minX { minX = first }; if last > maxX { maxX = last }
                    if y < minY { minY = y }; maxY = y
                }
                y &+= 1
            }
            return maxX < 0 ? nil : PSDFile.Rect(top: minY, left: minX, bottom: maxY + 1, right: maxX + 1)
        }

        /// Premultiplied RGBA rows → alpha, red, green, blue channel rows (builders 0…3): colour
        /// unpremultiplied, or matted on white (`matte`, the merged image's convention; `neutral`: a Lab
        /// document's, whose a and b are 128 there).
        static func split(_ p: UnsafePointer<UInt8>, rowBytes: Int, w: Int, rows n: Int, matte: Bool, neutral: Bool = false, into b: inout [PSDChannelBuilder]) {
            let planes = UnsafeMutablePointer<UInt8>.allocate(capacity: w * 4)
            defer { planes.deallocate() }
            var y = 0
            while y < n {
                let row = p + y &* rowBytes
                var x = 0
                while x < w {
                    let px = row + x &* 4
                    let a = px[3]
                    planes[x] = a
                    if matte {
                        let m = 255 &- Int(a), n = neutral ? (m &* 128 &+ 127) / 255 : m
                        planes[w &+ x] = UInt8(min(255, Int(px[0]) &+ m))
                        planes[2 &* w &+ x] = UInt8(min(255, Int(px[1]) &+ n))
                        planes[3 &* w &+ x] = UInt8(min(255, Int(px[2]) &+ n))
                    } else if a == 255 {
                        planes[w &+ x] = px[0]; planes[2 &* w &+ x] = px[1]; planes[3 &* w &+ x] = px[2]
                    } else if a == 0 {
                        planes[w &+ x] = 0; planes[2 &* w &+ x] = 0; planes[3 &* w &+ x] = 0
                    } else {
                        let ai = Int(a), half = ai / 2
                        planes[w &+ x] = UInt8(min(255, (Int(px[0]) &* 255 &+ half) / ai))
                        planes[2 &* w &+ x] = UInt8(min(255, (Int(px[1]) &* 255 &+ half) / ai))
                        planes[3 &* w &+ x] = UInt8(min(255, (Int(px[2]) &* 255 &+ half) / ai))
                    }
                    x &+= 1
                }
                for c in 0..<4 { b[c].append(planes + c * w, w) }
                y &+= 1
            }
        }

        // MARK: What the file can't say

        private var unlinkedMasks: [String] = [], pixelMasks: [String] = [], liveShapes: [String] = []

        /// What a mask or a shape was and isn't in the PSD. Adobe's file format has no documented
        /// place for a layer mask's link or for a mask's gradients and ranges; what Photoshop keeps of
        /// a live shape ('vogk') isn't in the specification either, so nothing is guessed.
        var lostSettings: [String] {
            func names(_ n: [String]) -> String { n.map { "“\($0)”" }.joined(separator: ", ") }
            var out: [String] = []
            if !unlinkedMasks.isEmpty { out.append("\(names(unlinkedMasks)): the layer mask isn't linked to its layer here; the PSD opens with it linked.") }
            if !pixelMasks.isEmpty { out.append("\(names(pixelMasks)): the layer mask is saved as pixels, so its strokes, gradients and ranges can't be edited in the PSD.") }
            if !liveShapes.isEmpty { out.append("\(names(liveShapes)): saved as a path, without the live shape's settings (corner radii, sides, line weight).") }
            return out
        }

        // MARK: Masks

        /// The rendered layer mask as channel -2, cropped to where it differs from its default colour.
        func maskChannel(_ l: DocLayer, frame: CGRect) -> (PSDFile.MaskData, PSDFile.Channel)? {
            guard let lm = l.mask, let img = renderer.maskImage(l.id, in: doc.canvas(on: frame), scale: 1) else { return nil }
            let W = Int(frame.width), H = Int(frame.height), left = Int(frame.minX), top = Int(frame.minY)
            // a 16- or 32-bit file's masks have 16 bits here
            let deep = bits >= 16 ? [UInt16](unsafeUninitializedCapacity: W * H) { out, n in
                var y = 0
                while y < H {
                    let rows = min(Self.bandRows, H - y)
                    var buf = [Float](repeating: 0, count: W * rows)
                    MaskRaster.deepContext.render(img, toBitmap: &buf, rowBytes: W * 4, bounds: CGRect(x: 0, y: H - y - rows, width: W, height: rows), format: .Rf, colorSpace: nil)
                    for i in buf.indices { out[y * W + i] = UInt16((min(max(buf[i], 0), 1) * 65535).rounded()) }
                    y += rows
                }
                n = W * H
            } : []
            var grey = [UInt8](repeating: 0, count: bits >= 16 ? 0 : W * H)
            var y = 0
            while y < H, bits < 16 {
                let n = min(Self.bandRows, H - y)
                var buf = [UInt8](repeating: 0, count: W * n * 4)
                DocumentRenderer.context.render(img, toBitmap: &buf, rowBytes: W * 4, bounds: CGRect(x: 0, y: H - y - n, width: W, height: n),
                                                format: .RGBA8, colorSpace: nil)
                grey.withUnsafeMutableBufferPointer { g in
                    buf.withUnsafeBufferPointer { s in
                        let d = g.baseAddress! + y * W, src = s.baseAddress!
                        var i = 0
                        while i < W &* n { d[i] = src[i &* 4]; i &+= 1 }
                    }
                }
                y += n
            }
            func bbox<T: Equatable>(_ grey: [T], _ def: T) -> PSDFile.Rect? {
                grey.withUnsafeBufferPointer { gp in
                    let g = gp.baseAddress!
                    var minX = W, maxX = -1, minY = H, maxY = -1
                    var yy = 0
                    while yy < H {
                        let row = g + yy &* W
                        var x = 0, first = -1, last = -1
                        while x < W { if row[x] != def { if first < 0 { first = x }; last = x }; x &+= 1 }
                        if first >= 0 {
                            if first < minX { minX = first }; if last > maxX { maxX = last }
                            if yy < minY { minY = yy }; maxY = yy
                        }
                        yy &+= 1
                    }
                    return maxX < 0 ? nil : PSDFile.Rect(top: minY, left: minX, bottom: maxY + 1, right: maxX + 1)
                }
            }
            let white = bits >= 16 ? bbox(deep, 65535) : bbox(grey, 255), black = bits >= 16 ? bbox(deep, 0) : bbox(grey, 0)
            let def: UInt8
            let rect: PSDFile.Rect
            switch (white, black) {
            case (nil, _): def = 255; rect = PSDFile.Rect()
            case (_, nil): def = 0; rect = PSDFile.Rect()
            case (let w?, let b?):
                if w.width * w.height <= b.width * b.height { def = 255; rect = w } else { def = 0; rect = b }
            }
            var md = PSDFile.MaskData()
            md.rect = rect.isEmpty ? rect : PSDFile.Rect(top: rect.top + top, left: rect.left + left, bottom: rect.bottom + top, right: rect.right + left)
            md.defaultColor = def
            md.flags = lm.enabled ? 0 : 0x02
            var bld = PSDChannelBuilder(rows: rect.height, plain: bits == 32), scratch = [UInt8](repeating: 0, count: bits == 32 ? rect.width * 4 : 0)
            for yy in rect.top..<max(rect.top, rect.bottom) {
                let o = yy * W
                if bits == 32 {
                    FloatPSD.append(deep[(o + rect.left)..<(o + rect.right)].map { Float($0) / 65535 }, rect.width, plain: false, &scratch, to: &bld)
                } else if bits == 16 {
                    bld.append(deep[(o + rect.left)..<(o + rect.right)].flatMap { [UInt8($0 >> 8), UInt8($0 & 255)] })
                } else {
                    grey.withUnsafeBufferPointer { p in bld.append(UnsafeBufferPointer(rebasing: p[(o + rect.left)..<(o + rect.right)])) }
                }
            }
            return (md, PSDFile.Channel(id: -2, data: bits == 32 ? FloatPSD.zipped(bld) : bld.layerChannelData(wide: large)))
        }

        /// 'vmsk': the vector mask's path in canvas coordinates, normalised (Photoshop's path records).
        func vectorMaskBlock(_ vm: VectorMask, _ l: DocLayer) -> PSDFile.Block? {
            var path = vm.path
            if let p = PathEditing.canvasPath(ofVectorMaskOf: l, in: doc) { path = p }       // through the layer's placement, bends too
            var b = PSDBytes()
            b.u32(3)
            b.u32((vm.invert ? 1 : 0) | (vm.linked ? 0 : 2) | (vm.enabled ? 0 : 4))
            b.data.append(PSDVectorPath.records(path, width: W, height: H))
            return PSDFile.Block(key: "vmsk", data: b.data)
        }

        // MARK: Composite

        /// The merged image: R, G, B (Gray) and, when anything is transparent, its alpha. Colour is
        /// matted on white where transparent, as Photoshop stores it.
        func composite(_ alphas: ArraySlice<NamedSelection> = []) -> (data: Data, channels: Int, transparency: Bool) {
            let img = renderer.render(doc, scale: 1)
            let pics = pictures(img)
            var parts = pics.map { _ in (0..<4).map { _ in PSDChannelBuilder(rows: H, plain: bits >= 16) } }
            var y = 0
            var solid = true
            if bits == 32 { (parts[0], solid) = compositeFloat(img); y = H }
            while y < H {
                let n = min(Self.bandRows, H - y)
                for (i, pic) in pics.enumerated() {
                    if bits == 16 {
                        let buf = renderRows16(pic, PSDFile.Rect(top: y, left: 0, bottom: y + n, right: W))
                        buf.withUnsafeBufferPointer { p in Self.split16(p.baseAddress!, rowElements: W * 4, w: W, rows: n, matte: true, neutral: doc.canvas.isLab, into: &parts[i]) }
                    } else {
                        let buf = renderRows(pic, PSDFile.Rect(top: y, left: 0, bottom: y + n, right: W))
                        buf.withUnsafeBufferPointer { p in Self.split(p.baseAddress!, rowBytes: W * 4, w: W, rows: n, matte: true, neutral: doc.canvas.isLab, into: &parts[i]) }
                    }
                }
                y += n
            }
            // builders: alpha, red, green, blue (or alpha, C, M, Y, K); the merged image is the
            // colours (alpha), and then the alpha channels
            var b = parts[0] + (parts.count > 1 ? [parts[1][1]] : [])
            let extra = b.count
            let clear = bits == 32 ? !solid : !b[0].allEqual
            let order = colors.map { $0 + 1 } + (clear ? [0] : []) + alphas.indices.map { extra + $0 - alphas.startIndex }
            for a in alphas { b.append(PSDChannels.plane(DocumentChannels.values(a, in: doc, package: renderer.package), bits: bits, plain: bits >= 16)) }
            return (PSDChannelBuilder.merged(order.map { b[$0] }, wide: large), order.count, clear)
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
