import CoreImage
import Foundation

// Image ▸ Mode ▸ Duotone: a Grayscale document printed with one to four inks, each with a curve that says
// how much of it goes where the picture has a given grey. The document keeps its one grey channel and its
// layers; the colours are only in how it is shown and exported (`DocCanvas.look`).
//
// The look: an ink at a% passes the light a grey of a% passes, toward its own colour. So a Monotone of
// black with a straight curve looks exactly like the Grayscale document, and inks printed over each
// other multiply. Photoshop's overprint colours can't be set by hand here.

public struct DuotoneInk: Codable, Equatable, Hashable, Sendable {
    /// The greys the curve has points for, percent (Duotone Curve's fields).
    public static let stops: [Double] = [0, 5, 10, 20, 30, 40, 50, 60, 70, 80, 90, 95, 100]
    public var name: String
    /// May hold a CMYK or Lab value (InkProfile.swift).
    public var color: RGB
    /// Percent of ink at each of `stops`; nil where the curve just passes through. 0 and 100 always count.
    public var curve: [Double?]

    public init(_ name: String, _ color: RGB, curve: [Double?] = []) {
        self.name = name; self.color = color; self.curve = Self.whole(curve)
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = (try? c.decode(String.self, forKey: .name)) ?? ""
        color = try c.decode(RGB.self, forKey: .color)
        curve = Self.whole((try? c.decode([Double?].self, forKey: .curve)) ?? [])
    }

    static func whole(_ c: [Double?]) -> [Double?] {
        var out = (0..<stops.count).map { i in i < c.count ? c[i].map { min(max($0, 0), 100) } : nil }
        out[0] = out[0] ?? 0; out[stops.count - 1] = out[stops.count - 1] ?? 100
        return out
    }
    /// From points of grey and ink, percent, at any of `stops`.
    public static func curve(_ points: [(Double, Double)]) -> [Double?] {
        var out = [Double?](repeating: nil, count: stops.count)
        for p in points { if let i = stops.firstIndex(of: p.0) { out[i] = p.1 } }
        return whole(out)
    }

    /// Ink (0…1) for a grey (0…1 of ink).
    public func amount(_ grey: Double) -> Double { Self.amount(curve)(grey) }
    static func amount(_ c: [Double?]) -> (Double) -> Double {
        let f = LUT.curve(zip(stops, c).compactMap { s, v in v.map { CurvePoint(s * 2.55, $0 * 2.55) } })
        return { min(max(f($0), 0), 1) }
    }
}

public struct Duotone: Codable, Equatable, Hashable, Sendable {
    public var inks: [DuotoneInk]
    public init(_ inks: [DuotoneInk]) { self.inks = Array(inks.prefix(4)) }
    public init(from decoder: Decoder) throws {
        inks = Array(try decoder.container(keyedBy: CodingKeys.self).decode([DuotoneInk].self, forKey: .inks).prefix(4))
        if inks.isEmpty { inks = [DuotoneInk("Black", .black)] }
    }

    public static let types = ["Monotone", "Duotone", "Tritone", "Quadtone"]
    /// "Duotone" with two inks, and so on.
    public var type: String { Self.types[min(max(inks.count, 1), 4) - 1] }

    /// The light (linear sRGB) for each grey number, `n` steps from black to white.
    func table(_ n: Int, _ g: GrayProfile) -> [(Double, Double, Double)] {
        let parts = inks.map { i -> (RGB, (Double) -> Double) in
            let c = i.color.plain
            return (RGB(InkProfile.decode(c.r), InkProfile.decode(c.g), InkProfile.decode(c.b)), DuotoneInk.amount(i.curve))
        }
        return (0..<n).map { k in
            var out = (1.0, 1.0, 1.0)
            for (c, f) in parts {
                let t = pow(1 - f(1 - Double(k) / Double(n - 1)), g.gamma)       // the light a grey of that much ink passes
                out.0 *= c.r + (1 - c.r) * t; out.1 *= c.g + (1 - c.g) * t; out.2 *= c.b + (1 - c.b) * t
            }
            return out
        }
    }

    /// The colour a grey number (0…1) shows as.
    public func color(_ number: Double, in space: DocColorSpace) -> RGB {
        guard let g = space.gray else { return RGB(number, number, number) }
        let t = table(256, g)[Int((min(max(number, 0), 1) * 255).rounded())]
        func v(_ x: Double) -> Double { Double(InkProfile.encode(Float(x))) }
        return RGB(v(t.0), v(t.1), v(t.2))
    }

    /// A grey picture (linear) through the inks.
    func look(_ linear: CIImage, _ g: GrayProfile) -> CIImage {
        let lut = DuotoneTables.shared.image(self, g), ext = linear.extent
        return DuotoneTables.kernel.apply(extent: ext, roiCallback: { i, r in i == 0 ? r : lut.extent }, arguments: [linear, lut, 1 / g.gamma]) ?? linear
    }
}

/// The look tables, remembered.
final class DuotoneTables: @unchecked Sendable {
    static let shared = DuotoneTables()
    static let size = 1024
    private struct Key: Hashable { var d: Duotone; var gamma: Double }
    private var known: [Key: CIImage] = [:]
    private let lock = NSLock()

    func image(_ d: Duotone, _ g: GrayProfile) -> CIImage {
        let key = Key(d: d, gamma: g.gamma)
        lock.lock(); defer { lock.unlock() }
        if let hit = known[key] { return hit }
        if known.count > 64 { known.removeAll() }
        var px: [Float] = []
        for c in d.table(Self.size, g) { px += [Float(c.0), Float(c.1), Float(c.2), 1] }
        let i = CIImage(bitmapData: px.withUnsafeBufferPointer { Data(buffer: $0) }, bytesPerRow: Self.size * 16, size: CGSize(width: Self.size, height: 1), format: .RGBAf, colorSpace: nil)
        known[key] = i
        return i
    }

    static let kernel: CIKernel = {
        let source = """
        #include <CoreImage/CoreImage.h>
        using namespace metal;
        // photon duotone kernel
        [[stitchable]] float4 duotoneLook(coreimage::sampler src, coreimage::sampler lut, float power) {
            float4 s = src.sample(src.coord());
            if (s.a <= 0.0) { return float4(0.0); }
            float v = pow(clamp(s.r / s.a, 0.0, 1.0), power) * \(size - 1).0;
            float lo = floor(v), f = v - lo;
            float3 a = lut.sample(lut.transform(float2(lo + 0.5, 0.5))).rgb;
            float3 b = lut.sample(lut.transform(float2(min(lo + 1.0, \(size - 1).0) + 0.5, 0.5))).rgb;
            return float4(mix(a, b, f) * s.a, s.a);
        }
        """
        guard let k = (try? CIKernel.kernels(withMetalString: source))?.first else { fatalError("The Duotone kernel failed to compile") }
        return k
    }()
}

extension SpecialModes {
    /// Image ▸ Mode ▸ Duotone, and Duotone Options again.
    public static func toDuotone(_ doc: inout PhotonDocument, _ d: Duotone) throws {
        guard doc.canvas.duotone != nil || available(.duotone, for: doc.canvas) else {
            throw SpecialModeError.from(.duotone, "a Grayscale document with 8 bits a channel")
        }
        guard !d.inks.isEmpty else { throw SpecialModeError.option("A Duotone has one to four inks.") }
        doc.canvas.special = .duotone(d)
    }
}

extension Duotone {
    /// Photoshop's Duotone Options file.
    public var ado: Data { PSDDuotone.data(self) }
    public init?(ado: Data) { guard let d = PSDDuotone.read(ado) else { return nil }; self = d }
}

/// A Duotone's inks in a PSD's colour mode data: Adobe's Duotone Options, as in an .ado file.
enum PSDDuotone {
    /// 524 bytes: version, count, four colours, names, curves and transfer flags, dot gain, eleven overprints.
    static func data(_ d: Duotone) -> Data {
        var b = PSDBytes()
        b.u16(1); b.u16(UInt16(d.inks.count))
        let inks = (0..<4).map { $0 < d.inks.count ? d.inks[$0] : DuotoneInk("", .white) }
        for i in inks { color(i.color, &b) }
        for i in inks {
            let u = Array(i.name.unicodeScalars.map { $0.value < 128 ? UInt8($0.value) : UInt8(ascii: "?") }.prefix(63))
            b.u8(UInt8(u.count)); b.bytes(Data(u)); b.zeros(63 - u.count)
        }
        for i in inks {
            for v in i.curve { b.i16(v.map { Int(($0 * 10).rounded()) } ?? -1) }
            b.u16(0)
        }
        b.u16(20)
        for _ in 0..<11 { color(.white, &b) }
        return b.data
    }
    private static func color(_ c: RGB, _ b: inout PSDBytes) {
        if c.ink != nil { return PSDAdjustments.put(c, &b) }
        b.u16(0)
        for v in [c.r, c.g, c.b, 0] { b.u16(UInt16((min(max(v, 0), 1) * 65535).rounded())) }
    }

    static func read(_ d: Data) -> Duotone? {
        var c = PSDCursor(d)
        guard let version = try? c.u16(), version == 1, let n = try? Int(c.u16()), (1...4).contains(n) else { return nil }
        var colors: [RGB] = [], names: [String] = [], curves: [[Double?]] = []
        for _ in 0..<4 {
            guard let space = try? c.u16(), let v = try? (0..<4).map({ _ in Double(try c.u16()) / 65535 }) else { return nil }
            colors.append(PSDAdjustments.plainColor(space: space, v) ?? .black)
        }
        for _ in 0..<4 {
            guard let b = try? c.bytes(64) else { return nil }
            let u = [UInt8](b)
            names.append(String(decoding: u[1..<(1 + min(Int(u[0]), 63))], as: UTF8.self))
        }
        for _ in 0..<4 {
            guard let v = try? (0..<14).map({ _ in Int(try c.i16()) }) else { return nil }
            curves.append(v.prefix(13).map { $0 < 0 ? nil : Double($0) / 10 })
        }
        return Duotone((0..<n).map { DuotoneInk(names[$0], colors[$0], curve: curves[$0]) })
    }
}

extension PSDAdjustments {
    /// Any of Photoshop's colour structures but the ink books' (their colour is only a number in the book).
    static func plainColor(space: UInt16, _ v: [Double]) -> RGB? {
        switch space {
        case 1: return PSColorMath.rgb(h: v[0], s: v[1], b: v[2])
        case 8: let g = 1 - min(v[0] * 6.5535, 1); return RGB(g, g, g)       // ink, 0…10000
        default: return color(space: space, v)
        }
    }
}
