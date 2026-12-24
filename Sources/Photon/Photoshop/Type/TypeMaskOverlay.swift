import AppKit
import PhotonCore
import SwiftUI

// The Type Mask tools (T): the canvas is under Quick Mask's red while the text is typed, clear where
// the letters are; ⌘Return, ✓ or another tool makes them the selection, Esc leaves it as it was.

struct TypeMaskOverlay: View {
    let doc: DocumentModel
    let mapping: CanvasMapping
    let text: TextContent
    let layout: TypeLayout

    var body: some View {
        let s = doc.document.size
        Canvas { ctx, _ in
            ctx.opacity = 0.5
            ctx.drawLayer { c in
                let corners = [CGPoint.zero, CGPoint(x: s.width, y: 0), CGPoint(x: s.width, y: s.height), CGPoint(x: 0, y: s.height)].map(mapping.toView)
                c.fill(Path { p in p.addLines(corners); p.closeSubpath() }, with: .color(Color(.sRGB, red: 1, green: 0, blue: 0)))
                c.blendMode = .destinationOut
                let t = text.transform.affine(content: layout.size).concatenating(mapping.viewTransform)
                for g in layout.glyphPaths() { c.fill(Path(g).applying(t), with: .color(.black)) }
            }
        }
        .allowsHitTesting(false)
    }
}

extension DocumentModel {
    /// The Type Mask tools' ✓: the letters become the selection, one History step.
    func selectTypeMask(_ t: TextContent) {
        guard !t.plainText.isEmpty else { return }
        do {
            guard let m = try TypeMask.selection(t, canvas: document.size, ppi: document.canvas.ppi, into: package) else { NSSound.beep(); return }
            setSelection(m, label: "Type Mask")
        } catch { DocumentSession.shared.alert = error.localizedDescription }
    }
}
