import CoreGraphics
import CoreImage
import Foundation

/// Photoshop's layer commands as pure operations on a `PhotonDocument` (owner: layers agent).
/// The app wraps each one in a History step; photon-cli and the MCP tools call them directly.
///
/// Rules that follow Photoshop:
/// - New layers go directly above the active layer, in its group. With a group active they go
///   inside it, at its top.
/// - Nothing is ever placed below a Background layer, and the Background itself never moves,
///   joins a group, clips or takes opacity/blend changes.
/// - A selection that holds a group and some of its children acts on the group alone
///   (`topmost`), so commands never treat a layer twice.
public enum DocumentLayerOps {

    // MARK: - Looking around the tree

    /// Every layer top to bottom as the Layers panel lists it (a group before its children).
    public static func displayOrder(_ doc: PhotonDocument) -> [UUID] {
        func walk(_ ls: [DocLayer]) -> [UUID] { ls.reversed().flatMap { [$0.id] + walk($0.children) } }
        return walk(doc.layers)
    }

    /// The groups holding `id`, innermost first.
    public static func ancestors(of id: UUID, in doc: PhotonDocument) -> [UUID] {
        var out: [UUID] = []
        var cur = doc.location(of: id)?.parent
        while let p = cur { out.append(p); cur = doc.location(of: p)?.parent }
        return out
    }

    /// True if `id` is `group` or sits anywhere inside it.
    public static func isInside(_ id: UUID, _ group: UUID, in doc: PhotonDocument) -> Bool {
        id == group || ancestors(of: id, in: doc).contains(group)
    }

    /// The selection without layers whose group is also selected, in display order (top first).
    public static func topmost(_ ids: [UUID], in doc: PhotonDocument) -> [UUID] {
        let set = Set(ids)
        return displayOrder(doc).filter { id in set.contains(id) && !ancestors(of: id, in: doc).contains { set.contains($0) } }
    }

    /// Every id in `ids` plus everything inside the groups among them.
    public static func withDescendants(_ ids: [UUID], in doc: PhotonDocument) -> Set<UUID> {
        var out = Set<UUID>()
        func add(_ l: DocLayer) { out.insert(l.id); l.children.forEach(add) }
        for id in ids { if let l = doc.layer(id) { add(l) } }
        return out
    }

    public static func background(of doc: PhotonDocument) -> DocLayer? { doc.layers.first { $0.isBackground } }

    /// Lowest index a layer may take among the top-level layers (above a Background).
    static func floor(_ doc: PhotonDocument, parent: UUID?) -> Int {
        guard parent == nil else { return 0 }
        return (doc.layers.lastIndex { $0.isBackground }).map { $0 + 1 } ?? 0
    }

    /// Photoshop's numbered names: "Curves 1", "Group 2", "Color Fill 1"…
    public static func numberedName(_ base: String, in doc: PhotonDocument) -> String {
        let names = Set(doc.allLayers.map(\.name))
        var n = 1
        while names.contains("\(base) \(n)") { n += 1 }
        return "\(base) \(n)"
    }

    /// "Layer 1 copy", then "Layer 1 copy 2"…
    public static func copyName(_ name: String, in doc: PhotonDocument) -> String {
        doc.uniqueName("\(name) copy")
    }

    // MARK: - New layers

    /// Where a new layer goes: above the active layer in its group; inside an active group, at its top.
    public static func insertionPoint(active: UUID?, in doc: PhotonDocument) -> (parent: UUID?, index: Int) {
        guard let active, let a = doc.layer(active), let loc = doc.location(of: active) else {
            return (nil, doc.layers.count)
        }
        if a.isGroup { return (a.id, a.children.count) }
        return (loc.parent, loc.index + 1)
    }

    /// Inserts `layer` at the new-layer position (opening the group it lands in) and returns its id.
    @discardableResult
    public static func insertNew(_ layer: DocLayer, active: UUID?, in doc: inout PhotonDocument) -> UUID {
        let p = insertionPoint(active: active, in: doc)
        var sibs = doc.children(of: p.parent)
        sibs.insert(layer, at: min(max(p.index, floor(doc, parent: p.parent)), sibs.count))
        doc.setChildren(of: p.parent, sibs)
        if let g = p.parent { doc.update(g) { l in if case .group(var c) = l.content { c.collapsed = false; l.content = .group(c) } } }
        return layer.id
    }

    /// ⇧⌘N: an empty canvas-sized pixel layer, "Layer N".
    public static func makePixelLayer(in doc: PhotonDocument) -> DocLayer {
        let c = doc.canvas
        return DocLayer(.paint(PaintContent(width: c.width, height: c.height, transform: .centred(in: c))), name: doc.nextLayerName())
    }

    /// An adjustment layer with a white (reveal-all) mask, as Photoshop makes them.
    public static func makeAdjustmentLayer(_ kind: Adjustment.Kind, in doc: PhotonDocument) -> DocLayer {
        var l = DocLayer(.adjustment(kind.defaultAdjustment), name: numberedName(kind.label, in: doc))
        l.mask = LayerMask(Mask())
        return l
    }

    /// A Solid Color / Gradient fill layer, with a white mask.
    public static func makeFillLayer(_ kind: FillContent.Kind, in doc: PhotonDocument) -> DocLayer {
        var l = DocLayer(.fill(FillContent(kind)), name: numberedName(kind.isGradient ? "Gradient Fill" : "Color Fill", in: doc))
        l.mask = LayerMask(Mask())
        return l
    }

    /// An empty group, "Group N".
    public static func makeGroup(in doc: PhotonDocument, children: [DocLayer] = []) -> DocLayer {
        DocLayer(.group(GroupContent(children: children)), name: numberedName("Group", in: doc))
    }

    // MARK: - Duplicate / delete

    /// A deep copy with fresh ids (children included).
    public static func freshCopy(_ l: DocLayer) -> DocLayer {
        var c = l
        c.id = UUID()
        if case .group(var g) = c.content {
            g.children = g.children.map(freshCopy)
            c.content = .group(g)
        }
        return c
    }

    /// ⌘J: each selected layer (groups with their contents) copied directly above itself as
    /// "<name> copy". Returns the copies' ids. A Background's copy is an ordinary layer.
    @discardableResult
    public static func duplicate(_ ids: [UUID], in doc: inout PhotonDocument) -> [UUID] {
        var out: [UUID] = []
        for id in topmost(ids, in: doc).reversed() {
            guard let l = doc.layer(id) else { continue }
            var c = freshCopy(l)
            c.name = copyName(l.name, in: doc)
            if c.isBackground { c.isBackground = false; c.locks = LayerLocks() }
            doc.insert(c, above: id)
            out.append(c.id)
        }
        return out
    }

    /// True if deleting `ids` would leave the document with at least one layer (Photoshop never
    /// deletes the last one).
    public static func canDelete(_ ids: [UUID], in doc: PhotonDocument) -> Bool {
        let gone = withDescendants(topmost(ids, in: doc), in: doc)
        return !gone.isEmpty && doc.layers.contains { !gone.contains($0.id) }
    }

    /// Deletes the selected layers. Returns the layer to make active next (the one below the
    /// lowest deleted layer, else the one above, else its group).
    @discardableResult
    public static func delete(_ ids: [UUID], in doc: inout PhotonDocument) -> UUID? {
        guard canDelete(ids, in: doc) else { return nil }
        let top = topmost(ids, in: doc)
        let order = displayOrder(doc)
        let gone = withDescendants(top, in: doc)
        // Next active: the first surviving layer after the last deleted one in display order
        // (which is the layer below), else the nearest surviving one above.
        let lastIdx = top.compactMap { order.firstIndex(of: $0) }.max() ?? 0
        let after = order[(lastIdx + 1)...].first { !gone.contains($0) }
        let before = order[..<lastIdx].last { !gone.contains($0) }
        for id in top { doc.remove(id) }
        normalizeClipping(in: &doc)
        doc.pruneLinks()
        return after ?? before
    }

    // MARK: - Groups

    /// ⌘G: wraps the selected layers into a new "Group N" where the topmost of them was, keeping
    /// their stacking order. A Background or an artboard can't join a group. Returns the group's id.
    @discardableResult
    public static func group(_ ids: [UUID], in doc: inout PhotonDocument) -> UUID? {
        let top = topmost(ids, in: doc).filter { doc.layer($0).map { !$0.isBackground && !$0.isArtboard } ?? false }
        guard let anchor = top.first else { return nil }
        // Members bottom → top (display order is top → bottom).
        let members = top.reversed().compactMap { doc.layer($0) }
        var g = makeGroup(in: doc)
        g.content = .group(GroupContent(children: members))
        // The group takes the topmost member's place; the other members leave theirs.
        for m in members where m.id != anchor { doc.remove(m.id) }
        guard let loc = doc.location(of: anchor) else { return nil }
        var sibs = doc.children(of: loc.parent)
        sibs[loc.index] = g
        doc.setChildren(of: loc.parent, sibs)
        normalizeClipping(in: &doc)
        return g.id
    }

    /// ⇧⌘G: replaces each selected group with its children. Returns the freed children.
    @discardableResult
    public static func ungroup(_ ids: [UUID], in doc: inout PhotonDocument) -> [UUID] {
        var out: [UUID] = []
        for id in topmost(ids, in: doc) {
            guard let g = doc.layer(id), g.isGroup, let loc = doc.location(of: id) else { continue }
            var sibs = doc.children(of: loc.parent)
            sibs.replaceSubrange(loc.index...loc.index, with: g.children)
            doc.setChildren(of: loc.parent, sibs)
            out += g.children.map(\.id)
        }
        normalizeClipping(in: &doc)
        doc.pruneLinks()
        return out
    }

    // MARK: - Arrange

    public enum Arrange: Sendable { case forward, backward, front, back, reverse }

    /// ⌘] ⌘[ ⇧⌘] ⇧⌘[ within each layer's own group. Never below a Background, which itself never moves.
    public static func arrange(_ ids: [UUID], _ move: Arrange, in doc: inout PhotonDocument) {
        let top = topmost(ids, in: doc).filter { doc.layer($0)?.isBackground == false }
        // Group the moving layers by parent.
        var parents: [UUID?] = []
        for id in top { let p = doc.location(of: id)?.parent; if !parents.contains(p) { parents.append(p) } }
        for parent in parents {
            var sibs = doc.children(of: parent)
            let moving = Set(top.filter { doc.location(of: $0)?.parent == parent })
            let lo = floor(doc, parent: parent)
            switch move {
            case .front, .back:
                let picked = sibs.filter { moving.contains($0.id) }
                sibs.removeAll { moving.contains($0.id) }
                let at = move == .front ? sibs.count : min(lo, sibs.count)
                sibs.insert(contentsOf: picked, at: at)
            case .forward:
                var i = sibs.count - 2
                while i >= 0 {
                    if moving.contains(sibs[i].id) && !moving.contains(sibs[i + 1].id) { sibs.swapAt(i, i + 1) }
                    i -= 1
                }
            case .backward:
                var i = 1
                while i < sibs.count {
                    if moving.contains(sibs[i].id) && !moving.contains(sibs[i - 1].id) && i - 1 >= lo { sibs.swapAt(i, i - 1) }
                    i += 1
                }
            case .reverse:                               // the moving layers swap places among themselves
                let at = sibs.indices.filter { moving.contains(sibs[$0].id) }, picked = at.map { sibs[$0] }
                for (i, l) in zip(at.reversed(), picked) { sibs[i] = l }
            }
            doc.setChildren(of: parent, sibs)
        }
        normalizeClipping(in: &doc)
    }

    /// Drag and drop in the Layers panel: moves the layers into `parent` (nil = top level) at
    /// `index` (bottom-to-top, counted before the move), keeping their stacking order. Refuses
    /// to put a group inside itself, an artboard inside anything, a Background anywhere, or
    /// anything below a Background.
    /// Returns false if nothing moved.
    @discardableResult
    public static func move(_ ids: [UUID], into parent: UUID?, at index: Int, in doc: inout PhotonDocument) -> Bool {
        let top = topmost(ids, in: doc).filter { doc.layer($0)?.isBackground == false }
        guard !top.isEmpty else { return false }
        if let parent {
            guard doc.layer(parent)?.isGroup == true else { return false }
            if top.contains(where: { isInside(parent, $0, in: doc) || doc.layer($0)?.isArtboard == true }) { return false }
        }
        let before = doc
        // How many moving layers sit below the drop point in the target list: they shift it down.
        let targetSibs = doc.children(of: parent)
        let shift = targetSibs.prefix(max(0, min(index, targetSibs.count))).filter { top.contains($0.id) }.count
        let movingLayers = top.reversed().compactMap { doc.layer($0) }   // bottom → top
        for id in top { doc.remove(id) }
        var sibs = doc.children(of: parent)
        let at = min(max(index - shift, floor(doc, parent: parent)), sibs.count)
        sibs.insert(contentsOf: movingLayers, at: at)
        doc.setChildren(of: parent, sibs)
        if let p = parent {
            doc.update(p) { l in if case .group(var c) = l.content { c.collapsed = false; l.content = .group(c) } }
        }
        clipMoved(movingLayers.map(\.id), in: &doc)
        return doc != before
    }

    // MARK: - Visibility, Background, clipping

    /// ⌥-click on an eye: shows only `id` (and the groups holding it). Returns what every layer's
    /// visibility was, for the second ⌥-click to restore.
    public static func showOnly(_ id: UUID, in doc: inout PhotonDocument) -> [UUID: Bool] {
        var saved: [UUID: Bool] = [:]
        let shown = Set([id] + ancestors(of: id, in: doc))
        let inside = withDescendants([id], in: doc)
        for l in doc.allLayers {
            saved[l.id] = l.visible
            let v = shown.contains(l.id) ? true : inside.contains(l.id) ? l.visible : false
            if l.visible != v { doc.update(l.id) { $0.visible = v } }
        }
        return saved
    }

    /// True if every layer but `id` (and its groups / contents) is hidden: the state a second ⌥-click undoes.
    public static func isShowingOnly(_ id: UUID, in doc: PhotonDocument) -> Bool {
        let keep = Set([id] + ancestors(of: id, in: doc)).union(withDescendants([id], in: doc))
        return doc.allLayers.allSatisfy { keep.contains($0.id) || !$0.visible } && doc.layer(id)?.visible == true
    }

    public static func restoreVisibility(_ saved: [UUID: Bool], in doc: inout PhotonDocument) {
        for (id, v) in saved { doc.update(id) { $0.visible = v } }
    }

    /// Layer ▸ New ▸ Layer from Background: the Background becomes "Layer 0", free to move.
    @discardableResult
    public static func convertBackground(in doc: inout PhotonDocument) -> UUID? {
        guard let bg = background(of: doc) else { return nil }
        let name = doc.allLayers.contains { $0.name == "Layer 0" } ? doc.uniqueName("Layer 0") : "Layer 0"
        doc.update(bg.id) { l in
            l.isBackground = false
            l.locks = LayerLocks()
            l.name = name
        }
        return bg.id
    }

    /// Whether `id` can be clipped to the layer below it: not a Background, not the lowest layer
    /// of its group (or of the document), and not sitting on a Background (Photoshop can't use the
    /// Background as a clipping base).
    public static func canClip(_ id: UUID, in doc: PhotonDocument) -> Bool {
        guard let l = doc.layer(id), !l.isBackground, let loc = doc.location(of: id), loc.index > 0 else { return false }
        return !doc.children(of: loc.parent)[loc.index - 1].isBackground
    }

    /// Whether ⌥⌘G would release (the active layer is clipped) rather than create.
    public static func clippingReleases(_ ids: [UUID], active: UUID? = nil, in doc: PhotonDocument) -> Bool {
        (active ?? ids.last).flatMap { doc.layer($0) }?.clipped ?? false
    }

    /// Whether ⌥⌘G does anything for this selection (the menu item's enabled state).
    public static func canToggleClipping(_ ids: [UUID], active: UUID? = nil, in doc: PhotonDocument) -> Bool {
        if clippingReleases(ids, active: active, in: doc) { return true }
        return topmost(ids, in: doc).contains { canClip($0, in: doc) }
    }

    /// ⌥⌘G, Photoshop's Create / Release Clipping Mask, decided by the active layer:
    /// - create: every selected layer that can be clipped clips to the layer below it (several
    ///   selected layers above one base all join its set);
    /// - release: each selected clipped layer leaves its set, with every clipped layer above it.
    public static func toggleClipping(_ ids: [UUID], active: UUID? = nil, in doc: inout PhotonDocument) {
        let top = topmost(ids, in: doc)
        if clippingReleases(ids, active: active, in: doc) {
            for id in top where doc.layer(id)?.clipped == true { release(id, in: &doc) }
        } else {
            for id in top where canClip(id, in: doc) { doc.update(id) { $0.clipped = true } }
        }
    }

    /// Releases `id` from its clipping set together with the clipped layers above it.
    public static func release(_ id: UUID, in doc: inout PhotonDocument) {
        guard let loc = doc.location(of: id) else { return }
        var sibs = doc.children(of: loc.parent)
        var i = loc.index
        while i < sibs.count, sibs[i].clipped { sibs[i].clipped = false; i += 1 }
        doc.setChildren(of: loc.parent, sibs)
    }

    /// ⌥-click on the line between `upper` and the layer below it: releases `upper` (and the clipped
    /// layers above it) when it's clipped, else clips it. Returns false when it can't be clipped.
    @discardableResult
    public static func toggleClipLine(above upper: UUID, in doc: inout PhotonDocument) -> Bool {
        guard let l = doc.layer(upper) else { return false }
        if l.clipped { release(upper, in: &doc); return true }
        guard canClip(upper, in: doc) else { return false }
        doc.update(upper) { $0.clipped = true }
        return true
    }

    /// After layers moved in the panel: a moved layer dropped inside a clipping set (under a clipped
    /// layer) joins it; dropped anywhere else it's released, as in Photoshop. Then `normalizeClipping`.
    static func clipMoved(_ moved: [UUID], in doc: inout PhotonDocument) {
        var parents: [UUID?] = []
        for id in moved { let p = doc.location(of: id)?.parent; if !parents.contains(p) { parents.append(p) } }
        let set = Set(moved)
        for parent in parents {
            var sibs = doc.children(of: parent)
            for i in sibs.indices.reversed() where set.contains(sibs[i].id) {   // top down, so a block follows its top
                sibs[i].clipped = i + 1 < sibs.count && sibs[i + 1].clipped && !sibs[i].isBackground
            }
            doc.setChildren(of: parent, sibs)
        }
        normalizeClipping(in: &doc)
    }

    /// Clears `clipped` where nothing can be clipped to: the lowest layer of each list and a layer
    /// sitting on a Background.
    public static func normalizeClipping(in doc: inout PhotonDocument) {
        func fix(_ ls: inout [DocLayer]) {
            for i in ls.indices {
                if ls[i].clipped && (i == 0 || ls[i - 1].isBackground || ls[i].isBackground) { ls[i].clipped = false }
                if case .group(var g) = ls[i].content { fix(&g.children); ls[i].content = .group(g) }
            }
        }
        var ls = doc.layers
        fix(&ls)
        if ls != doc.layers { doc.layers = ls }
    }

    /// True if this layer is the base of a clipping set (the layer directly above it is clipped).
    public static func isClippingBase(_ id: UUID, in doc: PhotonDocument) -> Bool {
        guard let loc = doc.location(of: id) else { return false }
        let sibs = doc.children(of: loc.parent)
        return loc.index + 1 < sibs.count && sibs[loc.index + 1].clipped && !sibs[loc.index].clipped
    }

    // MARK: - Properties

    /// Whether Opacity, Fill and blend can change (not on a Background or a fully locked layer).
    public static func canChangeBlending(_ l: DocLayer) -> Bool { !l.isBackground && !l.locks.all }

    // MARK: - Merging (rendered into an embedded bitmap, like Photoshop)

    public enum MergeKind: Equatable, Sendable {
        /// ⌘E on one layer: into the layer below.
        case down
        /// ⌘E on a group.
        case group
        /// ⌘E with several layers selected.
        case selected
    }

    public struct MergePlan: Equatable, Sendable {
        public var kind: MergeKind
        /// Top-level members of the merge, bottom → top.
        public var members: [UUID]
        /// The layer whose place, name and Opacity/blend the result takes (nil = baked to 100% Normal).
        public var base: UUID?
        public var name: String
        public var label: String {
            switch kind {
            case .down: "Merge Down"
            case .group: "Merge Group"
            case .selected: "Merge Layers"
            }
        }
    }

    /// What ⌘E would do with this selection, or nil when Photoshop disables it (the layer below is
    /// hidden, locked, an adjustment or a group; nothing below; only a Background).
    public static func mergePlan(_ ids: [UUID], in doc: PhotonDocument) -> MergePlan? {
        let top = topmost(ids, in: doc)
        if top.count > 1 {
            // Bottom → top in display terms.
            let members = Array(top.reversed())
            guard let topLayer = doc.layer(top[0]) else { return nil }
            return MergePlan(kind: .selected, members: members, base: nil, name: topLayer.name)
        }
        guard let id = top.first, let l = doc.layer(id), let loc = doc.location(of: id) else { return nil }
        if l.isGroup {
            return MergePlan(kind: .group, members: [id], base: id, name: l.name)
        }
        guard loc.index > 0 else { return nil }
        let below = doc.children(of: loc.parent)[loc.index - 1]
        guard below.visible, !below.locks.pixels, !below.locks.all else { return nil }
        switch below.content {
        case .adjustment, .group: return nil
        default: break
        }
        return MergePlan(kind: .down, members: [below.id, id], base: below.id, name: below.name)
    }

    /// Renders `ids` (with their contents) on transparency and embeds the result as a PNG asset.
    static func renderAsset(_ doc: PhotonDocument, ids: Set<UUID>?, over background: RGB? = nil,
                            renderer: DocumentRenderer) throws -> String {
        var img = ids.map { renderer.render(doc, layers: $0, scale: 1) } ?? renderer.render(doc, scale: 1)
        let rect = CGRect(x: 0, y: 0, width: doc.canvas.width, height: doc.canvas.height)
        if let bg = background {
            let colour = doc.canvas.hasPlanes ? CIImage.flat(bg, rect, in: doc.canvas.colorSpace)
                : CIImage(color: CIColor(red: bg.r, green: bg.g, blue: bg.b)).cropped(to: rect)
            img = img.keepingInk(with: colour) { $0.composited(over: $1) }
        }
        img = img.keepingInk { $0.cropped(to: rect) }
        guard let cg = renderer.cgImage(img, format: doc.canvas.pixelFormat) else {
            throw DocumentError.unreadable(renderer.package.directory, "couldn't render the merged layers")
        }
        return try renderer.package.addAsset(image: cg, format: doc.canvas.pixelFormat)
    }

    /// A canvas-sized pixel layer holding an embedded bitmap.
    public static func bitmapLayer(asset: String, name: String, canvas: DocCanvas) -> DocLayer {
        DocLayer(.paint(PaintContent(width: canvas.width, height: canvas.height, transform: .centred(in: canvas),
                                     bitmapAssetID: asset)), name: name)
    }

    /// ⌘E: Merge Down / Merge Group / Merge Layers. Returns the result's id.
    @discardableResult
    public static func merge(_ ids: [UUID], in doc: inout PhotonDocument, renderer: DocumentRenderer) throws -> UUID? {
        guard let plan = mergePlan(ids, in: doc) else { return nil }
        // The base keeps its Opacity and blend on the result instead of baking them in.
        var src = doc
        let base = plan.base.flatMap { doc.layer($0) }
        if let base { src.update(base.id) { $0.opacity = 1; $0.blend = .normal } }
        // pixels past the canvas stay, unless the result is the Background
        let frame = base?.isBackground == true ? doc.canvasRect : LayerBaking.frame(of: plan.members.compactMap { doc.layer($0) }, in: doc)
        let asset = try LayerBaking.asset(src, ids: withDescendants(plan.members, in: doc), frame: frame, renderer: renderer)
        var result = DocLayer(LayerBaking.content(asset, frame), name: plan.name)
        if let base {
            // A pass-through group rendered on its own is a Normal layer.
            result.opacity = base.opacity
            result.blend = isPassThrough(base) ? .normal : base.blend
            result.colorLabel = base.colorLabel
            result.clipped = base.clipped
            if base.isBackground { result.isBackground = true; result.name = base.name }
        }
        // The result takes the place of the topmost member (Merge Layers) or the base.
        let anchor = plan.base ?? plan.members.last!
        doc.insert(result, above: anchor)
        for id in plan.members { doc.remove(id) }
        normalizeClipping(in: &doc)
        doc.pruneLinks()
        return result.id
    }

    static func isPassThrough(_ l: DocLayer) -> Bool {
        if case .group(let g) = l.content { return g.passThrough }
        return false
    }

    /// ⇧⌘E: merges every visible top-level layer into one. Hidden layers stay. A visible
    /// Background takes the result. Returns the result's id.
    @discardableResult
    public static func mergeVisible(in doc: inout PhotonDocument, renderer: DocumentRenderer) throws -> UUID? {
        let visible = doc.layers.filter(\.visible)
        guard visible.count > 1 else { return nil }
        let asset = try renderAsset(doc, ids: withDescendants(visible.map(\.id), in: doc), renderer: renderer)
        let bg = visible.first { $0.isBackground }
        var result = bitmapLayer(asset: asset, name: bg?.name ?? visible.last!.name, canvas: doc.canvas)
        if bg != nil { result.isBackground = true }
        let at = doc.layers.firstIndex { $0.visible } ?? 0
        doc.layers.removeAll { $0.visible }
        doc.layers.insert(result, at: min(at, doc.layers.count))
        normalizeClipping(in: &doc)
        doc.pruneLinks()
        return result.id
    }

    /// ⌥⇧⌘E: everything visible, rendered into a new layer above the active one.
    @discardableResult
    public static func stampVisible(active: UUID?, in doc: inout PhotonDocument, renderer: DocumentRenderer) throws -> UUID {
        let asset = try renderAsset(doc, ids: nil, renderer: renderer)
        let layer = bitmapLayer(asset: asset, name: doc.nextLayerName(), canvas: doc.canvas)
        if let a = active, doc.layer(a) != nil { doc.insert(layer, above: a) } else { doc.layers.append(layer) }
        return layer.id
    }

    /// Layer ▸ Flatten Image: one Background, transparency filled with white, hidden layers discarded.
    @discardableResult
    public static func flatten(in doc: inout PhotonDocument, renderer: DocumentRenderer) throws -> UUID {
        let asset = try renderAsset(doc, ids: nil, over: .white, renderer: renderer)
        var bg = bitmapLayer(asset: asset, name: "Background", canvas: doc.canvas)
        bg.isBackground = true
        doc.layers = [bg]
        return bg.id
    }

    // MARK: - Setting properties by key (harness, photon-cli `doc set`)

    public enum SetError: Error, LocalizedError, Equatable {
        case unknownKey(String)
        case badValue(String, String)
        public var errorDescription: String? {
            switch self {
            case .unknownKey(let k): "Unknown layer property “\(k)” (opacity, fill, blend, visible, name, clipped, locked)."
            case .badValue(let k, let v): "“\(v)” isn't a valid \(k)."
            }
        }
    }

    /// `key=value` on one layer: opacity/fill (0–100 or 0–1), blend (rawValue, label, or
    /// passThrough on groups), visible, name, clipped, locked/lock-all.
    public static func set(_ key: String, _ value: String, on layer: inout DocLayer) throws {
        let v = value.trimmingCharacters(in: .whitespaces)
        func bool() throws -> Bool {
            switch v.lowercased() {
            case "1", "true", "yes", "on": return true
            case "0", "false", "no", "off": return false
            default: throw SetError.badValue(key, v)
            }
        }
        func percent() throws -> Double {
            guard let d = Double(v.replacingOccurrences(of: "%", with: "")) else { throw SetError.badValue(key, v) }
            return min(max(d > 1 || v.contains("%") ? d / 100 : d, 0), 1)
        }
        switch key.lowercased() {
        case "opacity": layer.opacity = try percent()
        case "fill": layer.fill = try percent()
        case "blend":
            let norm = v.lowercased().replacingOccurrences(of: " ", with: "")
            if norm == "passthrough" {
                guard case .group(var g) = layer.content else { throw SetError.badValue(key, v) }
                g.passThrough = true; layer.content = .group(g)
            } else if let b = BlendMode.parse(v) {
                layer.blend = b
                if case .group(var g) = layer.content { g.passThrough = false; layer.content = .group(g) }
            } else { throw SetError.badValue(key, v) }
        case "visible": layer.visible = try bool()
        case "name": layer.name = v
        case "clipped": layer.clipped = try bool()
        case "locked", "lockall", "lock": layer.locks.all = try bool()
        case "colorlabel", "color":
            guard let c = LayerColorLabel(rawValue: v.lowercased()) else { throw SetError.badValue(key, v) }
            layer.colorLabel = c
        default: throw SetError.unknownKey(key)
        }
    }
}
