import CoreGraphics
import CoreImage
import Foundation

// Moving selected pixels, as Photoshop's Move tool does with a selection (and Free Transform with
// a selection): the selected pixels of a layer are lifted into a floating piece, leaving a hole
// (transparency, or the background colour on the Background), and dropped back into the layer
// where they end up. The app keeps the piece floating across drags until something else changes
// the document, so moving it again doesn't cut twice.
//
// While it floats the piece is an ordinary pixel layer just above its target (so the canvas,
// Free Transform and the History all work as usual); `drop` merges it into the target.
//
// Pixels are composited in the document's colours, at full size; the target becomes a pixel
// layer whose bitmap covers the canvas and anything moved past its edges (nothing is clipped).
// Linked masks and vector masks are re-expressed so they stay where they are on the canvas.
//
// With some colour channels selected only those move: the hole takes the background colour's grey, as
// Delete leaves there, and the other channels and the transparency stay (`ColorChannels.keep`).

public enum DocumentPixelMove {
    /// What a move of selected pixels does to `layer`.
    public enum Target: Equatable, Sendable {
        /// Its own pixels move (a pixel layer).
        case pixels
        /// Photon's Background is a photo or a colour fill, never pixels: the moved pixels and the
        /// hole (in the background colour) go on a new pixel layer just above it.
        case newLayerAbove
        /// Photoshop refuses (a smart object, type or shape layer; locked pixels): the alert's text.
        case refused(String)
        /// Nothing to move pixels of (adjustment, fill and group layers): the Move tool moves the layer.
        case wholeLayer
    }

    public static func target(_ l: DocLayer) -> Target {
        switch l.content {
        case .paint:
            if !l.isBackground && (l.locks.all || !l.locks.canPaint || !l.locks.canMove) {
                return .refused("Could not use the move tool because the layer “\(l.name)” is locked.")
            }
            return .pixels
        case .image:
            if l.isBackground { return .newLayerAbove }
            return .refused("Could not complete your request because the smart object is not directly editable.")
        case .fill:
            return l.isBackground ? .newLayerAbove : .wholeLayer
        case .text:
            return .refused("Could not complete your request because the type layer “\(l.name)” must be rasterized first.")
        case .shape:
            return .refused("Could not complete your request because the shape layer “\(l.name)” must be rasterized first.")
        case .adjustment, .group:
            return .wholeLayer
        }
    }

    /// What stays behind where the pixels were lifted from.
    public enum Rest: Equatable, Sendable {
        /// The layer minus the selected pixels (transparent there).
        case cut
        /// The layer with the selected area filled with this colour (the Background).
        case cutTo(RGB)
        /// The layer as it was (⌥ duplicates the pixels).
        case keep
        /// Only the hole, in this colour (a new layer above Photon's Background).
        case holeOnly(RGB)
        /// Nothing (a duplicate on a new layer above Photon's Background).
        case empty
    }

    /// A lifted piece: the rest of the layer and the selected pixels, as embedded bitmaps.
    public struct Lift: Equatable, Sendable {
        /// The rest, covering `restFrame` (canvas px).
        public var restAsset: String
        public var restFrame: CGRect
        /// The selected pixels, covering `pieceRect` (canvas px) where they were lifted from.
        public var pieceAsset: String
        public var pieceRect: CGRect
        /// Only these colour channels of the layer move (nil = the pixels, all of them).
        public var channels: ColorChannels?
        public init(restAsset: String, restFrame: CGRect, pieceAsset: String, pieceRect: CGRect, channels: ColorChannels? = nil) {
            self.restAsset = restAsset; self.restFrame = restFrame; self.pieceAsset = pieceAsset; self.pieceRect = pieceRect; self.channels = channels
        }
    }

    public enum MoveError: Error, LocalizedError, Equatable {
        case empty
        case failed(String)
        public var errorDescription: String? {
            switch self {
            case .empty: "Could not complete your request because the selected area is empty."
            case .failed(let s): s
            }
        }
    }

    // MARK: Lifting

    /// Lifts the selected pixels of `source` (canvas-normalised `selection`; nil = all it has), or
    /// only some colour channels of them.
    public static func lift(_ source: UUID, selection: Mask?, rest: Rest, channels: ColorChannels? = nil, in doc: PhotonDocument,
                            renderer: DocumentRenderer, package: DocumentPackage) throws -> Lift {
        guard let l = doc.layer(source) else { throw MoveError.failed("No such layer.") }
        let canvas = doc.canvasRect
        let sel = selection == nil ? canvas : DocumentSelection.bounds(selection!, canvas: doc.size, rasters: DocumentSelection.rasters(package))
        guard var selBounds = sel?.integral.intersection(canvas), !selBounds.isEmpty else { throw MoveError.empty }
        // the frame the rest covers: the canvas and whatever the layer has past it
        var frame = canvas
        if case .paint = l.content, let b = DocumentRenderer.bounds(of: l, in: doc) { frame = frame.union(b.integral) }
        guard LayerBaking.fits(frame, canvas) else { throw MoveError.failed("“\(l.name)” reaches too far past the canvas to move its pixels.") }
        let pixels = layerPixels([l], frame: frame, in: doc, renderer: renderer)
        let ext = CGRect(origin: .zero, size: frame.size)
        let mask = selection.map { selectionImage($0, frame: frame, in: doc, package: package) } ?? CIImage(color: .white).cropped(to: ext)
        if selection == nil { selBounds = frame }
        func colour(_ c: RGB) -> CIImage { .flat(c, ext, in: doc.canvas.colorSpace) }
        let clear = CIImage(color: .clear).cropped(to: ext)
        var restImage: CIImage
        switch rest {
        // the pixels that are there take the colour in these channels
        case .cutTo(let c) where channels != nil:
            restImage = pixels.keepingInk(with: colour(c)) {
                DocKernels.mix($0, $1.applyingFilter("CISourceInCompositing", parameters: [kCIInputBackgroundImageKey: $0]), mask: mask, opacity: 1, extent: ext)
            }
        case .cut: restImage = pixels.keepingInk { DocKernels.erase($0, mask) }
        case .cutTo(let c): restImage = pixels.keepingInk(with: colour(c)) { DocKernels.mix($0, $1, mask: mask, opacity: 1, extent: ext) }
        case .keep: restImage = pixels
        case .holeOnly(let c): restImage = colour(c).keepingInk { DocKernels.scale($0, by: mask) }
        case .empty: restImage = clear
        }
        if let channels { restImage = channels.keep(restImage, over: pixels, in: doc.canvas.colorSpace, extent: ext) }
        let piece = pixels.keepingInk { DocKernels.scale($0, by: mask) }
        // the piece's own rect, in frame CI coordinates (y-up)
        let pr = CGRect(x: selBounds.minX - frame.minX, y: frame.maxY - selBounds.maxY, width: selBounds.width, height: selBounds.height)
        let pieceImage = piece.keepingInk { $0.cropped(to: pr).transformed(by: CGAffineTransform(translationX: -pr.minX, y: -pr.minY)) }
        guard let restCG = renderer.cgImage(restImage.keepingInk { $0.cropped(to: ext) }, format: doc.canvas.pixelFormat),
              let pieceCG = renderer.cgImage(pieceImage.keepingInk { $0.cropped(to: CGRect(origin: .zero, size: pr.size)) }, format: doc.canvas.pixelFormat)
        else { throw MoveError.failed("Couldn't render the layer's pixels.") }
        return Lift(restAsset: try package.addAsset(image: restCG, format: doc.canvas.pixelFormat), restFrame: frame,
                    pieceAsset: try package.addAsset(image: pieceCG, format: doc.canvas.pixelFormat), pieceRect: selBounds, channels: channels)
    }

    /// The rest as a pixel layer's content.
    public static func restContent(_ lift: Lift) -> LayerContent {
        .paint(PaintContent(width: Int(lift.restFrame.width), height: Int(lift.restFrame.height),
                            transform: LayerTransform(x: Double(lift.restFrame.midX), y: Double(lift.restFrame.midY)),
                            bitmapAssetID: lift.restAsset))
    }

    /// The floating piece as a pixel layer `offset` canvas px from where it was lifted, looking
    /// like `target` (its opacity, fill, blend and clipping).
    /// Limited to some channels, it shows in those the target does.
    public static func floatLayer(_ lift: Lift, like target: DocLayer, offset: CGPoint, id: UUID? = nil, in space: DocColorSpace = .sRGB) -> DocLayer {
        var f = DocLayer(.paint(PaintContent(width: Int(lift.pieceRect.width), height: Int(lift.pieceRect.height),
                                             transform: LayerTransform(x: Double(lift.pieceRect.midX + offset.x),
                                                                       y: Double(lift.pieceRect.midY + offset.y)),
                                             bitmapAssetID: lift.pieceAsset)), name: "Floating Selection")
        if let id { f.id = id }
        f.opacity = target.opacity; f.fill = target.fill; f.blend = target.blend; f.clipped = target.clipped
        if let c = lift.channels { f.blend(only: c, in: space) }
        if let t = target.advancedBlending {
            var b = f.advancedBlending ?? AdvancedBlending()
            b.channels.formIntersection(t.channels)
            if t.black == false { b.black = false }
            f.advancedBlending = b == AdvancedBlending() ? nil : b
        }
        return f
    }

    /// A target with the rest in place and the piece floating above it (`offset` from where it was
    /// lifted). Returns the float layer's id.
    @discardableResult
    public static func place(_ lift: Lift, target: UUID, offset: CGPoint, floatID: UUID? = nil, in doc: inout PhotonDocument,
                             package: DocumentPackage) -> UUID? {
        guard let t = doc.layer(target) else { return nil }
        let content = restContent(lift)
        var replaced = t
        replaced.content = content
        if let r = try? replacingContent(t, with: content, in: doc, package: package) { replaced = r }
        doc.update(target) { $0 = replaced }
        let f = floatLayer(lift, like: replaced, offset: offset, id: floatID, in: doc.canvas.colorSpace)
        doc.insert(f, above: target)
        return f.id
    }

    // MARK: Dropping

    /// Merges the floating layer into `target` (Normal, at full strength: the float shares the
    /// target's opacity and blend), removes it, and returns the target's new bitmap's frame.
    /// `channels`: the lift's.
    @discardableResult
    public static func drop(_ floatID: UUID, onto target: UUID, channels: ColorChannels? = nil, in doc: inout PhotonDocument,
                            renderer: DocumentRenderer, package: DocumentPackage) throws -> CGRect {
        guard let t = doc.layer(target), let f = doc.layer(floatID) else { throw MoveError.failed("No such layer.") }
        var frame = doc.canvasRect
        for l in [t, f] { if let b = DocumentRenderer.bounds(of: l, in: doc) { frame = frame.union(b.integral) } }
        frame = frame.integral
        guard LayerBaking.fits(frame, doc.canvasRect) else { throw MoveError.failed("“\(t.name)” reaches too far past the canvas to move its pixels.") }
        var img = layerPixels([t, f], frame: frame, in: doc, renderer: renderer)
        if let channels {
            img = channels.keep(img, over: layerPixels([t], frame: frame, in: doc, renderer: renderer), in: doc.canvas.colorSpace, extent: CGRect(origin: .zero, size: frame.size))
        }
        guard let cg = renderer.cgImage(img.keepingInk { $0.cropped(to: CGRect(origin: .zero, size: frame.size)) }, format: doc.canvas.pixelFormat) else {
            throw MoveError.failed("Couldn't render the moved pixels.")
        }
        let asset = try package.addAsset(image: cg, format: doc.canvas.pixelFormat)
        let content = LayerContent.paint(PaintContent(width: Int(frame.width), height: Int(frame.height),
                                                      transform: LayerTransform(x: Double(frame.midX), y: Double(frame.midY)),
                                                      bitmapAssetID: asset))
        let replaced = try replacingContent(t, with: content, in: doc, package: package)
        doc.update(target) { $0 = replaced }
        doc.remove(floatID)
        return frame
    }

    /// `l` with new content; its linked masks re-expressed so they stay put on the canvas.
    public static func replacingContent(_ l: DocLayer, with content: LayerContent, in doc: PhotonDocument,
                                 package: DocumentPackage?) throws -> DocLayer {
        var n = l
        n.content = content
        if let m = l.mask, m.linked {
            n.mask = try DocumentMaskOps.convert(m, from: DocumentMaskSpace(layer: l, in: doc, linked: true),
                                                 to: DocumentMaskSpace(layer: n, in: doc, linked: true), canvas: doc.size, package: package)
        }
        if let m = l.filterMask, m.linked {
            n.filterMask = try DocumentMaskOps.convert(m, from: DocumentMaskSpace(layer: l, in: doc, linked: true),
                                                       to: DocumentMaskSpace(layer: n, in: doc, linked: true), canvas: doc.size, package: package)
        }
        if let vm = l.vectorMask, vm.linked, let p = PathEditing.canvasPath(ofVectorMaskOf: l, in: doc) {
            n.vectorMask = PathEditing.vectorMask(canvasPath: p, for: n, in: doc)
        }
        return n
    }

    // MARK: Rendering helpers

    /// `layers` (their own pixels: full opacity, Normal, no styles, masks or filters; a clipped
    /// one unclipped) composited over transparency on `frame` (canvas px), linear, y-up, origin 0.
    static func layerPixels(_ layers: [DocLayer], frame: CGRect, in doc: PhotonDocument, renderer: DocumentRenderer) -> CIImage {
        let w = max(1, Int(frame.width.rounded())), h = max(1, Int(frame.height.rounded()))
        let ls: [DocLayer] = layers.map { l in
            var x = l.ownPixels(filters: false)
            if var t = x.content.transform { t.x -= Double(frame.minX); t.y -= Double(frame.minY); x.content.transform = t }
            return x
        }
        var d = doc.holding(ls)                     // the document's depth and colours too
        d.canvas.width = w; d.canvas.height = h
        return renderer.render(d, layers: Set(ls.map(\.id)), scale: 1).keepingInk { $0.cropped(to: CGRect(x: 0, y: 0, width: w, height: h)) }
    }

    /// The selection as grey on `frame` (canvas px; nothing is selected off the canvas), y-up, origin 0.
    static func selectionImage(_ sel: Mask, frame: CGRect, in doc: PhotonDocument, package: DocumentPackage) -> CIImage {
        let W = doc.canvas.width, H = doc.canvas.height
        let onCanvas = DocumentSelection.image(sel, width: W, height: H, rasters: DocumentSelection.rasters(package))
        let ext = CGRect(origin: .zero, size: frame.size)
        // canvas CI (y-up, height H) → frame CI (y-up, height frame.height)
        let t = CGAffineTransform(translationX: -frame.minX, y: frame.height - CGFloat(H) + frame.minY)
        return onCanvas.transformed(by: t).composited(over: CIImage(color: .black)).cropped(to: ext)
    }

    // MARK: The selection outline

    /// A selection mapped by a canvas-px homography (Free Transform's map): paths exactly, anything
    /// else re-rendered through the map into a frozen raster.
    public static func transformedSelection(_ sel: Mask, by Hc: Matrix3, canvas: CGSize, package: DocumentPackage) throws -> Mask {
        if DocumentSelection.isPathOnly(sel) {
            let n = Matrix3.scale(1 / Double(max(canvas.width, 1)), 1 / Double(max(canvas.height, 1)))
                * Hc * Matrix3.scale(Double(canvas.width), Double(canvas.height))
            var o = sel
            o.items = sel.items.map { item in
                if case .path(let v) = item.shape { return item.with(.path(v.applying(n))) }
                return item
            }
            return o
        }
        let r = DocumentSelection.rasterSize(canvas: canvas)
        let kx = Double(r.width) / Double(canvas.width), ky = Double(r.height) / Double(canvas.height)
        let grey = DocumentSelection.image(sel, width: r.width, height: r.height, rasters: DocumentSelection.rasters(package))
        // raster px (top-left) → canvas px → mapped → raster px; corners of the raster, then CI's y-up
        func map(_ x: Double, _ y: Double) -> CGPoint {
            let p = Hc.map(CGPoint(x: x / kx, y: y / ky)) ?? CGPoint(x: x / kx, y: y / ky)
            return CGPoint(x: Double(p.x) * kx, y: Double(r.height) - Double(p.y) * ky)
        }
        let W = Double(r.width), Hh = Double(r.height)
        let out = grey.applyingFilter("CIPerspectiveTransform", parameters: [
            "inputTopLeft": CIVector(cgPoint: map(0, 0)), "inputTopRight": CIVector(cgPoint: map(W, 0)),
            "inputBottomRight": CIVector(cgPoint: map(W, Hh)), "inputBottomLeft": CIVector(cgPoint: map(0, Hh)),
        ])
        let ext = CGRect(x: 0, y: 0, width: r.width, height: r.height)
        return try DocumentSelection.frozenSelection(out.composited(over: CIImage(color: .black)).cropped(to: ext), into: package)
    }

    /// A selection moved by whole canvas px (frozen rasters are re-rendered shifted).
    public static func translatedSelection(_ sel: Mask, dx: Double, dy: Double, canvas: CGSize, package: DocumentPackage) throws -> Mask {
        if dx == 0 && dy == 0 { return sel }
        if let m = DocumentSelection.translated(sel, dx: dx, dy: dy, canvas: canvas) { return m }
        return try transformedSelection(sel, by: .translate(dx, dy), canvas: canvas, package: package)
    }
}
