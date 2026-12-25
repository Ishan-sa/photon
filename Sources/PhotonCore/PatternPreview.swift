import CoreGraphics
import CoreImage
import Foundation

// View ▸ Pattern Preview: the document as a tile that repeats. A layer that goes over an edge comes
// back in on the other side, so what Define Pattern takes has no seam.

public enum PatternPreview {
    /// Artboards have no one tile (Photoshop has the command off for them too).
    public static func canShow(_ doc: PhotonDocument) -> Bool { !doc.hasArtboards }

    /// The document with each layer that crosses an edge there again on the opposite side, right
    /// under itself. Only for showing: the copies have ids of their own.
    public static func wrapped(_ doc: PhotonDocument, renderer: DocumentRenderer) -> PhotonDocument {
        guard canShow(doc) else { return doc }
        var d = doc
        d.layers = wrapped(doc.layers, doc, renderer)
        return d
    }

    private static func wrapped(_ layers: [DocLayer], _ doc: PhotonDocument, _ renderer: DocumentRenderer) -> [DocLayer] {
        var out: [DocLayer] = [], i = 0
        while i < layers.count {
            // a layer goes with the ones clipped to it
            var j = i + 1
            while j < layers.count, layers[j].clipped { j += 1 }
            var stack = Array(layers[i..<j])
            let base = stack[0]
            i = j
            if stack.count == 1, case .group(var g) = base.content, g.passThrough, base.mask == nil, base.vectorMask == nil, base.styles.isEmpty {
                g.children = wrapped(g.children, doc, renderer)          // its layers take their places one by one
                stack[0].content = .group(g)
                out += stack
                continue
            }
            if base.visible, !base.isBackground {
                for s in shifts(renderer.boundsWithEffects(of: base, in: doc), doc.size) {
                    let move = CanvasRemap(map: CGAffineTransform(translationX: s.x, y: s.y), oldSize: doc.size, newSize: doc.size)
                    out += stack.map { DocumentLayerOps.freshCopy(move.apply(to: $0)) }
                }
            }
            out += stack
        }
        return out
    }

    /// The moves by whole tiles that bring a part of `box` that lies off the canvas onto it.
    static func shifts(_ box: CGRect?, _ size: CGSize) -> [CGPoint] {
        guard let b = box, !b.isNull, !b.isInfinite, b.width >= 0.5, b.height >= 0.5, !CGRect(origin: .zero, size: size).contains(b) else { return [] }
        func steps(_ lo: CGFloat, _ hi: CGFloat, _ n: CGFloat) -> ClosedRange<Int> {
            // tile k is [k n, (k+1) n): moving by -k brings it home; far-off parts are let go
            let a = Int(max(-8, (lo / n).rounded(.down))), z = Int(min(8, (hi / n).rounded(.up) - 1))
            return a <= z ? a...z : a...a
        }
        var out: [CGPoint] = []
        for v in steps(b.minY, b.maxY, size.height) {
            for h in steps(b.minX, b.maxX, size.width) where h != 0 || v != 0 {
                out.append(CGPoint(x: -CGFloat(h) * size.width, y: -CGFloat(v) * size.height))
            }
        }
        return out
    }

    /// The tile repeated `across` by `down` (at `scale`), as the canvas shows it. `look`: a proof, given the render itself.
    public static func tiled(_ doc: PhotonDocument, renderer: DocumentRenderer, across: Int, down: Int, scale: CGFloat = 1,
                             look: ((CIImage) -> CIImage)? = nil) -> CIImage {
        let tile = wrapped(doc, renderer: renderer)
        // a tile is a whole number of pixels, or the seams between them would show
        let one = look.map { DocumentRenderer.wholePixels($0(renderer.render(tile, scale: scale)), doc.size, scale) } ?? renderer.picture(tile, scale: scale), e = one.extent
        var out = CIImage.empty()
        for y in 0..<max(1, down) {
            for x in 0..<max(1, across) {
                out = one.transformed(by: CGAffineTransform(translationX: CGFloat(x) * e.width, y: CGFloat(y) * e.height)).composited(over: out)
            }
        }
        return out.cropped(to: CGRect(x: e.minX, y: e.minY, width: e.width * CGFloat(max(1, across)), height: e.height * CGFloat(max(1, down))))
    }
}
