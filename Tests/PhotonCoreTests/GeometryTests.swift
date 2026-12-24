import Foundation
import Testing
@testable import PhotonCore

private func close(_ a: Matrix3, _ b: Matrix3, _ eps: Double = 1e-9) -> Bool {
    zip(a.m, b.m).allSatisfy { abs($0 - $1) < eps * max(1, abs($1)) }
}

@Test func identity() {
    #expect(Geometry.outputMatrix(TransformParams(), width: 6000, height: 4000).isApproximatelyIdentity())
}

@Test func inverseRoundTrip() {
    var p = TransformParams(); p.vertical = 37; p.horizontal = -22; p.rotate = 3.3; p.aspect = 12; p.offsetX = 5
    let H = Geometry.outputMatrix(p, width: 6000, height: 4000)
    #expect(close(H * H.inverse(), .identity, 1e-9))
}

@Test func proxyScaling() {
    var p = TransformParams(); p.vertical = 30; p.horizontal = 20; p.rotate = -4; p.offsetY = 10; p.aspect = -8
    let k = 0.4267
    let full = Geometry.buildH(p, width: 6000, height: 4000, s: 1.2)
    let proxy = Geometry.buildH(p, width: 6000 * k, height: 4000 * k, s: 1.2)
    let K = Matrix3.scale(k, k)
    let expected = K * full * K.inverse()
    // compare after normalising the homogeneous scale
    let a = proxy.m.map { $0 / proxy.m[8] }, b = expected.m.map { $0 / expected.m[8] }
    for (x, y) in zip(a, b) { #expect(abs(x - y) < 1e-9 * max(1, abs(y))) }
}

@Test func autoScaleNoEmptyCorners() {
    for v in [-100.0, -50, 0, 50, 100] {
        for h in [-100.0, -50, 0, 50, 100] {
            for r in [-10.0, 0, 10] {
                var p = TransformParams(); p.vertical = v; p.horizontal = h; p.rotate = r
                let W = 6000.0, H = 4000.0
                let Hi = Geometry.outputMatrix(p, width: W, height: H).inverse()
                for (x, y) in [(0.5, 0.5), (W - 0.5, 0.5), (W - 0.5, H - 0.5), (0.5, H - 0.5)] {
                    let s = Hi.apply(x, y)
                    #expect(s.w > 0 && s.x >= -1e-6 && s.y >= -1e-6 && s.x <= W + 1e-6 && s.y <= H + 1e-6,
                            "v\(v) h\(h) r\(r) corner (\(x),\(y)) -> (\(s.x),\(s.y))")
                }
            }
        }
    }
}

/// The slider goes Lightroom's way (left widens the top); what a file holds stays as it was.
@Test func verticalSliderGoesLightroomsWay() throws {
    var e = EditSettings()
    let old = e
    e.transform.verticalSlider = -40
    #expect(e.transform.vertical == 40)
    let back = try JSONDecoder().decode(EditSettings.self, from: JSONEncoder().encode(e))
    #expect(back.transform.vertical == 40 && back.transform.verticalSlider == -40)
    let m = Geometry.outputMatrix(e.transform, width: 3000, height: 2000).inverse()
    #expect(m.apply(0, 0).x > m.apply(0, 2000).x + 100)
    #expect(HistoryLabel.describe(from: old, to: e) == "Vertical -40")
    e.transform.verticalSlider = 0
    #expect(e == old && e.transform.verticalSlider.sign == .plus)
}
