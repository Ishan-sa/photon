import CoreGraphics
import Foundation
@testable import PhotonCore
import Testing

/// Type along a path and type inside a shape.
@Suite struct TypePathTests {
    func content(_ s: String, size: Double = 40, _ change: (inout TextRun) -> Void = { _ in }) -> TextContent {
        var r = TextRun(s); r.size = size; change(&r)
        return TextContent(runs: [r], transform: LayerTransform(x: 0, y: 0))
    }
    let circle = VectorPath.ellipse(in: CGRect(x: 100, y: 100, width: 400, height: 400))
    let line = VectorPath.polygon([CGPoint(x: 50, y: 300), CGPoint(x: 850, y: 300)], closed: false)

    func onCircle(_ s: String = "Around the circle", flipped: Bool = false) -> TextContent {
        var t = content(s)
        t.setCanvasPath(circle)
        t.startPath(at: 0)
        t.path?.flipped = flipped
        return t
    }
    func near(_ a: CGPoint, _ b: CGPoint, _ d: CGFloat = 0.5) -> Bool { a.distance(to: b) < d }

    // MARK: The path

    @Test func thePathStaysWhereItIsOnTheCanvas() throws {
        var t = content("Hi")
        t.transform.rotation = 30; t.transform.scaleX = 1.5; t.transform.scaleY = 0.5
        t.setCanvasPath(circle)
        let back = try #require(t.canvasPath)
        #expect(zip(back.subpaths[0].nodes, circle.subpaths[0].nodes).allSatisfy { near($0.anchor, $1.anchor, 0.01) && near($0.outHandle, $1.outHandle, 0.01) })
        #expect(abs(t.path!.path.bounds.minX) < 0.001 && abs(t.path!.path.bounds.minY) < 0.001)
    }

    @Test func rulerMeasuresAndFindsPlaces() {
        let r = PathRuler(circle.subpaths[0])
        #expect(abs(r.length - 2 * .pi * 200) < 1.5, "\(r.length)")
        #expect(abs(r.distance(at: 1) - r.length / 4) < 0.5)
        #expect(abs(r.param(at: r.length / 2) - 2) < 0.01)
        #expect(near(r.point(at: r.length / 4).point, CGPoint(x: 500, y: 300)))
        #expect(abs(r.point(at: r.length / 4).angle - .pi / 2) < 0.02)
        let n = r.nearest(to: CGPoint(x: 300, y: 80))
        #expect(abs(n.away - 20) < 0.1 && min(n.distance, r.length - n.distance) < 1)
        #expect(abs(r.distance(at: 5) - r.length * 1.25) < 1)       // round again
    }

    // MARK: Letters along it

    @Test func onAStraightLineItIsOrdinaryType() {
        var t = content("Straight")
        t.setCanvasPath(line)
        let on = TypeLayout(t, ppi: 72), plain = TypeLayout(content("Straight"), ppi: 72)
        let a = on.outline().applying(t.transform.affine(content: on.size)).bounds, b = plain.outline().bounds
        #expect(abs(a.width - b.width) < 0.1 && abs(a.height - b.height) < 0.1)
        #expect(abs(a.minX - (50 + b.minX)) < 0.1, "starts at the path's start")
        #expect(abs(a.maxY - (300 + b.maxY - plain.lines[0].baseline)) < 0.6, "stands on the path: \(a)")
        #expect(!on.overflows)
    }

    @Test func lettersStandOutsideAClockwiseCircleAndFlipInside() {
        func radii(_ t: TextContent) -> (CGFloat, CGFloat) {
            let lay = TypeLayout(t, ppi: 72)
            let p = lay.outline().applying(t.transform.affine(content: lay.size))
            let r = p.subpaths.flatMap(\.nodes).map { hypot($0.anchor.x - 300, $0.anchor.y - 300) }
            return (r.min()!, r.max()!)
        }
        let (out0, out1) = radii(onCircle("HHHH")), (in0, in1) = radii(onCircle("HHHH", flipped: true))
        #expect(out0 > 198 && out0 < 202 && out1 > 225 && out1 < 240, "\(out0) \(out1)")
        #expect(in1 < 203 && in1 > 198 && in0 < 175 && in0 > 160, "\(in0) \(in1)")
    }

    @Test func flippedRunsTheOtherWay() {
        let a = TypeLayout(onCircle("Abc"), ppi: 72), b = TypeLayout(onCircle("Abc", flipped: true), ppi: 72)
        #expect(a.caret(at: 3).1.x > a.caret(at: 0).1.x + 20)
        #expect(b.caret(at: 3).1.x < b.caret(at: 0).1.x - 20)
    }

    @Test func alignmentWorksBetweenTheMarks() {
        func ends(_ al: TextAlignment) -> (CGFloat, CGFloat) {
            var t = content("Word")
            t.setCanvasPath(line)
            t.paragraphs[0].alignment = al
            let l = TypeLayout(t, ppi: 72)
            return (l.caret(at: 0).0.x, l.caret(at: 4).0.x)
        }
        let l = ends(.left), c = ends(.center), r = ends(.right)
        #expect(abs(l.0) < 0.01 && abs(r.1 - 800) < 0.5)
        #expect(abs((c.0 + c.1) / 2 - 400) < 0.5)
    }

    @Test func trackingAndBaselineShift() {
        func t(_ f: (inout TextRun) -> Void) -> TypeLayout { var t = content("Type", size: 40, f); t.setCanvasPath(line); return TypeLayout(t, ppi: 72) }
        let plain = t { _ in }, tracked = t { $0.tracking = 200 }, up = t { $0.baselineShift = 12 }
        #expect(abs(tracked.caret(at: 4).0.x - plain.caret(at: 4).0.x - 4 * 0.2 * 40) < 0.5)
        #expect(abs(plain.outline().bounds.minY - up.outline().bounds.minY - 12) < 0.01)
    }

    @Test func whatDoesNotFitIsHidden() {
        var t = content("A line that is far too long for this short path")
        t.setCanvasPath(.polygon([.zero, CGPoint(x: 200, y: 0)], closed: false))
        let l = TypeLayout(t, ppi: 72)
        #expect(l.overflows)
        #expect(l.outline().bounds.maxX <= 201)
        #expect(!TypeLayout(onCircle(), ppi: 72).overflows)
        // a return ends the line on a path
        let two = TypeLayout(onCircle("One\nTwo"), ppi: 72)
        #expect(two.overflows && two.lines.map(\.visible) == [true, false])
    }

    @Test func caretAndClickAgree() {
        for t in [onCircle(), onCircle(flipped: true)] {
            let l = TypeLayout(t, ppi: 72)
            for i in 0...l.length {
                let c = l.caret(at: i)
                #expect(l.index(at: CGPoint(x: c.1.x * 0.7 + c.0.x * 0.3, y: c.1.y * 0.7 + c.0.y * 0.3)) == i)
            }
            #expect(l.selectionShapes(NSRange(location: 0, length: 6)).count == 6)
        }
    }

    @Test func verticalTypeFollowsThePathToo() {
        var t = content("VERT")
        t.orientation = .vertical
        t.setCanvasPath(.polygon([.zero, CGPoint(x: 0, y: 400)], closed: false))
        let l = TypeLayout(t, ppi: 72), b = l.outline().bounds
        // down a downward path the letters stand upright, centred on it, one em each
        #expect(abs(b.midX) < 3 && b.minY >= 0 && b.maxY < 165 && b.height > 130, "\(b)")
    }

    // MARK: The marks

    @Test func marksMoveAndStop() throws {
        var t = content("Hello")
        t.setCanvasPath(line)
        t.movePathMark(start: true, to: 0.25)
        #expect(t.path!.start == 0.25 && t.path!.end == 1)
        t.movePathMark(start: false, to: 0.1)
        #expect(t.path!.end > 0.25 && t.path!.end < 0.26, "they don't pass each other")
        t.movePathMark(start: false, to: 0.75)
        t.slidePath(by: 1000)
        #expect(abs(t.path!.start - 0.5) < 1e-6 && abs(t.path!.end - 1) < 1e-6, "stops at the end, as long as before")
        let l = TypeLayout(t, ppi: 72), m = try #require(l.pathMarks)
        #expect(near(m.start.0, CGPoint(x: 400, y: 0)) && near(m.end.0, CGPoint(x: 800, y: 0)) && near(m.middle.0, CGPoint(x: 600, y: 0)))
        // round a circle: all the way from the click, and it may slide any distance
        var c = onCircle()
        c.startPath(at: 1.5)
        #expect(c.path!.start == 1.5 && c.path!.end == 5.5)
        c.slidePath(by: PathRuler(c.path!.line!).length * 0.75)
        #expect(abs(c.path!.start - 0.5) < 0.02 && abs(c.path!.end - c.path!.start - 4) < 1e-6)
        c.movePathMark(start: false, to: 0.25)
        #expect(c.path!.end > c.path!.start && c.path!.end - c.path!.start < 4)
    }

    @Test func draggingTheTextMovesTheMarkItLeansOn() {
        func moved(_ al: TextAlignment, _ d: CGFloat, flipped: Bool = false) -> (Double, Double) {
            var t = content("Hello")
            t.setCanvasPath(line); t.paragraphs[0].alignment = al; t.path?.flipped = flipped
            t.slidePath(by: d)
            return (t.path!.start * 800, t.path!.end * 800)
        }
        #expect(moved(.left, 100) == (100, 800) && moved(.left, -100) == (0, 800))
        #expect(moved(.right, -100) == (0, 700) && moved(.left, -100, flipped: true) == (0, 700))
        #expect(moved(.center, 50) == (100, 800) && moved(.center, -50) == (0, 700))
    }

    @Test func textFollowsTheEditedPath() throws {
        var t = onCircle("Follow")
        t.startPath(at: 2)
        var p = try #require(t.canvasPath)
        PathEditing.moveAnchors(&p, [PathAnchorRef(0, 2)], by: CGPoint(x: 0, y: 120))
        t.setCanvasPath(p)
        #expect(t.path!.start == 2 && t.path!.end == 6)
        let l = TypeLayout(t, ppi: 72)
        #expect(near(l.pathMarks!.start.0.applying(t.transform.affine(content: l.size)), CGPoint(x: 300, y: 620)))
        // an anchor added before the mark: the text stays where it was
        PathEditing.insertAnchor(&p, subpath: 0, segment: 0, t: 0.5)
        t.setCanvasPath(p)
        #expect(abs(t.path!.start - 3) < 0.02 && abs(t.path!.end - t.path!.start - 5) < 1e-6)
    }

    // MARK: Inside a shape

    let words = Array(repeating: "wrap these words inside", count: 12).joined(separator: " ")

    @Test func linesStayInsideTheShape() {
        var t = content(words, size: 20)
        t.setCanvasPath(circle, kind: .inside)
        #expect(t.isInShape && t.boxWidth == 400 && t.boxHeight == 400)
        let l = TypeLayout(t, ppi: 72)
        let vis = l.lines.filter(\.visible)
        #expect(vis.count > 8)
        // every letter is inside the circle (a pixel for side bearings)
        for q in l.outline().subpaths.flatMap(\.nodes) { #expect(hypot(q.anchor.x - 200, q.anchor.y - 200) < 201.5) }
        // lines are longer in the middle than at the top
        #expect(vis[vis.count / 2].rect.width > vis[0].rect.width * 1.5)
        // all of the text is in some line, once
        #expect(l.lines.reduce(0) { $0 + $1.range.length } == l.length)
    }

    @Test func aRectangleIsAPlainBox() {
        var t = content(words, size: 20), box = t
        t.setCanvasPath(.rectangle(CGRect(x: 0, y: 0, width: 300, height: 250)), kind: .inside)
        box.boxWidth = 300; box.boxHeight = 250
        let a = TypeLayout(t, ppi: 72), b = TypeLayout(box, ppi: 72)
        #expect(a.lines.filter(\.visible).map(\.range) == b.lines.filter(\.visible).map(\.range))
        #expect(a.overflows == b.overflows)
        #expect(zip(a.lines, b.lines).filter { $0.0.visible }.allSatisfy { abs($0.0.baseline - $0.1.baseline) < 0.01 && abs($0.0.rect.minX - $0.1.rect.minX) < 0.01 })
    }

    @Test func aGapSplitsTheLine() {
        // a U: two arms with a gap between them
        let u = VectorPath.polygon([CGPoint(x: 0, y: 0), CGPoint(x: 120, y: 0), CGPoint(x: 120, y: 200), CGPoint(x: 280, y: 200), CGPoint(x: 280, y: 0),
                                    CGPoint(x: 400, y: 0), CGPoint(x: 400, y: 400), CGPoint(x: 0, y: 400)])
        var t = content(words, size: 20)
        t.setCanvasPath(u, kind: .inside)
        let l = TypeLayout(t, ppi: 72)
        #expect(l.lines[0].baseline == l.lines[1].baseline && l.lines[1].rect.minX >= 280 && l.lines[0].rect.maxX <= 125)
        // a click in the right arm lands in its text
        let r = l.lines[1]
        #expect(NSLocationInRange(l.index(at: CGPoint(x: r.rect.minX + 20, y: r.rect.midY)), r.range))
    }

    @Test func boxHandlesReshapeTheShape() {
        var t = content(words, size: 16)
        t.setCanvasPath(circle, kind: .inside)
        t.boxWidth = 800
        let l = TypeLayout(t, ppi: 72)
        #expect(l.size == CGSize(width: 800, height: 400) && t.contentPath!.bounds.width == 800)
        #expect(l.lines.filter(\.visible).contains { $0.rect.width > 500 })
    }

    @Test func verticalTypeInsideAShape() {
        var t = content(words, size: 20)
        t.orientation = .vertical
        t.setCanvasPath(circle, kind: .inside)
        let l = TypeLayout(t, ppi: 72)
        #expect(l.lines.filter(\.visible).count > 8 && l.lines[1].rect.minX < l.lines[0].rect.minX)
        for q in l.outline().subpaths.flatMap(\.nodes) { #expect(hypot(q.anchor.x - 200, q.anchor.y - 200) < 206) }
    }

    // MARK: Files and drawing

    @Test func savedAndReadBackAndOldTextIsWrittenAsBefore() throws {
        let t = onCircle(flipped: true)
        let back = try JSONDecoder().decode(TextContent.self, from: JSONEncoder().encode(t))
        #expect(back == t)
        let plain = String(decoding: try JSONEncoder().encode(content("x")), as: UTF8.self)
        #expect(!plain.contains("\"path\""))
    }

    @Test func drawsTheLettersOnThePath() throws {
        let t = onCircle("HHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHH")
        let d = PhotonDocument(canvas: DocCanvas(width: 600, height: 600, ppi: 72), layers: [DocLayer(.text(t))])
        let img = DocumentRenderer(package: DocumentPackage(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))).render(d, scale: 1)
        let cg = try #require(DocumentRenderer.context.createCGImage(img, from: CGRect(x: 0, y: 0, width: 600, height: 600)))
        var px = [UInt8](repeating: 0, count: 600 * 600 * 4)
        let ctx = CGContext(data: &px, width: 600, height: 600, bitsPerComponent: 8, bytesPerRow: 2400, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: 600, height: 600))
        var inside = 0, ring = 0
        for y in 0..<600 { for x in 0..<600 where px[(y * 600 + x) * 4 + 3] > 128 {
            let r = hypot(Double(x) - 299.5, Double(y) - 299.5)
            if r > 199, r < 232 { ring += 1 } else { inside += 1 }
        } }
        #expect(ring > 5000 && inside < 20, "\(ring) on the ring, \(inside) off it")
    }

    @Test func imageSizeScalesThePath() {
        let d = PhotonDocument(canvas: DocCanvas(width: 600, height: 600, ppi: 72), layers: [DocLayer(.text(onCircle()))])
        let half = DocumentOps.resizeImage(d, width: 300, height: 300)
        guard case .text(let t) = half.layers[0].content else { return }
        #expect(near(t.canvasPath!.bounds.origin, CGPoint(x: 50, y: 50)) && abs(t.path!.path.bounds.width - 200) < 0.1)
    }

    @Test func leavingThePath() {
        let t = onCircle().withoutPath(ppi: 72)
        #expect(t.path == nil && !t.isParagraph)
    }
}
