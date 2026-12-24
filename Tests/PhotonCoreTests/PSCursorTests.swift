import CoreGraphics
import Foundation
import Testing
@testable import PhotonCore

/// Compose's canvas cursors: which cursor each tool shows for the keys held (Photoshop's), and
/// that the art itself is sound (hot spots on the image, badges clear of them).
struct PSCursorTests {
    /// Every `PSTool.rawValue` (the app's tool enum isn't in PhotonCore).
    static let tools = ["move", "artboard", "rectMarquee", "ellipseMarquee", "lasso", "polygonLasso", "objectSelection",
                        "quickSelection", "magicWand", "crop", "eyedropper", "colorSampler", "ruler", "note", "count", "spotHealing", "healing", "remove",
                        "patch", "contentAwareMove", "redEye", "brush", "pencil", "cloneStamp", "historyBrush", "eraser", "gradient",
                        "paintBucket", "dodge", "burn", "sponge", "pen", "freeformPen", "addAnchor", "deleteAnchor", "convertPoint",
                        "type", "verticalType", "typeMask", "verticalTypeMask", "pathSelection", "directSelection", "rectangle", "ellipse", "polygon", "line",
                        "hand", "rotateView", "zoom", "singleRowMarquee", "singleColumnMarquee", "magneticLasso", "mixerBrush",
                        "blur", "sharpen", "smudge", "slice", "sliceSelect", "perspectiveCrop", "frame", "backgroundEraser", "magicEraser"]

    static let keyCombos: [PSCursorKeys] = [[], .shift, .option, [.shift, .option], .command, .capsLock, [.shift, .capsLock]]

    static var glyphs: [PSCursorGlyph] {
        var g: [PSCursorGlyph] = [.crosshair, .precise, .brushCentre, .lasso, .polygonLasso, .magneticLasso, .magicWand, .objectSelection,
                                  .moveSelection, .move, .moveDuplicate, .blackArrow, .whiteArrow, .eyedropper, .colorSampler, .ruler, .note, .count,
                                  .scissors, .paintBucket, .magicEraser, .target, .patch, .contentAwareMove, .redEye, .hand, .closedHand,
                                  .rotateView, .pen, .freeformPen, .convertPoint, .crop, .perspectiveCrop, .artboard, .slice, .sliceSelect]
        g += PSCursorBadge.allCases.map { .brushSign($0) }
        g += [false, true].flatMap { v in [false, true].map { PSCursorGlyph.type(vertical: v, newText: $0) } }
        g += [false, true].flatMap { [PSCursorGlyph.typeOnPath(vertical: $0), .typeInShape(vertical: $0)] } + PSTypeGrip.allCases.map { .typeGrip($0) }
        g += [PSZoomSign.zoomIn, .zoomOut, .limit].map { .zoom($0) }
        for a in stride(from: 0, to: 360, by: 15) { g += [.scale(angle: a), .rotate(angle: a), .skew(angle: a)] }
        return g
    }

    private func spec(_ tool: String, _ keys: PSCursorKeys = [], mode: SelectionOp = .replace,
                      _ tweak: (inout PSCursorLogic.Input) -> Void = { _ in }) -> PSCursorSpec {
        var i = PSCursorLogic.Input(tool: tool, keys: keys, mode: mode)
        tweak(&i)
        return PSCursorLogic.spec(i)
    }

    // MARK: The op a click would do

    @Test func modifiersOverrideTheOptionsBarMode() {
        for mode in SelectionOp.allCases {
            #expect(PSCursorLogic.op([], mode: mode) == mode)
            #expect(PSCursorLogic.op(.shift, mode: mode) == .add)
            #expect(PSCursorLogic.op(.option, mode: mode) == .subtract)
            #expect(PSCursorLogic.op([.shift, .option], mode: mode) == .intersect)
            #expect(PSCursorLogic.op(.command, mode: mode) == mode)           // ⌘ isn't a selection op
            #expect(PSCursorLogic.op(.capsLock, mode: mode) == mode)
        }
    }

    @Test func badgesFollowTheOp() {
        #expect(PSCursorBadge(SelectionOp.replace) == nil)
        #expect(PSCursorBadge(SelectionOp.add) == .plus)
        #expect(PSCursorBadge(SelectionOp.subtract) == .minus)
        #expect(PSCursorBadge(SelectionOp.intersect) == .cross)
    }

    @Test func everySelectionToolShowsTheOpBadge() {
        for tool in ["rectMarquee", "ellipseMarquee", "lasso", "polygonLasso", "magicWand", "objectSelection"] {
            for mode in SelectionOp.allCases {
                for keys in Self.keyCombos where !keys.contains(.capsLock) {
                    let want = PSCursorBadge(PSCursorLogic.op(keys, mode: mode))
                    #expect(spec(tool, keys, mode: mode).badge == want, "\(tool) \(keys) \(mode)")
                }
            }
        }
        // the glyphs themselves
        #expect(spec("rectMarquee").glyph == .crosshair)
        #expect(spec("lasso", .shift).glyph == .lasso)
        #expect(spec("polygonLasso", .option).glyph == .polygonLasso)
        #expect(spec("magicWand", [.shift, .option]).glyph == .magicWand)
        #expect(spec("objectSelection").glyph == .objectSelection)
    }

    @Test func quickSelectionCarriesItsSignInTheRing() {
        #expect(spec("quickSelection") == PSCursorSpec(.brushSign(.plus)))
        #expect(spec("quickSelection", mode: .add) == PSCursorSpec(.brushSign(.plus)))
        #expect(spec("quickSelection", .option) == PSCursorSpec(.brushSign(.minus)))
        #expect(spec("quickSelection", mode: .subtract) == PSCursorSpec(.brushSign(.minus)))
        #expect(spec("quickSelection", .shift, mode: .subtract) == PSCursorSpec(.brushSign(.plus)))
        #expect(spec("quickSelection", .capsLock, mode: .subtract) == PSCursorSpec(.precise, badge: .minus))
    }

    @Test func insideTheSelectionMovesTheOutlineOnlyInNewModeWithNoKeys() {
        let inside: (inout PSCursorLogic.Input) -> Void = { $0.insideSelection = true }
        #expect(spec("rectMarquee", [], inside).glyph == .moveSelection)
        #expect(spec("lasso", [], inside).glyph == .moveSelection)
        #expect(spec("rectMarquee", .shift, inside) == PSCursorSpec(.crosshair, badge: .plus))
        #expect(spec("lasso", .option, inside) == PSCursorSpec(.lasso, badge: .minus))
        #expect(spec("rectMarquee", mode: .add, inside) == PSCursorSpec(.crosshair, badge: .plus))
    }

    // MARK: Caps Lock and the other tools

    @Test func capsLockGivesThePreciseCursorWherePhotoshopDoes() {
        for tool in ["lasso", "polygonLasso", "magicWand", "objectSelection", "crop", "eyedropper", "colorSampler", "brush",
                     "pencil", "eraser", "cloneStamp", "healing", "spotHealing", "remove", "historyBrush", "dodge", "burn", "sponge",
                     "paintBucket", "pen", "freeformPen", "patch", "contentAwareMove", "redEye"] {
            #expect(spec(tool, .capsLock).glyph == .precise, "\(tool)")
        }
        for tool in PSCursorLogic.capsLockExempt {
            #expect(spec(tool, .capsLock) == spec(tool), "\(tool) ignores Caps Lock")
        }
        // the badge survives Caps Lock
        #expect(spec("lasso", [.capsLock, .shift]) == PSCursorSpec(.precise, badge: .plus))
    }

    @Test func optionStatesOfTheOtherTools() {
        #expect(spec("move").glyph == .move)
        #expect(spec("move", .option).glyph == .moveDuplicate)
        #expect(spec("artboard").glyph == .artboard)
        #expect(spec("artboard", .option).glyph == .artboard)
        #expect(spec("slice").glyph == .slice)
        #expect(spec("slice", .capsLock).glyph == .precise)
        #expect(spec("sliceSelect").glyph == .sliceSelect)
        #expect(spec("cloneStamp").glyph == .brushCentre)
        #expect(spec("cloneStamp", .option).glyph == .target)
        #expect(spec("healing", .option).glyph == .target)
        #expect(spec("spotHealing", .option).glyph == .brushCentre)        // no source to set
        #expect(spec("brush", .option).glyph == .eyedropper)
        #expect(spec("pencil", .option).glyph == .eyedropper)
        #expect(spec("paintBucket", .option).glyph == .eyedropper)
        #expect(spec("eraser", .option).glyph == .brushCentre)             // ⌥ is Erase to History
        #expect(spec("zoom").glyph == .zoom(.zoomIn))
        #expect(spec("zoom", .option).glyph == .zoom(.zoomOut))
        #expect(spec("zoom") { $0.zoomAtMax = true }.glyph == .zoom(.limit))
        #expect(spec("zoom", .option) { $0.zoomAtMin = true }.glyph == .zoom(.limit))
        #expect(spec("pen") == PSCursorSpec(.pen, badge: .star))
        #expect(spec("pen", .command).glyph == .whiteArrow)
        #expect(spec("addAnchor") == PSCursorSpec(.pen, badge: .plus))
        #expect(spec("deleteAnchor") == PSCursorSpec(.pen, badge: .minus))
        #expect(spec("convertPoint").glyph == .convertPoint)
        #expect(spec("pathSelection", .option) == PSCursorSpec(.blackArrow, badge: .plus))
        #expect(spec("directSelection", .option) == PSCursorSpec(.whiteArrow, badge: .plus))
        #expect(spec("type").glyph == .type(vertical: false, newText: true))
        #expect(spec("type") { $0.overText = true }.glyph == .type(vertical: false, newText: false))
        #expect(spec("verticalType").glyph == .type(vertical: true, newText: true))
        #expect(spec("rectangle", .shift) == PSCursorSpec(.crosshair))
        #expect(spec("rectangle", .shift) { $0.shapeCombines = true } == PSCursorSpec(.crosshair, badge: .plus))
        #expect(spec("patch", .shift) == PSCursorSpec(.patch, badge: .plus))
        #expect(spec("contentAwareMove", .option) == PSCursorSpec(.contentAwareMove, badge: .minus))
    }

    /// Photoshop shows a tool cursor (not the plain system arrow) for every tool but the arrows'
    /// own (Path / Direct Selection) and the Move tool's arrow-with-cross.
    @Test func everyToolHasItsOwnCursor() {
        for tool in Self.tools {
            for keys in Self.keyCombos {
                let s = spec(tool, keys)
                switch tool {
                case "pathSelection": #expect(s.glyph == .blackArrow)
                case "directSelection": #expect(s.glyph == .whiteArrow)
                case _ where ["pen", "freeformPen", "addAnchor", "deleteAnchor", "convertPoint"].contains(tool) && keys.contains(.command):
                    #expect(s.glyph == .whiteArrow)              // ⌘: Direct Selection for the moment
                default:
                    #expect(s.glyph != .blackArrow && s.glyph != .whiteArrow, "\(tool) \(keys) shows a plain arrow")
                }
            }
        }
    }

    // MARK: The art

    @Test func hotSpotsAndArtSitOnTheImage() {
        let full = CGRect(x: 0, y: 0, width: PSCursorArt.size, height: PSCursorArt.size)
        for g in Self.glyphs {
            for b in [nil] + PSCursorBadge.allCases {
                let d = PSCursorArt.drawing(PSCursorSpec(g, badge: b))
                #expect(!d.elements.isEmpty, "\(g)")
                #expect(full.insetBy(dx: 1, dy: 1).contains(d.hotSpot), "\(g) hot spot \(d.hotSpot)")
                #expect(full.insetBy(dx: -0.75, dy: -0.75).contains(d.bounds), "\(g) \(b.map(\.rawValue) ?? "") art \(d.bounds)")
            }
        }
    }

    @Test func badgesStayClearOfTheHotSpot() {
        for g in Self.glyphs {
            let d = PSCursorArt.drawing(g)
            #expect(hypot(d.badgeCenter.x - d.hotSpot.x, d.badgeCenter.y - d.hotSpot.y) >= 6, "\(g)")
        }
    }

    @Test func hotSpotsAreWhereThePointerActs() {
        func hot(_ g: PSCursorGlyph) -> CGPoint { PSCursorArt.drawing(g).hotSpot }
        // centred cursors
        for g: PSCursorGlyph in [.crosshair, .precise, .brushCentre, .target, .brushSign(.plus), .scale(angle: 45)] {
            #expect(hot(g) == CGPoint(x: 15.5, y: 15.5), "\(g)")
        }
        // tips: the lasso's rope end and the eyedropper's tip at the bottom left, arrows top left
        #expect(hot(.lasso).x < 8 && hot(.lasso).y > 24)
        #expect(hot(.eyedropper).x < 8 && hot(.eyedropper).y > 24)
        #expect(hot(.blackArrow).x < 5 && hot(.blackArrow).y < 5)
        #expect(hot(.pen).x < 6 && hot(.pen).y < 6)
        #expect(hot(.zoom(.zoomIn)) == CGPoint(x: 12.5, y: 12.5))         // the lens centre
    }

    @Test func handleAnglesAreQuantised() {
        let c = CGPoint(x: 100, y: 100)
        #expect(PSCursorLogic.handleAngle(from: c, to: CGPoint(x: 150, y: 100)) == 0)
        #expect(PSCursorLogic.handleAngle(from: c, to: CGPoint(x: 150, y: 150)) == 45)
        #expect(PSCursorLogic.handleAngle(from: c, to: CGPoint(x: 100, y: 150)) == 90)
        #expect(PSCursorLogic.handleAngle(from: c, to: CGPoint(x: 50, y: 100)) == 180)
        #expect(PSCursorLogic.handleAngle(from: c, to: CGPoint(x: 100, y: 50)) == 270)
        #expect(PSCursorLogic.handleAngle(from: c, to: CGPoint(x: 150, y: 104)) == 0)    // a little off still snaps
        #expect(PSCursorLogic.handleAngle(from: c, to: CGPoint(x: 150, y: 115)) == 15)
    }
}
