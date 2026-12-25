import CoreGraphics
import CoreImage
import Foundation

/// The Crop tool's box made real (Return, `photon doc crop`): the canvas becomes the box, then the
/// options bar's size, Fill and Delete Cropped Pixels.
public struct CropCommit: Sendable {
    /// The box before it's turned (canvas px), and its angle (degrees, clockwise).
    public var rect: CGRect
    public var angle: Double
    public var spec: CropSpec
    public var deletePixels: Bool
    public var fill: CropFill
    /// Generative Expand's engine, prompt and count.
    public var generative: GenerativeRequest?
    /// What the Background takes where the box reaches past the picture, with Fill on Background (nil: nothing).
    public var background: RGB?

    public init(rect: CGRect, angle: Double = 0, spec: CropSpec = CropSpec(), deletePixels: Bool = false, fill: CropFill = .background,
                generative: GenerativeRequest? = nil, background: RGB? = nil) {
        self.background = background
        self.rect = rect; self.angle = angle; self.spec = spec; self.deletePixels = deletePixels; self.fill = fill; self.generative = generative
    }

    public struct Result: Sendable {
        public var doc: PhotonDocument
        /// Maps the selection into the new canvas.
        public var remap: CanvasRemap
        /// Pixel layers that lost what was off the canvas.
        public var trimmed: [UUID] = []
        /// The layer Content-Aware Fill or Generative Expand made; nil when there was nothing empty to fill.
        public var fillLayer: UUID?
    }

    /// Whether committing draws pixels, so it may take a while.
    public var isSlow: Bool { deletePixels || fill.fills }

    /// The crop and its new size, no pixels touched.
    public func geometry(_ doc: PhotonDocument, renderer: DocumentRenderer? = nil) -> Result {
        let remap = DocumentOps.cropRemap(doc, to: rect, angle: angle)
        var d = remap.apply(to: doc)
        if fill == .background, let background { try? DocumentLayerOps.extendBackground(in: &d, after: remap, color: background, renderer: renderer) }
        let out = spec.output(boxWidth: Double(rect.standardized.width), boxHeight: Double(rect.standardized.height), ppi: doc.canvas.ppi)
        if spec.mode == .size, !spec.isEmpty {
            d = DocumentOps.resizeImage(d, width: out.width, height: out.height)
            d.canvas.ppi = out.ppi
        }
        return Result(doc: d, remap: remap)
    }

    public func apply(to doc: PhotonDocument, renderer: DocumentRenderer) async throws -> Result {
        var r = geometry(doc, renderer: renderer)
        if fill == .contentAware, let hole = try Self.empty(after: r.remap, in: r.doc, renderer: renderer) {
            let fmt = r.doc.canvas.pixelFormat, settings = ContentAwareFillSettings()
            let comp = ContentAwareDocument.composite(r.doc, upTo: nil, renderer: renderer)
            let grey = ContentAwareDocument.selectionImage(hole, doc: r.doc, package: renderer.package)
            let plan = try ContentAwareFillOp.plan(selection: grey, canvas: r.doc.size, settings: settings,
                                                   maxEdge: ContentAwareFillOp.fullQualityEdge, composite: comp, format: fmt)
            let patch = try await ContentAwareFillOp.fill(plan, composite: comp, settings: settings, format: fmt).patch
            r.fillLayer = try ContentAwareDocument.applyFill(patch, selection: hole, output: .newLayer, active: r.doc.layers.last?.id,
                                                             in: &r.doc, renderer: renderer)
        }
        if fill == .generativeExpand {
            guard let q = generative else { throw GenerativeError.noEngine }
            if let no = GenerativeDocument.refusal(doc.canvas) { throw no }
            // nothing past the picture: an ordinary crop, and no engine is asked
            if let hole = try Self.empty(after: r.remap, in: r.doc, renderer: renderer) {
                let made = try await GenerativeDocument.fill(hole, request: q, kind: .expand, active: r.doc.layers.last?.id, in: r.doc, renderer: renderer)
                r.doc = made.doc; r.fillLayer = made.layer
            }
        }
        if deletePixels {
            let whole = r.doc
            r.trimmed = try Self.trimLayers(in: &r.doc, renderer: renderer)
            r.doc.followComps(from: whole)
        }
        return r
    }

    /// Where the new canvas reaches past the old one and nothing is drawn, as a selection; it takes
    /// in the picture's soft edge, so the fill leaves no seam. Nil when there's no such place.
    static func empty(after remap: CanvasRemap, in d: PhotonDocument, renderer: DocumentRenderer) throws -> Mask? {
        let k = CGAffineTransform(scaleX: d.size.width / remap.newSize.width, y: d.size.height / remap.newSize.height)
        let old = CGRect(origin: .zero, size: remap.oldSize)
        let quad = [CGPoint(x: old.minX, y: old.minY), CGPoint(x: old.maxX, y: old.minY), CGPoint(x: old.maxX, y: old.maxY), CGPoint(x: old.minX, y: old.maxY)]
            .map { $0.applying(remap.map).applying(k) }
        let W = d.canvas.width, H = d.canvas.height, ext = CGRect(x: 0, y: 0, width: W, height: H)
        let outside = DocumentSelection.image(DocumentSelection.inverse(DocumentSelection.polygon(quad, canvas: d.size)), width: W, height: H, rasters: nil)
        guard DocumentSelection.bounds(DocumentSelection.inverse(DocumentSelection.polygon(quad, canvas: d.size)), canvas: d.size, rasters: nil) != nil else { return nil }
        let clear = DocumentSelection.alphaAsGrey(renderer.render(d, scale: 1).composited(over: CIImage(color: .clear).cropped(to: ext)).cropped(to: ext))
            .applyingFilter("CIColorInvert")
        // both: past the old edge, and see-through
        let both = outside.applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: clear])
        let hard = both.applyingFilter("CIColorThreshold", parameters: ["inputThreshold": 0.02])
            .clampedToExtent().applyingFilter("CIMorphologyRectangleMaximum", parameters: ["inputWidth": 5, "inputHeight": 5]).cropped(to: ext)
        let bmp = SelectionBitmap(hard, width: W, height: H)
        guard !bmp.isEmpty() else { return nil }
        return Mask(base: 0, items: [MaskItem(.add, .raster(id: try DocumentSelection.freeze(bmp, into: renderer.package)))])
    }

    /// Delete Cropped Pixels: pixel layers keep only what's on the canvas. Smart objects, text and
    /// shapes stay whole, as in Photoshop. Returns the layers that changed.
    static func trimLayers(in d: inout PhotonDocument, renderer: DocumentRenderer) throws -> [UUID] {
        let canvas = d.canvasRect, ext = CGRect(origin: .zero, size: canvas.size)
        var out: [UUID] = []
        for l in d.allLayers {
            guard case .paint = l.content, let b = d.bounds(of: l), b.minX.isFinite, b.maxX.isFinite, b.minY.isFinite, b.maxY.isFinite,
                  !canvas.insetBy(dx: -0.5, dy: -0.5).contains(b) else { continue }
            let px = DocumentPixelMove.layerPixels([l], frame: canvas, in: d, renderer: renderer)
            guard let cg = renderer.cgImage(px.keepingInk { $0.composited(over: CIImage(color: .clear).cropped(to: ext)) }, format: d.canvas.pixelFormat) else {
                throw DocumentError.unreadable(renderer.package.directory, "couldn't draw “\(l.name)” to crop it")
            }
            let content = LayerBaking.content(try renderer.package.addAsset(image: cg, format: d.canvas.pixelFormat), canvas)
            let n = try DocumentPixelMove.replacingContent(l, with: content, in: d, package: renderer.package)
            d.update(l.id) { $0 = n }
            out.append(l.id)
        }
        return out
    }
}
