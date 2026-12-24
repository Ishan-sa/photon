import CoreGraphics
import CoreImage
import Foundation

// Filter ▸ Blur Gallery ▸ Spin Blur and Path Blur.
//
// A spin pin turns what's inside its ellipse round a centre, as a wheel seen at an angle turns: the
// ellipse is a circle in perspective, and the centre may be moved off its middle. A path sets which
// way and how far the picture smears along it, and that runs smoothly over the rest of the picture.
//
// Both average many places along a line. It's done in two passes (n steps over the whole way, of a
// picture already averaged over one step), so a long smear has no gaps in it.

extension BlurGallery {
    public struct SpinPin: Codable, Equatable, Hashable, Sendable, Identifiable {
        public var id = UUID()
        public var x = 0.5, y = 0.5
        /// Blur Angle, degrees.
        public var spin = 15.0
        /// Half the ellipse's width and height, in frame widths; its angle in degrees, clockwise.
        public var rx = 0.2, ry = 0.2, angle = 0.0
        /// How far out it turns fully (0 the middle … 1 the ellipse).
        public var inner = 0.75
        /// The centre it turns round, from the ellipse's middle, in its own half-widths and heights.
        public var cx = 0.0, cy = 0.0
        public init(x: Double = 0.5, y: Double = 0.5, spin: Double = 15, rx: Double = 0.2, ry: Double = 0.2, angle: Double = 0, inner: Double = 0.75,
                    cx: Double = 0, cy: Double = 0) {
            self.x = x; self.y = y; self.spin = spin.isFinite ? min(max(spin, 0), 360) : 0; self.rx = max(rx, 0.001); self.ry = max(ry, 0.001)
            self.angle = angle; self.inner = min(max(inner, 0), 0.99)
            let k = hypot(cx, cy), s = k > 0.9 ? 0.9 / k : 1
            self.cx = cx * s; self.cy = cy * s
        }
    }

    public struct Path: Codable, Equatable, Hashable, Sendable, Identifiable {
        public struct Point: Codable, Equatable, Hashable, Sendable {
            public var x: Double, y: Double
            /// A corner rather than a curve through it.
            public var corner = false
            public init(_ x: Double, _ y: Double, corner: Bool = false) { self.x = x; self.y = y; self.corner = corner }
        }
        public var id = UUID()
        public var points: [Point]
        /// End Point Speed at each end: how far it smears there at 100% Speed, px at 100%.
        public var start = 100.0, end = 100.0
        /// Edit Blur Shapes: how far the smear at each end is turned from the way the path goes there,
        /// degrees, clockwise. Between the ends it turns evenly from one to the other.
        public var startTurn = 0.0, endTurn = 0.0
        public init(points: [Point] = [Point(0.3, 0.5), Point(0.7, 0.5)], start: Double = 100, end: Double = 100, startTurn: Double = 0, endTurn: Double = 0) {
            self.points = points; self.start = BlurGallery.clampBlur(start); self.end = BlurGallery.clampBlur(end)
            self.startTurn = Self.turn(startTurn); self.endTurn = Self.turn(endTurn)
        }

        /// Documents saved before the turns existed don't have them.
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.init(points: try c.decode([Point].self, forKey: .points), start: try c.decode(Double.self, forKey: .start), end: try c.decode(Double.self, forKey: .end),
                      startTurn: try c.decodeIfPresent(Double.self, forKey: .startTurn) ?? 0, endTurn: try c.decodeIfPresent(Double.self, forKey: .endTurn) ?? 0)
            id = try c.decode(UUID.self, forKey: .id)
        }

        /// The same direction as −180 … 180°.
        public static func turn(_ d: Double) -> Double {
            guard d.isFinite else { return 0 }
            let r = d.remainder(dividingBy: 360)
            return r == -180 ? 180 : r
        }

        /// The curve as short straight pieces, in frame widths, y down; `span`: which two points each lies between.
        public func pieces(aspect: Double) -> [(a: CGPoint, b: CGPoint, span: Int)] {
            let p = points.map { CGPoint(x: $0.x, y: $0.y * aspect) }
            guard p.count > 1 else { return [] }
            func slope(_ i: Int, _ span: Int) -> CGPoint {
                if i == 0 || i == p.count - 1 || points[i].corner { return CGPoint(x: p[span + 1].x - p[span].x, y: p[span + 1].y - p[span].y) }
                return CGPoint(x: (p[i + 1].x - p[i - 1].x) / 2, y: (p[i + 1].y - p[i - 1].y) / 2)
            }
            var out: [(CGPoint, CGPoint, Int)] = []
            for s in 0..<(p.count - 1) {
                let a = p[s], b = p[s + 1], m = slope(s, s), n = slope(s + 1, s), straight = p.count == 2, steps = straight ? 1 : 12
                var last = a
                for k in 1...steps {
                    let t = Double(k) / Double(steps), t2 = t * t, t3 = t2 * t
                    let h0 = 2 * t3 - 3 * t2 + 1, h1 = t3 - 2 * t2 + t, h2 = 3 * t2 - 2 * t3, h3 = t3 - t2
                    let q = k == steps ? b : CGPoint(x: h0 * a.x + h1 * m.x + h2 * b.x + h3 * n.x, y: h0 * a.y + h1 * m.y + h2 * b.y + h3 * n.y)
                    if hypot(q.x - last.x, q.y - last.y) > 1e-6 { out.append((last, q, s)); last = q }
                }
            }
            return out
        }
    }

    /// The most any path smears at 100% Speed.
    var fastest: Double { paths.filter { $0.points.count > 1 }.map { max($0.start, $0.end) }.max() ?? 0 }
    var turns: Bool { spins.contains { $0.spin > 0 } }
}

enum BlurGalleryMotion {
    static let source = """
    // The disc moved onto itself so that `c` comes to its middle: how a circle seen in perspective
    // moves its centre. With -c, the way back.
    static float2 recentre(float2 d, float2 c) {
        float k = length(c);
        if (k < 1e-4) { return d; }
        float2 u = c / k, v = float2(-u.y, u.x);
        float a = dot(d, u);
        return ((a - k) * u + dot(d, v) * sqrt(1.0 - k * k) * v) / (1.0 - k * a);
    }

    // The mean of `src` over `turned` radians round the centre, in `n` steps. shape: how far it
    // turns, where the fade to the ellipse starts, and the part of the turn this pass covers.
    [[stitchable]] float4 bgSpin(coreimage::sampler own, coreimage::sampler src, float3 f, float2 at, float2 r, float2 turn, float2 centre,
                                 float3 shape, float n, coreimage::destination dest) {
        float2 p = dest.coord(), d = place(p, f) - at, side = float2(-turn.y, turn.x);
        float4 o = own.sample(own.transform(p));
        float2 q = float2(dot(d, turn), dot(d, side)) / r;
        if (dot(q, q) >= 1.0) { return o; }
        float2 z = recentre(q, centre);
        float angle = shape.x * (1.0 - ramp(shape.y, 1.0, length(z)));
        float arc = angle * length(z) * max(r.x, r.y) * f.z;
        if (arc < 0.05) { return o; }
        float4 acc = float4(0.0);
        for (int i = 0; i < int(n); i++) {
            float a = angle * shape.z * ((float(i) + 0.5) / n - 0.5), c = cos(a), s = sin(a);
            float2 w = recentre(float2(z.x * c - z.y * s, z.x * s + z.y * c), -centre) * r;
            float2 e = at + w.x * turn + w.y * side;
            acc += src.sample(src.transform(float2(f.x + e.x * f.z, f.y - e.y * f.z)));
        }
        return mix(o, acc / n, clamp((arc - 0.05) / 0.45, 0.0, 1.0));
    }

    // Which way and how far (of the fastest) each place smears, y up. `lines`: a pixel for each
    // piece of the paths, its ends below, and above the speeds at them and how far they turn it.
    [[stitchable]] float4 bgFlow(coreimage::sampler lines, float3 f, float n, coreimage::destination dest) {
        float2 p = place(dest.coord(), f);
        float3 acc = float3(0.0);
        for (int i = 0; i < int(n); i++) {
            float4 l = lines.sample(lines.transform(float2(float(i) + 0.5, 0.5)));
            float4 v = lines.sample(lines.transform(float2(float(i) + 0.5, 1.5)));
            float2 e = l.zw - l.xy, q = p - l.xy;
            float len = max(length(e), 1e-6), t = clamp(dot(q, e) / (len * len), 0.0, 1.0);
            q -= t * e;
            float w = dot(q, q) + 1e-4;
            w = len / (w * w);
            float a = mix(v.z, v.w, t), c = cos(a), s = sin(a);
            acc += w * float3(float2(e.x * c - e.y * s, e.x * s + e.y * c) / len * mix(v.x, v.y, t), 1.0);
        }
        return float4(acc.x / acc.z, -acc.y / acc.z, 0.0, 1.0);
    }

    static float2 flow(coreimage::sampler m, float2 p) { return m.sample(m.transform(p)).xy; }

    // The mean along the flow. way: the fastest smear in px, the part of it this pass covers, steps.
    // look: taper, 1 = only from behind (0 = from both sides), 1 = the first step is where it stands.
    [[stitchable]] float4 bgSmear(coreimage::sampler own, coreimage::sampler src, coreimage::sampler m, float3 way, float3 look, coreimage::destination dest) {
        float2 p = dest.coord();
        float4 o = own.sample(own.transform(p));
        float far = length(flow(m, p)) * way.x;
        if (far < 0.05) { return o; }
        int n = int(way.z);
        bool behind = look.y > 0.5, odd = !behind && n % 2 == 1;
        int each = behind ? n : n / 2;
        float h = way.x * way.y / way.z, sum = 0.0;
        float4 acc = float4(0.0);
        if (odd) { acc = src.sample(src.transform(p)); sum = 1.0; }
        for (int s = 0; s < (behind ? 1 : 2); s++) {
            float dir = s == 0 ? -1.0 : 1.0, gone = 0.0;
            float2 q = p;
            for (int i = 0; i < each; i++) {
                float step = i > 0 || odd ? h : (look.z > 0.5 ? 0.0 : h * 0.5);
                float2 half_way = q + dir * flow(m, q) * step * 0.5;
                q += dir * flow(m, half_way) * step;
                gone += step;
                float w = 1.0 - look.x * clamp(gone / (way.x * way.y * (behind ? 1.0 : 0.5)), 0.0, 1.0);
                acc += w * src.sample(src.transform(q));
                sum += w;
            }
        }
        return mix(o, acc / max(sum, 1e-5), clamp((far - 0.05) / 0.45, 0.0, 1.0));
    }

    [[stitchable]] float4 bgBetween(coreimage::sample_t a, coreimage::sample_t b, float t) { return mix(a, b, t); }
    """

    private static func between(_ a: CIImage, _ b: CIImage, _ t: Double, _ e: CGRect) -> CIImage {
        t <= 0 ? a : t >= 1 ? b : BlurGalleryRender.color("bgBetween", e, [a, b, t])
    }

    /// How many steps each of the two passes takes over `far` px.
    static func steps(_ far: Double) -> Int { min(max(Int((far * 1.2).squareRoot().rounded(.up)), 4), 48) / 2 * 2 }

    // MARK: Spin Blur

    static func spin(_ f: SmartFilter, _ pin: BlurGallery.SpinPin, _ img: CIImage, frame: CGRect, extent ext: CGRect) -> CIImage {
        guard pin.spin > 0 else { return img }
        let aspect = frame.height / frame.width, t = pin.angle * .pi / 180, whole = pin.spin * .pi / 180
        let hx = hypot(pin.rx * cos(t), pin.ry * sin(t)) * frame.width, hy = hypot(pin.rx * sin(t), pin.ry * cos(t)) * frame.width
        let box = CGRect(x: frame.minX + pin.x * frame.width - hx, y: frame.maxY - pin.y * frame.height - hy, width: 2 * hx, height: 2 * hy).insetBy(dx: -2, dy: -2)
        guard box.intersects(ext) else { return img }
        func pass(_ src: CIImage, _ part: Double, _ n: Int) -> CIImage {
            BlurGalleryRender.kernel("bgSpin").apply(extent: ext, roiCallback: { _, r in r.intersects(box) ? r.union(box) : r.insetBy(dx: -1, dy: -1) }, arguments: [
                img, SmartFilterEngine.edge(src, ext), CIVector(x: frame.minX, y: frame.maxY, z: frame.width), CIVector(x: pin.x, y: pin.y * aspect),
                CIVector(x: pin.rx, y: pin.ry), CIVector(x: cos(t), y: sin(t)), CIVector(x: pin.cx, y: pin.cy),
                CIVector(x: whole, y: pin.inner, z: part), Double(n),
            ]) ?? src
        }
        func smooth(_ part: Double) -> CIImage {
            let n = steps(whole * part * max(pin.rx, pin.ry) * frame.width)
            return pass(pass(img, part / Double(n), n), part, n)
        }
        let blurred = smooth(1), strobe = f.value("strobe") / 100
        guard strobe > 0 else { return blurred }
        // each flash lights as much of the turn as its duration
        let lit = min(f.value("flashduration") / pin.spin, 1)
        return between(blurred, pass(lit > 0 ? smooth(lit) : img, 1, Int(f.value("flashes"))), strobe, ext)
    }

    // MARK: Path Blur

    /// The flow over `ext` (bgFlow), made small and enlarged: it changes slowly.
    static func flow(_ g: BlurGallery, frame: CGRect, extent ext: CGRect) -> CIImage? {
        let most = g.fastest, aspect = frame.height / frame.width
        var ends: [Float] = [], speeds: [Float] = []
        for p in g.paths {
            let pieces = p.pieces(aspect: aspect), all = pieces.reduce(0) { $0 + hypot($1.b.x - $1.a.x, $1.b.y - $1.a.y) }
            var gone = 0.0
            for s in pieces {
                let len = hypot(s.b.x - s.a.x, s.b.y - s.a.y)
                func speed(_ d: Double) -> Float { Float((p.start + (p.end - p.start) * d / all) / most) }
                func turn(_ d: Double) -> Float { Float((p.startTurn + (p.endTurn - p.startTurn) * d / all) * .pi / 180) }
                ends += [Float(s.a.x), Float(s.a.y), Float(s.b.x), Float(s.b.y)]
                speeds += [speed(gone), speed(gone + len), turn(gone), turn(gone + len)]
                gone += len
            }
        }
        let n = ends.count / 4
        guard n > 0, most > 0 else { return nil }
        // the first row of a bitmap is its top one
        let lines = CIImage(bitmapData: (speeds + ends).withUnsafeBytes { Data($0) }, bytesPerRow: n * 16, size: CGSize(width: n, height: 2), format: .RGBAf, colorSpace: nil).samplingNearest()
        let k = min(max(max(ext.width, ext.height) / 512, 1), 8), small = CGRect(x: ext.minX / k, y: ext.minY / k, width: ext.width / k, height: ext.height / k).integral
        let map = BlurGalleryRender.kernel("bgFlow").apply(extent: small, roiCallback: { _, _ in CGRect(x: 0, y: 0, width: n, height: 2) },
                                                           arguments: [lines, CIVector(x: frame.minX / k, y: frame.maxY / k, z: frame.width / k), Double(n)])
        return map?.clampedToExtent().transformed(by: CGAffineTransform(scaleX: k, y: k))
    }

    static func path(_ f: SmartFilter, _ g: BlurGallery, _ img: CIImage, frame: CGRect, extent ext: CGRect, scale: CGFloat) -> CIImage {
        let most = g.fastest * f.value("speed") / 100 * scale
        guard most >= 0.05, let flow = flow(g, frame: frame, extent: ext) else { return img }
        let sync = f.value("flash") >= 0.5, behind = sync || f.value("centered") < 0.5
        func pass(_ src: CIImage, _ part: Double, _ n: Int, taper: Double = 0, behind: Bool = false, first: Bool = false) -> CIImage {
            let reach = most * part * (behind ? 1 : 0.5) + 2
            return BlurGalleryRender.kernel("bgSmear").apply(extent: ext, roiCallback: { _, r in r.insetBy(dx: -reach, dy: -reach) }, arguments: [
                img, SmartFilterEngine.edge(src, ext), flow, CIVector(x: most, y: part, z: Double(n)), CIVector(x: taper, y: behind ? 1 : 0, z: first ? 1 : 0),
            ]) ?? src
        }
        let n = steps(most), taper = f.value("taper") / 100
        var out = pass(pass(img, 1 / Double(n), n), 1, n, taper: taper, behind: behind)
        let strobe = f.value("strobe") / 100
        if strobe > 0 { out = between(out, pass(img, 1, Int(f.value("flashes")), taper: taper, behind: behind, first: true), strobe, ext) }
        // the flash at the end of the exposure: the picture as it stands, over its trail
        return sync ? between(out, img, 0.5, ext) : out
    }
}
