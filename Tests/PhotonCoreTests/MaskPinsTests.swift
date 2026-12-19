import CoreGraphics
import Testing
@testable import PhotonCore

@Suite struct MaskPinsTests {
    @Test func pinsSitOnTheMaskAndMoveIt() {
        var m = Mask(base: 0, items: [MaskItem(.add, .subject), MaskItem(.add, .radial(cx: 0.3, cy: 0.4, rx: 0.1, ry: 0.2, feather: 0.5))])
        #expect(MaskPins.pin(for: m) == CGPoint(x: 0.3, y: 0.4))           // whole-photo masks have no place for a pin
        m.items.insert(MaskItem(.add, .linear(x1: 0, y1: 0, x2: 0.5, y2: 0.25)), at: 0)
        #expect(MaskPins.pin(for: m) == CGPoint(x: 0.25, y: 0.125))
        let moved = MaskPins.moved(m, dx: 0.125, dy: -0.25)
        #expect(moved.items[0].shape == .linear(x1: 0.125, y1: -0.25, x2: 0.625, y2: 0))
        #expect(MaskPins.pin(for: moved) == CGPoint(x: 0.375, y: -0.125))
        #expect(moved.items[1].shape == .subject)
        #expect(MaskPins.pin(for: Mask(base: 0, items: [MaskItem(.add, .sky)])) == nil)
        let stroke = BrushStroke(points: [CurvePoint(0.6, 0.7)], size: 0.05)
        #expect(MaskPins.pin(for: Mask(base: 0, items: [MaskItem(.add, .stroke(stroke))])) == CGPoint(x: 0.6, y: 0.7))
    }

    @Test func showPinsAndHitTesting() {
        #expect(PinVisibility.auto.shows(isSelected: false, pointerOverPhoto: true))
        #expect(!PinVisibility.auto.shows(isSelected: true, pointerOverPhoto: false))
        #expect(PinVisibility.always.shows(isSelected: false, pointerOverPhoto: false))
        #expect(PinVisibility.selected.shows(isSelected: true, pointerOverPhoto: false) && !PinVisibility.selected.shows(isSelected: false, pointerOverPhoto: true))
        #expect(!PinVisibility.never.shows(isSelected: true, pointerOverPhoto: true))
        let pins = [(id: 1, at: CGPoint(x: 10, y: 10)), (id: 2, at: CGPoint(x: 15, y: 10))]
        #expect(MaskPins.hit(CGPoint(x: 14, y: 10), pins: pins, radius: 8) == 2)
        #expect(MaskPins.hit(CGPoint(x: 40, y: 40), pins: pins, radius: 8) == nil)
    }
}
