import Foundation
import Testing
@testable import PhotonCore

/// Photoshop's spring-loaded tools: hold a tool key to borrow the tool, let go to get yours back.
struct SpringLoadedToolTests {
    typealias Spring = SpringLoadedTool<String>
    let z: UInt16 = 6, r: UInt16 = 15, b: UInt16 = 11

    @Test func holdingTheKeyReturnsToThePreviousTool() {
        var s = Spring()
        s.keyDown(keyCode: z, from: "brush", to: "zoom", at: 10)
        #expect(s.keyUp(keyCode: z, at: 10.8, current: "zoom", dragging: false) == "brush")
        #expect(!s.isHolding)
    }

    @Test func aQuickTapSwitchesForGood() {
        var s = Spring()
        s.keyDown(keyCode: z, from: "brush", to: "zoom", at: 10)
        #expect(s.keyUp(keyCode: z, at: 10.1, current: "zoom", dragging: false) == nil)
        #expect(!s.isHolding)
    }

    @Test func usingTheToolDuringEvenAShortHoldReturns() {
        var s = Spring()
        s.keyDown(keyCode: r, from: "lasso", to: "rotateView", at: 0)
        s.noteUse()
        #expect(s.keyUp(keyCode: r, at: 0.1, current: "rotateView", dragging: false) == "lasso")
    }

    @Test func releasedMidDragReturnsWhenTheDragEnds() {
        var s = Spring()
        s.keyDown(keyCode: z, from: "brush", to: "zoom", at: 0)
        s.noteUse()
        #expect(s.keyUp(keyCode: z, at: 1, current: "zoom", dragging: true) == nil)
        #expect(s.isHolding)
        #expect(s.dragEnded(current: "zoom") == "brush")
        #expect(!s.isHolding)
    }

    @Test func aDragEndingWithTheKeyStillDownChangesNothing() {
        var s = Spring()
        s.keyDown(keyCode: z, from: "brush", to: "zoom", at: 0)
        s.noteUse()
        #expect(s.dragEnded(current: "zoom") == nil)
        #expect(s.isHolding)
    }

    @Test func anotherKeysReleaseIsIgnored() {
        var s = Spring()
        s.keyDown(keyCode: z, from: "brush", to: "zoom", at: 0)
        #expect(s.keyUp(keyCode: r, at: 1, current: "zoom", dragging: false) == nil)
        #expect(s.isHolding)
    }

    @Test func aToolPickedAnotherWayIsKept() {
        var s = Spring()
        s.keyDown(keyCode: z, from: "brush", to: "zoom", at: 0)
        #expect(s.keyUp(keyCode: z, at: 1, current: "move", dragging: false) == nil)
        #expect(!s.isHolding)
    }

    @Test func aSecondHeldKeyStillReturnsToTheFirstTool() {
        var s = Spring()
        s.keyDown(keyCode: z, from: "brush", to: "zoom", at: 0)
        s.keyDown(keyCode: r, from: "zoom", to: "rotateView", at: 0.5)
        #expect(s.keyUp(keyCode: r, at: 1.2, current: "rotateView", dragging: false) == "brush")
    }

    @Test func borrowingBackTheOriginalToolEndsTheHold() {
        var s = Spring()
        s.keyDown(keyCode: z, from: "brush", to: "zoom", at: 0)
        s.keyDown(keyCode: b, from: "zoom", to: "brush", at: 0.5)
        #expect(!s.isHolding)
    }

    @Test func noChangeOfToolIsNoHold() {
        var s = Spring()
        s.keyDown(keyCode: z, from: "zoom", to: "zoom", at: 0)
        #expect(!s.isHolding)
    }

    @Test func losingTheKeyboardReturnsAtOnce() {
        var s = Spring()
        s.keyDown(keyCode: z, from: "brush", to: "zoom", at: 0)
        #expect(s.abandon(current: "zoom") == "brush")
        #expect(s.abandon(current: "zoom") == nil)
    }

    @Test func commandLendsMoveToPaintingAndSelectionTools() {
        #expect(PSCursorLogic.commandBorrowsMove.contains("brush"))
        #expect(PSCursorLogic.commandBorrowsMove.contains("cloneStamp"))
        #expect(PSCursorLogic.commandBorrowsMove.contains("gradient"))
        // the selection tools: ⌘-drag moves the selected pixels, as in Photoshop
        for t in ["rectMarquee", "ellipseMarquee", "lasso", "polygonLasso", "magicWand", "quickSelection", "objectSelection"] {
            #expect(PSCursorLogic.commandBorrowsMove.contains(t))
        }
        // the Pen's ⌘ is Direct Selection, Move is Move
        for t in ["pen", "move", "hand", "zoom", "type", "pathSelection"] {
            #expect(!PSCursorLogic.commandBorrowsMove.contains(t))
        }
    }
}
