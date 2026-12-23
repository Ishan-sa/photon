import CoreGraphics
import CoreImage
import CryptoKit
import Foundation
import ImageIO

// Photoshop's four filters that take more than sliders: Other ▸ Custom (a 5 × 5 table of weights),
// Distort ▸ Displace (a second picture says how far each pixel moves), Distort ▸ Shear (a curve
// down the picture) and Stylize ▸ Extrude (blocks or pyramids standing out of it).

/// The picture that Displace moves pixels by, kept in the document's `assets/`
/// ("displace-<hash>.png"), so that the document looks the same on another Mac. Its numbers count,
/// not its colours: red moves pixels across, green down; 128 leaves them where they are.
public struct DisplaceMap: Codable, Equatable, Hashable, Sendable {
    /// The file it was read from, as the dialog shows it.
    public var name: String
    public var assetID: String
    public var width: Int
    public var height: Int

    public enum Failure: Error, CustomStringConvertible, LocalizedError {
        case unreadable(String)
        public var description: String { switch self { case .unreadable(let n): "“\(n)” isn't a picture that can be read" } }
        public var errorDescription: String? { description }
    }

    /// A plain name of its own kind: a document from elsewhere can't point at other files.
    static func validAsset(_ id: String) -> Bool { id.hasPrefix("displace-") && id.hasSuffix(".png") && !id.contains("/") }

    /// Reads a picture (PSD, as Photoshop wants, or any other kind) and keeps it in the document.
    public static func load(_ url: URL, into package: DocumentPackage) throws -> DisplaceMap {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil), let cg = CGImageSourceCreateImageAtIndex(src, 0, nil), cg.width > 0, cg.height > 0,
              let flat = numbers(cg) else { throw Failure.unreadable(url.lastPathComponent) }
        try package.ensureFolders()
        let tmp = package.assetsDirectory.appendingPathComponent(".displace-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: tmp) }
        try DocumentPackage.writePNG(flat, to: tmp)
        let id = "displace-" + SHA256.hash(data: try Data(contentsOf: tmp)).prefix(16).map { String(format: "%02x", $0) }.joined() + ".png"
        let dest = package.assetURL(id)
        if !FileManager.default.fileExists(atPath: dest.path) { try FileManager.default.moveItem(at: tmp, to: dest) }
        return DisplaceMap(name: url.lastPathComponent, assetID: id, width: flat.width, height: flat.height)
    }

    /// The picture's own numbers at 8 bits, whatever profile it is in, over the grey that moves nothing.
    private static func numbers(_ cg: CGImage) -> CGImage? {
        let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
        let own = cg.colorSpace
        // a grey picture keeps its greys, an RGB one its R, G and B; others (CMYK, Lab, indexed) are converted
        let grey = own?.model == .monochrome
        let space = grey || own?.model == .rgb ? own! : srgb
        guard let ctx = CGContext(data: nil, width: cg.width, height: cg.height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: grey ? CGImageAlphaInfo.none.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue)
                ?? CGContext(data: nil, width: cg.width, height: cg.height, bitsPerComponent: 8, bytesPerRow: 0, space: srgb, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        let r = CGRect(x: 0, y: 0, width: cg.width, height: cg.height), mid = CGFloat(128) / 255
        let n = ctx.colorSpace?.numberOfComponents ?? 3
        if let c = CGColor(colorSpace: ctx.colorSpace ?? srgb, components: Array(repeating: mid, count: n) + [1]) { ctx.setFillColor(c); ctx.fill(r) }
        ctx.interpolationQuality = .none
        ctx.draw(cg, in: r)
        return ctx.makeImage()
    }

    /// The same map in another document (Last Filter used there).
    public func copied(from: DocumentPackage, to: DocumentPackage) throws {
        let dest = to.assetURL(assetID)
        guard Self.validAsset(assetID), !FileManager.default.fileExists(atPath: dest.path) else { return }
        try to.ensureFolders()
        try FileManager.default.copyItem(at: from.assetURL(assetID), to: dest)
    }
}

/// Shear's curve: how far each row moves, from the layer's top (0) to its bottom (1).
public struct ShearCurve: Codable, Equatable, Hashable, Sendable {
    public struct Point: Codable, Equatable, Hashable, Sendable {
        /// Down the layer, 0…1.
        public var at: Double
        /// To the right, in widths of the layer, −0.5…0.5 (the sides of the dialog's box).
        public var shift: Double
        public init(_ at: Double, _ shift: Double) { self.at = at; self.shift = shift }
    }

    /// In order from the top; the first is at 0 and the last at 1.
    public private(set) var points: [Point]
    public static let straight = ShearCurve([])
    public static let limit = 16

    public init(_ p: [Point]) {
        var out: [Point] = []
        for q in p.filter({ $0.at.isFinite && $0.shift.isFinite }).sorted(by: { $0.at < $1.at }) {
            let c = Point(min(max(q.at, 0), 1), min(max(q.shift, -0.5), 0.5))
            if let l = out.last, c.at - l.at < 0.005 { out[out.count - 1] = Point(l.at, c.shift) } else { out.append(c) }
        }
        if out.count > Self.limit { out = Array(out.prefix(Self.limit - 1)) + [out[out.count - 1]] }
        if out.isEmpty { out = [Point(0, 0), Point(1, 0)] }
        if out[0].at > 0 { out.insert(Point(0, out[0].shift), at: 0) }
        if out[out.count - 1].at < 1 { out.append(Point(1, out[out.count - 1].shift)) }
        points = out
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init((try? c.decode([Point].self, forKey: .points)) ?? [])
    }

    public var isStraight: Bool { points.allSatisfy { $0.shift == 0 } }

    /// A smooth curve through the points.
    public func value(_ y: Double) -> Double {
        let p = points, y = min(max(y, 0), 1)
        guard let i = p.indices.dropLast().last(where: { p[$0].at <= y }) else { return p[0].shift }
        func slope(_ k: Int) -> Double {
            let a = max(k - 1, 0), b = min(k + 1, p.count - 1)
            return (p[b].shift - p[a].shift) / (p[b].at - p[a].at)
        }
        let h = p[i + 1].at - p[i].at, t = (y - p[i].at) / h, u = t * t * (3 - 2 * t)
        return p[i].shift * (1 - u) + p[i + 1].shift * u + h * (t * (1 - t) * (1 - t) * slope(i) - t * t * (1 - t) * slope(i + 1))
    }

    /// "0:0/50:20/100:0": % down : % of the width to the right.
    public init(text: String) throws {
        let p = try text.split(separator: "/").map { w -> Point in
            let n = try w.split(separator: ":").map { try SmartFilterParams.number(String($0)) }
            guard n.count == 2 else { throw SmartFilterParams.BadValue("“\(w)”: a point is down:right, in % of the layer (0:0/50:20/100:0)") }
            return Point(n[0] / 100, n[1] / 100)
        }
        guard !p.isEmpty else { throw SmartFilterParams.BadValue("points needs down:right pairs, in % of the layer (0:0/50:20/100:0)") }
        self.init(p)
    }

    public var text: String {
        func n(_ v: Double) -> String { let r = (v * 1000).rounded() / 10; return r == r.rounded() ? String(Int(r)) : String(r) }
        return points.map { "\(n($0.at)):\(n($0.shift))" }.joined(separator: "/")
    }
}

extension SmartFilter {
    /// Custom's 25 weights, row by row from the top left (Photoshop's own to start with: 5 in the
    /// middle, −1 beside it).
    public var weights: [Int] {
        get {
            (0..<25).map { i in
                guard let v = values["w\(i)"], v.isFinite else { return i == 12 ? 5 : [7, 11, 13, 17].contains(i) ? -1 : 0 }
                return Int(min(max(v, -999), 999))
            }
        }
        set { for i in 0..<25 { values["w\(i)"] = Double(min(max(newValue.indices.contains(i) ? newValue[i] : 0, -999), 999)) } }
    }

    /// 25 numbers row by row, or 9 for the middle 3 × 3, with anything between them.
    static func weights(text: String) throws -> [Int] {
        let n = text.split(whereSeparator: { ":/;, []".contains($0) }).map { Int($0) }
        guard n.allSatisfy({ $0.map { abs($0) <= 999 } == true }), n.count == 25 || n.count == 9 else {
            throw SmartFilterParams.BadValue("matrix is 25 whole numbers from -999 to 999, row by row (0:0:0:0:0/0:0:-1:0:0/…), or 9 for the middle 3 × 3")
        }
        let v = n.map { $0! }
        guard v.count == 9 else { return v }
        return (0..<25).map { i in (1...3).contains(i / 5) && (1...3).contains(i % 5) ? v[(i / 5 - 1) * 3 + i % 5 - 1] : 0 }
    }

    public var weightsText: String { (0..<5).map { r in weights[r * 5..<r * 5 + 5].map(String.init).joined(separator: ":") }.joined(separator: "/") }

    /// Photoshop's .acf file: the 25 weights, the scale and the offset, two bytes each.
    public var customFile: Data {
        var d = Data()
        for v in weights + [Int(value("scale")), Int(value("offset"))] { withUnsafeBytes(of: Int16(v).bigEndian) { d.append(contentsOf: $0) } }
        return d
    }

    public mutating func load(customFile d: Data) throws {
        let b = [UInt8](d)
        guard b.count == 54 else { throw SmartFilterParams.BadValue("it isn't a custom filter (.acf) file") }
        let n = (0..<27).map { Int(Int16(bitPattern: UInt16(b[$0 * 2]) << 8 | UInt16(b[$0 * 2 + 1]))) }
        guard n.prefix(25).allSatisfy({ abs($0) <= 999 }), n[25] >= 1 else { throw SmartFilterParams.BadValue("it isn't a custom filter (.acf) file") }
        weights = Array(n.prefix(25)); self["scale"] = Double(n[25]); self["offset"] = Double(n[26])
    }

    /// What these filters have beside their settings, for lists.
    var extraSummary: String? {
        switch kind {
        case .custom: "Matrix: \(weightsText)"
        case .displace: "Map: \(displaceMap?.name ?? "none")"
        case .shear: "Curve: \((shear ?? .straight).text)"
        default: nil
        }
    }
}

enum ShapeFilterKernels {
    static let sources: [String: String] = [
        "mfCustom": """
        [[stitchable]] float4 mfCustom(coreimage::sampler src, float4 a, float4 b, float4 c, float4 d, float4 e, float4 f, float last,
                                       float scale, float offset, float s, coreimage::destination dest) {
            float w[25] = { a.x, a.y, a.z, a.w, b.x, b.y, b.z, b.w, c.x, c.y, c.z, c.w, d.x, d.y, d.z, d.w, e.x, e.y, e.z, e.w, f.x, f.y, f.z, f.w, last };
            float2 p = dest.coord(); float4 here = src.sample(src.transform(p)); float3 mine = unpre(here), v = float3(0.0);
            for (int i = 0; i < 25; i++) {
                if (w[i] == 0.0) { continue; }
                float4 n = src.sample(src.transform(p + float2(float(i % 5 - 2), float(2 - i / 5)) * s));
                v += w[i] * (n.a > 0.0 ? unpre(n) : mine);
            }
            return float4(clamp(v / scale + offset, 0.0, 1.0) * here.a, here.a);
        }
        """,
        // `at` is where the map's top left corner is; `size` its size in render px (it repeats past that).
        "mfDisplace": """
        [[stitchable]] float4 mfDisplace(coreimage::sampler src, coreimage::sampler map, float4 box, float2 at, float2 size, float2 k, float wrap, coreimage::destination dest) {
            float2 p = dest.coord();
            if (p.x < box.x || p.y < box.y || p.x > box.x + box.z || p.y > box.y + box.w) { return src.sample(src.transform(p)); }
            float2 q = float2(p.x - at.x, at.y - p.y); q -= size * floor(q / size);
            q = clamp(q, float2(0.5), max(size - 0.5, float2(0.5)));
            float2 v = map.sample(map.transform(float2(q.x, size.y - q.y))).rg * 255.0 - 128.0;
            v = select(v, float2(0.0), abs(v) < 0.02);
            p += float2(v.x, -v.y) * k;
            if (wrap > 0.5) { p = box.xy + (p - box.xy) - box.zw * floor((p - box.xy) / box.zw); }
            return src.sample(src.transform(clamp(p, box.xy + 0.5, box.xy + box.zw - 0.5)));
        }
        """,
        "mfShear": """
        [[stitchable]] float4 mfShear(coreimage::sampler src, coreimage::sampler curve, float4 box, float n, float wrap, coreimage::destination dest) {
            float2 p = dest.coord();
            if (p.x < box.x || p.y < box.y || p.x > box.x + box.z || p.y > box.y + box.w) { return src.sample(src.transform(p)); }
            float y = (box.y + box.w - p.y) / box.w;
            p.x -= curve.sample(curve.transform(float2(y * (n - 1.0) + 0.5, 0.5))).r * box.z;
            if (wrap > 0.5) { p.x = box.x + (p.x - box.x) - box.z * floor((p.x - box.x) / box.z); }
            return src.sample(src.transform(float2(clamp(p.x, box.x + 0.5, box.x + box.z - 0.5), p.y)));
        }
        """,
        // Looks down a line from the eye, over the middle of the layer, through each block it passes
        // until it meets one: the front if it comes in from above, a side if through the wall.
        // `cells` is one px for each block, its mean colour; `far` the eye's distance.
        "mfExtrude": """
        [[stitchable]] float4 mfExtrude(coreimage::sampler src, coreimage::sampler cells, float4 box, float size, float depth, float far, float seed,
                                        float pyramids, float level, float solid, float whole, coreimage::destination dest) {
            float2 p = dest.coord(); float4 here = src.sample(src.transform(p));
            if (here.a <= 0.0 || p.x < box.x || p.y < box.y || p.x > box.x + box.z || p.y > box.y + box.w) { return here; }
            float2 all = box.zw / size, mid = all * 0.5; float3 sum = float3(0.0); int plain = 0;
            for (int sub = 0; sub < 4; sub++) {
                float2 at = p + float2((sub & 1) != 0 ? 0.25 : -0.25, sub > 1 ? 0.25 : -0.25);
                float2 q = clamp(float2(at.x - box.x, box.y + box.w - at.y) / size, float2(1e-4), all - 1e-4), d = q - mid;
                float z = depth; float2 now = mid + d * (1.0 - z / far); int2 i = int2(floor(now));
                int axis = -1; bool done = false; float3 col = unpre(here);
                for (int step = 0; step < 420 && !done; step++) {
                    float4 mean = cells.sample(cells.transform(float2(i) + 0.5)); float3 avg = unpre(mean);
                    float h = depth * (level > 0.5 ? clamp(luma(avg), 0.0, 1.0) : rnd(i, int(seed)));
                    if (whole > 0.5) {
                        float2 lo = float2(i), hi = lo + 1.0; float g = 1.0 / (1.0 - h / far);
                        float2 l = pyramids > 0.5 ? lo : mid + (lo - mid) * g, u = pyramids > 0.5 ? hi : mid + (hi - mid) * g;
                        if (min(l.x, l.y) < -1e-3 || u.x > all.x + 1e-3 || u.y > all.y + 1e-3) { h = 0.0; }
                    }
                    // where the line leaves this block's ground
                    float zx = d.x > 0.0 ? far * (1.0 - (float(i.x + 1) - mid.x) / d.x) : d.x < 0.0 ? far * (1.0 - (float(i.x) - mid.x) / d.x) : -1.0;
                    float zy = d.y > 0.0 ? far * (1.0 - (float(i.y + 1) - mid.y) / d.y) : d.y < 0.0 ? far * (1.0 - (float(i.y) - mid.y) / d.y) : -1.0;
                    float out = max(max(zx, zy), 0.0); bool last = max(zx, zy) <= 0.0;
                    if (pyramids < 0.5) {
                        if (h >= z && axis >= 0) {
                            float shade = axis == 0 ? (d.x > 0.0 ? 0.82 : 0.55) : (d.y > 0.0 ? 0.95 : 0.42);
                            col = avg * shade; done = true;
                        } else if (h >= out) {
                            float2 f = mid + d * (1.0 - h / far);
                            if (h <= 0.0) { plain++; }
                            else { col = solid > 0.5 ? avg : unpre(src.sample(src.transform(float2(box.x + f.x * size, box.y + box.w - f.y * size)))); }
                            done = true;
                        }
                    } else if (h <= 0.0) {
                        if (last) { plain++; done = true; }
                    } else {
                        // each side is a plane; the line is linear in z, so each allows a run of heights
                        float2 base = 2.0 * (q - float2(i)) - 1.0, k = -2.0 * d / far; float lo = out, hi = z; int side = -1; bool none = false;
                        for (int s = 0; s < 4; s++) {
                            float sg = (s & 1) != 0 ? 1.0 : -1.0, b0 = s < 2 ? base.x : base.y, k0 = s < 2 ? k.x : k.y;
                            float A = 1.0 + h * sg * k0, B = h * sg * b0 - h;
                            if (A > 0.0) { if (-B / A < hi) { hi = -B / A; side = s; } } else if (A < 0.0) { lo = max(lo, -B / A); } else if (B > 0.0) { none = true; }
                        }
                        if ((!none && hi >= lo) || last) {
                            if (side < 0) { side = abs(base.x) > abs(base.y) ? (base.x > 0.0 ? 1 : 0) : (base.y > 0.0 ? 3 : 2); }
                            float shade = side == 0 ? 0.88 : side == 1 ? 0.6 : side == 2 ? 1.08 : 0.42;
                            col = clamp(avg * shade, 0.0, 1.0); done = true;
                        }
                    }
                    if (!done) { if (last) { done = true; } else if (zx > zy) { i.x += d.x > 0.0 ? 1 : -1; axis = 0; z = out; } else { i.y += d.y > 0.0 ? 1 : -1; axis = 1; z = out; } }
                }
                sum += col;
            }
            return plain == 4 ? here : float4(clamp(sum * 0.25, 0.0, 1.0) * here.a, here.a);
        }
        """,
    ]
}

enum ShapeFilters {
    static func run(_ f: SmartFilter, _ clamped: CIImage, _ ctx: SmartFilterContext) -> CIImage? {
        typealias K = MoreFilterKernels
        let s = ctx.scale, ext = ctx.extent, b = ctx.bounds, box = CIVector(x: b.minX, y: b.minY, z: b.width, w: b.height)
        switch f.kind {
        case .custom:
            let w = f.weights.map(CGFloat.init)
            func four(_ i: Int) -> CIVector { CIVector(x: w[i], y: w[i + 1], z: w[i + 2], w: w[i + 3]) }
            return K.near("mfCustom", ext, 2 * s + 1, [clamped, four(0), four(4), four(8), four(12), four(16), four(20), w[24],
                                                       f.value("scale"), f.value("offset") / 255, s])

        case .displace:
            let across = f.value("horizontal") / 100 * s, down = f.value("vertical") / 100 * s
            guard let m = f.displaceMap, DisplaceMap.validAsset(m.assetID), across != 0 || down != 0, let pic = ctx.picture?(m.assetID),
                  pic.extent.width >= 1, pic.extent.height >= 1 else { return nil }
            let frame = ctx.layerFrame ?? b, tile = f.value("fit") > 0.5
            let size = tile ? CGSize(width: pic.extent.width * s, height: pic.extent.height * s) : frame.size
            let fit = pic.transformed(by: CGAffineTransform(scaleX: size.width / pic.extent.width, y: size.height / pic.extent.height), highQualityDownsample: true)
                .clampedToExtent()
            let mapArea = CGRect(origin: .zero, size: size).insetBy(dx: -2, dy: -2)
            return K.kernel("mfDisplace").apply(extent: ext, roiCallback: { i, r in i == 1 ? mapArea : r.union(b) }, arguments: [
                clamped, fit, box, CIVector(x: frame.minX, y: frame.maxY), CIVector(x: size.width, y: size.height), CIVector(x: across, y: down),
                f.value("undefined") < 0.5 ? 1.0 : 0.0])

        case .shear:
            guard let c = f.shear, !c.isStraight else { return nil }
            let n = 512
            var row = [Float](repeating: 0, count: n * 4)
            for i in 0..<n { row[i * 4] = Float(c.value(Double(i) / Double(n - 1))); row[i * 4 + 3] = 1 }
            let curve = CIImage(bitmapData: row.withUnsafeBufferPointer { Data(buffer: $0) }, bytesPerRow: n * 16, size: CGSize(width: n, height: 1), format: .RGBAf, colorSpace: nil)
            return K.kernel("mfShear").apply(extent: ext, roiCallback: { i, r in i == 1 ? curve.extent : r.union(CGRect(x: b.minX, y: r.minY - 1, width: b.width, height: r.height + 2)) },
                                             arguments: [clamped, curve.clampedToExtent(), box, Double(n), f.value("undefined") < 0.5 ? 1.0 : 0.0])

        case .extrude:
            let size = CGFloat(f.value("size")) * s, depth = CGFloat(f.value("depth")) * s
            guard size >= 1 else { return nil }
            let cells = ExactBlurs.cells(clamped.cropped(to: b), cell: size, corner: CGPoint(x: b.minX, y: b.maxY), extent: b)
            guard let cells else { return nil }
            return K.kernel("mfExtrude").apply(extent: ext, roiCallback: { i, r in i == 1 ? cells.extent : r.union(b) }, arguments: [
                clamped, cells.samplingNearest(), box, size, depth, max(b.width, b.height) / 2 + depth, Double(f.seed),
                f.value("type"), f.value("mode"), f.value("solid"), f.value("mask")])
        default: return nil
        }
    }
}
