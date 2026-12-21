import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// An 8-bit stand-in for an AI engine (LaMa, a cloud model): fills each row of the hole by
/// interpolating between the known pixels left and right of it, in the 8-bit numbers it was given,
/// and answers in 8 bits. A smooth ramp comes back as 1/255 stairs, colours outside 0…1 clipped.
struct StairsEngine: InpaintEngine {
    let id = "stairs", name = "Stairs", acceptsPrompt = false
    var workingSize = 2048
    let needsExactSize = false
    func inpaint(image: CGImage, mask: CGImage, prompt: String?) async throws -> CGImage {
        let w = image.width, h = image.height
        var img = CAImage(cgImage: image)
        let m = CAMask.from(cgImage: mask, width: w, height: h)
        for y in 0..<h {
            var x = 0
            while x < w {
                guard m[y * w + x] > 0.5 else { x += 1; continue }
                var e = x
                while e < w, m[y * w + e] > 0.5 { e += 1 }
                let l = max(0, x - 1), r = min(w - 1, e)
                for xx in x..<e {
                    let t = Float(xx - l) / Float(max(1, r - l))
                    for c in 0..<3 { img.rgb[(y * w + xx) * 3 + c] = img.rgb[(y * w + l) * 3 + c] * (1 - t) + img.rgb[(y * w + r) * 3 + c] * t }
                }
                x = e
            }
        }
        return img.cgImage()!      // 8 bits
    }
}

/// AI fills at the picture's own precision.
struct RemoveDepthTests {
    let ca = ContentAwareDepthTests()

    // MARK: Content-Aware Fill with an AI engine

    func aiFill(format: DocPixelFormat) async throws -> [(Double, Double, Double)] {
        let p = try ca.tempPackage()
        var d = try ca.scene(p)
        let r = DocumentRenderer(package: p)
        let sel = DocumentSelection.rect(CGRect(x: 90, y: 30, width: 60, height: 30), canvas: d.size)
        let comp = ContentAwareDocument.composite(d, upTo: nil, renderer: r)
        let grey = ContentAwareDocument.selectionImage(sel, doc: d, package: p)
        let plan = try ContentAwareFillOp.plan(selection: grey, canvas: d.size, settings: .init(), maxEdge: 400, composite: comp, format: format)
        let res = try await ContentAwareFillOp.fill(plan, composite: comp, settings: .init(), engine: StairsEngine(), format: format)
        try ContentAwareDocument.applyFill(res.patch, selection: sel, output: .newLayer, active: d.layers.last?.id, in: &d, renderer: r)
        return ca.numbers(d, r, CGRect(x: 80, y: 45, width: 80, height: 1))
    }

    @Test func contentAwareFillWithAnAIEngineIsRebasedOnTheFullPrecisionPicture() async throws {
        let row = try await aiFill(format: DocPixelFormat(space: .proPhotoRGB, bits: 16))
        let l = ca.levels(Array(row[12..<68]))
        #expect(l.fine > 3 * l.eight, "inside the fill: \(l.fine) fine levels for \(l.eight) 8-bit ones")
        for (i, v) in row.enumerated() {
            let truth = 0.40 + 0.05 * Double(80 + i) / 239
            #expect(abs(v.0 - truth) < 1.2 / 255, "x \(80 + i): \(v.0) vs \(truth)")
        }
        // the old 8-bit answer: stairs (proves the test can tell)
        let old = try await aiFill(format: .legacy)
        let lo = ca.levels(Array(old[12..<68]))
        #expect(lo.fine < 2 * lo.eight, "8-bit: \(lo.fine) fine levels for \(lo.eight) 8-bit ones")
    }

    // MARK: The pieces

    @Test func dequantizingTurnsStairsBackIntoARampAndKeepsEdges() {
        let w = 400, h = 8
        var img = CAImage(width: w, height: h)
        for y in 0..<h { for x in 0..<w {
            let v: Float = x < 300 ? 0.3 + 0.02 * Float(x) / 299 : 0.9          // a slow ramp, then an edge
            for c in 0..<3 { img.rgb[(y * w + x) * 3 + c] = (v * 255).rounded() / 255 }
        } }
        let d = PreciseInpaint.dequantize(img)
        var worst: Float = 0
        for x in 40..<260 { worst = max(worst, abs(d.rgb[(4 * w + x) * 3] - (0.3 + 0.02 * Float(x) / 299))) }
        #expect(worst < 0.6 / 255, "the ramp is back within \(worst * 255)/255")
        #expect(abs(d.rgb[(4 * w + 310) * 3] - 0.9) < 0.51 / 255, "the edge stays")
    }
}
