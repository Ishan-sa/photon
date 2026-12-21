import CoreGraphics
import Foundation

// File ▸ New's Artboards checkbox: Photoshop makes the document as one artboard, "Artboard 1", the
// size of the canvas, holding an empty "Layer 1". There's no Background layer: Background
// Contents becomes the artboard's background colour (White, Black, Transparent or the colour).

extension DocumentFactory {
    /// A new document that is one artboard (File ▸ New with Artboards on).
    public static func blankArtboard(width: Int, height: Int, ppi: Double = 72, background: DocumentBackground = .white,
                                     color: RGB = RGB(1, 1, 1), colorSpace: DocColorSpace = .sRGB, bitDepth: Int = 8) -> PhotonDocument {
        let canvas = DocCanvas(width: width, height: height, ppi: ppi, colorSpace: colorSpace, bitDepth: bitDepth)
        var doc = PhotonDocument(canvas: canvas)
        let kind: ArtboardBackgroundKind = switch background {
        case .white: .white
        case .black: .black
        case .transparent: .transparent
        case .color: .other
        }
        let id = ArtboardOps.add(CGRect(x: 0, y: 0, width: width, height: height), name: "Artboard 1", background: kind,
                                 color: background == .color ? color : (background == .black ? .black : .white), to: &doc, grow: false)
        let layer = DocLayer(.paint(PaintContent(width: width, height: height, transform: .centred(in: canvas))), name: "Layer 1")
        if let i = doc.layers.firstIndex(where: { $0.id == id }), case .group(var g) = doc.layers[i].content {
            g.children = [layer]
            doc.layers[i].content = .group(g)
        }
        return doc
    }
}
