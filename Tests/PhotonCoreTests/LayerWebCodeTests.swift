import AppKit
import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// Layer ▸ Copy CSS and Copy SVG, New Layer Based Slice and Mask All Objects.
struct LayerWebCodeTests {
    let kit: PixelAdjustTests
    init() throws { kit = try PixelAdjustTests() }
    var renderer: DocumentRenderer { kit.renderer }

    func doc(_ layers: [DocLayer], _ w: Int = 200, _ h: Int = 120) -> PhotonDocument {
        PhotonDocument(canvas: DocCanvas(width: w, height: h, ppi: 72), layers: layers)
    }
    func shape(_ r: CGRect, _ fill: FillContent.Kind? = .solid(RGB(0.2, 0.4, 0.8)), stroke: ShapeStroke? = nil, ellipse: Bool = false, rotation: Double = 0, name: String = "Shape") -> DocLayer {
        let box = CGRect(origin: .zero, size: r.size)
        var s = ShapeContent(path: ellipse ? .ellipse(in: box) : .rectangle(box), fill: fill.map { FillContent($0) }, transform: LayerTransform(x: r.midX, y: r.midY))
        s.stroke = stroke
        s.transform.rotation = rotation
        return DocLayer(.shape(s), name: name)
    }
    func gradient(_ style: GradientStyle, angle: Double = 0, scale: Double = 100, reverse: Bool = false) -> FillContent.Kind {
        var g = GradientFill()
        g.stops = [GradientStop(0, RGB(0.9, 0.1, 0.1)), GradientStop(1, RGB(0.1, 0.2, 0.9))]
        g.style = style; g.angle = angle; g.scale = scale; g.reverse = reverse
        return .gradient(g)
    }

    /// The mean difference (0…255) between the layers as Photon draws them and as macOS draws their
    /// SVG, over the SVG's own box on white.
    func difference(_ d: PhotonDocument, _ ids: [UUID]? = nil) throws -> Double {
        let ids = ids ?? d.layers.map(\.id)
        let svg = try #require(LayerWebCode.svg(ids, in: d, renderer: renderer))
        let img = try #require(NSImage(data: Data(svg.utf8)), "macOS can't read it: \(svg.prefix(400))")
        let n = svg.components(separatedBy: "viewBox=\"")[1].prefix { $0 != "\"" }.split(separator: " ").compactMap { Double($0) }
        let box = CGRect(x: n[0], y: n[1], width: n[2], height: n[3]), w = d.canvas.width, h = d.canvas.height
        func picture(_ draw: (CGContext) -> Void) -> [UInt8] {
            let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            c.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: w, height: h))
            draw(c)
            return Array(UnsafeBufferPointer(start: c.data!.assumingMemoryBound(to: UInt8.self), count: w * h * 4))
        }
        let place = CGRect(x: box.minX, y: CGFloat(h) - box.maxY, width: box.width, height: box.height)
        let theirs = picture { c in
            NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
            img.draw(in: place); NSGraphicsContext.restoreGraphicsState()
        }
        let mine = try #require(renderer.cgImage(renderer.render(d, layers: Set(ids), scale: 1), colorSpace: .sRGB))
        let ours = picture { $0.draw(mine, in: CGRect(x: 0, y: 0, width: w, height: h)) }
        var sum = 0
        for i in ours.indices { sum += abs(Int(ours[i]) - Int(theirs[i])) }
        return Double(sum) / Double(ours.count)
    }

    // MARK: SVG

    @Test func shapesLookTheSameAsSVG() throws {
        let r = CGRect(x: 30, y: 20, width: 120, height: 70)
        #expect(try difference(doc([shape(r)])) < 0.5)
        #expect(try difference(doc([shape(r, ellipse: true, rotation: 25)])) < 0.7)
        for style in [GradientStyle.linear, .reflected, .radial] {
            for angle in [0.0, 90, 35] {
                let v = try difference(doc([shape(r, gradient(style, angle: angle, scale: 80, reverse: angle == 35))]))
                #expect(v < 2.5, "\(style) \(angle)")          // macOS's reader mixes colours its own way; browsers as Photon does
            }
        }
        for a in [StrokeAlignment.inside, .center, .outside] {
            var st = ShapeStroke(); st.color = RGB(0.9, 0.5, 0); st.width = 8; st.alignment = a
            let v = try difference(doc([shape(r, stroke: st)]))
            #expect(v < 1, "\(a)")
        }
    }

    @Test func whatSVGCannotSayGoesInAsAPicture() throws {
        let r = CGRect(x: 30, y: 20, width: 120, height: 70)
        var glow = shape(r); var g = StyleGlow(); g.size = 6; glow.styles = [.outerGlow(g)]
        for l in [shape(r, gradient(.angle)), shape(r, gradient(.diamond)), glow] {
            let d = doc([l]), svg = try #require(LayerWebCode.svg([l.id], in: d, renderer: renderer))
            #expect(svg.contains("data:image/png;base64,") && !svg.contains("<path"))
            #expect(try difference(d) < 1)
        }
    }

    @Test func typeStaysText() throws {
        var run = TextRun("Sold & <new>"); run.font = "Helvetica-Bold"; run.size = 24; run.color = RGB(0.1, 0.5, 0.2)
        let l = DocLayer(.text(TextContent(runs: [run], transform: LayerTransform(x: 100, y: 60))), name: "Say \"hi\"")
        let d = doc([l]), svg = try #require(LayerWebCode.svg([l.id], in: d, renderer: renderer))
        #expect(svg.contains("Sold &amp; &lt;new&gt;</tspan>") && svg.contains("font-weight=\"700\"") && svg.contains("id=\"Say_&quot;hi&quot;\""))
        _ = try difference(d)                       // macOS's reader leaves such text out; a browser draws it
    }

    @Test func typeInItsOwnShapeBecomesOutlines() throws {
        var a = TextRun("Wide "), b = TextRun("open"); a.horizontalScale = 140
        for i in [0, 1] { var r = i == 0 ? a : b; r.font = "Helvetica"; r.size = 26; r.color = RGB(0.7, 0.1, 0.3); if i == 0 { a = r } else { b = r } }
        var t = TextContent(runs: [a, b], transform: LayerTransform(x: 100, y: 60)); t.transform.rotation = -12
        let l = DocLayer(.text(t), name: "Outlines"), d = doc([l])
        let svg = try #require(LayerWebCode.svg([l.id], in: d, renderer: renderer))
        #expect(svg.contains("<path") && !svg.contains("<text"))
        #expect(try difference(d) < 1.5)
    }

    @Test func aPlainDropShadowIsAFilter() throws {
        var l = shape(CGRect(x: 40, y: 25, width: 90, height: 50), name: "Shadow")
        var sh = StyleShadow(); sh.useGlobalLight = false; sh.angle = 120; sh.distance = 8; sh.size = 10; sh.spread = 0; sh.opacity = 0.6; sh.blend = .normal
        l.styles = [.dropShadow(sh)]
        let d = doc([l]), svg = try #require(LayerWebCode.svg([l.id], in: d, renderer: renderer))
        #expect(svg.contains("<feDropShadow dx=\"4\" dy=\"6.928\" stdDeviation=\"5\"") && !svg.contains("<image"))
        _ = try difference(d)                       // macOS's reader has no feDropShadow
    }

    @Test func groupsAndHiddenLayers() throws {
        var hidden = shape(CGRect(x: 0, y: 0, width: 20, height: 20), name: "Off"); hidden.visible = false
        var g = DocLayer(.group(GroupContent(children: [shape(CGRect(x: 40, y: 40, width: 30, height: 30), name: "In"), hidden])), name: "Set")
        g.opacity = 0.5
        let d = doc([shape(CGRect(x: 100, y: 10, width: 30, height: 30), name: "Other"), g])
        let svg = try #require(LayerWebCode.svg([g.id], in: d, renderer: renderer))
        #expect(svg.contains("<g id=\"Set\" opacity=\"0.5\"") && svg.contains("id=\"In\"") && !svg.contains("Off") && !svg.contains("Other"))
        #expect(svg.contains("viewBox=\"40 40 30 30\""))
        #expect(LayerWebCode.svg([hidden.id], in: d, renderer: renderer) == nil)
    }

    // MARK: CSS

    @Test func cssOfAShape() throws {
        var l = shape(CGRect(x: 30, y: 20, width: 120, height: 70), name: "Button 1")
        guard case .shape(var s) = l.content else { return }
        s.live = .rectangle(width: 120, height: 70, radii: [6, 6, 6, 6]); l.content = .shape(s)
        l.opacity = 0.8; l.blend = .multiply
        var sh = StyleShadow(); sh.useGlobalLight = false; sh.angle = 90; sh.distance = 5; sh.size = 10; sh.spread = 0; sh.opacity = 0.5; sh.color = .black
        l.styles = [.dropShadow(sh)]
        let css = LayerWebCode.css([l.id], in: doc([l]), renderer: renderer)
        for part in [".Button_1 {", "border-radius: 6px;", "background-color: rgb(51, 102, 204);", "opacity: 0.8;", "mix-blend-mode: multiply;",
                     "box-shadow: 0px 5px 10px 0px rgba(0, 0, 0, 0.5);", "left: 30px;", "top: 20px;", "width: 120px;", "height: 70px;", "z-index: 1;"] {
            #expect(css.contains(part), "\(part) in\n\(css)")
        }
    }

    @Test func cssGradientsTurnTheOtherWay() {
        guard case .gradient(let up) = gradient(.linear, angle: 90), case .gradient(let across) = gradient(.linear) else { return }
        #expect(LayerWebCode.cssGradient(up) == "linear-gradient(0deg, rgb(230, 26, 26) 0%, rgb(26, 51, 230) 100%)")
        #expect(LayerWebCode.cssGradient(across).hasPrefix("linear-gradient(90deg"))
    }

    @Test func rulesAreTopmostFirstWithNamesOfTheirOwn() {
        let a = shape(CGRect(x: 0, y: 0, width: 10, height: 10), name: "2nd"), b = shape(CGRect(x: 20, y: 0, width: 10, height: 10), name: "2nd")
        let css = LayerWebCode.css([a.id, b.id], in: doc([a, b]), renderer: renderer)
        #expect(css.contains("._2nd {") && css.contains("._2nd_2 {"))
        #expect(css.range(of: "left: 20px")!.lowerBound < css.range(of: "left: 0px")!.lowerBound)
    }

    // MARK: Layer-based slices

    @Test func aLayerSliceCoversTheEffectsAndFollows() throws {
        var l = shape(CGRect(x: 50, y: 40, width: 40, height: 30))
        var sh = StyleShadow(); sh.useGlobalLight = false; sh.angle = 180; sh.distance = 10; sh.size = 4
        l.styles = [.dropShadow(sh)]                                   // light from the left: the shadow falls to the right
        var d = doc([l])
        let id = try #require(SliceOps.addLayerSlices([l.id], in: &d, renderer: renderer).first)
        #expect(SliceOps.addLayerSlices([l.id], in: &d, renderer: renderer) == [id] && d.slices.count == 1)
        let r = d.slices[0].rect
        #expect(abs(r.minX - 50) <= 1 && abs(r.maxX - 104) <= 1 && abs(r.minY - 36) <= 1 && abs(r.maxY - 74) <= 1, "\(r)")

        d.update(l.id) { $0.content.transform?.x += 30; $0.styles = [] }
        SliceOps.follow(&d, renderer: renderer)
        #expect(d.slices[0].rect == CGRect(x: 80, y: 40, width: 40, height: 30))
        d.update(l.id) { $0.content.transform?.x += 100 }                // over the canvas's edge
        SliceOps.follow(&d, renderer: renderer)
        #expect(d.slices[0].rect == CGRect(x: 180, y: 40, width: 20, height: 30))

        var kept = d
        SliceOps.promote(layerSlices: [id], in: &kept)
        #expect(SliceOps.free([id], in: kept) && !SliceOps.free([id], in: d))
        kept.layers = []; d.layers = []
        SliceOps.follow(&kept, renderer: renderer); SliceOps.follow(&d, renderer: renderer)
        #expect(kept.slices.count == 1 && d.slices.isEmpty)
    }

    @Test func layerSlicesInPSD() throws {
        let a = shape(CGRect(x: 10, y: 10, width: 40, height: 30), name: "A"), b = shape(CGRect(x: 100, y: 50, width: 40, height: 30), name: "B")
        var d = doc([a, DocLayer(.group(GroupContent(children: [b])), name: "G")])
        SliceOps.addLayerSlices([b.id], in: &d, renderer: renderer)
        d.slices.append(DocSlice(rect: CGRect(x: 0, y: 90, width: 20, height: 20)))
        let url = kit.package.directory.appendingPathComponent("s.psd")
        try PSDExport.write(d, renderer: renderer, to: url)
        let back = try PSDImport.read(url, into: kit.package).document
        #expect(back.slices.map(\.rect) == d.slices.map(\.rect))
        #expect(back.slices[0].layer.flatMap { back.layer($0) }?.name == "B" && back.slices[1].layer == nil)
        let old = try JSONDecoder().decode(DocSlice.self, from: Data(#"{"x":1,"y":2,"width":3,"height":4}"#.utf8))
        #expect(old.layer == nil)
    }

    // MARK: Mask All Objects

    @Test func specksAndRepeatsAreLeftOut() {
        func plane(_ r: ClosedRange<Int>) -> MaskPlane { MaskPlane(w: 100, h: 50, v: (0..<5000).map { r.contains($0) ? 1 : 0 }) }
        let out = ObjectMasks.separate([plane(0...0), plane(100...400), plane(1000...3000), plane(105...400)])
        #expect(out.map { $0.v.filter { $0 > 0.5 }.count } == [2001, 301])
    }

    @Test func groupsGoAboveTheLayerAndItsClippingMasks() {
        let a = shape(CGRect(x: 0, y: 0, width: 10, height: 10), name: "Photo"); var c = shape(CGRect(x: 0, y: 0, width: 10, height: 10), name: "Clip"); c.clipped = true
        var d = doc([a, c, shape(CGRect(x: 0, y: 0, width: 5, height: 5), name: "Top")])
        ObjectMasks.insert((1...2).map { DocLayer(.group(GroupContent()), name: "Object \($0)") }, above: a.id, in: &d)
        #expect(d.layers.map(\.name) == ["Photo", "Clip", "Object 2", "Object 1", "Top"])
        let pixels = DocLayer(.paint(PaintContent(width: 10, height: 10, transform: LayerTransform(x: 5, y: 5))))
        #expect(ObjectMasks.canRun(pixels) && !ObjectMasks.canRun(a) && !ObjectMasks.canRun(d.layers[2]))      // a picture, not a shape or an empty group
    }
}
