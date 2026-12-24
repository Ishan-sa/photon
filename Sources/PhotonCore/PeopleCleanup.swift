import CoreGraphics
import CoreImage
import Foundation
import Vision

/// Someone in a photo, as Distraction Removal ▸ People shows them.
public struct FoundPerson: Identifiable, @unchecked Sendable {
    public var id: Int
    /// Where they are (normalised, top-left origin, on the uncropped photo).
    public var box: CGRect
    /// How much of the picture they take up.
    public var area: Double
    /// The photo is of them: not one to remove unless asked to.
    public var isSubject: Bool
    let mask: MaskPlane

    /// Their shape, as a mask the size of `extent`.
    public func shape(in extent: CGRect) -> CIImage { PeopleCleanup.picture(mask, extent) }
    /// Whether a place (normalised) is on them.
    public func contains(_ p: CGPoint) -> Bool {
        guard box.contains(p) else { return false }
        return mask.at(Int(p.x * CGFloat(mask.w)), Int(p.y * CGFloat(mask.h))) > 0.4
    }
    /// Their outline (normalised), to draw round them.
    public func outline() -> CGPath { PeopleCleanup.outline(mask) }
}

/// People in the background: finding them, telling them from who the photo is of, and taking them out.
public enum PeopleCleanup {
    /// The name of the layer the fills go on.
    public static let layerName = "People"

    /// Everyone in the photo, from left to right. `src` as the Remove layer sees it.
    public static func find(_ src: SourceImage, _ settings: EditSettings) -> [FoundPerson] {
        find(in: DustDetector.picture(src, settings.resolved(src)))
    }

    static func find(in img: CIImage) -> [FoundPerson] {
        guard let scene = AIMasks.detectScene(img) else { return [] }
        let w = scene.w, h = scene.h
        let look = CloserLook(img, w: w, h: h), first = real(scene, also: look?.places ?? [])
        var (masks, faces) = merged(first.map(\.mask), first.map(\.faces.count))
        // Vision tells at most four people apart, and misses small ones: whoever a closer look finds joins them
        let known = masks.count
        for m in look?.further(known: masks) ?? [] { masks.append(m); faces.append(0) }
        let luma = MaskPlane(w: w, h: h, v: (0..<w * h).map { 0.3 * scene.img.r[$0] + 0.59 * scene.img.g[$0] + 0.11 * scene.img.b[$0] })
        func seen(_ m: MaskPlane, _ faces: Int) -> Seen? {
            bounds(m).map { b in Seen(mask: m, box: CGRect(x: b.minX / CGFloat(w), y: b.minY / CGFloat(h), width: b.width / CGFloat(w), height: b.height / CGFloat(h)),
                                      area: Double(m.sum) / Double(w * h), sharpness: sharpness(luma, m), faces: faces) }
        }
        var all = masks.indices.compactMap { seen(masks[$0], faces[$0]) }
        let of = subjects(all)
        // the first look's outline of somebody small or out of focus often leaves out a leg or a sleeve
        if all.count == masks.count, let look {
            for i in 0..<known where !of.contains(i) {
                var others = MaskPlane(w: w, h: h)
                for j in all.indices where j != i { others = MaskPlane.zip(others, all[j].mask, max) }
                if let m = look.whole(all[i].mask, box: all[i].box, others: others), let s = seen(m, all[i].faces) { all[i] = s }
            }
        }
        let seen = all
        return seen.indices.sorted { seen[$0].box.midX < seen[$1].box.midX }.enumerated().map { n, i in
            FoundPerson(id: n, box: seen[i].box, area: seen[i].area, isSubject: of.contains(i), mask: seen[i].mask)
        }
    }

    /// One outline each: now and then macOS gives the same person twice, or a piece of them as somebody else.
    static func merged(_ masks: [MaskPlane], _ faces: [Int]) -> ([MaskPlane], [Int]) {
        var out: [(m: MaskPlane, faces: Int)] = []
        for i in masks.indices.sorted(by: { masks[$0].sum > masks[$1].sum }) {
            if let k = out.firstIndex(where: { shared(masks[i], $0.m) > 0.5 }) { out[k] = (MaskPlane.zip(out[k].m, masks[i], max), max(out[k].faces, faces[i])) } else { out.append((masks[i], faces[i])) }
        }
        return (out.map(\.m), out.map(\.faces))
    }
    /// How much of `a` is on `b` too.
    private static func shared(_ a: MaskPlane, _ b: MaskPlane) -> Float {
        var both: Float = 0, all: Float = 0
        for i in a.v.indices where a.v[i] > 0 { all += a.v[i]; both += min(a.v[i], b.v[i]) }
        return all > 0 ? both / all : 0
    }

    /// The people a scene's outlines are of. On an empty wall or sky macOS outlines “people” who aren't there: each has
    /// to have a face or a body too, or be at one of these `places` (normalised).
    static func real(_ scene: PeopleScene, also places: [CGRect] = []) -> [PeopleScene.Person] {
        guard scene.persons.contains(where: { $0.faces.isEmpty }) else { return scene.persons }
        let some = VNDetectHumanRectanglesRequest(), whole = VNDetectHumanRectanglesRequest(), pose = VNDetectHumanBodyPoseRequest()
        some.upperBodyOnly = true; whole.upperBodyOnly = false
        try? VisionTurn.perform([some, whole, pose], on: VNImageRequestHandler(cgImage: scene.img.cg, options: [:]))
        var bodies = places + ((some.results ?? []) + (whole.results ?? [])).filter { $0.confidence > 0.3 }.map(\.boundingBox).map { CGRect(x: $0.minX, y: 1 - $0.maxY, width: $0.width, height: $0.height) }
        for o in pose.results ?? [] {
            let p = ((try? o.recognizedPoints(.all)) ?? [:]).values.filter { $0.confidence > 0.3 }.map(\.location)
            guard p.count >= 6 else { continue }
            let x = p.map(\.x), y = p.map(\.y)
            bodies.append(CGRect(x: x.min()!, y: 1 - y.max()!, width: max(x.max()! - x.min()!, 0.01), height: max(y.max()! - y.min()!, 0.01)))
        }
        return scene.persons.filter { p in
            let b = CGRect(x: p.bounds.minX / CGFloat(scene.w), y: p.bounds.minY / CGFloat(scene.h), width: p.bounds.width / CGFloat(scene.w), height: p.bounds.height / CGFloat(scene.h))
            return !p.faces.isEmpty || bodies.contains { r in
                let i = r.intersection(b)
                return !i.isNull && i.width * i.height > 0.4 * min(b.width * b.height, r.width * r.height) && r.width * r.height > 0.15 * b.width * b.height
            }
        }
    }

    /// The picture in parts, where somebody small is big enough to see, and each one's outline from their own part of it.
    private struct CloserLook {
        let big: CGImage, W: Int, H: Int, w: Int, h: Int
        /// Where people are, on the 2560 px picture, the biggest first.
        let boxes: [CGRect]
        /// The same, normalised.
        var places: [CGRect] { boxes.map { CGRect(x: $0.minX / CGFloat(W), y: $0.minY / CGFloat(H), width: $0.width / CGFloat(W), height: $0.height / CGFloat(H)) } }
        private var sx: CGFloat { CGFloat(w) / CGFloat(W) }
        private var sy: CGFloat { CGFloat(h) / CGFloat(H) }

        init?(_ img: CIImage, w: Int, h: Int) {
            let (W, H) = MaskRGB.size(for: img.extent, edge: 2560)
            guard let big = MaskRGB(img, w: W, h: H)?.cg else { return nil }
            var parts = [CGRect(x: 0, y: 0, width: W, height: H)], boxes: [CGRect] = []
            for y in [0.0, 0.25, 0.5] { for x in [0.0, 0.25, 0.5] { parts.append(CGRect(x: x * Double(W), y: y * Double(H), width: Double(W) / 2, height: Double(H) / 2).integral) } }
            for part in parts {
                guard let cg = big.cropping(to: part) else { continue }
                let r = VNDetectHumanRectanglesRequest(), pose = VNDetectHumanBodyPoseRequest()
                r.upperBodyOnly = false
                guard (try? VisionTurn.perform([r, pose], on: VNImageRequestHandler(cgImage: cg, options: [:]))) != nil else { continue }
                // somebody sitting or leaning is often only seen by their joints
                let leaning = (pose.results ?? []).compactMap { o -> CGRect? in
                    let p = ((try? o.recognizedPoints(.all)) ?? [:]).values.filter { $0.confidence > 0.3 }.map(\.location)
                    guard p.count >= 10 else { return nil }
                    let x = p.map(\.x), y = p.map(\.y), b = CGRect(x: x.min()!, y: y.min()!, width: x.max()! - x.min()!, height: y.max()! - y.min()!)
                    return b.insetBy(dx: -b.width * 0.12, dy: -b.height * 0.06)
                }
                for b in (r.results ?? []).filter({ $0.confidence > 0.55 }).map(\.boundingBox) + leaning {
                    boxes.append(CGRect(x: part.minX + b.minX * part.width, y: part.minY + (1 - b.maxY) * part.height, width: b.width * part.width, height: b.height * part.height))
                }
            }
            self.big = big; self.W = W; self.H = H; self.w = w; self.h = h
            self.boxes = boxes.sorted { $0.width * $0.height > $1.width * $1.height }
        }

        /// People who aren't in `known`.
        func further(known: [MaskPlane]) -> [MaskPlane] {
            var taken = MaskPlane(w: w, h: h), out: [MaskPlane] = []
            for m in known { taken = MaskPlane.zip(taken, m, max) }
            for b in boxes {
                let here = CGRect(x: b.minX * sx, y: b.minY * sy, width: b.width * sx, height: b.height * sy)
                guard here.height >= 10, AIMasks.meanInside(taken, here.insetBy(dx: here.width * 0.25, dy: here.height * 0.15)) < 0.25,
                      let all = person(in: b, others: MaskPlane(w: w, h: h)) else { continue }
                let m = MaskPlane.zip(all, taken) { $1 < 0.4 && $0 > $1 ? $0 : 0 }, sum = m.sum
                // an arm or a sleeve of somebody known is seen as a person by itself: most of what's there is theirs
                guard sum > all.sum * 0.35 else { continue }
                guard sum > Float(here.width * here.height) * 0.15, sum > 40 else { continue }
                out.append(m)
                taken = MaskPlane.zip(taken, m, max)
            }
            return out
        }

        /// All of somebody the first look saw some of.
        func whole(_ m: MaskPlane, box: CGRect, others: MaskPlane) -> MaskPlane? {
            var b = CGRect(x: box.minX * CGFloat(W), y: box.minY * CGFloat(H), width: box.width * CGFloat(W), height: box.height * CGFloat(H))
            if let same = boxes.first(where: { let i = $0.intersection(b); return !i.isNull && i.width * i.height > 0.7 * b.width * b.height && $0.width * $0.height < 3.5 * b.width * b.height }) { b = b.union(same) }
            return person(in: b, others: others).map { MaskPlane.zip($0, m, max) }
        }

        /// The person in a box of the picture, in the picture's own grid, where none of the others are.
        private func person(in b: CGRect, others: MaskPlane) -> MaskPlane? {
            let near = b.insetBy(dx: -max(b.width * 0.35, b.height * 0.18), dy: -b.height * 0.15).intersection(CGRect(x: 0, y: 0, width: W, height: H)).integral
            guard let cg = big.cropping(to: near), let m = shape(cg, of: b.offsetBy(dx: -near.minX, dy: -near.minY)) else { return nil }
            var plane = MaskPlane(w: w, h: h)
            for y in max(0, Int(near.minY * sy))..<min(h, Int((near.maxY * sy).rounded(.up))) { for x in max(0, Int(near.minX * sx))..<min(w, Int((near.maxX * sx).rounded(.up))) {
                let u = (CGFloat(x) + 0.5) / sx - near.minX, v = (CGFloat(y) + 0.5) / sy - near.minY
                guard u >= 0, v >= 0, u < near.width, v < near.height else { continue }
                let t = m.at(Int(u * CGFloat(m.w) / near.width), Int(v * CGFloat(m.h) / near.height))
                if others.v[y * w + x] < 0.4, t > others.v[y * w + x] { plane.v[y * w + x] = t }
            } }
            return plane
        }

        /// The outline of the person in `box` of a picture that's mostly them: what macOS's three ways of cutting people
        /// out make of it together, as each leaves out a different leg.
        private func shape(_ cg: CGImage, of box: CGRect) -> MaskPlane? {
            // small ones are looked at enlarged
            let k = min(4, max(1, 900 / CGFloat(max(cg.width, cg.height)))), w = Int(CGFloat(cg.width) * k), h = Int(CGFloat(cg.height) * k)
            guard let big = MaskRGB(CIImage(cgImage: cg), w: w, h: h)?.cg else { return nil }
            let at = CGRect(x: box.minX * k, y: box.minY * k, width: box.width * k, height: box.height * k)
            let edge = at.insetBy(dx: -max(at.width * 0.1, at.height * 0.05), dy: -at.height * 0.06)
            let handler = VNImageRequestHandler(cgImage: big, options: [:])
            var m = MaskPlane(w: w, h: h)
            func add(_ o: MaskPlane) {
                for y in max(0, Int(edge.minY))..<min(h, max(0, Int(edge.maxY))) { for x in max(0, Int(edge.minX))..<min(w, max(0, Int(edge.maxX))) { m.v[y * w + x] = max(m.v[y * w + x], o.v[y * w + x]) } }
            }
            let inst = VNGeneratePersonInstanceMaskRequest()
            if (try? VisionTurn.perform([inst], on: handler)) != nil, let o = inst.results?.first {
                let all = o.allInstances.compactMap { i in (try? o.generateScaledMaskForImage(forInstances: IndexSet(integer: i), from: handler)).map { MaskPlane.from($0, w: w, h: h) } }
                if let best = all.map({ ($0, AIMasks.meanInside($0, at)) }).max(by: { $0.1 < $1.1 }), best.1 > 0.15 { add(best.0) }
            }
            let seg = VNGeneratePersonSegmentationRequest()
            seg.qualityLevel = .accurate
            seg.outputPixelFormat = kCVPixelFormatType_OneComponent8
            if (try? VisionTurn.perform([seg], on: handler)) != nil, let pb = seg.results?.first?.pixelBuffer { add(MaskPlane.from(pb, w: w, h: h)) }
            guard AIMasks.meanInside(m, at) > 0.12 else { return nil }
            // whatever stands out there, when it's them and not what's behind
            let things = VNGenerateForegroundInstanceMaskRequest()
            if (try? VisionTurn.perform([things], on: handler)) != nil, let o = things.results?.first {
                for i in o.allInstances {
                    guard let t = (try? o.generateScaledMaskForImage(forInstances: IndexSet(integer: i), from: handler)).map({ MaskPlane.from($0, w: w, h: h) }) else { continue }
                    var inside: Float = 0, both: Float = 0, all: Float = 0
                    for y in 0..<h { for x in 0..<w { let v = t.v[y * w + x]; all += v; if edge.contains(CGPoint(x: x, y: y)) { inside += v; both += min(v, m.v[y * w + x]) } } }
                    if inside > 0.9 * all, both > 0.3 * all { add(t) }
                }
            }
            return m
        }
    }

    struct Seen { var mask: MaskPlane, box: CGRect, area: Double, sharpness: Double, faces: Int }

    /// Who the photo is of. People are measured against the most prominent one: whoever is nearly as tall and as
    /// sharp belongs with them. When nobody takes up much of the frame it isn't a photo of anybody (a street in
    /// front of a house), and everyone is in the background.
    static func subjects(_ all: [Seen]) -> Set<Int> {
        func weight(_ p: Seen) -> Double {
            let off = abs(Double(p.box.midX) - 0.5) * 2
            return p.area * (1.2 - 0.6 * off) * (p.faces > 0 ? 1.3 : 1)
        }
        guard let main = all.indices.max(by: { weight(all[$0]) < weight(all[$1]) }), all[main].box.height >= 0.32 || all[main].area >= 0.05 else { return [] }
        let m = all[main]
        return Set(all.indices.filter { i in
            let p = all[i]
            return i == main || (Double(p.box.height) >= 0.62 * Double(m.box.height) && p.area >= 0.35 * m.area && p.sharpness >= 0.35 * m.sharpness)
        })
    }

    /// How crisp someone is: the middling step between neighbouring pixels inside them.
    private static func sharpness(_ l: MaskPlane, _ m: MaskPlane) -> Double {
        var s = 0.0, n = 0.0
        for y in 1..<max(2, l.h - 1) { for x in 1..<max(2, l.w - 1) where m.v[y * l.w + x] > 0.9 {
            let i = y * l.w + x
            s += Double(abs(4 * l.v[i] - l.v[i - 1] - l.v[i + 1] - l.v[i - l.w] - l.v[i + l.w])); n += 1
        } }
        return n > 0 ? s / n : 0
    }

    private static func bounds(_ m: MaskPlane) -> CGRect? {
        var x0 = m.w, y0 = m.h, x1 = -1, y1 = -1
        for y in 0..<m.h { for x in 0..<m.w where m.v[y * m.w + x] > 0.5 { x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y) } }
        return x1 >= x0 ? CGRect(x: x0, y: y0, width: x1 - x0 + 1, height: y1 - y0 + 1) : nil
    }

    static func picture(_ m: MaskPlane, _ ext: CGRect) -> CIImage {
        m.ciImage().samplingLinear().transformed(by: CGAffineTransform(scaleX: ext.width / CGFloat(m.w), y: ext.height / CGFloat(m.h)))
            .transformed(by: CGAffineTransform(translationX: ext.minX, y: ext.minY)).cropped(to: ext)
    }

    /// The steps round a mask's edge, as a path.
    static func outline(_ m: MaskPlane) -> CGPath {
        let p = CGMutablePath(), W = CGFloat(m.w), H = CGFloat(m.h)
        func on(_ x: Int, _ y: Int) -> Bool { x >= 0 && y >= 0 && x < m.w && y < m.h && m.v[y * m.w + x] > 0.5 }
        for y in 0...m.h {
            var x = 0
            while x < m.w {                     // runs along the top or bottom of the shape
                guard on(x, y) != on(x, y - 1) else { x += 1; continue }
                let from = x
                while x < m.w, on(x, y) != on(x, y - 1), on(x, y) == on(from, y) { x += 1 }
                p.move(to: CGPoint(x: CGFloat(from) / W, y: CGFloat(y) / H)); p.addLine(to: CGPoint(x: CGFloat(x) / W, y: CGFloat(y) / H))
            }
        }
        for x in 0...m.w {
            var y = 0
            while y < m.h {
                guard on(x, y) != on(x - 1, y) else { y += 1; continue }
                let from = y
                while y < m.h, on(x, y) != on(x - 1, y), on(x, y) == on(x, from) { y += 1 }
                p.move(to: CGPoint(x: CGFloat(x) / W, y: CGFloat(from) / H)); p.addLine(to: CGPoint(x: CGFloat(x) / W, y: CGFloat(y) / H))
            }
        }
        return p
    }

    // MARK: Removing

    /// Takes people out of a photo: one fill for each, on the People layer. `all` is everyone found, so that nobody
    /// who stays (or is still to go) is copied into the gap.
    public static func remove(_ gone: [FoundPerson], of all: [FoundPerson], from src: SourceImage, _ settings: EditSettings, photo: URL, engine: InpaintEngine,
                              layer id: UUID = UUID(), progress: @Sendable (Int) -> Void = { _ in }) async throws -> EditSettings {
        guard !gone.isEmpty else { throw InpaintError.engine("Nobody is selected.") }
        var e = settings
        let at: Int
        if let i = e.layers.lastIndex(where: { $0.name == layerName && $0.isRetouch }) { at = i } else {
            var l = Layer(.retouch(Retouch()), name: layerName)
            l.id = id
            at = e.layers.firstIndex { !$0.isRetouch } ?? e.layers.count
            e.layers.insert(l, at: at)
        }
        var made: [String] = []
        do {
            // the small ones first: whoever is behind somebody else goes before them
            for (n, p) in gone.sorted(by: { $0.area < $1.area }).enumerated() {
                try Task.checkCancellation()
                progress(n)
                var below = e
                below.layers = Array(e.layers.prefix(at + 1))
                let composite = Pipeline.render(src, below.resolved(src), maxDimension: nil, crop: false)
                let patch = try await fill(p, others: all.filter { $0.id != p.id }, on: composite, engine: engine)
                let file = try FillStore.save(patch.0, for: photo)
                made.append(file)
                guard case .retouch(var r) = e.layers[at].adjustment else { throw InpaintError.badResult }
                r.fills.append(FillPatch(file: file, x: patch.1.minX, y: patch.1.minY, w: patch.1.width, h: patch.1.height, engine: engine.id))
                e.layers[at].adjustment = .retouch(r)
            }
        } catch {
            for f in made { FillStore.discard(f, for: photo) }
            throw error
        }
        return e
    }

    /// Settings as they are by now, with the People layer that was worked out on earlier ones.
    public static func adding(_ made: EditSettings, to now: EditSettings) -> EditSettings { now.taking(layerName, from: made) }

    static func fill(_ p: FoundPerson, others: [FoundPerson], on composite: CIImage, engine: InpaintEngine, precision: RemovePrecision = .linear) async throws -> (CGImage, CGRect) {
        let ext = composite.extent
        // a little past their edge, and more under their feet, where the shadow is; never onto somebody else
        let grow = max(3, Int(Double(max(p.box.width * CGFloat(p.mask.w), p.box.height * CGFloat(p.mask.h))) * 0.03))
        var m = p.mask.map { $0 > 0.25 ? 1 : 0 }.dilated(grow)
        let down = grow * 2
        var low = m
        for y in stride(from: m.h - 1, through: down, by: -1) { for x in 0..<m.w where m.v[(y - down) * m.w + x] > 0.5 { low.v[y * m.w + x] = 1 } }
        m = low
        var rest = MaskPlane(w: m.w, h: m.h)
        for o in others { rest = MaskPlane.zip(rest, o.mask) { max($0, $1) } }
        for i in m.v.indices where rest.v[i] > 0.4 && rest.v[i] > p.mask.v[i] { m.v[i] = 0 }
        guard let b = bounds(m) else { throw InpaintError.emptySelection }
        let sx = ext.width / CGFloat(m.w), sy = ext.height / CGFloat(m.h)
        let g = try Remover.Geometry(engine: engine, extent: ext, selection: CGRect(x: b.minX * sx, y: b.minY * sy, width: b.width * sx, height: b.height * sy))
        let shape = picture(m, ext)
        return try await Remover.fill(engine: engine, composite: composite, geometry: g, hard: shape, soft: shape,
                                      avoid: others.isEmpty ? nil : picture(rest.dilated(3), ext), prompt: nil, precision: precision)
    }
}

extension EditSettings {
    /// These settings with another version's Remove layer of that name in place of theirs.
    func taking(_ name: String, from made: EditSettings) -> EditSettings {
        guard let l = made.layers.last(where: { $0.name == name && $0.isRetouch }) else { return self }
        var e = self
        if let i = e.layers.firstIndex(where: { $0.id == l.id }) { e.layers[i] = l } else { e.layers.insert(l, at: e.layers.firstIndex { !$0.isRetouch } ?? e.layers.count) }
        return e
    }
}
