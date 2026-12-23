import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// Smart filters in the compositor: scale, order, eyes, the filter mask, the model's codec.
/// The usual subject is a 200×200 photo layer filling a 200×200 canvas, split at x = 100.
struct SmartFilterTests {
    let package: DocumentPackage
    let renderer: DocumentRenderer

    init() throws {
        package = DocumentPackage(directory: TestImages.dir().appendingPathComponent("Filters.photon", isDirectory: true))
        try package.ensureFolders()
        renderer = DocumentRenderer(package: package)
    }

    /// A photo layer, `left` colour for x < 100 and `right` from 100 on.
    func split(_ left: (UInt8, UInt8, UInt8), _ right: (UInt8, UInt8, UInt8), size: Int = 200) throws -> DocLayer {
        let id = try package.addAsset(image: TestImages.cgImage(size, size) { x, _ in x < size / 2 ? left : right }, format: .legacy)
        return DocLayer(.image(ImageContent(assetID: id, pixelWidth: size, pixelHeight: size,
                                            transform: LayerTransform(x: Double(size) / 2, y: Double(size) / 2))), name: "Photo")
    }

    func doc(_ layers: [DocLayer], _ w: Int = 200, _ h: Int = 200) -> PhotonDocument {
        PhotonDocument(canvas: DocCanvas(width: w, height: h), layers: layers)
    }

    /// 8-bit sRGB (r, g, b, a) at (x, y), top-left origin.
    func px(_ img: CIImage, _ x: Int, _ y: Int) -> (Int, Int, Int, Int) {
        let p = TestImages.pixels(img)
        let i = (y * p.w + x) * 4
        let a = Double(p.p[i + 3])
        func e(_ v: Float) -> Int {
            let c = a > 0 ? Double(v) / a : 0
            let s = c <= 0.0031308 ? c * 12.92 : 1.055 * pow(c, 1 / 2.4) - 0.055
            return Int((min(max(s, 0), 1) * 255).rounded())
        }
        return (e(p.p[i]), e(p.p[i + 1]), e(p.p[i + 2]), Int((a * 255).rounded()))
    }

    func row(_ img: CIImage, y: Int) -> [Int] {
        let p = TestImages.pixels(img)
        return (0..<p.w).map { x in px(img, x, y).0 }
    }

    @Test func gaussianRadiusScalesWithTheRenderScale() throws {
        var l = try split((0, 0, 0), (255, 255, 255))
        l.filters = [SmartFilter(.gaussianBlur, ["radius": 8])]
        let full = renderer.render(doc([l]), scale: 1)
        let half = renderer.render(doc([l]), scale: 0.5)
        // 8 px left of the edge at 100% and the same document spot at 50%: about the same grey
        let a = px(full, 92, 100).0, b = px(half, 46, 50).0
        #expect(a > 30 && a < 200, "blurred: \(a)")
        #expect(abs(a - b) <= 14, "same blur in document px: \(a) vs \(b)")
        // without the filter, that spot is black
        let plain = try split((0, 0, 0), (255, 255, 255))
        #expect(px(renderer.render(doc([plain]), scale: 1), 92, 100).0 < 3)
        // and the blur reaches less far than twice the radius
        #expect(px(full, 70, 100).0 < 6, "\(px(full, 70, 100))")
    }

    @Test func blurFadesALayerIntoTransparencyButNotAtTheCanvasEdge() throws {
        // a small layer inside the canvas: soft edges, nothing smeared across the canvas
        let id = try package.addAsset(image: TestImages.cgImage(20, 20) { _, _ in (0, 0, 0) }, format: .legacy)
        var sq = DocLayer(.image(ImageContent(assetID: id, pixelWidth: 20, pixelHeight: 20, transform: LayerTransform(x: 50, y: 50))))
        sq.filters = [SmartFilter(.gaussianBlur, ["radius": 3])]
        let out = renderer.render(doc([sq], 100, 100), scale: 1)
        #expect(px(out, 50, 50).3 == 255)
        #expect(px(out, 40, 50).3 > 60 && px(out, 40, 50).3 < 200, "soft edge: \(px(out, 40, 50))")
        #expect(px(out, 50, 10).3 == 0 && px(out, 10, 50).3 == 0, "transparent away from it")
        // a layer filling the canvas stays opaque to the canvas edge, at odd preview scales too
        var full = try split((0, 0, 0), (255, 255, 255))
        full.filters = [SmartFilter(.gaussianBlur, ["radius": 24])]
        for scale in [1.0, 0.35, 0.5] as [CGFloat] {
            let img = renderer.render(doc([full]), scale: scale)
            let w = Int(img.extent.width), h = Int(img.extent.height)
            for (x, y) in [(0, h / 2), (w - 1, h / 2), (w / 2, 0), (w / 2, h - 1)] {
                #expect(px(img, x, y).3 >= 250, "opaque at the canvas edge (\(x), \(y)) at \(scale): \(px(img, x, y))")
            }
        }
    }

    @Test func unsharpMaskRaisesEdgeContrast() throws {
        var l = try split((100, 100, 100), (150, 150, 150))
        l.filters = [SmartFilter(.unsharpMask, ["amount": 150, "radius": 2, "threshold": 0])]
        let out = renderer.render(doc([l]), scale: 1)
        let dark = px(out, 98, 100).0, light = px(out, 101, 100).0
        #expect(dark < 95, "the dark side gets darker: \(dark)")
        #expect(light > 155, "the light side gets lighter: \(light)")
        #expect(abs(px(out, 40, 100).0 - 100) <= 2 && abs(px(out, 160, 100).0 - 150) <= 2, "flat areas stay")
        // a threshold above the step leaves it alone
        l.filters = [SmartFilter(.unsharpMask, ["amount": 150, "radius": 2, "threshold": 80])]
        #expect(abs(px(renderer.render(doc([l]), scale: 1), 98, 100).0 - 100) <= 2)
    }

    @Test func filterOrderMatters() throws {
        var a = try split((0, 0, 0), (255, 255, 255))
        var b = a
        a.filters = [SmartFilter(.highPass, ["radius": 4]), SmartFilter(.maximum, ["radius": 6])]
        b.filters = [SmartFilter(.maximum, ["radius": 6]), SmartFilter(.highPass, ["radius": 4])]
        let ra = row(renderer.render(doc([a]), scale: 1), y: 100)
        let rb = row(renderer.render(doc([b]), scale: 1), y: 100)
        let diff = zip(ra, rb).map { abs($0 - $1) }
        #expect(diff.max()! > 40, "max difference \(diff.max()!)")
        #expect(diff.reduce(0, +) / diff.count > 3, "mean difference \(diff.reduce(0, +) / diff.count)")
    }

    @Test func disabledFiltersAreSkipped() throws {
        let plain = try split((200, 30, 30), (20, 20, 220))
        var off = plain
        var f = SmartFilter(.gaussianBlur, ["radius": 10])
        f.enabled = false
        off.filters = [f]
        #expect(!off.hasActiveSmartFilters)
        let a = row(renderer.render(doc([plain]), scale: 1), y: 100)
        let b = row(renderer.render(doc([off]), scale: 1), y: 100)
        #expect(a == b)
        // a disabled filter in the middle: the others still run
        var mid = plain
        mid.filters = [f, SmartFilter(.emboss)]
        #expect(px(renderer.render(doc([mid]), scale: 1), 40, 100).0 > 110 && px(renderer.render(doc([mid]), scale: 1), 40, 100).0 < 145)
    }

    @Test func filterMaskLimitsTheEffect() throws {
        var l = try split((255, 0, 0), (255, 0, 0))
        l.filters = [SmartFilter(.emboss)]                 // flat red → mid grey
        var fm = LayerMask(Mask(base: 0, items: [MaskItem(.add, .path(.rectangle(CGRect(x: 0.5, y: 0, width: 0.5, height: 1))))]))
        fm.linked = false
        l.filterMask = fm
        let out = renderer.render(doc([l]), scale: 1)
        let left = px(out, 40, 100), right = px(out, 160, 100)
        #expect(left.0 > 250 && left.1 < 5, "hidden by the filter mask: \(left)")
        #expect(abs(right.0 - right.1) < 6 && right.0 > 110 && right.0 < 145, "filtered: \(right)")
        // the mask's thumbnail image
        let m = try #require(renderer.filterMaskImage(l.id, in: doc([l]), scale: 0.5))
        #expect(px(m, 20, 50).0 < 5 && px(m, 80, 50).0 > 250)
        // a disabled filter mask reveals everywhere
        l.filterMask?.enabled = false
        #expect(abs(px(renderer.render(doc([l]), scale: 1), 40, 100).0 - px(renderer.render(doc([l]), scale: 1), 40, 100).1) < 6)
    }

    @Test func onlyLayersWithPixelsTakeFilters() throws {
        #expect(!DocLayer(.fill(FillContent(.solid(RGB(1, 0, 0))))).canHaveSmartFilters)
        var fill = DocLayer(.fill(FillContent(.gradient(GradientFill()))))
        let plain = px(renderer.render(doc([fill], 20, 20), scale: 1), 10, 10)
        fill.filters = [SmartFilter(.emboss)]
        #expect(!fill.canHaveSmartFilters && !fill.hasActiveSmartFilters)
        #expect(px(renderer.render(doc([fill], 20, 20), scale: 1), 10, 10) == plain, "fill layers ignore filters")
        // a new document's Background is pixels, and looks the same once it's a layer
        var bg = DocLayer(.fill(FillContent(.solid(RGB(1, 0, 0)))), name: "Background")
        bg.isBackground = true
        #expect(bg.canHaveSmartFilters)
        bg.filters = [SmartFilter(.solarize)]
        #expect(px(renderer.render(doc([bg], 20, 20), scale: 1), 10, 10) == (0, 0, 0, 255))
        bg.isBackground = false
        #expect(px(renderer.render(doc([bg], 20, 20), scale: 1), 10, 10) == (0, 0, 0, 255))
        #expect(try split((0, 0, 0), (0, 0, 0)).canHaveSmartFilters)
    }

    @Test func blendingOptionsFadeTheFilter() throws {
        var l = try split((255, 0, 0), (255, 0, 0))
        var f = SmartFilter(.emboss)
        f.opacity = 0.5
        l.filters = [f]
        let p = px(renderer.render(doc([l]), scale: 1), 50, 100)
        // half way between red (255, 0, 0) and grey (~128) in encoded numbers
        #expect(abs(p.0 - 191) <= 6 && abs(p.1 - 64) <= 6, "\(p)")
    }

    @Test func everyKindRunsAndKeepsTheExtent() throws {
        var base = try split((40, 90, 160), (230, 200, 120), size: 60)
        for k in SmartFilterKind.allCases {
            base.filters = [SmartFilter(k)]
            let out = renderer.render(doc([base], 60, 60), scale: 1)
            #expect(out.extent == CGRect(x: 0, y: 0, width: 60, height: 60), "\(k)")
            let c = px(out, 30, 30)
            #expect(c.3 > 0 || k == .offset, "\(k) left pixels: \(c)")
        }
    }

    @Test func codecRoundTripAndLenientDecoding() throws {
        var l = try split((0, 0, 0), (255, 255, 255))
        var f = SmartFilter(.motionBlur, ["angle": 30, "distance": 40])
        f.blend = .screen; f.opacity = 0.7; f.enabled = false
        l.filters = [SmartFilter(.gaussianBlur, ["radius": 4]), f]
        l.filterMask = LayerMask(Mask(base: 1))
        let d = doc([l])
        let data = try JSONEncoder().encode(d)
        let back = try JSONDecoder().decode(PhotonDocument.self, from: data)
        #expect(back == d)
        #expect(back.layers[0].filters[1].value("distance") == 40 && back.layers[0].filters[1].blend == .screen)

        // unknown kinds are dropped, missing values take defaults, values clamp
        let plain = try split((0, 0, 0), (0, 0, 0))
        var obj = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(plain)) as? [String: Any])
        obj["filters"] = [["kind": "someLaterFilter"], ["kind": "gaussianBlur", "values": ["radius": 5000]], ["kind": "addNoise"]]
        let layer = try JSONDecoder().decode(DocLayer.self, from: JSONSerialization.data(withJSONObject: obj))
        #expect(layer.filters.map(\.kind) == [.gaussianBlur, .addNoise])
        #expect(layer.filters[0].value("radius") == 1000)
        #expect(layer.filters[1].value("amount") == 12.5)
        // older files have no filters
        obj["filters"] = nil
        let old = try JSONDecoder().decode(DocLayer.self, from: JSONSerialization.data(withJSONObject: obj))
        #expect(old.filters.isEmpty && old.filterMask == nil)
    }

    @Test func paramsParseByKeyLabelAndChoice() throws {
        var f = SmartFilter(.addNoise)
        f = try SmartFilterParams.apply(try SmartFilterParams.pairs(["amount=25%", "distribution=gaussian", "mono=on", "opacity=50%", "blend=multiply"]), to: f)
        #expect(f.value("amount") == 25 && f.value("distribution") == 1 && f.value("mono") == 1)
        #expect(f.opacity == 0.5 && f.blend == .multiply)
        #expect(throws: SmartFilterParams.BadValue.self) { try SmartFilterParams.apply([("wobble", "3")], to: f) }
        #expect(SmartFilterKind.named("gaussian") == .gaussianBlur)
        #expect(SmartFilterKind.named("unsharp-mask") == .unsharpMask)
        #expect(SmartFilterKind.named("dust-scratches") == .dustAndScratches)
        #expect(SmartFilterKind.named("Dust & Scratches") == .dustAndScratches)
        #expect(SmartFilterKind.allCases.allSatisfy { SmartFilterKind.named($0.cliName) == $0 })
    }
}
