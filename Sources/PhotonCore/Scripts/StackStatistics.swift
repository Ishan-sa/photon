import CoreGraphics
import CoreImage
import Foundation

/// File ▸ Scripts ▸ Statistics: files as the layers of one smart object with a stack mode, in a new
/// document. The photos stay photos in there, with their Photon edits.
public struct StackStatistics: Sendable {
    public var mode: StackMode
    /// Attempt to Automatically Align Source Images.
    public var align: Bool

    public init(_ mode: StackMode = .mean, align: Bool = false) { self.mode = mode; self.align = align }

    public struct Made: Sendable {
        public var document: PhotonDocument
        /// The smart object.
        public var layer: UUID
        public var files: [URL]
        /// The files aligning moved, by name.
        public var aligned: [String] = []
        public var failed: [SourceFailure] = []
    }

    /// `package`: where the new document is kept. `progress` says how many files are in and returns false to stop.
    public func run(_ sources: [ContactSheet.Source], into package: DocumentPackage, progress: (Int) -> Bool = { _ in true }) throws -> Made {
        try package.ensureFolders()
        var canvas: DocCanvas?, layers: [DocLayer] = [], files: [URL] = [], failed: [SourceFailure] = []
        for (n, s) in sources.enumerated() {
            guard progress(n) else { throw CancellationError() }
            autoreleasepool {
                do {
                    let (l, c) = try layer(s, canvas, package)
                    if canvas == nil { canvas = c }
                    layers.append(l); files.append(s.url)
                } catch { failed.append(SourceFailure(file: s.url, why: error.localizedDescription)) }
            }
        }
        guard var c = canvas, layers.count > 1 else {
            throw DocExporter.Failure("Statistics needs two or more pictures it can read." + (failed.first.map { " \($0.file.lastPathComponent): \($0.why)" } ?? ""))
        }
        // as large as the largest, each in the middle
        let sizes = layers.map(Self.size)
        c.width = Int(sizes.map(\.width).max()!); c.height = Int(sizes.map(\.height).max()!)
        for i in layers.indices { layers[i].content.transform = .centred(in: c) }
        var doc = PhotonDocument(canvas: c, layers: layers), moved: [String] = []
        if align { moved = try Self.align(&doc, renderer: DocumentRenderer(package: package)) { progress(sources.count) } }
        guard progress(sources.count) else { throw CancellationError() }
        guard let id = try LinkedAssets.convertToSmartObject(doc.layers.map(\.id), in: &doc, package: package) else { throw DocExporter.Failure("The smart object couldn't be made.") }
        doc.update(id) { l in
            guard case .image(var i) = l.content else { return }
            i.stackMode = mode; l.content = .image(i)
        }
        package.collectGarbage(keeping: doc)                    // the photos are in the smart object now
        return Made(document: doc, layer: id, files: files, aligned: moved, failed: failed)
    }

    private static func size(_ l: DocLayer) -> CGSize {
        if case .image(let i) = l.content { return CGSize(width: i.pixelWidth, height: i.pixelHeight) }
        if case .paint(let p) = l.content { return CGSize(width: p.width, height: p.height) }
        return .zero
    }

    /// The source as a layer at its own size, and the canvas it would have. A photo goes in as it is, a
    /// document as a smart object of its own, so each keeps its own colours, inks and layers.
    private func layer(_ s: ContactSheet.Source, _ canvas: DocCanvas?, _ package: DocumentPackage) throws -> (DocLayer, DocCanvas) {
        let isPhoto = s.open == nil && DocumentFactory.isPhoto(s.url), title = (s.name as NSString).deletingPathExtension
        let o = isPhoto && canvas != nil ? nil : try OpenedSource(s, borrowing: isPhoto)
        var c = canvas ?? o!.doc.canvas
        if c.special != nil { c.special = nil; c.settled = nil; if !c.isGray { c.colorSpace = .workingRGB } }
        if !isPhoto, let o {
            let id = LinkedAssets.nestedAssetID(title), nested = DocumentPackage(directory: package.assetURL(id))
            try FileManager.default.copyItem(at: o.package.directory, to: nested.directory)
            try nested.write(o.doc, preview: LinkedAssets.previewImage(o.doc, package: nested))
            var i = ImageContent(assetID: id, originalName: "\(title).\(DocumentPackage.pathExtension)", pixelWidth: o.doc.canvas.width, pixelHeight: o.doc.canvas.height, transform: .centred(in: c))
            i.linkedModified = LinkedAssets.modified(nested.directory)
            return (DocLayer(.image(i), name: title), c)
        }
        var room = c                                             // so it isn't made to fit
        room.width = 300_000; room.height = 300_000
        var l = try DocumentFactory.imageLayer(for: VirtualCopy.master(of: s.url), canvas: room, into: package, settings: try Sidecar.loadOrXMP(for: s.url) ?? EditSettings())
        l.name = title
        return (l, c)
    }

    /// Moves, turns and bends each layer onto the middle one, as the HDR merge does its photos. The
    /// layers keep their pixels: it's all in their transforms. Returns the ones that moved.
    static func align(_ doc: inout PhotonDocument, renderer: DocumentRenderer, go: () -> Bool) throws -> [String] {
        let c = doc.canvas, k = min(1, HDRMerge.analysisEdge / CGFloat(max(c.width, c.height)))
        let box = CGRect(x: 0, y: 0, width: (CGFloat(c.width) * k).rounded(), height: (CGFloat(c.height) * k).rounded())
        func small(_ l: DocLayer) -> MergeFeatures.Gray {
            autoreleasepool { MergeFeatures.Gray(MergePixels(renderer.render(doc, layers: [l.id], scale: k).cropped(to: box)), gain: 1) }
        }
        let middle = doc.layers[doc.layers.count / 2], onto = small(middle), marks = MergeFeatures.features(onto, maxPoints: 1500)
        var moved: [String] = []
        for l in doc.layers where l.id != middle.id {
            guard go() else { throw CancellationError() }
            guard let H = HDRMerge.align(small(l), onto: onto, referenceFeatures: marks) else { continue }
            let kx = Double(box.width) / Double(c.width), ky = Double(box.height) / Double(c.height)
            let full = Matrix3.scale(1 / kx, 1 / ky) * H * Matrix3.scale(kx, ky), size = size(l)
            guard let t = l.content.transform else { continue }
            let corners = [CGPoint(x: 0, y: 0), CGPoint(x: size.width, y: 0), CGPoint(x: size.width, y: size.height), CGPoint(x: 0, y: size.height)].map { p -> CGPoint in
                let q = t.toCanvas(p, content: size), m = full.apply(Double(q.x), Double(q.y))
                return CGPoint(x: m.x, y: m.y)
            }
            guard let to = t.settingCorners(corners, content: size) else { continue }
            doc.update(l.id) { $0.content.transform = to }
            moved.append(l.name)
        }
        return moved
    }
}
