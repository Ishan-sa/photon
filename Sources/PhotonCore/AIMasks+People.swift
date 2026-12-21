import CoreImage
import Foundation
import Vision

// Select People. Vision gives each person a mask (VNGeneratePersonInstanceMaskRequest, up to four
// people; VNGeneratePersonSegmentationRequest covers everyone) and each face its landmarks. Parts:
//  - Entire Person: the person's mask;
//  - Face Skin: the face oval (jaw line plus a forehead arc) that is skin-coloured, minus eyes,
//    eyebrows and lips; Body Skin: the rest of the person that matches the face's skin colour;
//  - Eyes, Eyebrows, Lips: the landmark shapes; Teeth: bright, less red pixels inside the lips;
//  - Hair: the person around the head that isn't skin and matches the hair colour above the forehead;
//  - Clothes: the person minus skin, hair and face.
// The skin colour is learnt from each face, so it works for any skin tone.

/// What Vision found on the photo, at analysis size (row 0 = top).
final class PeopleScene: @unchecked Sendable {
    struct Face {
        var contour: [CGPoint], leftEye: [CGPoint], rightEye: [CGPoint], leftBrow: [CGPoint], rightBrow: [CGPoint]
        var outerLips: [CGPoint], innerLips: [CGPoint]
        var box: CGRect
    }
    struct Person { var mask: MaskPlane; var bounds: CGRect; var faces: [Face] }

    let w: Int, h: Int
    let img: MaskRGB
    let persons: [Person]
    let union: MaskPlane?
    init(w: Int, h: Int, img: MaskRGB, persons: [Person], union: MaskPlane?) {
        self.w = w; self.h = h; self.img = img; self.persons = persons; self.union = union
    }
}

extension AIMasks {
    static let peopleEdge: CGFloat = 1280

    static func peopleScene(_ base: CIImage, key: String) -> PeopleScene? {
        cached(key, "peopleScene") { detectScene(base) }
    }

    static func detectScene(_ base: CIImage) -> PeopleScene? {
        let (w, h) = MaskRGB.size(for: base.extent, edge: peopleEdge)
        guard w >= 16, h >= 16, let img = MaskRGB(base, w: w, h: h) else { return nil }
        let n = w * h
        let handler = VNImageRequestHandler(cgImage: img.cg, options: [:])

        // each person
        var masks: [MaskPlane] = []
        let inst = VNGeneratePersonInstanceMaskRequest()
        if (try? VisionTurn.perform([inst], on: handler)) != nil, let obs = inst.results?.first {
            for i in obs.allInstances {
                if let pb = try? obs.generateScaledMaskForImage(forInstances: IndexSet(integer: i), from: handler) {
                    masks.append(MaskPlane.from(pb, w: w, h: h))
                }
            }
        }
        // everyone together
        var union: MaskPlane?
        let seg = VNGeneratePersonSegmentationRequest()
        seg.qualityLevel = .accurate
        seg.outputPixelFormat = kCVPixelFormatType_OneComponent8
        if (try? VisionTurn.perform([seg], on: handler)) != nil, let pb = seg.results?.first?.pixelBuffer {
            let u = MaskPlane.from(pb, w: w, h: h)
            if u.mean > 0.002 { union = u }
        }
        // no instances (older system or a crowd): split the segmentation into separate regions
        if masks.isEmpty, let u = union {
            let comps = MaskPlane.components(u.v.map { $0 > 0.5 }, w, h)
            for c in comps.size.indices where comps.size[c] > n / 300 {
                let region = MaskPlane(w: w, h: h, v: comps.label.map { $0 == Int32(c) ? 1 : 0 }).dilated(3).boxBlur(2)
                masks.append(u * region)
            }
        }

        var persons: [PeopleScene.Person] = masks.compactMap { m in
            var x0 = w, y0 = h, x1 = -1, y1 = -1, area = 0
            for y in 0..<h { for x in 0..<w where m.v[y * w + x] > 0.5 {
                x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y); area += 1
            } }
            guard area > n / 2000, x1 >= x0 else { return nil }
            return PeopleScene.Person(mask: m, bounds: CGRect(x: x0, y: y0, width: x1 - x0 + 1, height: y1 - y0 + 1), faces: [])
        }
        persons.sort { $0.bounds.midX < $1.bounds.midX }

        // faces, each given to the person it sits on
        let faceReq = VNDetectFaceLandmarksRequest()
        if (try? VisionTurn.perform([faceReq], on: handler)) != nil {
            for f in faceReq.results ?? [] {
                guard let face = face(f, w: w, h: h) else { continue }
                var best = -1, bestV: Float = 0.2
                for (pi, p) in persons.enumerated() {
                    let v = meanInside(p.mask, face.box)
                    if v > bestV { bestV = v; best = pi }
                }
                if best >= 0 { persons[best].faces.append(face) }
            }
        }
        return PeopleScene(w: w, h: h, img: img, persons: persons, union: union)
    }

    static func face(_ f: VNFaceObservation, w: Int, h: Int) -> PeopleScene.Face? {
        let size = CGSize(width: w, height: h)
        func pts(_ r: VNFaceLandmarkRegion2D?) -> [CGPoint] {
            (r?.pointsInImage(imageSize: size) ?? []).map { CGPoint(x: $0.x, y: CGFloat(h) - $0.y) }
        }
        let bb = f.boundingBox
        let box = CGRect(x: bb.minX * CGFloat(w), y: (1 - bb.maxY) * CGFloat(h), width: bb.width * CGFloat(w), height: bb.height * CGFloat(h))
        guard box.width >= 6, box.height >= 6 else { return nil }
        let lm = f.landmarks
        return PeopleScene.Face(contour: pts(lm?.faceContour), leftEye: pts(lm?.leftEye), rightEye: pts(lm?.rightEye),
                                leftBrow: pts(lm?.leftEyebrow), rightBrow: pts(lm?.rightEyebrow),
                                outerLips: pts(lm?.outerLips), innerLips: pts(lm?.innerLips), box: box)
    }

    static func meanInside(_ m: MaskPlane, _ r: CGRect) -> Float {
        let x0 = max(0, Int(r.minX)), x1 = min(m.w, Int(r.maxX)), y0 = max(0, Int(r.minY)), y1 = min(m.h, Int(r.maxY))
        guard x1 > x0, y1 > y0 else { return 0 }
        var s: Float = 0
        for y in y0..<y1 { for x in x0..<x1 { s += m.v[y * m.w + x] } }
        return s / Float((x1 - x0) * (y1 - y0))
    }

    // MARK: Parts

    static func peopleMask(_ base: CIImage, key: String, selection: PeopleSelection) -> MaskPlane? {
        guard let scene = peopleScene(base, key: key) else { return nil }
        let parts = selection.parts.isEmpty ? [PersonPart.body] : selection.parts
        var out = MaskPlane(w: scene.w, h: scene.h)
        let chosen = selection.people ?? Array(scene.persons.indices)
        for i in chosen where scene.persons.indices.contains(i) {
            out = MaskPlane.zip(out, partsMask(scene, scene.persons[i], parts: parts), max)
        }
        // everyone, and Vision couldn't tell people apart: the combined person mask
        if selection.people == nil, parts.contains(.body), scene.persons.isEmpty, let u = scene.union {
            out = MaskPlane.zip(out, u, max)
        }
        return out.mean > 0 ? out : nil
    }

    /// The geometry of one face, as rasters at analysis size.
    struct FaceRasters {
        var oval: MaskPlane          // jaw line + forehead
        var head: MaskPlane          // where hair can be: around and above the face
        var belowBrows: MaskPlane    // the lower face (beard zone): not hair
        var eyes: MaskPlane, brows: MaskPlane, lips: MaskPlane, mouth: MaskPlane, mouthOuter: MaskPlane
        var features: MaskPlane      // eyes + brows + lips + mouth
        var cheeks: MaskPlane        // skin sample area
    }

    static func faceRasters(_ f: PeopleScene.Face, w: Int, h: Int) -> FaceRasters {
        func mean(_ p: [CGPoint]) -> CGPoint? {
            p.isEmpty ? nil : CGPoint(x: p.map(\.x).reduce(0, +) / CGFloat(p.count), y: p.map(\.y).reduce(0, +) / CGFloat(p.count))
        }
        let box = f.box
        let eL = mean(f.leftEye) ?? CGPoint(x: box.minX + box.width * 0.3, y: box.minY + box.height * 0.4)
        let eR = mean(f.rightEye) ?? CGPoint(x: box.minX + box.width * 0.7, y: box.minY + box.height * 0.4)
        let eyeMid = CGPoint(x: (eL.x + eR.x) / 2, y: (eL.y + eR.y) / 2)
        let mouth = mean(f.outerLips) ?? CGPoint(x: box.midX, y: box.minY + box.height * 0.8)
        // axes: u across the face, up towards the forehead
        var u = CGPoint(x: eR.x - eL.x, y: eR.y - eL.y)
        let ul = max((u.x * u.x + u.y * u.y).squareRoot(), 1e-3)
        u = CGPoint(x: u.x / ul, y: u.y / ul)
        var up = CGPoint(x: u.y, y: -u.x)
        if (mouth.x - eyeMid.x) * up.x + (mouth.y - eyeMid.y) * up.y > 0 { up = CGPoint(x: -up.x, y: -up.y) }
        func along(_ p: CGPoint) -> (CGFloat, CGFloat) {      // (across, up) from the eye midpoint
            let d = CGPoint(x: p.x - eyeMid.x, y: p.y - eyeMid.y)
            return (d.x * u.x + d.y * u.y, d.x * up.x + d.y * up.y)
        }
        func point(_ a: CGFloat, _ b: CGFloat) -> CGPoint { CGPoint(x: eyeMid.x + u.x * a + up.x * b, y: eyeMid.y + u.y * a + up.y * b) }

        // jaw line from the landmarks, or an ellipse from the face box
        var jaw = f.contour
        let halfW: CGFloat, chin: CGFloat
        if jaw.count >= 5 {
            let a = jaw.map(along)
            halfW = max(a.map { abs($0.0) }.max() ?? box.width / 2, box.width * 0.35)
            chin = max(-(a.map(\.1).min() ?? -box.height * 0.6), box.height * 0.3)
        } else {
            halfW = box.width / 2
            chin = box.height * 0.65
            jaw = (0...16).map { k in
                let t = CGFloat.pi + CGFloat.pi * CGFloat(k) / 16
                return point(cos(t) * halfW, sin(t) * chin)
            }
        }
        // forehead: an arc from one end of the jaw line over the top to the other
        let top = chin * 0.95
        let s = jaw.first!, e = jaw.last!
        let (sa, sb) = along(s), (ea, eb) = along(e)
        let midA = (sa + ea) / 2, midB = (sb + eb) / 2
        let halfSpan = max(abs(ea - sa) / 2, halfW * 0.8)
        var oval = jaw
        let fromE = ea > sa   // walk from e to s over the top
        for k in 1..<24 {
            let t = CGFloat.pi * CGFloat(k) / 24
            let a = midA + (fromE ? cos(t) : -cos(t)) * halfSpan
            let b = midB + sin(t) * (top - midB)
            oval.append(point(a, b))
        }
        func ellipse(_ ca: CGFloat, _ cb: CGFloat, _ ra: CGFloat, _ rb: CGFloat) -> [CGPoint] {
            (0..<48).map { k in let t = 2 * CGFloat.pi * CGFloat(k) / 48; return point(ca + cos(t) * ra, cb + sin(t) * rb) }
        }
        let faceW = halfW * 2
        let ovalP = MaskPlane.polygons([oval], w: w, h: h)
        let headP = MaskPlane.polygons([
            ellipse(0, top * 0.25, halfW * 1.55, top * 1.45),
            // long hair falls beside the face and onto the shoulders
            [point(-halfW * 1.5, 0), point(halfW * 1.5, 0), point(halfW * 1.7, -chin * 2.6), point(-halfW * 1.7, -chin * 2.6)],
        ], w: w, h: h).boxBlur(max(1, Int(faceW / 12)))
        let browLine = (f.leftBrow + f.rightBrow).map { along($0).1 }.min() ?? top * 0.25
        let lowerP = MaskPlane.polygons([[point(-halfW * 2, browLine), point(halfW * 2, browLine),
                                          point(halfW * 2, -chin * 1.2), point(-halfW * 2, -chin * 1.2)]], w: w, h: h)
        let eyesP = MaskPlane.polygons([f.leftEye, f.rightEye], w: w, h: h, strokeWidth: max(1, faceW * 0.012))
        let browsP = MaskPlane.polygons([f.leftBrow, f.rightBrow], w: w, h: h, strokeWidth: max(1.5, faceW * 0.035))
        let outerP = MaskPlane.polygons([f.outerLips], w: w, h: h)
        let innerP = MaskPlane.polygons([f.innerLips], w: w, h: h)
        let lipsP = MaskPlane.zip(outerP, innerP) { max(0, $0 - $1) }
        let featuresP = MaskPlane.zip(MaskPlane.zip(eyesP, browsP, max), outerP, max).dilated(max(1, Int(faceW * 0.02)))
        // skin sample: the cheeks and nose between the eyes and the mouth
        let (ma, mb) = along(mouth)
        let cheeksP = MaskPlane.polygons([[point(-halfW * 0.55, mb * 0.15), point(halfW * 0.55, mb * 0.15),
                                           point(halfW * 0.45, mb * 0.75), point(-halfW * 0.45, mb * 0.75)],
                                          ellipse(ma * 0, top * 0.55, halfW * 0.35, top * 0.12)], w: w, h: h)
        return FaceRasters(oval: ovalP, head: headP, belowBrows: lowerP, eyes: eyesP, brows: browsP,
                           lips: lipsP, mouth: innerP, mouthOuter: outerP, features: featuresP, cheeks: cheeksP)
    }

    /// Skin likelihood across the photo, learnt from the faces' cheeks (generic skin colours without a face).
    static func skinLikelihood(_ img: MaskRGB, faces: [FaceRasters], person: MaskPlane, luma: MaskPlane) -> MaskPlane {
        let n = img.w * img.h
        // skin is smooth next to knitwear, denim or hair of a similar colour
        var grad = MaskPlane(w: img.w, h: img.h)
        for y in 0..<img.h { for x in 0..<img.w {
            let gx = luma.at(x + 1, y) - luma.at(x - 1, y), gy = luma.at(x, y + 1) - luma.at(x, y - 1)
            grad.v[y * img.w + x] = (gx * gx + gy * gy).squareRoot() * 0.5
        } }
        let tex = grad.boxBlur(max(2, max(img.w, img.h) / 200))
        var cheekTex: [Float] = []
        var cbs: [Float] = [], crs: [Float] = [], ys: [Float] = []
        for f in faces {
            for i in 0..<n where f.cheeks.v[i] > 0.5 && f.features.v[i] < 0.5 && person.v[i] > 0.5 {
                let c = img.cbcr(i); cbs.append(c.cb); crs.append(c.cr); ys.append(c.y); cheekTex.append(tex.v[i])
            }
        }
        var out = MaskPlane(w: img.w, h: img.h)
        if cbs.count >= 20 {
            func median(_ a: [Float]) -> Float { let s = a.sorted(); return s[s.count / 2] }
            func mad(_ a: [Float], _ m: Float) -> Float { median(a.map { abs($0 - m) }) * 1.4826 }
            let mcb = median(cbs), mcr = median(crs), my = median(ys)
            let scb = max(mad(cbs, mcb) * 1.6, 0.009), scr = max(mad(crs, mcr) * 1.6, 0.009)
            let mt = median(cheekTex)
            for i in 0..<n {
                let c = img.cbcr(i)
                let d = pow((c.cb - mcb) / scb, 2) + pow((c.cr - mcr) / scr, 2)
                let lum = aiSmooth(my * 0.2, my * 0.45, c.y) * (1 - aiSmooth(min(1, my * 1.7 + 0.12), min(1.05, my * 1.7 + 0.25), c.y))
                let smooth = 1 - aiSmooth(mt * 1.5 + 0.004, mt * 2.5 + 0.014, tex.v[i])
                out.v[i] = exp(-0.5 * d) * lum * smooth
            }
        } else {
            for i in 0..<n {
                let c = img.cbcr(i)
                out.v[i] = aiSmooth(0.51, 0.54, c.cr) * (1 - aiSmooth(0.68, 0.71, c.cr))
                    * aiSmooth(0.28, 0.31, c.cb) * (1 - aiSmooth(0.5, 0.53, c.cb)) * aiSmooth(0.08, 0.15, c.y)
            }
        }
        return out.boxBlur(1)
    }

    static func partsMask(_ scene: PeopleScene, _ person: PeopleScene.Person, parts: [PersonPart]) -> MaskPlane {
        let w = scene.w, h = scene.h, img = scene.img
        let P = person.mask
        let luma = img.luma
        let edgeR = max(2, w / 500)
        func refined(_ m: MaskPlane) -> MaskPlane { m.guided(by: luma, r: edgeR, eps: 0.001) }
        if parts.contains(.body) { return P }                      // everything in the person

        let faces = person.faces.map { faceRasters($0, w: w, h: h) }
        func union(_ f: (FaceRasters) -> MaskPlane) -> MaskPlane {
            faces.map(f).reduce(MaskPlane(w: w, h: h)) { MaskPlane.zip($0, $1, max) }
        }
        let oval = union(\.oval), features = union(\.features)
        let skinRaw = skinLikelihood(img, faces: faces, person: P, luma: luma)
        let skin = skinRaw.map { aiSmooth(0.12, 0.45, $0) }
        var out = MaskPlane(w: w, h: h)
        func add(_ m: MaskPlane) { out = MaskPlane.zip(out, m, max) }

        var hairCache: MaskPlane?
        func hair() -> MaskPlane {
            if let hairCache { return hairCache }
            var m = MaskPlane(w: w, h: h)
            let n = w * h
            for f in faces {
                // learn the hair colour
                var rs: [Float] = [], gs: [Float] = [], bs: [Float] = []
                // seeds: the person around the head, above the eyebrows, that isn't skin (the hairline,
                // the crown, hair falling over the forehead)
                for i in 0..<n where f.head.v[i] > 0.5 && f.belowBrows.v[i] < 0.5 && P.v[i] > 0.5 && skin.v[i] < 0.2 && f.features.v[i] < 0.5 {
                    rs.append(img.r[i]); gs.append(img.g[i]); bs.append(img.b[i])
                }
                guard rs.count >= 12 else { continue }
                func ms(_ a: [Float]) -> (Float, Float) {
                    let m = a.reduce(0, +) / Float(a.count)
                    return (m, (a.map { ($0 - m) * ($0 - m) }.reduce(0, +) / Float(a.count)).squareRoot())
                }
                let (mr, sr) = ms(rs), (mg, sg) = ms(gs), (mb, sb) = ms(bs)
                let sigma = min(max(2.2 * max(sr, sg, sb), 0.07), 0.22)
                for i in 0..<n where f.head.v[i] > 0 && P.v[i] > 0 {
                    let d2 = pow(img.r[i] - mr, 2) + pow(img.g[i] - mg, 2) + pow(img.b[i] - mb, 2)
                    let like = exp(-d2 / (2 * sigma * sigma))
                    let v = P.v[i] * f.head.v[i] * aiSmooth(0.15, 0.5, like) * (1 - skin.v[i])
                        * (1 - f.features.v[i]) * (1 - f.oval.v[i] * f.belowBrows.v[i])
                    m.v[i] = max(m.v[i], v)
                }
            }
            // keep the hair that joins the seeds (not dark edges and shadows lower down the person)
            let comps = MaskPlane.components(m.v.map { $0 > 0.25 }, w, h)
            var keep = [Bool](repeating: false, count: comps.size.count)
            for f in faces {
                for i in 0..<n where comps.label[i] >= 0 && f.head.v[i] > 0.5 && f.belowBrows.v[i] < 0.5 { keep[Int(comps.label[i])] = true }
            }
            let joined = MaskPlane(w: w, h: h, v: comps.label.map { $0 >= 0 && keep[Int($0)] ? 1 : 0 }).dilated(2).boxBlur(2)
            m = refined(m * joined)
            hairCache = m
            return m
        }

        for part in parts {
            switch part {
            case .body: break
            case .face:
                // fill holes inside the face (highlights, freckles, a beauty spot) before taking the
                // features back out
                var f = oval * P * skin
                let holes = MaskPlane.components(f.v.map { $0 < 0.5 }, w, h)
                var inside = holes.size.map { _ in true }
                for i in 0..<(w * h) where holes.label[i] >= 0 && oval.v[i] < 0.5 { inside[Int(holes.label[i])] = false }
                let ovalArea = Int(oval.sum)
                for i in 0..<(w * h) where holes.label[i] >= 0 {
                    let c = Int(holes.label[i])
                    if inside[c] && holes.size[c] < ovalArea / 25 { f.v[i] = max(f.v[i], P.v[i]) }
                }
                add(refined(f * features.map { 1 - $0 }))
            case .skin:
                let notFace = oval.dilated(max(1, w / 400)).map { 1 - $0 }
                add(refined(P * skin * notFace))
            case .hair:
                add(hair())
            case .eyebrows:
                add(union(\.brows).boxBlur(1) * P.map { min(1, $0 * 1.5) })
            case .eyes:
                add(union(\.eyes).boxBlur(1))
            case .lips:
                add(union(\.lips).boxBlur(1))
            case .teeth:
                add(teeth(img, faces: faces))
            case .clothes:
                let head = union(\.head)
                let notHead = MaskPlane.zip(oval.dilated(max(2, w / 300)), MaskPlane.zip(hair(), features, max), max).map { 1 - $0 }
                // clothes rarely sit above the eyebrows: the head region up there stays out
                let notTopHead = MaskPlane.zip(head, union(\.belowBrows)) { hd, low in 1 - hd * (1 - low) }
                add(refined(P * skin.map { 1 - $0 } * notHead * notTopHead))
            }
        }
        return out
    }

    /// Teeth: inside the inner lip line, brighter and less red than the lips.
    static func teeth(_ img: MaskRGB, faces: [FaceRasters]) -> MaskPlane {
        var out = MaskPlane(w: img.w, h: img.h)
        let n = img.w * img.h
        for f in faces {
            // the lips' colour: the redder half of the mouth (the inner lip line is often drawn too
            // tight on a wide smile, so the mouth outline is the search area)
            var all: [(y: Float, cr: Float)] = []
            for i in 0..<n where f.mouthOuter.v[i] > 0.5 { let c = img.cbcr(i); all.append((c.y, c.cr)) }
            guard all.count >= 8 else { continue }
            let crMid = all.map(\.cr).sorted()[all.count / 2]
            let lipPx = all.filter { $0.cr >= crMid }
            let my = lipPx.map(\.y).sorted()[lipPx.count / 2], mcr = lipPx.map(\.cr).sorted()[lipPx.count / 2]
            let inner = MaskPlane.zip(f.mouth.dilated(max(1, max(img.w, img.h) / 200)), f.mouthOuter.eroded(1), max)
            for i in 0..<n where inner.v[i] > 0 {
                let c = img.cbcr(i)
                let v = inner.v[i] * aiSmooth(my - 0.03, my + 0.05, c.y) * aiSmooth(-0.01, 0.025, mcr - c.cr)
                out.v[i] = max(out.v[i], v)
            }
        }
        return out.boxBlur(1)
    }
}
