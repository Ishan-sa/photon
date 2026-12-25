import Foundation

/// Records an action from the document's History steps: each step's before and after states are
/// compared and turned into the commands that make one into the other (a new layer, a layer's
/// changed properties, Image Size, Flatten…). A step is only recorded as commands when playing
/// them on the before state gives the after state again; otherwise it's kept as "not recordable".
public struct DocActionRecorder: Sendable {
    public private(set) var steps: [DocActionStep] = []
    /// The current layer after the last recorded step (a Select step is recorded when it differs).
    private var lastActive: UUID??

    public init() {}

    /// One History step. `activeBefore` is the current layer when it started.
    public mutating func record(label: String, before: PhotonDocument, after: PhotonDocument, activeBefore: UUID?) {
        guard before != after else { return }
        guard let cmds = Self.commands(label: label, before: before, after: after, activeBefore: activeBefore) else {
            steps.append(DocActionStep(title: label, .unsupported(label)))
            lastActive = .some(nil)
            return
        }
        // the current layer changed since the last step: Select it first (by name, as Photoshop does)
        if let a = activeBefore, let l = before.layer(a), let last = lastActive, last != a, Self.needsActive(cmds) {
            steps.append(DocActionStep(.selectLayer(.named(l.name))))
        }
        // titled by what they do ("Set current layer: Opacity 70%"), the History label for renders
        for c in cmds { steps.append(DocActionStep(title: c.summary, c)) }
        lastActive = .some(Self.activeAfter(cmds, before: before, after: after, activeBefore: activeBefore))
    }

    /// Adds a step by hand (Insert Stop, Insert Export).
    public mutating func insert(_ step: DocActionStep) { steps.append(step) }

    static func needsActive(_ cmds: [DocActionCommand]) -> Bool {
        cmds.contains { c in
            switch c {
            case .addLayer(_, let p): return p == .aboveActive
            case .setLayer(let r, _), .duplicateLayer(let r), .deleteLayer(let r), .moveLayer(let r, _), .setProperties(let r, _): return r == .active
            case .stampVisible: return true
            default: return false
            }
        }
    }

    static func activeAfter(_ cmds: [DocActionCommand], before: PhotonDocument, after: PhotonDocument, activeBefore: UUID?) -> UUID? {
        let added = Set(after.allLayers.map(\.id)).subtracting(before.allLayers.map(\.id))
        if let new = DocumentLayerOps.displayOrder(after).first(where: { added.contains($0) }) { return new }
        if let a = activeBefore, after.layer(a) != nil { return a }
        return nil
    }

    // MARK: Diffing

    /// The commands that turn `before` into `after`, or nil when it can't be said that way.
    public static func commands(label: String, before: PhotonDocument, after: PhotonDocument, activeBefore: UUID?) -> [DocActionCommand]? {
        // steps that render (their results are new bitmaps, so they're recognised by name)
        switch label {
        case "Flatten Image": return [.flatten]
        case "Merge Visible": return [.mergeVisible]
        case "Stamp Visible": return [.stampVisible]
        default: break
        }
        // the Timeline panel's own steps (another frame shown, frames made) aren't edits of the layers
        if before.animation?.current != after.animation?.current || before.animation?.frames.count != after.animation?.frames.count { return nil }
        if (before.video == nil) != (after.video == nil) || before.video?.time != after.video?.time { return nil }
        if before.canvas != after.canvas { return canvasCommand(before: before, after: after) }
        guard let cmds = layerCommands(before: before, after: after, active: activeBefore), !cmds.isEmpty else { return nil }
        return reproduces(cmds, before: before, after: after, active: activeBefore) ? cmds : nil
    }

    /// Image Size, Canvas Size or a rotation/flip that gives `after` exactly.
    static func canvasCommand(before b: PhotonDocument, after a: PhotonDocument) -> [DocActionCommand]? {
        let W = a.canvas.width, H = a.canvas.height
        let ppi: Double? = a.canvas.ppi != b.canvas.ppi ? a.canvas.ppi : nil
        var candidates: [DocActionCommand] = []
        let keepsAspect = Int((Double(W) * Double(b.canvas.height) / Double(max(b.canvas.width, 1))).rounded()) == H
        candidates.append(.imageSize(width: W, height: keepsAspect ? nil : H, ppi: ppi))
        candidates += CanvasAnchor.allCases.map { .canvasSize(width: W, height: H, anchor: $0) }
        candidates += [(1, false, false), (2, false, false), (3, false, false), (0, true, false), (0, false, true)]
            .map { .rotateCanvas(quarterTurns: $0.0, flipHorizontal: $0.1, flipVertical: $0.2) }
        for c in candidates where reproduces([c], before: b, after: a, active: nil) { return [c] }
        // Canvas Size with a colour round the Background: the same apart from the Background's pixels
        guard let color = extensionColor(before: b, after: a) else { return nil }
        func bare(_ d: PhotonDocument) -> PhotonDocument { var d = d; d.layers[0].backgroundFills = nil; d.layers[0].content = .fill(FillContent(.solid(.black))); return d }
        for anchor in CanvasAnchor.allCases {
            // the area it filled tells the anchor, also with nothing but a Background
            let grown = DocumentLayerOps.extensionFills(DocumentOps.canvasSizeRemap(b, width: W, height: H, anchor: anchor), color: color)
            guard let grown, grown == added(a), reproduces([.canvasSize(width: W, height: H, anchor: anchor)], before: bare(b), after: bare(a), active: nil) else { continue }
            return [.canvasSize(width: W, height: H, anchor: anchor, color: color)]
        }
        return nil
    }

    /// The last two fills of the Background: what its new area took, if it took any.
    private static func added(_ d: PhotonDocument) -> [PaintFill] {
        guard let l = d.layers.first else { return [] }
        if let f = l.backgroundFills { return Array(f.suffix(2)) }
        guard case .paint(let p) = l.content else { return [] }
        return p.items.suffix(2).compactMap { if case .fill(let f) = $0 { return f }; return nil }
    }

    /// The colour the Background's new area took (`DocumentLayerOps.extendBackground`).
    private static func extensionColor(before b: PhotonDocument, after a: PhotonDocument) -> RGB? {
        guard let x = b.layers.first, let y = a.layers.first, x.id == y.id, x.isBackground, y.isBackground else { return nil }
        if let f = y.backgroundFills, f.count > (x.backgroundFills?.count ?? 0) { return f.last?.color }
        if case .paint(let p) = y.content, x.content != y.content, case .fill(let f)? = p.items.last { return f.color }
        return nil
    }

    /// Layer adds, deletes, property changes and moves.
    static func layerCommands(before b: PhotonDocument, after a: PhotonDocument, active: UUID?) -> [DocActionCommand]? {
        // anything outside the layers (guides, paths, saved selections) isn't a command here
        var bl = b, al = a
        bl.layers = []; al.layers = []
        bl.animation = nil; al.animation = nil; bl.video = nil; al.video = nil                  // (its frames follow the layers)
        guard bl == al else { return nil }

        let bIDs = Set(b.allLayers.map(\.id)), aIDs = Set(a.allLayers.map(\.id))
        let added = aIDs.subtracting(bIDs), removed = bIDs.subtracting(aIDs)
        func ref(_ id: UUID) -> DocActionLayerRef {
            if id == active { return .active }
            return .named(b.layer(id)?.name ?? "")
        }
        var out: [DocActionCommand] = []

        // deleted (top-most of them)
        for id in DocumentLayerOps.displayOrder(b) where removed.contains(id) {
            if let p = b.location(of: id)?.parent, removed.contains(p) { continue }
            out.append(.deleteLayer(ref(id)))
        }
        // changed properties
        for id in DocumentLayerOps.displayOrder(b) where aIDs.contains(id) {
            guard let x = b.layer(id), let y = a.layer(id), let patch = DocLayerPatch.between(x, y) else { continue }
            out.append(.setLayer(ref(id), patch))
        }
        // moved (same layers, another place)
        if added.isEmpty && removed.isEmpty {
            for id in DocumentLayerOps.displayOrder(a) {
                guard let lb = b.location(of: id), let la = a.location(of: id) else { continue }
                if lb.parent != la.parent || below(id, in: b) != below(id, in: a) {
                    out.append(.moveLayer(ref(id), to: place(of: id, in: a)))
                }
            }
        }
        // added (top-most of them): a duplicate of an existing layer, or a new one
        for id in DocumentLayerOps.displayOrder(a).reversed() where added.contains(id) {
            if let p = a.location(of: id)?.parent, added.contains(p) { continue }
            guard let l = a.layer(id) else { continue }
            if let src = b.allLayers.first(where: { same($0, l) }), a.location(of: id)?.parent == b.location(of: src.id)?.parent,
               below(id, in: a) == src.id {
                out.append(.duplicateLayer(ref(src.id)))
                continue
            }
            var p = place(of: id, in: a)
            var probe = b
            DocumentLayerOps.insertNew(l, active: active.flatMap { b.layer($0) != nil ? $0 : nil }, in: &probe)
            if probe.location(of: id)?.parent == a.location(of: id)?.parent, below(id, in: probe) == below(id, in: a) { p = .aboveActive }
            out.append(.addLayer(l, place: p))
        }
        return out
    }

    /// Equal apart from ids and the name (what Duplicate Layer makes).
    static func same(_ x: DocLayer, _ y: DocLayer) -> Bool {
        var u = canonicalLayer(x), v = canonicalLayer(y)
        u.name = ""; v.name = ""
        u.isBackground = false; v.isBackground = false
        u.locks = LayerLocks(); v.locks = LayerLocks()
        return u == v
    }

    /// The sibling just below `id` (nil at the bottom of its group or the stack).
    static func below(_ id: UUID, in d: PhotonDocument) -> UUID? {
        guard let loc = d.location(of: id), loc.index > 0 else { return nil }
        return d.children(of: loc.parent)[loc.index - 1].id
    }

    /// Where `id` sits in `d`, as a place to put a layer.
    static func place(of id: UUID, in d: PhotonDocument) -> DocActionLayerPlace {
        guard let loc = d.location(of: id) else { return .top }
        if loc.parent == nil && loc.index == d.layers.count - 1 { return .top }
        if let b = below(id, in: d), let l = d.layer(b) { return .above(l.name) }
        return loc.parent == nil ? .bottom : .top
    }

    // MARK: Checking

    /// True when playing `cmds` on `before` gives `after` (layer ids aside).
    public static func reproduces(_ cmds: [DocActionCommand], before: PhotonDocument, after: PhotonDocument, active: UUID?) -> Bool {
        var ctx = DocActionContext(doc: before, active: active)
        do { for c in cmds { try DocActionPlayer.apply(c, &ctx) } } catch { return false }
        return equivalent(ctx.doc, after)
    }

    /// The same document apart from layer ids (and the names Duplicate/New give).
    public static func equivalent(_ x: PhotonDocument, _ y: PhotonDocument) -> Bool {
        canonical(x) == canonical(y)
    }

    /// Layer ids replaced by their position, so documents made by replaying compare equal.
    public static func canonical(_ d: PhotonDocument) -> PhotonDocument {
        var n = 0
        func walk(_ ls: [DocLayer]) -> [DocLayer] {
            ls.map { l in
                var c = l
                n += 1
                c.id = UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", n))!
                if case .group(var g) = c.content { g.children = walk(g.children); c.content = .group(g) }
                return c
            }
        }
        var out = d
        out.video = nil
        out.animation = nil                                    // it follows the layers (followFrames)
        out.layers = walk(d.layers)
        return out
    }

    static func canonicalLayer(_ l: DocLayer) -> DocLayer {
        var d = PhotonDocument(canvas: DocCanvas(width: 1, height: 1), layers: [l])
        d = canonical(d)
        return d.layers[0]
    }
}
