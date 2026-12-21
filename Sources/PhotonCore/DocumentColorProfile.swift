import CoreGraphics
import CoreImage
import Foundation
import ImageIO

// Edit ▸ Convert to Profile… and Edit ▸ Assign Profile… for Compose documents.
//
// The compositor keeps colours absolute (Core Image's linear working space); the document's
// profile (`DocCanvas.colorSpace`) is the space its numbers are written in. So:
// - Convert to Profile changes the profile and keeps the look: only the label changes, and colours
//   outside the new gamut clip wherever the numbers are written (screen, export, PSD, Info).
//   Image layers (smart objects) keep their own colours, so converting back to a wider profile
//   brings them back, as Photoshop's smart objects do. Flatten Image to Preserve Appearance
//   flattens first.
// - Assign Profile keeps the numbers and changes the look: every colour the document holds is
//   re-read in the new profile (pixel layers' bitmaps are re-tagged, colours of text, shapes,
//   fills, paint and layer styles are recomputed, image layers carry the re-reading as a step).
//
// The four profiles are matrix/TRC profiles, so Perceptual and Saturation fall back to Relative
// Colorimetric (ICC matrix profiles have no perceptual tables), and Black Point Compensation
// changes nothing between them (each has its black at 0). Absolute Colorimetric is treated as
// Relative Colorimetric.

/// One Assign Profile step on an image layer: its colours, written as numbers in `from`, re-read
/// as numbers in `to`.
public struct ColorReinterpretation: Codable, Equatable, Hashable, Sendable {
    public var from: DocColorSpace
    public var to: DocColorSpace
    public init(from: DocColorSpace, to: DocColorSpace) { self.from = from; self.to = to }

    /// `steps` with `s` added: a step that continues the last one joins it (sRGB→P3 then P3→Adobe
    /// is sRGB→Adobe), and one that comes back to where it started cancels out. nil = no steps.
    public static func appending(_ s: ColorReinterpretation, to steps: [ColorReinterpretation]?) -> [ColorReinterpretation]? {
        var out = steps ?? []
        if let last = out.last, last.to == s.from {
            out[out.count - 1] = ColorReinterpretation(from: last.from, to: s.to)
        } else {
            out.append(s)
        }
        out.removeAll { $0.from == $0.to }
        return out.isEmpty ? nil : out
    }

    /// A linear working-space image re-read through `steps`.
    public static func apply(_ img: CIImage, _ steps: [ColorReinterpretation]?) -> CIImage {
        guard let steps, !steps.isEmpty else { return img }
        var out = img
        for s in steps where s.from != s.to {
            guard let numbers = out.matchedFromWorkingSpace(to: s.from.cgSpace),
                  let back = numbers.matchedToWorkingSpace(from: s.to.cgSpace) else { continue }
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
        if let n = cs.name {
            let pairs: [(CFString, DocColorSpace)] = [
                (CGColorSpace.sRGB, .sRGB), (CGColorSpace.extendedSRGB, .sRGB), (CGColorSpace.displayP3, .displayP3),
                (CGColorSpace.extendedDisplayP3, .displayP3), (CGColorSpace.adobeRGB1998, .adobeRGB), (CGColorSpace.rommrgb, .proPhotoRGB),
            ]
            if let hit = pairs.first(where: { $0.0 == n }) { return hit.1 }
        }
        return (cs.copyICCData() as Data?).flatMap(matching(icc:))
    }

    /// The profile an embedded ICC profile describes (by its description), if it is one of these.
    public static func matching(icc: Data) -> DocColorSpace? {
        let head = icc.prefix(4096)
        // descriptions are ASCII (desc) or UTF-16 (mluc): read both ways
        let s = String(decoding: head, as: UTF8.self) + String(decoding: head.filter { $0 != 0 }, as: UTF8.self)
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
        default: return nil
        }
    }
}

public enum DocumentColorProfile {
    /// Edit ▸ Convert to Profile: the document's profile becomes `profile`, its look stays.
    /// `flatten` (Flatten Image to Preserve Appearance) flattens it first. Intent and Black Point
    /// Compensation are accepted for the dialog's sake; see the note at the top of the file.
    public static func convert(_ doc: inout PhotonDocument, to profile: DocColorSpace,
                               intent: RenderingIntent = .relativeColorimetric, blackPointCompensation: Bool = true,
                               flatten: Bool = false, renderer: DocumentRenderer) throws {
        guard profile != doc.canvas.colorSpace || flatten else { return }
        if flatten, needsFlattening(doc) { try DocumentLayerOps.flatten(in: &doc, renderer: renderer) }
        doc.canvas.colorSpace = profile
    }

    /// True when Flatten Image would change the layer list (more than one layer, or one that isn't
    /// the Background).
    public static func needsFlattening(_ doc: PhotonDocument) -> Bool {
        doc.layers.count > 1 || doc.layers.first.map { !$0.isBackground } ?? false
    }

    /// Edit ▸ Assign Profile: the document's numbers stay, read in `profile` from now on, so its
    /// look changes. Pixel layers' bitmaps are re-tagged (new assets in `package`).
    public static func assign(_ doc: inout PhotonDocument, to profile: DocColorSpace, package: DocumentPackage) throws {
        let old = doc.canvas.colorSpace
        guard profile != old else { return }
        let step = ColorReinterpretation(from: old, to: profile)
        var retagged: [String: String] = [:]
        func retag(_ id: String) throws -> String {
            if let hit = retagged[id] { return hit }
            guard let cg = package.bitmap(id),
                  let out = reinterpret(cg, from: old, as: profile, bits: doc.canvas.bitDepth) else { return id }
            let new = try package.addAsset(image: out, format: DocPixelFormat(space: profile, bits: doc.canvas.bitDepth))
            retagged[id] = new
            return new
        }
        let colour: (RGB) -> RGB = { reinterpret($0, from: old, as: profile) }
        func fix(_ l: inout DocLayer) throws {
            if !l.styles.isEmpty { l.styles = try recolour(l.styles, colour) }
            switch l.content {
            case .image(var i):
                i.reinterpret = ColorReinterpretation.appending(step, to: i.reinterpret)
                l.content = .image(i)
            case .paint(var p):
                if let a = p.bitmapAssetID { p.bitmapAssetID = try retag(a) }
                p.items = try recolour(p.items, colour)
                for k in p.items.indices {
                    if case .stroke(var s) = p.items[k], let a = s.sourceAssetID {
                        s.sourceAssetID = try retag(a)
                        p.items[k] = .stroke(s)
                    }
                }
                l.content = .paint(p)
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
    }

    // MARK: Re-reading colours

    static let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
    static let extendedSRGB = CGColorSpace(name: CGColorSpace.extendedSRGB)!

    /// A colour (sRGB numbers, as layers keep them) whose numbers in `from` are re-read in `to`,
    /// back as sRGB numbers, clipped to 0…1.
    public static func reinterpret(_ c: RGB, from: DocColorSpace, as to: DocColorSpace) -> RGB {
        guard from != to else { return c }
        let a = CGColor(colorSpace: srgb, components: [CGFloat(c.r), CGFloat(c.g), CGFloat(c.b), 1])
        guard let n = a?.converted(to: from.cgSpace, intent: .relativeColorimetric, options: nil)?.components, n.count >= 3,
              let b = CGColor(colorSpace: to.cgSpace, components: [n[0], n[1], n[2], 1]),
              let e = b.converted(to: extendedSRGB, intent: .relativeColorimetric, options: nil)?.components, e.count >= 3 else { return c }
        func clip(_ v: CGFloat) -> Double { min(max(Double(v), 0), 1) }
        return RGB(clip(e[0]), clip(e[1]), clip(e[2]))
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
                if d.count == 3, let r = (d["r"] as? NSNumber)?.doubleValue, let g = (d["g"] as? NSNumber)?.doubleValue,
                   let b = (d["b"] as? NSNumber)?.doubleValue {
                    let c = f(RGB(r, g, b))
                    return ["r": c.r, "g": c.g, "b": c.b]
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
