import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

@Suite struct AutoBlendTests {
    /// Three pictures side by side, 200 px of each on the next, `ev` stops brighter than the scene.
    static func row(_ s: AlignScene, ev: [Double] = [0, 0, 0], tint: [(Double, Double, Double)]? = nil, space: DocColorSpace = .sRGB, bits: Int = 8) throws -> (AlignDoc, [UUID]) {
        var d = try AlignDoc(1200, 400, space: space, bits: bits)
        var ids: [UUID] = []
        for i in 0..<3 {
            let x0 = Double(i) * 350
            let t = tint?[i]
            ids.append(try d.add(s.picture(500, 400, ev: ev[i], tone: t.map { t in { _, _ in t } }) { ($0 + 100 + x0, $1 + 100) }, "picture \(i + 1)", x: x0))
        }
        return (d, ids)
    }
    /// The scene as the document should show it.
    static func truth(_ s: AlignScene, _ w: Int, _ h: Int) -> [Float] {
        let cg = s.picture(w, h) { ($0 + 100, $1 + 100) }
        var v = [Float](repeating: 0, count: w * h * 4)
        DocumentRenderer.context.render(CIImage(cgImage: cg), toBitmap: &v, rowBytes: w * 16, bounds: CGRect(x: 0, y: 0, width: w, height: h), format: .RGBAf, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        return v
    }

    @Test func aPanoramaOfMatchingPicturesIsTheScene() throws {
        let s = AlignScene(seed: 31)
        var (d, ids) = try Self.row(s)
        let before = try ids.map { try #require(d.doc.layer($0)).content }
        let r = try AutoBlend.blend(ids, options: .init(method: .panorama), in: &d.doc, renderer: d.renderer)
        #expect(r.masked == ids && r.toned.isEmpty && r.filled == nil)
        for (id, c) in zip(ids, before) { #expect(d.doc.layer(id)?.content == c) }              // not a pixel changed
        #expect(ids.allSatisfy { d.doc.layer($0)?.mask?.linked == true })
        let p = d.pixels(), t = Self.truth(s, 1200, 400)
        var worst: Float = 0, clear = 0
        for k in 0..<(1200 * 400) { if p.v[k * 4 + 3] < 0.996 { clear += 1 }; for c in 0..<3 { worst = max(worst, abs(p.v[k * 4 + c] - t[k * 4 + c])) } }
        #expect(clear == 0, "\(clear) px see-through")
        #expect(worst < 1.6 / 255, "\(worst * 255)")
        // each shows its part, and only one shows at each place (but along the seams)
        let q = ids.map { d.pixels([$0]).v }
        var both = 0, part = [0, 0, 0]
        for k in stride(from: 3, to: q[0].count, by: 4) {
            let on = (0..<3).filter { q[$0][k] > 0.5 }
            if on.count > 1 { both += 1 }
            for i in on { part[i] += 1 }
        }
        #expect(both < 1200 * 400 / 25, "\(both) px of more than one")
        #expect(part.allSatisfy { $0 > 1200 * 400 / 5 }, "\(part)")
    }

    @Test func seamlessTonesTakeOutExposureAndColourSteps() throws {
        let s = AlignScene(seed: 32)
        for (space, bits) in [(DocColorSpace.sRGB, 8), (.displayP3, 16)] {
            let tint: [(Double, Double, Double)] = [(1, 1, 1), (0.86, 0.9, 0.97), (1.05, 1.0, 0.93)]
            let (d, ids) = try Self.row(s, ev: [0, 0, 0], tint: tint, space: space, bits: bits)
            let t = Self.truth(s, 1200, 400)
            // how what was done to the scene jumps between two spots 8 px apart that look alike in it
            func difference(_ v: [Float]) -> Float {
                func mean(_ p: [Float], _ x: Int, _ y: Int, _ c: Int) -> Float {
                    var a: Float = 0
                    for yy in y..<(y + 8) { for xx in x..<(x + 3) { a += p[(yy * 1200 + xx) * 4 + c] } }
                    return a / 24
                }
                var worst: Float = 0
                for y in stride(from: 8, to: 384, by: 8) { for x in stride(from: 8, to: 1184, by: 3) {
                    guard (0..<3).allSatisfy({ abs(mean(t, x, y, $0) - mean(t, x + 8, y, $0)) < 0.01 }) else { continue }
                    for c in 0..<3 { worst = max(worst, abs(mean(v, x, y, c) - mean(v, x + 8, y, c) - mean(t, x, y, c) + mean(t, x + 8, y, c))) }
                } }
                return worst
            }
            var cut = d
            try AutoBlend.blend(ids, options: .init(method: .panorama, seamlessTones: false), in: &cut.doc, renderer: cut.renderer)
            let hard = difference(cut.pixels().v)
            var even = d
            let r = try AutoBlend.blend(ids, options: .init(method: .panorama), in: &even.doc, renderer: even.renderer)
            let soft = difference(even.pixels().v)
            #expect(!r.toned.isEmpty)
            #expect(hard > 12 / 255, "\(hard * 255)")
            #expect(soft < 3.5 / 255, "\(soft * 255) of \(hard * 255)")
            let c = even.pixels().v
            #expect(stride(from: 3, to: c.count, by: 4).allSatisfy { c[$0] > 0.996 })
            if bits == 16, case .paint(let p)? = even.doc.layer(ids[1])?.content { #expect(even.package.bitmap(p.bitmapAssetID!)?.bitsPerComponent == 16) }
        }
    }

    /// A scene in three bands, each sharp in one layer and out of focus in the others.
    static func stack(_ s: AlignScene, bits: Int = 8, space: DocColorSpace = .sRGB) throws -> (AlignDoc, [UUID], [Float]) {
        let w = 660, h = 420
        let sharp = CIImage(cgImage: s.picture(w, h, bits: 16) { ($0 + 100, $1 + 100) })
        var d = try AlignDoc(w, h, space: space, bits: bits)
        var ids: [UUID] = []
        for i in 0..<3 {
            let soft = sharp.clampedToExtent().applyingGaussianBlur(sigma: 3).cropped(to: sharp.extent), softer = sharp.clampedToExtent().applyingGaussianBlur(sigma: 6).cropped(to: sharp.extent)
            var img = CIImage(color: .clear).cropped(to: sharp.extent)
            for band in 0..<3 {
                let r = CGRect(x: band * 220, y: 0, width: 220, height: h)
                img = [sharp, soft, softer][abs(band - i)].cropped(to: r).composited(over: img)
            }
            let cg = DocumentRenderer.context.createCGImage(img, from: sharp.extent, format: .RGBA16, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)!
            ids.append(try d.add(cg, "focus \(i + 1)"))
        }
        return (d, ids, truth(s, w, h))
    }

    @Test func stackImagesShowsTheSharpestLayerEverywhere() throws {
        let s = AlignScene(seed: 33)
        for (space, bits, tones) in [(DocColorSpace.sRGB, 8, false), (.sRGB, 16, true)] {
            var (d, ids, t) = try Self.stack(s, bits: bits, space: space)
            #expect(AutoBlend.suggested(ids, in: d.doc) == .stack)
            try AutoBlend.blend(ids, options: .init(method: .stack, seamlessTones: tones), in: &d.doc, renderer: d.renderer)
            let shown = ids.map { d.pixels([$0]).v }
            var right = 0, all = 0
            for y in 0..<420 { for x in 0..<660 where abs(x - 220) > 8 && abs(x - 440) > 8 {
                all += 1
                if shown[x / 220][(y * 660 + x) * 4 + 3] > 0.95, (0..<3).allSatisfy({ $0 <= x / 220 || shown[$0][(y * 660 + x) * 4 + 3] < 0.05 }) { right += 1 }
            } }
            #expect(Double(right) / Double(all) > 0.985, "\(Double(right) / Double(all))")
            let p = d.pixels().v
            var e: Double = 0
            for k in 0..<(660 * 420) { #expect(p[k * 4 + 3] > 0.996); for c in 0..<3 { e += Double(abs(p[k * 4 + c] - t[k * 4 + c])) } }
            #expect(e / Double(660 * 420 * 3) < 0.6 / 255, "\(e / Double(660 * 420 * 3) * 255)")
        }
    }

    @Test func masksAlreadyThereStillHide() throws {
        let s = AlignScene(seed: 34)
        var (d, ids) = try Self.row(s, space: .grayGamma22)
        // the middle picture's top quarter is masked off
        d.doc.update(ids[1]) { $0.mask = LayerMask(Mask(base: 1, items: [MaskItem(.subtract, .path(VectorPath.rectangle(CGRect(x: 0, y: 0, width: 1, height: 0.25))))])) }
        try AutoBlend.blend(ids, options: .init(method: .panorama, seamlessTones: false), in: &d.doc, renderer: d.renderer)
        let q = d.pixels([ids[1]]).v
        #expect(q[(50 * 1200 + 600) * 4 + 3] < 0.01 && q[(200 * 1200 + 600) * 4 + 3] > 0.99)
        // where only the middle one had something there is nothing now; its neighbours fill in up to their edges
        let p = d.pixels().v
        #expect(p[(50 * 1200 + 490) * 4 + 3] > 0.99 && p[(50 * 1200 + 710) * 4 + 3] > 0.99 && p[(50 * 1200 + 600) * 4 + 3] < 0.01)
    }

    @Test func alignedPanoramaFramesBlendWithoutAGap() throws {
        let (pics, _, _) = AutoAlignTests.frames(AlignScene(seed: 35), [-20, 0, 20])
        for way in [AutoAlign.Projection.cylindrical, .perspective] {
            var d = try AlignDoc(420, 560)
            let ids = try pics.enumerated().map { try d.add($1, "frame \($0 + 1)") }
            try AutoAlign.align(ids, projection: way, in: &d.doc, renderer: d.renderer)
            let whole = d.pixels().v
            let r = try AutoBlend.blend(ids, options: .init(method: .panorama, seamlessTones: true, fill: way == .cylindrical), in: &d.doc, renderer: d.renderer)
            let W = d.doc.canvas.width
            let p = d.pixels(Set(ids)).v
            var gaps = 0
            for k in stride(from: 3, to: whole.count, by: 4) where whole[k] > 0.999 && p[k] < 0.99 { gaps += 1 }
            #expect(gaps < 12, "\(way): \(gaps) px")
            guard way == .cylindrical else { continue }                             // the fill is slow in a debug build
            let top = try #require(r.filled)
            // and the merged layer on top has no transparent areas
            #expect(d.doc.layers.last?.id == top && d.doc.layers.last?.name == "frame 3 (merged)")
            let f = d.pixels([top]).v
            #expect(stride(from: 3, to: f.count, by: 4).allSatisfy { f[$0] > 0.996 })
            let mid = (d.doc.canvas.height / 2 * W + W / 2) * 4
            #expect(abs(f[mid] - p[mid]) < 0.01)
            #expect(r.selection != nil)
        }
    }

    @Test func whatCantBeBlendedSaysWhy() throws {
        var (d, ids) = try Self.row(AlignScene())
        #expect(AutoBlend.suggested(ids, in: d.doc) == .panorama)
        #expect(AutoBlend.refusal([ids[0]], in: d.doc)?.contains("two or more") == true)
        d.doc.layers[0].isBackground = true
        #expect(AutoBlend.refusal(ids, in: d.doc)?.contains("Background") == true)
        d.doc.layers[0].isBackground = false; d.doc.layers[1].locks.all = true
        #expect(AutoBlend.refusal(ids, in: d.doc)?.contains("locked") == true)
    }
}
