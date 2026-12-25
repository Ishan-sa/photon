import CoreGraphics
import Foundation
import Testing
@testable import PhotonCore

/// Colours brighter than white in 32 Bits/Channel documents.
struct ColorIntensityTests {
    let base: FloatDocumentTests
    init() throws { base = try FloatDocumentTests() }

    static let spaces: [DocColorSpace] = [.sRGB, .displayP3, .adobeRGB, .proPhotoRGB]

    @Test(arguments: spaces) func stopsDoubleTheLightAndComeApartAgain(_ space: DocColorSpace) {
        let c = DocumentPixels.compositorColor(RGB(1, 0.6, 0.2), from: space), l = DocumentPixels.lightNumbers(c, in: space)
        for stops in [0.0, 1, 2.5, 6] {
            let up = ColorIntensity.apply(stops, to: c, in: space), u = DocumentPixels.lightNumbers(up, in: space), k = pow(2, stops)
            #expect(base.close([u.r, u.g, u.b], [l.r * k, l.g * k, l.b * k], 0.002))
            let back = ColorIntensity.split(up, in: space)
            #expect(abs(back.stops - stops) < 0.01 && abs(back.color.r - c.r) < 0.005 && abs(back.color.g - c.g) < 0.005 && abs(back.color.b - c.b) < 0.005, "\(back)")
        }
        // darker is only a darker colour
        let down = ColorIntensity.apply(-2, to: c, in: space)
        #expect(ColorIntensity.split(down, in: space).stops == 0 && abs(DocumentPixels.lightNumbers(down, in: space).r - l.r / 4) < 0.002)
        // the most colourful numbers of the profile aren't "bright"
        #expect(ColorIntensity.split(DocumentPixels.compositorColor(RGB(0, 1, 0), from: space), in: space).stops == 0)
    }

    @Test func colourWithStopsIsRead() {
        func p(_ s: String) -> String { ColorIntensity.parse(s).map { "\($0.color)|\($0.stops)" } ?? "nil" }
        #expect(p("#ffcc00+2.5") == "#ffcc00|2.5" && p("ffcc00-1") == "ffcc00|-1.0" && p("white+3") == "white|3.0" && p("lab(50/20/-30)+1") == "lab(50/20/-30)|1.0")
        #expect(p("#ffcc00") == "nil" && p("lab(50/20/-30)") == "nil" && p("") == "nil" && p("+2") == "nil" && p("#fff+two") == "nil")
    }

    /// Every way a colour reaches the pixels keeps its light.
    @Test(arguments: [DocColorSpace.sRGB, .proPhotoRGB]) func brightColoursReachThePixels(_ space: DocColorSpace) throws {
        let c = ColorIntensity.apply(3, to: DocumentPixels.compositorColor(RGB(1, 0.5, 0.25), from: space), in: space)
        let l = DocumentPixels.lightNumbers(c, in: .sRGB), want = [l.r, l.g, l.b, 1]
        func near(_ d: PhotonDocument, _ n: String) { let got = base.at(d, 32, 32); #expect(base.close(got, want, 0.02), "\(n): \(got) \(want)") }

        near(base.doc([base.fill(c)], space, w: 64, h: 64), "fill layer")
        near(base.doc([DocLayer(.shape(ShapeContent(path: .rectangle(CGRect(x: 0, y: 0, width: 60, height: 60)), fill: FillContent(.solid(c)), transform: LayerTransform(x: 32, y: 32))), name: "S")],
                      space, w: 64, h: 64), "shape")
        var g = GradientFill(); g.stops = [GradientStop(0, c), GradientStop(1, c)]
        near(base.doc([DocLayer(.fill(FillContent(.gradient(g))), name: "G")], space, w: 64, h: 64), "gradient layer")
        var run = TextRun("■"); run.size = 120; run.color = c
        near(base.doc([DocLayer(.text(TextContent(runs: [run], transform: LayerTransform(x: 32, y: 32))), name: "T")], space, w: 64, h: 64), "text")

        func painted(_ items: (PhotonDocument, DocLayer) -> [PaintItem]) -> PhotonDocument {
            var d = base.doc([], space, w: 64, h: 64)
            d.layers = [DocLayer(.paint(PaintContent(width: 64, height: 64, transform: .centred(in: d.canvas))), name: "P")]
            for i in items(d, d.layers[0]) { _ = PaintOps.append(i, to: d.layers[0].id, in: &d) }
            return d
        }
        let line = [CGPoint(x: 10, y: 32), CGPoint(x: 54, y: 32)]
        near(painted { d, l in [.stroke(PaintOps.stroke(line, layer: l, in: d, color: c, diameter: 40, hardness: 1, opacity: 1, flow: 1, spacing: nil, aliased: false, erase: false, clip: nil))] }, "brush")
        near(painted { d, l in [.stroke(PaintOps.stroke(line, layer: l, in: d, color: c, diameter: 40, hardness: 1, opacity: 1, flow: 1, spacing: nil, aliased: true, erase: false, clip: nil))] }, "pencil")
        near(painted { d, l in [.gradient(PaintOps.gradient(g, from: line[0], to: line[1], layer: l, in: d, opacity: 1, area: nil))] }, "gradient tool")
        near(painted { _, _ in [.fill(PaintFill(color: c, area: Mask(base: 1), opacity: 1))] }, "bucket")
    }
}
