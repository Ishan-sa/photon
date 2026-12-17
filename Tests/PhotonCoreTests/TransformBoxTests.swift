import CoreGraphics
import Foundation
import Testing
@testable import PhotonCore

/// Free Transform's box: handles scale about the opposite handle (or the centre), proportional
/// by default; rotating snaps with ⇧; layers follow the box exactly.
struct TransformBoxTests {
    func close(_ a: CGPoint, _ b: CGPoint, _ tol: CGFloat = 1e-6) -> Bool { abs(a.x - b.x) < tol && abs(a.y - b.y) < tol }
    func close(_ a: Double, _ b: Double, _ tol: Double = 1e-6) -> Bool { abs(a - b) < tol }

    let box = TransformBox(rect: CGRect(x: 100, y: 100, width: 200, height: 100))

    @Test func cornerHandleScalesProportionallyAboutTheOppositeCorner() {
        // drag bottom-right outwards by 100 px in x (and a little in y): proportional → 1.5×
        let b = box.resized(.bottomRight, to: CGPoint(x: 400, y: 210), proportional: true, fromCenter: false)
        #expect(close(b.width, 300) && close(b.height, 150))
        #expect(close(b.position(of: .topLeft), CGPoint(x: 100, y: 100)))
    }

    @Test func shiftFreesTheAspectAndAltScalesFromTheCentre() {
        let free = box.resized(.bottomRight, to: CGPoint(x: 400, y: 250), proportional: false, fromCenter: false)
        #expect(close(free.width, 300) && close(free.height, 150))
        let free2 = box.resized(.bottomRight, to: CGPoint(x: 400, y: 200), proportional: false, fromCenter: false)
        #expect(close(free2.width, 300) && close(free2.height, 100))
        let centred = box.resized(.right, to: CGPoint(x: 350, y: 150), proportional: false, fromCenter: true)
        #expect(close(centred.width, 300) && close(centred.center, box.center))
    }

    @Test func edgeHandleProportionalKeepsTheOtherAxisCentred() {
        let b = box.resized(.right, to: CGPoint(x: 500, y: 150), proportional: true, fromCenter: false)
        #expect(close(b.width, 400) && close(b.height, 200))
        #expect(close(b.position(of: .left), CGPoint(x: 100, y: 150)))
    }

    @Test func draggingPastTheAnchorFlips() {
        let b = box.resized(.right, to: CGPoint(x: 0, y: 150), proportional: false, fromCenter: false)
        #expect(close(b.width, -100))
        #expect(close(b.position(of: .left), CGPoint(x: 100, y: 150)))
    }

    @Test func rotationSnapsTo15WithShift() {
        let c = box.center
        let from = CGPoint(x: c.x + 100, y: c.y)
        let to = CGPoint(x: c.x + 100 * cos(0.3), y: c.y + 100 * sin(0.3))   // ~17.2°
        #expect(close(box.rotated(from: from, to: to, snap: false).rotation, 0.3 * 180 / .pi))
        #expect(close(box.rotated(from: from, to: to, snap: true).rotation, 15))
        #expect(close(box.rotated(from: from, to: to, snap: true).center, c))
    }

    @Test func layersFollowTheBox() {
        let size = CGSize(width: 200, height: 100)
        let t = LayerTransform(x: 200, y: 150, scaleX: 1, scaleY: 1, rotation: 30)
        let start = TransformBox(layer: t, content: size)
        #expect(zip(start.corners, t.corners(content: size)).allSatisfy { close($0, $1) })
        let now = start.resized(.bottomRight, to: start.point(CGPoint(x: 1, y: 1)), proportional: false, fromCenter: false)
            .moved(by: CGPoint(x: 10, y: -5))
        let u = t.applying(now.map(from: start))
        // scaling along the layer's own axes: no skew, 1.5× each way, still 30°
        #expect(close(u.scaleX, 1.5) && close(u.scaleY, 1.5) && close(u.rotation, 30))
        #expect(zip(now.corners, u.corners(content: size)).allSatisfy { close($0, $1, 1e-6) })
    }

    @Test func handleHitTestingAndContains() {
        #expect(box.handle(at: CGPoint(x: 103, y: 98), radius: 6) == .topLeft)
        #expect(box.handle(at: CGPoint(x: 200, y: 200), radius: 6) == .bottom)
        #expect(box.handle(at: CGPoint(x: 200, y: 150), radius: 6) == nil)
        #expect(box.contains(CGPoint(x: 200, y: 150)) && !box.contains(CGPoint(x: 50, y: 150)))
    }

    @Test func shiftMoveConstrainsTo45() {
        #expect(close(constrainTo45(CGPoint(x: 10, y: 1)), CGPoint(x: 10, y: 0), 1e-9))
        #expect(close(constrainTo45(CGPoint(x: 1, y: -10)), CGPoint(x: 0, y: -10), 1e-9))
        let d = constrainTo45(CGPoint(x: 10, y: 9))
        #expect(close(Double(d.x), Double(d.y)))
    }
}
