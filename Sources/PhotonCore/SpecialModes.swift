import CoreGraphics
import CoreImage
import Foundation

// Image ▸ Mode's four modes for special jobs: Bitmap, Indexed Color, Duotone and Multichannel.
//
// Each is a document in one of the ordinary modes with a rule on top (`DocCanvas.special`), so files
// from before them, and documents without one, are as they were:
//
// - Duotone (Duotone.swift): a Grayscale document, layers and all, seen through one to four inks.
// - Indexed Color (IndexedColor.swift): an RGB document of one layer whose pixels are a table's colours.
// - Bitmap (BitmapMode.swift): a Grayscale document of one layer whose pixels are black or white.
// - Multichannel (MultichannelMode.swift): only spot and alpha channels; its one layer is the paper.
//
// The last three have no layers in Photoshop. Whatever an edit makes of them is settled into the one
// layer again before it becomes a History step or is saved (`SpecialModes.settle`).

public enum SpecialMode: Codable, Equatable, Hashable, Sendable {
    case bitmap
    case indexed(ColorTable)
    case duotone(Duotone)
    case multichannel

    public enum Kind: String, CaseIterable, Sendable {
        case bitmap, duotone, indexed, multichannel
        /// Image ▸ Mode's item.
        public var command: String {
            switch self { case .bitmap: "Bitmap"; case .duotone: "Duotone"; case .indexed: "Indexed Color"; case .multichannel: "Multichannel" }
        }
        /// In the title bar and the Channels panel.
        public var name: String {
            switch self { case .bitmap: "Bitmap"; case .duotone: "Duotone"; case .indexed: "Index"; case .multichannel: "Multichannel" }
        }
    }
    public var kind: Kind {
        switch self { case .bitmap: .bitmap; case .indexed: .indexed; case .duotone: .duotone; case .multichannel: .multichannel }
    }
}

extension DocCanvas {
    /// One layer only, and no commands that need more (Photoshop dims them).
    public var isFlat: Bool { special != nil && duotone == nil }
    public var isBitmap: Bool { special == .bitmap }
    public var isMultichannel: Bool { special == .multichannel }
    public var isIndexed: Bool { colorTable != nil }
    public var colorTable: ColorTable? { if case .indexed(let t) = special { return t }; return nil }
    public var duotone: Duotone? { if case .duotone(let d) = special { return d }; return nil }
    /// "RGB", "Gray", "CMYK", "Lab", or a special mode's name.
    public var modeName: String { special?.kind.name ?? colorSpace.modeName }

    /// A rendered picture (linear) as the document shows it: a Duotone's through its inks. Any other's as it is.
    public func look(_ linear: CIImage) -> CIImage {
        guard let duotone, let g = colorSpace.gray else { return linear }
        return duotone.look(linear, g)
    }
    /// The profile a picture of the document is written in: a Duotone's look has colour, and so have a
    /// Multichannel document's inks, so theirs is RGB.
    public var lookSpace: DocColorSpace { duotone != nil || isMultichannel ? .sRGB : colorSpace }
}

extension DocumentRenderer {
    /// The document as it looks, for the pictures that leave it: `render`, with a Duotone's inks, or a
    /// Multichannel document's channels printed on its paper.
    public func picture(_ doc: PhotonDocument, scale: CGFloat) -> CIImage {
        let i = Self.wholePixels(render(doc, scale: scale), doc.size, scale)
        guard doc.canvas.isMultichannel else { return doc.canvas.look(i) }
        return SpotChannels.over(i, doc.spots, in: doc.canvas.colorSpace, package: package)
    }

    /// A render of `size` canvas px at `scale` as a whole number of pixels. A canvas made smaller seldom comes out at one, and the
    /// row (or column) its edge goes through is only partly covered: on a JPEG's white that was a pale line along the picture.
    /// It gets its neighbour's pixels. (`img`'s own extent doesn't tell: Core Image rounds those up.)
    static func wholePixels(_ img: CIImage, _ size: CGSize, _ scale: CGFloat) -> CIImage {
        let w = size.width * scale, h = size.height * scale, near = 1e-3
        guard abs(w - w.rounded()) > near || abs(h - h.rounded()) > near, w >= 1, h >= 1 else {
            return img.cropped(to: CGRect(x: 0, y: 0, width: max(1, w.rounded()), height: max(1, h.rounded())))
        }
        return img.cropped(to: CGRect(x: 0, y: 0, width: (w + near).rounded(.down), height: (h + near).rounded(.down))).clampedToExtent()
            .cropped(to: CGRect(x: 0, y: 0, width: w.rounded(), height: h.rounded()))
    }
}

public enum SpecialModeError: LocalizedError, Equatable {
    case from(SpecialMode.Kind, String), pixels, option(String)
    public var errorDescription: String? {
        switch self {
        case .from(let k, let what): "\(k.command) needs \(what)."
        case .pixels: "Couldn't read the document's pixels."
        case .option(let s): s
        }
    }
}

public enum SpecialModes {
    /// Whether Image ▸ Mode offers `kind` for a document like this one (Photoshop's rules: Bitmap and
    /// Duotone start from Grayscale; Indexed Color from RGB or Grayscale).
    public static func available(_ kind: SpecialMode.Kind, for c: DocCanvas) -> Bool {
        if c.isFloat { return false }
        if c.special?.kind == kind { return kind == .duotone || kind == .multichannel }     // Duotone Options again
        switch kind {
        case .bitmap: return c.isGray && (c.special == nil || c.duotone != nil)
        case .duotone: return c.isGray && c.special == nil && c.bitDepth == 8
        case .indexed: return (c.isRGB || c.isGray) && c.special == nil && c.bitDepth == 8
        case .multichannel: return !c.isBitmap && !c.isIndexed
        }
    }

    /// The special mode ends and the document is a plain one in the mode it is kept in: Duotone and
    /// Bitmap give Grayscale, Indexed gives RGB, Multichannel its first channels as `profile`'s.
    /// A mode change does this first.
    public static func leave(_ doc: inout PhotonDocument, for profile: DocColorSpace? = nil, renderer: DocumentRenderer) throws {
        guard let s = doc.canvas.special else { return }
        if s == .multichannel { try Multichannel.leave(&doc, for: profile ?? .workingGray, renderer: renderer); return }
        if doc.canvas.duotone != nil, let profile, !profile.isGray {
            // its colours are only in how it looks: that goes into an RGB picture, flattened
            var d = doc
            let look = renderer.picture(d, scale: 1), ext = CGRect(x: 0, y: 0, width: d.canvas.width, height: d.canvas.height)
            d.canvas.special = nil; d.canvas.colorSpace = profile.isRGB ? profile : .workingRGB
            let flat = look.composited(over: CIImage(color: .white).cropped(to: ext)).cropped(to: ext)
            guard let cg = renderer.cgImage(flat, format: d.canvas.pixelFormat) else { throw SpecialModeError.pixels }
            var bg = DocumentLayerOps.bitmapLayer(asset: try renderer.package.addAsset(image: cg, format: d.canvas.pixelFormat), name: DocumentFactory.backgroundName, canvas: d.canvas)
            bg.isBackground = true
            d.layers = [bg]; d.dropStates()
            renderer.invalidate()
            doc = d
            return
        }
        doc.canvas.special = nil; doc.canvas.settled = nil
        if doc.layers.count == 1, doc.layers[0].name == layerName, s.kind != .duotone {
            doc.layers[0].name = doc.layers[0].isBackground ? DocumentFactory.backgroundName : "Layer 1"
        }
    }

    /// Whether Compose offers command `id` in a document in this mode: Photoshop dims what makes or needs
    /// layers in Bitmap, Indexed Color and Multichannel, and there the filters and adjustments, which
    /// Multichannel has for the channels that are selected (`onChannels`).
    public static func allows(_ id: String, in c: DocCanvas, onChannels: Bool = false) -> Bool {
        if c.isFloat { return FloatCommands.allows(id) }
        guard let kind = c.special?.kind else { return true }
        if kind == .duotone { return !["image.bits16", "image.bits32", "image.hdrToning"].contains(id) }
        let family = String(id.prefix { $0 != "." })
        if ["image.bits16", "image.bits32", "image.hdrToning", "file.placeEmbedded", "file.placeLinked", "file.cropAndStraighten", "file.deleteEmptyLayers", "file.flattenEffects", "file.flattenMasks", "edit.puppetWarp", "edit.perspectiveWarp", "edit.skyReplacement", "edit.contentAwareScale", "edit.generativeFill", "edit.generateImage",
            "selection.contentAwareFill", "image.applyImage", "image.autoTone", "image.autoContrast", "image.autoColor", "image.matchColor", "image.replaceColor"].contains(id) { return false }
        if ["layer.opacity", "layer.fill"].contains(id) || id.hasPrefix("layer.blend") { return true }           // the painting tools' own
        if ["layer", "layers", "layerMask", "vectorMask", "fillLayer", "adjustmentLayer", "smartObject", "rasterize", "style", "fx", "type", "align", "distribute"].contains(family) { return false }
        let works = family == "filter" || family == "blurGallery"
            || ["brightnessContrast", "levels", "curves", "exposure", "vibrance", "photoFilter", "channelMixer", "posterize", "threshold", "gradientMap", "selectiveColor",
                "hueSaturation", "colorBalance", "blackWhite", "colorLookup", "shadowsHighlights", "desaturate", "equalize", "invert"].contains(id.dropFirst(6)) && family == "image"
        switch kind {
        case .bitmap: return id == "image.invert" || !works && !["channel.new", "channel.newSpot", "selection.save", "edit.assignProfile", "edit.convertProfile", "edit.fade"].contains(id)
        case .multichannel: return works ? onChannels : !["mask.targetComposite", "edit.assignProfile", "edit.convertProfile"].contains(id)
        default: return !works
        }
    }

    static let layerName = "Index"

    /// Makes an edited Bitmap, Indexed or Multichannel document one again: its layers flattened into the
    /// one, every pixel the nearest colour the mode has. Nothing happens in any other document, or when
    /// the pixels haven't been touched since the last time.
    public static func settle(_ doc: inout PhotonDocument, renderer: DocumentRenderer) throws {
        guard doc.canvas.isFlat, let s = doc.canvas.special, !isSettled(doc) else { return }
        let c = doc.canvas
        switch s {
        case .duotone: return
        case .multichannel:
            doc.canvas.settled = nil
            doc.layers = [Multichannel.paper(c)]
        case .bitmap:
            var px = try FlatPixels(doc, renderer)
            for i in 0..<px.count { let v: UInt8 = px.rgba[i * 4] >= 128 ? 255 : 0; px.set(i, v, v, v) }
            try put(px, in: &doc, renderer: renderer)
        case .indexed(let t):
            var px = try FlatPixels(doc, renderer, clear: t.transparent)
            let index = t.map(px, dither: .none, amount: 0)
            for i in 0..<px.count where px.isOpaque(i) { let k = t.colors[Int(index[i])]; px.set(i, k.r, k.g, k.b) }
            try put(px, in: &doc, renderer: renderer)
        }
    }

    private static func isSettled(_ doc: PhotonDocument) -> Bool {
        let c = doc.canvas
        guard doc.layers.count == 1 else { return false }
        if c.isMultichannel { return doc.layers[0] == Multichannel.paper(c, id: doc.layers[0].id) }
        guard let id = c.settled, case .paint(let p) = doc.layers[0].content else { return false }
        let l = doc.layers[0]
        return p == PaintContent(width: c.width, height: c.height, transform: .centred(in: c), bitmapAssetID: id)
            && l.visible && l.opacity == 1 && l.fill == 1 && l.blend == .normal && l.mask == nil && l.vectorMask == nil && l.styles.isEmpty && l.filters.isEmpty
    }

    /// `px` as the document's only layer.
    static func put(_ px: FlatPixels, in doc: inout PhotonDocument, renderer: DocumentRenderer) throws {
        let c = doc.canvas
        guard px.width == c.width, px.height == c.height, let cg = px.image(c.colorSpace) else { throw SpecialModeError.pixels }
        let asset = try renderer.package.addAsset(image: cg, format: c.pixelFormat)
        var l = DocumentLayerOps.bitmapLayer(asset: asset, name: c.isIndexed ? layerName : DocumentFactory.backgroundName, canvas: c)
        if let first = doc.layers.first { l.id = first.id }
        l.isBackground = !(c.colorTable?.transparent ?? false)
        doc.layers = [l]
        doc.canvas.settled = asset
        doc.dropStates()
    }
}

extension PhotonDocument {
    /// One layer took the place of all there were: what was kept about them goes too (layer comps, links, and the
    /// timelines, whose frames and bars are the layers').
    mutating func dropStates() {
        comps = []; appliedComp = nil; lastState = nil; compLook = nil; animation = nil; video = nil
        pruneLinks()
    }
}

/// A document's flattened picture, 8 bits, in its own numbers (premultiplied), top row first.
struct FlatPixels {
    var width: Int, height: Int
    var rgba: [UInt8]
    var count: Int { width * height }

    init(width: Int, height: Int, rgba: [UInt8]) { self.width = width; self.height = height; self.rgba = rgba }

    /// `clear` keeps transparency, all or nothing at half; otherwise the picture is on `matte`.
    init(_ doc: PhotonDocument, _ renderer: DocumentRenderer, clear: Bool = false, matte: RGB = .white) throws {
        let c = doc.canvas, ext = CGRect(x: 0, y: 0, width: c.width, height: c.height)
        width = c.width; height = c.height
        rgba = [UInt8](repeating: 0, count: width * height * 4)
        // to numbers as floats first: a context asked for 8 bits may dither
        let img = renderer.render(doc, scale: 1).cropped(to: ext)
        guard let cg = renderer.cgImage(img, format: DocPixelFormat(space: c.colorSpace, bits: 8)),
              let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: c.colorSpace.cgSpace,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw SpecialModeError.pixels }
        ctx.interpolationQuality = .none
        ctx.draw(cg, in: ext)
        guard let base = ctx.data else { throw SpecialModeError.pixels }
        rgba.withUnsafeMutableBytes { $0.baseAddress!.copyMemory(from: base, byteCount: width * height * 4) }
        let n = DocumentPixels.documentNumbers(matte, in: c.colorSpace)
        let m = [n.r, n.g, n.b].map { Int((min(max($0, 0), 1) * 255).rounded()) }
        for i in 0..<(width * height) where rgba[i * 4 + 3] < 255 {
            let a = Int(rgba[i * 4 + 3])
            if clear, a < 128 { for k in 0..<4 { rgba[i * 4 + k] = 0 }; continue }
            for k in 0..<3 {
                rgba[i * 4 + k] = clear ? UInt8(min(255, Int(rgba[i * 4 + k]) * 255 / max(a, 1))) : UInt8(min(255, Int(rgba[i * 4 + k]) + (m[k] * (255 - a) + 127) / 255))
            }
            rgba[i * 4 + 3] = 255
        }
    }

    func isOpaque(_ i: Int) -> Bool { rgba[i * 4 + 3] != 0 }
    mutating func set(_ i: Int, _ r: UInt8, _ g: UInt8, _ b: UInt8) { rgba[i * 4] = r; rgba[i * 4 + 1] = g; rgba[i * 4 + 2] = b; rgba[i * 4 + 3] = 255 }

    func image(_ space: DocColorSpace) -> CGImage? {
        guard let p = CGDataProvider(data: Data(rgba) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: space.cgSpace,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: p, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    var web: WebPixels {
        var rgb = [UInt8](repeating: 0, count: count * 3), on = [Bool](repeating: true, count: count)
        for i in 0..<count {
            rgb[i * 3] = rgba[i * 4]; rgb[i * 3 + 1] = rgba[i * 4 + 1]; rgb[i * 3 + 2] = rgba[i * 4 + 2]
            on[i] = rgba[i * 4 + 3] != 0
        }
        return WebPixels(width: width, height: height, rgb: rgb, opaque: on)
    }
}
