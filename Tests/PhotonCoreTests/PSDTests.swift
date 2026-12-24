import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import Testing
@testable import PhotonCore

/// PSD export and import: PackBits, adjustment blocks, and documents through a .psd and back.
struct PSDTests {
    let package: DocumentPackage
    let renderer: DocumentRenderer

    init() throws {
        package = DocumentPackage(directory: TestImages.dir().appendingPathComponent("PSD.photon", isDirectory: true))
        try package.ensureFolders()
        renderer = DocumentRenderer(package: package)
    }

    // MARK: Helpers

    func paint(_ name: String, _ w: Int, _ h: Int, at c: CGPoint, _ rgb: (UInt8, UInt8, UInt8)) throws -> DocLayer {
        let id = try package.addAsset(image: TestImages.cgImage(w, h) { _, _ in rgb }, format: .legacy)
        return DocLayer(.paint(PaintContent(width: w, height: h, transform: LayerTransform(x: Double(c.x), y: Double(c.y)), bitmapAssetID: id)),
                        name: name)
    }

    /// Background, a pass-through group holding a masked layer and a layer clipped to it, a
    /// Multiply layer at 50% with a vector mask, and a Curves adjustment on top.
    func sampleDocument() throws -> PhotonDocument {
        let canvas = DocCanvas(width: 64, height: 48, ppi: 144)
        var bg = DocLayer(.fill(FillContent(.solid(RGB(1, 1, 1)))), name: "Background")
        DocumentFactory.lockAsBackground(&bg)
        var masked = try paint("Masked", 32, 24, at: CGPoint(x: 24, y: 20), (20, 60, 230))
        masked.mask = LayerMask(Mask(base: 1, items: [MaskItem(.subtract, .path(.rectangle(CGRect(x: 0, y: 0, width: 0.5, height: 1))))]))
        var clipped = try paint("Clipped", 16, 48, at: CGPoint(x: 32, y: 24), (230, 30, 30))
        clipped.clipped = true
        var group = DocLayer(.group(GroupContent(children: [masked, clipped])), name: "Group")
        group.opacity = 0.9
        var mult = try paint("Multiply", 40, 30, at: CGPoint(x: 40, y: 28), (40, 200, 80))
        mult.blend = .multiply
        mult.opacity = 0.5
        var vm = VectorMask(path: .ellipse(in: CGRect(x: 0, y: 0, width: 40, height: 30)))
        vm.linked = true
        mult.vectorMask = vm
        var curves = Curves()
        curves.rgb = [CurvePoint(0, 0), CurvePoint(64, 128), CurvePoint(255, 255)]
        let adj = DocLayer(.adjustment(.curves(curves)), name: "Curves 1")
        return PhotonDocument(canvas: canvas, layers: [bg, group, mult, adj])
    }

    static func bytes(_ img: CIImage) -> [UInt8] { TestImages.srgb8(img).p }

    static func maxDiff(_ a: [UInt8], _ b: [UInt8]) -> Int {
        guard a.count == b.count else { return 999 }
        return zip(a, b).map { abs(Int($0) - Int($1)) }.max() ?? 0
    }

    static func meanDiff(_ a: [UInt8], _ b: [UInt8]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return 999 }
        return Double(zip(a, b).map { abs(Int($0) - Int($1)) }.reduce(0, +)) / Double(a.count)
    }

    func importPackage() throws -> DocumentPackage {
        let p = DocumentPackage(directory: TestImages.dir().appendingPathComponent("Imported.photon", isDirectory: true))
        try p.ensureFolders()
        return p
    }

    // MARK: PackBits

    @Test func packBitsRoundTrips() {
        var rng = SystemRandomNumberGenerator()
        var rows: [[UInt8]] = [[], [7], [1, 1], [1, 2], Array(repeating: 9, count: 128), Array(repeating: 9, count: 129),
                               Array(repeating: 4, count: 300), (0..<300).map { UInt8($0 % 256) }]
        for _ in 0..<200 {
            let n = Int.random(in: 0...700, using: &rng)
            var r: [UInt8] = []
            while r.count < n {
                let v = UInt8.random(in: 0...3, using: &rng)
                r += Array(repeating: v, count: Int.random(in: 1...(Bool.random(using: &rng) ? 3 : 200), using: &rng))
            }
            rows.append(Array(r.prefix(n)))
        }
        for row in rows {
            let packed = PackBits.encode(row)
            #expect(PackBits.decode(Data(packed), count: row.count) == row)
            #expect(packed.count <= row.count + (row.count + 127) / 128 + 1)
        }
        // runs compress
        #expect(PackBits.encode(Array(repeating: 5, count: 1000)).count <= 16)
    }

    // MARK: Adjustment blocks

    @Test func adjustmentBlocksRoundTrip() throws {
        var bc = BrightnessContrast(); bc.brightness = -35; bc.contrast = 42
        var lv = Levels(); lv.rgb.inBlack = 10; lv.rgb.inWhite = 240; lv.rgb.gamma = 1.25; lv.red.outWhite = 200
        var cv = Curves(); cv.rgb = [CurvePoint(0, 10), CurvePoint(128, 150), CurvePoint(255, 240)]; cv.blue = [CurvePoint(0, 0), CurvePoint(255, 200)]
        var ex = ExposureAdjust(); ex.exposure = 0.5; ex.offset = -0.25; ex.gamma = 1.5
        var vb = VibranceAdjust(); vb.vibrance = 30; vb.saturation = -12
        var hs = HueSaturation(); hs.master.hue = 20; hs.master.saturation = -40; hs.ranges[2].lightness = 15
        var hc = HueSaturation(); hc.colorize = true; hc.master.hue = 200; hc.master.saturation = 60; hc.master.lightness = -10
        var cb = ColorBalance(); cb.shadows = [10, -20, 5]; cb.highlights = [0, 0, -30]; cb.preserveLuminosity = false
        var bw = BlackWhite(); bw.weights = [30, 50, 45, 70, 10, 90]; bw.tint = true; bw.tintColor = RGB(1, 0.8, 0.6)
        var pf = PhotoFilter(); pf.color = RGB(0, 0.4, 1); pf.density = 60; pf.preserveLuminosity = false
        var cm = ChannelMixer(); cm.red = [80, 20, 0, 5]; cm.green = [0, 90, 10, 0]; cm.blue = [10, 0, 110, -5]
        var sc = SelectiveColor(); sc.cmyk[0] = [10, -5, 20, 0]; sc.cmyk[7] = [0, 0, 0, 15]; sc.absolute = true
        var gm = GradientMap(); gm.stops = [GradientStop(0, RGB(0, 0, 0.5)), GradientStop(0.5, RGB(1, 0, 0)), GradientStop(1, RGB(1, 1, 0))]; gm.reverse = true
        let all: [Adjustment] = [.brightnessContrast(bc), .levels(lv), .curves(cv), .exposure(ex), .vibrance(vb), .hueSaturation(hs), .hueSaturation(hc),
                                 .colorBalance(cb), .blackWhite(bw), .photoFilter(pf), .channelMixer(cm), .selectiveColor(sc), .invert,
                                 .posterize(levels: 6), .threshold(level: 100), .gradientMap(gm)]
        for a in all {
            let blocks = try #require(PSDAdjustments.blocks(a), "\(a.kind)")
            var rec = PSDLayerRecord()
            rec.blocks = blocks
            // through the record writer and reader, as in a file
            var b = PSDBytes(); rec.writeRecord(&b)
            var c = PSDCursor(b.data)
            let back = try PSDLayerRecord.read(&c).0
            let got = try #require(PSDAdjustments.adjustment(back), "\(a.kind)")
            if case .gradientMap(let g) = got, case .gradientMap(let w) = a {
                #expect(g.reverse == w.reverse)
                #expect(zip(g.stops, w.stops).allSatisfy { abs($0.location - $1.location) < 0.001 && abs($0.color.r - $1.color.r) < 0.001 && abs($0.color.b - $1.color.b) < 0.001 })
            } else if case .photoFilter(let g) = got, case .photoFilter(let w) = a {
                #expect(abs(g.color.g - w.color.g) < 0.001 && g.density == w.density && g.preserveLuminosity == w.preserveLuminosity)
            } else if case .blackWhite(let g) = got, case .blackWhite(let w) = a {
                #expect(g.weights == w.weights && g.tint == w.tint && abs(g.tintColor.g - w.tintColor.g) < 0.001)
            } else {
                #expect(got == a, "\(a.kind)")
            }
        }
        #expect(PSDAdjustments.blocks(.develop(LocalDevelop())) == nil)
        #expect(PSDAdjustments.blocks(.retouch(Retouch())) == nil)
    }

    /// The Curves block reads like Photoshop's own (bytes from a Photoshop file: one composite curve).
    @Test func readsPhotoshopCurvesBlock() throws {
        let hex = "000001000000010003000000000091004700ff00ff4372762000040000000100000003000000000091004700ff00ff00"
        var d = Data(); var i = hex.startIndex
        while i < hex.endIndex { let j = hex.index(i, offsetBy: 2); d.append(UInt8(hex[i..<j], radix: 16)!); i = j }
        var rec = PSDLayerRecord(); rec.blocks = [PSDFile.Block(key: "curv", data: d)]
        guard case .curves(let c)? = PSDAdjustments.adjustment(rec) else { Issue.record("not curves"); return }
        #expect(c.rgb == [CurvePoint(0, 0), CurvePoint(71, 145), CurvePoint(255, 255)])
        #expect(c.red == Curves.identity)
    }

    // MARK: Documents

    @Test func exportImportRoundTrip() throws {
        let doc = try sampleDocument()
        let (data, report) = try PSDExport.data(doc, renderer: renderer)
        #expect(report.layers == 6)
        #expect(report.rasterized.isEmpty && report.bakedStyles.isEmpty)

        let target = try importPackage()
        let result = try PSDImport.read(data: data, into: target)
        let back = result.document
        #expect(result.warnings.isEmpty, "\(result.warnings)")
        #expect(back.canvas.width == 64 && back.canvas.height == 48 && abs(back.canvas.ppi - 144) < 0.01)
        #expect(back.layers.map(\.name) == ["Background", "Group", "Multiply", "Curves 1"])
        #expect(back.layers[0].isBackground)

        let group = back.layers[1]
        guard case .group(let g) = group.content else { Issue.record("no group"); return }
        #expect(g.passThrough)
        #expect(abs(group.opacity - 0.9) < 0.01)
        #expect(g.children.map(\.name) == ["Masked", "Clipped"])
        #expect(g.children[0].mask != nil)
        #expect(g.children[1].clipped)
        #expect(!g.children[0].clipped)

        let mult = back.layers[2]
        #expect(mult.blend == .multiply)
        #expect(abs(mult.opacity - 0.5) < 0.01)
        let vm = try #require(mult.vectorMask)
        #expect(vm.linked)
        // the ellipse comes back in the layer's own pixels (its bounds start at the ellipse's box)
        #expect(abs(vm.path.bounds.width - 40) < 0.5 && abs(vm.path.bounds.height - 30) < 0.5)

        guard case .adjustment(.curves(let c)) = back.layers[3].content else { Issue.record("no curves"); return }
        #expect(c.rgb == [CurvePoint(0, 0), CurvePoint(64, 128), CurvePoint(255, 255)])

        // the imported document looks the same
        let a = Self.bytes(renderer.render(doc, scale: 1))
        let b = Self.bytes(DocumentRenderer(package: target).render(back, scale: 1))
        #expect(Self.meanDiff(a, b) < 1.0, "mean \(Self.meanDiff(a, b))")
        #expect(Self.maxDiff(a, b) <= 40, "max \(Self.maxDiff(a, b))")   // antialiased mask edges only
    }

    @Test func compositeMatchesRenderer() throws {
        let doc = try sampleDocument()
        let (data, _) = try PSDExport.data(doc, renderer: renderer)
        let f = try PSDFile.parse(data)
        #expect(f.channels == 3)            // a Background: no transparency
        #expect(!f.mergedTransparency)
        let planes = try #require(try f.decodeComposite())
        let want = Self.bytes(renderer.render(doc, scale: 1))
        var got = [UInt8](repeating: 255, count: want.count)
        for i in 0..<(64 * 48) { for c in 0..<3 { got[i * 4 + c] = planes[c][i] } }
        #expect(Self.maxDiff(got, want) <= 1, "max \(Self.maxDiff(got, want))")
    }

    @Test func imageIOReadsTheComposite() throws {
        let doc = try sampleDocument()
        let url = TestImages.dir().appendingPathComponent("sample.psd")
        try PSDExport.write(doc, renderer: renderer, to: url)
        let src = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        #expect((CGImageSourceGetType(src) as String?) == "com.adobe.photoshop-image")
        let cg = try #require(CGImageSourceCreateImageAtIndex(src, 0, nil))
        #expect(cg.width == 64 && cg.height == 48)
        let got = Self.bytes(CIImage(cgImage: cg))
        let want = Self.bytes(renderer.render(doc, scale: 1))
        #expect(Self.meanDiff(got, want) < 1.5, "mean \(Self.meanDiff(got, want))")
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        #expect((props?[kCGImagePropertyDPIWidth] as? NSNumber)?.doubleValue == 144)
    }

    @Test func transparentDocumentKeepsItsAlpha() throws {
        let canvas = DocCanvas(width: 20, height: 10, ppi: 72)
        var half = try paint("Half", 10, 10, at: CGPoint(x: 5, y: 5), (255, 0, 0))
        half.opacity = 1
        half.fill = 0.5
        let doc = PhotonDocument(canvas: canvas, layers: [half])
        let (data, _) = try PSDExport.data(doc, renderer: renderer)
        let f = try PSDFile.parse(data)
        #expect(f.channels == 4 && f.mergedTransparency)
        let back = try PSDImport.read(data: data, into: try importPackage()).document
        #expect(abs(back.layers[0].fill - 0.5) < 0.01)
        // the layer's own pixels are opaque red; Fill carries the 50%
        guard case .paint(let p) = back.layers[0].content else { Issue.record("not paint"); return }
        #expect(p.width == 10 && p.height == 10)
        #expect(back.layers[0].isBackground == false)
        let src = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let cg = try #require(CGImageSourceCreateImageAtIndex(src, 0, nil))
        #expect(cg.alphaInfo != .none && cg.alphaInfo != .noneSkipLast && cg.alphaInfo != .noneSkipFirst)
    }

    @Test func unsupportedAdjustmentsAreBakedAndStylesBaked() throws {
        let canvas = DocCanvas(width: 16, height: 16, ppi: 72)
        var bg = DocLayer(.fill(FillContent(.solid(RGB(0.5, 0.5, 0.5)))), name: "Background")
        DocumentFactory.lockAsBackground(&bg)
        var dev = LocalDevelop(); dev.light.exposure = 1
        var styled = try paint("Styled", 8, 8, at: CGPoint(x: 8, y: 8), (0, 0, 255))
        // two pattern overlays: Photoshop has one per layer, so these bake (a single style goes as an effect)
        var dots = StylePatternOverlay(PatternFill(.dots)); dots.opacity = 0.5
        styled.styles = [.patternOverlay(StylePatternOverlay(PatternFill(.checker))), .patternOverlay(dots)]
        let doc = PhotonDocument(canvas: canvas, layers: [bg, DocLayer(.adjustment(.develop(dev)), name: "Light & Color"), styled])
        let (data, report) = try PSDExport.data(doc, renderer: renderer)
        #expect(report.rasterized == ["Light & Color"])
        #expect(report.bakedStyles == ["Styled"])
        let target = try importPackage()
        let back = try PSDImport.read(data: data, into: target).document
        #expect(back.layers.map(\.name) == ["Background", "Light & Color (rasterized)", "Styled"])
        let a = Self.bytes(renderer.render(doc, scale: 1))
        let b = Self.bytes(DocumentRenderer(package: target).render(back, scale: 1))
        #expect(Self.maxDiff(a, b) <= 2, "max \(Self.maxDiff(a, b))")
    }

    @Test func reads16BitChannels() throws {
        var f = PSDFile(width: 4, height: 2)
        f.depth = 16
        var rec = PSDLayerRecord()
        rec.name = "Deep"
        rec.rect = PSDFile.Rect(top: 0, left: 0, bottom: 2, right: 4)
        func plane(_ v: UInt16) -> Data {
            var b = PSDBytes(); b.u16(0); for _ in 0..<8 { b.u16(v) }; return b.data
        }
        rec.channels = [PSDFile.Channel(id: -1, data: plane(65535)), PSDFile.Channel(id: 0, data: plane(65535)),
                        PSDFile.Channel(id: 1, data: plane(32896)), PSDFile.Channel(id: 2, data: plane(0))]
        f.layers = [rec]
        f.channels = 4
        f.mergedTransparency = true
        let target = try importPackage()
        let back = try PSDImport.read(data: f.write(), into: target).document
        #expect(back.layers.map(\.name) == ["Deep"])
        let img = DocumentRenderer(package: target).render(back, scale: 1)
        let p = TestImages.srgb8(img).p
        #expect(p[0] == 255 && abs(Int(p[1]) - 128) <= 1 && p[2] == 0 && p[3] == 255, "\(Array(p.prefix(4)))")
    }

    @Test func photoshopFlagsAndGroupsParse() throws {
        // a closed, non-pass-through group written by hand: divider, child, folder
        var f = PSDFile(width: 8, height: 8)
        var div = PSDLayerRecord(); div.name = "</Layer group>"
        var s3 = PSDBytes(); s3.u32(3); div.blocks = [PSDFile.Block(key: "lsct", data: s3.data)]
        div.channels = [-1, 0, 1, 2].map { PSDFile.Channel(id: $0, data: Data([0, 0])) }
        var child = PSDLayerRecord(); child.name = "Child"; child.flags = 0x0A   // hidden
        child.channels = div.channels
        var folder = PSDLayerRecord(); folder.name = "Folder"; folder.blendKey = "scrn"; folder.opacity = 128
        var s2 = PSDBytes(); s2.u32(2); s2.key("8BIM"); s2.key("scrn"); folder.blocks = [PSDFile.Block(key: "lsct", data: s2.data)]
        folder.channels = div.channels
        f.layers = [div, child, folder]
        let back = try PSDImport.read(data: f.write(), into: try importPackage()).document
        #expect(back.layers.count == 1)
        guard case .group(let g) = back.layers[0].content else { Issue.record("no group"); return }
        #expect(!g.passThrough && g.collapsed)
        #expect(back.layers[0].blend == .screen)
        #expect(g.children.map(\.name) == ["Child"])
        #expect(!g.children[0].visible)
    }

    @Test func solidShapesTravelAsShapeLayers() throws {
        let canvas = DocCanvas(width: 60, height: 40, ppi: 72)
        var bg = DocLayer(.fill(FillContent(.solid(RGB(1, 1, 1)))), name: "Background")
        DocumentFactory.lockAsBackground(&bg)
        let ellipse = ShapeContent(path: .ellipse(in: CGRect(x: 0, y: 0, width: 30, height: 20)), fill: FillContent(.solid(RGB(0.2, 0.4, 0.8))),
                                   transform: LayerTransform(x: 25, y: 18, rotation: 30))
        var stroked = ShapeContent(path: .rectangle(CGRect(x: 0, y: 0, width: 16, height: 10)), transform: LayerTransform(x: 45, y: 30))
        stroked.stroke = ShapeStroke()
        let doc = PhotonDocument(canvas: canvas, layers: [bg, DocLayer(.shape(ellipse), name: "Ellipse"), DocLayer(.shape(stroked), name: "Boxed")])
        let (data, _) = try PSDExport.data(doc, renderer: renderer)
        let f = try PSDFile.parse(data)
        #expect(f.layers[1].block("SoCo") != nil && f.layers[1].block("vmsk") != nil)
        #expect(f.layers[2].block("SoCo") == nil && f.layers[2].block("vscg") != nil && f.layers[2].block("vstk") != nil)   // a stroke: the newer blocks
        let target = try importPackage()
        let back = try PSDImport.read(data: data, into: target).document
        guard case .shape(let s) = back.layers[1].content else { Issue.record("not a shape: \(back.layers[1].kindLabel)"); return }
        #expect(s.fill == FillContent(.solid(RGB(0.2, 0.4, 0.8))))
        guard case .shape(let boxed) = back.layers[2].content else { Issue.record("stroked shape isn't a shape"); return }
        #expect(boxed.stroke == stroked.stroke && boxed.fill == stroked.fill)
        let a = Self.bytes(renderer.render(doc, scale: 1))
        let b = Self.bytes(DocumentRenderer(package: target).render(back, scale: 1))
        #expect(Self.meanDiff(a, b) < 0.5, "mean \(Self.meanDiff(a, b))")
    }
}
