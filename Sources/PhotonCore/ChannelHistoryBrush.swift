import CoreGraphics
import CoreImage
import Foundation

// The History Brush on an alpha channel or a layer mask: it paints the greys the channel had in an
// earlier state (a History state, a snapshot) back into it.

extension DocumentChannels {
    /// Channel `id` (an alpha channel, or a layer for its mask) as it was in `source`.
    public static func earlier(_ id: UUID, in source: PhotonDocument, canvas: DocCanvas, width: Int, height: Int, renderer: DocumentRenderer) throws -> SelectionBitmap {
        guard source.canvas.width == canvas.width, source.canvas.height == canvas.height else { throw DocHistoryBrush.Refusal.canvasChanged }
        if source.layer(id) != nil {
            guard let m = maskPicture(of: id, in: source, width: width, height: height, renderer: renderer) else { throw DocHistoryBrush.Refusal.noCorrespondingChannel }
            return m
        }
        guard let s = source.alpha(id) else { throw DocHistoryBrush.Refusal.noCorrespondingChannel }
        return SelectionBitmap(picture(s, width: width, height: height, package: renderer.package), width: width, height: height, deep: canvas.deepMasks)
    }

    /// `v` with a History Brush stroke that paints `from` on it (the same size).
    public static func painted(_ s: PaintStroke, from: SelectionBitmap, on v: SelectionBitmap, package: DocumentPackage) throws -> SelectionBitmap {
        guard let picture = brushSource(from) else { throw DocHistoryBrush.Refusal.unreadable }
        var s = s
        s.sourceAssetID = "earlier"                            // it comes from `source`, not the package
        return try painted([.stroke(s)], on: v, package: package, source: { _ in picture })
    }

    /// A History Brush stroke (canvas px, clipped on the canvas) on an alpha channel.
    public static func historyBrush(_ s: PaintStroke, from source: PhotonDocument, on id: UUID, in doc: inout PhotonDocument, renderer: DocumentRenderer) throws {
        guard let now = doc.alpha(id) else { throw ChannelError.missing }
        let from = try earlier(id, in: source, canvas: doc.canvas, width: doc.canvas.width, height: doc.canvas.height, renderer: renderer)
        try set(id, to: painted(s, from: from, on: values(now, in: doc, package: renderer.package), package: renderer.package), in: &doc, package: renderer.package)
    }
}
