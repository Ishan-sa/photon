import CoreGraphics
import Foundation
import Testing
@testable import PhotonCore

/// Color Settings: Blend Text Colors Using Gamma and Blend RGB Colors Using Gamma.
@Suite struct ColorBlendingTests {
    let package: DocumentPackage
    init() throws {
        package = DocumentPackage(directory: TestImages.dir().appendingPathComponent("Blending.photon", isDirectory: true))
        try package.ensureFolders()
    }

    let white = RGB(1, 1, 1), black = RGB(0, 0, 0), light = ColorBlending(blendsRGB: true, rgbGamma: 1)
    func solid(_ c: RGB, _ edit: (inout DocLayer) -> Void = { _ in }) -> DocLayer { var l = DocLayer(.fill(FillContent(.solid(c)))); edit(&l); return l }
    func document(_ layers: [DocLayer], _ space: DocColorSpace = .sRGB) -> PhotonDocument {
        var d = PhotonDocument(canvas: DocCanvas(width: 60, height: 60, colorSpace: space)); d.layers = layers; return d
    }
    func renderer(_ b: ColorBlending?) -> DocumentRenderer { let r = DocumentRenderer(package: package); r.colorBlending = b; return r }
    func level(_ d: PhotonDocument, _ r: DocumentRenderer, _ x: Double = 30, _ y: Double = 30) -> Int {
        DocInfo.sample(d, renderer: r, at: CGPoint(x: x, y: y)).map { Int(($0.r * 255).rounded()) } ?? -1
    }
    /// Half black and half white: 128 as numbers, 188 as light.
    let plain = 128, inLight = 188

    /// Half-strength black over white, however the half comes about.
    var halves: [(String, PhotonDocument)] {
        let base = solid(white), half = solid(black) { $0.opacity = 0.5 }
        let filled = solid(black) { $0.fill = 0.5 }
        let masked = solid(black) { $0.mask = LayerMask(Mask(base: 0.5, items: [])) }
        let invert = { var l = DocLayer(.adjustment(.invert)); l.opacity = 0.5; return l }()
        let through = { var g = GroupContent(children: [solid(black)]); g.passThrough = true; var l = DocLayer(.group(g)); l.opacity = 0.5; return l }()
        let closed = { var g = GroupContent(children: [solid(black)]); g.passThrough = false; var l = DocLayer(.group(g)); l.opacity = 0.5; return l }()
        let clipped = solid(black) { $0.clipped = true; $0.opacity = 0.5 }
        let overlay = solid(white) { var o = StyleColorOverlay(); o.color = black; o.opacity = 0.5; $0.styles = [.colorOverlay(o)] }
        return [("Opacity", document([base, half])), ("Fill", document([base, filled])), ("a mask", document([base, masked])), ("an adjustment", document([base, invert])),
                ("a Pass Through group", document([base, through])), ("a Normal group", document([base, closed])), ("a clipped layer", document([base, solid(white), clipped])),
                ("a layer style", document([base, overlay]))]
    }

    @Test func offIsAsBefore() {
        for (n, d) in halves {
            #expect(abs(level(d, renderer(nil)) - plain) <= 1, "\(n): \(level(d, renderer(nil)))")
            #expect(level(d, renderer(nil)) == level(d, renderer(.photoshop)), "\(n)")
        }
    }

    @Test func rgbGammaOneMixesLight() {
        for (n, d) in halves { #expect(abs(level(d, renderer(light)) - inLight) <= 1, "\(n): \(level(d, renderer(light)))") }
    }

    @Test func blendModesWorkOnTheSameNumbers() {
        let grey = RGB(0.5, 0.5, 0.5), d = document([solid(grey), solid(grey) { $0.blend = .multiply }])
        #expect(abs(level(d, renderer(nil)) - 64) <= 1)
        let l = pow((0.5 + 0.055) / 1.055, 2.4), want = (1.055 * pow(l * l, 1 / 2.4) - 0.055) * 255
        #expect(abs(Double(level(d, renderer(light))) - want) <= 1.5, "\(level(d, renderer(light))) \(want)")
    }

    @Test func whatIsWholeStaysAsItIs() {
        let c = RGB(200.0 / 255, 90.0 / 255, 20.0 / 255), d = document([solid(white), solid(c)])
        let s = DocInfo.sample(d, renderer: renderer(light), at: CGPoint(x: 30, y: 30))
        #expect(s.map { [$0.r, $0.g, $0.b].map { Int(($0 * 255).rounded()) } } == [200, 90, 20])
    }

    /// Blend If looks at the document's numbers, whichever way colours are mixed.
    @Test func blendIfReadsTheNumbers() {
        var b = BlendIf(); b.gray.underlying.whiteLow = 150; b.gray.underlying.whiteHigh = 150
        let d = document([solid(RGB(0.5, 0.5, 0.5)), solid(black) { $0.blendIf = b }]), e = document([solid(RGB(0.7, 0.7, 0.7)), solid(black) { $0.blendIf = b }])
        for r in [renderer(nil), renderer(light)] { #expect(level(d, r) == 0 && abs(level(e, r) - 179) <= 1, "\(level(d, r)) \(level(e, r))") }
    }

    /// "RGB Colors": a Grayscale document mixes its greys as before.
    @Test func greyDocumentsAreLeftAlone() {
        let d = document([solid(white), solid(black) { $0.opacity = 0.5 }], .workingGray)
        #expect(level(d, renderer(light)) == level(d, renderer(nil)))
    }

    /// Inks and Lab's numbers are no light: neither switch changes them, however the half comes about, nor type.
    @Test func printNumbersMixAsTheyDid() throws {
        var run = TextRun("I"); run.size = 50; run.font = "HelveticaNeue-Bold"; run.color = black
        var type = DocLayer(.text(TextContent(runs: [run], transform: LayerTransform(x: 30, y: 30)))); type.opacity = 0.5
        for space in [DocColorSpace.workingCMYK, .lab] {
            for (n, d) in halves + [("type", document([solid(white), type]))] {
                var d = d; d.canvas.colorSpace = space
                func inks(_ b: ColorBlending) throws -> [[UInt16]] {
                    let made = try #require(renderer(b).ink(d).bitmap(bits: 16))
                    return try [made.cmy, made.k].map { try #require(InkBitmap.words($0)) }
                }
                let off = try inks(ColorBlending(blendsText: false))
                #expect(try inks(light) == off && inks(.photoshop) == off, "\(n) in \(space.modeName)")
            }
        }
    }

    /// Black text at half strength on white, in the middle of a stem.
    @Test func textGamma() {
        var run = TextRun("I"); run.size = 50; run.font = "HelveticaNeue-Bold"; run.color = black
        let t = TextContent(runs: [run], transform: LayerTransform(x: 30, y: 30))
        var l = DocLayer(.text(t)); l.opacity = 0.5
        let d = document([solid(white), l])
        func darkest(_ b: ColorBlending?) -> Int { let r = renderer(b); return (15..<45).map { level(d, r, Double($0) + 0.5, 30) }.min() ?? -1 }
        func want(_ g: Double) -> Int { Int(((1.055 * pow(pow(0.5, g), 1 / 2.4) - 0.055) * 255).rounded()) }
        #expect(abs(darkest(nil) - want(1.45)) <= 1, "\(darkest(nil)) \(want(1.45))")
        #expect(abs(darkest(ColorBlending(textGamma: 1)) - want(1)) <= 1, "\(darkest(ColorBlending(textGamma: 1))) \(want(1))")
        #expect(abs(darkest(ColorBlending(blendsText: false)) - plain) <= 1, "off, as any layer: \(darkest(ColorBlending(blendsText: false)))")
        #expect(abs(darkest(ColorBlending(blendsRGB: true, blendsText: false)) - inLight) <= 1)
        #expect(abs(darkest(light) - want(1.45)) <= 1, "text keeps its own")
    }

    /// The same renderer, asked again after the setting changed, doesn't answer from its caches.
    @Test func aChangeShowsAtOnce() {
        let d = halves[0].1, r = renderer(nil)
        for _ in 0..<3 { _ = level(d, r) }
        r.colorBlending = light
        #expect(abs(level(d, r) - inLight) <= 1)
        r.colorBlending = .photoshop
        #expect(abs(level(d, r) - plain) <= 1)
    }

    @Test func itIsKept() throws {
        let f = TestImages.dir().appendingPathComponent("Color Settings.json")
        #expect(ColorBlending.load(f) == .photoshop, "nothing saved yet")
        let v = ColorBlending(blendsRGB: true, rgbGamma: 1.8, blendsText: false, textGamma: 1.2)
        try v.save(f)
        #expect(ColorBlending.load(f) == v)
        try Data(#"{"blendsText":false}"#.utf8).write(to: f)
        #expect(ColorBlending.load(f) == ColorBlending(blendsText: false))
        try Data("not json".utf8).write(to: f)
        #expect(ColorBlending.load(f) == .photoshop)
        #expect(ColorBlending(rgbGamma: 9, textGamma: 0) == ColorBlending(rgbGamma: 2.2, textGamma: 1))
    }
}
