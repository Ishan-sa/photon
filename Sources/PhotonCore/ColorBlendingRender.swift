import CoreImage
import Foundation

// Blend RGB Colors Using Gamma: whatever mixes colours is done in light raised to 1/gamma, and the composite goes
// back to the document's numbers after each layer, so that everything else (Blend If, adjustments, masks) reads the
// numbers it always did. Off (Photoshop's default), none of this runs.

extension DocKernels {
    static func toBlend(_ i: CIImage, _ gamma: Double) -> CIImage { color("docToBlend").apply(extent: i.extent, arguments: [i, gamma]) ?? i }
    static func fromBlend(_ i: CIImage, _ gamma: Double) -> CIImage { color("docFromBlend").apply(extent: i.extent, arguments: [i, gamma]) ?? i }
}

extension StyleStack {
    func inBlend(_ gamma: Double) -> Self {
        func c(_ l: [DocumentRenderPass.StyleImage]) -> [DocumentRenderPass.StyleImage] { l.map { .init(image: DocKernels.toBlend($0.image, gamma), blend: $0.blend, opacity: $0.opacity) } }
        var s = self
        s.behind = c(behind); s.interior = c(interior); s.top = c(top)
        return s
    }
}

extension DocumentRenderPass.Output {
    func inBlend(_ gamma: Double) -> Self {
        var o = self
        o.masked = DocKernels.toBlend(masked, gamma); o.styles = styles.inBlend(gamma)
        return o
    }
}

extension DocumentRenderPass {
    /// Text mixes its soft edges in its own gamma, in Normal mode, unless Color Settings turns that off. Ink and Lab
    /// numbers are no light, so text there mixes as every other layer does.
    func blendsAsText(_ l: DocLayer) -> Bool {
        if blending.blendsText, plane == nil, !isLab, !isLight, case .text = l.content { return l.blend == .normal }
        return false
    }

    /// Blend RGB Colors Using Gamma's, nil when off or in a document whose colours aren't RGB.
    var rgbGamma: Double? { doc.canvas.isGray || doc.canvas.hasPlanes || isLight || plane != nil ? nil : blending.rgb }

    /// `mix` of two pictures in their numbers, as colours mix.
    func mixColors(_ a: CIImage, _ b: CIImage, mask: CIImage?, opacity: Double) -> CIImage {
        guard let g = rgbGamma else { return DocKernels.mix(a, b, mask: mask, opacity: opacity, extent: canvas) }
        return DocKernels.fromBlend(DocKernels.mix(DocKernels.toBlend(a, g), DocKernels.toBlend(b, g), mask: mask, opacity: opacity, extent: canvas), g)
    }

    /// `applyStyles` on a picture in its numbers, as colours mix.
    func applyStyleColors(_ list: [StyleImage], onto a: CIImage, opacity k: Double = 1) -> CIImage {
        guard let g = rgbGamma, !list.isEmpty else { return applyStyles(list, onto: a, opacity: k) }
        let l = list.map { StyleImage(image: DocKernels.toBlend($0.image, g), blend: $0.blend, opacity: $0.opacity) }
        return DocKernels.fromBlend(applyStyles(l, onto: DocKernels.toBlend(a, g), opacity: k), g)
    }
}
