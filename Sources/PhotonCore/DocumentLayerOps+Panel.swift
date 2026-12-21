import Foundation

// Photoshop's smaller Layers-panel gestures as pure operations (owner: layers agent):
// ⌘-click New Layer (the layer goes below), ⌥-drag a row (a copy lands there), ⌥/⌘-click a
// group's triangle (nested / every group), dragging down the eye column, and the question the
// Trash button asks. The app wraps each in a History step; photon-cli shares the document ones.
extension DocumentLayerOps {

    // MARK: - New layer below (⌘-click New Layer)

    /// Where a new layer goes when it goes *below* the active one: just under it in its own list
    /// (a group active: under the group, outside it). Nothing goes under a Background, so there it
    /// lands above it, as in Photoshop. No active layer: the top of the document.
    public static func insertionPointBelow(active: UUID?, in doc: PhotonDocument) -> (parent: UUID?, index: Int) {
        guard let active, let loc = doc.location(of: active) else { return (nil, doc.layers.count) }
        return (loc.parent, max(loc.index, floor(doc, parent: loc.parent)))
    }

    /// Inserts `layer` below the active layer (`insertionPointBelow`). Under a clipped layer it
    /// lands inside that clipping set, so it is clipped too (Photoshop). Returns its id.
    @discardableResult
    public static func insertNewBelow(_ layer: DocLayer, active: UUID?, in doc: inout PhotonDocument) -> UUID {
        let p = insertionPointBelow(active: active, in: doc)
        var sibs = doc.children(of: p.parent)
        let at = min(max(p.index, floor(doc, parent: p.parent)), sibs.count)
        var l = layer
        if at < sibs.count, sibs[at].clipped, !l.isBackground { l.clipped = true }
        sibs.insert(l, at: at)
        doc.setChildren(of: p.parent, sibs)
        if let g = p.parent { doc.update(g) { g in if case .group(var c) = g.content { c.collapsed = false; g.content = .group(c) } } }
        normalizeClipping(in: &doc)
        return l.id
    }

    // MARK: - Duplicate to a place (⌥-drag a row)

    /// ⌥-drag in the Layers panel: copies of the layers (groups with their contents) dropped into
    /// `parent` (nil = top level) at `index` (bottom to top), in their stacking order; the
    /// originals stay. Copies are named "<name> copy" as ⌘J names them, and a Background's copy is
    /// an ordinary layer. Nothing lands under a Background; a drop into one of the copied groups,
    /// or of an artboard into a group, is refused. Returns the copies' ids, bottom to top (empty if nothing was copied).
    @discardableResult
    public static func duplicate(_ ids: [UUID], into parent: UUID?, at index: Int, in doc: inout PhotonDocument) -> [UUID] {
        let top = topmost(ids, in: doc)
        guard !top.isEmpty else { return [] }
        if let parent {
            guard doc.layer(parent)?.isGroup == true else { return [] }
            if top.contains(where: { isInside(parent, $0, in: doc) || doc.layer($0)?.isArtboard == true }) { return [] }
        }
        let at = min(max(index, floor(doc, parent: parent)), doc.children(of: parent).count)
        var out: [UUID] = []
        for (k, id) in top.reversed().enumerated() {          // bottom → top
            guard let l = doc.layer(id) else { continue }
            var c = freshCopy(l)
            c.name = copyName(l.name, in: doc)
            if c.isBackground { c.isBackground = false; c.locks = LayerLocks() }
            var sibs = doc.children(of: parent)
            sibs.insert(c, at: min(at + k, sibs.count))
            doc.setChildren(of: parent, sibs)
            out.append(c.id)
        }
        if let p = parent {
            doc.update(p) { l in if case .group(var c) = l.content { c.collapsed = false; l.content = .group(c) } }
        }
        clipMoved(out, in: &doc)
        return out
    }

    // MARK: - Folding groups (⌥-click / ⌘-click the triangle)

    /// Folds or opens group `id`; with `nested`, every group inside it too (⌥-click on the
    /// triangle). Returns false if nothing changed.
    @discardableResult
    public static func setCollapsed(_ id: UUID, _ collapsed: Bool, nested: Bool, in doc: inout PhotonDocument) -> Bool {
        guard let g = doc.layer(id), g.isGroup else { return false }
        let ids = nested ? withDescendants([id], in: doc).filter { doc.layer($0)?.isGroup == true } : [id]
        return setCollapsed(Set(ids), collapsed, in: &doc)
    }

    /// Folds or opens every group in the document (⌘-click on a triangle).
    @discardableResult
    public static func setAllCollapsed(_ collapsed: Bool, in doc: inout PhotonDocument) -> Bool {
        setCollapsed(Set(doc.allLayers.filter(\.isGroup).map(\.id)), collapsed, in: &doc)
    }

    private static func setCollapsed(_ ids: Set<UUID>, _ collapsed: Bool, in doc: inout PhotonDocument) -> Bool {
        let before = doc
        for id in ids {
            doc.update(id) { l in if case .group(var c) = l.content { c.collapsed = collapsed; l.content = .group(c) } }
        }
        return doc != before
    }

    // MARK: - Visibility of several layers (the eye stroke)

    /// Shows or hides every layer in `ids`. Returns the ones that changed.
    @discardableResult
    public static func setVisible(_ ids: [UUID], _ visible: Bool, in doc: inout PhotonDocument) -> [UUID] {
        var changed: [UUID] = []
        for id in ids where doc.layer(id).map({ $0.visible != visible }) == true {
            doc.update(id) { $0.visible = visible }
            changed.append(id)
        }
        return changed
    }
}

/// Dragging down (or up) the Layers panel's eye column, as in Photoshop: the first eye pressed
/// sets the state — a shown layer becomes hidden, a hidden one shown — and every row the pointer
/// passes takes that same state. Rows skipped by a fast drag count as passed.
public struct LayerEyeStroke: Equatable, Sendable {
    /// The state every passed row takes.
    public let visible: Bool
    /// Rows passed so far, in the order they were reached (the first one included).
    public private(set) var passed: [UUID]
    private var last: Int

    /// Starts on row `index` of `rows` (the panel's rows, top to bottom); `wasVisible` is that
    /// layer's state before the press.
    public init?(rows: [UUID], at index: Int, wasVisible: Bool) {
        guard rows.indices.contains(index) else { return nil }
        visible = !wasVisible
        passed = [rows[index]]
        last = index
    }

    /// The pointer is over row `index` now. Returns the rows reached for the first time (every
    /// row between the last one and this one, in order).
    public mutating func move(to index: Int, rows: [UUID]) -> [UUID] {
        guard rows.indices.contains(index), index != last else { return [] }
        let step = index > last ? 1 : -1
        var new: [UUID] = []
        for i in stride(from: last + step, through: index, by: step) where !passed.contains(rows[i]) {
            passed.append(rows[i])
            new.append(rows[i])
        }
        last = index
        return new
    }
}

/// The question Photoshop asks when the Layers panel's Trash button is clicked. ⌥-click, dragging
/// layers onto the Trash and the Delete key delete without asking.
public enum LayerDeletePrompt: Equatable, Sendable {
    /// "Delete the layer “X”?" (Yes / No, with Don't show again).
    case layer(String)
    /// Several layers selected: "Delete the selected layers?" (Yes / No, with Don't show again).
    case layers
    /// A group with layers in it: "Delete the group “X” and its contents?" (Group and Contents /
    /// Group Only / Cancel). Asked even when the layer question was turned off.
    case group(String)

    /// The question for a Trash click on `ids`, or nil to delete straight away: ⌥ held, nothing
    /// deletable, or the layer question turned off with Don't show again (`suppressed`).
    public static func forTrash(_ ids: [UUID], in doc: PhotonDocument, option: Bool, suppressed: Bool) -> LayerDeletePrompt? {
        guard !option, DocumentLayerOps.canDelete(ids, in: doc) else { return nil }
        let top = DocumentLayerOps.topmost(ids, in: doc)
        if top.count == 1, let l = doc.layer(top[0]), l.isGroup, !l.children.isEmpty { return .group(l.name) }
        if suppressed { return nil }
        if top.count == 1, let l = doc.layer(top[0]) { return .layer(l.name) }
        return .layers
    }

    public var message: String {
        switch self {
        case .layer(let n): "Delete the layer “\(n)”?"
        case .layers: "Delete the selected layers?"
        case .group(let n): "Delete the group “\(n)” and its contents?"
        }
    }

    /// The layer questions have Don't show again; the group one doesn't.
    public var canSuppress: Bool { if case .group = self { false } else { true } }

    /// UserDefaults key for Don't show again.
    public static let suppressKey = "ps.layers.deleteWithoutAsking"
}
