import CoreGraphics
import CoreImage
import Foundation
import ImageIO

/// File ▸ Open of a Photoshop document: its layers as a Photon document (the .psd is only read).
///
/// Pixel layers (text, smart objects and shapes with strokes included) become paint layers whose
/// pixels are embedded PNGs at the layer's bounds; groups come from 'lsct' sections; blend mode,
/// Opacity, Fill, visibility and clipping carry over; user masks become frozen raster masks,
/// vector masks `VectorMask`s; the adjustment kinds Photon has become real adjustment layers and
/// Solid Color fills fill layers (a solid shape without a stroke keeps its vector mask). Unknown
/// blocks are skipped; a CMYK file opens as a CMYK document with its inks as they are; a Grayscale file opens as a Grayscale document (its grey numbers converted
/// when its profile isn't one Photon has); a 16-bit file opens as a 16 Bits/Channel document with its pixels at 16 bits;
/// 32-bit channels come in as 8-bit. Files Photon can't take apart
/// (Lab, no layers) open as their merged image on a Background.
public enum PSDImport {
    public struct Result: Sendable {
        public var document: PhotonDocument
        /// What didn't come across exactly (skipped layers, effects, approximated blend modes…).
        public var warnings: [String]
    }

    public static func read(_ url: URL, into package: DocumentPackage) throws -> Result {
        let data: Data
        do { data = try Data(contentsOf: url, options: .mappedIfSafe) } catch {
            throw DocumentError.unreadable(url, error.localizedDescription)
        }
        return try read(data: data, into: package, fallbackURL: url)
    }

    public static func read(data: Data, into package: DocumentPackage, fallbackURL: URL? = nil) throws -> Result {
        var file: PSDFile
        do {
            file = try PSDFile.parse(data)
        } catch PSDError.unsupported(let why) {
            return try composite(of: data, url: fallbackURL, into: package, reason: why)
        }
        if [0, 2, 7].contains(file.colorMode), let r = try PSDSpecial.read(file, into: package) { return r }
        let duotone = file.colorMode == 8 && file.depth == 8 ? PSDDuotone.read(file.modeData) : nil
        if duotone != nil { file.colorMode = 1 }                       // its one channel is a Grayscale document's
        guard [1, 3, 4, 9].contains(file.colorMode), [1, 8, 16, 32].contains(file.depth), file.depth != 32 || [1, 3].contains(file.colorMode) else {
            return try composite(of: data, url: fallbackURL, into: package, reason: "only RGB, CMYK and greyscale documents keep their layers")
        }
        var b = Builder(file, package)
        try b.build()
        if b.top.isEmpty {
            if let layer = try b.compositeLayer() { b.top = [layer] }
            else { return try composite(of: data, url: fallbackURL, into: package, reason: "it has no layers") }
        }
        var doc = PhotonDocument(canvas: b.canvas, layers: b.top)
        doc.canvas.floatPreview = FloatPSD.preview(file)
        if let duotone { doc.canvas.special = .duotone(duotone) }
        if let gl = PSDEffects.globalLight(file) { doc.globalLightAngle = gl.angle; doc.globalLightAltitude = gl.altitude }
        doc.fileInfo = file.resource(PSDExport.xmpResource).flatMap(FileInfo.init(packet:)).flatMap { $0.isEmpty ? nil : $0 }
        if let g = file.resource(PSDExtras.guidesResource) { doc.guides = PSDExtras.guides(g) }
        PSDExtras.readPaths(file, into: &doc)
        if let s = PSDType.record(file)?.styles, !s.isEmpty { doc.typeStyles = s }
        if doc.allLayers.contains(where: { if case .text(let t) = $0.content { return t.psd != nil }; return false }),
           let e = file.globalBlocks.first(where: { $0.key == PSDType.engineKey }) { doc.psdText = try package.addAsset(data: e.data, pathExtension: "txt2") }
        do { doc.savedSelections = try PSDChannels.read(file, into: package) } catch { b.warnings.append("The alpha channels couldn't be read.") }
        if let n = file.globalBlocks.first(where: { $0.key == PSDNotes.blockKey }) { doc.notes = PSDNotes.notes(n.data) }      // PSDNotes.swift
        if let c = file.resource(PSDNotes.countsResource) { doc.counts = PSDNotes.counts(c) }
        if let s = file.resource(PSDSlices.resourceID) { doc.slices = PSDSlices.read(s, layers: b.layerIDs) }      // PSDSlices.swift
        if let c = file.resource(PSDLayerComps.resourceID) {
            let lost = PSDLayerComps.read(c, layers: b.compSettings, into: &doc)
            if lost > 0 { b.warnings.append("\(lost == 1 ? "A layer comp" : "\(lost) layer comps") came in without the appearance; what shows and where it is came in.") }
        }
        if let a = file.resource(PSDFrames.resourceID) { PSDFrames.read(a, layers: b.frameSettings, into: &doc) }
        return Result(document: doc, warnings: b.warnings)
    }

    /// A flattened open through ImageIO: the merged image as a locked Background pixel layer.
    static func composite(of data: Data, url: URL?, into package: DocumentPackage, reason: String) throws -> Result {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil), let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            throw PSDError.unsupported(reason)
        }
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        let ppi = (props?[kCGImagePropertyDPIWidth] as? NSNumber)?.doubleValue ?? 72
        let space = DocColorSpace.matching(cg.colorSpace) ?? .sRGB
        let canvas = DocCanvas(width: cg.width, height: cg.height, ppi: ppi, colorSpace: space, bitDepth: cg.bitsPerComponent >= 16 ? 16 : 8)
        let id = try package.addAsset(image: cg, format: canvas.pixelFormat)
        var l = DocLayer(.paint(PaintContent(width: cg.width, height: cg.height, transform: .centred(in: canvas), bitmapAssetID: id)),
                         name: DocumentFactory.backgroundName)
        DocumentFactory.lockAsBackground(&l)
        return Result(document: PhotonDocument(canvas: canvas, layers: [l]), warnings: ["Opened flattened: \(reason)."])
    }

    // MARK: -

    struct Builder {
        let file: PSDFile
        let package: DocumentPackage
        let canvas: DocCanvas
        /// Each layer's part in the file's layer comps (PSDLayerComps.swift).
        var compSettings: [UUID: [PSDDescriptor]] = [:]
        /// And in its animation's frames (PSDFrames.swift).
        var frameSettings: [UUID: [PSDDescriptor]] = [:]
        /// The layers by their 'lyid'.
        var layerIDs: [UInt32: UUID] = [:]
        let space: CGColorSpace
        /// A Grayscale file's numbers in the document's profile, when that isn't the file's.
        private var table: [UInt16]?
        var top: [DocLayer] = []
        var warnings: [String] = []
        private var skipped: [String] = []
        private var missingFonts: Set<String> = []
        private var withEffects: [String] = []
        private var approxBlend: Set<String> = []
        private var artboards = 0
        /// Layer effects read into styles (PSDEffects.swift): the file's patterns, and what didn't come across.
        private lazy var filePatterns: [PSDEffects.FilePattern] = PSDEffects.readPatterns(file.globalBlocks)
        private var embeddedPatterns: [String: PatternFill] = [:]
        private var effectNotes: [String: Set<String>] = [:]

        /// An artboard group's rectangle (canvas px), from its 'artb' descriptor.
        static func artboardRect(_ rec: PSDLayerRecord) -> CGRect? {
            guard let d = rec.block("artb") ?? rec.block("artd") ?? rec.block("abdd"),
                  let desc = try? PSDDescriptor.read(block: d), let r = desc.object("artboardRect"),
                  let t = r.number("Top "), let l = r.number("Left"), let b = r.number("Btom"), let g = r.number("Rght"),
                  g > l, b > t else { return nil }
            return CGRect(x: l, y: t, width: g - l, height: b - t)
        }

        init(_ file: PSDFile, _ package: DocumentPackage) {
            self.file = file; self.package = package
            var ppi = 72.0
            if let r = file.resource(0x03ED), r.count >= 16 {
                var c = PSDCursor(r)
                if let fixed = try? c.u32(), let unit = try? c.u16(), fixed > 0 {
                    ppi = Double(fixed) / 65536 * (unit == 2 ? 2.54 : 1)
                }
            }
            let icc = file.resource(0x040F), grey = file.colorMode == 1, cmyk = file.colorMode == 4
            let own = icc.flatMap(DocColorSpace.matching(icc:)).flatMap { $0.isGray == grey && $0.isCMYK == cmyk ? $0 : nil }
            let profile = file.colorMode == 9 ? .lab : own ?? (grey ? .workingGray : cmyk ? .workingCMYK : .sRGB)
            // a grey profile Photon hasn't got (Dot Gain 20%…): the numbers are converted, the look stays
            if grey, own == nil, file.depth != 32, let icc, let cs = CGColorSpace(iccData: icc as CFData) { table = profile.gray?.table(from: cs) }
            canvas = DocCanvas(width: file.width, height: file.height, ppi: ppi, colorSpace: profile, bitDepth: file.depth >= 16 ? file.depth : 8)
            if file.depth == 32 {
                space = file.colorMode == 3 ? FloatPSD.space(icc: icc, canvas: profile) : DocumentPixels.linearSRGB
            } else if file.colorMode == 3, let icc, let cs = CGColorSpace(iccData: icc as CFData), cs.model == .rgb {
                space = cs
            } else {
                space = canvas.colorSpace.cgSpace
            }
        }

        /// A colour in the file's numbers, as layers keep colours.
        private func color(_ c: RGB) -> RGB {
            var c = c
            if let table { let v = Double(table[Int((min(max(c.r, 0), 1) * 65535).rounded())]) / 65535; c = RGB(v, v, v) }
            return DocumentPixels.compositorColor(c, from: canvas.colorSpace)
        }

        private func colours<T: Codable>(_ v: T) -> T {
            canvas.colorSpace == .sRGB ? v : (try? DocumentColorProfile.recolour(v, color)) ?? v
        }

        /// A 32-bit file's fill as its pixels have it: the colour in its settings can't be brighter than white.
        private func lightFill(_ rec: PSDLayerRecord) throws -> RGB? {
            guard file.depth == 32, !rec.rect.isEmpty else { return nil }
            let v = try (0..<3).map { id in try rec.channel(file.colorMode == 1 ? 0 : id).flatMap { try file.decodeFloat($0, width: rec.rect.width, height: rec.rect.height).first } }
            guard let r = v[0], let g = v[1], let b = v[2], max(r, g, b) > 1 else { return nil }
            return DocumentPixels.compositorColor(light: RGB(Double(r), Double(g), Double(b)), from: canvas.colorSpace)
        }

        /// True when the ICC profile describes Display P3.
        static func isDisplayP3(_ icc: Data) -> Bool {
            let s = String(decoding: icc.prefix(2048), as: UTF8.self) + String(decoding: icc.prefix(2048).filter { $0 != 0 }, as: UTF8.self)
            return s.contains("Display P3")
        }

        var canvasRect: PSDFile.Rect { PSDFile.Rect(top: 0, left: 0, bottom: file.height, right: file.width) }

        mutating func build() throws {
            var stack: [[DocLayer]] = [[]]
            // linked layers (LayerLinks.swift): resources 1026 / 1072, one entry per record
            let links = PSDLinks.read(groups: file.resource(PSDLinks.groupsResource), enabled: file.resource(PSDLinks.enabledResource),
                                      records: file.layers.count)
            func linked(_ l: DocLayer, _ i: Int) -> DocLayer {
                var l = l
                if let s = PSDLayerComps.settings(file.layers[i]) { compSettings[l.id] = s }
                if let s = PSDFrames.settings(file.layers[i]) { frameSettings[l.id] = s }
                if let b = file.layers[i].blocks.first(where: { $0.key == "lyid" }) { var c = PSDCursor(b.data); if let n = try? c.u32() { layerIDs[n] = l.id } }
                l.link = links[i].link; l.linkDisabled = links[i].link != nil && !links[i].enabled
                return l
            }
            for (i, rec) in file.layers.enumerated() {
                switch rec.sectionType {
                case 3:
                    stack.append([])
                    continue
                case 1, 2:
                    let kids = stack.count > 1 ? stack.removeLast() : []
                    var g = GroupContent(children: kids)
                    let key = rec.sectionBlendKey ?? rec.blendKey
                    g.passThrough = key == "pass"
                    g.collapsed = rec.sectionType == 2
                    var l = DocLayer(.group(g), name: rec.displayName)
                    try common(rec, &l, content: nil)
                    effects(rec, &l)
                    if key != "pass" { l.blend = blend(key, rec.displayName) }
                    if let a = PSDArtboard.read(rec) {
                        // an artboard (PSDArtboards.swift): rectangle and background come across
                        l.artboard = colours(a)
                        artboards += 1
                    }
                    stack[stack.count - 1].append(linked(l, i))
                    continue
                default:
                    break
                }
                if let l = try layer(rec, bottom: i == 0) { stack[stack.count - 1].append(linked(l, i)) }
            }
            while stack.count > 1 { let kids = stack.removeLast(); stack[stack.count - 1].append(contentsOf: kids) }
            top = stack[0]
            // artboards are top-level in Photon, as in Photoshop: a nested one stays an ordinary group
            var nested = 0
            func unnest(_ ls: [DocLayer], top: Bool) -> [DocLayer] {
                ls.map { l in
                    var l = l
                    if !top, l.isArtboard { l.artboard = nil; nested += 1 }
                    if case .group(var g) = l.content { g.children = unnest(g.children, top: false); l.content = .group(g) }
                    return l
                }
            }
            top = unnest(top, top: true)
            if nested > 0 { artboards = -nested }
            if !skipped.isEmpty {
                warnings.append("Skipped \(skipped.count == 1 ? "a layer" : "\(skipped.count) layers") Photon can't read: \(skipped.joined(separator: ", ")).")
            }
            if !missingFonts.isEmpty {
                warnings.append("\(missingFonts.count == 1 ? "A font isn't" : "Fonts aren't") on this Mac: \(missingFonts.sorted().joined(separator: ", ")). The type looks as in Photoshop until you change it.")
            }
            if !withEffects.isEmpty {
                warnings.append("Layer effects aren't imported (\(withEffects.joined(separator: ", "))).")
            }
            for (note, names) in effectNotes.sorted(by: { $0.key < $1.key }) {
                warnings.append("Layer effects: \(note) (\(names.sorted().joined(separator: ", "))).")
            }
            if artboards < 0 {
                warnings.append("Artboards inside groups became ordinary groups (Photon's artboards are top-level).")
            }
            if !approxBlend.isEmpty {
                warnings.append("Unknown blend modes became Normal: \(approxBlend.sorted().joined(separator: ", ")).")
            }
        }

        mutating func blend(_ key: String, _ name: String) -> BlendMode {
            guard let (m, exact) = PSDBlend.mode(key) else { approxBlend.insert(name); return .normal }
            if !exact { approxBlend.insert(name) }
            return m
        }

        /// One non-group record as a layer (nil = skipped).
        /// A 'Ptrn' reference as a Photon pattern: Photon's built-ins, the library, else the
        /// file's own tile embedded in the document.
        mutating func effectPattern(name: String, id: String) -> PatternFill? {
            if id.hasPrefix("photon-builtin-"), let b = BuiltInPattern(rawValue: String(id.dropFirst("photon-builtin-".count))) { return PatternFill(b) }
            if let hit = embeddedPatterns[id] { return hit }
            if let fp = filePatterns.first(where: { $0.id == id }) ?? filePatterns.first(where: { $0.name == name && id.isEmpty }),
               let asset = try? package.addAsset(image: canvas.isGray ? grayTile(fp.image) : fp.image, format: .asGiven) {
                let p = PatternFill(patternID: id.isEmpty ? "psd-" + fp.name : id, name: fp.name, assetID: asset)
                embeddedPatterns[id] = p
                return p
            }
            if let lib = PatternLibrary.shared.find(id) ?? PatternLibrary.shared.find(name) { return lib }
            return nil
        }

        /// A Grayscale file's tile, its numbers the document's, as tiles are kept (sRGB).
        private func grayTile(_ cg: CGImage) -> CGImage {
            guard let g = canvas.colorSpace.gray else { return cg }
            return DocumentPixels.cgImage(g.decode(CIImage(cgImage: cg, options: [.colorSpace: NSNull()])), .legacy) ?? cg
        }

        /// The record's layer effects as styles (nil: none, or none readable).
        mutating func effects(_ rec: PSDLayerRecord, _ l: inout DocLayer) {
            let name = rec.displayName
            var me = self
            let read = PSDEffects.read(rec) { n, id in me.effectPattern(name: n, id: id) }
            self = me
            if let read {
                l.styles = colours(read.styles)
                for n in read.notes { effectNotes[n, default: []].insert(name) }
            } else if rec.block("lfx2") != nil || rec.block("lrFX") != nil || rec.block("lmfx") != nil || rec.block("lfxs") != nil {
                withEffects.append(name)
            }
        }

        mutating func layer(_ rec: PSDLayerRecord, bottom: Bool) throws -> DocLayer? {
            var l = try layerWithoutEffects(rec, bottom: bottom)
            if l != nil, !(l!.isBackground) { effects(rec, &l!) }
            return l
        }

        mutating func layerWithoutEffects(_ rec: PSDLayerRecord, bottom: Bool) throws -> DocLayer? {
            let name = rec.displayName
            if let d = rec.block(PSDColorLookup.key) {                          // Color Lookup (ColorLookup.swift)
                switch PSDColorLookup.read(d, into: package) {
                case .lookup(let p):
                    var l = DocLayer(.adjustment(.colorLookup(p)), name: name)
                    try common(rec, &l, content: nil)
                    return l
                case .unreadable(let why):
                    skipped.append("\(name) (\(why))")
                    return nil
                }
            }
            if let a = PSDAdjustments.adjustment(rec, ink: canvas.isCMYK) {
                var l = DocLayer(.adjustment((canvas.isGray ? a.fileChannel.singleChannel : a).recoloured(color)), name: name)
                try common(rec, &l, content: nil)
                return l
            }
            // Solid Color's numbers are the document's (DocumentPixels.compositorColor)
            if let p = PSDShape.paint(rec), var l = try shapeLayer(rec, colours(p.fill), colours(p.stroke), name: name) {
                // a shape layer: its fill and stroke through a plain vector mask
                if case .shape(let s) = l.content {
                    let b = s.transform.bounds(content: DocumentRenderer.shapeContentSize(s)).integral
                    try common(rec, &l, content: PSDFile.Rect(top: Int(b.minY), left: Int(b.minX), bottom: Int(b.maxY), right: Int(b.maxX)),
                               vectorMask: false)
                }
                return l
            }
            if let n = PSDAdjustments.solidColor(rec), !hasStroke(rec) {
                var l = DocLayer(.fill(FillContent(.solid(try lightFill(rec) ?? color(n)))), name: name)
                try common(rec, &l, content: nil)
                return l
            }
            if rec.rect.isEmpty, rec.blocks.contains(where: { PSDAdjustments.unreadable.contains($0.key) }) {
                skipped.append(name)
                return nil
            }
            if let t = try typeLayer(rec) {                                      // PSDType.swift
                var l = DocLayer(.text(t), name: name)
                try common(rec, &l, content: nil)                                // its masks on the canvas…
                let d = PhotonDocument(canvas: canvas)
                if l.mask != nil {
                    l.mask?.linked = false
                    try DocumentMaskOps.setMaskLinked(true, layer: &l, in: d, package: package)      // …then in the text's own space
                }
                if l.vectorMask?.linked == true {
                    l.vectorMask?.linked = false
                    try DocumentMaskOps.setVectorMaskLinked(true, layer: &l, in: d)
                }
                return l
            }
            let isBackground = bottom && rec.channel(-1) == nil && !rec.rect.isEmpty
            var l = try pixelLayer(rec, name: name)
            try common(rec, &l, content: rec.rect.isEmpty ? nil : rec.rect, vectorMask: !hasStroke(rec))
            if isBackground {
                DocumentFactory.lockAsBackground(&l)
                if l.name.isEmpty { l.name = DocumentFactory.backgroundName }
            }
            return l
        }

        private lazy var typeRecord: PSDType.Record? = PSDType.record(file)
        private lazy var typeFrames: EngineValue? = file.globalBlocks.first { $0.key == PSDType.engineKey }.flatMap { EngineValue.parse($0.data) }

        /// Type: Photon's own as it was saved, or Photoshop's, shown with its pixels until it's changed.
        mutating func typeLayer(_ rec: PSDLayerRecord) throws -> TextContent? {
            guard !rec.rect.isEmpty else { return nil }
            if let own = typeRecord?.layers, !own.isEmpty, let sum = PSDType.sum(rec, file) {
                let rect = PSDType.rect(rec.rect), same = own.filter { $0.rect == rect && $0.sum == sum }
                if var t = (same.first { $0.name == rec.displayName } ?? same.first)?.text { t.psd = nil; return t }
            }
            guard let d = rec.block(PSDType.key), let b = try? PSDType.read(d), let raw = PSDType.content(b, ppi: canvas.ppi, frames: typeFrames),
                  let shown = try pixels(rec) else { return nil }
            var t = colours(raw)
            let r = rec.rect
            if let p = t.canvasPath {                           // read by names nobody documents: only if it is where the letters are
                let far = (t.runs.map(\.size).max() ?? 0) * canvas.ppi / 72 * 3
                guard p.bounds.insetBy(dx: -far, dy: -far).intersects(CGRect(x: r.left, y: r.top, width: r.width, height: r.height)) else { return nil }
            }
            t.psd = PSDTypeSource(asset: shown, x: Double(r.left), y: Double(r.top), width: r.width, height: r.height,
                                  transform: t.transform, digest: "", block: try package.addAsset(data: d, pathExtension: "tysh"))
            let digest = t.psdDigest
            t.psd?.digest = digest
            for f in Set(t.runs.map(\.font)) where !PSDType.hasFont(f) { missingFonts.insert(f) }
            return t
        }

        /// A layer whose vector mask is plain (on, not inverted, no feather or density) as a Photon
        /// shape layer with that outline, shown with Photoshop's pixels until it's changed; nil otherwise.
        mutating func shapeLayer(_ rec: PSDLayerRecord, _ fill: FillContent?, _ stroke: ShapeStroke?, name: String) throws -> DocLayer? {
            guard let d = rec.block("vmsk") ?? rec.block(PSDShape.pathKey), d.count > 8 else { return nil }
            var cur = PSDCursor(d)
            _ = try? cur.u32()
            guard let flags = try? cur.u32(), flags & 5 == 0, rec.mask?.vectorFeather == nil, rec.mask?.vectorDensity == nil else { return nil }
            let path = PSDVectorPath.read(d.subdata(in: (d.startIndex + 8)..<d.endIndex), width: file.width, height: file.height)
            let b = path.bounds
            guard !path.isEmpty, b.width >= 0.5, b.height >= 0.5 else { return nil }
            let local = path.applying(CGAffineTransform(translationX: -b.minX, y: -b.minY))
            var shape = ShapeContent(path: local, fill: fill, stroke: stroke, transform: LayerTransform(x: Double(b.midX), y: Double(b.midY)))
            if let (live, box) = PSDShape.live(rec, path: path) {
                shape.live = live; shape.path = ShapeGeometry.path(for: live)
                shape.transform = LayerTransform(x: Double(box.midX), y: Double(box.midY))
            }
            let r = rec.rect
            if !r.isEmpty, let shown = try pixels(rec) {
                shape.psd = PSDShapeSource(asset: shown, x: Double(r.left), y: Double(r.top),
                                           width: r.width, height: r.height, transform: shape.transform, digest: shape.psdDigest)
            }
            return DocLayer(.shape(shape), name: name)
        }

        /// A shape layer with a visible stroke: its pixels hold the stroke, so it comes in as pixels.
        func hasStroke(_ rec: PSDLayerRecord) -> Bool {
            guard let d = rec.block("vstk"), let desc = try? PSDDescriptor.read(block: d) else { return false }
            return desc.bool("strokeEnabled") ?? false
        }

        /// The layer's own pixels as an embedded PNG on a paint layer at its bounds.
        mutating func pixelLayer(_ rec: PSDLayerRecord, name: String) throws -> DocLayer {
            let r = rec.rect
            let cw = canvas.width, ch = canvas.height
            guard !r.isEmpty, let id = try pixels(rec) else {
                return DocLayer(.paint(PaintContent(width: cw, height: ch, transform: .centred(in: canvas))), name: name)
            }
            let t = LayerTransform(x: Double(r.left) + Double(r.width) / 2, y: Double(r.top) + Double(r.height) / 2)
            return DocLayer(.paint(PaintContent(width: r.width, height: r.height, transform: t, bitmapAssetID: id)), name: name)
        }

        /// The record's pixels, stored.
        private func pixels(_ rec: PSDLayerRecord) throws -> String? {
            guard canvas.hasPlanes else { return try image(rec).map { try package.addAsset(image: $0, format: canvas.pixelFormat) } }
            let w = rec.rect.width, h = rec.rect.height
            func plane(_ id: Int) throws -> [UInt16]? { try rec.channel(id).map { try file.decode16($0, width: w, height: h) } }
            guard let c = try plane(0) else { return nil }
            return try inks(w, h, [c] + (1..<(canvas.isLab ? 3 : 4)).map { try plane($0) ?? [UInt16](repeating: canvas.isLab ? 32896 : 65535, count: w * h) }, try plane(-1))
        }

        /// A CMYK file's channels (all the ink is 0) or a Lab one's as a stored bitmap, untouched by any profile.
        private func inks(_ w: Int, _ h: Int, _ p: [[UInt16]], _ alpha: [UInt16]?) throws -> String? {
            guard p.count >= (canvas.isLab ? 3 : 4), p.allSatisfy({ $0.count >= w * h }), alpha.map({ $0.count >= w * h }) ?? true else { return nil }
            let b = InkBitmap.make(w, h, bits: canvas.bitDepth, ink: { i, c in 65535 - Int(p[c][i]) }, alpha: alpha.map { a in { Int(a[$0]) } }, lab: canvas.isLab)
            return try b.map(package.addAsset(ink:))
        }

        /// A grey plane in the document's profile (see `table`).
        private func converted(_ p: [UInt16]) -> [UInt16] { table.map { t in p.map { t[Int($0)] } } ?? p }
        private func converted(_ p: [UInt8]) -> [UInt8] {
            guard let table else { return p }
            let t = (0..<256).map { UInt8((Double(table[$0 * 257]) / 257).rounded()) }
            return p.map { t[Int($0)] }
        }

        /// The record's colour and transparency channels as an RGBA image (straight alpha).
        func image(_ rec: PSDLayerRecord) throws -> CGImage? {
            let w = rec.rect.width, h = rec.rect.height
            let grey = file.colorMode == 1
            if file.depth == 32 {
                func plane(_ id: Int) throws -> [Float]? { try rec.channel(id).map { try file.decodeFloat($0, width: w, height: h) } }
                guard let r = try plane(0) else { return nil }
                return FloatPSD.image(w, h, r, grey ? r : (try plane(1) ?? r), grey ? r : (try plane(2) ?? r), try plane(-1), space: space)
            }
            if file.depth == 16 {
                func plane(_ id: Int) throws -> [UInt16]? { try rec.channel(id).map { try file.decode16($0, width: w, height: h) } }
                guard let r = try plane(0).map(converted) else { return nil }
                let g = grey ? r : (try plane(1) ?? r), b = grey ? r : (try plane(2) ?? r)
                return Self.rgba16(w, h, r, g, b, try plane(-1), space: grey ? canvas.colorSpace.cgSpace : space)
            }
            func plane(_ id: Int) throws -> [UInt8]? { try rec.channel(id).map { try file.decode($0, width: w, height: h) } }
            guard let r = try plane(0).map(converted) else { return nil }
            let g = grey ? r : (try plane(1) ?? r), b = grey ? r : (try plane(2) ?? r)
            let a = try plane(-1)
            return Self.rgba(w, h, r, g, b, a, space: grey ? canvas.colorSpace.cgSpace : space)
        }

        /// A 16-bit RGBA image (alpha not premultiplied) from 16-bit planes.
        static func rgba16(_ w: Int, _ h: Int, _ r: [UInt16], _ g: [UInt16], _ b: [UInt16], _ a: [UInt16]?, space: CGColorSpace) -> CGImage? {
            let n = w * h
            guard r.count >= n, g.count >= n, b.count >= n else { return nil }
            var px = [UInt16](repeating: 65535, count: n * 4)
            px.withUnsafeMutableBufferPointer { o in
                var i = 0
                while i < n {
                    o[i &* 4] = r[i]; o[i &* 4 &+ 1] = g[i]; o[i &* 4 &+ 2] = b[i]
                    if let a, a.count >= n { o[i &* 4 &+ 3] = a[i] }
                    i &+= 1
                }
            }
            let data = px.withUnsafeBufferPointer { Data(buffer: $0) }
            guard let provider = CGDataProvider(data: data as CFData) else { return nil }
            let info = (a == nil ? CGImageAlphaInfo.noneSkipLast : .last).rawValue | CGBitmapInfo.byteOrder16Little.rawValue
            return CGImage(width: w, height: h, bitsPerComponent: 16, bitsPerPixel: 64, bytesPerRow: w * 8, space: space,
                           bitmapInfo: CGBitmapInfo(rawValue: info), provider: provider, decode: nil,
                           shouldInterpolate: true, intent: .defaultIntent)
        }

        static func rgba(_ w: Int, _ h: Int, _ r: [UInt8], _ g: [UInt8], _ b: [UInt8], _ a: [UInt8]?, space: CGColorSpace) -> CGImage? {
            let n = w * h
            guard r.count >= n, g.count >= n, b.count >= n else { return nil }
            var px = [UInt8](repeating: 255, count: n * 4)
            // while loops over raw pointers: fast in debug builds too
            px.withUnsafeMutableBufferPointer { ob in
                let o = ob.baseAddress!
                func put(_ src: [UInt8], _ k: Int) {
                    src.withUnsafeBufferPointer { sb in
                        let s = sb.baseAddress!
                        var i = 0
                        while i < n { o[i &* 4 &+ k] = s[i]; i &+= 1 }
                    }
                }
                put(r, 0); put(g, 1); put(b, 2)
                if let a, a.count >= n { put(a, 3) }
            }
            guard let provider = CGDataProvider(data: Data(px) as CFData) else { return nil }
            let info: CGImageAlphaInfo = a == nil ? .noneSkipLast : .last
            return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: space,
                           bitmapInfo: CGBitmapInfo(rawValue: info.rawValue), provider: provider, decode: nil,
                           shouldInterpolate: true, intent: .defaultIntent)
        }

        /// Name-independent fields every kind shares, and the masks. `content` is the canvas rect a
        /// pixel layer's content covers (nil: the canvas, as for adjustments, fills and groups).
        mutating func common(_ rec: PSDLayerRecord, _ l: inout DocLayer, content: PSDFile.Rect?, vectorMask: Bool = true) throws {
            if !l.isGroup { l.blend = blend(rec.blendKey, rec.displayName) }
            l.opacity = Double(rec.opacity) / 255
            if let f = rec.block("iOpa"), let v = f.first { l.fill = Double(v) / 255 }
            l.visible = !rec.hidden
            l.clipped = rec.clipping != 0
            l.blendIf = PSDBlending.blendIf(rec.blendingRanges, gray: canvas.isGray, ink: canvas.isCMYK)           // Blend If
            l.advancedBlending = PSDBlending.read(rec)                    // knockout, channels, the checkboxes
            PSDExtras.read(rec, into: &l)                                 // locks, colour label
            let region = content ?? canvasRect
            if let m = try layerMask(rec, region: region) { l.mask = m }
            if vectorMask, let d = rec.block("vmsk") ?? rec.block("vsms"), d.count >= 8 {
                var c = PSDCursor(d)
                _ = try? c.u32()
                let flags = (try? c.u32()) ?? 0
                var path = PSDVectorPath.read(d.subdata(in: (d.startIndex + 8)..<d.endIndex), width: file.width, height: file.height)
                let linked = flags & 2 == 0
                if linked { path = path.applying(CGAffineTransform(translationX: CGFloat(-region.left), y: CGFloat(-region.top))) }
                if !path.isEmpty {
                    var vm = VectorMask(path: path)
                    vm.invert = flags & 1 != 0
                    vm.enabled = flags & 4 == 0
                    vm.linked = linked
                    if let d = rec.mask?.vectorDensity { vm.density = d }
                    if let f = rec.mask?.vectorFeather { vm.feather = f }
                    l.vectorMask = vm
                }
            }
        }

        /// The user mask as a frozen raster mask over `region` (the content box it is linked to).
        func layerMask(_ rec: PSDLayerRecord, region: PSDFile.Rect) throws -> LayerMask? {
            guard let md = rec.mask else { return nil }
            let ch: PSDFile.Channel, rect: PSDFile.Rect, def: UInt8, flags: UInt8
            if let real = rec.channel(-3), let rr = md.realRect {
                ch = real; rect = rr; def = md.realDefaultColor ?? 0; flags = md.realFlags ?? 0
            } else if let user = rec.channel(-2) {
                ch = user; rect = md.rect; def = md.defaultColor; flags = md.flags
            } else {
                return nil
            }
            let deep = file.depth >= 16                    // a 16-bit file's masks have 16 bits
            let w = region.width, h = region.height
            guard w > 0, h > 0 else { return nil }
            func laid<T>(_ plane: [T], _ def: T) -> [T] {
                var grey = [T](repeating: def, count: w * h)
                let x0 = max(rect.left, region.left), x1 = min(rect.right, region.right)
                let y0 = max(rect.top, region.top), y1 = min(rect.bottom, region.bottom)
                guard !rect.isEmpty, x0 < x1, y0 < y1 else { return grey }
                for y in y0..<y1 {
                    let src = (y - rect.top) * rect.width + (x0 - rect.left)
                    let dst = (y - region.top) * w + (x0 - region.left)
                    grey.replaceSubrange(dst..<(dst + x1 - x0), with: plane[src..<(src + x1 - x0)])
                }
                return grey
            }
            let grey = deep ? SelectionBitmap(width: w, height: h, deep: laid(rect.isEmpty ? [] : try file.decode16(ch, width: rect.width, height: rect.height), UInt16(def) * 257))
                : SelectionBitmap(width: w, height: h, pixels: laid(rect.isEmpty ? [] : try file.decode(ch, width: rect.width, height: rect.height), def))
            var lm: LayerMask
            if grey.uniform == 1 {
                lm = LayerMask(Mask())
            } else if grey.uniform == 0 {
                lm = LayerMask(Mask(base: 0))
            } else {
                guard let cg = grey.cgImage else { return nil }
                let id = try package.addMask(cg)
                lm = LayerMask(Mask(base: 0, items: [MaskItem(.add, .raster(id: id))]))
            }
            lm.enabled = flags & 0x02 == 0
            if let d = md.userDensity { lm.mask.density = d }
            if let f = md.userFeather { lm.feather = f }
            return lm
        }

        /// The merged image as a Background, for files whose layers say nothing.
        func compositeLayer() throws -> DocLayer? {
            if canvas.hasPlanes {
                guard let planes = try file.decodeComposite16(), planes.count >= file.colorCount,
                      let id = try inks(file.width, file.height, Array(planes.prefix(file.colorCount)), nil) else { return nil }
                return background(id)
            }
            let grey = file.colorMode == 1
            let cg: CGImage?
            if file.depth == 32 {
                guard let p = try file.decodeCompositeFloat(), !p.isEmpty else { return nil }
                cg = FloatPSD.image(file.width, file.height, p[0], grey ? p[0] : p[min(1, p.count - 1)], grey ? p[0] : p[min(2, p.count - 1)], nil, space: space)
            } else if file.depth == 16 {
                guard let planes = try file.decodeComposite16(), !planes.isEmpty else { return nil }
                let r = converted(planes[0]), g = grey ? r : planes[min(1, planes.count - 1)], b = grey ? r : planes[min(2, planes.count - 1)]
                cg = Self.rgba16(file.width, file.height, r, g, b, nil, space: grey ? canvas.colorSpace.cgSpace : space)
            } else {
                guard let planes = try file.decodeComposite(), !planes.isEmpty else { return nil }
                let r = converted(planes[0]), g = grey ? r : planes[min(1, planes.count - 1)], b = grey ? r : planes[min(2, planes.count - 1)]
                cg = Self.rgba(file.width, file.height, r, g, b, nil, space: grey ? canvas.colorSpace.cgSpace : space)
            }
            guard let cg else { return nil }
            return background(try package.addAsset(image: cg, format: canvas.pixelFormat))
        }

        private func background(_ id: String) -> DocLayer {
            var l = DocLayer(.paint(PaintContent(width: file.width, height: file.height, transform: .centred(in: canvas), bitmapAssetID: id)),
                             name: DocumentFactory.backgroundName)
            DocumentFactory.lockAsBackground(&l)
            return l
        }
    }
}
