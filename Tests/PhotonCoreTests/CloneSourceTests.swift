import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// Clone Source: strokes that copy from a scaled, turned or flipped source, or from another document.
@Suite struct CloneSourceTests {
    private func near(_ a: CGPoint, _ x: CGFloat, _ y: CGFloat, _ e: CGFloat = 1e-6) -> Bool { abs(a.x - x) < e && abs(a.y - y) < e }

    /// A 100 × 100 picture: a small red block with a blue one to its right, on white.
    private func picture() -> CIImage {
        func box(_ r: CGRect, _ c: CIColor) -> CIImage { CIImage(color: c).cropped(to: CGRect(x: r.minX, y: 100 - r.maxY, width: r.width, height: r.height)) }
        return box(CGRect(x: 10, y: 10, width: 10, height: 10), .red).composited(over: box(CGRect(x: 20, y: 10, width: 10, height: 10), .blue))
            .composited(over: CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 100, height: 100)))
    }
    private func at(_ i: CIImage, _ x: CGFloat, _ y: CGFloat) -> [Int] {
        var px = [UInt8](repeating: 0, count: 4)
        DocumentRenderer.context.render(i, toBitmap: &px, rowBytes: 4, bounds: CGRect(x: x, y: i.extent.height - 1 - y, width: 1, height: 1), format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.linearSRGB))
        return px.prefix(3).map { Int($0) > 200 ? 1 : Int($0) < 55 ? 0 : 9 }
    }
    private let red = [1, 0, 0], blue = [0, 0, 1], white = [1, 1, 1]

    private func stroke(_ turn: CloneTurn, from: CGPoint, to: CGPoint, size: Double = 60, image: (asset: String, size: CGSize)? = nil) -> RetouchStroke {
        let c = CGSize(width: 100, height: 100)
        var s = RetouchStroke(heal: false, stroke: BrushStroke(points: [CurvePoint(to.x / 100, to.y / 100)], size: size / 100, hardness: 1, flow: 1, opacity: 1),
                              dx: (from.x - to.x) / 100, dy: (from.y - to.y) / 100)
        s.from = turn.stored(source: from, target: to, canvas: c, from: image)
        return s
    }

    @Test func maps() {
        let s = CGPoint(x: 20, y: 30), t = CGPoint(x: 70, y: 80)
        #expect(near(s, 20, 30) && near(t.applying(CloneTurn().map(source: s, target: t)), 20, 30))
        // twice as big: 10 px from the target reads 5 px from the source
        #expect(near(CGPoint(x: 80, y: 80).applying(CloneTurn(scaleX: 2, scaleY: 2).map(source: s, target: t)), 25, 30))
        // flipped: right reads left
        #expect(near(CGPoint(x: 80, y: 80).applying(CloneTurn(scaleX: -1).map(source: s, target: t)), 10, 30))
        // a quarter clockwise: what was above the source is to the right of the target
        #expect(near(CGPoint(x: 80, y: 80).applying(CloneTurn(angle: 90).map(source: s, target: t)), 20, 20))
        // only moved: nothing extra to keep
        #expect(CloneTurn().stored(source: s, target: t, canvas: CGSize(width: 100, height: 100)) == nil)
        #expect(CloneTurn(angle: 360).isPlain && !CloneTurn(angle: 90).isPlain)
    }

    @Test func pixels() {
        let img = picture(), from = CGPoint(x: 20, y: 15), to = CGPoint(x: 65, y: 60)       // the line between red and blue
        func drawn(_ t: CloneTurn) -> CIImage { Retouch(strokes: [stroke(t, from: from, to: to)]).apply(to: img) }
        let plain = drawn(CloneTurn())
        #expect(at(plain, 60, 60) == red && at(plain, 70, 60) == blue && at(plain, 50, 60) == white && at(plain, 80, 60) == white)
        let big = drawn(CloneTurn(scaleX: 2, scaleY: 2))
        #expect(at(big, 50, 60) == red && at(big, 80, 60) == blue && at(big, 60, 52) == red)
        let flipped = drawn(CloneTurn(scaleX: -1))
        #expect(at(flipped, 60, 60) == blue && at(flipped, 70, 60) == red)
        let turned = drawn(CloneTurn(angle: 90))                                            // red was left: now above
        #expect(at(turned, 65, 55) == red && at(turned, 65, 65) == blue && at(turned, 55, 60) == white)
        #expect(at(turned, 15, 15) == red, "outside the stroke nothing changes")
    }

    @Test func anotherPicture() {
        let own = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 100, height: 100))
        let half = picture().transformed(by: CGAffineTransform(scaleX: 0.5, y: 0.5))          // 50 × 50: the line is at 10,7.5
        let s = stroke(CloneTurn(), from: CGPoint(x: 10, y: 7.5), to: CGPoint(x: 65, y: 60), image: ("other", CGSize(width: 50, height: 50)))
        let out = Retouch(strokes: [s]).apply(to: own, load: { $0 == "other" ? half : nil })
        #expect(at(out, 62, 60) == red && at(out, 67, 60) == blue && at(out, 72, 60) == white)
        // its file is gone: the picture stays as it was
        #expect(at(Retouch(strokes: [s]).apply(to: own), 62, 60) == white)
        // and the document keeps the file
        var d = PhotonDocument(canvas: DocCanvas(width: 100, height: 100), layers: [DocLayer(.adjustment(.retouch(Retouch(strokes: [s]))), name: "Retouch")])
        #expect(d.referencedFiles.contains("other"))
        d.layers = []
        #expect(!d.referencedFiles.contains("other"))
    }

    /// The canvas flipped, turned, scaled or cropped after the stroke: the same picture as before, remapped.
    @Test func canvasChanges() {
        let size = CGSize(width: 100, height: 100), from = CGPoint(x: 20, y: 15), to = CGPoint(x: 65, y: 60)
        let maps: [(CGAffineTransform, CGSize)] = [
            (CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: 100, ty: 0), size), (CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 100, ty: 0), size),
            (CGAffineTransform(scaleX: 2, y: 2), CGSize(width: 200, height: 200)), (CGAffineTransform(translationX: -5, y: -5), CGSize(width: 90, height: 80))]
        for t in [CloneTurn(scaleX: 2, scaleY: 1.5), CloneTurn(scaleX: -1, angle: 30)] {
            for image in [nil, (asset: "a", size: CGSize(width: 50, height: 40))] {
                let m = t.full(source: from, target: to, canvas: size, from: image)
                for (g, new) in maps {
                    let n = CanvasRemap(map: g, oldSize: size, newSize: new).normalised
                    let p = CGPoint(x: 0.6, y: 0.7), was = p.applying(m.transform), now = p.applying(n).applying(m.moved(n).transform)
                    let want = image == nil ? was.applying(n) : was
                    #expect(near(now, want.x, want.y), "\(t) \(g)")
                }
            }
        }
    }

    @Test func saved() throws {
        let a = stroke(CloneTurn(), from: .zero, to: CGPoint(x: 50, y: 50)), b = stroke(CloneTurn(angle: 20), from: .zero, to: CGPoint(x: 50, y: 50))
        let plain = try JSONEncoder().encode(a)
        #expect(!String(decoding: plain, as: UTF8.self).contains("from"))
        #expect(try JSONDecoder().decode(RetouchStroke.self, from: plain) == a)
        #expect(try JSONDecoder().decode(RetouchStroke.self, from: JSONEncoder().encode(b)) == b)
    }

    @Test func overlay() throws {
        let img = picture(), c = CGSize(width: 100, height: 100)
        let map = CloneTurn().full(source: CGPoint(x: 20, y: 15), target: CGPoint(x: 65, y: 60), canvas: c)
        let o = try #require(CloneOverlay.picture(source: img, base: img, map: map, canvas: c, area: CGRect(x: 55, y: 50, width: 20, height: 20), scale: 2))
        #expect(o.extent == CGRect(x: 110, y: 60, width: 40, height: 40))
        #expect(CloneOverlay.picture(source: img, base: img, map: map, canvas: c, area: CGRect(x: 200, y: 0, width: 20, height: 20), scale: 1) == nil)
        // Difference of a picture with itself in the same place is black
        let still = CloneTurn().full(source: .zero, target: .zero, canvas: c)
        let d = try #require(CloneOverlay.picture(source: img, base: img, map: still, canvas: c, area: CGRect(origin: .zero, size: c), scale: 1, blend: .difference))
        #expect(at(d, 50, 50) == [0, 0, 0] && at(d, 15, 15) == [0, 0, 0])
        let i = try #require(CloneOverlay.picture(source: img, base: img, map: still, canvas: c, area: CGRect(origin: .zero, size: c), scale: 1, invert: true))
        #expect(at(i, 50, 50) == [0, 0, 0] && at(i, 15, 15) == [0, 1, 1])
    }
}
