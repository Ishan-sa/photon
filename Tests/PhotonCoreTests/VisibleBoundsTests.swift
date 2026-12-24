import CoreGraphics
import Foundation
import Testing
@testable import PhotonCore

/// A pixel layer is measured by its pixels, not by the canvas-sized sheet they're on.
struct VisibleBoundsTests {
    private func paint(_ rects: [CGRect], w: Int = 400, h: Int = 200, at t: LayerTransform = LayerTransform(x: 200, y: 100), name: String = "P") -> DocLayer {
        var p = PaintContent(width: w, height: h, transform: t)
        for r in rects {
            p.items.append(.fill(PaintFill(color: RGB(1, 0, 0), area: DocumentSelection.rect(r, canvas: CGSize(width: w, height: h)))))
        }
        return DocLayer(.paint(p), name: name)
    }
    private func near(_ a: CGRect?, _ b: CGRect, _ e: CGFloat = 1.01) -> Bool {
        guard let a else { return false }
        return abs(a.minX - b.minX) <= e && abs(a.minY - b.minY) <= e && abs(a.maxX - b.maxX) <= e && abs(a.maxY - b.maxY) <= e
    }
    private func renderer() -> DocumentRenderer { DocumentRenderer(package: DocumentPackage(directory: FileManager.default.temporaryDirectory.appendingPathComponent("vb-\(UUID().uuidString).photon"))) }

    @Test func aPixelLayersBoxHugsItsPixels() throws {
        let r = renderer(), l = paint([CGRect(x: 60, y: 30, width: 50, height: 20), CGRect(x: 90, y: 40, width: 40, height: 60)])
        var d = PhotonDocument(canvas: DocCanvas(width: 400, height: 200), layers: [l])
        #expect(near(r.visibleBounds(of: l, in: d), CGRect(x: 60, y: 30, width: 70, height: 70)))
        #expect(d.bounds(of: l) == CGRect(x: 0, y: 0, width: 400, height: 200))
        // moved, scaled and turned, it's the same pixels
        d.transformLayers([l.id], by: CGAffineTransform(translationX: 25, y: -10))
        #expect(near(r.visibleBounds(of: d.layers[0], in: d), CGRect(x: 85, y: 20, width: 70, height: 70)))
        d.transformLayers([l.id], by: CGAffineTransform(scaleX: 2, y: 2))
        #expect(near(r.visibleBounds(of: d.layers[0], in: d), CGRect(x: 170, y: 40, width: 140, height: 140), 2.01))
        d.transformLayers([l.id], by: CGAffineTransform(rotationAngle: .pi / 2))
        let b = try #require(r.transformBox(of: d.layers[0], in: d))
        #expect(abs(b.rotation - 90) < 0.01 && abs(abs(b.width) - 140) <= 2.01)
        #expect(near(r.visibleBounds(of: d.layers[0], in: d), CGRect(x: -180, y: 170, width: 140, height: 140), 2.01))
    }

    /// What the Align menu asks agrees with the measured bounds, and draws nothing.
    @Test func whetherALayerCanHaveBounds() {
        let r = renderer(), full = paint([CGRect(x: 60, y: 30, width: 50, height: 20)]), empty = paint([])
        let layers = [full, empty, DocLayer(.group(GroupContent(children: [empty])), name: "Empty"), DocLayer(.group(GroupContent(children: [empty, full])), name: "Group"),
                      DocLayer(.adjustment(.brightnessContrast(BrightnessContrast())), name: "A")]
        let d = PhotonDocument(canvas: DocCanvas(width: 400, height: 200), layers: layers)
        #expect(layers.map { DocumentRenderer.mayHaveBounds($0, in: d) } == [true, false, false, true, false])
        for l in layers { #expect(DocumentRenderer.mayHaveBounds(l, in: d) == (r.visibleBounds(of: l, in: d) != nil), "\(l.name)") }
    }

    @Test func aPartsBoxFollowsScaleTurnAndFlip() {
        let size = CGSize(width: 400, height: 200), part = CGRect(x: 300, y: 50, width: 40, height: 20)
        var t = LayerTransform(x: 200, y: 100)
        #expect(TransformBox(layer: t, content: size, part: part) == TransformBox(rect: part))
        #expect(TransformBox(layer: t, content: size, part: CGRect(origin: .zero, size: size)) == TransformBox(layer: t, content: size))
        t.scaleX = -2
        let b = TransformBox(layer: t, content: size, part: part)
        #expect(abs(b.center.x - (200 - 240)) < 1e-9 && b.width == -80 && b.height == 20)
    }

    @Test func anEmptyLayerHasNoBoxAndAGroupGoesByWhatsInIt() {
        let r = renderer(), a = paint([CGRect(x: 10, y: 10, width: 20, height: 20)]), e = paint([], name: "Empty")
        let g = DocLayer(.group(GroupContent(children: [a, e])), name: "Group")
        let d = PhotonDocument(canvas: DocCanvas(width: 400, height: 200), layers: [g, e])
        #expect(r.visibleBounds(of: e, in: d) == nil && r.transformBox(of: e, in: d) == nil)
        #expect(near(r.visibleBounds(of: g, in: d), CGRect(x: 10, y: 10, width: 20, height: 20)))
        let boxes = d.smartGuideBoxes { r.visibleBounds(of: $0, in: d) }
        #expect(boxes.count == 1 && near(boxes.first, CGRect(x: 10, y: 10, width: 20, height: 20)))
    }

    @Test func clickingAnEmptyPartGoesThroughToWhatsUnder() {
        let r = renderer(), low = paint([CGRect(x: 0, y: 0, width: 400, height: 200)], name: "Low"), high = paint([CGRect(x: 100, y: 50, width: 40, height: 40)], name: "High")
        let d = PhotonDocument(canvas: DocCanvas(width: 400, height: 200), layers: [low, high])
        func hit(_ x: Double, _ y: Double) -> UUID? { d.hitTest(CGPoint(x: x, y: y)) { r.isVisible($0, at: $1, in: d) } }
        #expect(hit(120, 70) == high.id)
        #expect(hit(20, 20) == low.id && hit(120, 120) == low.id)
        #expect(d.hitTestAll(CGPoint(x: 120, y: 70)) { r.isVisible($0, at: $1, in: d) } == [high.id, low.id])
        #expect(d.hitTestAll(CGPoint(x: 20, y: 20)) { r.isVisible($0, at: $1, in: d) } == [low.id])
    }

    @Test func boxesAreRememberedUntilThePixelsChange() {
        let r = renderer()
        var l = paint([CGRect(x: 60, y: 30, width: 50, height: 20)])
        let d = PhotonDocument(canvas: DocCanvas(width: 400, height: 200), layers: [l])
        #expect(near(r.visibleContent(of: l, in: d), CGRect(x: 60, y: 30, width: 50, height: 20)))
        #expect(near(r.visibleContent(of: l, in: d), CGRect(x: 60, y: 30, width: 50, height: 20)))
        guard case .paint(var p) = l.content, case .paint(let more) = paint([CGRect(x: 200, y: 100, width: 50, height: 20)]).content else { return }
        p.items += more.items
        l.content = .paint(p)
        #expect(near(r.visibleContent(of: l, in: d), CGRect(x: 60, y: 30, width: 190, height: 90)))
    }

    // MARK: Warp and Straighten Layer

    private func alpha(_ d: PhotonDocument, _ r: DocumentRenderer) -> [UInt8] {
        let w = d.canvas.width, h = d.canvas.height
        guard let cg = r.cgImage(r.render(d, scale: 1), format: d.canvas.pixelFormat) else { return [] }
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let c = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        return px
    }
    private func difference(_ a: [UInt8], _ b: [UInt8]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return 255 }
        return zip(a, b).reduce(0.0) { $0 + abs(Double($1.0) - Double($1.1)) } / Double(a.count)
    }

    @Test func trimmingKeepsTheLookMasksAndPlace() throws {
        let r = renderer(), part = CGRect(x: 60, y: 30, width: 80, height: 60)
        let canvas = CGSize(width: 400, height: 200)
        for (i, t) in [LayerTransform(x: 200, y: 100), LayerTransform(x: 180, y: 110, scaleX: -1.5, scaleY: 1.2, rotation: 20),
                       LayerTransform(x: 200, y: 100, distortion: [0, 0, -40, 20, 0, 0, 30, -10])].enumerated() {
            for masked in [false, true] {
                var l = paint([part], at: t)
                if masked {
                    l.mask = LayerMask(DocumentSelection.rect(CGRect(x: 80, y: 0, width: 400, height: 200), canvas: canvas))
                    var v = VectorMask(path: .rectangle(CGRect(x: 0, y: 0, width: 400, height: 70)))
                    v.linked = true
                    l.vectorMask = v
                }
                let before = PhotonDocument(canvas: DocCanvas(width: 400, height: 200), layers: [l])
                let cut = try #require(try r.trimmed(l, in: before))
                guard case .paint(let p) = cut.content else { Issue.record("not paint"); return }
                #expect(abs(p.width - 80) <= 2 && abs(p.height - 60) <= 2, "\(p.width)x\(p.height)")
                var after = before
                after.layers = [cut]
                let a = alpha(before, r), b = alpha(after, r)
                #expect(a.contains { $0 > 200 })
                #expect(difference(a, b) < 0.6, "placement \(i), masked \(masked): \(difference(a, b))")
            }
        }
    }

    @Test func thereIsNothingToTrimOnAFullOrEmptyLayer() throws {
        let r = renderer(), d = PhotonDocument(canvas: DocCanvas(width: 400, height: 200))
        #expect(try r.trimmed(paint([]), in: d) == nil)
        #expect(try r.trimmed(paint([CGRect(x: 0, y: 0, width: 400, height: 200)]), in: d) == nil)
        var l = paint([CGRect(x: 60, y: 30, width: 50, height: 20)])
        l.mask = LayerMask(Mask(base: 0, items: [MaskItem(.add, .subject)]))
        #expect(try r.trimmed(l, in: d) == nil)
        l.mask = nil
        l.content.setWarp(LayerWarp(style: .arc))
        #expect(try r.trimmed(l, in: d) == nil)
    }

    @Test func straightenLayerTurnsAboutThePixels() throws {
        let r = renderer(), l = paint([CGRect(x: 300, y: 140, width: 60, height: 20)])
        var d = PhotonDocument(canvas: DocCanvas(width: 400, height: 200), layers: [l])
        #expect(DocumentOps.turnLayers([l.id], degrees: 30, renderer: r, in: &d) == [l.id])
        let b = try #require(r.visibleBounds(of: d.layers[0], in: d))
        #expect(abs(b.midX - 330) < 1.5 && abs(b.midY - 150) < 1.5, "\(b)")
    }
}
