import CoreGraphics
import CoreImage
import Foundation
import ImageIO

// Edit ▸ Convert to Profile… and Edit ▸ Assign Profile… for Compose documents.
//
// Layers hold absolute colours (Core Image's linear working space); the document's profile
// (`DocCanvas.colorSpace`) is the space its numbers are written in and composited in. So:
// - Convert to Profile changes the profile and keeps each layer's own colours, except the ones
//   outside the new gamut, which clip. Compositing works on the document's numbers, so what is
//   worked out from them changes with the profile, as in Photoshop: blend modes other than Normal,
//   layers and masks that are partly see-through, soft edges, adjustment layers, filters. A flat
//   picture keeps its look; Flatten Image to Preserve Appearance flattens first to keep a layered
//   one's. Image layers (smart objects) keep their own colours, so converting back to a wider
//   profile brings them back, as Photoshop's smart objects do.
// - Between an RGB profile and a grey one it is Image ▸ Mode ▸ Grayscale or RGB Color
//   (DocumentGrayscale.swift).
// - Assign Profile keeps the numbers and changes the look: every colour the document holds is
//   re-read in the new profile (pixel layers' bitmaps are re-tagged, colours of text, shapes,
//   fills, paint and layer styles are recomputed, image layers carry the re-reading as a step).
//
// Rendering intents (Photoshop's Conversion Options, Adobe ACE engine). The four profiles are
// matrix/TRC profiles: they have no perceptual or saturation tables (no AToB0/AToB2), so ICC
// colour management, ACE included, gives Perceptual and Saturation the Relative Colorimetric
// result. Adobe doesn't document this for Photoshop; it is the ICC rule for matrix profiles and
// what users report from Photoshop (ProPhoto → sRGB Perceptual = Relative). Black Point
// Compensation changes nothing between them: each has its black at 0 (L* 0).
// Absolute Colorimetric skips white-point adaptation: XYZ is scaled by the source profile's media
// white over the destination's (ICC.1:2001's absolute transform). Photoshop's sRGB IEC61966-2.1
// and Adobe RGB (1998) are ICC v2 profiles whose media white is D65; ProPhoto RGB's is D50; Display
// P3 (Apple's, ICC v4) records D50 as every v4 profile does, so to and from it Absolute gives the
// Relative result. So an sRGB document converted to ProPhoto with Absolute Colorimetric turns
// blue (paper white D65 shown against D50), and ProPhoto to sRGB turns yellow.
//
// Convert rewrites pixel layers' bitmaps in the new profile at the document's depth (colours
// outside its gamut clip, as Photoshop's pixels do; 8-bit documents dither with Use Dither) and
// clips the colours text, shapes, fills, paint and styles hold to the new gamut too.

/// One Assign Profile step on an image layer: its colours, written as numbers in `from`, re-read
/// as numbers in `to`.
public struct ColorReinterpretation: Codable, Equatable, Hashable, Sendable {
    public var from: DocColorSpace
    public var to: DocColorSpace
    /// Convert to Profile with Absolute Colorimetric instead (an image layer keeps its own
    /// colours but takes the white-point shift from `from`'s media white to `to`'s).
    public var absolute: Bool?
    /// Image ▸ Mode ▸ RGB Color on a Grayscale document instead: the picture stays grey.
    public var gray: Bool?
    /// Assigned in a 32 Bits/Channel document: the numbers read anew are light, with no curve.
    public var light: Bool?
    public init(from: DocColorSpace, to: DocColorSpace, absolute: Bool? = nil, light: Bool? = nil) {
        self.from = from; self.to = to; self.absolute = absolute; self.light = light
    }
    static func gray(from: DocColorSpace, to: DocColorSpace) -> ColorReinterpretation {
        var s = ColorReinterpretation(from: from, to: to)
        s.gray = true
        return s
    }

    /// `steps` with `s` added: a step that continues the last one joins it (sRGB→P3 then P3→Adobe
    /// is sRGB→Adobe), and one that comes back to where it started cancels out. nil = no steps.
    public static func appending(_ s: ColorReinterpretation, to steps: [ColorReinterpretation]?) -> [ColorReinterpretation]? {
        var out = steps ?? []
        if s.gray == true, out.last?.gray == true { return out }
        if let last = out.last, last.to == s.from, last.absolute == s.absolute, last.light == s.light, last.gray != true, s.gray != true {
            out[out.count - 1] = ColorReinterpretation(from: last.from, to: s.to, absolute: s.absolute, light: s.light)
        } else {
            out.append(s)
        }
        out.removeAll { $0.gray != true && ($0.from == $0.to || ($0.absolute == true && DocumentColorProfile.whiteShift(from: $0.from, to: $0.to) == nil)) }
        return out.isEmpty ? nil : out
    }

    /// A linear working-space image re-read through `steps`.
    public static func apply(_ img: CIImage, _ steps: [ColorReinterpretation]?) -> CIImage {
        guard let steps, !steps.isEmpty else { return img }
        var out = img
        for s in steps where s.from != s.to || s.gray == true {
            if let a = s.from.ink, let b = s.to.ink {               // the same inks on another profile's paper
                let p = out.ink(as: a)
                out = b.look(cmy: p.cmy, k: p.k)
                continue
            }
            if s.gray == true || s.from.isGray { out = DocumentColorProfile.apply(Array(repeating: GrayProfile.weights, count: 3), out) }
            if s.gray == true { continue }
            if s.absolute == true {
                if let m = DocumentColorProfile.whiteShift(from: s.from, to: s.to) { out = DocumentColorProfile.apply(m, out) }
                continue
            }
            if s.light == true, s.from.isGray { continue }                       // light has no gamma to read differently
            guard let numbers = out.matchedFromWorkingSpace(to: s.light == true ? s.from.lightSpace : s.from.cgSpace),
                  let back = numbers.matchedToWorkingSpace(from: s.light == true ? s.to.lightSpace : s.to.cgSpace) else { continue }
            out = back
        }
        return out
    }
}

/// Photoshop's Conversion Options ▸ Intent.
public enum RenderingIntent: String, Codable, CaseIterable, Sendable {
    case perceptual, saturation, relativeColorimetric, absoluteColorimetric
    public var label: String {
        switch self {
        case .perceptual: "Perceptual"
        case .saturation: "Saturation"
        case .relativeColorimetric: "Relative Colorimetric"
        case .absoluteColorimetric: "Absolute Colorimetric"
        }
    }
    /// What this intent does between the matrix profiles Photon has: Perceptual and Saturation
    /// give the Relative Colorimetric result (see the note at the top of the file).
    public var effective: RenderingIntent { self == .absoluteColorimetric ? .absoluteColorimetric : .relativeColorimetric }

    public static func parse(_ s: String) -> RenderingIntent? {
        let k = s.lowercased().replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "-", with: "").replacingOccurrences(of: "_", with: "")
        switch k {
        case "perceptual": return .perceptual
        case "saturation": return .saturation
        case "relative", "relativecolorimetric": return .relativeColorimetric
        case "absolute", "absolutecolorimetric": return .absoluteColorimetric
        default: return nil
        }
    }
}

extension DocColorSpace {
    /// The profile a Core Graphics colour space is, if it is one of these.
    public static func matching(_ cs: CGColorSpace?) -> DocColorSpace? {
        guard let cs else { return nil }
        if cs.model == .cmyk { return (cs.copyICCData() as Data?).flatMap(InkProfile.register).map { .cmyk($0.id) } }
        if let n = cs.name {
            let pairs: [(CFString, DocColorSpace)] = [
                (CGColorSpace.sRGB, .sRGB), (CGColorSpace.extendedSRGB, .sRGB), (CGColorSpace.displayP3, .displayP3),
                (CGColorSpace.extendedDisplayP3, .displayP3), (CGColorSpace.adobeRGB1998, .adobeRGB), (CGColorSpace.rommrgb, .proPhotoRGB),
                (CGColorSpace.genericGrayGamma2_2, .grayGamma22), (CGColorSpace.extendedGray, .grayGamma22),
            ]
            if let hit = pairs.first(where: { $0.0 == n }) { return hit.1 }
        }
        return (cs.copyICCData() as Data?).flatMap(matching(icc:))
    }

    /// The profile an embedded ICC profile describes (by its description), if it is one of these.
    public static func matching(icc: Data) -> DocColorSpace? {
        if icc.count > 20, icc[icc.startIndex + 16..<icc.startIndex + 20].elementsEqual("CMYK".utf8) { return InkProfile.register(icc).map { .cmyk($0.id) } }
        let head = icc.prefix(4096)
        // descriptions are ASCII (desc) or UTF-16 (mluc): read both ways
        let s = String(decoding: head, as: UTF8.self) + String(decoding: head.filter { $0 != 0 }, as: UTF8.self)
        if s.contains("Gray Gamma 2.2") { return .grayGamma22 }           // Photoshop's, and Apple's Generic one
        if s.contains("Gray Gamma 1.8") || s.contains("Generic Gray Profile") { return .grayGamma18 }
        if s.contains("Display P3") { return .displayP3 }
        if s.contains("Adobe RGB (1998)") || s.contains("AdobeRGB") { return .adobeRGB }
        if s.contains("ProPhoto") || s.contains("ROMM") { return .proPhotoRGB }
        if s.contains("sRGB") { return .sRGB }
        return nil
    }

    /// Parses "sRGB", "displayP3" / "p3" / "Display P3", "adobeRGB" / "Adobe RGB (1998)", "proPhotoRGB" / "prophoto".
    public static func parse(_ s: String) -> DocColorSpace? {
        let k = s.lowercased().filter { $0.isLetter || $0.isNumber }
        switch k {
        case "srgb", "srgbiec6196621": return .sRGB
        case "displayp3", "p3": return .displayP3
        case "adobergb", "adobergb1998", "adobe": return .adobeRGB
        case "prophotorgb", "prophoto", "rommrgb", "romm": return .proPhotoRGB
        case "graygamma22", "greygamma22", "gray", "grey": return .grayGamma22
        case "graygamma18", "greygamma18": return .grayGamma18
        case "cmyk", "workingcmyk": return .workingCMYK
        case "lab", "labcolor", "labcolour": return .lab
        default:
            if let v = DocColorSpace(rawValue: s), v.isCMYK { return v }
            return InkProfile.installed().first { $0.name.lowercased().filter { $0.isLetter || $0.isNumber } == k }.map { .cmyk($0.id) }
        }
    }
}

public enum DocumentColorProfile {
    /// Edit ▸ Convert to Profile: the document's profile becomes `profile` and its layers' colours
    /// stay (with Absolute Colorimetric, white shifts); blending and adjustments then work on the
    /// new numbers, so a layered picture's look can change (see the note at the top of the file). Pixel
    /// layers' bitmaps are rewritten in `profile` (clipping to its gamut); `dither` applies to
    /// 8-bit documents (Use Dither). `flatten` (Flatten Image to Preserve Appearance) flattens it
    /// first. Black Point Compensation is accepted for the dialog's sake: it changes nothing here.
    public static func convert(_ doc: inout PhotonDocument, to profile: DocColorSpace,
                               intent: RenderingIntent = .relativeColorimetric, blackPointCompensation: Bool = true,
                               dither: Bool = true, flatten: Bool = false, renderer: DocumentRenderer) throws {
        guard profile != doc.canvas.colorSpace || flatten else { return }
        if doc.canvas.isFloat, profile.hasPlanes { throw FloatDocumentError.mode(profile.modeCommand) }
        let float = doc.canvas.isFloat                                  // light: no gamut to end at
        if doc.canvas.special != nil, doc.canvas.colorSpace.modeName != profile.modeName { try SpecialModes.leave(&doc, for: profile, renderer: renderer) }
        let dither = dither && !doc.canvas.isFlat
        if flatten, needsFlattening(doc) { try DocumentLayerOps.flatten(in: &doc, renderer: renderer) }
        let old = doc.canvas.colorSpace
        guard profile != old else { return }
        let crossing = old.modeName != profile.modeName                 // DocumentGrayscale.swift, InkMode.swift
        if crossing { DocumentMode.dropAdjustments(&doc, notIn: profile) }
        if crossing, old.hasPlanes || profile.hasPlanes { try settleChannelStrokes(&doc, renderer: renderer) }
        let shift = old.hasPlanes || profile.hasPlanes ? nil : intent.effective == .absoluteColorimetric ? whiteShift(from: old, to: profile) : nil
        let format = DocPixelFormat(space: profile, bits: doc.canvas.bitDepth)
        let package = renderer.package
        var rewritten: [String: String] = [:]
        func rewrite(_ id: String) throws -> String {
            if let hit = rewritten[id] { return hit }
            if old.hasPlanes || profile.hasPlanes {
                guard let new = try InkMode.converted(id, from: old, to: profile, bits: format.bits, intent: intent, blackPoint: blackPointCompensation,
                                                      dither: dither, package: package) else { return id }
                rewritten[id] = new
                return new
            }
            guard var img = CIImage(contentsOf: package.assetURL(id)) else { return id }
            img = img.transformed(by: CGAffineTransform(translationX: -img.extent.minX, y: -img.extent.minY))
            if let g = float ? old.gray.map({ _ in GrayProfile.linear }) : old.gray { img = g.decode(g.encode(img)) }
            if let shift { img = apply(shift, img) }
            guard let cg = convertedBitmap(img, format, dither: dither, gray: old.isGray) else { return id }
            let new = try package.addAsset(image: cg, format: format)
            rewritten[id] = new
            return new
        }
        let colour: (RGB) -> RGB = { c in
            if old.hasPlanes || profile.hasPlanes { return InkMode.converted(c, from: old, to: profile, intent: intent, blackPoint: blackPointCompensation) }
            if float {
                let c = old.isGray ? DocumentPixels.compositorColor(light: DocumentPixels.lightNumbers(c, in: old), from: old) : c
                return DocumentPixels.compositorColor(light: DocumentPixels.lightNumbers(shift.map { apply($0, c) } ?? c, in: profile), from: profile)
            }
            let c = old.gray.map { $0.color($0.numbers(c)) } ?? c
            let shifted = shift.map { apply($0, c) } ?? c
            return DocumentPixels.compositorColor(DocumentPixels.documentNumbers(shifted, in: profile), from: profile)
        }
        if var t = doc.canvas.colorTable {
            t.colors = t.colors.map { PaletteColor(DocumentPixels.documentNumbers(colour(DocumentPixels.compositorColor($0.rgb, from: old)), in: profile)) }
            doc.canvas.special = .indexed(t)
        }
        let step = shift == nil ? nil : ColorReinterpretation(from: old, to: profile, absolute: true)
        var cross = crossing ? GrayCrossing(from: old, to: profile, color: colour, package: package) : nil
        func fix(_ l: inout DocLayer) throws {
            try l.generative?.rewriteAssets(rewrite)
            if !l.styles.isEmpty { l.styles = try recolour(l.styles, colour) }
            try cross?.layer(&l)
            switch l.content {
            case .image(var i):
                if crossing, old.isGray {
                    i.reinterpret = ColorReinterpretation.appending(.gray(from: old, to: profile), to: i.reinterpret); l.content = .image(i)
                }
                if let step { i.reinterpret = ColorReinterpretation.appending(step, to: i.reinterpret); l.content = .image(i) }
            case .paint(var p):
                if let a = p.bitmapAssetID { p.bitmapAssetID = try rewrite(a) }
                p.items = try recolour(p.items, colour)
                for k in p.items.indices {
                    if let a = p.items[k].sourceAssetID { p.items[k].sourceAssetID = try rewrite(a) }
                }
                l.content = .paint(p)
            case .text(var t) where t.psd != nil:
                try t.changingPSDPixels(rewrite) { $0 = try recolour($0, colour) }
                l.content = .text(t)
            case .shape(var s) where s.psd != nil:
                try s.changingPSDPixels(rewrite) { $0 = try recolour($0, colour) }
                l.content = .shape(s)
            case .fill, .text, .shape:
                l.content = try recolour(l.content, colour)
            case .group(var g):
                for k in g.children.indices { try fix(&g.children[k]) }
                l.content = .group(g)
            case .adjustment:
                break
            }
        }
        for k in doc.layers.indices { try fix(&doc.layers[k]) }
        if cross != nil {
            for k in doc.comps.indices { try cross?.comp(&doc.comps[k]) }
            if var s = doc.lastState { try cross?.comp(&s); doc.lastState = s }
            for k in (doc.animation?.frames ?? []).indices {
                var c = LayerComp(states: doc.animation!.frames[k].layers)
                try cross?.comp(&c)
                doc.animation!.frames[k].layers = c.layers
            }
            for k in (doc.video?.tracks ?? []).indices {
                guard let l = doc.layer(doc.video!.tracks[k].id) else { continue }
                for n in doc.video!.tracks[k].style.indices {
                    var s = LayerComp.State(l)
                    s.styles = doc.video!.tracks[k].style[n].value
                    var c = LayerComp(states: [s])
                    try cross?.comp(&c)
                    doc.video!.tracks[k].style[n].value = c.layers[0].styles
                }
            }
            if var s = doc.compLook { try cross?.comp(&s); doc.compLook = s }
        }
        doc.canvas.colorSpace = profile
        package.inkProfile = profile.ink
        renderer.invalidate()
    }

    /// Strokes on some channels only (Red, or Lightness) mean nothing in a mode with other channels:
    /// their layers become plain bitmaps, which convert as they look.
    private static func settleChannelStrokes(_ doc: inout PhotonDocument, renderer: DocumentRenderer) throws {
        for l in doc.allLayers {
            guard case .paint(let p) = l.content, p.items.contains(where: { if case .stroke(let s) = $0 { s.channels != nil } else { $0.channels != nil } }) else { continue }
            let filters = l.filters, mask = l.filterMask
            doc.update(l.id) { $0.filters = []; $0.filterMask = nil }
            try LayerRasterize.bake(l.id, in: &doc, renderer: renderer)
            doc.update(l.id) { $0.filters = filters; $0.filterMask = mask }
        }
    }

    /// A linear image as a stored bitmap in `f`; 8-bit with `dither` goes through 16 bits and
    /// `DocumentPixels.eightBit`.
    /// `gray`: the picture is grey, so its channels dither as one.
    static func convertedBitmap(_ img: CIImage, _ f: DocPixelFormat, dither: Bool, gray: Bool = false) -> CGImage? {
        guard f.bits == 8, dither else { return DocumentPixels.cgImage(img, f) }
        guard let sixteen = DocumentPixels.cgImage(img, DocPixelFormat(space: f.space, bits: 16)) else { return nil }
        return DocumentPixels.eightBit(sixteen, space: f.space, dither: true, gray: gray)
    }

    // MARK: Absolute Colorimetric

    /// The media white point each profile records (XYZ, Y = 1), as Photoshop's profiles do.
    static func mediaWhite(_ p: DocColorSpace) -> (Double, Double, Double) {
        switch p {
        case .sRGB, .adobeRGB: (0.9505, 1, 1.0891)       // ICC v2, D65
        case .proPhotoRGB, .displayP3: d50               // D50 (Display P3 is ICC v4: always D50)
        case .grayGamma22, .grayGamma18, .cmyk, .lab: d50
        }
    }
    static let d50 = (0.9642, 1.0, 0.8249)

    /// Linear sRGB → XYZ (D50, Bradford-adapted), rows.
    static let toXYZ: [[Double]] = [[0.4360747, 0.3850649, 0.1430804], [0.2225045, 0.7168786, 0.0606169], [0.0139322, 0.0971045, 0.7141733]]

    /// Absolute Colorimetric's change from `from` to `to` on linear sRGB values (a 3×3 matrix,
    /// rows), or nil when their media whites are the same (Absolute = Relative).
    public static func whiteShift(from: DocColorSpace, to: DocColorSpace) -> [[Double]]? {
        let a = mediaWhite(from), b = mediaWhite(to)
        let s = [a.0 / b.0, a.1 / b.1, a.2 / b.2]
        guard s.contains(where: { abs($0 - 1) > 1e-6 }) else { return nil }
        let inv = invert(toXYZ)
        var m = [[Double]](repeating: [0, 0, 0], count: 3)
        for i in 0..<3 { for j in 0..<3 { m[i][j] = (0..<3).reduce(0) { $0 + inv[i][$1] * s[$1] * toXYZ[$1][j] } } }
        return m
    }

    static func invert(_ m: [[Double]]) -> [[Double]] {
        let a = m[0][0], b = m[0][1], c = m[0][2], d = m[1][0], e = m[1][1], f = m[1][2], g = m[2][0], h = m[2][1], i = m[2][2]
        let A = e * i - f * h, B = -(d * i - f * g), C = d * h - e * g
        let det = a * A + b * B + c * C
        return [[A / det, -(b * i - c * h) / det, (b * f - c * e) / det],
                [B / det, (a * i - c * g) / det, -(a * f - c * d) / det],
                [C / det, -(a * h - b * g) / det, (a * e - b * d) / det]]
    }

    /// `m` on a linear working-space image.
    static func apply(_ m: [[Double]], _ img: CIImage) -> CIImage {
        img.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: m[0][0], y: m[0][1], z: m[0][2], w: 0),
            "inputGVector": CIVector(x: m[1][0], y: m[1][1], z: m[1][2], w: 0),
            "inputBVector": CIVector(x: m[2][0], y: m[2][1], z: m[2][2], w: 0),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
            "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 0),
        ])
    }

    /// `m` on a colour's numbers (gamma-encoded extended sRGB).
    static func apply(_ m: [[Double]], _ c: RGB) -> RGB {
        func dec(_ v: Double) -> Double { let a = abs(v); return (a <= 0.04045 ? a / 12.92 : pow((a + 0.055) / 1.055, 2.4)) * (v < 0 ? -1 : 1) }
        func enc(_ v: Double) -> Double { let a = abs(v); return (a <= 0.0031308 ? a * 12.92 : 1.055 * pow(a, 1 / 2.4) - 0.055) * (v < 0 ? -1 : 1) }
        let l = [dec(c.r), dec(c.g), dec(c.b)]
        let o = m.map { row in row[0] * l[0] + row[1] * l[1] + row[2] * l[2] }
        return RGB(enc(o[0]), enc(o[1]), enc(o[2]))
    }

    /// True when Flatten Image would change the layer list (more than one layer, or one that isn't
    /// the Background).
    public static func needsFlattening(_ doc: PhotonDocument) -> Bool {
        doc.layers.count > 1 || doc.layers.first.map { !$0.isBackground } ?? false
    }

    /// Edit ▸ Assign Profile: the document's numbers stay, read in `profile` from now on, so its
    /// look changes. Pixel layers' bitmaps are re-tagged (new assets in `package`).
    /// The profile has to be one of the document's mode, as in Photoshop: a grey one for Grayscale.
    public static func assign(_ doc: inout PhotonDocument, to profile: DocColorSpace, package: DocumentPackage) throws {
        let old = doc.canvas.colorSpace
        guard profile != old else { return }
        guard profile.modeName == old.modeName else { throw WrongMode(profile: profile) }
        let float = doc.canvas.isFloat
        let step = ColorReinterpretation(from: old, to: profile, light: float ? true : nil)
        var retagged: [String: String] = [:]
        func retag(_ id: String) throws -> String {
            if let hit = retagged[id] { return hit }
            if package.inkBitmap(id) != nil { return id }
            if float {
                let f = DocPixelFormat(space: profile, bits: 32)
                guard let cg = package.bitmap(id), let out = DocumentPixels.cgImage(ColorReinterpretation.apply(DocumentPixels.light(cg), [step]), f) else { return id }
                let new = try package.addAsset(image: out, format: f)
                retagged[id] = new
                return new
            }
            guard let cg = package.bitmap(id),
                  let out = reinterpret(cg, from: old, as: profile, bits: doc.canvas.bitDepth) else { return id }
            let new = try package.addAsset(image: out, format: DocPixelFormat(space: profile, bits: doc.canvas.bitDepth))
            retagged[id] = new
            return new
        }
        // the inks stay as they are; only their look is another
        let colour: (RGB) -> RGB = { c in
            if float { return DocumentPixels.compositorColor(light: DocumentPixels.lightNumbers(c, in: old), from: profile) }
            return old.ink.flatMap { a in profile.ink.map { $0.color(a.ink(c)) } } ?? reinterpret(c, from: old, as: profile)
        }
        func fix(_ l: inout DocLayer) throws {
            try l.generative?.rewriteAssets(retag)
            if !l.styles.isEmpty { l.styles = try recolour(l.styles, colour) }
            switch l.content {
            case .image(var i):
                i.reinterpret = ColorReinterpretation.appending(step, to: i.reinterpret)
                l.content = .image(i)
            case .paint(var p):
                if let a = p.bitmapAssetID { p.bitmapAssetID = try retag(a) }
                p.items = try recolour(p.items, colour)
                for k in p.items.indices {
                    if let a = p.items[k].sourceAssetID { p.items[k].sourceAssetID = try retag(a) }
                }
                l.content = .paint(p)
            case .text(var t) where t.psd != nil:
                try t.changingPSDPixels(retag) { $0 = try recolour($0, colour) }
                l.content = .text(t)
            case .shape(var s) where s.psd != nil:
                try s.changingPSDPixels(retag) { $0 = try recolour($0, colour) }
                l.content = .shape(s)
            case .fill, .text, .shape:
                l.content = try recolour(l.content, colour)
            case .group(var g):
                for k in g.children.indices { try fix(&g.children[k]) }
                l.content = .group(g)
            case .adjustment:
                break
            }
        }
        for k in doc.layers.indices { try fix(&doc.layers[k]) }
        doc.canvas.colorSpace = profile
        package.inkProfile = profile.ink
    }

    public struct WrongMode: LocalizedError {
        public let profile: DocColorSpace
        public var errorDescription: String? {
            profile.isCMYK ? "\(profile.profileName) is a CMYK profile: only a CMYK document can have it assigned."
                : profile.isGray ? "\(profile.profileName) is a grey profile: only a Grayscale document can have it assigned."
                : "\(profile.profileName) is an RGB profile: only an RGB document can have it assigned."
        }
    }

    // MARK: Re-reading colours

    static let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
    static let extendedSRGB = CGColorSpace(name: CGColorSpace.extendedSRGB)!

    /// A colour (the compositor's numbers, as layers keep them) whose numbers in `from` are re-read
    /// in `to`, back as the compositor's numbers (outside 0…1 when sRGB can't hold the result).
    public static func reinterpret(_ c: RGB, from: DocColorSpace, as to: DocColorSpace) -> RGB {
        guard from != to else { return c }
        if let f = from.gray, let t = to.gray { return t.color(f.numbers(c)) }
        let a = CGColor(colorSpace: extendedSRGB, components: [CGFloat(c.r), CGFloat(c.g), CGFloat(c.b), 1])
        guard let n = a?.converted(to: from.cgSpace, intent: .relativeColorimetric, options: nil)?.components, n.count >= 3,
              let b = CGColor(colorSpace: to.cgSpace, components: [n[0], n[1], n[2], 1]),
              let e = b.converted(to: extendedSRGB, intent: .relativeColorimetric, options: nil)?.components, e.count >= 3 else { return c }
        return RGB(Double(e[0]), Double(e[1]), Double(e[2]))
    }

    /// A bitmap's numbers in `from`, tagged `to` (an 8- or 16-bit copy).
    public static func reinterpret(_ cg: CGImage, from: DocColorSpace, as to: DocColorSpace, bits: Int = 8) -> CGImage? {
        let w = cg.width, h = cg.height, b = DocCanvas.validDepth(bits)
        let info = CGImageAlphaInfo.premultipliedLast.rawValue | (b == 16 ? CGBitmapInfo.byteOrder16Little.rawValue : 0)
        guard w > 0, h > 0,
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: b, bytesPerRow: 0, space: from.cgSpace,
                                  bitmapInfo: info) else { return nil }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()?.copy(colorSpace: to.cgSpace)
    }

    /// `value` with every colour in it (any {r, g, b} it encodes) passed through `f`.
    static func recolour<T: Codable>(_ value: T, _ f: (RGB) -> RGB) throws -> T {
        let data = try JSONEncoder().encode(value)
        let tree = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        func walk(_ x: Any) -> Any {
            if let d = x as? [String: Any] {
                if d.count == 3 || (d.count == 4 && d["ink"] != nil), let r = (d["r"] as? NSNumber)?.doubleValue, let g = (d["g"] as? NSNumber)?.doubleValue,
                   let b = (d["b"] as? NSNumber)?.doubleValue {
                    let own = (d["ink"] as? [NSNumber]).flatMap { $0.count == 4 ? Ink($0[0].doubleValue, $0[1].doubleValue, $0[2].doubleValue, $0[3].doubleValue) : nil }
                    let c = f(RGB(RGB(r, g, b), ink: own))
                    var out: [String: Any] = ["r": c.r, "g": c.g, "b": c.b]
                    if let i = c.ink { out["ink"] = i.values }
                    return out
                }
                return d.mapValues(walk)
            }
            if let a = x as? [Any] { return a.map(walk) }
            return x
        }
        let out = try JSONSerialization.data(withJSONObject: walk(tree), options: [.fragmentsAllowed])
        return try JSONDecoder().decode(T.self, from: out)
    }
}
