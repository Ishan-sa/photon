import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// `DocKernels.constant` (solid-colour fill layers, transparent pattern fallback) must stay inside its
/// extent, and inside any crop of it, when composited over something larger: the artboard code
/// reported it spilling past a crop.
struct DocKernelsConstantTests {
    /// Encoded RGBA at (x, y), top-left origin, of `img` rendered over its own extent.
    func px(_ img: CIImage, _ x: Int, _ y: Int) -> [Float] {
        let p = TestImages.pixels(img)
        let i = (y * p.w + x) * 4
        return Array(p.p[i..<(i + 4)])
    }

    let canvas = CGRect(x: 0, y: 0, width: 40, height: 40)
    var blue: CIImage { DocKernels.constant(0, 0, 1, extent: canvas) }

    @Test func constantStaysInsideItsExtent() {
        let red = DocKernels.constant(1, 0, 0, extent: CGRect(x: 10, y: 10, width: 10, height: 10))
        let out = red.composited(over: blue).cropped(to: canvas)
        // y is top-left in px(): CI's (15, 15) is row 40 - 1 - 15 = 24
        #expect(px(out, 15, 24)[0] > 0.9)
        #expect(px(out, 30, 5)[0] < 0.01)
        #expect(px(out, 30, 5)[2] > 0.9)
    }

    @Test func croppedConstantStaysInsideTheCrop() {
        let red = DocKernels.constant(1, 0, 0, extent: canvas).cropped(to: CGRect(x: 10, y: 10, width: 10, height: 10))
        #expect(red.extent == CGRect(x: 10, y: 10, width: 10, height: 10))
        let out = red.composited(over: blue).cropped(to: canvas)
        #expect(px(out, 15, 24)[0] > 0.9)
        #expect(px(out, 30, 5)[0] < 0.01)
        #expect(px(out, 30, 5)[2] > 0.9)
        // over transparency too: nothing outside the crop
        let alone = red.composited(over: CIImage(color: .clear).cropped(to: canvas)).cropped(to: canvas)
        #expect(px(alone, 30, 5)[3] < 0.01)
        #expect(px(alone, 2, 37)[3] < 0.01)
    }

    @Test func transparentConstantAddsNothing() {
        let none = DocKernels.constant(0, 0, 0, 0, extent: canvas).cropped(to: CGRect(x: 0, y: 0, width: 20, height: 40))
        let out = none.composited(over: blue).cropped(to: canvas)
        #expect(px(out, 5, 5)[2] > 0.9)
        #expect(px(out, 30, 5)[2] > 0.9)
    }

    /// A solid fill layer in a document cropped with Image ▸ Crop fills exactly the new canvas.
    @Test func solidFillLayerInACroppedDocument() throws {
        let package = DocumentPackage(directory: TestImages.dir().appendingPathComponent("Test.photon", isDirectory: true))
        try package.ensureFolders()
        let renderer = DocumentRenderer(package: package)
        let fill = DocLayer(.fill(FillContent(.solid(RGB(1, 0, 0)))), name: "Fill")
        let doc = PhotonDocument(canvas: DocCanvas(width: 60, height: 40), layers: [fill])
        let cropped = DocumentOps.crop(doc, to: CGRect(x: 10, y: 5, width: 30, height: 20))
        let img = renderer.render(cropped, scale: 1)
        #expect(img.extent.size == CGSize(width: 30, height: 20))
        let p = TestImages.pixels(img)
        for (x, y) in [(0, 0), (29, 19), (15, 10), (29, 0), (0, 19)] {
            let i = (y * p.w + x) * 4
            #expect(p.p[i] > 0.9 && p.p[i + 3] > 0.9, "(\(x), \(y))")
        }
        // the cropped render over a larger backdrop: red only inside the 30×20 canvas
        let backdrop = CIImage(color: CIColor(red: 0, green: 0, blue: 1)).cropped(to: CGRect(x: -20, y: -20, width: 70, height: 60))
        let over = img.composited(over: backdrop).cropped(to: backdrop.extent)
        let q = TestImages.pixels(over)
        func at(_ x: Int, _ y: Int) -> Float { q.p[(y * q.w + x) * 4] }
        #expect(at(5, 5) < 0.05)     // outside (top-left of the backdrop)
        #expect(at(65, 55) < 0.05)   // outside (bottom-right)
        #expect(at(30, 30) > 0.9)    // inside
    }
}
