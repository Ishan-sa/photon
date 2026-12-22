import CoreGraphics
import Testing
@testable import PhotonCore

@Suite struct StrokeCurveTests {
    private func run(_ pts: [CGPoint], tolerance: CGFloat = 0.25) -> [CGPoint] {
        var c = StrokeCurve(tolerance: tolerance)
        return (pts.flatMap { c.add($0) } + c.finish()).map(\.0)
    }

    @Test func startsAndEndsWhereThePointerDid() {
        let out = run([CGPoint(x: 3, y: 4), CGPoint(x: 50, y: 9), CGPoint(x: 80, y: 90)])
        #expect(out.first == CGPoint(x: 3, y: 4))
        #expect(out.last == CGPoint(x: 80, y: 90))
    }

    @Test func aStraightLineStaysStraightAndShort() {
        let out = run((0...10).map { CGPoint(x: Double($0) * 20, y: Double($0) * 10) })
        #expect(out.count <= 12)
        for p in out { #expect(abs(p.y - p.x / 2) < 1e-9) }
    }

    /// 12 positions round a circle of radius 200, as a fast flick gives: joined with straight
    /// lines the outline is out by 6.8 px, and turns 30° at every corner.
    @Test func aCurveHasNoCorners() {
        let pts = (0...12).map { i in CGPoint(x: 200 * cos(Double(i) * .pi / 6), y: 200 * sin(Double(i) * .pi / 6)) }
        func turn(_ q: [CGPoint]) -> Double {
            zip(zip(q, q.dropFirst()), q.dropFirst(2)).map { ab, c in
                let d = atan2(c.y - ab.1.y, c.x - ab.1.x) - atan2(ab.1.y - ab.0.y, ab.1.x - ab.0.x)
                return abs(atan2(sin(d), cos(d)))
            }.max() ?? 0
        }
        #expect(turn(pts) > 0.5)
        #expect(turn(run(pts)) < 0.18)
    }

    @Test func oneClickIsOnePoint() {
        #expect(run([CGPoint(x: 5, y: 5)]) == [CGPoint(x: 5, y: 5)])
        #expect(run([CGPoint(x: 5, y: 5), CGPoint(x: 5, y: 5)]) == [CGPoint(x: 5, y: 5)])
    }

    @Test func pressureFollows() {
        var c = StrokeCurve()
        _ = c.add(.zero, pressure: 0)
        #expect(c.add(CGPoint(x: 10, y: 0), pressure: 1).last?.1 == 0.5)
        #expect(c.finish().last?.1 == 1)
    }
}
