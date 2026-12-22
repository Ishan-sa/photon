import CoreGraphics
import Foundation
import Testing
@testable import PhotonCore

@Suite struct SmartGuidesTests {
    let a = CGRect(x: 100, y: 100, width: 100, height: 80), b = CGRect(x: 300, y: 110, width: 60, height: 60)
    private func snap(_ d: CGPoint, _ box: CGRect, _ boxes: [CGRect], xs: [Double] = [], spacing: Bool = true, t: Double = 5, x: Bool = true) -> CGPoint {
        SmartGuides.snap(d, box: box, to: .init(xs: xs, boxes: boxes, spacing: spacing), threshold: t, x: x)
    }

    @Test func edgesLandOnEdgesAndCentresOnCentres() {
        let m = CGRect(x: 0, y: 300, width: 40, height: 40)
        #expect(snap(CGPoint(x: 97, y: 0), m, [a]) == CGPoint(x: 100, y: 0))          // left on left
        #expect(snap(CGPoint(x: 163, y: 0), m, [a]) == CGPoint(x: 160, y: 0))         // right on right
        #expect(snap(CGPoint(x: 128, y: 0), m, [a]) == CGPoint(x: 130, y: 0))         // centre on centre
        #expect(snap(CGPoint(x: 115, y: 0), m, [a]) == CGPoint(x: 115, y: 0))         // nothing near
        #expect(snap(CGPoint(x: 148, y: 0), m, [a]) == CGPoint(x: 148, y: 0))         // an edge isn't a centre
        #expect(snap(CGPoint(x: 97, y: 0), m, [a], x: false) == CGPoint(x: 97, y: 0))
        #expect(snap(CGPoint(x: 48, y: 0), m, [], xs: [70]) == CGPoint(x: 50, y: 0))  // a guide takes the centre too
        #expect(snap(CGPoint(x: 0, y: -197), m, [a]).y == -200)                       // up and down the same
    }

    @Test func evenSpacingSnaps() {
        let m = CGRect(x: 0, y: 120, width: 40, height: 40)
        // between: 200 … 300 leaves 30 either side at 230
        #expect(snap(CGPoint(x: 227, y: 0), m, [a, b]).x == 230)
        #expect(snap(CGPoint(x: 227, y: 0), m, [a, b], spacing: false).x == 227)
        // after b, as far as b is from a
        #expect(snap(CGPoint(x: 458, y: 0), m, [a, b]).x == 460)
        // before a
        #expect(snap(CGPoint(x: -42, y: 0), m, [a, b]).x == -40)
        // not in the row: no spacing
        #expect(snap(CGPoint(x: 227, y: 500), m, [a, b]).x == 227)
    }

    @Test func marksShowWhatIsInLine() {
        let m = CGRect(x: 100, y: 300, width: 40, height: 40)
        let g = SmartGuides.marks(for: m, among: [a, b])
        #expect(g.lines == [.init(vertical: true, position: 100, from: 100, to: 340)] && g.gaps.isEmpty)
        // the same size, the same place across: both edges and the centre
        #expect(SmartGuides.marks(for: a.offsetBy(dx: 0, dy: 200), among: [a]).lines.map(\.position) == [100, 200, 150])
        // two layers on one line: one line, long enough for both
        let two = SmartGuides.marks(for: m, among: [a, CGRect(x: 100, y: 500, width: 20, height: 20)])
        #expect(two.lines == [.init(vertical: true, position: 100, from: 100, to: 520)])
        let c = SmartGuides.marks(for: CGRect(x: 480, y: 7, width: 40, height: 40), among: [], canvas: CGRect(x: 0, y: 0, width: 1000, height: 600))
        #expect(c.lines == [.init(vertical: true, position: 500, from: 0, to: 600)])
        #expect(SmartGuides.marks(for: m.offsetBy(dx: 3, dy: 0), among: [a]).isEmpty)
    }

    @Test func marksShowEqualDistances() {
        let m = CGRect(x: 230, y: 120, width: 40, height: 40)
        let g = SmartGuides.marks(for: m, among: [a, b]).gaps
        #expect(g.count == 2 && g.allSatisfy { $0.length == 30 && !$0.vertical })
        #expect(g[0] == .init(CGPoint(x: 200, y: 140), CGPoint(x: 230, y: 140)))
        #expect(SmartGuides.marks(for: m, among: [a, b], spacing: false).gaps.isEmpty)
        #expect(SmartGuides.marks(for: m.offsetBy(dx: 230, dy: 0), among: [a, b]).gaps.map(\.length) == [100, 100])
        // a column
        let down = SmartGuides.marks(for: CGRect(x: 0, y: 60, width: 20, height: 20), among: [CGRect(x: 0, y: 0, width: 20, height: 20), CGRect(x: 0, y: 120, width: 20, height: 20)]).gaps
        #expect(down.map(\.length) == [40, 40] && down.allSatisfy(\.vertical))
    }

    @Test func distancesBetweenTwoBoxes() {
        #expect(SmartGuides.distances(from: a, to: b, insides: false) == [.init(CGPoint(x: 200, y: 140), CGPoint(x: 300, y: 140))])
        #expect(SmartGuides.distances(from: b, to: a, insides: false).map(\.length) == [100])
        // both ways when they're apart both ways
        #expect(SmartGuides.distances(from: a, to: CGRect(x: 250, y: 400, width: 10, height: 10)).map(\.length) == [50, 220])
        // inside: to all four sides
        let inside = SmartGuides.distances(from: a, to: CGRect(x: 0, y: 0, width: 1000, height: 600))
        #expect(inside.map(\.length) == [100, 800, 100, 420])
        #expect(SmartGuides.distances(from: a, to: a).isEmpty)
    }

    @Test func boxesLeaveOutWhatMovesAndWhatIsHidden() {
        func px(_ x: Double, _ name: String) -> DocLayer { DocLayer(.paint(PaintContent(width: 20, height: 20, transform: LayerTransform(x: x, y: 50))), name: name) }
        let one = px(50, "One"), two = px(100, "Two")
        var hidden = px(150, "Hidden"); hidden.visible = false
        let off = px(900, "Off the canvas")
        let doc = PhotonDocument(canvas: DocCanvas(width: 200, height: 100), layers: [one, two, hidden, off])
        #expect(doc.smartGuideBoxes().map(\.midX) == [50, 100])
        #expect(doc.smartGuideBoxes(moving: [two.id]).map(\.midX) == [50])
    }

    @Test func distributeSpacingEvensTheGaps() {
        let ids = (0..<3).map { _ in UUID() }
        let items = [(ids[0], CGRect(x: 0, y: 0, width: 10, height: 10)), (ids[1], CGRect(x: 20, y: 0, width: 50, height: 10)), (ids[2], CGRect(x: 180, y: 0, width: 20, height: 10))].map { (id: $0.0, bounds: $0.1) }
        let o = LayerArrange.distributeSpacing(items, horizontal: true)
        #expect(o[ids[0]] == .zero && o[ids[2]] == .zero && o[ids[1]] == CGPoint(x: 50, y: 0))          // 60 either side
        #expect(LayerArrange.distributeSpacing(Array(items.prefix(2)), horizontal: true).isEmpty)
        #expect(LayerArrange.align(Array(items), to: .left, canvas: CGRect(x: -5, y: 0, width: 400, height: 40), toCanvas: true)[ids[1]] == CGPoint(x: -25, y: 0))
    }
}
