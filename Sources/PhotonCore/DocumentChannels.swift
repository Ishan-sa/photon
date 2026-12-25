import CoreGraphics
import CoreImage
import Foundation

// The Channels panel's side of a document. An alpha channel is a saved selection
// (`PhotonDocument.savedSelections`): one store for Select ▸ Save / Load Selection, Calculations,
// Apply Image, the panel and PSD files. Its mask is the selection it holds (white = selected); what
// the panel and the canvas show, and what the tools paint on, is that mask as Channel Options has
// it: black where the colour goes, so the other way round for Color Indicates: Selected Areas.
//
// Everything that changes a channel's pixels reads it as a grey picture the size of the canvas,
// changes that (through the selection, when there is one) and stores the result as one bitmap.

/// Photoshop's Channel Options.
public struct AlphaOptions: Codable, Equatable, Hashable, Sendable {
    public enum Indicates: String, Codable, Sendable, CaseIterable {
        case masked, selected, spot
        public var label: String { self == .masked ? "Masked Areas" : self == .selected ? "Selected Areas" : "Spot Color" }
    }
    /// The overlay's colour and opacity (0…1); a spot channel's ink and Solidity (SpotChannels.swift).
    public var color = RGB(1, 0, 0)
    public var opacity = 0.5
    /// Color Indicates.
    public var indicates = Indicates.masked

    public init(color: RGB = RGB(1, 0, 0), opacity: Double = 0.5, indicates: Indicates = .masked) {
        self.color = color; self.opacity = min(max(opacity, 0), 1); self.indicates = indicates
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(color: ((try? c.decodeIfPresent(RGB.self, forKey: .color)) ?? nil) ?? RGB(1, 0, 0),
                  opacity: ((try? c.decodeIfPresent(Double.self, forKey: .opacity)) ?? nil) ?? 0.5,
                  indicates: ((try? c.decodeIfPresent(Indicates.self, forKey: .indicates)) ?? nil) ?? .masked)
    }
}

extension NamedSelection {
    /// Its Channel Options, Photoshop's defaults when none were set.
    public var shown: AlphaOptions {
        get { options ?? AlphaOptions() }
        set { options = newValue == AlphaOptions() ? nil : newValue }
    }
}

extension PhotonDocument {
    /// An alpha channel by id.
    public func alpha(_ id: UUID) -> NamedSelection? { savedSelections.first { $0.id == id } }
}

public enum ChannelError: Error, LocalizedError, Equatable {
    case missing, last, failed(String)
    public var errorDescription: String? {
        switch self {
        case .missing: "That channel isn't in the document any more."
        case .last: "A document keeps its colour channels."
        case .failed(let s): s
        }
    }
}

public enum DocumentChannels {
    // MARK: The list

    /// New Channel: all black (nothing selected), named Alpha 1, Alpha 2… unless named.
    @discardableResult
    public static func new(name: String? = nil, options: AlphaOptions = AlphaOptions(), in doc: inout PhotonDocument) -> UUID {
        add(Mask(base: 0), name: name, options: options, in: &doc)
    }

    /// Save selection as channel, and every other channel made from a selection.
    @discardableResult
    public static func add(_ mask: Mask, name: String? = nil, options: AlphaOptions = AlphaOptions(), in doc: inout PhotonDocument) -> UUID {
        var s = NamedSelection(name: title(name) ?? Calculations.channelName(in: doc), mask: mask)
        s.shown = options
        doc.savedSelections.append(s)
        return s.id
    }

    /// A typed name without spaces around it; nil when that leaves nothing.
    static func title(_ s: String?) -> String? {
        guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        return String(t.prefix(255))
    }

    /// The name Duplicate Channel offers: "Alpha 1 copy", "Alpha 1 copy 2"…
    public static func copyName(of name: String, in doc: PhotonDocument) -> String {
        let taken = Set(doc.savedSelections.map(\.name))
        return (1...).lazy.map { $0 == 1 ? "\(name) copy" : "\(name) copy \($0)" }.first { !taken.contains($0) }!
    }

    /// Duplicate Channel: an alpha channel, right after itself.
    @discardableResult
    public static func duplicate(_ id: UUID, name: String? = nil, invert: Bool = false, in doc: inout PhotonDocument) -> UUID? {
        guard let i = doc.savedSelections.firstIndex(where: { $0.id == id }) else { return nil }
        let s = doc.savedSelections[i]
        let new = NamedSelection(name: title(name) ?? copyName(of: s.name, in: doc), mask: invert ? DocumentSelection.inverse(s.mask) : s.mask, options: s.options)
        doc.savedSelections.insert(new, at: i + 1)
        return new.id
    }

    public static func delete(_ ids: Set<UUID>, in doc: inout PhotonDocument) { doc.savedSelections.removeAll { ids.contains($0.id) } }

    public static func rename(_ id: UUID, to name: String, in doc: inout PhotonDocument) {
        guard let i = doc.savedSelections.firstIndex(where: { $0.id == id }), let t = title(name) else { return }
        doc.savedSelections[i].name = t
    }

    /// Channel Options. Color Indicates turns what is shown round; the selection it holds stays.
    public static func setOptions(_ id: UUID, _ o: AlphaOptions, in doc: inout PhotonDocument) {
        guard let i = doc.savedSelections.firstIndex(where: { $0.id == id }) else { return }
        doc.savedSelections[i].shown = o
    }

    /// Moves a channel to `index` among the alpha channels (as they will be numbered).
    public static func move(_ id: UUID, to index: Int, in doc: inout PhotonDocument) {
        guard let i = doc.savedSelections.firstIndex(where: { $0.id == id }) else { return }
        let s = doc.savedSelections.remove(at: i)
        doc.savedSelections.insert(s, at: min(max(index, 0), doc.savedSelections.count))
    }

    // MARK: Pictures

    /// An alpha channel as it is shown (black where its colour goes), grey, `width` × `height`.
    public static func picture(_ s: NamedSelection, width: Int, height: Int, package: DocumentPackage) -> CIImage {
        let m = DocumentSelection.image(s.mask, width: width, height: height, rasters: DocumentSelection.rasters(package))
        return s.shown.showsHeldBlack ? ApplyImage.inverted(m) : m
    }

    /// The same at the canvas's size, as values.
    public static func values(_ s: NamedSelection, in doc: PhotonDocument, package: DocumentPackage) -> SelectionBitmap {
        SelectionBitmap(picture(s, width: doc.canvas.width, height: doc.canvas.height, package: package), width: doc.canvas.width, height: doc.canvas.height,
                        deep: doc.canvas.deepMasks)
    }

    /// The coloured overlay an alpha channel is over the picture: its colour where it's black.
    public static func overlay(_ shown: CIImage, _ o: AlphaOptions) -> CIImage {
        shown.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputBVector": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputAVector": CIVector(x: -o.opacity, y: 0, z: 0, w: 0),
            "inputBiasVector": CIVector(x: o.color.r, y: o.color.g, z: o.color.b, w: o.opacity),
        ])
    }

    /// The document (`linear`, as rendered) with only some of its colour channels showing: one is
    /// grey, white where the document is empty; two keep their colours; none is white, for the
    /// alpha channels that lie over it.
    public static func shown(_ channels: ColorChannels, of linear: CIImage, in doc: PhotonDocument) -> CIImage {
        guard channels != .all else { return linear }
        let ext = linear.extent, white = CIImage(color: .white).cropped(to: ext)
        if channels.isEmpty { return white }
        guard !doc.canvas.isGray else { return linear }
        if let p = doc.canvas.colorSpace.ink {
            return plates(channels, linear.ink(as: p), ext)
        }
        let n = DocumentNumbers(doc), i = n.encode(linear)
        if channels.count == 1 {
            let v = channels.vector
            return n.decode(ApplyImage.pick(i, CIVector(x: v.x, y: v.y, z: v.z, w: 0)).composited(over: white).cropped(to: ext))
        }
        let v = channels.vector
        return n.decode(i.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: v.x, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: v.y, z: 0, w: 0), "inputBVector": CIVector(x: 0, y: 0, z: v.z, w: 0),
        ]))
    }

    /// `shown` for a picture's inks: one plate is a grey, more keep their colours.
    static func plates(_ channels: ColorChannels, _ i: InkPicture, _ ext: CGRect) -> CIImage {
        let p = i.profile, on = channels.inks, white = CIImage(color: .white).cropped(to: ext)
        if channels.count == 1, channels != .withoutBlack {
            let one = channels == .black ? ApplyImage.pick(i.k, CIVector(x: 1, y: 0, z: 0, w: 0))
                : ApplyImage.pick(i.cmy, CIVector(x: channels.vector.x, y: channels.vector.y, z: channels.vector.z, w: 0))
            return DocKernels.decode(one.composited(over: white).cropped(to: ext))
        }
        if p.isLab {                                         // the others are neutral, and Lightness a middle grey
            let k = LabKernels.color("labKeep").apply(extent: ext, arguments: [i.cmy, channels.vector]) ?? i.cmy
            return p.look(cmy: k, k: k)
        }
        // the others hold no ink: their numbers are the paper's
        func kept(_ j: CIImage, _ a: Bool, _ b: Bool, _ c: Bool) -> CIImage {
            InkMixKernels.color("inkKeep").apply(extent: ext, arguments: [j, CIVector(x: a ? 1 : 0, y: b ? 1 : 0, z: c ? 1 : 0)]) ?? j
        }
        return p.look(cmy: kept(i.cmy, on.c, on.m, on.y), k: kept(i.k, on.k, on.k, on.k))
    }

    /// A channel of the whole picture as grey values: `.rgb` is its brightness (Gray in a Grayscale
    /// document), empty parts are white, as the channels show them.
    public static func values(_ c: ApplyImage.Channel, in doc: PhotonDocument, renderer: DocumentRenderer) throws -> SelectionBitmap {
        var k = Calculations()
        k.source1 = ApplyImage.Picture(channel: c); k.source2 = k.source1
        k.blending = .mode(.normal)
        let o = ApplyImage.Origin(doc, renderer)
        return k.values(try k.inputs(o, o), deep: doc.canvas.deepMasks)
    }

    /// Load channel as selection, for any channel: its white is selected.
    public static func selection(_ c: ApplyImage.Channel, in doc: PhotonDocument, renderer: DocumentRenderer) throws -> Mask {
        if case .saved(let id) = c {
            guard let s = doc.alpha(id) else { throw ChannelError.missing }
            return s.mask
        }
        return try mask(try values(c, in: doc, renderer: renderer), into: renderer.package)
    }

    /// Values as a stored mask: plain black and white need no picture.
    public static func mask(_ v: SelectionBitmap, into package: DocumentPackage) throws -> Mask {
        if let f = v.uniform, f == 0 || f == 1 { return Mask(base: f) }
        return Mask(base: 0, items: [MaskItem(.add, .raster(id: try DocumentSelection.freeze(v, into: package)))])
    }

    // MARK: Changing a channel's pixels

    /// Puts `v` (the channel as shown, the canvas's size) in place of an alpha channel's pixels:
    /// through `selection` when there is one, all of it when there isn't.
    public static func set(_ id: UUID, to v: SelectionBitmap, selection: Mask? = nil, in doc: inout PhotonDocument, package: DocumentPackage) throws {
        guard let i = doc.savedSelections.firstIndex(where: { $0.id == id }) else { throw ChannelError.missing }
        var out = v
        if let selection {
            let w = doc.canvas.width, h = doc.canvas.height
            let old = values(doc.savedSelections[i], in: doc, package: package)
            let m = DocumentSelection.bitmap(selection, width: w, height: h, rasters: DocumentSelection.rasters(package), deep: doc.canvas.deepMasks)
            guard old.pixels.count == v.pixels.count, m.pixels.count == v.pixels.count else { throw ChannelError.failed("The channel and the canvas aren't the same size.") }
            out = v.laid(over: old, by: m)
        }
        if doc.savedSelections[i].shown.showsHeldBlack { out = out.inverted }
        doc.savedSelections[i].mask = try mask(out, into: package)
    }

    /// Strokes, fills and gradients on an alpha channel, drawn as on a pixel layer that is it
    /// (`PaintRaster`), in greys. Their areas and clips are on the canvas.
    public static func paint(_ items: [PaintItem], on id: UUID, in doc: inout PhotonDocument, package: DocumentPackage) throws {
        guard let s = doc.alpha(id) else { throw ChannelError.missing }
        try set(id, to: painted(items, on: values(s, in: doc, package: package), package: package), in: &doc, package: package)
    }

    /// `v` with items painted on it (at any size: items are normalised to it).
    public static func painted(_ items: [PaintItem], on v: SelectionBitmap, package: DocumentPackage, source: ((String) -> CGImage?)? = nil) throws -> SelectionBitmap {
        let w = v.width, h = v.height, rows = touchedRows(items, w: w, h: h)
        guard !rows.isEmpty else { return v }
        if let deep = v.deep { return try painted(items, onDeep: deep, w: w, h: h, rows: rows, package: package, source: source) }
        guard let ctx = LayerRaster.rgbaContext(w, h), let data = ctx.data?.assumingMemoryBound(to: UInt8.self) else { throw ChannelError.failed("Couldn't paint the channel.") }
        nonisolated(unsafe) let base = data
        let row = ctx.bytesPerRow
        v.pixels.withUnsafeBufferPointer { b in
            nonisolated(unsafe) let from = b
            eachRow(rows) { y in
                for x in 0..<w { let p = base + y * row + x * 4, g = from[y * w + x]; p[0] = g; p[1] = g; p[2] = g; p[3] = 255 }
            }
        }
        let rasters = DocumentSelection.rasters(package)
        PaintRaster.draw(items.map(greyed), in: ctx, w: w, h: h, pattern: { PatternTiles.tile($0, assets: package.assetsDirectory) },
                         source: source ?? { DocumentPixels.read(package.assetURL($0)) }) { m in
            DocumentSelection.bitmap(m, width: w, height: h, rasters: rasters).cgImage
        }
        var out = v
        out.pixels.withUnsafeMutableBufferPointer { b in
            nonisolated(unsafe) let to = b
            eachRow(rows) { y in
                for x in 0..<w {
                    let p = base + y * row + x * 4
                    // a pattern may have colours
                    to[y * w + x] = p[0] == p[1] && p[1] == p[2] ? p[0]
                        : UInt8(min(max(DocumentMasks.grey(RGB(Double(p[0]), Double(p[1]), Double(p[2]))), 0), 255).rounded())
                }
            }
        }
        return out
    }

    /// The same with 16-bit values, in half floats. What nothing was painted on stays exactly as it is.
    private static func painted(_ items: [PaintItem], onDeep v: [UInt16], w: Int, h: Int, rows: Range<Int>, package: DocumentPackage, source: ((String) -> CGImage?)?) throws -> SelectionBitmap {
        guard let ctx = LayerRaster.rgbaContext(w, h, wide: true), let data = ctx.data else { throw ChannelError.failed("Couldn't paint the channel.") }
        nonisolated(unsafe) let base = data
        let row = ctx.bytesPerRow
        fillDeep(v, w: w, rows: rows, into: base, row: row)
        let rasters = DocumentSelection.rasters(package)
        PaintRaster.draw(items.map(greyed), in: ctx, w: w, h: h, pattern: { PatternTiles.tile($0, assets: package.assetsDirectory) },
                         source: source ?? { DocumentPixels.read(package.assetURL($0)) }) { m in
            DocumentSelection.bitmap(m, width: w, height: h, rasters: rasters, deep: true).cgImage
        }
        var out = v
        out.withUnsafeMutableBufferPointer { b in
            nonisolated(unsafe) let to = b
            eachRow(rows) { y in
                let p = (base + y * row).assumingMemoryBound(to: Float16.self)
                for x in 0..<w {
                    let r = p[x * 4], g = p[x * 4 + 1], c = p[x * 4 + 2]
                    if r == g, g == c {
                        if r == Float16(Float(to[y * w + x]) / 65535) { continue }
                        to[y * w + x] = UInt16((min(max(Float(r), 0), 1) * 65535).rounded())
                    } else {
                        to[y * w + x] = UInt16((min(max(DocumentMasks.grey(RGB(Double(r), Double(g), Double(c))), 0), 1) * 65535).rounded())
                    }
                }
            }
        }
        return SelectionBitmap(width: w, height: h, deep: out)
    }

    private static func fillDeep(_ v: [UInt16], w: Int, rows: Range<Int>, into base: UnsafeMutableRawPointer, row: Int) {
        nonisolated(unsafe) let base = base
        v.withUnsafeBufferPointer { b in
            nonisolated(unsafe) let from = b
            eachRow(rows) { y in
                let p = (base + y * row).assumingMemoryBound(to: Float16.self)
                for x in 0..<w { let g = Float16(Float(from[y * w + x]) / 65535); p[x * 4] = g; p[x * 4 + 1] = g; p[x * 4 + 2] = g; p[x * 4 + 3] = 1 }
            }
        }
    }

    /// The rows (from the top) items can change: strokes stay in their box, anything else may reach
    /// the whole channel.
    static func touchedRows(_ items: [PaintItem], w: Int, h: Int) -> Range<Int> {
        var lo = h, hi = 0
        for item in items {
            guard case .stroke(let s) = item, item.fade == nil else { return 0..<h }
            let b = PaintRaster.box(s, W: CGFloat(w), H: CGFloat(h)).intersection(CGRect(x: 0, y: 0, width: w, height: h))     // y up
            guard !b.isEmpty else { continue }
            lo = min(lo, h - Int(b.maxY.rounded(.up))); hi = max(hi, h - Int(b.minY.rounded(.down)))
        }
        return lo < hi ? max(lo, 0)..<min(hi, h) : 0..<0
    }

    /// `body` for each row, on every core.
    private static func eachRow(_ rows: Range<Int>, _ body: @Sendable (Int) -> Void) {
        let step = 64, n = (rows.count + step - 1) / step
        DispatchQueue.concurrentPerform(iterations: n) { i in
            let y0 = rows.lowerBound + i * step
            for y in y0..<min(y0 + step, rows.upperBound) { body(y) }
        }
    }

    /// A colour as a channel takes it.
    public static func grey(_ c: RGB) -> RGB { let v = DocumentMasks.grey(c); return RGB(v, v, v) }

    /// A channel as the picture Blur, Sharpen and Smudge work on.
    public static func brushSource(_ v: SelectionBitmap) -> CGImage? {
        if let deep = v.deep {
            guard let ctx = LayerRaster.rgbaContext(v.width, v.height, wide: true), let data = ctx.data else { return nil }
            fillDeep(deep, w: v.width, rows: 0..<v.height, into: data, row: ctx.bytesPerRow)
            return ctx.makeImage()
        }
        guard let ctx = LayerRaster.rgbaContext(v.width, v.height), let data = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        nonisolated(unsafe) let base = data
        let row = ctx.bytesPerRow, w = v.width
        v.pixels.withUnsafeBufferPointer { b in
            nonisolated(unsafe) let from = b
            eachRow(0..<v.height) { y in
                for x in 0..<w { let p = base + y * row + x * 4, g = from[y * w + x]; p[0] = g; p[1] = g; p[2] = g; p[3] = 255 }
            }
        }
        return ctx.makeImage()
    }

    /// A Blur, Sharpen or Smudge stroke on an alpha channel. false: it's all off the canvas.
    @discardableResult
    public static func brush(_ job: PixelBrush.Job, on id: UUID, selection: Mask? = nil, in doc: inout PhotonDocument, package: DocumentPackage) throws -> Bool {
        guard job.kind != .mixer else { throw ChannelError.failed("The Mixer Brush needs colours; an alpha channel has none.") }
        guard let s = doc.alpha(id) else { throw ChannelError.missing }
        var job = job, load = PixelBrush.MixerBrushLoad()
        job.finger = job.finger.map(grey)
        let v = values(s, in: doc, package: package)
        // only the part the stroke reads
        let margin = (job.isFocus ? PixelBrush.focusMargin(strength: job.strength) : 0) + 2
        let near = PixelBrush.box(job.points, radius: job.reach, margin: margin, within: CGRect(x: 0, y: 0, width: v.width, height: v.height))
        guard !near.isEmpty else { return false }
        guard let src = brushSource(v.cropped(near)) else { throw ChannelError.failed("Couldn't read the channel.") }
        var here = job
        here.points = job.points.map { CGPoint(x: $0.x - near.minX, y: $0.y - near.minY) }
        guard let (img, part) = PixelBrush.work(here, source: src, brush: &load) else { return false }
        let rect = part.offsetBy(dx: near.minX, dy: near.minY)
        let layer = DocLayer(.paint(PaintContent(width: doc.canvas.width, height: doc.canvas.height, transform: .centred(in: doc.canvas))))
        let stroke = PixelBrush.stroke(job, asset: try package.addAsset(image: img, format: .asGiven), rect: rect, layer: layer, in: doc, clip: selection)
        try set(id, to: painted([.stroke(stroke)], on: v, package: package), in: &doc, package: package)
        return true
    }

    /// An item in greys that keeps the channel opaque (an eraser paints its colour, as on a Background).
    static func greyed(_ item: PaintItem) -> PaintItem {
        let g = grey
        var item = item
        item.channels = nil
        switch item {
        case .stroke(var s):
            s.color = g(s.color); s.erase = false; s.behind = nil
            return .stroke(s)
        case .fill(var f):
            f.color = g(f.color)
            return .fill(f)
        case .gradient(var r):
            for i in r.gradient.stops.indices { r.gradient.stops[i].color = g(r.gradient.stops[i].color) }
            return .gradient(r)
        }
    }

    /// Edit ▸ Fill, Delete, the Paint Bucket: `color`'s grey through `selection` (nil = everywhere).
    /// `mode` mixes it with the greys that are there.
    public static func fill(_ id: UUID, with color: RGB, pattern: PatternFill? = nil, opacity: Double = 1, mode: BlendMode = .normal, selection: Mask? = nil,
                            in doc: inout PhotonDocument, package: DocumentPackage) throws {
        try paint([.fill(PaintFill(color: color, area: selection ?? Mask(base: 1), opacity: opacity, pattern: pattern, how: .blend(mode)))], on: id, in: &doc, package: package)
    }

    /// Edit ▸ Fill ▸ History: the greys the channel had in `source`.
    public static func fill(_ id: UUID, from source: PhotonDocument, opacity: Double = 1, mode: BlendMode = .normal, selection: Mask? = nil,
                            in doc: inout PhotonDocument, renderer: DocumentRenderer) throws {
        guard let now = doc.alpha(id) else { throw ChannelError.missing }
        let canvas = doc.canvas
        let picture = try DocHistoryBrush.filling {
            let from = try earlier(id, in: source, canvas: canvas, width: canvas.width, height: canvas.height, renderer: renderer)
            guard let p = brushSource(from) else { throw DocHistoryBrush.Refusal.unreadable }
            return p
        }
        let f = PaintFill(color: .black, area: selection ?? Mask(base: 1), opacity: opacity, how: .blend(mode), sourceAssetID: "earlier")
        try set(id, to: painted([.fill(f)], on: values(now, in: doc, package: renderer.package), package: renderer.package, source: { _ in picture }),
                in: &doc, package: renderer.package)
    }

    /// Runs a fill made for an alpha channel on layer `id`'s mask, which it gets (white) if it has none.
    public static func fillMask(of id: UUID, in doc: inout PhotonDocument, renderer: DocumentRenderer, _ body: (UUID, inout PhotonDocument) throws -> Void) throws {
        if doc.layer(id)?.mask == nil {
            DocumentSelection.makeMaskable(&doc, id)
            doc.update(id) { $0.mask = LayerMask(Mask(base: 1), linked: true) }
        }
        try onMask(of: id, in: &doc, renderer: renderer, body)
    }

    /// Image ▸ Adjustments ▸ Invert.
    public static func invert(_ id: UUID, selection: Mask? = nil, in doc: inout PhotonDocument, package: DocumentPackage) throws {
        guard let s = doc.alpha(id) else { throw ChannelError.missing }
        try set(id, to: values(s, in: doc, package: package).inverted, selection: selection, in: &doc, package: package)
    }

    /// Image ▸ Auto Tone for an alpha channel: Levels that stretch its greys to black and white.
    public static func autoTone(_ id: UUID, in doc: PhotonDocument, package: DocumentPackage) -> Adjustment? {
        guard let s = doc.alpha(id) else { return nil }
        var h = [Int](repeating: 0, count: 256)
        for v in values(s, in: doc, package: package).pixels { h[Int(v)] += 1 }
        return .levels(PSAutoLevels.levels(.tone, .init(red: h, green: h, blue: h), gray: true))
    }

    // MARK: As a document of its own

    /// An alpha channel as a document with it as the Background, its values the numbers of Red, Green
    /// and Blue alike: the filters and adjustments run on that as on any picture, and `take` reads
    /// one of the three back (exactly what went in, where nothing changed).
    public static func document(of id: UUID, in doc: PhotonDocument, package: DocumentPackage) throws -> PhotonDocument {
        guard let s = doc.alpha(id) else { throw ChannelError.missing }
        var like = doc
        like.canvas.colorSpace = .sRGB
        if like.canvas.deepMasks {
            // written from the values: through the compositor's half floats they'd keep 11 bits
            let v = values(s, in: doc, package: package).wide, w = doc.canvas.width, h = doc.canvas.height, f = like.canvas.pixelFormat
            let rgbx = [UInt16](unsafeUninitializedCapacity: v.count * 4) { p, n in
                for i in v.indices { p[i * 4] = v[i]; p[i * 4 + 1] = v[i]; p[i * 4 + 2] = v[i]; p[i * 4 + 3] = 65535 }
                n = v.count * 4
            }
            guard let provider = CGDataProvider(data: rgbx.withUnsafeBytes { Data($0) } as CFData),
                  let cg = CGImage(width: w, height: h, bitsPerComponent: 16, bitsPerPixel: 64, bytesPerRow: w * 8, space: f.space.cgSpace,
                                   bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue),
                                   provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { throw ChannelError.failed("Couldn't read the channel.") }
            try package.ensureFolders()
            var l = DocLayer(.paint(PaintContent(width: w, height: h, transform: .centred(in: like.canvas), bitmapAssetID: try package.addAsset(image: cg, format: f))), name: "Background")
            l.isBackground = true
            return PhotonDocument(canvas: like.canvas, layers: [l])
        }
        let picture = picture(s, width: doc.canvas.width, height: doc.canvas.height, package: package)
        let i = ApplyImage.Inputs(base: picture, source: picture, limit: nil, scale: 1, frame: doc.canvasRect, target: .mask)
        var k = Calculations()
        k.blending = .mode(.normal)
        return try k.document(i, like: like, into: package)
    }

    /// Reads a channel's document back into it, through `selection`.
    public static func take(_ edited: PhotonDocument, into id: UUID, selection: Mask? = nil, in doc: inout PhotonDocument, renderer: DocumentRenderer) throws {
        var v = try values(.red, in: edited, renderer: renderer)
        if let new = v.deep, let s = doc.alpha(id) {
            // the picture goes through light and back, up to 80 off (a third of an 8-bit step): what only that rounded is as it was
            let old = values(s, in: doc, package: renderer.package).wide
            if old.count == new.count { v = SelectionBitmap(width: v.width, height: v.height, deep: zip(new, old).map { abs(Int($0) - Int($1)) <= 96 ? $1 : $0 }) }
        }
        try set(id, to: v, selection: selection, in: &doc, package: renderer.package)
    }

    /// A channel's document with Clone Stamp and Healing Brush strokes on it.
    public static func retouched(_ d: PhotonDocument, _ strokes: [RetouchStroke]) -> PhotonDocument {
        var d = d
        let id = RetouchTools.target(active: d.layers.last?.id, in: &d)
        RetouchTools.update(id, in: &d) { $0.strokes += strokes }
        return d
    }

    /// Clone Stamp and Healing Brush strokes on an alpha channel, copying from the channel itself.
    /// `spot`: Spot Healing, where each stroke copies from is chosen from what is around it.
    public static func retouch(_ strokes: [RetouchStroke], spot: Bool = false, on id: UUID, selection: Mask? = nil, in doc: inout PhotonDocument, renderer: DocumentRenderer) throws {
        var d = try document(of: id, in: doc, package: renderer.package)
        let layer = RetouchTools.target(active: d.layers.last?.id, in: &d)
        for s in strokes {
            RetouchTools.update(layer, in: &d) { $0.strokes.append(s) }
            if spot, let off = RetouchTools.spotHealOffset(layer: layer, in: d, renderer: renderer) {
                RetouchTools.update(layer, in: &d) { $0.strokes[$0.strokes.count - 1].dx = off.x; $0.strokes[$0.strokes.count - 1].dy = off.y }
            }
        }
        try take(d, into: id, selection: selection, in: &doc, renderer: renderer)
    }

    /// Whether a filter can run on one grey channel (the others need colours, the canvas or a layer).
    public static func canFilter(_ k: SmartFilterKind) -> Bool {
        ![.liquify, .puppetWarp, .perspectiveWarp, .adaptiveWideAngle, .lensFlare].contains(k)
    }

    /// A filter that paints with colours (Clouds, Fibers) uses their greys on a channel.
    public static func greyed(_ f: SmartFilter) -> SmartFilter {
        guard f.kind.usesColors else { return f }
        var f = f
        func g(_ c: RGB) -> RGB { let v = DocumentMasks.grey(c); return RGB(v, v, v) }
        f.foreground = g(f.foreground); f.background = g(f.background)
        return f
    }

    /// Runs a filter on an alpha channel.
    public static func filter(_ f: SmartFilter, on id: UUID, selection: Mask? = nil, in doc: inout PhotonDocument, renderer: DocumentRenderer) throws {
        // Liquify comes with its mesh, made on the channel as a picture
        guard canFilter(f.kind) || (f.kind == .liquify && f.liquify != nil) else { throw ChannelError.failed("\(f.label) doesn't work on an alpha channel.") }
        if let why = f.plugInNotice { throw ChannelError.failed(why) }
        var d = try document(of: id, in: doc, package: renderer.package)
        d.layers[0].filters = [greyed(f)]
        try take(d, into: id, selection: selection, in: &doc, renderer: renderer)
    }

    /// The adjustments that work on one channel.
    public static let adjustments: Set<Adjustment.Kind> = [.levels, .curves, .brightnessContrast, .exposure, .invert, .threshold, .posterize]

    /// Runs an adjustment on an alpha channel (one that needs no colour).
    public static func adjust(_ a: Adjustment, on id: UUID, selection: Mask? = nil, in doc: inout PhotonDocument, renderer: DocumentRenderer) throws {
        var d = try document(of: id, in: doc, package: renderer.package)
        d.layers.append(DocLayer(.adjustment(a), name: "Adjustment"))
        try take(d, into: id, selection: selection, in: &doc, renderer: renderer)
    }
}
