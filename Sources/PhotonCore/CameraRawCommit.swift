import CoreGraphics
import Foundation

extension PhotonDocument {
    /// The image layer's Camera Raw settings, or nil if `id` isn't an image layer.
    public func cameraRawSettings(of id: UUID) -> EditSettings? {
        guard let l = layer(id), case .image(let c) = l.content else { return nil }
        return c.settings
    }

    /// Camera Raw Filter's OK: puts `settings` on image layer `id`. `size` is the developed
    /// (cropped, turned) size in px; when it differs, the layer's pixel size follows and its
    /// transform stays as it was (same centre, same scale), like a smart object whose contents
    /// changed. Returns false if `id` isn't an image layer.
    @discardableResult
    public mutating func applyCameraRaw(_ settings: EditSettings, size: CGSize?, to id: UUID) -> Bool {
        guard cameraRawSettings(of: id) != nil else { return false }
        return update(id) { l in
            guard case .image(var c) = l.content else { return }
            c.settings = settings
            if let size, size.width >= 1, size.height >= 1 {
                c.pixelWidth = Int(size.width.rounded())
                c.pixelHeight = Int(size.height.rounded())
            }
            l.content = .image(c)
        }
    }
}
