import CoreGraphics
import CoreImage
import Foundation
import simd

// Adaptive Wide Angle on a layer: the constraints as curves on the picture, the solved map kept for as long as the
// settings are the same, and the kernel that draws the result from a net of places in the picture.

/// A filter's settings worked out for a frame of one shape.
public final class WideAngleResult: @unchecked Sendable {
    let map: WideAngleMap
    let scale: Double
    let move: SIMD2<Double>
    /// For each line constraint and each polygon, whether it could be used.
    public let lineValid: [Bool], polygonValid: [Bool]
    /// The picture's places over twice the frame's width and height, from its middle.
    let cols: Int, rows: Int, net: [SIMD3<Float>]
    let netImage: CIImage

    private init(_ f: SmartFilter, _ lens: WideAngleLens) {
        let g = f.wideAngle ?? WideAngle()
        var tracks: [WideAngleTrack] = [], pieces: [WideAnglePiece] = [], lineOK: [Bool] = [], polygonOK: [Bool] = []
        for l in g.lines {
            // the map is solved over the picture: what a constraint has past its edge goes on from there
            let t = Self.curve(l, lens).map { Self.inside($0, lens) }
            lineOK.append((t?.count ?? 0) > 2)
            if let t { tracks.append(WideAngleTrack(points: t, angle: l.orientation.angle.map { $0 * .pi / 180 })) }
        }
        for p in g.polygons {
            let flat = Self.sides(p, lens).flatMap { WideAnglePiece(Self.corners(p, lens), sides: $0, lens) }
            polygonOK.append(flat != nil)
            if let flat { pieces.append(flat) }
        }
        lineValid = lineOK; polygonValid = polygonOK
        map = WideAngleSolver.solve(lens, tracks, pieces: pieces)
        scale = f.value("scale") / 100
        move = SIMD2(g.moveX * 2 * lens.w, g.moveY * 2 * lens.h)
        let across = 193
        (cols, rows) = lens.w >= lens.h ? (across, max(17, Int((Double(across) * lens.h / lens.w).rounded()))) : (max(17, Int((Double(across) * lens.w / lens.h).rounded())), across)
        net = map.net(cols: cols, rows: rows, origin: (SIMD2(-2 * lens.w, -2 * lens.h) - move) / scale, size: SIMD2(4 * lens.w, 4 * lens.h) / scale)
        var px = [Float](repeating: 1, count: net.count * 4)
        for (i, n) in net.enumerated() { px[i * 4] = n.x; px[i * 4 + 1] = n.y; px[i * 4 + 2] = n.z }
        netImage = CIImage(bitmapData: px.withUnsafeBufferPointer { Data(buffer: $0) }, bytesPerRow: cols * 16, size: CGSize(width: cols, height: rows), format: .RGBAf, colorSpace: nil).samplingNearest()
    }

    // MARK: Kept results

    private struct Key: Hashable { var lens: WideAngleLens, geometry: WideAngle?, scale: Double }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var kept: [(Key, WideAngleResult)] = []

    /// The result for a frame `width` × `height` (px of any size: only its shape matters).
    public static func of(_ f: SmartFilter, width: Double, height: Double) -> WideAngleResult {
        let lens = WideAngleLens.of(f, aspect: (height / max(width, 1e-6) * 5000).rounded() / 5000), key = Key(lens: lens, geometry: f.wideAngle, scale: f.value("scale"))
        lock.lock()
        if let i = kept.firstIndex(where: { $0.0 == key }) { let k = kept.remove(at: i); kept.append(k); lock.unlock(); return k.1 }
        lock.unlock()
        let r = WideAngleResult(f, lens)
        lock.lock(); kept.append((key, r)); if kept.count > 12 { kept.removeFirst() }; lock.unlock()
        return r
    }

    // MARK: Places (fractions of the frame, from its top-left corner)

    private func unit(_ p: WideAngle.Point) -> SIMD2<Double> { SIMD2((p.x * 2 - 1) * map.lens.w, (p.y * 2 - 1) * map.lens.h) }
    private func point(_ u: SIMD2<Double>) -> WideAngle.Point { WideAngle.Point((u.x / map.lens.w + 1) / 2, (u.y / map.lens.h + 1) / 2) }

    /// Where a place in the picture is in the result.
    public func forward(_ p: WideAngle.Point) -> WideAngle.Point { point(map.forward(unit(p)).0 * scale + move) }
    /// Where a place in the result comes from; nil where there's no picture to come from.
    public func back(_ p: WideAngle.Point) -> WideAngle.Point? { map.back((unit(p) - move) / scale).map(point) }

    /// A constraint's curve on the picture as it was: the way the lens draws the straight line between its ends.
    public func curve(_ l: WideAngle.Line) -> [WideAngle.Point]? { Self.curve(l, map.lens)?.map(point) }
    public func sides(_ p: WideAngle.Polygon) -> [[WideAngle.Point]]? { Self.sides(p, map.lens).map { $0.map { $0.map(point) } } }

    private static func inside(_ t: [SIMD2<Double>], _ lens: WideAngleLens) -> [SIMD2<Double>] { t.filter { abs($0.x) <= lens.w * 1.0001 && abs($0.y) <= lens.h * 1.0001 } }

    /// How far, in fractions of the frame's width, the part of a constraint's curve in the picture strays from a straight line in the result.
    public func stray(_ l: WideAngle.Line) -> Double? {
        Self.curve(l, map.lens).map { Self.stray(Self.inside($0, map.lens).map { map.forward($0).0 * scale }) / (2 * map.lens.w) }
    }
    static func stray(_ q: [SIMD2<Double>]) -> Double {
        let m = q.reduce(.zero, +) / Double(max(q.count, 1))
        var xx = 0.0, xy = 0.0, yy = 0.0
        for z in q { let d = z - m; xx += d.x * d.x; xy += d.x * d.y; yy += d.y * d.y }
        let t = atan2(2 * xy, xx - yy) / 2, n = SIMD2(-sin(t), cos(t))
        return q.map { abs(simd_dot($0 - m, n)) }.max() ?? 0
    }

    private static func curve(_ l: WideAngle.Line, _ lens: WideAngleLens) -> [SIMD2<Double>]? {
        func u(_ p: WideAngle.Point) -> SIMD2<Double> { SIMD2((p.x * 2 - 1) * lens.w, (p.y * 2 - 1) * lens.h) }
        return curve(u(l.a), u(l.b), bend: l.bend, lens)
    }

    /// The great circle's arc between two places. nil when it's too short to have a direction, or the lens can't see
    /// all of it (a panorama's arc over its edge).
    static func curve(_ a: SIMD2<Double>, _ b: SIMD2<Double>, bend: Double = 0, _ lens: WideAngleLens) -> [SIMD2<Double>]? {
        let long = simd_length(b - a)
        guard long > 0.01, long.isFinite else { return nil }
        let da = lens.direction(a), db = lens.direction(b), t = acos(min(max(simd_dot(da, db), -1), 1))
        guard t > 1e-4, t < .pi - 0.05 else { return nil }
        let n = min(max(Int(long * 60), 8), 120)
        var out: [SIMD2<Double>] = []
        let across = SIMD2(-(b - a).y, (b - a).x) / long
        for i in 0...n {
            let s = Double(i) / Double(n)
            guard let p = i == 0 ? a : i == n ? b : lens.place(simd_normalize((sin((1 - s) * t) * da + sin(s * t) * db) / sin(t))) else { return nil }
            if let last = out.last, simd_length(p - last) > long * 0.5 { return nil }
            out.append(p + across * (bend * 4 * s * (1 - s)))
        }
        return out
    }

    private static func corners(_ p: WideAngle.Polygon, _ lens: WideAngleLens) -> [SIMD2<Double>] { p.points.map { SIMD2(($0.x * 2 - 1) * lens.w, ($0.y * 2 - 1) * lens.h) } }

    /// A polygon's sides, as the lens draws them.
    private static func sides(_ p: WideAngle.Polygon, _ lens: WideAngleLens) -> [[SIMD2<Double>]]? {
        let c = corners(p, lens)
        guard c.count > 2 else { return nil }
        var out: [[SIMD2<Double>]] = []
        for i in c.indices { guard let s = curve(c[i], c[(i + 1) % c.count], lens) else { return nil }; out.append(s) }
        return out
    }
}

extension WideAngleLens {
    /// The lens a filter's settings describe, for a frame of a shape (height ÷ width).
    static func of(_ f: SmartFilter, aspect: Double) -> WideAngleLens {
        let kind = WideAngle.Correction(rawValue: Int(f.value("correction"))) ?? .perspective
        var l = WideAngleLens(kind == .fisheye ? .fisheye : kind == .spherical ? .spherical : .perspective, focal: f.value("focal"), crop: f.value("crop"), aspect: aspect)
        if kind == .auto, let p = f.wideAngle?.profile, let m = p.distortion {
            let fr = p.frameRect(in: CGRect(x: -l.w, y: -l.h, width: 2 * l.w, height: 2 * l.h)), side = Double(max(fr.width, fr.height))
            l.radial = m
            l.centre = SIMD2(Double(fr.minX) + m.cx * Double(fr.width), -(Double(fr.maxY) - m.cy * Double(fr.height)))
            l.focal = SIMD2(m.fx, m.fy) * side
            l.f = (l.focal.x + l.focal.y) / 2
        }
        return l
    }
}

enum WideAngleRender {
    static let source = """
    #include <CoreImage/CoreImage.h>
    using namespace metal;

    static float4 waCurve(float t) {
        float t2 = t * t, t3 = t2 * t;
        return float4(-0.5 * t3 + t2 - 0.5 * t, 1.5 * t3 - 2.5 * t2 + 1.0, -1.5 * t3 + 2.0 * t2 + 0.5 * t, 0.5 * t3 - 0.5 * t2);
    }

    // The picture's place for a place in the net (nodes), smoothly between its nodes; z: 1 where there is one.
    static float3 waPlace(coreimage::sampler net, float2 g, float2 size) {
        float2 b = floor(g), f = g - b;
        float4 wx = waCurve(f.x), wy = waCurve(f.y);
        float2 at = float2(0.0);
        float ok = 1.0;
        for (int j = 0; j < 4; j++) {
            for (int i = 0; i < 4; i++) {
                float2 n = clamp(b + float2(float(i - 1), float(j - 1)), float2(0.0), size - 1.0);
                float4 c = net.sample(net.transform(float2(n.x + 0.5, size.y - 0.5 - n.y)));
                at += c.xy * wx[i] * wy[j];
                ok = min(ok, c.z);
            }
        }
        return float3(at, ok);
    }

    static float4 waTap(coreimage::sampler src, float2 q, float4 box) {
        float2 p = q - 0.5, f = fract(p), base = floor(p) + 0.5;
        float4 wx = waCurve(f.x), wy = waCurve(f.y), acc = float4(0.0), mn = float4(1e9), mx = float4(-1e9);
        for (int j = 0; j < 4; j++) {
            for (int i = 0; i < 4; i++) {
                float2 t = base + float2(float(i - 1), float(j - 1));
                float4 c = (t.x < box.x || t.y < box.y || t.x > box.x + box.z || t.y > box.y + box.w) ? float4(0.0) : src.sample(src.transform(t));
                acc += c * wx[i] * wy[j];
                if ((i == 1 || i == 2) && (j == 1 || j == 2)) { mn = min(mn, c); mx = max(mx, c); }
            }
        }
        return clamp(acc, mn, mx);
    }

    // frame: its middle, its half-diagonal in px, and half the net's width and height. The net runs from the
    // top; working space's y goes up. Where the picture is squeezed, its pixels are averaged.
    [[stitchable]] float4 waDraw(coreimage::sampler src, coreimage::sampler net, float3 frame, float2 reach, float2 size, float4 box,
                                 coreimage::destination dest) {
        float2 u = (dest.coord() - frame.xy) / frame.z;
        u.y = -u.y;
        float2 per = (size - 1.0) / (2.0 * reach), g = (u + reach) * per;
        if (g.x < 0.0 || g.y < 0.0 || g.x > size.x - 1.0 || g.y > size.y - 1.0) { return float4(0.0); }
        float3 p = waPlace(net, g, size);
        if (p.z < 0.5) { return float4(0.0); }
        float2 step = per / frame.z;
        float2 q = frame.xy + float2(p.x, -p.y) * frame.z;
        float3 px = waPlace(net, g + float2(step.x, 0.0), size), py = waPlace(net, g + float2(0.0, step.y), size);
        float2 a = float2(px.x - p.x, p.y - px.y) * frame.z, b = float2(py.x - p.x, p.y - py.y) * frame.z;
        float long_ = max(length(a), length(b));
        if (long_ < 1.35) { return waTap(src, q, box); }
        int n = int(clamp(ceil(long_ * 1.25), 2.0, 6.0));
        float4 acc = float4(0.0);
        for (int j = 0; j < n; j++) {
            for (int i = 0; i < n; i++) {
                float2 o = (float2(float(i), float(j)) + 0.5) / float(n) - 0.5;
                acc += src.sample(src.transform(q + a * o.x + b * o.y));
            }
        }
        return acc / float(n * n);
    }
    """

    nonisolated(unsafe) private static var compiled: CIKernel?
    private static let lock = NSLock()
    static var kernel: CIKernel {
        lock.lock(); defer { lock.unlock() }
        if let k = compiled { return k }
        do {
            guard let k = try CIKernel.kernels(withMetalString: "// photon adaptive wide angle kernel\n" + source).first(where: { $0.name == "waDraw" }) else { fatalError("No Adaptive Wide Angle kernel") }
            compiled = k
            return k
        } catch { fatalError("Adaptive Wide Angle kernel failed to compile: \(error)") }
    }

    /// `img` through the filter, its frame at `frame` (working space, y up), over `extent`.
    static func apply(_ f: SmartFilter, to img: CIImage, frame b: CGRect, extent: CGRect) -> CIImage {
        guard b.width >= 4, b.height >= 4 else { return img }
        let r = WideAngleResult.of(f, width: Double(b.width), height: Double(b.height))
        let R = hypot(Double(b.width), Double(b.height)) / 2, mid = SIMD2(Double(b.midX), Double(b.midY)), hw = r.map.lens.w * 2, hh = r.map.lens.h * 2
        let net = r.net, cols = r.cols, rows = r.rows, netBox = r.netImage.extent
        let roi: CIKernelROICallback = { i, t in
            guard i == 0 else { return netBox }
            func c(_ v: Double, _ n: Int) -> Int { min(max(Int(v), 0), n - 1) }
            let x0 = c(((Double(t.minX) - mid.x) / R + hw) / (2 * hw) * Double(cols - 1) - 1, cols), x1 = c(((Double(t.maxX) - mid.x) / R + hw) / (2 * hw) * Double(cols - 1) + 2, cols)
            let y0 = c(((mid.y - Double(t.maxY)) / R + hh) / (2 * hh) * Double(rows - 1) - 1, rows), y1 = c(((mid.y - Double(t.minY)) / R + hh) / (2 * hh) * Double(rows - 1) + 2, rows)
            var lo = SIMD2<Float>(repeating: .infinity), hi = SIMD2<Float>(repeating: -.infinity)
            for y in y0...y1 { for x in x0...x1 { let n = net[y * cols + x]; if n.z > 0.5 { lo = simd_min(lo, SIMD2(n.x, n.y)); hi = simd_max(hi, SIMD2(n.x, n.y)) } } }
            guard lo.x <= hi.x else { return CGRect(x: b.minX, y: b.minY, width: 1, height: 1) }
            let box = CGRect(x: mid.x + Double(lo.x) * R, y: mid.y - Double(hi.y) * R, width: Double(hi.x - lo.x) * R, height: Double(hi.y - lo.y) * R)
            let q = box.insetBy(dx: -8, dy: -8).intersection(b.insetBy(dx: -4, dy: -4))
            return q.isNull ? CGRect(x: b.minX, y: b.minY, width: 1, height: 1) : q
        }
        let out = kernel.apply(extent: extent, roiCallback: roi, arguments: [
            img, r.netImage, CIVector(x: mid.x, y: mid.y, z: R), CIVector(x: hw, y: hh), CIVector(x: CGFloat(cols), y: CGFloat(rows)), CIVector(cgRect: b)])
        return out?.cropped(to: extent) ?? img
    }
}

extension SmartFilter {
    /// What a new Adaptive Wide Angle starts with: the photo's own focal length and crop factor, and Auto when a lens
    /// profile matches (Fisheye for a fisheye lens, Full Spherical for a picture twice as wide as high).
    public static func wideAngle(for c: LensProfileContext, library: LensProfileLibrary = .shared) -> SmartFilter {
        var f = SmartFilter(.adaptiveWideAngle)
        f.wideAngle = WideAngle()
        if let s = c.shot {
            if let v = s.focalLength { f["focal"] = v }
            // a photo cropped in Camera Raw is the picture of a smaller sensor
            f["crop"] = (WideAngle.cropFactor(c) * 100).rounded() / 100
        }
        let lens = [c.shot?.lens, c.shot?.model].compactMap { $0 }.joined(separator: " ").lowercased()
        if lens.contains("fisheye") || lens.contains("fish-eye") { f["correction"] = Double(WideAngle.Correction.fisheye.rawValue) }
        else if WideAngle.isPanorama(c.layerSize) { f["correction"] = Double(WideAngle.Correction.spherical.rawValue) }
        else if let p = WideAngle.profile(for: c, library: library) {
            f.wideAngle?.profile = p
            f["correction"] = Double(WideAngle.Correction.auto.rawValue)
        }
        return f
    }
}

extension WideAngle {
    /// Full Spherical is for a picture of everything round the camera: twice as wide as high.
    public static func isPanorama(_ s: CGSize) -> Bool { s.height > 0 && abs(s.width / s.height - 2) < 0.02 }

    /// The photo's crop factor (1 when it doesn't say), and more for what Camera Raw's crop took off.
    public static func cropFactor(_ c: LensProfileContext) -> Double {
        let w = Double(c.shot?.pixelWidth ?? 3), h = Double(c.shot?.pixelHeight ?? 2)
        var less = 1.0
        if let k = c.crop {
            let a = Double(k.w) * w, b = Double(k.h) * h
            less = (a * a + b * b).squareRoot() / (w * w + h * h).squareRoot()
        }
        let own: Double = c.shot?.cropFactor ?? 1
        return min(max(own / max(less, 0.05), 0.1), 10)
    }

    /// Auto's profile: the installed one that matches the photo and says how its lens bends lines.
    public static func profile(for c: LensProfileContext, library: LensProfileLibrary = .shared) -> LensProfileCorrection? {
        guard c.shot != nil, let m = library.best(for: c.shot), let p = try? library.profile(m.profile) else { return nil }
        let r = LensProfileCorrection.resolve(p, context: c, automatic: true)
        return r.distortion == nil ? nil : r
    }

    /// Why a correction can't be used on a layer, nil when it can.
    public static func problem(_ c: Correction, size: CGSize, profile: LensProfileCorrection?) -> String? {
        switch c {
        case .spherical where !isPanorama(size): "Full Spherical needs a picture twice as wide as it is high (360° × 180°)."
        case .auto where profile?.distortion == nil: "Auto needs a lens profile for the photo, and none matches it. Choose Perspective or Fisheye."
        default: nil
        }
    }
}

extension WideAngleResult {
    /// `img` through a filter (the window's preview): its frame at `frame`, px with y up.
    public static func draw(_ f: SmartFilter, on img: CIImage, frame: CGRect) -> CIImage {
        WideAngleRender.apply(f, to: img, frame: frame, extent: img.extent)
    }
}
