import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// Layer ▸ Rasterize: Layer Style bakes effects into pixels, the other items turn kinds into pixels.
struct LayerRasterizeTests {
    let package: DocumentPackage
    let renderer: DocumentRenderer

    init() throws {
        package = DocumentPackage(directory: TestImages.dir().appendingPathComponent("Rasterize.photon", isDirectory: true))
        try package.ensureFolders()
        renderer = DocumentRenderer(package: package)
    }

    func doc() -> PhotonDocument {
        let canvas = DocCanvas(width: 80, height: 60, ppi: 72)
        var red = DocLayer(.shape(ShapeContent(path: .rectangle(CGRect(x: 0, y: 0, width: 30, height: 20)), fill: FillContent(.solid(RGB(1, 0, 0))),
                                               transform: LayerTransform(x: 40, y: 30))), name: "Red")
        var stroke = StyleStroke()
        stroke.width = 4
        stroke.color = RGB(0, 0, 1)
        red.styles = [.stroke(stroke)]
        red.fill = 0.5
        let fill = DocLayer(.fill(FillContent(.solid(RGB(0, 1, 0)))), name: "Green")
        return PhotonDocument(canvas: canvas, layers: [fill, red])
    }

    func id(_ d: PhotonDocument, _ n: String) -> UUID { d.allLayers.first { $0.name == n }!.id }

    func pixels(_ d: PhotonDocument) -> [UInt8] {
        TestImages.srgb8(renderer.render(d, scale: 1).cropped(to: CGRect(x: 0, y: 0, width: d.canvas.width, height: d.canvas.height))).p
    }

    @Test func kindsByName() {
        #expect(LayerRasterize.Kind.named("layer-style") == .layerStyle)
        #expect(LayerRasterize.Kind.named("style") == .layerStyle)
        #expect(LayerRasterize.Kind.named("fill-content") == .fillContent)
        #expect(LayerRasterize.Kind.named("All Layers") == .allLayers)
        #expect(LayerRasterize.Kind.fillContent.cliName == "fill-content")
    }

    @Test func layerStyleBakesEffectsAndFill() throws {
        var d = doc()
        let r = id(d, "Red")
        let before = pixels(d)
        #expect(LayerRasterize.applies(.layerStyle, to: d.layer(r)!))
        try LayerRasterize.run(.layerStyle, r, in: &d, renderer: renderer)
        let l = try #require(d.layer(r))
        guard case .paint = l.content else { Issue.record("not pixels: \(l.kindLabel)"); return }
        #expect(l.styles.isEmpty && l.fill == 1 && l.name == "Red")
        // the composite looks the same
        let after = pixels(d)
        #expect(zip(before, after).map { abs(Int($0) - Int($1)) }.max() ?? 99 <= 3)
        #expect(!LayerRasterize.applies(.layerStyle, to: l))
    }

    @Test func contentKindsBecomePixelsAndKeepStyles() throws {
        var d = doc()
        let g = id(d, "Green"), r = id(d, "Red")
        #expect(LayerRasterize.applies(.fillContent, to: d.layer(g)!))
        #expect(!LayerRasterize.applies(.fillContent, to: d.layer(r)!))
        let before = pixels(d)
        try LayerRasterize.run(.fillContent, g, in: &d, renderer: renderer)
        if case .paint = d.layer(g)!.content {} else { Issue.record("fill not rasterized") }
        try LayerRasterize.run(.layer, r, in: &d, renderer: renderer)
        let red = try #require(d.layer(r))
        if case .paint = red.content {} else { Issue.record("shape not rasterized") }
        #expect(!red.styles.isEmpty && red.fill == 0.5)        // Rasterize ▸ Layer keeps the styles
        let after = pixels(d)
        #expect(zip(before, after).map { abs(Int($0) - Int($1)) }.max() ?? 99 <= 3)
    }

    @Test func allLayersAndAdjustments() throws {
        var d = doc()
        d.layers.append(DocLayer(.adjustment(.invert), name: "Invert"))
        #expect(!LayerRasterize.applies(.layer, to: d.layer(id(d, "Invert"))!))
        let done = try LayerRasterize.run(.allLayers, nil, in: &d, renderer: renderer)
        #expect(done.count == 2)
        #expect(!LayerRasterize.canRasterize(.allLayers, nil, in: d))
    }
}
