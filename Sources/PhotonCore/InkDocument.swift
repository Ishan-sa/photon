import CoreGraphics
import CoreImage
import Foundation
import ObjectiveC

// CMYK documents in the compositor. The document is composited twice, as two ordinary pictures of
// numbers (`InkPlane`), each by a renderer of its own; the two are joined through the profile
// (InkProfile.swift). Numbers are 1 − ink, as a PSD keeps them: no ink is white, Multiply adds ink.
// Design: docs/superpowers/specs/2026-12-24-print-colour-design.md.
//
// A pass without a plane on a CMYK document (a thumbnail, a mask on its own) works on how things
// look, as if the document were sRGB.

/// Half of a CMYK document's numbers.
public enum InkPlane: String, Hashable, Sendable, CaseIterable {
    /// r, g, b = 1 − C, 1 − M, 1 − Y.
    case cmy
    /// r = g = b = 1 − K.
    case k
    var other: InkPlane { self == .cmy ? .k : .cmy }

    /// A colour's numbers in this plane.
    func numbers(_ i: Ink) -> RGB { self == .cmy ? RGB(1 - i.c, 1 - i.m, 1 - i.y) : i.isLab ? .white : RGB(1 - i.k, 1 - i.k, 1 - i.k) }

    /// The channels of a CMYK document's `c` (nil = all) that lie in this plane.
    func channels(_ c: ColorChannels?) -> ColorChannels? {
        guard let c, c != .all else { return nil }
        if self == .k { return c.inks.k ? nil : [] }
        let own = ColorChannels(rawValue: c.rawValue & 7)
        return own == .all ? nil : own
    }
}

extension DocColorSpace {
    /// A CMYK Color document's profile.
    public var isCMYK: Bool { if case .cmyk = self { return true }; return false }
    /// What joins the planes of a document that has them: a CMYK document's profile, or Lab itself.
    public var ink: InkProfile? {
        switch self {
        case .cmyk(let id): InkProfile.find(id)
        case .lab: .lab
        default: nil
        }
    }
    /// The CMYK profiles a document can be given.
    public static var cmyks: [DocColorSpace] { InkProfile.choices().map { .cmyk($0.id) } }
    /// The profiles of the same mode as this one.
    public var siblings: [DocColorSpace] { isGray ? Self.grays : isCMYK ? Self.cmyks : isLab ? [.lab] : Self.allCases }
    /// The working space of the same mode.
    public var workingSibling: DocColorSpace { isGray ? .workingGray : isCMYK ? .workingCMYK : isLab ? .lab : .workingRGB }
    public var isRGB: Bool { !isGray && !hasPlanes }
    /// What Image ▸ Mode ▸ CMYK Color converts to: Color Settings' working space.
    public static var workingCMYK: DocColorSpace { .cmyk(InkProfile.working.id) }
}

extension InkProfile {
    nonisolated(unsafe) private static var chosen: InkProfile?
    /// The working CMYK space (macOS's own until one is picked).
    public static var working: InkProfile {
        get { chosen ?? generic }
        set { chosen = newValue }
    }
}

// MARK: - A CMYK picture

/// A rendered CMYK picture: both planes' numbers (premultiplied, the same extent).
public struct InkPicture {
    public var cmy: CIImage
    public var k: CIImage
    public var profile: InkProfile

    /// How it looks (linear light), carrying the inks: `DocumentPixels.cgImage` and
    /// `DocumentPackage.addAsset` keep them instead of working them out from the look.
    public var look: CIImage {
        let out = light
        out.carriedInk = self
        return out
    }

    /// The look alone.
    var light: CIImage { profile.look(cmy: cmy, k: k) }

    /// Both planes through the same change (a crop, a move, a filter).
    public func map(_ f: (CIImage) -> CIImage) -> InkPicture {
        let c = f(cmy)
        return InkPicture(cmy: c, k: k === cmy ? c : f(k), profile: profile)
    }

    /// A render of `size` canvas px at `scale`, at a whole number of pixels (`DocumentRenderer.wholePixels`).
    func wholePixels(_ size: CGSize, _ scale: CGFloat) -> InkPicture { map { DocumentRenderer.wholePixels($0, size, scale) } }

    /// Light (linear, premultiplied) separated through the profile.
    public init(light: CIImage, profile: InkProfile, intent: RenderingIntent = .relativeColorimetric, blackPoint: Bool = true) {
        cmy = profile.separate(light, .cmy, intent: intent, blackPoint: blackPoint)
        k = profile.isLab ? cmy : profile.separate(light, .k, intent: intent, blackPoint: blackPoint)
        self.profile = profile
    }
    public init(cmy: CIImage, k: CIImage, profile: InkProfile) { self.cmy = cmy; self.k = k; self.profile = profile }

    /// Stored planes: sRGB-tagged RGBA at `bits`, whose numbers are the plane's.
    public func bitmap(bits: Int, dither: Bool = false) -> InkBitmap? {
        func one(_ i: CIImage) -> CGImage? {            // sRGB's curve there and back: the numbers stay
            DocumentPixels.cgImage(DocKernels.decode(i), DocPixelFormat(space: .sRGB, bits: 16))
        }
        guard let a = one(cmy), let b = k === cmy ? a : one(k) else { return nil }
        var out = InkBitmap(cmy: a, k: b)
        if profile.isLab { out.profile = profile }
        return bits == 8 ? out.eightBit(dither: dither) : out
    }
}

/// A CMYK bitmap as pixel layers store it.
public struct InkBitmap: @unchecked Sendable {
    public var cmy: CGImage
    public var k: CGImage
    /// Known on a picture that came from `look`.
    var profile: InkProfile?
    public init(cmy: CGImage, k: CGImage) { self.cmy = cmy; self.k = k }
    /// A Lab document's: one picture of L, a and b (LabDocument.swift).
    init(lab: CGImage) { cmy = lab; k = lab; profile = .lab }
    public subscript(_ p: InkPlane) -> CGImage { p == .cmy ? cmy : k }

    /// As numbers for the compositor (origin 0,0).
    public func picture(_ profile: InkProfile) -> InkPicture {
        let c = LayerRaster.encoded(cmy)
        return InkPicture(cmy: c, k: k === cmy ? c : LayerRaster.encoded(k), profile: profile)
    }

    /// At 8 bits. Dither moves a pixel's channels and transparency by the same noise, so a channel
    /// without ink stays without, on soft edges too, and one ink stays one ink.
    public func eightBit(dither: Bool) -> InkBitmap? {
        func one(_ cg: CGImage) -> CGImage? {
            guard let v = Self.words(cg) else { return nil }
            let w = cg.width, h = cg.height, buf = MappedBytes()
            buf.resize(to: w * h * 4)
            guard let out = buf.base else { return nil }
            v.withUnsafeBufferPointer { p in
                nonisolated(unsafe) let from = p.baseAddress!, to = UnsafeMutableRawPointer(out).assumingMemoryBound(to: UInt8.self)
                DocumentPixels.rows(h, width: w) { y in
                    for x in 0..<w {
                        var n = UInt32(truncatingIfNeeded: x &* 0x9E37_79B1) ^ UInt32(truncatingIfNeeded: y &* 0x85EB_CA77)
                        n ^= n >> 15; n = n &* 0x2C1B_3C6D; n ^= n >> 12; n = n &* 0x297A_2D39; n ^= n >> 15
                        let add = dither ? Int(n % 257) : 128, i = (y * w + x) * 4         // −½ … +½ a step
                        // the graphics chip's rounding is a step or two off: no ink is no ink
                        let t = Int(from[i + 3])
                        for c in 0..<4 {
                            var v = Int(from[i + c])
                            if v < t, v >= t - 3 { v = t }
                            to[i + c] = UInt8(min((v + add) / 257, 255))
                        }
                    }
                }
            }
            guard let provider = CGDataProvider(data: buf.data() as CFData) else { return nil }
            return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: DocumentPixels.srgb,
                           bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        }
        guard let a = one(cmy), let b = k === cmy ? a : one(k) else { return nil }
        var out = InkBitmap(cmy: a, k: b)
        out.profile = profile
        return out
    }

    /// At a document's depth, when it was worked on at another or in half floats: the nearest steps,
    /// no dither (Core Graphics' own moves a flat channel by up to three).
    func stored(bits: Int) -> InkBitmap? {
        guard [cmy, k].contains(where: { $0.bitsPerComponent != bits || PixelBrush.isWide($0) }) else { return self }
        return bits == 8 ? eightBit(dither: false) : map { DocumentPixels.storable($0, DocPixelFormat(space: .sRGB, bits: 16)) }
    }

    /// Both planes through the same change; nil when either fails.
    public func map(_ f: (CGImage) -> CGImage?) -> InkBitmap? {
        guard let a = f(cmy), let b = k === cmy ? a : f(k) else { return nil }
        var out = InkBitmap(cmy: a, k: b)
        out.profile = profile
        return out
    }

    /// How it looks: a 16-bit ProPhoto picture (it holds every colour inks make), carrying the inks.
    public func look(_ profile: InkProfile) -> CGImage? {
        let out = DocumentPixels.cgImage(picture(profile).light, DocPixelFormat(space: .proPhotoRGB, bits: 16))
        var own = self
        own.profile = profile
        out?.carriedInk = own
        return out
    }

    /// C, M, Y, K (and transparency) interleaved, straight, as files hold them: 0 = no ink.
    public func cmyk(bits: Int, alpha: Bool, onWhite: Bool = false) -> [UInt16]? {
        let w = cmy.width, h = cmy.height, n = alpha ? 5 : 4
        guard let a = Self.words(cmy), let b = Self.words(k), k.width == w, k.height == h else { return nil }
        var out = [UInt16](repeating: 0, count: w * h * n)
        out.withUnsafeMutableBufferPointer { o in
            let all = o.baseAddress!
            DocumentPixels.rows(h, width: w) { y in
                for i in (y * w)..<((y + 1) * w) {
                    let t = Double(a[i * 4 + 3])
                    for c in 0..<4 {
                        let v = Double(c < 3 ? a[i * 4 + c] : b[i * 4])
                        // transparent pixels hold no ink; over white the ink thins with the transparency
                        let ink = t <= 0 ? 0 : onWhite ? t - v : (1 - v / t) * 65535
                        all[i * n + c] = UInt16(min(max(ink, 0), 65535).rounded())
                    }
                    if alpha { all[i * n + 4] = UInt16(t) }
                }
            }
        }
        return out
    }

    /// A stored plane's premultiplied 16-bit RGBA.
    static func words(_ cg: CGImage) -> [UInt16]? {
        let w = cg.width, h = cg.height
        var px = [UInt16](repeating: 0, count: w * h * 4)
        let ok = px.withUnsafeMutableBytes { b -> Bool in
            guard let c = CGContext(data: b.baseAddress, width: w, height: h, bitsPerComponent: 16, bytesPerRow: w * 8, space: DocumentPixels.srgb,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue) else { return false }
            c.setBlendMode(.copy)
            c.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return ok ? px : nil
    }

    /// Planes from straight ink values as files hold them (0 = no ink, 65535 = full), rows top first.
    /// `alpha`: transparency, or nil when it has none. `lab`: they are 65535 less L, a and b instead.
    public static func make(_ w: Int, _ h: Int, bits: Int, ink: (_ i: Int, _ c: Int) -> Int, alpha: ((Int) -> Int)? = nil, lab: Bool = false) -> InkBitmap? {
        guard w > 0, h > 0 else { return nil }
        func plane(_ p: InkPlane) -> CGImage? {
            let size = bits == 16 ? 2 : 1
            var data = Data(count: w * h * 4 * size)
            data.withUnsafeMutableBytes { raw in
                let b8 = raw.bindMemory(to: UInt8.self), b16 = raw.bindMemory(to: UInt16.self)
                for i in 0..<(w * h) {
                    let t = alpha?(i) ?? 65535
                    for c in 0..<4 {
                        let v = c == 3 ? t : 65535 - min(max(ink(i, p == .k ? 3 : c), 0), 65535)
                        if bits == 16 { b16[i * 4 + c] = UInt16(v) } else { b8[i * 4 + c] = UInt8((v + 128) / 257) }
                    }
                }
            }
            let info = CGImageAlphaInfo.last.rawValue | (bits == 16 ? CGBitmapInfo.byteOrder16Little.rawValue : 0)
            guard let q = CGDataProvider(data: data as CFData) else { return nil }
            return CGImage(width: w, height: h, bitsPerComponent: bits, bitsPerPixel: bits * 4, bytesPerRow: w * 4 * size, space: DocumentPixels.srgb,
                           bitmapInfo: CGBitmapInfo(rawValue: info), provider: q, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        }
        guard let a = plane(.cmy) else { return nil }
        if lab { return InkBitmap(lab: a) }
        guard let b = plane(.k) else { return nil }
        return InkBitmap(cmy: a, k: b)
    }

    /// One picture in the profile, for TIFF, JPEG and PDF.
    public func file(_ profile: InkProfile, bits: Int, alpha: Bool) -> CGImage? {
        guard let v = cmyk(bits: bits, alpha: alpha, onWhite: !alpha) else { return nil }
        let w = cmy.width, h = cmy.height, n = alpha ? 5 : 4
        let data = bits == 16 ? v.withUnsafeBufferPointer { Data(buffer: $0) } : Data(v.map { UInt8((Int($0) + 128) / 257) })
        let info = (alpha ? CGImageAlphaInfo.last : .none).rawValue | (bits == 16 ? CGBitmapInfo.byteOrder16Little.rawValue : 0)
        guard let p = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: bits, bitsPerPixel: bits * n, bytesPerRow: w * n * bits / 8, space: profile.cgSpace,
                       bitmapInfo: CGBitmapInfo(rawValue: info), provider: p, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

// Pictures carry their inks along with how they look, so code that merges, crops or stores a picture
// it was handed keeps them without knowing about CMYK.

nonisolated(unsafe) private var ciInkKey: UInt8 = 0
nonisolated(unsafe) private var cgInkKey: UInt8 = 0
private final class InkHolder<T>: NSObject { let value: T; init(_ v: T) { value = v } }

extension CIImage {
    /// The planes this picture is the look of (`InkPicture.look`); lost by any change to it (`keepingInk`).
    public internal(set) var carriedInk: InkPicture? {
        get { (objc_getAssociatedObject(self, &ciInkKey) as? InkHolder<InkPicture>)?.value }
        set { objc_setAssociatedObject(self, &ciInkKey, newValue.map(InkHolder.init), .OBJC_ASSOCIATION_RETAIN) }
    }

    /// The picture through `f`, its inks too when it carries them. `f` must work on any numbers the
    /// same way: crops, moves, transforms, masks.
    public func keepingInk(_ f: (CIImage) -> CIImage) -> CIImage {
        guard let i = carriedInk else { return f(self) }
        return i.map(f).look
    }

    /// The same with another picture worked in: its own inks, or ones worked out from how it looks.
    public func keepingInk(with other: CIImage, _ f: (CIImage, CIImage) -> CIImage) -> CIImage {
        guard let i = carriedInk else { return f(self, other) }
        let o = other.ink(as: i.profile)
        let c = f(i.cmy, o.cmy)
        return InkPicture(cmy: c, k: i.k === i.cmy ? c : f(i.k, o.k), profile: i.profile).look
    }

    /// The planes the picture carries when they are `profile`'s kind (inks, or Lab), else ones worked
    /// out from how it looks.
    func ink(as profile: InkProfile) -> InkPicture {
        if let i = carriedInk, i.profile.isLab == profile.isLab { return i }
        return InkPicture(light: self, profile: profile)
    }

    /// A flat colour as light, with its inks in a CMYK document.
    static func flat(_ c: RGB, _ extent: CGRect, in space: DocColorSpace) -> CIImage {
        guard let p = space.ink else {
            return CIImage(color: CIColor(red: CGFloat(c.r), green: CGFloat(c.g), blue: CGFloat(c.b), alpha: 1, colorSpace: DocumentPixels.srgb)!).cropped(to: extent)
        }
        func one(_ plane: InkPlane) -> CIImage { let n = plane.numbers(p.ink(c)); return DocKernels.constant(n.r, n.g, n.b, extent: extent) }
        let c = one(.cmy)
        return InkPicture(cmy: c, k: p.isLab ? c : one(.k), profile: p).look
    }
}

extension CGImage {
    /// The planes a CMYK document's bitmap was read or rendered from.
    public internal(set) var carriedInk: InkBitmap? {
        get { (objc_getAssociatedObject(self, &cgInkKey) as? InkHolder<InkBitmap>)?.value }
        set { objc_setAssociatedObject(self, &cgInkKey, newValue.map(InkHolder.init), .OBJC_ASSOCIATION_RETAIN) }
    }

    /// The bitmap through `f`, its inks too when it carries them.
    public func keepingInk(_ f: (CGImage) -> CGImage?) -> CGImage? {
        let out = f(self)
        if let i = carriedInk, let out { out.carriedInk = i.map(f) }
        return out
    }
}

// MARK: - Stored bitmaps

extension DocumentPackage {
    /// The K plane's file beside a pixel layer's bitmap.
    static func blackPlane(_ id: String) -> String { (id as NSString).deletingPathExtension + ".k.png" }
    /// The bitmap a K plane belongs to; nil for any other file.
    static func owner(ofBlackPlane f: String) -> String? { f.hasSuffix(".k.png") ? String(f.dropLast(6)) + ".png" : nil }

    func addAsset(ink b: InkBitmap) throws -> String {
        try ensureFolders()
        if b.profile?.isLab == true {
            let id = UUID().uuidString + Self.labSuffix
            try Self.writePNG(b.cmy, to: assetURL(id))
            return id
        }
        let id = "\(UUID().uuidString).png"
        try Self.writePNG(b.k, to: assetURL(Self.blackPlane(id)))
        try Self.writePNG(b.cmy, to: assetURL(id))
        return id
    }

    /// What a Lab document's bitmaps end in: their numbers are L, a and b, not colours.
    static let labSuffix = ".lab.png"

    /// A CMYK pixel layer's planes (a Lab one's numbers); nil for any other asset.
    public func inkBitmap(_ id: String) -> InkBitmap? {
        guard !id.hasPrefix("/") else { return nil }
        if id.hasSuffix(Self.labSuffix) { return DocumentPixels.read(assetURL(id)).map { InkBitmap(lab: $0) } }
        let black = assetURL(Self.blackPlane(id))
        guard FileManager.default.fileExists(atPath: black.path), let k = DocumentPixels.read(black), let c = DocumentPixels.read(assetURL(id)) else { return nil }
        return InkBitmap(cmy: c, k: k)
    }

    // MARK: Profile

    private static let profilePrefix = "profile-"
    static func profileFile(_ id: String) -> String { profilePrefix + id + ".icc" }
    static func isProfileFile(_ f: String) -> Bool { f.hasPrefix(profilePrefix) && f.hasSuffix(".icc") }

    /// Keeps the document's CMYK profile in the package.
    func keepProfile(_ s: DocColorSpace) throws {
        guard let p = s.ink, !p.isLab else { return }
        let u = assetURL(Self.profileFile(p.id))
        guard !FileManager.default.fileExists(atPath: u.path) else { return }
        try ensureFolders()
        try p.icc.write(to: u, options: .atomic)
    }

    /// Makes the profiles kept in the package known to `InkProfile.find`.
    func loadProfiles() {
        for f in (try? FileManager.default.contentsOfDirectory(atPath: assetsDirectory.path)) ?? [] where Self.isProfileFile(f) {
            if let d = try? Data(contentsOf: assetURL(f)) { InkProfile.register(d) }
        }
    }
}

// MARK: - Rendering

extension DocumentRenderer {
    /// A CMYK pixel layer's bitmap and strokes, drawn in each plane (`paintPicture`).
    func inkPaint(_ p: PaintContent, w: Int, h: Int, format: DocPixelFormat) -> CGImage? {
        guard let profile = format.space.ink else { return nil }
        let d = PhotonDocument(canvas: DocCanvas(width: w, height: h, colorSpace: format.space, bitDepth: format.bits))
        func one(_ plane: InkPlane) -> CGImage? {
            let r = planeRenderer(plane), pass = DocumentRenderPass(r, d, scale: 1, prefixCache: false)
            return r.paintBitmap(pass.numbers(p), w: w, h: h, format: pass.planeFormat, tile: { pass.planeTile($0) })
        }
        if profile.isLab { return one(.cmy).flatMap { InkBitmap(lab: $0).look(profile) } }
        guard let a = one(.cmy), let b = one(.k) else { return nil }
        return InkBitmap(cmy: a, k: b).look(profile)
    }
}

/// What the two passes of one render tell each other: a layer that mixes C, M, Y and K needs the
/// other plane's pictures. Each pass keeps its own before asking, so neither waits for the other.
final class InkShare {
    struct Key: Hashable { var plane: InkPlane, layer: UUID, what: String, visit: Int }
    var kept: [Key: [CIImage]] = [:]
}

extension DocumentRenderer {
    /// Both planes of a CMYK document, joined only when they are shown.
    func inkPicture(_ doc: PhotonDocument, scale: CGFloat, prefixCache: Bool) -> InkPicture {
        let doc = doc.composed(), share = InkShare()                 // the moment under the playhead (VideoTimeline.swift)
        func one(_ p: InkPlane) -> CIImage {
            let pass = DocumentRenderPass(planeRenderer(p), doc, scale: scale, prefixCache: prefixCache)
            pass.share = share
            return pass.numbers()
        }
        if doc.canvas.isLab { let n = one(.cmy); return InkPicture(cmy: n, k: n, profile: .lab) }
        return InkPicture(cmy: one(.cmy), k: one(.k), profile: doc.canvas.colorSpace.ink ?? .working)
    }

    /// The composite's inks (all layers, or `ids`), with their transparency.
    public func ink(_ doc: PhotonDocument, layers ids: Set<UUID>? = nil, scale: CGFloat = 1) -> InkPicture {
        guard let ids else { return inkPicture(doc, scale: scale, prefixCache: true) }
        var d = doc
        d.layers = Self.filter(doc.layers, ids)
        return inkPicture(d, scale: scale, prefixCache: false)
    }
}

extension DocumentRenderer {
    /// What `f` gives in each plane, together; nil when either has nothing.
    func inkPlanes(_ doc: PhotonDocument, scale: CGFloat, _ f: (DocumentRenderPass) -> CIImage?) -> InkPicture? {
        let share = InkShare()
        func one(_ p: InkPlane) -> CIImage? {
            let pass = DocumentRenderPass(planeRenderer(p), doc, scale: scale, prefixCache: false)
            pass.share = share
            return f(pass)
        }
        guard let c = one(.cmy), let k = doc.canvas.isLab ? c : one(.k) else { return nil }
        return InkPicture(cmy: c, k: k, profile: doc.canvas.colorSpace.ink ?? .working)
    }
}

extension DocumentRenderPass {
    /// A canvas rectangle (top-left) in this pass's pixels (y up).
    func pixels(_ r: CGRect) -> CGRect {
        CGRect(x: r.minX * s, y: (CGFloat(doc.canvas.height) - r.maxY) * s, width: r.width * s, height: r.height * s).integral
    }

    var plane: InkPlane? { r.plane }
    /// What a layer's paint is drawn in, in this plane.
    var planeFormat: DocPixelFormat { DocPixelFormat(space: isLab ? .lab : .sRGB, bits: doc.canvas.bitDepth) }
    var inks: InkProfile { space.ink ?? .working }

    /// This pass's pictures of layer `id` kept for the other plane, and the other's of the same ones.
    /// nil without a plane, or while this pass only runs to answer such a question.
    func cross(_ id: UUID, _ what: String, _ mine: [CIImage]) -> [CIImage]? {
        if isLab { return mine }                             // there is only this plane
        guard let plane, let share else { return nil }
        let tag = "\(id)\(what)"
        let visit = visits[tag, default: 0]
        visits[tag] = visit + 1
        share.kept[.init(plane: plane, layer: id, what: what, visit: visit)] = mine
        if let g = goal, g.layer == id, g.what == what, g.visit == visit { reachedGoal = true; return nil }
        let wanted = InkShare.Key(plane: plane.other, layer: id, what: what, visit: visit)
        if let hit = share.kept[wanted] { return hit }
        guard let root = r.root else { return nil }
        let pass = DocumentRenderPass(root.planeRenderer(plane.other), doc, scale: s, prefixCache: false)
        pass.share = share; pass.goal = wanted
        _ = pass.composite(doc.layers, onto: pass.clear)
        return share.kept[wanted]
    }

    /// The two planes of mine and the other's, in order.
    func planes(_ mine: CIImage, _ other: CIImage) -> InkPicture {
        plane == .k ? InkPicture(cmy: other, k: mine, profile: inks) : InkPicture(cmy: mine, k: other, profile: inks)
    }

    /// How the composite below layer `l` looks, as light: what a mask that reads the picture reads.
    func seen(_ acc: CIImage, _ l: DocLayer, _ what: String = "seen") -> CIImage {
        guard plane != nil else { return decode(acc) }
        guard let other = cross(l.id, what, [acc])?.first else { return DocKernels.decode(acc) }
        let p = planes(acc, other)
        return p.profile.look(cmy: p.cmy, k: p.k)
    }

    /// Whether a mask is worked out from the picture.
    func readsPicture(_ m: Mask) -> Bool {
        m.items.contains {
            switch $0.shape {
            case .subject, .sky, .background, .people, .object, .colorRange, .luminance: true
            default: false
            }
        }
    }

    /// A paint layer's items in this plane's numbers.
    func numbers(_ p: PaintContent) -> PaintContent {
        guard let plane else { return p }
        var out = p
        for i in out.items.indices {
            switch out.items[i] {
            case .stroke(var s):
                s.stroke.brush = s.stroke.brush?.on(plane, space, own: s.color)
                s.color = numbers(s.color)
                out.items[i] = .stroke(s)
            case .fill(var f): f.color = numbers(f.color); out.items[i] = .fill(f)
            case .gradient(var g): g.gradient = numbers(g.gradient); out.items[i] = .gradient(g)
            }
            if let c = out.items[i].channels { out.items[i].setExact(plane.channels(c)) }
        }
        return out
    }

    /// This plane of a pattern that has numbers of its own (InkPlaced.swift).
    func ownTile(_ p: PatternFill) -> CGImage? {
        guard let plane, !p.isBuiltIn else { return nil }
        let key = "own|\(p.patternID)|\(p.assetID ?? "")|\(plane)|\(isLab)" as NSString
        if let hit = cache.bitmaps.object(forKey: key) { return hit.image }
        guard let cg = PatternTiles.inks(p, plane, lab: isLab, assets: r.package.assetsDirectory) else { return nil }
        cache.bitmaps.setObject(.init(cg), forKey: key)
        return cg
    }

    /// A pattern's tile (sRGB) as this plane's numbers.
    func planeTile(_ p: PatternFill) -> CGImage? {
        if let own = ownTile(p) { return own }
        guard let tile = PatternTiles.tile(p, assets: r.package.assetsDirectory), let plane else { return nil }
        let key = "tile|\(p.patternID)|\(p.assetID ?? "")|\(space.rawValue)" as NSString
        if let hit = cache.bitmaps.object(forKey: key) { return hit.image }
        guard let cg = DocumentPixels.cgImage(DocKernels.decode(inks.separate(CIImage(cgImage: tile), plane)), .legacy) else { return tile }
        cache.bitmaps.setObject(.init(cg), forKey: key)
        return cg
    }

    // MARK: Adjustments

    /// What adjustment layer `l` makes of this plane of the composite below it.
    func inkAdjusted(_ a: Adjustment, _ l: DocLayer, _ acc: CIImage) -> CIImage {
        guard let plane else { return acc }
        if isLab { return labAdjusted(a, acc) }
        /// The K plane with one channel's settings.
        func own(_ a: Adjustment) -> CIImage { oneValue(adjustedNumbers(a, acc)) }
        /// Worked out on how the picture looks, then separated again.
        func onLook(_ f: (CIImage) -> CIImage) -> CIImage {
            encode(f(seen(acc, l).unpremultiplyingAlpha()).cropped(to: canvas).premultiplyingAlpha())
        }
        switch a {
        case .levels(let p):
            guard plane == .k else { return own(a) }
            var q = Levels(); q.rgb = p.rgb
            let black = p.black ?? LevelsChannel()
            q.red = black; q.green = black; q.blue = black
            return own(.levels(q))
        case .curves(let p):
            guard plane == .k else { return own(a) }
            var q = Curves(); q.rgb = p.rgb
            let black = p.black ?? Curves.identity
            q.red = black; q.green = black; q.blue = black
            return own(.curves(q))
        case .channelMixer(let m):
            guard let other = cross(l.id, "mix", [acc])?.first else { return acc }
            let p = planes(acc, other), rows = m.inkRows
            func v(_ i: Int) -> CIVector { CIVector(x: rows[i][0] / 100, y: rows[i][1] / 100, z: rows[i][2] / 100, w: rows[i][3] / 100) }
            let add = CIVector(x: rows[0][4] / 100, y: rows[1][4] / 100, z: rows[2][4] / 100, w: rows[3][4] / 100)
            return InkMixKernels.color("inkMixer").apply(extent: canvas, arguments: [p.cmy, p.k, v(0), v(1), v(2), v(3), add, plane == .k ? 1.0 : 0.0]) ?? acc
        case .selectiveColor(let sc):
            guard let other = cross(l.id, "selective", [acc])?.first else { return acc }
            let p = planes(acc, other)
            let t = (0..<9).map { i -> CIVector in
                let v = i < sc.cmyk.count && sc.cmyk[i].count == 4 ? sc.cmyk[i] : [0, 0, 0, 0]
                return CIVector(x: v[0] / 100, y: v[1] / 100, z: v[2] / 100, w: v[3] / 100)
            }
            return InkMixKernels.color("inkSelective").apply(extent: canvas, arguments: [p.cmy, p.k] + t + [sc.absolute ? 1.0 : 0.0, plane == .k ? 1.0 : 0.0]) ?? acc
        case .hueSaturation(let h):
            guard plane == .k else { return own(a) }
            // C, M and Y turn; K only takes Lightness, so black stays one ink
            var only = HueSaturation(); only.master.lightness = h.master.lightness
            return h.master.lightness == 0 ? acc : own(.hueSaturation(only))
        case .colorBalance, .photoFilter:
            return plane == .k ? acc : own(a)
        case .gradientMap, .threshold, .solidColor, .vibrance, .blackWhite, .exposure, .develop, .colorLookup:
            if case .colorLookup(let p) = a {
                return onLook { DocKernels.decode(ColorLookupRender.apply(p, to: DocKernels.encode($0), canvas: doc.canvas, package: r.package)) }
            }
            return onLook { a.apply(to: $0) }
        case .retouch(let rt):
            // the numbers are copied from place to place as they are
            let load = { (id: String) in self.r.planeFill(id, plane, self.inks) }
            let out = DocumentRenderer.placeFills(Retouch(strokes: rt.strokes).apply(to: DocKernels.decode(acc).unpremultiplyingAlpha(), load: load), rt.fills, load: load)
            return oneValue(DocKernels.encode(out.cropped(to: canvas).premultiplyingAlpha()))
        default:
            return own(a)
        }
    }

    /// The K plane's three values made one again.
    func oneValue(_ i: CIImage) -> CIImage {
        guard plane == .k else { return i }
        return (InkKernels.kernel("inkOne") as? CIColorKernel)?.apply(extent: i.extent, arguments: [i]) ?? i
    }

    // MARK: Blending that looks at all four inks

    /// Darker Color and Lighter Color: which of the two each pixel keeps, by all four inks together
    /// (1 = the layer's). nil for any other mode, and outside a CMYK document.
    func picked(_ l: DocLayer, _ src: CIImage, _ dst: CIImage, _ mode: BlendMode) -> CIImage? {
        guard plane != nil, !isLab, mode == .darkerColor || mode == .lighterColor else { return nil }
        guard let o = cross(l.id, "pick", [src, dst]), o.count == 2 else { return DocKernels.white(canvas) }
        let s = planes(src, o[0]), d = planes(dst, o[1])
        return InkMixKernels.color("inkPick").apply(extent: canvas, arguments: [s.cmy, s.k, d.cmy, d.k, mode == .darkerColor ? 1.0 : 0.0])
    }

    /// Blend If in a CMYK document: Gray reads all four inks, the others their own.
    func inkBlendIf(_ l: DocLayer, _ b: BlendIf, _ content: CIImage, _ below: CIImage) -> CIImage? {
        if isLab {                                          // Gray is Lightness
            var parts = [blendIfWeight(b, content, below: below)]
            if !b.gray.isDefault {
                var only = b; only.gray = BlendIf.Pair()
                var l = BlendIf(); l.red = b.gray
                parts = [only.isDefault ? nil : blendIfWeight(only, content, below: below), blendIfWeight(l, content, below: below)]
            }
            let on = parts.compactMap { $0 }
            return on.count == 2 ? DocKernels.maskMul(on[0], on[1]) : on.first
        }
        guard let o = cross(l.id, "blend-if", [content, below]), o.count == 2 else { return nil }
        let c = planes(content, o[0]), u = planes(below, o[1])
        func gray(_ p: InkPicture) -> CIImage { InkMixKernels.color("inkTogether").apply(extent: canvas, arguments: [p.cmy, p.k]) ?? p.cmy }
        var whole = BlendIf(); whole.gray = b.gray
        var three = b; three.gray = BlendIf.Pair(); three.black = BlendIf.Pair()
        var one = BlendIf(); one.red = b.black
        let parts = [(whole, gray(c), gray(u)), (three, c.cmy, u.cmy), (one, c.k, u.k)].filter { !$0.0.isDefault }
            .compactMap { blendIfWeight($0.0, $0.1, below: $0.2) }
        guard var m = parts.first else { return nil }
        for p in parts.dropFirst() { m = DocKernels.maskMul(m, p) }
        return m
    }
}

extension DocumentRenderer {
    /// A Remove patch (an RGB picture) in a plane's numbers, as the light sRGB's curve makes of them.
    func planeFill(_ file: String, _ plane: InkPlane, _ inks: InkProfile) -> CIImage? {
        if let b = package.inkBitmap(file) { return DocKernels.decode(LayerRaster.encoded(b[plane])) }
        return fileImage(package.assetURL(file), raw: false).map { DocKernels.decode(inks.separate($0, plane)) }
    }
}

extension ChannelMixer {
    /// The rows a CMYK document uses: C, M, Y, K output, each from C, M, Y, K and a constant, percent.
    public var inkRows: [[Double]] {
        let same = (0..<4).map { o in (0..<5).map { $0 == o ? 100.0 : 0 } }
        guard let inks, inks.count == 4, inks.allSatisfy({ $0.count == 5 }) else { return monochrome ? [[0, 0, 0, 0, 0], [0, 0, 0, 0, 0], [0, 0, 0, 0, 0], [40, 40, 20, 100, 0]] : same }
        return monochrome ? [[0, 0, 0, 0, 0], [0, 0, 0, 0, 0], [0, 0, 0, 0, 0], inks[3]] : inks
    }
}

enum InkMixKernels {
    static let source = """
    #include <CoreImage/CoreImage.h>
    using namespace metal;
    static float4 inksOf(coreimage::sample_t c, coreimage::sample_t k) { return 1.0 - float4(c.rgb, k.r) / max(c.a, 1e-6); }
    static float4 planeOf(float4 ink, float a, float plane) {
        float4 n = 1.0 - clamp(ink, 0.0, 1.0);
        return float4((plane > 0.5 ? float3(n.a) : n.rgb) * a, a);
    }

    [[stitchable]] float4 inkMixer(coreimage::sample_t c, coreimage::sample_t k, float4 rc, float4 rm, float4 ry, float4 rk, float4 add, float plane) {
        if (c.a <= 0.0) { return float4(0.0); }
        float4 i = inksOf(c, k);
        return planeOf(float4(dot(rc, i), dot(rm, i), dot(ry, i), dot(rk, i)) + add, c.a, plane);
    }

    // The ranges are the RGB kernel's (Adjustments.swift), read from all four inks together; the change
    // goes to each ink, a share of it (Relative) or outright (Absolute).
    [[stitchable]] float4 inkSelective(coreimage::sample_t c, coreimage::sample_t k, float4 tR, float4 tY, float4 tG, float4 tC, float4 tB,
                                       float4 tM, float4 tW, float4 tN, float4 tK, float absolute, float plane) {
        if (c.a <= 0.0) { return float4(0.0); }
        float4 i = clamp(inksOf(c, k), 0.0, 1.0);
        float3 p = (1.0 - i.rgb) * (1.0 - i.a);
        float mx = max(p.r, max(p.g, p.b)), mn = min(p.r, min(p.g, p.b)), md = p.r + p.g + p.b - mx - mn;
        float wPrim = mx - md, wSec = md - mn;
        float4 t = float4(0.0);
        if (p.r >= p.g && p.r >= p.b) t += tR * wPrim; else if (p.g >= p.b) t += tG * wPrim; else t += tB * wPrim;
        if (p.b <= p.r && p.b <= p.g) t += tY * wSec; else if (p.r <= p.g && p.r <= p.b) t += tC * wSec; else t += tM * wSec;
        t += tW * max(mn - 0.5, 0.0) * 2.0 + tK * max(0.5 - mx, 0.0) * 2.0 + tN * (1.0 - (abs(mx - 0.5) + abs(mn - 0.5)));
        return planeOf(i + t * (absolute > 0.5 ? float4(1.0) : i), c.a, plane);
    }

    [[stitchable]] float4 inkPick(coreimage::sample_t sc, coreimage::sample_t sk, coreimage::sample_t dc, coreimage::sample_t dk, float darker) {
        float s = dot(inksOf(sc, sk), float4(1.0)), d = dc.a > 0.0 ? dot(inksOf(dc, dk), float4(1.0)) : 0.0;
        float v = (darker > 0.5 ? s > d : s < d) ? 1.0 : 0.0;
        return float4(v, v, v, 1.0);
    }

    [[stitchable]] float4 inkKeep(coreimage::sample_t s, float3 on) { return float4(mix(float3(s.a), s.rgb, on), s.a); }

    // Rounding in a filter leaves no trace of an ink that wasn't there (under a 0.3% of one).
    [[stitchable]] float4 inkClean(coreimage::sample_t s) { return float4(select(s.rgb, float3(s.a), float3(s.a) - s.rgb < 0.003 * s.a), s.a); }

    [[stitchable]] float4 inkTogether(coreimage::sample_t c, coreimage::sample_t k) { return float4(c.rgb * (k.r / max(k.a, 1e-6)), c.a); }

    // The layer where `pick` is white, what is below elsewhere, composited as docBlend does.
    [[stitchable]] float4 inkBlendPicked(coreimage::sample_t dst, coreimage::sample_t src, coreimage::sample_t mask, coreimage::sample_t pick, float opacity) {
        float as = src.a * clamp(mask.r * opacity, 0.0, 1.0), ab = dst.a;
        if (as <= 0.0) { return dst; }
        float3 Cs = src.rgb / max(src.a, 1e-6), Cb = ab > 0.0 ? dst.rgb / ab : float3(0.0);
        float3 B = pick.r > 0.5 ? Cs : Cb;
        return float4(as * (1.0 - ab) * Cs + ab * (1.0 - as) * Cb + as * ab * B, as + ab * (1.0 - as));
    }
    """
    nonisolated(unsafe) private static var compiled: [String: CIColorKernel] = [:]
    private static let lock = NSLock()
    static func color(_ name: String) -> CIColorKernel {
        lock.lock(); defer { lock.unlock() }
        if let k = compiled[name] { return k }
        guard let k = (try? CIKernel.kernels(withMetalString: "// photon ink mix kernel: \(name)\n" + source))?.first(where: { $0.name == name }) as? CIColorKernel else {
            fatalError("Ink kernel \(name) failed to compile")
        }
        compiled[name] = k
        return k
    }
}
