import CoreGraphics
import CoreImage
import Foundation

// Linked and nested smart objects (Photoshop's Place Linked, Embed Linked, Relink, Convert to
// Linked, Convert to Smart Object, Edit Contents).
//
// - A linked image layer has `linkedPath` (absolute) and mirrors it in `assetID`, so everything
//   that opens an image layer's file through `DocumentPackage.assetURL` reads the linked file.
// - A smart object made with Convert to Smart Object is an image layer whose asset is a nested
//   `.photon` package inside `assets/`; the compositor renders that document. A linked `.photon`
//   works the same way.
// - `linkedModified` remembers the file's (or nested document's) modification date when the layer
//   last read it. When the file on disk is newer, `update` brings the layer up to date (size, and a
//   linked photo's Lightroom edits from its sidecar), which changes the document and so re-renders it.

public enum LinkedAssets {
    public enum State: String, Codable, Sendable {
        /// An ordinary embedded image.
        case embedded
        /// Linked to a file on disk, up to date.
        case linked
        /// The file (or nested document) changed since the layer last read it.
        case modified
        /// The linked file is gone.
        case missing
    }

    // MARK: Reading

    /// True for a `.photon` package (a nested or linked document).
    public static func isDocument(_ url: URL) -> Bool { url.pathExtension.lowercased() == DocumentPackage.pathExtension }

    /// The file an image layer shows.
    public static func url(_ i: ImageContent, package: DocumentPackage) -> URL {
        if let p = i.linkedPath { return URL(fileURLWithPath: p) }
        return package.assetURL(i.assetID)
    }

    /// The layer is a smart object holding a document (nested or linked).
    public static func holdsDocument(_ i: ImageContent) -> Bool {
        hasLayers(URL(fileURLWithPath: i.linkedPath ?? i.assetID))
    }

    /// The date that changes when the content changes: a document's document.json; a photo's file
    /// or its Photon sidecar (Lightroom edits), whichever is newer.
    public static func modified(_ url: URL) -> Date? {
        let fm = FileManager.default
        func date(_ u: URL) -> Date? { (try? fm.attributesOfItem(atPath: u.path))?[.modificationDate] as? Date }
        if isDocument(url) { return date(url.appendingPathComponent("document.json")) }
        guard let d = date(url) else { return nil }
        if let s = date(Sidecar.url(for: url)), s > d { return s }
        return d
    }

    static func same(_ a: Date?, _ b: Date?) -> Bool {
        switch (a, b) {
        case (nil, nil): true
        case (let a?, let b?): abs(a.timeIntervalSince(b)) < 0.001
        default: false
        }
    }

    public static func state(_ i: ImageContent, package: DocumentPackage) -> State {
        let u = url(i, package: package)
        if i.linkedPath != nil {
            guard FileManager.default.fileExists(atPath: u.path) else { return .missing }
            return same(modified(u), i.linkedModified) ? .linked : .modified
        }
        if isDocument(u), i.linkedModified != nil, !same(modified(u), i.linkedModified) { return .modified }
        return .embedded
    }

    /// Image layers whose content is linked or nested, with their state (for badges and Info).
    public static func states(_ doc: PhotonDocument, package: DocumentPackage) -> [UUID: State] {
        var out: [UUID: State] = [:]
        for l in doc.allLayers {
            guard case .image(let i) = l.content, i.linkedPath != nil || holdsDocument(i) else { continue }
            out[l.id] = state(i, package: package)
        }
        return out
    }

    /// The content's pixel size: a photo's developed output with `settings`; a document's canvas.
    public static func contentSize(_ url: URL, settings: EditSettings) throws -> (Int, Int) {
        if hasLayers(url) {
            let d = try layered(url).read()
            return (d.canvas.width, d.canvas.height)
        }
        let src = try DocumentFactory.loadSource(url)
        let s = Pipeline.outputSize(src, settings)
        return (max(1, Int(s.width.rounded())), max(1, Int(s.height.rounded())))
    }

    // MARK: Keeping up to date

    /// The layer re-read from its file: new date and size, and for a linked photo its current
    /// Lightroom edits (the sidecar) when it has any. nil when the file is missing or unreadable.
    public static func refreshed(_ i: ImageContent, package: DocumentPackage) -> ImageContent? {
        let u = url(i, package: package)
        guard FileManager.default.fileExists(atPath: u.path) else { return nil }
        var out = i
        if i.linkedPath != nil, !hasLayers(u), let s = Sidecar.peek(for: u) { out.settings = s }
        guard let (w, h) = try? contentSize(u, settings: out.settings) else { return nil }
        out.pixelWidth = w; out.pixelHeight = h
        out.linkedModified = modified(u)
        return out
    }

    /// Updates every smart object whose file changed on disk (Photoshop's Update Modified
    /// Content). Returns the layers it changed.
    @discardableResult
    public static func update(_ doc: inout PhotonDocument, package: DocumentPackage, only: Set<UUID>? = nil) -> [UUID] {
        var changed: [UUID] = []
        for l in doc.allLayers {
            if let only, !only.contains(l.id) { continue }
            guard case .image(let i) = l.content, state(i, package: package) == .modified, let n = refreshed(i, package: package) else { continue }
            doc.update(l.id) { $0.content = .image(n) }
            changed.append(l.id)
        }
        return changed
    }

    // MARK: Place / embed / relink

    /// File ▸ Place Linked…: an image layer showing `file` from where it is (not copied), fitted
    /// inside the canvas and centred. A photo keeps its Lightroom edits; a `.photon` shows its composite.
    public static func linkedLayer(for file: URL, canvas: DocCanvas) throws -> DocLayer {
        let file = file.standardizedFileURL
        let doc = hasLayers(file)
        guard doc || DocumentFactory.isPhoto(file) else { throw DocumentError.unreadable(file, "it isn't a photo, a PSD or a Photon document") }
        let settings = doc ? EditSettings() : (try Sidecar.load(for: file) ?? EditSettings())
        let (w, h) = try contentSize(file, settings: settings)
        var t = LayerTransform.centred(in: canvas)
        let k = DocumentFactory.fitScale(CGSize(width: w, height: h), in: canvas)
        t.scaleX = k; t.scaleY = k
        var i = ImageContent(assetID: file.path, originalName: file.lastPathComponent, settings: settings, pixelWidth: w, pixelHeight: h, transform: t)
        i.linkedPath = file.path
        i.linkedModified = modified(file)
        return DocLayer(.image(i), name: file.deletingPathExtension().lastPathComponent)
    }

    /// Layer ▸ Smart Objects ▸ Embed Linked: copies the linked file into the package.
    public static func embed(_ id: UUID, in doc: inout PhotonDocument, package: DocumentPackage) throws {
        guard let l = doc.layer(id), case .image(var i) = l.content, let p = i.linkedPath else { return }
        let src = URL(fileURLWithPath: p)
        guard FileManager.default.fileExists(atPath: src.path) else { throw DocumentError.unreadable(src, "the linked file is missing") }
        if hasLayers(src), !isDocument(src) {                          // a PSD: the document it makes goes in
            guard case .image(let made) = try DocumentFactory.smartObject(psd: src, canvas: doc.canvas, into: package).content else { return }
            i.assetID = made.assetID; i.linkedPath = nil; i.linkedModified = made.linkedModified
            doc.update(id) { $0.content = .image(i) }
            return
        }
        i.assetID = try package.addAsset(copying: src)
        i.linkedPath = nil
        i.linkedModified = isDocument(src) ? modified(package.assetURL(i.assetID)) : nil
        doc.update(id) { $0.content = .image(i) }
    }

    /// Relink to File…: points the layer at another file, keeping its placement (re-read at once).
    public static func relink(_ id: UUID, to file: URL, in doc: inout PhotonDocument, package: DocumentPackage) throws {
        guard let l = doc.layer(id), case .image(var i) = l.content else { return }
        let file = file.standardizedFileURL
        guard hasLayers(file) || DocumentFactory.isPhoto(file) else { throw DocumentError.unreadable(file, "it isn't a photo, a PSD or a Photon document") }
        i.linkedPath = file.path
        i.assetID = file.path
        i.originalName = file.lastPathComponent
        i.linkedModified = nil
        if !hasLayers(file) { i.settings = try Sidecar.load(for: file) ?? i.settings }
        let (w, h) = try contentSize(file, settings: i.settings)
        i.pixelWidth = w; i.pixelHeight = h
        i.linkedModified = modified(file)
        doc.update(id) { $0.content = .image(i) }
    }

    /// Convert to Linked…: writes an embedded smart object's file to `file` (a copy of the photo,
    /// or the nested document's package) and links the layer to it.
    public static func convertToLinked(_ id: UUID, to file: URL, in doc: inout PhotonDocument, package: DocumentPackage) throws {
        guard let l = doc.layer(id), case .image(let i) = l.content, i.linkedPath == nil else { return }
        let src = package.assetURL(i.assetID)
        var dest = file.standardizedFileURL
        if dest.pathExtension.lowercased() != src.pathExtension.lowercased() { dest = dest.appendingPathExtension(src.pathExtension) }
        try SafeFiles.checkOutput(dest)
        try SafeFiles.replacing(dest) { try FileManager.default.copyItem(at: src, to: $0) }
        var n = i
        n.linkedPath = dest.path
        n.assetID = dest.path
        n.linkedModified = modified(dest)
        doc.update(id) { $0.content = .image(n) }
    }

    /// Where a missing linked file might be now: same name beside the document (moved together).
    public static func candidate(for i: ImageContent, package: DocumentPackage) -> URL? {
        guard let p = i.linkedPath else { return nil }
        let name = URL(fileURLWithPath: p).lastPathComponent
        let u = package.directory.deletingLastPathComponent().appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: u.path) && u.path != p ? u : nil
    }

    // MARK: Convert to Smart Object

    /// Layer ▸ Smart Objects ▸ Convert to Smart Object: the selected layers move into a nested
    /// document (same canvas, embedded in `assets/`), replaced by one image layer that renders it,
    /// in the topmost one's place and named after it. Returns the new layer's id.
    @discardableResult
    public static func convertToSmartObject(_ ids: [UUID], in doc: inout PhotonDocument, package: DocumentPackage) throws -> UUID? {
        let top = DocumentLayerOps.topmost(ids, in: doc)
        guard let anchor = top.first, let anchorLayer = doc.layer(anchor) else { return nil }
        // bottom → top, as the nested document's layers
        var members = top.reversed().compactMap { doc.layer($0) }
        if let i = members.firstIndex(where: { $0.isBackground }) {
            members[i].isBackground = false; members[i].locks = LayerLocks()
        }
        if let f = members.first, f.clipped { members[0].clipped = false }
        // one layer: its blend mode and opacity stay outside, on the smart object, so the picture doesn't change
        let alone = members.count == 1 && !isPassThrough(members[0]) && !members[0].isBackground
        let outside = members[0]
        if alone { members[0].blend = .normal; members[0].opacity = 1; members[0].blendIf = nil; members[0].link = nil }
        // the contents' canvas: this one, and whatever the layers have past its edges
        let frame = LayerBaking.frame(of: members, in: doc)
        var inner = doc.holding(members).canvas(on: frame)
        inner.source = nil

        // the nested package, holding copies of the files its layers use
        let assetID = nestedAssetID(anchorLayer.name)
        let nested = DocumentPackage(directory: package.assetURL(assetID))
        try FileManager.default.createDirectory(at: nested.directory, withIntermediateDirectories: true)
        try nested.ensureFolders()
        let fm = FileManager.default
        for f in inner.referencedFiles where !f.hasPrefix("/") {
            for (from, to) in [(package.assetURL(f), nested.assetURL(f)), (package.maskURL(f), nested.maskURL(f))]
            where fm.fileExists(atPath: from.path) && !fm.fileExists(atPath: to.path) {
                try fm.copyItem(at: from, to: to)
                // a CMYK bitmap's black ink, and a pattern's inks, are files beside it
                for c in DocumentPackage.companions(of: f) {
                    let beside = package.assetURL(c), dest = nested.assetURL(c)
                    if fm.fileExists(atPath: beside.path), !fm.fileExists(atPath: dest.path) { try fm.copyItem(at: beside, to: dest) }
                }
            }
        }
        let preview = previewImage(inner, package: nested)
        try nested.write(inner, preview: preview)

        var i = ImageContent(assetID: assetID, originalName: "\(anchorLayer.name).\(DocumentPackage.pathExtension)",
                             pixelWidth: inner.canvas.width, pixelHeight: inner.canvas.height,
                             transform: LayerTransform(x: Double(frame.midX), y: Double(frame.midY)))
        i.linkedModified = modified(nested.directory)
        var so = DocLayer(.image(i), name: anchorLayer.name)
        so.clipped = anchorLayer.clipped && !anchorLayer.isBackground
        so.colorLabel = anchorLayer.colorLabel
        so.visible = anchorLayer.visible
        if alone { so.blend = outside.blend; so.opacity = outside.opacity; so.blendIf = outside.blendIf; so.link = outside.link }
        for m in members where m.id != anchor { doc.remove(m.id) }
        guard let loc = doc.location(of: anchor) else { return nil }
        var sibs = doc.children(of: loc.parent)
        sibs[loc.index] = so
        doc.setChildren(of: loc.parent, sibs)
        DocumentLayerOps.normalizeClipping(in: &doc)
        doc.pruneLinks()
        return so.id
    }

    static func isPassThrough(_ l: DocLayer) -> Bool { if case .group(let g) = l.content { return g.passThrough }; return false }

    /// A nested document's file name: the layer's name (its tab title in Edit Contents) and a short unique suffix.
    static func nestedAssetID(_ name: String) -> String {
        let bad = CharacterSet(charactersIn: "/:\\").union(.controlCharacters)
        var base = String(name.unicodeScalars.filter { !bad.contains($0) }).trimmingCharacters(in: .whitespacesAndNewlines)
        if base.hasPrefix(".") { base = String(base.drop { $0 == "." }) }
        if base.isEmpty { base = "Smart Object" }
        return "\(base.prefix(40))-\(UUID().uuidString.prefix(8)).\(DocumentPackage.pathExtension)"
    }

    /// A flattened preview for a nested package (Quick Look, the filmstrip).
    static func previewImage(_ doc: PhotonDocument, package: DocumentPackage) -> CGImage? {
        let r = DocumentRenderer(package: package)
        let scale = min(1, 640 / CGFloat(max(doc.canvas.width, doc.canvas.height)))
        let img = r.render(doc, scale: scale)
        return r.cgImage(img.composited(over: CIImage(color: .white).cropped(to: img.extent)), colorSpace: doc.canvas.colorSpace)
    }
}
