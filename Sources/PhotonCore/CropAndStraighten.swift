import Accelerate
import CoreGraphics
import CoreImage
import Foundation

/// File ▸ Automate ▸ Crop and Straighten Photos: prints scanned together become a document each,
/// straightened, and the scan stays as it was. Photos are what stands out from the scanner's lid:
/// they need a little of it between them.
public enum CropAndStraighten {
    /// A print on the scan.
    public struct Photo: Sendable, Equatable {
        /// Canvas px from the top left.
        public var center: CGPoint
        /// Its own width and height, px.
        public var size: CGSize
        /// How far it is turned clockwise, -45…45 degrees.
        public var angle: Double

        /// Top-left, top-right, bottom-right, bottom-left, as the print lies.
        public var corners: [CGPoint] {
            let a = angle * .pi / 180, u = CGPoint(x: cos(a), y: sin(a)), v = CGPoint(x: -sin(a), y: cos(a))
            return [(-1, -1), (1, -1), (1, 1), (-1, 1)].map { (x: Double, y: Double) in
                CGPoint(x: center.x + u.x * size.width / 2 * x + v.x * size.height / 2 * y, y: center.y + u.y * size.width / 2 * x + v.y * size.height / 2 * y)
            }
        }
        func contains(_ p: CGPoint) -> Bool {
            let a = angle * .pi / 180, dx = p.x - center.x, dy = p.y - center.y
            return abs(dx * cos(a) + dy * sin(a)) <= size.width / 2 && abs(dy * cos(a) - dx * sin(a)) <= size.height / 2
        }
    }

    public enum Failure: LocalizedError, Equatable {
        case none(selection: Bool)
        case drawing
        public var errorDescription: String? {
            switch self {
            case .none(let s): "No separate photos were found\(s ? " in the selection" : ""). The photos need some plain background around them, in one colour, and between them."
            case .drawing: "The scan couldn't be drawn."
            }
        }
    }

    public struct Made: Sendable {
        public var document: PhotonDocument
        public var package: DocumentPackage
        public var photo: Photo
    }

    /// Long edge of the picture the photos are looked for in.
    static let searchEdge: CGFloat = 1600

    // MARK: On a document

    /// What the photos are taken from: the active layer when it is a picture, else everything.
    static func scan(_ doc: PhotonDocument, _ layer: UUID?) -> PhotonDocument {
        guard let l = layer.flatMap({ doc.layer($0) }) else { return doc }
        switch l.content {
        case .image, .paint: return doc.holding([l.ownPixels(filters: true)])
        default: return doc
        }
    }

    /// The photos on `layer` (nil = on all layers together), in reading order. With a selection,
    /// only what is inside it counts.
    public static func find(in doc: PhotonDocument, layer: UUID? = nil, selection: Mask? = nil, renderer: DocumentRenderer) throws -> [Photo] {
        let scan = scan(doc, layer), W = CGFloat(doc.canvas.width), H = CGFloat(doc.canvas.height)
        let k = min(1, searchEdge / max(W, H)), w = max(1, Int((W * k).rounded())), h = max(1, Int((H * k).rounded()))
        let area = CGRect(x: 0, y: 0, width: w, height: h)
        func bytes(_ img: CIImage) -> [UInt8] {
            var px = [UInt8](repeating: 0, count: w * h * 4)
            px.withUnsafeMutableBytes {
                DocumentRenderer.context.render(img, toBitmap: $0.baseAddress!, rowBytes: w * 4, bounds: area, format: .RGBA8, colorSpace: DocumentPixels.srgb)
            }
            return px
        }
        let px = bytes(renderer.render(scan, scale: k))
        var inside = [Bool](repeating: true, count: w * h)
        if let selection {
            let s = bytes(DocumentSelection.image(selection, width: w, height: h, rasters: DocumentSelection.rasters(renderer.package)))
            for i in 0..<w * h { inside[i] = s[i * 4] >= 128 }
        }
        let found = find(px, w, h, inside: inside)
        guard !found.isEmpty else { throw Failure.none(selection: selection != nil) }
        let sx = W / CGFloat(w), sy = H / CGFloat(h), s = (sx + sy) / 2
        return found.map { Photo(center: CGPoint(x: $0.center.x * sx, y: $0.center.y * sy), size: CGSize(width: $0.size.width * s, height: $0.size.height * s), angle: $0.angle) }
    }

    /// A document for each photo, one locked Background, at the scan's resolution, profile and
    /// depth. `progress` says how many are done and returns false to stop.
    public static func documents(from doc: PhotonDocument, layer: UUID? = nil, selection: Mask? = nil, renderer: DocumentRenderer,
                                 package: (Int) throws -> DocumentPackage, progress: (Int, Int) -> Bool = { _, _ in true }) throws -> [Made] {
        let photos = try find(in: doc, layer: layer, selection: selection, renderer: renderer)
        let picture = renderer.render(scan(doc, layer), scale: 1)
        var out: [Made] = []
        for (i, p) in photos.enumerated() {
            guard progress(i, photos.count) else { throw CancellationError() }
            try autoreleasepool {
                guard let cg = cut(p, from: picture, canvas: doc.canvas) else { throw Failure.drawing }
                let home = try package(i + 1)
                let canvas = DocCanvas(width: cg.width, height: cg.height, ppi: doc.canvas.ppi, colorSpace: doc.canvas.colorSpace, bitDepth: doc.canvas.bitDepth)
                var d = PhotonDocument(canvas: canvas)
                let clear = cg.alphaInfo == .premultipliedLast
                var l = DocumentLayerOps.bitmapLayer(asset: try home.addAsset(image: cg, format: canvas.pixelFormat),
                                                     name: clear ? "Layer 1" : DocumentFactory.backgroundName, canvas: canvas)
                if !clear { DocumentFactory.lockAsBackground(&l) }
                d.layers = [l]
                out.append(Made(document: d, package: home, photo: p))
            }
        }
        guard progress(photos.count, photos.count) else { throw CancellationError() }
        return out
    }

    // MARK: Cutting one out

    /// The photo upright, at the scan's own scale. Edges found on the reduced picture are within a
    /// pixel or two of the real ones, so it is cut a little wide and the lid's last rows trimmed.
    static func cut(_ p: Photo, from picture: CIImage, canvas: DocCanvas) -> CGImage? {
        let W = CGFloat(canvas.width), H = CGFloat(canvas.height), k = max(1, max(W, H) / searchEdge)
        let m = Int((k * 1.5).rounded(.up)), f = canvas.pixelFormat
        let w = max(1, Int(p.size.width.rounded())) + 2 * m, h = max(1, Int(p.size.height.rounded())) + 2 * m
        let a = p.angle * .pi / 180
        // the part of the scan it needs, with room for the resampling
        let ca = CGFloat(abs(cos(a))), sa = CGFloat(abs(sin(a))), fw = CGFloat(w), fh = CGFloat(h)
        let rx = (ca * fw + sa * fh) / 2 + 4, ry = (sa * fw + ca * fh) / 2 + 4
        let around = CGRect(x: p.center.x - rx, y: p.center.y - ry, width: rx * 2, height: ry * 2)
        let box = around.integral.intersection(CGRect(x: 0, y: 0, width: W, height: H))
        guard box.width >= 1, box.height >= 1,
              let part = DocumentPixels.cgImage(picture.keepingInk { $0.cropped(to: CGRect(x: box.minX, y: H - box.maxY, width: box.width, height: box.height)) }, f) else { return nil }
        /// One of its pictures (how it looks, or a plane of its inks) turned upright.
        func turned(_ part: CGImage) -> (px: Data, size: Int)? {
            guard let data = part.dataProvider?.data as Data? else { return nil }
            let size = part.bitsPerPixel / 8
            var out = Data(count: w * h * size)
            let ok = data.withUnsafeBytes { s in
            out.withUnsafeMutableBytes { d -> Bool in
                var src = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: s.baseAddress!), height: vImagePixelCount(part.height), width: vImagePixelCount(part.width), rowBytes: part.bytesPerRow)
                var dst = vImage_Buffer(data: d.baseAddress!, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: w * size)
                // y goes up from the bottom here; the print turns back by its angle about its centre
                let c = CGPoint(x: p.center.x - box.minX, y: box.maxY - p.center.y)
                // unturned: whole pixels, so nothing is resampled
                let still = abs(a) * CGFloat(max(w, h)) < 0.5
                let t = still
                    ? CGAffineTransform(translationX: (fw / 2 - c.x).rounded(), y: (fh / 2 - c.y).rounded())
                    : CGAffineTransform(translationX: fw / 2, y: fh / 2).rotated(by: CGFloat(a)).translatedBy(x: -c.x, y: -c.y)
                var v = vImage_CGAffineTransform(a: t.a, b: t.b, c: t.c, d: t.d, tx: t.tx, ty: t.ty)
                let flags = vImage_Flags(kvImageHighQualityResampling | kvImageEdgeExtend)
                if size == 8 {
                    var none: [UInt16] = [0, 0, 0, 0]
                    return vImageAffineWarpCG_ARGB16U(&src, &dst, nil, &v, &none, flags) == kvImageNoError
                }
                var none: [UInt8] = [0, 0, 0, 0]
                return vImageAffineWarpCG_ARGB8888(&src, &dst, nil, &v, &none, flags) == kvImageNoError
            }
            }
            return ok ? (out, size) : nil
        }
        guard let (out, size) = turned(part) else { return nil }
        let keep = trimmed(out, w, h, sixteen: size == 8, most: 2 * m + 1, shadow: Int(Double(min(w, h)) * 0.02))
        let kw = Int(keep.width), kh = Int(keep.height)
        let solid = part.alphaInfo == .premultipliedLast && opaque(out, w, keep, sixteen: size == 8)
        func kept(_ out: Data, _ size: Int, like part: CGImage) -> CGImage? {
            var info = part.bitmapInfo.rawValue
            if solid { info = info & ~CGBitmapInfo.alphaInfoMask.rawValue | CGImageAlphaInfo.noneSkipLast.rawValue }
            var packed = Data(capacity: kw * kh * size)
            for y in 0..<kh { let o = ((y + Int(keep.minY)) * w + Int(keep.minX)) * size; packed.append(out[o..<o + kw * size]) }
            guard let provider = CGDataProvider(data: packed as CFData) else { return nil }
            return CGImage(width: kw, height: kh, bitsPerComponent: part.bitsPerComponent, bitsPerPixel: size * 8, bytesPerRow: kw * size, space: part.colorSpace ?? f.space.cgSpace,
                           bitmapInfo: CGBitmapInfo(rawValue: info), provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        }
        let print = kept(out, size, like: part)
        print?.carriedInk = part.carriedInk?.map { plane in turned(plane).flatMap { kept($0.px, $0.size, like: plane) } }
        return print
    }

    private static func opaque(_ d: Data, _ w: Int, _ r: CGRect, sixteen: Bool) -> Bool {
        d.withUnsafeBytes { b in
            for y in Int(r.minY)..<Int(r.maxY) {
                for x in Int(r.minX)..<Int(r.maxX) {
                    let i = (y * w + x) * 4 + 3
                    if sixteen ? b.load(fromByteOffset: i * 2, as: UInt16.self) < 65000 : b[i] < 253 { return false }
                }
            }
            return true
        }
    }

    /// What is left of a `w` × `h` cut without the lid along its sides, at most `most` px a side,
    /// and without the print's own shadow on the lid, up to `shadow` px more.
    private static func trimmed(_ d: Data, _ w: Int, _ h: Int, sixteen: Bool, most: Int, shadow: Int) -> CGRect {
        d.withUnsafeBytes { b in
            func px(_ x: Int, _ y: Int, _ c: Int) -> Int {
                let i = (y * w + x) * 4 + c
                return sixteen ? Int(b.load(fromByteOffset: i * 2, as: UInt16.self) >> 8) : Int(b[i])
            }
            /// How many of a side's lines, counted inwards, are lid. The print starts at the line
            /// that differs most from the one before it, if one does.
            func lid(_ length: Int, _ near: Int, _ depth: Int, _ at: (Int, Int, Int) -> Int) -> Int {
                let step = max(1, length / 400), from = length / 20, to = max(from + 1, length - length / 20)
                let n = Double((to - from + step - 1) / step)
                var jumps: [Double] = []
                for j in 1..<max(2, depth) {
                    var sum = 0
                    for i in stride(from: from, to: to, by: step) { for c in 0..<4 { sum += abs(at(i, j, c) - at(i, j - 1, c)) } }
                    jumps.append(Double(sum) / n)
                }
                /// Lid or shadow on it: one tone all along, the lid's own colour made darker.
                func plain(_ j: Int) -> Bool {
                    var mean = [0.0, 0, 0], first = [0.0, 0, 0], off = 0.0
                    for i in stride(from: from, to: to, by: step) { for c in 0..<3 { mean[c] += Double(at(i, j, c)) / n; first[c] += Double(at(i, 0, c)) / n } }
                    for i in stride(from: from, to: to, by: step) { for c in 0..<3 { off += abs(Double(at(i, j, c)) - mean[c]) / n / 3 } }
                    let k = (0..<3).map { mean[$0] / max(first[$0], 1) }
                    return off < 9 && k.max()! - k.min()! < 0.06
                }
                var reach = min(near, jumps.count + 1)
                while reach < jumps.count, plain(reach - 1) { reach += 1 }
                var best = 0, most = 0.0
                for (j, v) in jumps.prefix(max(1, reach)).enumerated() where v > most { most = v; best = j + 1 }
                guard most > 6 else { return near / 2 }           // no edge to see there: where it was found
                // the line after the jump may still be half lid
                if best < jumps.count, jumps[best] > most * 0.25 { best += 1 }
                return best
            }
            let dx = min(most, (w - 1) / 3), dy = min(most, (h - 1) / 3)
            guard dx > 0, dy > 0 else { return CGRect(x: 0, y: 0, width: w, height: h) }
            let sx = min(dx + shadow, (w - 1) / 3), sy = min(dy + shadow, (h - 1) / 3)
            let l = lid(h, dx, sx) { px($1, $0, $2) }, r = lid(h, dx, sx) { px(w - 1 - $1, $0, $2) }
            let t = lid(w, dy, sy) { px($0, $1, $2) }, u = lid(w, dy, sy) { px($0, h - 1 - $1, $2) }
            return CGRect(x: l, y: t, width: w - l - r, height: h - t - u)
        }
    }

    // MARK: Finding them

    /// The photos in a `w` × `h` RGBA picture (sRGB numbers, premultiplied, from the top left), in
    /// its own pixels. `inside`: where to look.
    static func find(_ px: [UInt8], _ w: Int, _ h: Int, inside: [Bool]) -> [Photo] {
        guard w > 8, h > 8, let area = area(px, w, h, inside) else { return [] }
        let short = min(area.width, area.height), smallest = max(10, short * 0.05)
        guard let (away, onLid) = distances(px, w, h, inside, rim: max(2, Int(short * 0.015))) else { return [] }
        /// The pieces left after taking `r` px off all round, as outlines.
        func outlines(_ m: [Bool]) -> [[CGPoint]] {
            pieces(m, w, h).compactMap { points -> [CGPoint]? in
                let hull = convexHull(points.hull)
                guard let box = smallestBox(hull), box.size.width >= smallest, box.size.height >= smallest else { return nil }
                // the dark line at a scan's edge spans the sheet but fills none of it
                return Double(points.count) >= 0.15 * Double(box.size.width * box.size.height) ? hull : nil
            }
        }
        func fills(_ hull: [CGPoint]) -> CGFloat { smallestBox(hull).map { polygonArea(hull) / max($0.size.width * $0.size.height, 1) } ?? 0 }
        let r = 2
        /// Piece `k`'s outline, without the bits of its neighbours that it grew into.
        func alone(_ k: Int, _ owner: [Int]) -> [CGPoint]? {
            var mask = owner.map { $0 == k }
            func outline() -> [CGPoint]? { outlines(mask).max { polygonArea($0) < polygonArea($1) } }
            guard let hull = outline(), var box = smallestBox(hull) else { return nil }
            let a = box.angle * .pi / 180, u = CGPoint(x: cos(a), y: sin(a)), v = CGPoint(x: -sin(a), y: cos(a))
            /// Whether little of the line `d` px in from a side is this piece's, and some a neighbour's.
            func strays(_ n: CGPoint, _ depth: CGFloat, _ t: CGPoint, _ length: CGFloat, _ d: CGFloat) -> Bool {
                var own = 0, other = 0, all = 0
                for i in 0..<max(1, Int(length)) {
                    let along = CGFloat(i) + 0.5 - length / 2, out = depth / 2 - d
                    let x = Int((box.center.x + n.x * out + t.x * along).rounded(.down)), y = Int((box.center.y + n.y * out + t.y * along).rounded(.down))
                    all += 1
                    guard x >= 0, y >= 0, x < w, y < h else { continue }
                    let o = owner[y * w + x]
                    if o == k { own += 1 } else if o >= 0 { other += 1 }
                }
                return other > 0 && Double(own) < 0.4 * Double(all)
            }
            func cut(_ n: CGPoint, _ depth: CGFloat, _ t: CGPoint, _ length: CGFloat) -> CGFloat {
                var last: CGFloat = 0
                for d in stride(from: CGFloat(0.5), to: depth * 0.25, by: 1) where strays(n, depth, t, length, d) { last = d + 0.5 }
                return last
            }
            func back(_ p: CGPoint) -> CGPoint { CGPoint(x: -p.x, y: -p.y) }
            let W = box.size.width, H = box.size.height
            let right = cut(u, W, v, H), left = cut(back(u), W, v, H), bottom = cut(v, H, u, W), top = cut(back(v), H, u, W)
            guard right + left + bottom + top > 0 else { return hull }
            box.center.x += u.x * (left - right) / 2 + v.x * (top - bottom) / 2
            box.center.y += u.y * (left - right) / 2 + v.y * (top - bottom) / 2
            box.size = CGSize(width: W - left - right, height: H - top - bottom)
            for i in mask.indices where mask[i] && !box.contains(CGPoint(x: CGFloat(i % w) + 0.5, y: CGFloat(i / w) + 0.5)) { mask[i] = false }
            return outline()
        }
        /// Pieces that make a box together are one print, cut up by its own white parts.
        func joined(_ p: [[CGPoint]]) -> [[CGPoint]] {
            var p = p
            while true {
                var best: (i: Int, j: Int, hull: [CGPoint])?, most: CGFloat = 0.95
                for i in p.indices { for j in p.indices where j > i {
                    let both = convexHull(p[i] + p[j]), f = fills(both)
                    if f > most { most = f; best = (i, j, both) }
                } }
                guard let b = best else { return p }
                p[b.i] = b.hull; p.remove(at: b.j)
            }
        }
        // prints that touch make a shape that isn't a box: more is taken off all round until they
        // part, and from what is left each grows back over its own pixels
        func parted(_ hull: [CGPoint]) -> [[CGPoint]] {
            guard fills(hull) < 0.93, let around = smallestBox(hull) else { return [hull] }
            var only = away
            for y in 0..<h { for x in 0..<w where only[y * w + x] > 1 && !around.contains(CGPoint(x: CGFloat(x) + 0.5, y: CGFloat(y) + 0.5)) { only[y * w + x] = 0 } }
            let whole = eroded(only, w, h, r)
            var best = [hull], least: CGFloat = 0.9
            for k in [4, 7, 11, 16, 24, 36, 48] where CGFloat(k) < short * 0.08 {
                let seeds = eroded(only, w, h, k), cores = outlines(seeds)
                guard cores.count > 1 else { continue }
                let owner = regrown(cores, seeds, whole, w, h)
                let p = joined(cores.indices.compactMap { alone($0, owner) })
                guard p.count > 1, let f = p.map(fills).min(), f > least else { continue }
                best = p; least = f
            }
            return best
        }
        var parts = outlines(eroded(away, w, h, r)).flatMap(parted)
        // what lies on another piece belongs to it (a photo cut up by its own white parts)
        var again = true
        while again {
            again = false
            search: for i in parts.indices {
                for j in parts.indices where i != j {
                    guard let a = smallestBox(parts[i]), let b = smallestBox(parts[j]), a.contains(b.center) || overlap(parts[j], a) > 0.6 else { continue }
                    parts[i] = convexHull(parts[i] + parts[j])
                    parts.remove(at: j)
                    again = true
                    break search
                }
            }
        }
        let photos = parts.compactMap { hull -> Photo? in
            guard var box = smallestBox(hull) else { return nil }
            let a = box.angle * .pi / 180, grow = CGFloat(2 * r) * (abs(cos(a)) + abs(sin(a)))
            box.size.width += grow; box.size.height += grow
            return squared(box, away, w, h)
        }
        // one picture that reaches three sides is all there is, and the "lid" is its own plain sky
        if onLid, photos.count == 1 {
            let c = photos[0].corners, x = c.map(\.x), y = c.map(\.y)
            let sides = [x.min()! < area.minX + 2, x.max()! > area.maxX - 2, y.min()! < area.minY + 2, y.max()! > area.maxY - 2]
            if sides.filter({ $0 }).count > 2 { return [] }
        }
        return inReadingOrder(photos)
    }

    /// The box around what there is to look at: inside the selection, not transparent.
    private static func area(_ px: [UInt8], _ w: Int, _ h: Int, _ inside: [Bool]) -> CGRect? {
        var x0 = w, y0 = h, x1 = -1, y1 = -1
        for y in 0..<h { for x in 0..<w where inside[y * w + x] && px[(y * w + x) * 4 + 3] > 127 { x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y) } }
        return x1 > x0 && y1 > y0 ? CGRect(x: x0, y: y0, width: x1 - x0 + 1, height: y1 - y0 + 1) : nil
    }

    /// How far each pixel is from the lid's colour, 1 at the line between lid and photo (so above
    /// it is photo), and whether there is a lid at all: cut-out photos lie on nothing. Nil when no
    /// colour is common enough along the rim to be a lid.
    private static func distances(_ px: [UInt8], _ w: Int, _ h: Int, _ inside: [Bool], rim: Int) -> (away: [Float], onLid: Bool)? {
        guard let area = area(px, w, h, inside) else { return nil }
        let X0 = Int(area.minX), X1 = Int(area.maxX) - 1, Y0 = Int(area.minY), Y1 = Int(area.maxY) - 1
        func usable(_ x: Int, _ y: Int) -> Bool { x >= X0 && x <= X1 && y >= Y0 && y <= Y1 && inside[y * w + x] }
        var ring: [Int] = [], clear = 0
        for y in Y0...Y1 {
            for x in X0...X1 where inside[y * w + x] {
                guard !usable(x - rim, y) || !usable(x + rim, y) || !usable(x, y - rim) || !usable(x, y + rim) else { continue }
                let i = (y * w + x) * 4
                if px[i + 3] < 128 { clear += 1 } else { ring.append(i) }
            }
        }
        guard ring.count + clear > 0 else { return nil }
        var out = [Float](repeating: 0, count: w * h)
        // photos already cut out and lying on nothing
        if Double(clear) > 0.05 * Double(ring.count + clear) {
            for y in Y0...Y1 { for x in X0...X1 where inside[y * w + x] { out[y * w + x] = Float(px[(y * w + x) * 4 + 3]) / 127.5 } }
            return (out, false)
        }
        // the commonest colour, to a sixteenth, then the middle of what is near it
        var bins = [Int](repeating: 0, count: 4096)
        func bin(_ i: Int) -> Int { Int(px[i] >> 4) << 8 | Int(px[i + 1] >> 4) << 4 | Int(px[i + 2] >> 4) }
        for i in ring { bins[bin(i)] += 1 }
        let top = bins.indices.max { bins[$0] < bins[$1] }!
        var lid = [Double((top >> 8) * 16 + 8), Double((top >> 4 & 15) * 16 + 8), Double((top & 15) * 16 + 8)]
        func off(_ i: Int) -> Double { max(abs(Double(px[i]) - lid[0]), abs(Double(px[i + 1]) - lid[1]), abs(Double(px[i + 2]) - lid[2])) }
        var spread = 0.0, near = 0
        for _ in 0..<3 {
            var sum = [0.0, 0, 0], n = 0.0, far = 0.0
            for i in ring where off(i) <= 20 { for c in 0..<3 { sum[c] += Double(px[i + c]) }; n += 1; far += pow(off(i), 2) }
            guard n > 0 else { return nil }
            lid = sum.map { $0 / n }; spread = (far / n).squareRoot(); near = Int(n)
        }
        guard Double(near) >= 0.2 * Double(ring.count) else { return nil }
        let line = min(40, max(16, 4 * spread + 6))
        for y in Y0...Y1 { for x in X0...X1 where inside[y * w + x] { let i = y * w + x; out[i] = Float(off(i * 4) / line) } }
        return (out, true)
    }

    /// Photo pixels whose neighbours within `r` are photo too: dust and hairs go, and so do thin
    /// bridges between prints.
    private static func eroded(_ v: [Float], _ w: Int, _ h: Int, _ r: Int) -> [Bool] {
        func pass(_ a: [Bool], _ count: Int, _ length: Int, _ at: (Int, Int) -> Int) -> [Bool] {
            var out = [Bool](repeating: false, count: a.count)
            for l in 0..<count {
                var run = 0
                for i in 0..<length {
                    run = a[at(l, i)] ? run + 1 : 0
                    if run >= 2 * r + 1 { out[at(l, i - r)] = true }
                }
            }
            return out
        }
        // nothing is past the picture's edge: a photo there loses its last px, which its box gets back
        let m = v.map { $0 > 1 }
        return pass(pass(m, h, w) { $0 * w + $1 }, w, h) { $1 * w + $0 }
    }

    /// `cores` (outlines of pieces of `seeds`) grown through `whole` at one speed until they meet:
    /// which one each pixel is, −1 for none.
    private static func regrown(_ cores: [[CGPoint]], _ seeds: [Bool], _ whole: [Bool], _ w: Int, _ h: Int) -> [Int] {
        func inside(_ hull: [CGPoint], _ p: CGPoint) -> Bool {
            var left = false, right = false
            for i in hull.indices {
                let a = hull[i], b = hull[(i + 1) % hull.count]
                let c = (b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x)
                if c > 0 { left = true } else if c < 0 { right = true }
                if left && right { return false }
            }
            return true
        }
        var owner = [Int](repeating: -1, count: w * h), front: [Int] = []
        for i in 0..<w * h where seeds[i] {
            let p = CGPoint(x: CGFloat(i % w) + 0.5, y: CGFloat(i / w) + 0.5)
            if let k = cores.firstIndex(where: { inside($0, p) }) { owner[i] = k; front.append(i) }
        }
        while !front.isEmpty {
            var next: [Int] = []
            for i in front {
                let x = i % w, y = i / w, k = owner[i]
                func visit(_ j: Int) { if whole[j], owner[j] < 0 { owner[j] = k; next.append(j) } }
                if x > 0 { visit(i - 1) }
                if x < w - 1 { visit(i + 1) }
                if y > 0 { visit(i - w) }
                if y < h - 1 { visit(i + w) }
            }
            front = next
        }
        return owner
    }

    /// Connected pieces: how many pixels, and the ends of each of their rows.
    private static func pieces(_ m: [Bool], _ w: Int, _ h: Int) -> [(count: Int, hull: [CGPoint])] {
        var seen = [Bool](repeating: false, count: w * h), out: [(Int, [CGPoint])] = [], stack: [Int] = []
        var lo = [Int](repeating: .max, count: h), hi = [Int](repeating: -1, count: h)
        for s in 0..<w * h where m[s] && !seen[s] {
            seen[s] = true; stack.append(s)
            var n = 0, top = h, bottom = -1
            while let i = stack.popLast() {
                n += 1
                let x = i % w, y = i / w
                lo[y] = min(lo[y], x); hi[y] = max(hi[y], x); top = min(top, y); bottom = max(bottom, y)
                func visit(_ j: Int) { if m[j], !seen[j] { seen[j] = true; stack.append(j) } }
                if x > 0 { visit(i - 1) }
                if x < w - 1 { visit(i + 1) }
                if y > 0 { visit(i - w) }
                if y < h - 1 { visit(i + w) }
            }
            var ends: [CGPoint] = []
            for y in top...bottom where hi[y] >= 0 {
                // a pixel's own corners, so a box around them is as wide as the pixels are
                for x in [lo[y], hi[y] + 1] { ends.append(CGPoint(x: x, y: y)); ends.append(CGPoint(x: x, y: y + 1)) }
                lo[y] = .max; hi[y] = -1
            }
            if n > 20 { out.append((n, ends)) }
        }
        return out
    }

    static func convexHull(_ p: [CGPoint]) -> [CGPoint] {
        let s = p.sorted { $0.x == $1.x ? $0.y < $1.y : $0.x < $1.x }
        guard s.count > 2 else { return s }
        func half(_ q: some Sequence<CGPoint>) -> [CGPoint] {
            var o: [CGPoint] = []
            for c in q {
                while o.count > 1, (o[o.count - 1].x - o[o.count - 2].x) * (c.y - o[o.count - 2].y) - (o[o.count - 1].y - o[o.count - 2].y) * (c.x - o[o.count - 2].x) <= 0 { o.removeLast() }
                o.append(c)
            }
            return Array(o.dropLast())
        }
        return half(s) + half(s.reversed())
    }

    private static func polygonArea(_ p: [CGPoint]) -> CGFloat {
        abs(p.indices.reduce(CGFloat(0)) { s, i in let a = p[i], b = p[(i + 1) % p.count]; return s + a.x * b.y - b.x * a.y }) / 2
    }

    /// The smallest box around a convex shape, turned -45…45°.
    static func smallestBox(_ hull: [CGPoint]) -> Photo? {
        guard hull.count > 2 else { return nil }
        var best: Photo?
        for i in hull.indices {
            let p = hull[i], q = hull[(i + 1) % hull.count]
            guard hypot(q.x - p.x, q.y - p.y) > 0 else { continue }
            var a = atan2(q.y - p.y, q.x - p.x)
            while a > .pi / 4 { a -= .pi / 2 }
            while a <= -.pi / 4 { a += .pi / 2 }
            let c = cos(a), s = sin(a)
            let u = hull.map { $0.x * c + $0.y * s }, v = hull.map { $0.y * c - $0.x * s }
            let u0 = u.min()!, u1 = u.max()!, v0 = v.min()!, v1 = v.max()!
            guard best.map({ (u1 - u0) * (v1 - v0) < $0.size.width * $0.size.height }) ?? true else { continue }
            let mu = (u0 + u1) / 2, mv = (v0 + v1) / 2
            best = Photo(center: CGPoint(x: mu * c - mv * s, y: mu * s + mv * c), size: CGSize(width: u1 - u0, height: v1 - v0), angle: a * 180 / .pi)
        }
        return best
    }

    /// The share of `hull`'s corners inside `box`.
    private static func overlap(_ hull: [CGPoint], _ box: Photo) -> Double {
        hull.isEmpty ? 0 : Double(hull.filter(box.contains).count) / Double(hull.count)
    }

    /// The box with its sides laid along the print's real edges, to a fraction of a pixel.
    private static func squared(_ box: Photo, _ v: [Float], _ w: Int, _ h: Int) -> Photo {
        func value(_ p: CGPoint) -> CGFloat {
            let x = p.x - 0.5, y = p.y - 0.5, x0 = Int(floor(x)), y0 = Int(floor(y)), fx = x - floor(x), fy = y - floor(y)
            func at(_ i: Int, _ j: Int) -> CGFloat { i < 0 || j < 0 || i >= w || j >= h ? 0 : CGFloat(min(v[j * w + i], 2)) }
            return (at(x0, y0) * (1 - fx) + at(x0 + 1, y0) * fx) * (1 - fy) + (at(x0, y0 + 1) * (1 - fx) + at(x0 + 1, y0 + 1) * fx) * fy
        }
        var box = box
        for _ in 0..<2 {
            let a = box.angle * .pi / 180, u = CGPoint(x: cos(a), y: sin(a)), n = CGPoint(x: -sin(a), y: cos(a))
            // each side: its outward direction, the direction along it, how far it is, its length
            let sides: [(out: CGPoint, along: CGPoint, far: CGFloat, length: CGFloat)] = [
                (CGPoint(x: -n.x, y: -n.y), u, box.size.height / 2, box.size.width), (n, u, box.size.height / 2, box.size.width),
                (CGPoint(x: -u.x, y: -u.y), n, box.size.width / 2, box.size.height), (u, n, box.size.width / 2, box.size.height),
            ]
            var fits: [(slope: CGFloat, weight: CGFloat)?] = [], lines: [[(CGFloat, CGFloat)]] = []
            for s in sides {
                let reach = max(4, min(s.far * 0.1, 12)), steps = max(12, min(400, Int(s.length)))
                var hits: [(CGFloat, CGFloat)] = []        // along the side, out from the box's side
                for i in 0..<steps {
                    let t = (CGFloat(i) + 0.5) / CGFloat(steps) * 0.92 + 0.04 - 0.5
                    func at(_ d: CGFloat) -> CGPoint {
                        CGPoint(x: box.center.x + s.along.x * t * s.length + s.out.x * (s.far + d), y: box.center.y + s.along.y * t * s.length + s.out.y * (s.far + d))
                    }
                    var d = reach, before = value(at(reach))
                    guard before <= 1 else { continue }
                    while d > -reach {
                        let next = value(at(d - 0.5))
                        if next > 1 { hits.append((t * s.length, d - 0.5 * (1 - before) / (next - before))); break }
                        before = next; d -= 0.5
                    }
                }
                // the straight line most of the hits are on
                var kept = hits, slope: CGFloat = 0
                for _ in 0..<6 where kept.count > 5 {
                    let c = CGFloat(kept.count), mx = kept.reduce(0) { $0 + $1.0 } / c, my = kept.reduce(0) { $0 + $1.1 } / c
                    let xx = kept.reduce(0) { $0 + pow($1.0 - mx, 2) }
                    guard xx > 0 else { break }
                    slope = kept.reduce(0) { $0 + ($1.0 - mx) * ($1.1 - my) } / xx
                    let left = hits.map { abs($0.1 - my - slope * ($0.0 - mx)) }
                    let limit = max(0.35, 2 * left.sorted()[left.count / 2])
                    kept = zip(hits, left).filter { $1 <= limit }.map(\.0)
                }
                let good = CGFloat(kept.count) >= 0.35 * CGFloat(steps) && kept.count > 5
                fits.append(good ? (slope, CGFloat(kept.count) / CGFloat(steps) * pow(s.length, 2)) : nil)
                lines.append(good ? kept : [])
            }
            // turning `along` by a small angle moves its far end out by it: + for the bottom and left sides
            let signs: [CGFloat] = [-1, 1, 1, -1]
            var turn: CGFloat = 0, weight: CGFloat = 0
            for (i, f) in fits.enumerated() { if let f { turn += signs[i] * atan(f.slope) * f.weight; weight += f.weight } }
            if weight > 0 { turn /= weight }
            // then how far each side is, measured with the turn
            var moved: [CGFloat] = []
            for (i, l) in lines.enumerated() {
                guard !l.isEmpty else { moved.append(0); continue }
                let d = l.map { $0.1 - signs[i] * tan(turn) * $0.0 }.sorted()
                moved.append(d[d.count / 2])
            }
            let up = moved[0], down = moved[1], left = moved[2], right = moved[3]
            box.center.x += n.x * (down - up) / 2 + u.x * (right - left) / 2
            box.center.y += n.y * (down - up) / 2 + u.y * (right - left) / 2
            box.size.width = max(1, box.size.width + left + right); box.size.height = max(1, box.size.height + up + down)
            box.angle += turn * 180 / .pi
        }
        return box
    }

    /// Rows from the top, each from the left.
    static func inReadingOrder(_ p: [Photo]) -> [Photo] {
        var rest = p.sorted { $0.center.y < $1.center.y }, out: [Photo] = []
        while let first = rest.first {
            let row = rest.filter { $0.center.y <= first.center.y + first.size.height / 2 }
            rest.removeAll { r in row.contains(r) }
            out += row.sorted { $0.center.x < $1.center.x }
        }
        return out
    }
}
