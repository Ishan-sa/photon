import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// In a document wider than sRGB, nothing that should leave a colour alone cuts it to sRGB: an
/// adjustment layer nobody touched, a neutral layer in a blend mode, a blur or a sharpen on a flat area.
struct DocumentNumbersTests {
    static let wide: [DocColorSpace] = [.displayP3, .adobeRGB, .proPhotoRGB]
    /// The document's numbers of a colour its profile holds and sRGB doesn't.
    static let colours = [RGB(0.15, 0.75, 0.2), RGB(0.9, 0.1, 0.1)]

    let zoo: ComposeZoo
    init() throws { zoo = try ComposeZoo(ComposeZoo.formats[3]) }

    /// The document's numbers in the middle of `layers`.
    func middle(_ layers: [DocLayer], _ space: DocColorSpace) -> [Double] {
        let d = PhotonDocument(canvas: DocCanvas(width: 72, height: 48, ppi: 72, colorSpace: space, bitDepth: 16), layers: layers)
        let img = DocumentRenderer(package: zoo.package).render(d, scale: 1)
        var px = [Float](repeating: 0, count: 4)
        DocumentRenderer.context.render(img, toBitmap: &px, rowBytes: 16, bounds: CGRect(x: 36, y: 24, width: 1, height: 1), format: .RGBAf, colorSpace: space.cgSpace)
        return px.map(Double.init)
    }

    func flat(_ c: RGB, _ space: DocColorSpace) -> DocLayer {
        DocLayer(.shape(ShapeContent(path: .rectangle(CGRect(x: 0, y: 0, width: 72, height: 48)),
                                     fill: FillContent(.solid(DocumentPixels.compositorColor(c, from: space))), transform: LayerTransform(x: 36, y: 24))))
    }

    @Test(arguments: wide)
    func untouchedAdjustmentsChangeNothing(_ space: DocColorSpace) {
        let neutral: [Adjustment.Kind] = [.brightnessContrast, .levels, .curves, .exposure, .vibrance, .hueSaturation, .colorBalance, .channelMixer,
                                          .selectiveColor, .develop, .retouch]
        for c in Self.colours {
            for k in neutral {
                let p = middle([flat(c, space), DocLayer(.adjustment(k.defaultAdjustment))], space)
                #expect(abs(p[0] - c.r) < 0.004 && abs(p[1] - c.g) < 0.004 && abs(p[2] - c.b) < 0.004, "\(k) in \(space): \(p)")
            }
        }
    }

    /// Photoshop's numbers, by hand: Invert, Levels, Curves, Threshold on sRGB values, dark ones above all.
    @Test func adjustmentsAreExactOnDarkNumbers() {
        for v in [5, 20, 64, 128, 200, 250] {
            let x = Double(v) / 255
            let base = flat(RGB(x, x, x), .sRGB)
            let inv = middle([base, DocLayer(.adjustment(.invert))], .sRGB)[0] * 255
            #expect(abs(inv - Double(255 - v)) < 0.8, "Invert \(v): \(inv)")
            var lv = Levels(); lv.rgb.inBlack = 20; lv.rgb.inWhite = 220
            let l = middle([base, DocLayer(.adjustment(.levels(lv)))], .sRGB)[0] * 255
            #expect(abs(l - min(max(Double(v - 20) / 200, 0), 1) * 255) < 1, "Levels 20…220 on \(v): \(l)")
            let t = middle([base, DocLayer(.adjustment(.threshold(level: 64)))], .sRGB)[0] * 255
            #expect(abs(t - (v >= 64 ? 255 : 0)) < 1, "Threshold 64 on \(v): \(t)")
        }
    }

    @Test(arguments: wide)
    func adjustmentsWorkOnTheDocumentsNumbers(_ space: DocColorSpace) {
        let c = Self.colours[0]
        let inv = middle([flat(c, space), DocLayer(.adjustment(.invert))], space)
        #expect(abs(inv[0] - (1 - c.r)) < 0.004 && abs(inv[1] - (1 - c.g)) < 0.004 && abs(inv[2] - (1 - c.b)) < 0.004, "Invert: \(inv)")
        var g = GradientMap(); let end = DocumentPixels.compositorColor(c, from: space)
        g.stops = [GradientStop(0, end), GradientStop(1, end)]
        let m = middle([flat(RGB(0.5, 0.5, 0.5), space), DocLayer(.adjustment(.gradientMap(g)))], space)
        #expect(abs(m[0] - c.r) < 0.004 && abs(m[1] - c.g) < 0.004 && abs(m[2] - c.b) < 0.004, "Gradient Map's own colour: \(m)")
    }

    @Test(arguments: wide)
    func neutralLayersInABlendModeChangeNothing(_ space: DocColorSpace) {
        let neutral: [(BlendMode, RGB)] = [(.multiply, .white), (.darken, .white), (.colorBurn, .white), (.linearBurn, .white), (.divide, .white),
                                           (.screen, .black), (.lighten, .black), (.colorDodge, .black), (.linearDodge, .black), (.difference, .black),
                                           (.exclusion, .black), (.subtract, .black)]
        for c in Self.colours {
            for (mode, n) in neutral {
                var l = DocLayer(.fill(FillContent(.solid(n)))); l.blend = mode
                let p = middle([flat(c, space), l], space)
                #expect(abs(p[0] - c.r) < 0.004 && abs(p[1] - c.g) < 0.004 && abs(p[2] - c.b) < 0.004, "\(mode) in \(space): \(p)")
            }
            var half = DocLayer(.fill(FillContent(.solid(DocumentPixels.compositorColor(RGB(0.5, 0.5, 0.5), from: space))))); half.blend = .multiply
            let p = middle([flat(c, space), half], space)
            #expect(abs(p[1] - c.g / 2) < 0.004, "Multiply multiplies the document's numbers: \(p)")
            half.blend = .normal; half.opacity = 0.5
            let q = middle([flat(c, space), half], space)
            #expect(abs(q[0] - (c.r + 0.5) / 2) < 0.004 && abs(q[1] - (c.g + 0.5) / 2) < 0.004, "50% opacity is halfway between the numbers: \(q)")
        }
    }

    @Test(arguments: wide)
    func filtersKeepAFlatColour(_ space: DocColorSpace) {
        let keep: [SmartFilterKind] = [.gaussianBlur, .boxBlur, .motionBlur, .radialBlur, .surfaceBlur, .lensBlur, .unsharpMask, .smartSharpen, .median, .reduceNoise,
                                       .dustAndScratches, .minimum, .maximum, .offset, .pinch, .twirl, .spherize, .ripple, .wave, .mosaic]
        for c in Self.colours {
            for k in keep {
                var l = flat(c, space); l.filters = [SmartFilter(k)]
                let p = middle([l], space)
                #expect(abs(p[0] - c.r) < 0.004 && abs(p[1] - c.g) < 0.004 && abs(p[2] - c.b) < 0.004, "\(k) in \(space): \(p)")
            }
        }
    }

    /// The way there and back keeps transparency and soft edges.
    @Test func numbersAndBackIsTheSamePicture() throws {
        let l = try zoo.pixels()
        let d = PhotonDocument(canvas: zoo.canvas, layers: [l])
        let renderer = DocumentRenderer(package: zoo.package)
        let pass = DocumentRenderPass(renderer, d, scale: 1, prefixCache: false)
        let img = try #require(pass.content(l)).placed
        let back = pass.encode(pass.decode(img))
        #expect(ZooPixels.worst(ZooPixels.floats(pass.decode(img)), ZooPixels.floats(pass.decode(back))) < 2)      // within half-float steps near black
        withExtendedLifetime(renderer) {}
    }

    /// Reduce Noise and the others leave nothing past the layer's soft edge.
    @Test func filtersDontRingPastTheLayersEdge() throws {
        let sm = try ComposeZoo(.legacy)
        for k in [SmartFilterKind.reduceNoise, .surfaceBlur, .smartSharpen] {
            var l = try sm.photo(); l.filters = [SmartFilter(k)]
            var d = sm.document([l])
            let live = ZooPixels.shown(d, DocumentRenderer(package: sm.package))
            try LayerRasterize.content(l.id, in: &d, renderer: DocumentRenderer(package: sm.package))
            #expect(ZooPixels.worst(live, ZooPixels.shown(d, DocumentRenderer(package: sm.package))) < 3, "\(k)")
        }
    }
}
