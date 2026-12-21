import CoreGraphics
import Foundation
import Testing
@testable import PhotonCore

/// File ▸ New's Artboards checkbox: one artboard the size of the canvas holding Layer 1; the
/// background contents become the artboard's colour and there's no Background layer.
struct ArtboardDocumentTests {
    @Test func newDocumentAsOneArtboard() {
        let d = DocumentFactory.blankArtboard(width: 1080, height: 1350, ppi: 72, background: .white)
        #expect(d.layers.count == 1)
        let a = d.layers[0]
        #expect(a.isArtboard && a.name == "Artboard 1")
        #expect(a.artboardRect == CGRect(x: 0, y: 0, width: 1080, height: 1350))
        #expect(a.artboard?.background == .white)
        #expect(a.children.map(\.name) == ["Layer 1"])
        #expect(d.layers.filter(\.isBackground).isEmpty)
        #expect(d.canvas.width == 1080 && d.canvas.height == 1350)
    }

    @Test func backgroundContentsBecomeTheArtboardsColour() {
        #expect(DocumentFactory.blankArtboard(width: 10, height: 10, background: .black).layers[0].artboard?.background == .black)
        #expect(DocumentFactory.blankArtboard(width: 10, height: 10, background: .transparent).layers[0].artboard?.background == .transparent)
        let c = DocumentFactory.blankArtboard(width: 10, height: 10, background: .color, color: RGB(0, 0.5, 1)).layers[0].artboard
        #expect(c?.background == .other && c?.color == RGB(0, 0.5, 1))
    }
}
