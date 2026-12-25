import CoreGraphics
import CoreImage
import Foundation

// Red, Green and Blue as the Channels panel targets them. With some of them selected, painting,
// filling, a filter or an adjustment on a pixel layer changes only those:
// - a stroke, fill or gradient (a `PaintItem`) carries the channels, and once drawn the others go
//   back to what the layer held just before it, as its Edit ▸ Fade does (DocumentFade.swift);
// - a filter carries them too (`SmartFilter.channels`), against what the filter received;
// - an Image ▸ Adjustments command (an adjustment layer) unchecks the others in Blending Options ▸
//   Channels (AdvancedBlending.swift).

/// Some of an RGB document's colour channels.
public struct ColorChannels: OptionSet, Codable, Hashable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue & 47 }
    public static let red = ColorChannels(rawValue: 1)
    public static let green = ColorChannels(rawValue: 2)
    public static let blue = ColorChannels(rawValue: 4)
    public static let all: ColorChannels = [.red, .green, .blue]
    /// One by one, in the panel's order.
    public static let each: [ColorChannels] = [.red, .green, .blue]

    // A CMYK document's: red, green and blue are Cyan, Magenta and Yellow, and Black is beside them.
    // `all` stands for all four there too; the first three without Black are `withoutBlack`.
    public static let black = ColorChannels(rawValue: 8)
    public static let withoutBlack = ColorChannels(rawValue: 7 | 32)
    public static let eachInk: [ColorChannels] = each + [.black]

    /// Which of a CMYK document's channels these are.
    public var inks: (c: Bool, m: Bool, y: Bool, k: Bool) {
        (contains(.red), contains(.green), contains(.blue), self == .all || contains(.black))
    }
    public static func inks(_ c: Bool, _ m: Bool, _ y: Bool, _ k: Bool) -> ColorChannels {
        if c, m, y { return k ? .all : .withoutBlack }
        return ColorChannels(rawValue: (c ? 1 : 0) | (m ? 2 : 0) | (y ? 4 : 0) | (k ? 8 : 0))
    }
    /// One of a CMYK document's channels put in or taken out.
    public func toggled(ink one: ColorChannels) -> ColorChannels {
        let i = inks
        return .inks(i.c != (one == .red), i.m != (one == .green), i.y != (one == .blue), i.k != (one == .black))
    }
    public func hasInk(_ one: ColorChannels) -> Bool { one == .black ? inks.k : contains(one) }

    public init(from decoder: Decoder) throws { self.init(rawValue: try decoder.singleValueContainer().decode(Int.self)) }
    public func encode(to encoder: Encoder) throws { var c = encoder.singleValueContainer(); try c.encode(rawValue) }

    public var count: Int { Self.each.filter { contains($0) }.count + (contains(.black) ? 1 : 0) }

    /// One by one, as a document in `space` lists them; none in Grayscale.
    public static func each(in space: DocColorSpace) -> [ColorChannels] { space.isGray ? [] : space.isCMYK ? eachInk : each }

    /// "Cyan, Black" in a CMYK document; "CMYK" for all four.
    public func label(in space: DocColorSpace) -> String {
        if space.isGray { return "Gray" }
        if space.isLab {
            if self == .all { return "Lab" }
            return zip(Self.each, ["Lightness", "a", "b"]).filter { contains($0.0) }.map(\.1).joined(separator: ", ")
        }
        guard space.isCMYK else { return label }
        if self == .all { return "CMYK" }
        return zip(Self.eachInk, ["Cyan", "Magenta", "Yellow", "Black"]).filter { hasInk($0.0) }.map(\.1).joined(separator: ", ")
    }

    /// A CMYK document's channels by name: "cyan", "k", "cm", "yellow,black"; nil when it isn't any.
    public init?(parsingInk s: String) {
        let t = s.lowercased().trimmingCharacters(in: .whitespaces)
        if t == "cmyk" || t == "all" || t == "composite" { self = .all; return }
        var on = Set<Character>()
        for w in t.split(whereSeparator: { ", +".contains($0) }) {
            switch w {
            case "cyan": on.insert("c")
            case "magenta": on.insert("m")
            case "yellow": on.insert("y")
            case "black": on.insert("k")
            default:
                guard w.allSatisfy({ "cmyk".contains($0) }) else { return nil }
                on.formUnion(w)
            }
        }
        guard !on.isEmpty else { return nil }
        self = .inks(on.contains("c"), on.contains("m"), on.contains("y"), on.contains("k"))
    }
    /// The names a document in `space` gives its channels.
    public init?(parsing s: String, in space: DocColorSpace) {
        if space.isCMYK { self.init(parsingInk: s) } else if space.isLab { self.init(parsingLab: s) } else { self.init(parsing: s) }
    }
    /// A Lab document's: "lightness", "l", "a", "b", "ab"; nil when it isn't any.
    public init?(parsingLab s: String) {
        let t = s.lowercased().trimmingCharacters(in: .whitespaces)
        if t == "lab" || t == "all" || t == "composite" { self = .all; return }
        var out: ColorChannels = []
        for w in t.split(whereSeparator: { ", +".contains($0) }) {
            if w == "lightness" { out.insert(.red); continue }
            guard w.allSatisfy({ "lab".contains($0) }) else { return nil }
            if w.contains("l") { out.insert(.red) }
            if w.contains("a") { out.insert(.green) }
            if w.contains("b") { out.insert(.blue) }
        }
        guard !out.isEmpty else { return nil }
        self = out
    }

    /// "Red", "Red, Green"; "RGB" for all of them.
    public var label: String {
        if self == .all { return "RGB" }
        return zip(Self.each, ["Red", "Green", "Blue"]).filter { contains($0.0) }.map(\.1).joined(separator: ", ")
    }

    /// "red", "r", "rg", "green,blue"; nil when it isn't channels.
    public init?(parsing s: String) {
        let t = s.lowercased().trimmingCharacters(in: .whitespaces)
        if t == "rgb" || t == "all" || t == "composite" { self = .all; return }
        var out: ColorChannels = []
        for w in t.split(whereSeparator: { ", +".contains($0) }) {
            switch w {
            case "red": out.insert(.red)
            case "green": out.insert(.green)
            case "blue": out.insert(.blue)
            default:
                guard w.allSatisfy({ "rgb".contains($0) }) else { return nil }
                if w.contains("r") { out.insert(.red) }
                if w.contains("g") { out.insert(.green) }
                if w.contains("b") { out.insert(.blue) }
            }
        }
        guard !out.isEmpty else { return nil }
        self = out
    }

    /// What a brush in `c` paints with: its grey on one channel, the colour itself on two.
    public func paintColor(_ c: RGB, in space: DocColorSpace = .sRGB) -> RGB {
        guard count == 1 else { return c }
        if space.isLab {
            // the grey its Lightness makes: white is 255 on every channel
            let v = (InkProfile.lab.ink(c).lab ?? LabColor(c)).l / 100
            return InkProfile.lab.color(Ink(1 - v, 1 - v, 1 - v, -1))
        }
        if let p = space.ink {
            // the grey its own inks make, on paper: black ink is black, no ink is white
            let i = p.ink(c), v = 1 - ((1 - i.c) * 0.2126 + (1 - i.m) * 0.7152 + (1 - i.y) * 0.0722) * (1 - i.k)
            return p.color(Ink(v, v, v, v))
        }
        let g = DocumentMasks.grey(c)
        return RGB(g, g, g)
    }

    /// A gradient the same way: its stops' greys on one channel.
    public func paintGradient(_ g: GradientFill, in space: DocColorSpace = .sRGB) -> GradientFill {
        var g = g
        for i in g.stops.indices { g.stops[i].color = paintColor(g.stops[i].color, in: space) }
        return g
    }

    /// 1 for the channels in it, 0 for the others.
    var vector: CIVector { CIVector(x: contains(.red) ? 1 : 0, y: contains(.green) ? 1 : 0, z: contains(.blue) ? 1 : 0) }

    /// `after` where the channels in it changed, `before` in the others (numbers, premultiplied).
    /// Where a layer had no pixels the others become white, so the new ones show only in these.
    func only(_ after: CIImage, over before: CIImage, lab: Bool = false, extent: CGRect) -> CIImage {
        guard self != .all else { return after }
        if lab { return LabKernels.color("labOnlyChannels").apply(extent: extent, arguments: [before, after, vector]) ?? after }
        return DocKernels.color("docOnlyChannels").apply(extent: extent, arguments: [before, after, vector]) ?? after
    }

    /// The same with pictures as light (with their inks in a CMYK document): the channels are the
    /// document's own, `space`'s.
    func keep(_ after: CIImage, over before: CIImage, in space: DocColorSpace, extent: CGRect) -> CIImage {
        guard self != .all, !space.isGray else { return after }
        guard let p = space.ink else {
            let n = DocumentNumbers(space: space)
            return n.decode(only(n.encode(after), over: n.encode(before), extent: extent))
        }
        let a = after.ink(as: p), b = before.ink(as: p)
        func one(_ plane: InkPlane, _ x: CIImage, _ y: CIImage) -> CIImage { plane.channels(self)?.only(x, over: y, lab: p.isLab, extent: extent) ?? x }
        let c = one(.cmy, a.cmy, b.cmy)
        return InkPicture(cmy: c, k: p.isLab ? c : one(.k, a.k, b.k), profile: p).look
    }
}

extension AdvancedBlending {
    /// The checked Channels.
    public var channels: ColorChannels {
        get { ColorChannels(rawValue: (red ? 1 : 0) | (green ? 2 : 0) | (blue ? 4 : 0)) }
        set { red = newValue.contains(.red); green = newValue.contains(.green); blue = newValue.contains(.blue) }
    }
}

extension DocLayer {
    /// A layer made for an edit to some colour channels: it leaves the others alone.
    public mutating func blend(only c: ColorChannels, in space: DocColorSpace = .sRGB) {
        var b = advancedBlending ?? AdvancedBlending()
        b.channels = c
        if space.isCMYK { b.black = c.inks.k ? nil : false }
        advancedBlending = b.isDefault ? nil : b
    }
}

extension PaintItem {
    /// The channels the item paints (nil = all of them).
    public var channels: ColorChannels? {
        get {
            switch self {
            case .stroke(let s): s.channels
            case .fill(let f): f.channels
            case .gradient(let g): g.channels
            }
        }
        set {
            setExact(newValue == .all ? nil : newValue)
        }
    }

    /// (nil = all of them.)
    mutating func setExact(_ v: ColorChannels?) {
            switch self {
            case .stroke(var s): s.channels = v; self = .stroke(s)
            case .fill(var f): f.channels = v; self = .fill(f)
            case .gradient(var g): g.channels = v; self = .gradient(g)
            }
    }
}

extension PaintRaster {
    /// `ctx` (holding an item just drawn over `before`) with only `channels` of it changed. Rasters
    /// hold sRGB numbers; the channels are the document's own, in its profile `space`.
    static func keep(_ channels: ColorChannels, in ctx: CGContext, before: CGImage, space: DocColorSpace) {
        guard !space.isGray, let after = ctx.makeImage() else { return }
        let ext = CGRect(x: 0, y: 0, width: ctx.width, height: ctx.height)
        let n = DocumentNumbers(space: space)
        func numbers(_ cg: CGImage) -> CIImage {
            let i = CIImage(cgImage: cg, options: [.colorSpace: NSNull()])
            return n.own ? n.encode(DocKernels.decode(i)) : i
        }
        let out = channels.only(numbers(after), over: numbers(before), lab: space.isLab, extent: ext)
        DocumentFade.write(n.own ? DocKernels.encode(n.decode(out)) : out, into: ctx)
    }
}
