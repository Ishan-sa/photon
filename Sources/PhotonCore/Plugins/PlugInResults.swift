import CoreGraphics
import CoreImage
import CryptoKit
import Foundation

// The last picture a plug-in's filter made, kept in the document (`filters/` in the package), so that the
// document looks right on a Mac without the plug-in. Written after a save, only while the plug-in runs, and
// never touched when it can't: nothing a person does without the plug-in loses it.
//
// It's the filter's own result, before its blending options, over the layer's area. When the layer has been
// moved or resized since, the picture goes with it.

enum PlugInResults {
    struct Kept: Codable, Equatable {
        /// What it was made from: when this is still so, there's nothing to do.
        var key: String
        var file: String
        var identifier: String, name: String, version: String
        /// The layer's bounds and the picture's, in px at 100% from the canvas's top left.
        var layer: CGRect, area: CGRect
    }

    static func folder(_ p: DocumentPackage) -> URL { p.directory.appendingPathComponent("filters", isDirectory: true) }
    private static func note(_ layer: UUID, _ f: SmartFilter) -> String { "\(layer.uuidString)-\(f.id.uuidString).json" }

    /// The kept picture's note; a copied layer has its filter's from the one it was copied from.
    static func kept(_ f: SmartFilter, layer: UUID, in p: DocumentPackage) -> Kept? {
        let dir = folder(p)
        func read(_ n: String) -> Kept? {
            guard let d = try? PlugInFiles.read(n, in: dir, max: 65_536), let k = try? JSONDecoder().decode(Kept.self, from: d), PlugInManifest.isFileName(k.file), k.file.hasSuffix(".png"),
                  [k.layer, k.area].allSatisfy({ [$0.minX, $0.minY, $0.width, $0.height].allSatisfy { $0.isFinite && abs($0) < 1e7 } && $0.width > 0 && $0.height > 0 }) else { return nil }
            return k
        }
        if let k = read(note(layer, f)) { return k }
        let end = "-\(f.id.uuidString).json"
        return ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).sorted().first { $0.hasSuffix(end) }.flatMap(read)
    }

    /// The kept picture on the canvas at `scale`, following the layer.
    static func image(_ f: SmartFilter, _ l: DocLayer, in doc: PhotonDocument, renderer: DocumentRenderer, scale: CGFloat, canvas: CGRect) -> CIImage? {
        guard let k = kept(f, layer: l.id, in: renderer.package) else { return nil }
        let url = folder(renderer.package).appendingPathComponent(k.file)
        guard !PlugInFiles.isLink(url), let img = renderer.fileImage(url, raw: true), img.extent.width >= 1, img.extent.height >= 1 else { return nil }
        let now = LiquifyRender.frame(of: l, in: doc, scale: scale), H = CGFloat(doc.canvas.height) * scale
        guard now.width > 0, now.height > 0 else { return nil }
        let sx = now.width / k.layer.width, sy = now.height / k.layer.height
        // the picture's place beside the layer then, at the layer's size now
        let left = now.minX + (k.area.minX - k.layer.minX) * sx, top = (H - now.maxY) + (k.area.minY - k.layer.minY) * sy
        let to = CGRect(x: left, y: H - top - k.area.height * sy, width: k.area.width * sx, height: k.area.height * sy)
        let t = CGAffineTransform(a: to.width / img.extent.width, b: 0, c: 0, d: to.height / img.extent.height, tx: to.minX, ty: to.minY)
        let placed = t.a < 0.5 || t.d < 0.5 ? img.applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: t.d, kCIInputAspectRatioKey: t.a / t.d]).transformed(by: .init(translationX: to.minX, y: to.minY)) : img.transformed(by: t)
        return placed.composited(over: CIImage(color: .clear).cropped(to: canvas)).cropped(to: canvas)
    }

    /// The layer with nothing in it that the filter doesn't see.
    static func key(_ l: DocLayer, upTo i: Int, in doc: PhotonDocument, state: [String]) -> String? {
        var m = l
        m.filters = Array(l.filters.prefix(i + 1))
        // the last one's blending options come after its picture
        m.filters[i].opacity = 1; m.filters[i].blend = .normal; m.filters[i].enabled = true; m.filters[i].channels = nil
        m.name = ""; m.visible = true; m.opacity = 1; m.fill = 1; m.blend = .normal; m.mask = nil; m.vectorMask = nil; m.styles = []; m.filterMask = nil
        let e = JSONEncoder(); e.outputFormatting = .sortedKeys
        guard let a = try? e.encode(m), let c = try? e.encode(doc.canvas) else { return nil }
        var h = SHA256()
        h.update(data: a); h.update(data: c); h.update(data: Data(state.joined(separator: "|").utf8))
        return h.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Keeps the pictures of a document that was just saved. Documents inside it (smart objects) too.
    static func store(_ doc: PhotonDocument, renderer: DocumentRenderer) {
        let p = renderer.package, dir = folder(p), fm = FileManager.default, lib = PlugInLibrary.current
        var here: Set<String> = []
        for l in doc.allLayers {
            if case .image(let i) = l.content, i.linkedPath == nil {
                let inner = p.assetURL(i.assetID)
                if renderer.depth < DocumentRenderer.maxNesting, DocumentPackage.isDocument(inner) {
                    let ip = DocumentPackage(directory: inner)
                    if let d = try? ip.read() { store(d, renderer: DocumentRenderer(package: ip, depth: renderer.depth + 1)) }
                }
            }
            guard l.canHaveSmartFilters else { continue }
            for (n, f) in l.filters.enumerated() where f.kind == .plugIn {
                here.insert(note(l.id, f))
                guard let u = f.plugIn, lib.status(u) == .ready else { continue }
                // the state of every plug-in up to here: a picture made without an earlier one isn't the last word
                let before = l.filters.prefix(n + 1).filter { $0.kind == .plugIn && ($0.enabled || $0.id == f.id) }
                guard before.allSatisfy({ $0.plugInStatus == .ready }) else { continue }
                guard let key = key(l, upTo: n, in: doc, state: before.map { $0.plugIn.flatMap { lib.find($0.identifier)?.package?.digest } ?? "" }) else { continue }
                let was = read(dir.appendingPathComponent(note(l.id, f)))
                if was?.key == key, let w = was, fm.fileExists(atPath: dir.appendingPathComponent(w.file).path) { continue }
                guard let (img, layer, area) = renderer.plugInResult(l, upTo: n, in: doc), lib.status(u) == .ready, let cg = bitmap(img, deep: doc.canvas.bitDepth > 8) else { continue }
                let file = "\(f.id.uuidString)-\(key.prefix(16)).png"
                do {
                    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                    try DocumentPackage.writePNG(cg, to: dir.appendingPathComponent(file))
                    let e = JSONEncoder(); e.outputFormatting = [.sortedKeys, .prettyPrinted]
                    try FileHygiene.write(try e.encode(Kept(key: key, file: file, identifier: u.identifier, name: u.name, version: u.version, layer: layer, area: area)), to: dir.appendingPathComponent(note(l.id, f)))
                } catch { continue }
            }
        }
        // pictures of filters that are gone go too, if their plug-in is here to make them again
        guard let names = try? fm.contentsOfDirectory(atPath: dir.path) else { return }
        for n in names where n.hasSuffix(".json") && !here.contains(n) {
            guard let k = read(dir.appendingPathComponent(n)), let i = lib.find(k.identifier), i.enabled, i.manifest?.version == k.version else { continue }
            try? fm.removeItem(at: dir.appendingPathComponent(n))
        }
        let used = Set(names.filter { $0.hasSuffix(".json") }.compactMap { read(dir.appendingPathComponent($0))?.file })
        for n in names where n.hasSuffix(".png") && !used.contains(n) { try? fm.removeItem(at: dir.appendingPathComponent(n)) }
    }

    private static func read(_ u: URL) -> Kept? { (try? Data(contentsOf: u)).flatMap { try? JSONDecoder().decode(Kept.self, from: $0) } }

    /// The compositor's own numbers as they are.
    private static func bitmap(_ img: CIImage, deep: Bool) -> CGImage? {
        let e = img.extent.integral, w = Int(e.width), h = Int(e.height), n = deep ? 8 : 4
        guard w > 0, h > 0, w * h <= 300_000_000 else { return nil }
        var px = Data(count: w * h * n)
        px.withUnsafeMutableBytes { DocumentRenderer.context.render(img, toBitmap: $0.baseAddress!, rowBytes: w * n, bounds: e, format: deep ? .RGBA16 : .RGBA8, colorSpace: nil) }
        guard let p = CGDataProvider(data: px as CFData), let s = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let info = CGImageAlphaInfo.premultipliedLast.rawValue | (deep ? CGBitmapInfo.byteOrder16Little.rawValue : 0)
        return CGImage(width: w, height: h, bitsPerComponent: deep ? 16 : 8, bitsPerPixel: n * 8, bytesPerRow: w * n, space: s, bitmapInfo: CGBitmapInfo(rawValue: info), provider: p, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}

extension DocumentRenderer {
    /// Whether the document has a picture kept for a filter whose plug-in can't run.
    public func hasPlugInResult(_ f: SmartFilter, layer: UUID) -> Bool { PlugInResults.kept(f, layer: layer, in: package) != nil }

    /// Keeps what the document's plug-ins made, beside it. Call it after a save, off the main thread.
    public func keepPlugInResults(of doc: PhotonDocument) {
        guard doc.allLayers.contains(where: { l in l.filters.contains { $0.kind == .plugIn } || l.isSmartObjectDocument(in: package) }) else { return }
        PlugInResults.store(doc, renderer: self)
    }

    /// Filter `i`'s own picture at 100%, over the layer's area; both in px from the top left.
    func plugInResult(_ l: DocLayer, upTo i: Int, in doc: PhotonDocument) -> (CIImage, layer: CGRect, area: CGRect)? {
        var m = l
        m.filters = Array(l.filters.prefix(i + 1))
        m.filters[i].opacity = 1; m.filters[i].blend = .normal; m.filters[i].enabled = true; m.filters[i].channels = nil
        m.visible = true
        var d = doc
        d.update(l.id) { $0 = m }
        let pass = DocumentRenderPass(self, d, scale: 1, prefixCache: false)
        guard let c = pass.content(m) else { return nil }
        let img = pass.filteredContent(m, c), H = CGFloat(doc.canvas.height)
        let f = LiquifyRender.frame(of: m, in: d, scale: 1)
        let reach = CGFloat(m.filters.compactMap { $0.plugIn.flatMap { PlugInLibrary.current.find($0.identifier)?.manifest?.reach } }.max() ?? 0)
        let r = f.insetBy(dx: -reach - 1, dy: -reach - 1).integral.intersection(img.extent)
        guard !r.isNull, r.width >= 1, r.height >= 1, f.width > 0, f.height > 0 else { return nil }
        return (img.cropped(to: r), CGRect(x: f.minX, y: H - f.maxY, width: f.width, height: f.height), CGRect(x: r.minX, y: H - r.maxY, width: r.width, height: r.height))
    }
}

extension DocLayer {
    func isSmartObjectDocument(in p: DocumentPackage) -> Bool {
        if case .image(let i) = content, i.linkedPath == nil { return i.assetID.hasSuffix("." + DocumentPackage.pathExtension) || DocumentPackage.isDocument(p.assetURL(i.assetID)) }
        return false
    }
}
