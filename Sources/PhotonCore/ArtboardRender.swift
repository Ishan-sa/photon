import CoreGraphics
import CoreImage
import Foundation

// Compositing an artboard (Artboards.swift): its layers over its background, as an isolated
// group, shown only inside its rectangle, then over what's below at the artboard's opacity.

extension DocumentRenderPass {
    /// The artboard's rectangle in the render's space (y up, at scale).
    func artboardBox(_ a: Artboard) -> CGRect {
        let r = a.rect
        return CGRect(x: r.minX * s, y: (CGFloat(doc.canvas.height) - r.maxY) * s, width: r.width * s, height: r.height * s)
            .intersection(canvas)
    }

    func compositeArtboard(_ l: DocLayer, _ g: GroupContent, _ a: Artboard, onto acc: CIImage) -> CIImage {
        let box = artboardBox(a)
        guard !box.isNull, !box.isEmpty else { return acc }
        // the background's numbers as they are (the compositor's encoded values; a linear colour
        // space keeps Core Image from converting them). DocKernels.constant isn't bounded by its
        // extent when cropped, so it can't be used for a part of the canvas.
        let base: CIImage = a.fillColor.flatMap { c in
            CIColor(red: c.r, green: c.g, blue: c.b, alpha: 1, colorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!)
                .map { CIImage(color: $0).cropped(to: box) }
        } ?? clear
        knockoutScopes.append(base)
        defer { knockoutScopes.removeLast() }
        let inside = composite(g.children, onto: base).cropped(to: box)
        let over = inside.composited(over: acc).cropped(to: canvas)
        return l.opacity >= 1 ? over : DocKernels.mix(acc, over, mask: nil, opacity: l.opacity, extent: canvas)
    }
}
