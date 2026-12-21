import CoreGraphics
import Foundation
import Testing
@testable import PhotonCore

/// The painting tools' brush-tip cursor (Preferences ▸ Cursors), and the new tools' cursors.
struct PSBrushTipTests {
    @Test func normalBrushTipRingsAtHalfStrength() {
        // a hard brush: the whole diameter either way
        #expect(PSBrushTip.outline(diameter: 100, hardness: 100, style: .normalBrushTip) == 100)
        // a soft one: halfway along the soft edge (0% hardness: half the diameter)
        #expect(PSBrushTip.outline(diameter: 100, hardness: 0, style: .normalBrushTip) == 50)
        #expect(PSBrushTip.outline(diameter: 100, hardness: 50, style: .normalBrushTip) == 75)
        // Full Size: the whole brush
        #expect(PSBrushTip.outline(diameter: 100, hardness: 0, style: .fullSizeBrushTip) == 100)
    }

    @Test func choosingTheCursor() {
        let tip = PSBrushTip.choose(diameter: 40, hardness: 100, style: .normalBrushTip, crosshair: false, capsLock: false)
        #expect(tip == .tip(PSBrushTipSpec(diameter: 40)))
        // Caps Lock and the Precise preference: the crosshair; Standard: the tool's own
        #expect(PSBrushTip.choose(diameter: 40, hardness: 100, style: .normalBrushTip, crosshair: false, capsLock: true) == .precise)
        #expect(PSBrushTip.choose(diameter: 40, hardness: 100, style: .precise, crosshair: false, capsLock: false) == .precise)
        #expect(PSBrushTip.choose(diameter: 40, hardness: 100, style: .standard, crosshair: false, capsLock: false) == .standard)
        // too small to read, too big for a cursor
        #expect(PSBrushTip.choose(diameter: 3, hardness: 100, style: .normalBrushTip, crosshair: false, capsLock: false) == .precise)
        #expect(PSBrushTip.choose(diameter: 900, hardness: 100, style: .fullSizeBrushTip, crosshair: false, capsLock: false)
                == .tooBig(diameter: 900))
        // a soft brush can be drawn bigger before its 50% ring is too big
        if case .tip = PSBrushTip.choose(diameter: 400, hardness: 0, style: .normalBrushTip, crosshair: false, capsLock: false) {} else {
            Issue.record("a 400 pt soft brush rings at 200 pt: drawable")
        }
        // the crosshair and a sign ride along; sizes are quantised
        #expect(PSBrushTip.choose(diameter: 50.3, hardness: 100, style: .fullSizeBrushTip, crosshair: true, capsLock: false, sign: .minus)
                == .tip(PSBrushTipSpec(diameter: 50, crosshair: true, sign: .minus)))
        #expect(PSBrushTip.choose(diameter: 10.3, hardness: 100, style: .fullSizeBrushTip, crosshair: false, capsLock: false)
                == .tip(PSBrushTipSpec(diameter: 10.5)))
    }

    @Test func theTipArtIsCentredAndFits() {
        for d in [6.0, 13.5, 40, 120, 240] {
            for s in [PSBrushTipSpec(diameter: d), PSBrushTipSpec(diameter: d, crosshair: true), PSBrushTipSpec(diameter: d, sign: .plus)] {
                let art = PSBrushTip.drawing(s)
                let side = PSBrushTip.imageSize(s)
                #expect(art.hotSpot == CGPoint(x: side / 2, y: side / 2))
                #expect(CGRect(x: 0, y: 0, width: side, height: side).insetBy(dx: -0.5, dy: -0.5).contains(art.bounds), "\(s) \(art.bounds)")
                // the ring is the diameter asked for
                let ring = art.elements[0].path.boundingBoxOfPath
                #expect(abs(ring.width - CGFloat(d)) < 0.01)
                #expect(art.elements.count == 1 + (s.crosshair ? 2 : 0) + (s.sign == nil ? 0 : 2))
            }
        }
    }

    @Test func liquifyBrushesShowTheirSizeCoreAndCentre() {
        #expect(PSBrushTip.liquify(diameter: 100, density: 50) == .tip(PSBrushTipSpec(diameter: 100, crosshair: true, inner: 45)))
        #expect(PSBrushTip.liquify(diameter: 100, density: 0) == .tip(PSBrushTipSpec(diameter: 100, crosshair: true)))
        #expect(PSBrushTip.liquify(diameter: 3, density: 50) == .precise)
        #expect(PSBrushTip.liquify(diameter: 500, density: 50) == .tooBig(diameter: 500))
        let art = PSBrushTip.drawing(PSBrushTipSpec(diameter: 100, crosshair: true, inner: 45))
        #expect(art.elements.count == 4)                                       // ring, crosshair, core
        #expect(abs(art.elements[3].path.boundingBoxOfPath.width - 45) < 0.01)
    }

    private func spec(_ tool: String, _ keys: PSCursorKeys = [], mode: SelectionOp = .replace,
                      _ tweak: (inout PSCursorLogic.Input) -> Void = { _ in }) -> PSCursorSpec {
        var i = PSCursorLogic.Input(tool: tool, keys: keys, mode: mode)
        tweak(&i)
        return PSCursorLogic.spec(i)
    }

    @Test func theNewToolsCursors() {
        // Single Row / Column: the marquees' crosshair, badges, Caps Lock ignored, move inside
        for t in ["singleRowMarquee", "singleColumnMarquee"] {
            #expect(spec(t) == PSCursorSpec(.crosshair))
            #expect(spec(t, .shift) == PSCursorSpec(.crosshair, badge: .plus))
            #expect(spec(t, [.shift, .option]) == PSCursorSpec(.crosshair, badge: .cross))
            #expect(spec(t, .capsLock) == spec(t))
            #expect(spec(t) { $0.insideSelection = true }.glyph == .moveSelection)
        }
        // Magnetic Lasso: its own glyph, badges, precise with Caps Lock
        #expect(spec("magneticLasso") == PSCursorSpec(.magneticLasso))
        #expect(spec("magneticLasso", .option) == PSCursorSpec(.magneticLasso, badge: .minus))
        #expect(spec("magneticLasso", mode: .add) == PSCursorSpec(.magneticLasso, badge: .plus))
        #expect(spec("magneticLasso", .capsLock).glyph == .precise)
        #expect(PSCursorLogic.selectionTools.isSuperset(of: ["singleRowMarquee", "singleColumnMarquee", "magneticLasso"]))
        // the painting tools: the brush centre (the app turns it into the tip), precise with Caps Lock
        for t in ["blur", "sharpen", "smudge", "mixerBrush"] {
            #expect(spec(t) == PSCursorSpec(.brushCentre), "\(t)")
            #expect(spec(t, .capsLock) == PSCursorSpec(.precise), "\(t)")
            #expect(PSCursorLogic.commandBorrowsMove.contains(t), "\(t) lends ⌘ to Move")
        }
        // ⌥ with the Mixer Brush loads paint from the canvas: the sampling target
        #expect(spec("mixerBrush", .option) == PSCursorSpec(.target))
        // ⌥ with Blur / Sharpen / Smudge switches their behaviour, not the pointer
        #expect(spec("blur", .option) == PSCursorSpec(.brushCentre))
        #expect(spec("smudge", .option) == PSCursorSpec(.brushCentre))
    }

    /// Preferences ▸ Cursors ▸ Show Only Crosshair While Painting: the crosshair while a stroke
    /// is painted, the tip before and after; only for the brush-tip cursors.
    @Test func onlyCrosshairWhilePainting() {
        func c(_ style: PSPaintingCursors, d: Double = 40, painting: Bool, only: Bool, caps: Bool = false) -> PSBrushTip.Choice {
            PSBrushTip.choose(diameter: d, hardness: 100, style: style, crosshair: true, capsLock: caps,
                              painting: painting, onlyCrosshairWhilePainting: only)
        }
        for style in [PSPaintingCursors.normalBrushTip, .fullSizeBrushTip] {
            #expect(c(style, painting: true, only: true) == .precise, "\(style)")
            #expect(c(style, painting: false, only: true) == .tip(PSBrushTipSpec(diameter: 40, crosshair: true)), "\(style): between strokes")
            #expect(c(style, painting: true, only: false) == .tip(PSBrushTipSpec(diameter: 40, crosshair: true)), "\(style): option off")
            // a tip too big for a cursor: no outline over the canvas while painting either
            #expect(c(style, d: 600, painting: true, only: true) == .precise)
            #expect(c(style, d: 600, painting: false, only: true) == .tooBig(diameter: 600))
        }
        // Standard and Precise aren't brush tips: the option doesn't touch them
        #expect(c(.standard, painting: true, only: true) == .standard)
        #expect(c(.precise, painting: true, only: true) == .precise)
        #expect(!PSPaintingCursors.standard.showsTip && !PSPaintingCursors.precise.showsTip)
        #expect(PSPaintingCursors.normalBrushTip.showsTip && PSPaintingCursors.fullSizeBrushTip.showsTip)
    }
}
