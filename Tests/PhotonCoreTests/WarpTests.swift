import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// Free Transform ▸ Warp and Warp Text: the patch maths, presets, placement, rendering and masks.
struct WarpTests {
    func close(_ a: CGPoint, _ b: CGPoint, _ tol: CGFloat = 1e-9) -> Bool { abs(a.x - b.x) <= tol && abs(a.y - b.y) <= tol }

    let sizes = [CGSize(width: 300, height: 100), CGSize(width: 100, height: 100), CGSize(width: 80, height: 240)]

    // MARK: Patch maths

    @Test func everyPresetAtBendZeroIsTheIdentity() {
        for style in WarpStyle.presets {
            for vertical in [false, true] {
                let w = LayerWarp(style: style, bend: 0, vertical: vertical)
                #expect(w.isIdentity)
                for s in sizes { #expect(w.patch(content: s).isIdentity(1e-9), "\(style) \(vertical) \(s)") }
            }
        }
        #expect(LayerWarp(style: .custom).isIdentity)
        #expect(LayerTransform(x: 0, y: 0, warp: LayerWarp(style: .arc, bend: 0)).isWarped == false)
    }

    @Test func cornersMapExactlyToTheShapesCorners() {
        for style in WarpStyle.presets {
            for vertical in [false, true] {
                let w = LayerWarp(style: style, bend: 65, horizontalDistortion: 20, verticalDistortion: -30, vertical: vertical)
                for s in sizes {
                    let k = Double(s.height / s.width)
                    let W = w.patch(content: s)
                    // the shape itself, as the preset defines it (bend, then the taper)
                    let taper = WarpPresets.taper(h: 0.2, v: -0.3)!
                    for (u, v) in [(0.0, 0.0), (1.0, 0.0), (1.0, 1.0), (0.0, 1.0)] {
                        let kk = vertical ? 1 / k : k
                        let q = vertical ? WarpPresets.bend(style, 0.65, x: v, y: u * kk, k: kk) : WarpPresets.bend(style, 0.65, x: u, y: v * kk, k: kk)
                        let n = vertical ? CGPoint(x: q.y / kk, y: q.x) : CGPoint(x: q.x, y: q.y / kk)
                        let want = taper.map(n)!
                        #expect(close(W.point(u, v), want, 1e-12), "\(style) \(vertical) corner \(u),\(v)")
                    }
                }
            }
        }
    }

    @Test func aBentPresetMovesTheMiddle() {
        // Arc at +50 %: the middle of the top edge rises above the corners' line
        let W = LayerWarp(style: .arc, bend: 50).patch(content: CGSize(width: 300, height: 100))
        #expect(W.point(0.5, 0).y < W.point(0, 0).y - 0.05)
        // and the mirror image at −50 %
        let M = LayerWarp(style: .arc, bend: -50).patch(content: CGSize(width: 300, height: 100))
        #expect(M.point(0.5, 1).y > M.point(0, 1).y + 0.05)
        // each preset at 50 % actually bends something
        for style in WarpStyle.presets {
            #expect(!LayerWarp(style: style, bend: 50).patch(content: CGSize(width: 200, height: 100)).isIdentity(1e-3), "\(style)")
        }
    }

    @Test func inverseMappingRoundTrips() throws {
        let uvs = [(0.1, 0.2), (0.5, 0.5), (0.9, 0.7), (0.0, 1.0), (0.33, 0.95), (1.0, 0.0)]
        for style in WarpStyle.presets {
            for bend in [-60.0, 35.0, 80.0] {
                let W = LayerWarp(style: style, bend: bend).patch(content: CGSize(width: 240, height: 120))
                for (u, v) in uvs {
                    let p = W.point(u, v)
                    let back = try #require(W.inverse(p), "\(style) \(bend) \(u),\(v)")
                    // folded presets may find another (u, v) that lands on the same spot
                    #expect(close(W.point(Double(back.x), Double(back.y)), p, 1e-8), "\(style) \(bend)")
                    if !(style == .twist && abs(bend) > 50) { #expect(close(back, CGPoint(x: u, y: v), 1e-6), "\(style) \(bend) \(u),\(v)") }
                }
            }
        }
    }

    @Test func theLayersMapsRoundTripThroughWarpAndDistortion() throws {
        let size = CGSize(width: 200, height: 100)
        var t = LayerTransform(x: 300, y: 200, scaleX: 1.5, scaleY: 0.8, rotation: 20, warp: LayerWarp(style: .flag, bend: 40))
        t = try #require(t.settingCorners(t.corners(content: size).enumerated().map { i, p in i == 2 ? CGPoint(x: p.x + 30, y: p.y + 10) : p }, content: size))
        #expect(t.isDistorted && t.isWarped)
        for p in [CGPoint(x: 10, y: 10), CGPoint(x: 100, y: 50), CGPoint(x: 190, y: 90)] {
            let c = t.toCanvas(p, content: size)
            let back = try #require(t.toContent(c, content: size))
            #expect(close(back, p, 1e-6))
        }
        // the corners land where the patch's corners say (a flag keeps its corners), then the placement
        for (i, q) in t.corners(content: size).enumerated() {
            let p = [CGPoint.zero, CGPoint(x: 200, y: 0), CGPoint(x: 200, y: 100), CGPoint(x: 0, y: 100)][i]
            #expect(close(t.toCanvas(p, content: size), t.toCanvas(t.warped(p, content: size), content: size, warp: false), 1e-9))
            _ = q
        }
    }

    @Test func movingScalingAndRotatingCarryTheWarp() {
        let w = LayerWarp(style: .bulge, bend: 30)
        let t = LayerTransform(x: 100, y: 100, warp: w)
        #expect(t.applying(CGAffineTransform(translationX: 10, y: 5)).warp == w)
        #expect(t.applying(CGAffineTransform(rotationAngle: 0.3).scaledBy(x: 2, y: 2)).warp == w)
        #expect(t.applying(Matrix3(CGAffineTransform(a: 1, b: 0, c: 0.2, d: 1.5, tx: 0, ty: 0)), content: CGSize(width: 50, height: 40)).warp == w)
    }

    @Test func draggingTheSurfaceMovesThatSpotExactly() {
        let W = WarpPatch.identity
        let d = CGPoint(x: 0.1, y: -0.05)
        for (u, v) in [(0.3, 0.6), (0.5, 0.5), (0.1, 0.9)] {
            let b = W.bending(at: u, v, by: d)
            let before = W.point(u, v), after = b.point(u, v)
            #expect(close(after, CGPoint(x: before.x + d.x, y: before.y + d.y), 1e-12))
        }
        // a corner carries its two handles
        let m = W.moving(point: 15, by: CGPoint(x: 0.2, y: 0.1))
        #expect(close(m.p[15], CGPoint(x: 1.2, y: 1.1)) && close(m.p[14], CGPoint(x: 2.0 / 3 + 0.2, y: 1.1)) && close(m.p[11], CGPoint(x: 1.2, y: 2.0 / 3 + 0.1)))
        #expect(close(m.p[10], W.p[10]))
        #expect(close(m.point(1, 1), CGPoint(x: 1.2, y: 1.1)))
    }

    @Test func warpIsOptionalAndRoundTripsInTheFile() throws {
        let old = #"{"x": 10, "y": 20, "scaleX": 1, "scaleY": 1, "rotation": 0}"#
        let t = try JSONDecoder().decode(LayerTransform.self, from: Data(old.utf8))
        #expect(t.warp == nil && !t.isWarped)
        var w = LayerTransform(x: 1, y: 2, warp: LayerWarp(style: .arcLower, bend: -25, horizontalDistortion: 10, vertical: true))
        var back = try JSONDecoder().decode(LayerTransform.self, from: JSONEncoder().encode(w))
        #expect(back == w)
        w.warp = LayerWarp(custom: WarpPatch.identity.moving(point: 5, by: CGPoint(x: 0.1, y: 0)))
        back = try JSONDecoder().decode(LayerTransform.self, from: JSONEncoder().encode(w))
        #expect(back == w && back.isWarped)
        // a broken warp is ignored rather than failing the file
        let bad = #"{"x": 1, "y": 2, "warp": {"style": "custom", "points": [1, 2]}}"#
        let b = try JSONDecoder().decode(LayerTransform.self, from: Data(bad.utf8))
        #expect(!b.isWarped)
        #expect(WarpStyle.named("arc lower") == .arcLower && WarpStyle.named("Fish Eye") == .fisheye && WarpStyle.arcLower.cliName == "arc-lower")
    }

    @Test func boundsAndHitTestingFollowTheWarp() {
        let size = CGSize(width: 200, height: 100)
        let t = LayerTransform(x: 200, y: 200, warp: LayerWarp(style: .arcUpper, bend: 100))
        let l = DocLayer(.image(ImageContent(assetID: "a.jpg", pixelWidth: 200, pixelHeight: 100, transform: t)))
        let doc = PhotonDocument(canvas: DocCanvas(width: 400, height: 400), layers: [l])
        let b = doc.bounds(of: l)!
        #expect(b.minY < 150 - 10)                                   // the top edge bulges up
        let top = t.toCanvas(CGPoint(x: 100, y: 0), content: size)   // the top edge's middle, now higher
        #expect(doc.hitTest(CGPoint(x: top.x, y: top.y + 3)) == l.id)
        #expect(doc.hitTest(CGPoint(x: top.x, y: top.y - 3)) == nil)
    }

    // MARK: Rendering

    func renderSetup() throws -> (DocumentPackage, DocumentRenderer) {
        let p = DocumentPackage(directory: TestImages.dir().appendingPathComponent("Warp.photon", isDirectory: true))
        try p.ensureFolders()
        return (p, DocumentRenderer(package: p))
    }

    /// Alpha at canvas px (x, y), top-left origin.
    func alphas(_ img: CIImage) -> (Int, Int) -> Float {
        let p = TestImages.pixels(img)
        return { x, y in p.p[(y * p.w + x) * 4 + 3] }
    }

    /// Canvas points whose content (u, v) is clearly inside / clearly outside the content box.
    func probes(_ t: LayerTransform, _ size: CGSize, canvas: CGSize) -> (inside: [CGPoint], outside: [CGPoint]) {
        var inside: [CGPoint] = [], outside: [CGPoint] = []
        for y in stride(from: 4.0, to: Double(canvas.height) - 4, by: 9) {
            for x in stride(from: 4.0, to: Double(canvas.width) - 4, by: 9) {
                let p = CGPoint(x: x + 0.5, y: y + 0.5)
                guard let c = t.toContent(p, content: size) else { continue }
                let u = c.x / size.width, v = c.y / size.height
                let m = 0.06
                if u > m, v > m, u < 1 - m, v < 1 - m { inside.append(p) }
                if u < -m || v < -m || u > 1 + m || v > 1 + m { outside.append(p) }
            }
        }
        return (inside, outside)
    }

    @Test func aWarpedSquareFillsItsPatchAndNothingElse() throws {
        let (pkg, r) = try renderSetup()
        let id = try pkg.addAsset(image: TestImages.cgImage(100, 100) { _, _ in (255, 0, 0) }, format: .legacy)
        let size = CGSize(width: 100, height: 100)
        // custom: the bottom-right corner pulled out, an inner point pushed
        let W = WarpPatch.identity.moving(point: 15, by: CGPoint(x: 0.5, y: 0.4)).moving(point: 5, by: CGPoint(x: -0.15, y: 0.1))
        for warp in [LayerWarp(custom: W), LayerWarp(style: .arc, bend: 60), LayerWarp(style: .twist, bend: 45)] {
            let t = LayerTransform(x: 150, y: 140, rotation: 10, warp: warp)
            let doc = PhotonDocument(canvas: DocCanvas(width: 300, height: 300),
                                     layers: [DocLayer(.image(ImageContent(assetID: id, pixelWidth: 100, pixelHeight: 100, transform: t)))])
            let a = alphas(r.render(doc, scale: 1))
            let pr = probes(t, size, canvas: CGSize(width: 300, height: 300))
            #expect(pr.inside.count > 40 && pr.outside.count > 200)
            let badIn = pr.inside.filter { a(Int($0.x), Int($0.y)) < 0.98 }
            let badOut = pr.outside.filter { a(Int($0.x), Int($0.y)) > 0.02 }
            #expect(badIn.isEmpty, "\(warp.summary): \(badIn.prefix(4))")
            #expect(badOut.isEmpty, "\(warp.summary): \(badOut.prefix(4))")
        }
        // the moved corner: just inside it is red, just past it is empty
        let t = LayerTransform(x: 150, y: 140, warp: LayerWarp(custom: W))
        let doc = PhotonDocument(canvas: DocCanvas(width: 300, height: 300),
                                 layers: [DocLayer(.image(ImageContent(assetID: id, pixelWidth: 100, pixelHeight: 100, transform: t)))])
        let a = alphas(r.render(doc, scale: 1))
        let corner = t.toCanvas(CGPoint(x: 100, y: 100), content: size)   // (250, 230)
        #expect(close(corner, CGPoint(x: 250, y: 230), 1e-9))
        #expect(a(Int(corner.x) - 4, Int(corner.y) - 4) > 0.9)
        #expect(a(Int(corner.x) + 3, Int(corner.y) + 3) < 0.05)
    }

    @Test func aLinkedMaskAndVectorMaskWarpWithTheLayer() throws {
        let (pkg, r) = try renderSetup()
        let id = try pkg.addAsset(image: TestImages.cgImage(200, 100) { _, _ in (0, 0, 255) }, format: .legacy)
        let size = CGSize(width: 200, height: 100)
        let t = LayerTransform(x: 200, y: 160, warp: LayerWarp(style: .arc, bend: 70))
        var l = DocLayer(.image(ImageContent(assetID: id, pixelWidth: 200, pixelHeight: 100, transform: t)))
        l.mask = LayerMask(Mask(base: 1, items: [MaskItem(.subtract, .path(VectorPath.rectangle(CGRect(x: 0, y: 0, width: 0.5, height: 1))))]))
        var v = l
        v.mask = nil
        v.vectorMask = VectorMask(path: VectorPath.rectangle(CGRect(x: 100, y: 0, width: 100, height: 100)))
        for layer in [l, v] {
            let doc = PhotonDocument(canvas: DocCanvas(width: 400, height: 320), layers: [layer])
            let a = alphas(r.render(doc, scale: 1))
            for (u, vv, on) in [(0.2, 0.5, false), (0.1, 0.2, false), (0.8, 0.5, true), (0.9, 0.8, true), (0.7, 0.15, true)] {
                let p = t.toCanvas(CGPoint(x: u * 200, y: vv * 100), content: size)
                if on { #expect(a(Int(p.x), Int(p.y)) > 0.95, "\(u),\(vv)") } else { #expect(a(Int(p.x), Int(p.y)) < 0.05, "\(u),\(vv)") }
            }
        }
        // the mask space maps canvas ↔ the content's own (u, v) through the warp
        let space = DocumentMaskSpace(layer: l, canvas: DocCanvas(width: 400, height: 320))
        let p = t.toCanvas(CGPoint(x: 0.3 * 200, y: 0.6 * 100), content: size)
        #expect(close(space.normalised(p), CGPoint(x: 0.3, y: 0.6), 1e-6))
        #expect(close(space.canvasPoint(CGPoint(x: 0.3, y: 0.6)), p, 1e-6))
    }

    @Test func warpTextKeepsTheTextEditable() throws {
        let (_, r) = try renderSetup()
        var run = TextRun("WARPED"); run.size = 40; run.color = .black
        var text = TextContent(runs: [run], transform: LayerTransform(x: 200, y: 100))
        let plainDoc = PhotonDocument(canvas: DocCanvas(width: 400, height: 200), layers: [DocLayer(.text(text))])
        text.warp = LayerWarp(style: .arc, bend: 50)
        var layer = DocLayer(.text(text))
        #expect(layer.content.effectiveWarp?.style == .arc)
        #expect(layer.content.placement?.isWarped == true)
        #expect(layer.content.transform?.warp == nil)            // Warp Text lives on the text, not its transform
        // still text: edit it and the warp stays
        guard case .text(var edited) = layer.content else { Issue.record("not text"); return }
        edited.runs[0].text = "BENT"
        layer.content = .text(edited)
        guard case .text(let t2) = layer.content else { Issue.record("not text"); return }
        #expect(t2.plainText == "BENT" && t2.warp == LayerWarp(style: .arc, bend: 50))
        // and in the file
        let back = try JSONDecoder().decode(TextContent.self, from: JSONEncoder().encode(t2))
        #expect(back.warp == t2.warp && back.plainText == "BENT")
        // it renders bent: an arc sends the ends of the line down, so the ink spans more rows
        layer.content = .text(text)
        let warpedDoc = PhotonDocument(canvas: DocCanvas(width: 400, height: 200), layers: [DocLayer(.text(text))])
        func inkRows(_ doc: PhotonDocument) -> (Int, Int)? {
            let a = alphas(r.render(doc, scale: 1))
            let rows = (0..<200).filter { y in stride(from: 0, to: 400, by: 2).contains { a($0, y) > 0.3 } }
            return rows.isEmpty ? nil : (rows.min()!, rows.max()!)
        }
        let flat = try #require(inkRows(plainDoc))
        let bent = try #require(inkRows(warpedDoc))
        #expect(bent.1 - bent.0 > flat.1 - flat.0 + 6, "flat \(flat) bent \(bent)")
        // setWarp on a text layer writes Warp Text; nil clears it
        var c = DocLayer(.text(text)).content
        c.setWarp(LayerWarp(style: .flag, bend: 20))
        if case .text(let x) = c { #expect(x.warp?.style == .flag && x.transform.warp == nil) }
        c.setWarp(nil)
        #expect(c.effectiveWarp == nil)
    }

    @Test func warpedPathsFollowThePatch() {
        let p = VectorPath.rectangle(CGRect(x: 0, y: 0, width: 1, height: 1))
        let W = LayerWarp(style: .bulge, bend: 50).patch(content: CGSize(width: 100, height: 100))
        let q = p.mapped { W.point(Double($0.x), Double($0.y)) }
        // every anchor is on the patch's outline
        for n in q.subpaths[0].nodes { #expect(n.anchor.x >= -1e-9 && n.anchor.x <= 1 + 1e-9) }
        #expect(q.bounds.minY < -0.05 && q.bounds.maxY > 1.05)
    }
}

extension WarpTests {
    /// Where the extended polynomial folds back (fisheye, inflate…), nothing stray is drawn
    /// outside the layer's bounds, at any scale.
    @Test func noStrayPixelsAroundWarpedText() throws {
        let (_, r) = try renderSetup()
        for style in WarpStyle.presets {
            var run = TextRun("fisheye"); run.size = 40; run.color = .black
            var text = TextContent(runs: [run], transform: LayerTransform(x: 200, y: 100))
            text.warp = LayerWarp(style: style, bend: 50)
            let layer = DocLayer(.text(text))
            let doc = PhotonDocument(canvas: DocCanvas(width: 400, height: 200), layers: [layer])
            let b = try #require(doc.bounds(of: layer))
            for scale in [1.0, 0.683] {
                let p = TestImages.pixels(r.render(doc, scale: scale))
                let box = CGRect(x: b.minX * scale, y: b.minY * scale, width: b.width * scale, height: b.height * scale).insetBy(dx: -3, dy: -3)
                var stray: [CGPoint] = []
                for y in 0..<p.h {
                    for x in 0..<p.w where p.p[(y * p.w + x) * 4 + 3] > 0.02 && !box.contains(CGPoint(x: x, y: y)) {
                        stray.append(CGPoint(x: x, y: y))
                    }
                }
                #expect(stray.isEmpty, "\(style) at \(scale): \(stray.count) stray, e.g. \(stray.prefix(5)) outside \(box)")
            }
        }
    }
}
