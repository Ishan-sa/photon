import CoreGraphics
import CoreImage
import Foundation
import ImageIO

// Photoshop's Layer Comps (Window ▸ Layer Comps): saved versions of a document's layers. A comp
// remembers which layers show (Visibility), where they are (Position) and how they blend and what
// styles they have (Appearance), any of the three. Applying one changes only those; the pixels, text
// and masks are the document's own. Shared by the app and photon-cli (`doc comp`).

public struct LayerComp: Codable, Equatable, Sendable, Identifiable {
    public var id = UUID()
    public var name: String
    public var comment = ""
    /// Apply to Layers: Visibility, Position, Appearance (Layer Style).
    public var visibility = true
    public var position = true
    public var appearance = true
    public var layers: [State] = []

    /// One layer as the comp has it. Everything is kept whatever the three switches say, so turning
    /// one on later brings back what the layers had when the comp was made or last updated.
    public struct State: Codable, Equatable, Sendable {
        public var id: UUID
        public var visible: Bool
        public var transform: LayerTransform?
        public var artboard: CGRect?
        public var opacity: Double
        public var fill: Double
        public var blend: BlendMode
        public var passThrough: Bool?
        public var styles: [LayerStyle]
        public var blendIf: BlendIf?
        public var advancedBlending: AdvancedBlending?

        init(_ l: DocLayer) {
            id = l.id; visible = l.visible; transform = l.content.transform; artboard = l.artboard?.rect
            opacity = l.opacity; fill = l.fill; blend = l.blend; styles = l.styles
            blendIf = l.blendIf; advancedBlending = l.advancedBlending
            if case .group(let g) = l.content { passThrough = g.passThrough }
        }

        func hasPosition(of l: DocLayer) -> Bool {
            if let r = artboard, let now = l.artboard?.rect, !Self.near([r.minX, r.minY, r.width, r.height], [now.minX, now.minY, now.width, now.height]) { return false }
            guard let t = transform, let n = l.content.transform else { return true }
            return t.distortion == n.distortion && t.warp == n.warp
                && Self.near([t.x, t.y, t.rotation], [n.x, n.y, n.rotation]) && Self.near([t.scaleX, t.scaleY], [n.scaleX, n.scaleY], 1e-6)
        }

        func hasAppearance(of l: DocLayer) -> Bool {
            var pass: Bool?
            if case .group(let g) = l.content { pass = g.passThrough }
            return opacity == l.opacity && fill == l.fill && blend == l.blend && styles == l.styles && blendIf == l.blendIf
                && advancedBlending == l.advancedBlending && (passThrough == nil || pass == nil || passThrough == pass)
        }

        private static func near(_ a: [Double], _ b: [Double], _ e: Double = 1e-3) -> Bool { zip(a, b).allSatisfy { abs($0 - $1) <= e } }
    }

    public init(name: String, comment: String = "", visibility: Bool = true, position: Bool = true, appearance: Bool = true, of doc: PhotonDocument) {
        self.name = name; self.comment = comment
        self.visibility = visibility; self.position = position; self.appearance = appearance
        capture(doc)
    }

    /// What the comp takes from the document.
    public struct Parts: OptionSet, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let visibility = Parts(rawValue: 1), position = Parts(rawValue: 2), appearance = Parts(rawValue: 4)
        public static let all: Parts = [.visibility, .position, .appearance]
    }

    public var parts: Parts {
        get { var p: Parts = []; if visibility { p.insert(.visibility) }; if position { p.insert(.position) }; if appearance { p.insert(.appearance) }; return p }
        set { visibility = newValue.contains(.visibility); position = newValue.contains(.position); appearance = newValue.contains(.appearance) }
    }

    /// Update Layer Comp (every part), or Update Visibility / Position / Appearance: the comp takes
    /// the layers as they are now.
    public mutating func capture(_ doc: PhotonDocument, _ p: Parts = .all) {
        let old = Dictionary(layers.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        layers = doc.allLayers.map { l in
            let now = State(l)
            guard p != .all, var s = old[l.id] else {
                // a layer the comp doesn't have yet stays hidden in it unless its visibility is taken too
                var s = now
                if p != .all, !p.contains(.visibility) { s.visible = false }
                return s
            }
            if p.contains(.visibility) { s.visible = now.visible }
            if p.contains(.position) { s.transform = now.transform; s.artboard = now.artboard }
            if p.contains(.appearance) {
                s.opacity = now.opacity; s.fill = now.fill; s.blend = now.blend; s.passThrough = now.passThrough
                s.styles = now.styles; s.blendIf = now.blendIf; s.advancedBlending = now.advancedBlending
            }
            return s
        }
    }

    /// Layers the comp has that the document no longer does: Photoshop's warning triangle.
    public func missing(in doc: PhotonDocument) -> Int {
        let ids = Set(doc.allLayers.map(\.id))
        return layers.filter { !ids.contains($0.id) }.count
    }

    /// Whether the document looks as the comp has it (in the parts it covers).
    public func matches(_ doc: PhotonDocument) -> Bool {
        let s = Dictionary(layers.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return doc.allLayers.allSatisfy { l in
            guard let s = s[l.id] else { return !visibility || !l.visible }
            return (!visibility || s.visible == l.visible) && (!position || s.hasPosition(of: l)) && (!appearance || s.hasAppearance(of: l))
        }
    }

    /// Puts the document's layers as the comp has them. Layers added since are hidden (with
    /// Visibility), as Photoshop hides them.
    func put(on doc: inout PhotonDocument) {
        let states = Dictionary(layers.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        func walk(_ ls: inout [DocLayer]) {
            for i in ls.indices {
                if case .group(var g) = ls[i].content { walk(&g.children); ls[i].content = .group(g) }
                guard let s = states[ls[i].id] else { if visibility { ls[i].visible = false }; continue }
                if visibility { ls[i].visible = s.visible }
                if position {
                    if let t = s.transform, !s.hasPosition(of: ls[i]) { ls[i].content.transform = t }
                    if let r = s.artboard { ls[i].artboard?.rect = r }
                }
                if appearance {
                    ls[i].opacity = s.opacity; ls[i].fill = s.fill; ls[i].blend = s.blend
                    ls[i].styles = s.styles; ls[i].blendIf = s.blendIf; ls[i].advancedBlending = s.advancedBlending
                    if let p = s.passThrough, case .group(var g) = ls[i].content { g.passThrough = p; ls[i].content = .group(g) }
                }
            }
        }
        walk(&doc.layers)
    }
}

extension PhotonDocument {
    public func comp(_ id: UUID?) -> LayerComp? { id.flatMap { id in comps.first { $0.id == id } } }

    /// The comp the document shows right now (the panel's mark); nil = Last Document State.
    public var currentComp: UUID? { comp(appliedComp).flatMap { $0.matches(self) ? $0.id : nil } }

    /// "Layer Comp 1", "Layer Comp 2"…
    public var nextCompName: String {
        let names = Set(comps.map(\.name))
        var n = 1
        while names.contains("Layer Comp \(n)") { n += 1 }
        return "Layer Comp \(n)"
    }

    /// New Layer Comp, from the layers as they are; it goes last and becomes the one shown.
    @discardableResult
    public mutating func addComp(name: String? = nil, comment: String = "", parts: LayerComp.Parts = .all) -> UUID {
        var c = LayerComp(name: name.flatMap { $0.isEmpty ? nil : $0 } ?? nextCompName, comment: comment, of: self)
        c.parts = parts
        comps.append(c)
        appliedComp = c.id
        compLook = parts == .all ? LayerComp(name: "", of: self) : nil
        return c.id
    }

    /// Apply Layer Comp. The first one applied after other changes keeps those as Last Document State.
    @discardableResult
    public mutating func applyComp(_ id: UUID) -> Bool {
        guard let c = comp(id) else { return false }
        if compLook?.matches(self) != true { lastState = LayerComp(name: "Last Document State", of: self) }
        c.put(on: &self)
        appliedComp = id
        compLook = LayerComp(name: "", of: self)
        return true
    }

    /// Update Layer Comp / Visibility / Position / Appearance: the comps take the layers as they are.
    public mutating func updateComps(_ ids: Set<UUID>, _ parts: LayerComp.Parts = .all) {
        for i in comps.indices where ids.contains(comps[i].id) { comps[i].capture(self, parts) }
        guard ids.count == 1, let c = comp(ids.first) else { return }
        appliedComp = c.id
        compLook = parts == .all && c.parts == .all ? LayerComp(name: "", of: self) : nil
    }

    /// Restore Last Document State: how the layers were before a comp was applied.
    @discardableResult
    public mutating func restoreLastState() -> Bool {
        guard let s = lastState else { return false }
        s.put(on: &self)
        appliedComp = nil; compLook = nil
        return true
    }

    /// Apply Next / Previous Layer Comp, going round.
    public func comp(after id: UUID?, by step: Int) -> UUID? {
        guard !comps.isEmpty else { return nil }
        guard let i = comps.firstIndex(where: { $0.id == id }) else { return step > 0 ? comps.first?.id : comps.last?.id }
        return comps[((i + step) % comps.count + comps.count) % comps.count].id
    }

    /// The document as `comp` has it, on its own (exports, thumbnails).
    public func showing(_ comp: LayerComp) -> PhotonDocument {
        var d = self
        comp.put(on: &d)
        d.comps = []; d.appliedComp = nil; d.lastState = nil; d.compLook = nil; d.animation = nil
        return d
    }

    /// `change` (a crop, Image Size, a turned canvas…) done to the document, and to where its comps
    /// have the layers.
    func carryingComps(_ change: (PhotonDocument) -> PhotonDocument) -> PhotonDocument {
        var plain = self
        plain.comps = []; plain.lastState = nil; plain.compLook = nil; plain.animation = nil; plain.video = nil
        var out = change(plain)
        func carried(_ c: LayerComp) -> LayerComp {
            var c = c, all = c
            all.parts = .position
            var d = plain
            all.put(on: &d)
            d = change(d)
            let now = Dictionary(d.allLayers.map { ($0.id, LayerComp.State($0)) }, uniquingKeysWith: { a, _ in a })
            for i in c.layers.indices { if let n = now[c.layers[i].id] { c.layers[i].transform = n.transform; c.layers[i].artboard = n.artboard } }
            return c
        }
        out.comps = comps.map(carried)
        out.lastState = lastState.map(carried)
        out.compLook = compLook.map(carried)
        if var a = animation {                                                  // FrameAnimation.swift: each frame's own state, changed
            for i in a.frames.indices {
                var d = plain
                LayerComp(states: a.frames[i].layers).put(on: &d)
                a.frames[i].layers = change(d).layerStates
            }
            out.animation = a
        }
        out.video = carriedVideo(change)                                        // VideoTimeline.swift: its keyframes, changed
        return out
    }

    /// After an edit that gave layers new content of another size (Delete Cropped Pixels, moved
    /// pixels, edited text): the comps' positions are of the old content, so they're worked out again
    /// and the layer lands where the comp has it.
    public mutating func followComps(from old: PhotonDocument) {
        followFrames(from: old)                                                 // FrameAnimation.swift
        followVideo(from: old)                                                  // VideoTimeline.swift
        guard !comps.isEmpty || lastState != nil, comps == old.comps, canvas == old.canvas else { return }
        let moves = contentMoves(from: old)
        guard !moves.isEmpty else { return }
        func follow(_ c: inout LayerComp) {
            for i in c.layers.indices { if let m = moves[c.layers[i].id] { c.layers[i].transform = m.carry(c.layers[i].transform) } }
        }
        for i in comps.indices { follow(&comps[i]) }
        if lastState != nil { follow(&lastState!) }
        if compLook != nil { follow(&compLook!) }
    }

    /// How a layer's new content sits against its old, for the places it has in other states.
    struct ContentMove {
        var inverse: CGAffineTransform, now: LayerTransform
        func carry(_ t: LayerTransform?) -> LayerTransform? {
            t.map { t in now.applying(inverse.concatenating(t.linear).concatenating(CGAffineTransform(translationX: t.x, y: t.y))) }
        }
    }

    /// The layers whose content changed size since `old`.
    func contentMoves(from old: PhotonDocument) -> [UUID: ContentMove] {
        var moves: [UUID: ContentMove] = [:]
        let before = Dictionary(old.allLayers.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for l in allLayers {
            guard let b = before[l.id], b.content != l.content, let t = b.content.transform, let n = l.content.transform else { continue }
            guard DocumentRenderer.contentSize(of: b, in: old) != DocumentRenderer.contentSize(of: l, in: self) else { continue }
            let m = t.linear.concatenating(CGAffineTransform(translationX: t.x, y: t.y))
            guard abs(m.a * m.d - m.b * m.c) > 1e-9 else { continue }
            moves[l.id] = ContentMove(inverse: m.inverted(), now: n)
        }
        return moves
    }
}

// MARK: - File ▸ Export ▸ Layer Comps to Files…, Layer Comps to PDF…

public enum LayerCompExport {
    /// Each comp's picture as a file in `folder`, named as Photoshop names them:
    /// `<prefix>_0000_<comp>.jpg`, in the panel's order.
    public static func files(_ doc: PhotonDocument, ids: [UUID] = [], renderer: DocumentRenderer, to folder: URL, prefix: String,
                             type: ArtboardFileType = .jpeg, quality: Int = 90, progress: (Int) -> Bool = { _ in true }) throws -> [URL] {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var out: [URL] = []
        var taken = Set<String>()
        for (i, c) in doc.comps.filter({ ids.isEmpty || ids.contains($0.id) }).enumerated() {
            guard progress(i) else { throw CancellationError() }
            let d = doc.showing(c)
            let stem = (prefix.isEmpty ? "" : prefix + "_") + String(format: "%04d_", i) + c.name
            let name = SafeFiles.uniqueName(ArtboardOps.fileName(stem), ext: type.fileExtension, taken: &taken)
            let url = folder.appendingPathComponent(name).appendingPathExtension(type.fileExtension)
            try SafeFiles.checkOutput(url, madeFrom: doc.sourceFiles)
            try autoreleasepool {
                if type == .psd {
                    _ = try PSDExport.write(d, renderer: renderer, to: url)
                } else {
                    let cg = try picture(d, renderer: renderer, onWhite: type == .jpeg, url: url)
                    let meta: [CFString: Any] = [kCGImagePropertyDPIWidth: d.canvas.ppi, kCGImagePropertyDPIHeight: d.canvas.ppi]
                    try ImageWriter.encode(cg, format: type.imageFormat ?? .png, quality: quality, metadata: meta).write(to: url, options: .atomic)
                }
            }
            out.append(url)
        }
        return out
    }

    /// One PDF with a page per comp, at the document's printed size.
    public static func pdf(_ doc: PhotonDocument, ids: [UUID] = [], renderer: DocumentRenderer, to url: URL, quality: Int = 90,
                           progress: (Int) -> Bool = { _ in true }) throws -> Int {
        try SafeFiles.checkOutput(url, madeFrom: doc.sourceFiles)
        let comps = doc.comps.filter { ids.isEmpty || ids.contains($0.id) }
        let k = 72 / max(doc.canvas.ppi, 1)
        var box = CGRect(x: 0, y: 0, width: Double(doc.canvas.width) * k, height: Double(doc.canvas.height) * k)
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data), let pdf = CGContext(consumer: consumer, mediaBox: &box, nil) else {
            throw DocumentError.unreadable(url, "the PDF couldn't be made")
        }
        for (i, c) in comps.enumerated() {
            guard progress(i) else { throw CancellationError() }
            try autoreleasepool {
                let cg = try picture(doc.showing(c), renderer: renderer, onWhite: true, url: url)
                // as a JPEG inside the PDF, so the file stays small enough to send
                let jpeg = try ImageWriter.encode(cg, format: .jpeg, quality: quality, metadata: [:])
                let img = CGDataProvider(data: jpeg as CFData).flatMap { CGImage(jpegDataProviderSource: $0, decode: nil, shouldInterpolate: true, intent: .defaultIntent) }
                pdf.beginPDFPage(nil)
                pdf.draw(img ?? cg, in: box)
                pdf.endPDFPage()
            }
        }
        pdf.closePDF()
        try (data as Data).write(to: url, options: .atomic)
        return comps.count
    }

    private static func picture(_ d: PhotonDocument, renderer: DocumentRenderer, onWhite: Bool, url: URL) throws -> CGImage {
        if let cg = InkFiles.picture(d, renderer: renderer, format: onWhite ? .jpeg : url.pathExtension == ExportOptions.Format.tiff.fileExtension ? .tiff : .png) { return cg }
        var img = renderer.render(d, scale: 1)
        if onWhite { img = img.composited(over: CIImage(color: .white).cropped(to: CGRect(origin: .zero, size: d.size))) }
        guard let cg = renderer.cgImage(img, colorSpace: d.canvas.colorSpace) else { throw DocumentError.unreadable(url, "the layer comp couldn't be drawn") }
        return cg
    }
}
