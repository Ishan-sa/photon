import CoreGraphics
import CoreImage
import Foundation

/// Image ▸ Calculations…: blends two channels into a new one. Source 1 goes over Source 2 with the
/// same blending as Apply Image; the result is grey, and becomes a new channel (a saved selection),
/// a new document or the selection.
public struct Calculations: Equatable, Sendable {
    /// `.rgb` is the dialog's Gray: the picture's brightness.
    public var source1 = ApplyImage.Picture()
    public var source2 = ApplyImage.Picture()
    public var blending = ApplyImage.Blending.mode(.multiply)
    /// 0…100.
    public var opacity: Double = 100
    /// 1…2 and −255…255, for Add and Subtract.
    public var scale: Double = 1
    public var offset: Double = 0
    /// Limits Source 1: where it's black, Source 2 stays.
    public var mask: ApplyImage.Picture?

    public init() {}

    public enum Output: String, Hashable, Sendable, CaseIterable {
        case newChannel, newDocument, selection
        public var label: String {
            switch self {
            case .newChannel: "New Channel"
            case .newDocument: "New Document"
            case .selection: "Selection"
            }
        }
    }

    /// Apply Image's list without Darker Color and Lighter Color: on one channel those are Darken and Lighten.
    public static let blendings: [[ApplyImage.Blending]] = ApplyImage.Blending.groups.map { $0.filter { $0 != .mode(.darkerColor) && $0 != .mode(.lighterColor) } }

    public static func label(_ c: ApplyImage.Channel, in doc: PhotonDocument) -> String { c == .rgb ? "Gray" : ApplyImage.label(c, in: doc) }

    /// `p` as opaque grey numbers: empty parts of a layer are white, as its channels show them.
    private static func channel(_ p: ApplyImage.Picture, _ o: ApplyImage.Origin) throws -> CIImage {
        var q = p
        q.invert = false
        let frame = o.doc.canvasRect
        let g = try ApplyImage.grey(q, o, frame: frame)
        let full = g.composited(over: CIImage(color: .white)).cropped(to: CGRect(origin: .zero, size: frame.size))
        return p.invert ? ApplyImage.inverted(full) : full
    }

    /// Reads both sources and the mask. `maxEdge` makes them smaller (a preview).
    public func inputs(_ one: ApplyImage.Origin, _ two: ApplyImage.Origin, mask maskFrom: ApplyImage.Origin? = nil, maxEdge: CGFloat = .infinity) throws -> ApplyImage.Inputs {
        let own = mask == nil ? nil : (maskFrom ?? one)
        for d in [two, own].compactMap({ $0 }) where !ApplyImage.fits(d.doc, one.doc) {
            throw ApplyImage.Failure.size("Calculations needs sources with the same pixel dimensions: one is \(one.doc.canvas.width) × \(one.doc.canvas.height), another \(d.doc.canvas.width) × \(d.doc.canvas.height).")
        }
        let frame = one.doc.canvasRect, k = min(1, maxEdge / max(frame.width, frame.height, 1))
        func kept(_ i: CIImage) -> CIImage { ApplyImage.kept(i, frame: frame, scale: k) }
        return ApplyImage.Inputs(base: kept(try Self.channel(source2, two)), source: kept(try Self.channel(source1, one)),
                                 limit: try mask.map { kept(try Self.channel($0, own!)) }, scale: k, frame: frame, target: .mask)
    }

    private func grey(_ i: ApplyImage.Inputs) -> CIImage {
        var a = ApplyImage()
        a.blending = blending; a.opacity = opacity; a.scale = scale; a.offset = offset
        return a.blend(i, preserve: false)
    }

    /// The result's values (at the inputs' size).
    public func values(_ i: ApplyImage.Inputs, deep: Bool = false) -> SelectionBitmap { ApplyImage.bits(grey(i), deep: deep) }

    /// The result as a selection, its picture stored in `package`.
    public func selection(_ i: ApplyImage.Inputs, into package: DocumentPackage) throws -> Mask {
        Mask(base: 0, items: [MaskItem(.add, .raster(id: try DocumentSelection.freeze(values(i, deep: package.deepMasks), into: package)))])
    }

    /// Alpha 1, Alpha 2…: the first that isn't taken.
    public static func channelName(in doc: PhotonDocument) -> String {
        let taken = Set(doc.savedSelections.map(\.name))
        return (1...).lazy.map { "Alpha \($0)" }.first { !taken.contains($0) }!
    }

    /// A document of `like`'s size, profile and depth with the result as its Background.
    public func document(_ i: ApplyImage.Inputs, like: PhotonDocument, into package: DocumentPackage) throws -> PhotonDocument {
        try package.ensureFolders()
        var like = like
        if like.canvas.hasPlanes { like.canvas.colorSpace = .workingGray }              // one channel's numbers aren't inks
        let f = like.canvas.pixelFormat
        guard let cg = DocumentPixels.cgImage(DocumentNumbers(like).decode(grey(i)), f) else { throw PixelAdjustError.failed("Couldn't render the result.") }
        let id = try package.addAsset(image: cg, format: f)
        var l = DocLayer(.paint(PaintContent(width: cg.width, height: cg.height, transform: .centred(in: like.canvas), bitmapAssetID: id)), name: "Background")
        l.isBackground = true
        return PhotonDocument(canvas: like.canvas, layers: [l])
    }
}
