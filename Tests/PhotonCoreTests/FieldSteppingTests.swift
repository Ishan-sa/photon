import Foundation
import Testing
@testable import PhotonCore

/// Photoshop's number fields: ↑/↓ by a step (⇧ ×10), scrubby labels (⌥ finer, ⇧ ×10), typed text.
struct FieldSteppingTests {
    @Test func naturalSteps() {
        #expect(FieldStepping.naturalStep(decimals: 0) == 1)
        #expect(FieldStepping.naturalStep(decimals: 1) == 0.1)
        #expect(FieldStepping.naturalStep(decimals: 2) == 0.01)
        #expect(FieldStepping.naturalStep(decimals: -1) == 1)
    }

    @Test func arrowsStepByOneOrTen() {
        #expect(FieldStepping.arrow(50, up: true, shift: false) == 51)
        #expect(FieldStepping.arrow(50, up: false, shift: false) == 49)
        #expect(FieldStepping.arrow(50, up: true, shift: true) == 60)
        #expect(FieldStepping.arrow(50, up: false, shift: true) == 40)
    }

    @Test func arrowsRespectTheRange() {
        #expect(FieldStepping.arrow(100, up: true, shift: false, in: 0...100) == 100)
        #expect(FieldStepping.arrow(95, up: true, shift: true, in: 0...100) == 100)
        #expect(FieldStepping.arrow(3, up: false, shift: true, in: 1...100) == 1)
        #expect(FieldStepping.arrow(-175, up: false, shift: true, in: -180...180) == -180)
    }

    @Test func decimalFieldsStepByTheirNaturalStep() {
        let s = FieldStepping.naturalStep(decimals: 1)
        #expect(FieldStepping.arrow(2.5, up: true, step: s, shift: false) == 2.6)
        #expect(FieldStepping.arrow(2.5, up: true, step: s, shift: true) == 3.5)
        #expect(FieldStepping.arrow(0.2, up: true, step: s, shift: false) == 0.3)     // not 0.30000000000000004
        #expect(FieldStepping.arrow(0.1, up: false, step: s, shift: false, in: 0.1...1000) == 0.1)
    }

    @Test func arrowsLandOnTheGrid() {
        #expect(FieldStepping.arrow(12.3, up: true, shift: false) == 13)
        #expect(FieldStepping.arrow(12.7, up: false, shift: false) == 12)
        #expect(FieldStepping.arrow(1.23, up: true, step: 0.1, shift: false) == 1.3)
    }

    @Test func scrubPlainFineAndCoarse() {
        // 2 points per unit: 20 points → +10
        #expect(FieldStepping.scrub(start: 50, points: 20, pointsPerUnit: 2) == 60)
        #expect(FieldStepping.scrub(start: 50, points: -20, pointsPerUnit: 2) == 40)
        // ⌥: ten times finer → +1 (whole-number field stays whole)
        #expect(FieldStepping.scrub(start: 50, points: 20, pointsPerUnit: 2, fine: true) == 51)
        // ⇧: ten times coarser, in tens → +100
        #expect(FieldStepping.scrub(start: 50, points: 20, pointsPerUnit: 2, coarse: true) == 150)
        #expect(FieldStepping.scrub(start: 50, points: 3, pointsPerUnit: 2, coarse: true) == 70)   // 1.5 units → 2 tens
        #expect(FieldStepping.scrub(start: 50, points: 20, pointsPerUnit: 2, coarse: true, in: 0...100) == 100)
    }

    @Test func fineScrubOnADecimalField() {
        // one decimal: ⌥ makes 20 points worth 1.0 instead of 10
        #expect(FieldStepping.scrub(start: 5, points: 20, pointsPerUnit: 2, step: 0.1, fine: true) == 6)
        #expect(FieldStepping.scrub(start: 5, points: 1, pointsPerUnit: 2, step: 0.1, fine: true) == 5.1)
    }

    @Test func parsesTypedText() {
        #expect(FieldStepping.parse("12") == 12)
        #expect(FieldStepping.parse(" 12.5 px") == 12.5)
        #expect(FieldStepping.parse("45%") == 45)
        #expect(FieldStepping.parse("-3") == -3)
        #expect(FieldStepping.parse("\u{2212}3°") == -3)
        #expect(FieldStepping.parse("1,200") == 1200)
        #expect(FieldStepping.parse("") == nil)
        #expect(FieldStepping.parse("px") == nil)
        #expect(FieldStepping.parse("-") == nil)
    }

    @Test func formatsLikeTheFields() {
        #expect(FieldStepping.format(12, decimals: 0) == "12")
        #expect(FieldStepping.format(12.4, decimals: 0) == "12")
        #expect(FieldStepping.format(0.3, decimals: 1) == "0.3")
        #expect(FieldStepping.format(-0.01, decimals: 1) == "0.0")
        #expect(FieldStepping.format(-0.2, decimals: 0) == "0")
        #expect(FieldStepping.format(3, decimals: 1, trim: true) == "3")
        #expect(FieldStepping.format(3.26, decimals: 1, trim: true) == "3.3")
    }
}
