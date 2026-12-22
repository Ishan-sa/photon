import CoreGraphics
import Foundation
import Testing
@testable import PhotonCore

private func near(_ a: Double, _ b: Double, _ e: Double = 0.001) -> Bool { abs(a - b) <= e }

@Suite struct RulerTests {
    @Test func aLineReadsAsInPhotoshop() {
        let r = RulerMeasure(CGPoint(x: 100, y: 200), CGPoint(x: 400, y: 100))
        #expect(r.size == CGSize(width: 300, height: -100))
        #expect(near(r.length, 316.2278))
        #expect(near(r.angle, 18.4349))                                       // up to the right: positive
        #expect(near(RulerMeasure(.zero, CGPoint(x: 10, y: 10)).angle, -45))
        #expect(near(RulerMeasure(.zero, CGPoint(x: -10, y: 0)).angle, 180))
        #expect(RulerMeasure(.zero, .zero).angle == 0)
        #expect(r.armLength == nil)
    }

    @Test func aProtractorReadsTheAngleBetweenItsLines() {
        let r = RulerMeasure(CGPoint(x: 50, y: 50), CGPoint(x: 150, y: 50), arm: CGPoint(x: 50, y: 10))
        #expect(near(r.angle, 90)); #expect(near(r.length, 100)); #expect(near(r.armLength ?? 0, 40)); #expect(r.size == nil)
        // across the ±180° seam
        let s = RulerMeasure(.zero, CGPoint(x: -100, y: 10), arm: CGPoint(x: -100, y: -10))
        #expect(near(s.angle, 2 * atan2(10, 100) * 180 / .pi))
    }

    @Test func levelingTurnsTheShorterWay() {
        #expect(near(RulerMeasure(.zero, CGPoint(x: 100, y: 10)).leveling, -5.7106))    // falls to the right: turned back
        #expect(near(RulerMeasure(CGPoint(x: 100, y: 10), .zero).leveling, -5.7106))    // whichever way it was drawn
        #expect(near(RulerMeasure(.zero, CGPoint(x: 10, y: 100)).leveling, 5.7106))     // nearly upright: made upright
        #expect(RulerMeasure(.zero, CGPoint(x: 100, y: 0)).leveling == 0)
    }

    @Test func shiftHoldsItTo45Degrees() {
        let o = CGPoint(x: 10, y: 10)
        #expect(RulerMeasure.constrained(CGPoint(x: 110, y: 20), from: o) == CGPoint(x: 110, y: 10))
        #expect(RulerMeasure.constrained(CGPoint(x: 15, y: -90), from: o) == CGPoint(x: 10, y: -90))
        #expect(RulerMeasure.constrained(CGPoint(x: 100, y: 90), from: o) == CGPoint(x: 100, y: 100))
        #expect(RulerMeasure.constrained(CGPoint(x: -90, y: 100), from: o) == CGPoint(x: -90, y: 110))
        #expect(RulerMeasure.constrained(CGPoint(x: -90, y: 12), from: o) == CGPoint(x: -90, y: 10))
    }

    @Test func arbitraryRotationKeepsAllOfThePicture() {
        let doc = PhotonDocument(canvas: DocCanvas(width: 1000, height: 600))
        let r = DocumentOps.arbitraryRotateRemap(doc, degrees: 10)
        #expect(r.newSize == CGSize(width: 1089, height: 765))
        // the corners just touch the sides; the centre stays the centre
        let c = [CGPoint(x: 0, y: 0), CGPoint(x: 1000, y: 0), CGPoint(x: 1000, y: 600), CGPoint(x: 0, y: 600)].map(r.point)
        #expect(near(Double(c.map(\.x).min() ?? 9), 0, 0.51) && near(Double(c.map(\.x).max() ?? 9), 1089, 0.51))
        #expect(near(Double(c.map(\.y).min() ?? 9), 0, 0.51) && near(Double(c.map(\.y).max() ?? 9), 765, 0.51))
        #expect(c[1].y > c[0].y)                                               // clockwise: the right side goes down
        let m = r.point(CGPoint(x: 500, y: 300))
        #expect(near(Double(m.x), 544.5) && near(Double(m.y), 382.5))
        // quarter turns are the exact ones
        for (deg, q) in [(90.0, 1), (-90, 3), (180, 2), (450, 1), (0, 0)] {
            #expect(DocumentOps.arbitraryRotateRemap(doc, degrees: deg) == DocumentOps.rotateRemap(doc, quarterTurns: q))
        }
    }

    @Test func theRulersLineEndsUpLevel() {
        let doc = PhotonDocument(canvas: DocCanvas(width: 1000, height: 600))
        for end in [CGPoint(x: 900, y: 173), CGPoint(x: 900, y: 40), CGPoint(x: 131, y: 580)] {
            let line = RulerMeasure(CGPoint(x: 100, y: 100), end)
            let after = line.mapped(DocumentOps.arbitraryRotateRemap(doc, degrees: line.leveling).point)
            #expect(min(abs(after.start.x - after.end.x), abs(after.start.y - after.end.y)) < 1e-6)
        }
    }

    @Test func straightenLayerTurnsTheLayerAlone() throws {
        var doc = PhotonDocument(canvas: DocCanvas(width: 1000, height: 600))
        var bg = DocLayer(.paint(PaintContent(width: 1000, height: 600, transform: LayerTransform(x: 500, y: 300))), name: "Background")
        bg.isBackground = true
        bg.locks.position = true
        let other = DocLayer(.paint(PaintContent(width: 100, height: 100, transform: LayerTransform(x: 200, y: 200))), name: "Other")
        doc.layers = [bg, other]
        let was = doc
        #expect(DocumentOps.turnLayers([bg.id], degrees: -5, in: &doc) == [bg.id])
        let l = try #require(doc.layer(bg.id)), t = try #require(l.content.transform)
        #expect(!l.isBackground && l.name == "Layer 0")
        #expect(near(t.rotation, -5) && near(t.x, 500) && near(t.y, 300))
        #expect(doc.canvas == was.canvas && doc.layer(other.id) == other)
        // a locked layer stays, and so does the document
        doc = was
        doc.update(other.id) { $0.locks.position = true }
        let locked = doc
        #expect(DocumentOps.turnLayers([other.id], degrees: 5, in: &doc).isEmpty && doc == locked)
    }
}
