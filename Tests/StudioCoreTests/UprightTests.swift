import Testing
import Foundation
@testable import StudioCore

@Test func wallsBecomeVertical() {
    let guides = [Guide(x1: 1790, y1: 730, x2: 1727, y2: 1230), Guide(x1: 4330, y1: 800, x2: 4390, y2: 1240)]
    let p = Upright.solve(TransformParams(), guides: guides, width: 6000, height: 4000)
    #expect(abs(p.vertical - 30.5) < 0.5, "vertical \(p.vertical)")
    #expect(abs(p.rotate) < 0.2, "rotate \(p.rotate)")
    let H = Geometry.buildH(p, width: 6000, height: 4000, s: 1)
    for g in guides {
        let deg = Upright.residualAngle(g, H) * 180 / .pi
        #expect(abs(deg) < 0.01, "residual \(deg)°")
    }
}

@Test func oneGuideOnlyRotates() {
    let p = Upright.solve(TransformParams(), guides: [Guide(x1: 1000, y1: 500, x2: 1050, y2: 2500)], width: 6000, height: 4000)
    #expect(p.vertical == 0 && p.horizontal == 0)
    #expect(abs(p.rotate) > 0.5)
    let H = Geometry.buildH(p, width: 6000, height: 4000, s: 1)
    #expect(abs(Upright.residualAngle(Guide(x1: 1000, y1: 500, x2: 1050, y2: 2500), H) * 180 / .pi) < 0.02)
}
