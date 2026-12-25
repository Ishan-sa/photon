import CoreGraphics
import CoreImage
import Foundation

// Photoshop's maths works on the document's own numbers: Curves in a ProPhoto document bends
// ProPhoto values, Multiply multiplies them, a brush's soft edge mixes them, Unsharp Mask clips to
// 0…255 of them. The compositor does the same: while it composites, every image holds the
// document's numbers (gamma-encoded, premultiplied). In an sRGB document they are what layers,
// drawn rasters and `RGB` colours already hold. In any other document, content is brought into
// them as it comes in, and the finished canvas (and anything that reads the composite) goes back
// to linear light on the way out.
//
// Done on sRGB's numbers instead, everything that clips at 0 and 1 (Curves nobody had touched,
// Multiply, a sharpen) cut a ProPhoto, Adobe RGB or Display P3 document to sRGB.

/// Linear light to a document's own numbers and back.
struct DocumentNumbers {
    let space: DocColorSpace
    /// A 32 Bits/Channel document's: light in the profile's colours, with no curve and no end at white.
    let light: Bool
    init(_ doc: PhotonDocument) { space = doc.canvas.colorSpace; light = doc.canvas.isFloat }
    init(space: DocColorSpace, light: Bool = false) { self.space = space; self.light = light }

    /// They aren't sRGB's.
    var own: Bool { (light || space != .sRGB) && !space.hasPlanes }
    private var cgSpace: CGColorSpace { light ? space.lightSpace : space.cgSpace }
    var gray: GrayProfile? { space.gray.map { light ? .linear : $0 } }

    /// Linear light (premultiplied) as the document's numbers.
    func encode(_ linear: CIImage) -> CIImage {
        guard own else { return DocKernels.encode(linear) }
        if let g = gray { return g.encode(linear) }
        if light, space == .sRGB { return linear }
        let ext = linear.extent
        guard let m = linear.unpremultiplyingAlpha().settingAlphaOne(in: ext).matchedFromWorkingSpace(to: cgSpace) else { return DocKernels.encode(linear) }
        return DocKernels.withAlpha(m.cropped(to: ext), of: linear)
    }

    /// The document's numbers as linear light (premultiplied).
    func decode(_ numbers: CIImage) -> CIImage {
        guard own else { return DocKernels.decode(numbers) }
        if let g = gray { return g.decode(numbers) }
        if light, space == .sRGB { return numbers }
        let ext = numbers.extent
        guard let m = numbers.unpremultiplyingAlpha().settingAlphaOne(in: ext).matchedToWorkingSpace(from: cgSpace) else { return DocKernels.decode(numbers) }
        return DocKernels.withAlpha(m.cropped(to: ext), of: numbers)
    }
}

extension DocumentRenderPass {
    var space: DocColorSpace { doc.canvas.colorSpace }
    /// The document's numbers aren't sRGB's.
    var hasOwnNumbers: Bool { plane != nil || DocumentNumbers(doc).own }
    /// 32 Bits/Channel: the numbers are light (Float32/FloatKernels.swift).
    var isLight: Bool { doc.canvas.isFloat }
    func encode(_ linear: CIImage) -> CIImage { plane.map { inks.separate(linear, $0) } ?? DocumentNumbers(doc).encode(linear) }
    /// (A plane alone isn't a colour: this is only its numbers through sRGB's curve. `seen` has the look.)
    func decode(_ numbers: CIImage) -> CIImage { plane != nil ? DocKernels.decode(numbers) : DocumentNumbers(doc).decode(numbers) }

    /// A Grayscale document's numbers are grey whatever made them (adjustments, filters); an RGB
    /// document's are left alone.
    func grayed(_ numbers: CIImage) -> CIImage { DocumentNumbers(doc).gray?.neutral(numbers) ?? oneValue(numbers) }

    /// An image holding (extended) sRGB numbers, as drawn rasters and pattern tiles do.
    func fromDrawn(_ i: CIImage) -> CIImage { hasOwnNumbers ? encode(DocKernels.decode(i)) : i }

    // MARK: Colours

    func numbers(_ c: RGB) -> RGB { hasOwnNumbers ? DocNumberCache.shared.numbers(c, space, plane, light: isLight) : c }

    func numbers(_ g: GradientFill) -> GradientFill {
        guard hasOwnNumbers else { return g }
        var g = g
        g.stops = g.stops.map { var s = $0; s.color = numbers(s.color); return s }
        return g
    }

    func numbers(_ t: TextContent) -> TextContent {
        guard hasOwnNumbers else { return t }
        var t = t
        t.runs = t.runs.map { var r = $0; r.color = numbers(r.color); return r }
        return t
    }

    func numbers(_ st: LayerStyle) -> LayerStyle {
        guard hasOwnNumbers else { return st }
        switch st {
        case .dropShadow(var x): x.color = numbers(x.color); return .dropShadow(x)
        case .innerShadow(var x): x.color = numbers(x.color); return .innerShadow(x)
        case .outerGlow(var x): x.color = numbers(x.color); x.gradient = x.gradient.map(numbers); return .outerGlow(x)
        case .innerGlow(var x): x.color = numbers(x.color); x.gradient = x.gradient.map(numbers); return .innerGlow(x)
        case .stroke(var x):
            let type = x.fillType
            x.color = numbers(x.color)
            if let g = x.gradient { x.gradient = numbers(g) }
            x.fillType = type                                  // setting the gradient picks it
            return .stroke(x)
        case .colorOverlay(var x): x.color = numbers(x.color); return .colorOverlay(x)
        case .gradientOverlay(var x): x.gradient = numbers(x.gradient); return .gradientOverlay(x)
        case .bevel(var x): x.highlightColor = numbers(x.highlightColor); x.shadowColor = numbers(x.shadowColor); return .bevel(x)
        case .satin(var x): x.color = numbers(x.color); return .satin(x)
        case .patternOverlay: return st
        }
    }

    // MARK: Adjustments

    /// What adjustment `a` makes of the composite below (`acc`), in the document's numbers.
    ///
    /// The kernels bend values they read as light^(1/2.2) (Photos mode's working curve), so numbers
    /// go in as number^2.2 and come out the same way: Levels' 20 is the picture's 20, Invert is
    /// 255 − v. Fed the sRGB curve's light instead, 20 read as 27 and Invert gave 229 for it, not 235.
    func adjusted(_ a: Adjustment, _ l: DocLayer, _ acc: CIImage) -> CIImage {
        if plane != nil { return inkAdjusted(a, l, acc) }
        return hasOwnNumbers && space.isGray ? grayed(adjustedNumbers(a.singleChannel, acc)) : adjustedNumbers(a, acc)
    }

    func adjustedNumbers(_ a: Adjustment, _ acc: CIImage) -> CIImage {
        func light(_ body: (CIImage) -> CIImage) -> CIImage {
            encode(body(decode(acc).unpremultiplyingAlpha()).cropped(to: canvas).premultiplyingAlpha())
        }
        switch a {
        case .retouch(let rt):
            return light { DocumentRenderer.placeFills(Retouch(strokes: rt.strokes).apply(to: $0, load: r.fillLoader), rt.fills, load: r.fillLoader) }
        case .colorLookup(let p):                                // the LUT reads and gives the document's numbers
            return ColorLookupRender.apply(p, to: acc.unpremultiplyingAlpha(), canvas: doc.canvas, package: r.package).cropped(to: canvas).premultiplyingAlpha()
        case .develop, .exposure:
            return light { a.apply(to: $0) }                     // these work on light
        default:
            let own = hasOwnNumbers ? a.recoloured(numbers) : a
            if isLight { return FloatKernels.adjusted(own, acc)?.cropped(to: canvas) ?? acc }
            let out = own.apply(to: DocKernels.color("docToWork").apply(extent: canvas, arguments: [acc]) ?? acc)
            return DocKernels.color("docFromWork").apply(extent: canvas, arguments: [out.cropped(to: canvas)]) ?? acc
        }
    }
}

/// `DocumentPixels.documentNumbers`, remembered: a render asks for the same few colours again and again.
final class DocNumberCache: @unchecked Sendable {
    static let shared = DocNumberCache()
    private struct Key: Hashable { var c: RGB; var space: DocColorSpace; var plane: InkPlane?; var light: Bool }
    private var known: [Key: RGB] = [:]
    private let lock = NSLock()

    func numbers(_ c: RGB, _ space: DocColorSpace, _ plane: InkPlane? = nil, light: Bool = false) -> RGB {
        let k = Key(c: c, space: space, plane: plane, light: light)
        lock.lock(); defer { lock.unlock() }
        if let hit = known[k] { return hit }
        if known.count > 4096 { known.removeAll() }
        let n = plane.flatMap { p in space.ink.map { p.numbers($0.ink(c)) } } ?? (light ? DocumentPixels.lightNumbers(c, in: space) : DocumentPixels.documentNumbers(c, in: space))
        known[k] = n
        return n
    }
}

extension DocKernels {
    /// `i`'s colours (opaque) under `a`'s alpha, premultiplied.
    static func withAlpha(_ i: CIImage, of a: CIImage) -> CIImage {
        color("docWithAlpha").apply(extent: a.extent, arguments: [i, a]) ?? i
    }
}

extension Adjustment {
    /// The adjustment with the colours it holds passed through `f`.
    func recoloured(_ f: (RGB) -> RGB) -> Adjustment {
        switch self {
        case .photoFilter(var p): p.color = f(p.color); return .photoFilter(p)
        case .gradientMap(var g): g.stops = g.stops.map { var s = $0; s.color = f(s.color); return s }; return .gradientMap(g)
        case .blackWhite(var b): b.tintColor = f(b.tintColor); return .blackWhite(b)
        case .solidColor(let c): return .solidColor(f(c))
        default: return self
        }
    }
}
