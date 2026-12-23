import CoreGraphics
import Foundation

// Photoshop's frames (the Frame tool, K): a layer whose picture shows only inside an outline, and
// takes another picture in its place. Here a frame is a layer with a vector mask and this mark on
// it: an empty one is an empty pixel layer of the frame's size, a filled one a smart object. The
// mask linked, the frame moves with its picture; unlinked, the picture moves inside the frame.

public struct LayerFrame: Codable, Equatable, Hashable, Sendable {
    /// `custom`: made from a shape or a text layer.
    public enum Shape: String, Codable, CaseIterable, Sendable { case rectangle, ellipse, custom }
    public var shape: Shape
    public init(_ shape: Shape = .rectangle) { self.shape = shape }
}

extension DocLayer {
    public var isFrame: Bool { frame != nil && vectorMask != nil }
    /// A frame with nothing in it yet.
    public var isEmptyFrame: Bool {
        guard isFrame, case .paint(let p) = content else { return false }
        return p.items.isEmpty && p.bitmapAssetID == nil
    }
}

public enum FrameOps {
    public enum Fit: String, CaseIterable, Sendable { case fill, fit }

    public enum FrameError: LocalizedError {
        case notAFrame(String), empty(String), background, tooSmall, cannot(String)
        public var errorDescription: String? {
            switch self {
            case .notAFrame(let n): "“\(n)” isn't a frame."
            case .empty(let n): "“\(n)” is an empty frame."
            case .background: "The Background can't be a frame: make it a layer first."
            case .tooSmall: "A frame is at least 1 px wide and high."
            case .cannot(let w): w
            }
        }
    }

    // MARK: Where it is

    /// The frame's outline and its box, canvas px.
    public static func path(of l: DocLayer, in doc: PhotonDocument) -> VectorPath? {
        l.isFrame ? PathEditing.canvasPath(ofVectorMaskOf: l, in: doc) : nil
    }
    public static func rect(of l: DocLayer, in doc: PhotonDocument) -> CGRect? { path(of: l, in: doc)?.bounds }

    /// Every frame that shows, bottom to top.
    public static func visible(in doc: PhotonDocument) -> [DocLayer] {
        func walk(_ ls: [DocLayer]) -> [DocLayer] { ls.filter(\.visible).flatMap { $0.isFrame ? [$0] : walk($0.children) } }
        return walk(doc.layers)
    }

    /// The top frame at a point.
    public static func frame(at p: CGPoint, in doc: PhotonDocument) -> DocLayer? {
        visible(in: doc).last { path(of: $0, in: doc)?.cgPath.contains(p) == true }
    }

    public static func outline(_ shape: LayerFrame.Shape, _ r: CGRect) -> VectorPath { shape == .ellipse ? .ellipse(in: r) : .rectangle(r) }

    // MARK: Making

    static func isNumbered(_ name: String) -> Bool { name.hasPrefix("Frame ") && Int(name.dropFirst(6)) != nil }

    public static func nextName(in doc: PhotonDocument) -> String {
        let names = Set(doc.allLayers.map(\.name))
        var n = 1
        while names.contains("Frame \(n)") { n += 1 }
        return "Frame \(n)"
    }

    private static func emptyContent(_ r: CGRect) -> LayerContent {
        .paint(PaintContent(width: max(1, Int(r.width.rounded())), height: max(1, Int(r.height.rounded())), transform: LayerTransform(x: r.midX, y: r.midY)))
    }

    /// An empty frame with this outline (canvas px).
    public static func empty(_ path: VectorPath, shape: LayerFrame.Shape, in doc: PhotonDocument) throws -> DocLayer {
        let r = path.bounds
        guard r.width >= 1, r.height >= 1 else { throw FrameError.tooSmall }
        var l = DocLayer(emptyContent(r), name: nextName(in: doc))
        l.vectorMask = PathEditing.vectorMask(canvasPath: path, for: l, in: doc)
        l.frame = LayerFrame(shape)
        return l
    }

    /// Whether the Frame tool, drawn over this layer, takes its picture into the frame.
    public static func takes(_ l: DocLayer) -> Bool {
        guard case .image = l.content else { return false }
        return !l.isFrame && !l.isBackground && !l.locks.all
    }

    /// An image layer shown through a frame, where it is.
    public static func mask(_ id: UUID, with path: VectorPath, shape: LayerFrame.Shape, in doc: inout PhotonDocument) throws {
        guard var l = doc.layer(id) else { return }
        guard !l.isBackground else { throw FrameError.background }
        guard takes(l) else { throw FrameError.cannot("“\(l.name)” is a \(l.kindLabel.lowercased()): only a smart object goes into a frame as it is.") }
        guard path.bounds.width >= 1, path.bounds.height >= 1 else { throw FrameError.tooSmall }
        l.vectorMask = nil
        l.vectorMask = PathEditing.vectorMask(canvasPath: path, for: l, in: doc)
        l.frame = LayerFrame(shape)
        l.name += " Frame"
        doc.update(id) { $0 = l }
    }

    /// Layer ▸ New ▸ Convert to Frame: a shape's or text's outline as an empty frame in its place.
    public static func convert(_ id: UUID, in doc: inout PhotonDocument) throws {
        guard let l = doc.layer(id) else { return }
        let path: VectorPath, shape: LayerFrame.Shape
        switch l.content {
        case .shape(let s):
            path = ShapeGeometry.canvasPath(s)
            if case .rectangle = s.live { shape = .rectangle } else if case .ellipse = s.live { shape = .ellipse } else { shape = .custom }
        case .text(let t): path = TypeConvert.outline(t, ppi: doc.canvas.ppi); shape = .custom
        default: throw FrameError.cannot("“\(l.name)” is a \(l.kindLabel.lowercased()): a shape or text layer converts to a frame.")
        }
        guard !path.isEmpty else { throw FrameError.cannot("“\(l.name)” draws nothing.") }
        var f = try empty(path, shape: shape, in: doc)
        f.id = l.id; f.name = l.name + " Frame"
        f.visible = l.visible; f.opacity = l.opacity; f.blend = l.blend; f.styles = l.styles; f.clipped = l.clipped; f.colorLabel = l.colorLabel; f.link = l.link
        doc.update(id) { $0 = f }
    }

    /// Layer ▸ New ▸ Frame from Layers…: the layers as one smart object, in a frame around them.
    /// Gives the frame's id.
    @discardableResult
    public static func fromLayers(_ ids: [UUID], name: String?, in doc: inout PhotonDocument, package: DocumentPackage) throws -> UUID? {
        var id: UUID?
        let top = DocumentLayerOps.topmost(ids, in: doc)
        if top.count == 1, let l = doc.layer(top[0]), takes(l) { id = l.id } else {
            if top.contains(where: { doc.layer($0)?.isBackground == true }) { throw FrameError.background }
            // where the layers have something: the smart object can be as big as the canvas
            id = nil
            let seen = top.compactMap { t in doc.layer(t).flatMap { DocumentRenderer(package: package).drawnBounds(of: $0, in: doc) } }
            guard let first = seen.first else { throw FrameError.cannot("The layers have nothing to frame.") }
            let box = seen.dropFirst().reduce(first) { $0.union($1) }.intersection(CGRect(origin: .zero, size: doc.size))
            id = try LinkedAssets.convertToSmartObject(ids, in: &doc, package: package)
            if let id, !box.isEmpty { try mask(id, with: .rectangle(box.integral), shape: .rectangle, in: &doc) }
            if let id, let name { doc.update(id) { $0.name = name } }
            return id
        }
        if let id, let l = doc.layer(id), let b = DocumentRenderer.bounds(of: l, in: doc) {
            try mask(id, with: .rectangle(b), shape: .rectangle, in: &doc)
            if let name { doc.update(id) { $0.name = name } }
        }
        return id
    }

    // MARK: Contents

    /// Changes what's in the frame, the frame staying where it is on the canvas.
    private static func keepingFrame(_ id: UUID, in doc: inout PhotonDocument, _ body: (inout DocLayer, CGRect) throws -> Void) throws {
        guard var l = doc.layer(id) else { return }
        guard let p = path(of: l, in: doc) else { throw FrameError.notAFrame(l.name) }
        try body(&l, p.bounds)
        l.vectorMask = PathEditing.vectorMask(canvasPath: p, for: l, in: doc)
        doc.update(id) { $0 = l }
    }

    /// A placed picture (`from`, an image layer) into the frame, filling it, for what was there.
    public static func place(_ from: DocLayer, in id: UUID, doc: inout PhotonDocument) throws {
        guard case .image = from.content else { throw FrameError.cannot("“\(from.name)” isn't a picture.") }
        try keepingFrame(id, in: &doc) { l, r in
            var was = ""
            if case .image(let i) = l.content, let n = i.originalName { was = (n as NSString).deletingPathExtension + " Frame" }
            if isNumbered(l.name) || l.name == was { l.name = from.name + " Frame" }
            l.content = from.content
            l.filters = []; l.filterMask = nil                       // they were the old picture's
            size(&l, r, .fill)
        }
    }

    private static func size(_ l: inout DocLayer, _ r: CGRect, _ fit: Fit) {
        guard case .image(let i) = l.content else { return }
        let s = i.contentSize, a = r.width / max(s.width, 1), b = r.height / max(s.height, 1), k = fit == .fill ? max(a, b) : min(a, b)
        l.content.transform = LayerTransform(x: r.midX, y: r.midY, scaleX: k, scaleY: k)
    }

    /// The picture as big as it takes to fill the frame, or to show whole in it; in its middle.
    public static func fit(_ fit: Fit, _ id: UUID, in doc: inout PhotonDocument) throws {
        try keepingFrame(id, in: &doc) { l, r in
            guard case .image = l.content else { throw FrameError.empty(l.name) }
            size(&l, r, fit)
        }
    }

    /// The frame without its picture.
    public static func clear(_ id: UUID, in doc: inout PhotonDocument) throws {
        try keepingFrame(id, in: &doc) { l, r in l.content = emptyContent(r); l.filters = []; l.filterMask = nil }
    }

    /// The frame's box; the picture in it stays where it is.
    public static func setRect(_ id: UUID, _ to: CGRect, in doc: inout PhotonDocument) throws {
        guard to.width >= 1, to.height >= 1 else { throw FrameError.tooSmall }
        guard var l = doc.layer(id) else { return }
        guard let p = path(of: l, in: doc) else { throw FrameError.notAFrame(l.name) }
        let from = p.bounds
        guard from.width > 0, from.height > 0 else { throw FrameError.tooSmall }
        let map = CGAffineTransform(translationX: to.minX, y: to.minY).scaledBy(x: to.width / from.width, y: to.height / from.height)
            .translatedBy(x: -from.minX, y: -from.minY)
        if l.isEmptyFrame { l.content = emptyContent(to) }
        l.vectorMask = PathEditing.vectorMask(canvasPath: p.applying(map), for: l, in: doc)
        doc.update(id) { $0 = l }
    }

    /// The picture without its frame. An empty frame has none: the layer goes.
    public static func remove(_ id: UUID, in doc: inout PhotonDocument) throws {
        guard let l = doc.layer(id) else { return }
        guard l.isFrame else { throw FrameError.notAFrame(l.name) }
        if l.isEmptyFrame { doc.remove(id); return }
        doc.update(id) {
            $0.vectorMask = nil
            if $0.name.hasSuffix(" Frame") { $0.name = String($0.name.dropLast(6)) }
        }
    }
}

extension DocumentRenderer {
    /// Where a layer has something, canvas px: its placed box, a pixel layer's pixels, a group's layers together.
    func drawnBounds(of l: DocLayer, in doc: PhotonDocument) -> CGRect? {
        if l.isGroup { return l.children.compactMap { drawnBounds(of: $0, in: doc) }.reduce(nil) { $0?.union($1) ?? $1 } }
        if case .paint(let p) = l.content {
            return visibleContent(of: l, in: doc).map { $0.applying(p.transform.affine(content: p.contentSize)) }
        }
        return Self.bounds(of: l, in: doc)
    }
}
