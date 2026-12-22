import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// Image ▸ Calculations.
struct CalculationsTests {
    let base: ApplyImageTests
    init() throws { base = try ApplyImageTests() }

    func value(_ b: SelectionBitmap, _ x: Int, _ y: Int) -> Int { Int(b[x, y]) }

    /// Red × the negative of Green, in the document's own numbers whatever its profile.
    @Test(arguments: DocColorSpace.allCases) func blendsTwoChannelsInTheDocumentsNumbers(_ space: DocColorSpace) throws {
        let canvas = DocCanvas(width: 20, height: 10, colorSpace: space, bitDepth: 16)
        let l = try base.layer(canvas, "Photo") { x, y in (Float(x) / 19, Float(y) / 9, 0.4) }
        let d = PhotonDocument(canvas: canvas, layers: [l]), o = ApplyImage.Origin(d, base.renderer)
        var c = Calculations()
        c.source1.channel = .red; c.source2.channel = .green; c.source2.invert = true
        let b = c.values(try c.inputs(o, o))
        for (x, y) in [(0, 0), (19, 0), (10, 4), (15, 7), (19, 9)] {
            let want = Double(x) / 19 * (1 - Double(y) / 9) * 255
            #expect(abs(Double(value(b, x, y)) - want) <= 1, "\(space) \(x),\(y): \(value(b, x, y)) for \(want)")
        }
        // Source 1 is the one on top: Normal gives it, at 0 % Source 2
        c.blending = .mode(.normal)
        #expect(abs(value(c.values(try c.inputs(o, o)), 10, 4) - Int((10.0 / 19 * 255).rounded())) <= 1)
        c.opacity = 0
        #expect(abs(value(c.values(try c.inputs(o, o)), 10, 4) - Int((5.0 / 9 * 255).rounded())) <= 1)
        c.opacity = 100; c.blending = .subtract; c.scale = 2; c.offset = 128         // Source 2 − Source 1
        #expect(abs(Double(value(c.values(try c.inputs(o, o)), 10, 4)) - ((5.0 / 9 - 10.0 / 19) / 2 * 255 + 128)) <= 1)
    }

    /// Gray of a neutral is its own number, and an empty part of a layer is white; its Transparency is black there.
    @Test func grayAndEmptyParts() throws {
        let canvas = DocCanvas(width: 20, height: 10, colorSpace: .displayP3, bitDepth: 16)
        let l = try base.layer(canvas, "Half", alpha: { x, _ in x < 10 ? 1 : 0 }) { _, _ in (0.4, 0.4, 0.4) }
        let o = ApplyImage.Origin(PhotonDocument(canvas: canvas, layers: [l]), base.renderer)
        var c = Calculations()
        c.source1.layer = l.id; c.source2 = c.source1; c.blending = .mode(.normal)
        var b = c.values(try c.inputs(o, o))
        #expect(abs(value(b, 4, 4) - 102) <= 1 && value(b, 15, 4) == 255)
        c.source1.invert = true
        b = c.values(try c.inputs(o, o))
        #expect(abs(value(b, 4, 4) - 153) <= 1 && value(b, 15, 4) == 0)
        c.source1.invert = false; c.source1.channel = .transparency
        b = c.values(try c.inputs(o, o))
        #expect(value(b, 4, 4) == 255 && value(b, 15, 4) == 0)
    }

    /// The mask keeps Source 2 where it's black, and the result works as a channel, a selection and a document.
    @Test(arguments: [DocColorSpace.sRGB, .adobeRGB]) func maskAndResults(_ space: DocColorSpace) throws {
        let canvas = DocCanvas(width: 20, height: 10, colorSpace: space, bitDepth: 8)
        let l = try base.layer(canvas, "Photo") { _, _ in (0.8, 0.2, 0.5) }
        var d = PhotonDocument(canvas: canvas, layers: [l])
        let half = NamedSelection(name: "Alpha 1", mask: DocumentSelection.rect(CGRect(x: 0, y: 0, width: 10, height: 10), canvas: d.size))
        d.savedSelections = [half]
        let o = ApplyImage.Origin(d, base.renderer)
        var c = Calculations()
        c.source1.channel = .red; c.source2.channel = .green; c.blending = .mode(.normal); c.mask = .init(channel: .saved(half.id))
        let i = try c.inputs(o, o), b = c.values(i)
        #expect(abs(value(b, 4, 5) - 204) <= 1 && abs(value(b, 15, 5) - 51) <= 1)
        #expect(Calculations.channelName(in: d) == "Alpha 2")
        // read back as a channel it has the same values
        let made = NamedSelection(name: "Made", mask: try c.selection(i, into: base.package))
        d.savedSelections.append(made)
        var again = Calculations()
        again.source1.channel = .saved(made.id); again.source2.channel = .saved(made.id); again.blending = .mode(.normal)
        let back = ApplyImage.Origin(d, base.renderer)
        #expect(again.values(try again.inputs(back, back)) == b)
        // and as a document, grey with those numbers
        let pkg = DocumentPackage(directory: TestImages.dir().appendingPathComponent("Result.photon", isDirectory: true))
        let new = try c.document(i, like: d, into: pkg)
        #expect(new.canvas == d.canvas && new.layers.count == 1 && new.layers[0].isBackground)
        let img = DocumentRenderer(package: pkg).render(new, scale: 1)
        let px = CAImage(ciImage: img, rect: img.extent, format: DocPixelFormat(space: space, bits: 16))
        for (x, v) in [(4, Float(0.8)), (15, 0.2)] { for k in 0..<3 { #expect(abs(px.rgb[(5 * 20 + x) * 3 + k] - v) < 0.005) } }
    }

    @Test func needsTheSameSize() throws {
        let a = PhotonDocument(canvas: DocCanvas(width: 20, height: 10)), b = PhotonDocument(canvas: DocCanvas(width: 21, height: 10))
        #expect(throws: ApplyImage.Failure.self) { _ = try Calculations().inputs(.init(a, base.renderer), .init(b, base.renderer)) }
        #expect(!Calculations.blendings.flatMap { $0 }.contains(.mode(.darkerColor)))
    }
}
