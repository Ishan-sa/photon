import Foundation

// A new document's Background is stored as a solid colour. In Photoshop it is pixels, so what fills
// or paints it does that to the Background itself. It becomes a pixel layer with that colour in it,
// still the Background, the first time something does.

extension DocLayer {
    /// The Background as a plain colour, which painting turns into pixels.
    public var isPlainBackground: Bool {
        guard isBackground, locks.canPaint, mask == nil, case .fill(let f) = content, case .solid = f.kind else { return false }
        return true
    }

    /// The Background, holding pixels (or a plain colour that painting turns into them).
    public var isPixelBackground: Bool {
        if isPlainBackground { return true }
        guard isBackground, locks.canPaint, mask == nil, case .paint = content else { return false }
        return true
    }
}

extension DocumentLayerOps {
    /// Layer `id` with its colour as pixels, if it is a plain Background; anything else stays as it is.
    public static func paintableBackground(_ id: UUID?, in d: inout PhotonDocument) {
        guard let id, let l = d.layer(id), l.isPlainBackground, case .fill(let f) = l.content, case .solid(let color) = f.kind,
              case .paint(var p) = makePixelLayer(in: d).content else { return }
        p.items = [.fill(PaintFill(color: color, area: DocumentSelection.all))]
        d.update(id) { $0.content = .paint(p) }
    }
}
