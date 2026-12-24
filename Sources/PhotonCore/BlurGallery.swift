import CoreGraphics
import CoreImage
import Foundation

// Filter ▸ Blur Gallery: Field Blur, Iris Blur, Tilt-Shift, Spin Blur and Path Blur, as one smart
// filter with pins (the last two are in BlurGalleryMotion.swift).
//
// The pins make a map of how far each pixel blurs; a disc of that radius is then averaged round
// each pixel, as a lens draws what is out of focus. Field pins set the blur where they stand and
// it runs smoothly from one to the next. Iris and Tilt-Shift pins keep a part sharp and blur
// what is outside it; where several of them are used, each keeps its own part sharp.
//
// Places are fractions of the layer's frame from its top-left corner, and lengths fractions of
// its width, so the pins stay on the picture when the layer is moved or scaled. Blur is px at 100%.

public struct BlurGallery: Codable, Equatable, Hashable, Sendable {
    public struct FieldPin: Codable, Equatable, Hashable, Sendable, Identifiable {
        public var id = UUID()
        public var x = 0.5, y = 0.5, blur = 15.0
        public init(x: Double = 0.5, y: Double = 0.5, blur: Double = 15) { self.x = x; self.y = y; self.blur = BlurGallery.clampBlur(blur) }
    }

    public struct IrisPin: Codable, Equatable, Hashable, Sendable, Identifiable {
        public var id = UUID()
        public var x = 0.5, y = 0.5, blur = 15.0
        /// Half the ellipse's width and height, in frame widths.
        public var rx = 0.3, ry = 0.2
        /// Degrees, clockwise.
        public var angle = 0.0
        /// 0 an ellipse … 1 a rounded square.
        public var roundness = 0.0
        /// How far out it stays fully sharp (0 the pin … 1 the ellipse).
        public var inner = 0.5
        public init(x: Double = 0.5, y: Double = 0.5, blur: Double = 15, rx: Double = 0.3, ry: Double = 0.2, angle: Double = 0,
                    roundness: Double = 0, inner: Double = 0.5) {
            self.x = x; self.y = y; self.blur = BlurGallery.clampBlur(blur); self.rx = max(rx, 0.001); self.ry = max(ry, 0.001)
            self.angle = angle; self.roundness = min(max(roundness, 0), 1); self.inner = min(max(inner, 0), 0.99)
        }
    }

    public struct TiltPin: Codable, Equatable, Hashable, Sendable, Identifiable {
        public var id = UUID()
        public var x = 0.5, y = 0.5, blur = 15.0
        /// The lines' angle: degrees, clockwise (0 = level).
        public var angle = 0.0
        /// From the pin to the solid line (sharp up to it) and to the dashed one (full blur from it), in frame widths.
        public var sharp = 0.08, fade = 0.2
        public init(x: Double = 0.5, y: Double = 0.5, blur: Double = 15, angle: Double = 0, sharp: Double = 0.08, fade: Double = 0.2) {
            self.x = x; self.y = y; self.blur = BlurGallery.clampBlur(blur); self.angle = angle
            self.sharp = max(sharp, 0); self.fade = max(fade, self.sharp + 0.001)
        }
    }

    public var fields: [FieldPin] = []
    public var irises: [IrisPin] = []
    public var tilts: [TiltPin] = []
    public var spins: [SpinPin] = []
    public var paths: [Path] = []

    public static let maxBlur = 500.0
    static func clampBlur(_ b: Double) -> Double { b.isFinite ? min(max(b, 0), maxBlur) : 0 }

    public init(fields: [FieldPin] = [], irises: [IrisPin] = [], tilts: [TiltPin] = [], spins: [SpinPin] = [], paths: [Path] = []) {
        self.fields = fields; self.irises = irises; self.tilts = tilts; self.spins = spins; self.paths = paths
    }

    /// Documents saved before a kind of pin existed don't have it.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        fields = try c.decodeIfPresent([FieldPin].self, forKey: .fields) ?? []
        irises = try c.decodeIfPresent([IrisPin].self, forKey: .irises) ?? []
        tilts = try c.decodeIfPresent([TiltPin].self, forKey: .tilts) ?? []
        spins = try c.decodeIfPresent([SpinPin].self, forKey: .spins) ?? []
        paths = try c.decodeIfPresent([Path].self, forKey: .paths) ?? []
    }

    /// The most any Field, Iris or Tilt-Shift pin blurs.
    public var strongest: Double { (fields.map(\.blur) + irises.map(\.blur) + tilts.map(\.blur)).max() ?? 0 }
    public var isIdentity: Bool { strongest <= 0 && !turns && fastest <= 0 }

    public var summary: String {
        func n(_ c: Int, _ s: String) -> String? { c == 0 ? nil : "\(c) \(s) pin\(c == 1 ? "" : "s")" }
        let s = [n(fields.count, "Field Blur"), n(irises.count, "Iris Blur"), n(tilts.count, "Tilt-Shift"), n(spins.count, "Spin Blur"),
                 paths.isEmpty ? nil : "\(paths.count) Path Blur path\(paths.count == 1 ? "" : "s")"].compactMap { $0 }
        return s.isEmpty ? "no pins" : s.joined(separator: ", ")
    }

    /// The blur radius (px at 100%) at a place in a frame `aspect` = height ÷ width. The map kernels
    /// below do the same sums.
    public func blur(x: Double, y: Double, aspect: Double) -> Double {
        var f = 0.0
        if !fields.isEmpty {
            var a = 0.0, w = 0.0
            for p in fields {
                let dx = x - p.x, dy = (y - p.y) * aspect, k = 1 / (dx * dx + dy * dy + 1e-4)
                a += k * p.blur; w += k
            }
            f = a / w
        }
        func ramp(_ a: Double, _ b: Double, _ v: Double) -> Double { let t = min(max((v - a) / max(b - a, 1e-5), 0), 1); return t * t * (3 - 2 * t) }
        var focus: Double?
        for p in irises {
            let t = p.angle * .pi / 180, dx = x - p.x, dy = (y - p.y) * aspect
            let u = abs(dx * cos(t) + dy * sin(t)) / p.rx, v = abs(-dx * sin(t) + dy * cos(t)) / p.ry, n = 2 + p.roundness * 6
            focus = min(focus ?? .infinity, p.blur * ramp(p.inner, 1, pow(pow(u, n) + pow(v, n), 1 / n)))
        }
        for p in tilts {
            let t = p.angle * .pi / 180, d = abs(-(x - p.x) * sin(t) + (y - p.y) * aspect * cos(t))
            focus = min(focus ?? .infinity, p.blur * ramp(p.sharp, p.fade, d))
        }
        return max(f, focus ?? 0)
    }
}

enum BlurGalleryRender {
    static let source = """
    #include <CoreImage/CoreImage.h>
    using namespace metal;

    // Every map kernel works in frame widths from the frame's top-left corner, y down: `f` is the
    // frame's left, top (y up) and width. Blur is a fraction of the most any pin has.
    static float2 place(float2 p, float3 f) { return float2(p.x - f.x, f.y - p.y) / f.z; }
    static float ramp(float a, float b, float v) { float t = clamp((v - a) / max(b - a, 1e-5), 0.0, 1.0); return t * t * (3.0 - 2.0 * t); }

    // Field pins: r = Σ weight × blur, g = Σ weight.
    [[stitchable]] float4 bgField(coreimage::sample_t s, float3 f, float2 c, float blur, coreimage::destination dest) {
        float2 d = place(dest.coord(), f) - c;
        float w = 0.001 / (dot(d, d) + 1e-4);
        return float4(s.r + w * blur, s.g + w, 0.0, 1.0);
    }
    [[stitchable]] float4 bgFieldEnd(coreimage::sample_t s) { return float4(float3(s.g > 0.0 ? s.r / s.g : 0.0), 1.0); }

    [[stitchable]] float4 bgIris(coreimage::sample_t s, float3 f, float2 c, float2 r, float2 turn, float3 shape, coreimage::destination dest) {
        float2 d = place(dest.coord(), f) - c;
        float2 q = abs(float2(dot(d, turn), dot(d, float2(-turn.y, turn.x)))) / r;
        float m = max(q.x, q.y), n = shape.y;
        float e = m > 0.0 ? m * pow(pow(q.x / m, n) + pow(q.y / m, n), 1.0 / n) : 0.0;
        return float4(float3(min(s.r, shape.x * ramp(shape.z, 1.0, e))), 1.0);
    }

    [[stitchable]] float4 bgTilt(coreimage::sample_t s, float3 f, float2 c, float2 turn, float3 shape, coreimage::destination dest) {
        float2 d = place(dest.coord(), f) - c;
        return float4(float3(min(s.r, shape.x * ramp(shape.y, shape.z, abs(dot(d, float2(-turn.y, turn.x)))))), 1.0);
    }
    [[stitchable]] float4 bgMost(coreimage::sample_t a, coreimage::sample_t b) { return float4(float3(max(a.r, b.r)), 1.0); }

    // The mean over a disc of the map's radius: 128 points on a spiral, each read from a copy
    // softened by as much as the points lie apart, so none shows.
    [[stitchable]] float4 bgDisc(coreimage::sampler l0, coreimage::sampler l1, coreimage::sampler l2, coreimage::sampler l3, coreimage::sampler l4,
                                 coreimage::sampler map, float most, coreimage::destination dest) {
        float2 p = dest.coord();
        float r = map.sample(map.transform(p)).r * most;
        if (r < 0.25) { return l0.sample(l0.transform(p)); }
        const int N = 128;
        float want = 0.08 * r;
        float lo, hi; int k;
        if (want < 1.2) { k = 0; lo = 0.0; hi = 1.2; }
        else if (want < 4.0) { k = 1; lo = 1.2; hi = 4.0; }
        else if (want < 13.0) { k = 2; lo = 4.0; hi = 13.0; }
        else { k = 3; lo = 13.0; hi = 40.0; }
        float t = clamp((want * want - lo * lo) / (hi * hi - lo * lo), 0.0, 1.0);
        float4 acc = float4(0.0);
        for (int i = 0; i < N; i++) {
            float a = float(i) * 2.39996323, d = r * sqrt((float(i) + 0.5) / float(N));
            float2 q = p + d * float2(cos(a), sin(a));
            float4 x, y;
            if (k == 0) { x = l0.sample(l0.transform(q)); y = l1.sample(l1.transform(q)); }
            else if (k == 1) { x = l1.sample(l1.transform(q)); y = l2.sample(l2.transform(q)); }
            else if (k == 2) { x = l2.sample(l2.transform(q)); y = l3.sample(l3.transform(q)); }
            else { x = l3.sample(l3.transform(q)); y = l4.sample(l4.transform(q)); }
            acc += mix(x, y, t);
        }
        return acc / float(N);
    }

    // Light Bokeh: highlights within `light` count for more in the discs they fall in (`bokeh`),
    // in more of their own colour (`tint`). The weight is on all four channels, so a disc's rgb ÷ a
    // is the weighted mean: small lights stand out and nothing gets brighter than it was.
    [[stitchable]] float4 bgLights(coreimage::sample_t s, float2 light, float bokeh, float tint) {
        if (s.a <= 0.0) { return s; }
        float g = dot(s.rgb / s.a, float3(0.3, 0.59, 0.11));
        float on = smoothstep(light.x - 0.04, light.x, g) * (1.0 - smoothstep(light.y, light.y + 0.04, g));
        float3 c = max(mix(float3(g * s.a), s.rgb, 1.0 + on * tint * 2.0), 0.0);
        return float4(min(c, s.a), s.a) * ((1.0 + on * bokeh * 24.0) / (1.0 + bokeh * 24.0));
    }

    // The weighted discs' colour at the plain ones' transparency.
    [[stitchable]] float4 bgLit(coreimage::sample_t lit, coreimage::sample_t plain) { return lit.a > 1e-5 ? float4(lit.rgb / lit.a, 1.0) * plain.a : plain; }

    // What is in focus is the picture itself.
    [[stitchable]] float4 bgFocus(coreimage::sample_t own, coreimage::sample_t disc, coreimage::sample_t map, float most) {
        float4 o = float4(clamp(disc.rgb, 0.0, disc.a), disc.a);
        return mix(own, o, clamp((map.r * most - 0.25) / 0.75, 0.0, 1.0));
    }

    """ + BlurGalleryMotion.source

    nonisolated(unsafe) private static var compiled: [String: CIKernel] = [:]
    private static let lock = NSLock()

    static func kernel(_ name: String) -> CIKernel {
        lock.lock(); defer { lock.unlock() }
        if let k = compiled[name] { return k }
        do {
            let ks = try CIKernel.kernels(withMetalString: "// photon blur gallery kernel: \(name)\n" + source)
            guard let k = ks.first(where: { $0.name == name }) else { fatalError("No kernel named \(name)") }
            compiled[name] = k
            return k
        } catch { fatalError("Blur Gallery kernels failed to compile: \(error)") }
    }

    static func color(_ name: String, _ e: CGRect, _ a: [Any]) -> CIImage { (kernel(name) as? CIColorKernel)?.apply(extent: e, arguments: a) ?? CIImage.empty() }

    /// How much each pixel blurs, 0 … 1 of the strongest pin (grey). `frame` is the layer's, y up.
    static func map(_ g: BlurGallery, frame: CGRect, extent: CGRect) -> CIImage {
        let most = max(g.strongest, 1e-6), f = CIVector(x: frame.minX, y: frame.maxY, z: frame.width), aspect = frame.height / frame.width
        func at(_ x: Double, _ y: Double) -> CIVector { CIVector(x: x, y: y * aspect) }
        func turn(_ a: Double) -> CIVector { CIVector(x: cos(a * .pi / 180), y: sin(a * .pi / 180)) }
        func flat(_ v: CGFloat) -> CIImage { CIImage(color: CIColor(red: v, green: v, blue: v)).cropped(to: extent) }
        var out: CIImage?
        if !g.fields.isEmpty {
            var s = CIImage(color: .black).cropped(to: extent)
            for p in g.fields { s = color("bgField", extent, [s, f, at(p.x, p.y), p.blur / most]) }
            out = color("bgFieldEnd", extent, [s])
        }
        if !g.irises.isEmpty || !g.tilts.isEmpty {
            var s = flat(1)
            for p in g.irises {
                s = color("bgIris", extent, [s, f, at(p.x, p.y), CIVector(x: p.rx, y: p.ry), turn(p.angle), CIVector(x: p.blur / most, y: 2 + p.roundness * 6, z: p.inner)])
            }
            for p in g.tilts { s = color("bgTilt", extent, [s, f, at(p.x, p.y), turn(p.angle), CIVector(x: p.blur / most, y: p.sharp, z: p.fade)]) }
            out = out.map { color("bgMost", extent, [$0, s]) } ?? s
        }
        return out ?? flat(0)
    }

    static func apply(_ f: SmartFilter, _ img: CIImage, _ ctx: SmartFilterContext) -> CIImage {
        guard let g = f.blurGallery, !g.isIdentity else { return img }
        let ext = ctx.extent, frame = ctx.layerFrame ?? ctx.bounds
        guard frame.width >= 1, frame.height >= 1 else { return img }
        var out = focus(f, g, img, frame: frame, extent: ext, scale: ctx.scale)
        for p in g.spins { out = BlurGalleryMotion.spin(f, p, out, frame: frame, extent: ext) }
        return BlurGalleryMotion.path(f, g, out, frame: frame, extent: ext, scale: ctx.scale)
    }

    /// Field Blur, Iris Blur and Tilt-Shift.
    private static func focus(_ f: SmartFilter, _ g: BlurGallery, _ img: CIImage, frame: CGRect, extent ext: CGRect, scale: CGFloat) -> CIImage {
        let most = CGFloat(g.strongest) * scale
        guard most >= 0.25 else { return img }
        let src = SmartFilterEngine.edge(img, ext), m = map(g, frame: frame, extent: ext)
        // only the softened copies this blur reads (0.08 of its radius apart, see bgDisc)
        func discs(_ src: CIImage) -> CIImage? {
            // On macOS 26 a blur of the endless `src`, read by one kernel beside `src` itself, lands up to
            // 30 px off. Cut to a finite piece over endless transparency first, it sits where it should
            // (as in LayerStyleRender.blur). Cropping or caching the blurred copy doesn't help.
            let near = ext.insetBy(dx: -most - 4, dy: -most - 4)
            let soft: [CIImage] = [(1.2, 0.0), (4.0, 1.2), (13.0, 4.0), (40.0, 13.0)].map { sigma, from in
                guard 0.08 * most >= from else { return src }
                return src.cropped(to: near.insetBy(dx: -sigma * 4, dy: -sigma * 4)).composited(over: CIImage(color: .clear))
                    .applyingGaussianBlur(sigma: sigma).cropped(to: near)
            }
            return kernel("bgDisc").apply(extent: ext, roiCallback: { i, r in i == 5 ? r.insetBy(dx: -1, dy: -1) : r.insetBy(dx: -most - 2, dy: -most - 2) },
                                          arguments: [src] + soft + [m, most])
        }
        guard var disc = discs(src) else { return img }
        if f.value("bokeh") > 0 || f.value("bokehcolor") > 0 {
            let lo = min(f.value("lightlow"), f.value("lighthigh")) / 255, hi = max(f.value("lightlow"), f.value("lighthigh")) / 255
            let lights = color("bgLights", .infinite, [src, CIVector(x: lo, y: hi), f.value("bokeh") / 100, f.value("bokehcolor") / 100])
            if let lit = discs(lights) { disc = color("bgLit", ext, [lit, disc]) }
        }
        return color("bgFocus", ext, [img, disc, m, most])
    }
}

// MARK: - Pins as words (CLI, MCP, harness)

extension BlurGallery {
    /// The pin each of the Filter ▸ Blur Gallery commands starts with, by its CLI name.
    public static func starting(_ command: String) -> BlurGallery {
        let k = command.lowercased().replacingOccurrences(of: "_", with: "-").replacingOccurrences(of: " ", with: "-")
        if k.hasPrefix("iris") { return BlurGallery(irises: [IrisPin()]) }
        if k.hasPrefix("tilt") { return BlurGallery(tilts: [TiltPin()]) }
        if k.hasPrefix("spin") { return BlurGallery(spins: [SpinPin()]) }
        if k.hasPrefix("path") { return BlurGallery(paths: [Path()]) }
        return BlurGallery(fields: [FieldPin()])
    }

    /// One more pin: field=x:y:blur, iris=x:y:blur:width:height:angle:roundness:inner,
    /// tilt=x:y:blur:angle:sharp:fade, spin=x:y:angle:width:height:turn:inner:centre x:centre y,
    /// path=x:y:x:y…@start speed:end speed:start turn:end turn (a “c” after a point makes it a corner;
    /// the turns are Edit Blur Shapes, degrees clockwise from the path); pins=none takes
    /// them all away. Places and lengths are % of
    /// the layer (lengths of its width), blur px; what's left out keeps its default.
    mutating func add(_ kind: String, _ value: String) throws {
        if kind == "pins" {
            guard ["none", "clear"].contains(value.lowercased()) else { throw SmartFilterParams.BadValue("“\(value)”: pins=none removes every pin; field=, iris=, tilt=, spin= and path= add one") }
            self = BlurGallery(); return
        }
        if kind == "path" { paths.append(try Self.path(value)); return }
        let v = try value.split(separator: ":", omittingEmptySubsequences: false).map { $0.isEmpty ? nil : try SmartFilterParams.number(String($0)) }
        let most = ["field": 3, "iris": 8, "tilt": 6, "spin": 9][kind] ?? 0
        guard v.count <= most else { throw SmartFilterParams.BadValue("“\(value)”: \(kind) takes at most \(most) numbers between colons") }
        func n(_ i: Int, _ d: Double, _ k: Double = 1) -> Double { i < v.count ? v[i].map { $0 / k } ?? d : d }
        switch kind {
        case "field": fields.append(FieldPin(x: n(0, 0.5, 100), y: n(1, 0.5, 100), blur: n(2, 15)))
        case "iris":
            irises.append(IrisPin(x: n(0, 0.5, 100), y: n(1, 0.5, 100), blur: n(2, 15), rx: n(3, 0.6, 100) / 2, ry: n(4, 0.4, 100) / 2,
                                  angle: n(5, 0), roundness: n(6, 0, 100), inner: n(7, 0.5, 100)))
        case "spin":
            spins.append(SpinPin(x: n(0, 0.5, 100), y: n(1, 0.5, 100), spin: n(2, 15), rx: n(3, 0.4, 100) / 2, ry: n(4, n(3, 0.4, 100), 100) / 2, angle: n(5, 0),
                                 inner: n(6, 0.75, 100), cx: n(7, 0, 100), cy: n(8, 0, 100)))
        default: tilts.append(TiltPin(x: n(0, 0.5, 100), y: n(1, 0.5, 100), blur: n(2, 15), angle: n(3, 0), sharp: n(4, 0.08, 100), fade: n(5, 0.2, 100)))
        }
    }

    private static func path(_ value: String) throws -> Path {
        let parts = value.split(separator: "@", omittingEmptySubsequences: false).map(String.init)
        func bad() -> SmartFilterParams.BadValue { SmartFilterParams.BadValue("“\(value)”: path=x:y:x:y… (two points or more, % of the layer), then @start:end for the speeds in px, and :turn:turn for the way each end smears, degrees from the path") }
        let w = parts[0].split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard parts.count <= 2, w.count >= 4, w.count % 2 == 0, w.count <= 64 else { throw bad() }
        let points = try stride(from: 0, to: w.count, by: 2).map { i in
            let corner = w[i + 1].hasSuffix("c")
            return Path.Point(try SmartFilterParams.number(w[i]) / 100, try SmartFilterParams.number(corner ? String(w[i + 1].dropLast()) : w[i + 1]) / 100, corner: corner)
        }
        guard parts.count == 2 else { return Path(points: points) }
        let s = try parts[1].split(separator: ":", omittingEmptySubsequences: false).map { try SmartFilterParams.number(String($0)) }
        guard [1, 2, 4].contains(s.count) else { throw bad() }
        return Path(points: points, start: s[0], end: s.count == 1 ? s[0] : s[1], startTurn: s.count == 4 ? s[2] : 0, endTurn: s.count == 4 ? s[3] : 0)
    }

    /// The pins as `add` reads them.
    var words: [String: String] {
        func t(_ v: [Double]) -> String { v.map { let r = ($0 * 100).rounded() / 100; return r == r.rounded() ? String(Int(r)) : String(r) }.joined(separator: ":") }
        var o: [String: String] = [:]
        if !fields.isEmpty { o["field"] = fields.map { t([$0.x * 100, $0.y * 100, $0.blur]) }.joined(separator: " ") }
        if !irises.isEmpty { o["iris"] = irises.map { t([$0.x * 100, $0.y * 100, $0.blur, $0.rx * 200, $0.ry * 200, $0.angle, $0.roundness * 100, $0.inner * 100]) }.joined(separator: " ") }
        if !tilts.isEmpty { o["tilt"] = tilts.map { t([$0.x * 100, $0.y * 100, $0.blur, $0.angle, $0.sharp * 100, $0.fade * 100]) }.joined(separator: " ") }
        if !spins.isEmpty { o["spin"] = spins.map { t([$0.x * 100, $0.y * 100, $0.spin, $0.rx * 200, $0.ry * 200, $0.angle, $0.inner * 100, $0.cx * 100, $0.cy * 100]) }.joined(separator: " ") }
        if !paths.isEmpty { o["path"] = paths.map { p in p.points.map { t([$0.x * 100, $0.y * 100]) + ($0.corner ? "c" : "") }.joined(separator: ":") + "@" + t([p.start, p.end] + (p.startTurn != 0 || p.endTurn != 0 ? [p.startTurn, p.endTurn] : [])) }.joined(separator: " ") }
        return o
    }
}
