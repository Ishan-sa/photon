import Foundation

/// File ▸ Automate ▸ Fit Image: the document as large as fits in a width and a height, its proportions kept.
public struct FitImage: Codable, Equatable, Sendable {
    public var width: Int
    public var height: Int
    public var dontEnlarge: Bool

    public init(width: Int, height: Int, dontEnlarge: Bool = false) { self.width = width; self.height = height; self.dontEnlarge = dontEnlarge }

    public static let sizes = 1...30_000
    public var problem: String? { Self.sizes.contains(width) && Self.sizes.contains(height) ? nil : "Width and height are 1 to 30,000 pixels." }

    /// The size it comes to; nil when the document has it already.
    public func size(for c: DocCanvas) -> (Int, Int)? {
        let w = Double(c.width), h = Double(c.height)
        var k = min(Double(width) / w, Double(height) / h)
        if dontEnlarge { k = min(k, 1) }
        let to = (max(1, Int((w * k).rounded())), max(1, Int((h * k).rounded())))
        return to == (c.width, c.height) ? nil : to
    }

    public func run(on doc: PhotonDocument) -> PhotonDocument {
        size(for: doc.canvas).map { DocumentOps.resizeImage(doc, width: $0.0, height: $0.1) } ?? doc
    }
}
