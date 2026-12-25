import AppKit
import PhotonCore

// Window ▸ Arrange: a document's windows. Each has a tab and a view of its own (zoom, place, turn). The one a
// document was last worked in lends its view to the document itself (`DocumentModel.zoom`…), where the tools
// and panels find it; the others keep theirs here.

/// How a window shows the canvas.
struct DocViewState: Equatable {
    /// nil = fit on screen; 1 = 100%.
    var zoom: CGFloat?
    var pan = CGSize.zero
    var rotation: CGFloat = 0
    var flipped = false
    var pattern = false

    @MainActor func scale(_ canvas: CGSize, in view: CGSize) -> CGFloat {
        zoom.map { $0 / PSView.backing } ?? ViewTransform.fitScale(canvas, in: view, rotation: rotation)
    }
    @MainActor func mapping(_ canvas: CGSize, in view: CGSize) -> CanvasMapping {
        let s = scale(canvas, in: view), lim = ViewTransform.panLimit(canvas, in: view, scale: s, rotation: rotation)
        return CanvasMapping(scale: s, center: CGPoint(x: view.width / 2 + min(lim.width, max(-lim.width, pan.width)), y: view.height / 2 + min(lim.height, max(-lim.height, pan.height))),
                             rotation: rotation, canvasSize: canvas, flipped: flipped)
    }
    /// Puts the canvas point `p` at the view point `at` (its middle), where the canvas allows it.
    @MainActor mutating func put(_ p: CGPoint, at: CGPoint? = nil, _ canvas: CGSize, in view: CGSize) {
        let s = scale(canvas, in: view), a = at ?? CGPoint(x: view.width / 2, y: view.height / 2)
        let q = CanvasMapping.turned(CGPoint(x: (p.x - canvas.width / 2) * s, y: (p.y - canvas.height / 2) * s), rotation, flipped)
        let lim = ViewTransform.panLimit(canvas, in: view, scale: s, rotation: rotation)
        pan = CGSize(width: min(lim.width, max(-lim.width, a.x - view.width / 2 - q.x)), height: min(lim.height, max(-lim.height, a.y - view.height / 2 - q.y)))
    }
}

extension DocumentModel {
    var viewState: DocViewState {
        get { DocViewState(zoom: zoom, pan: pan, rotation: viewRotation, flipped: viewFlipped, pattern: patternPreview) }
        set {
            if zoom != newValue.zoom { zoom = newValue.zoom }
            if pan != newValue.pan { pan = newValue.pan }
            if viewRotation != newValue.rotation { viewRotation = newValue.rotation }
            if viewFlipped != newValue.flipped { viewFlipped = newValue.flipped }
            if patternPreview != newValue.pattern { patternPreview = newValue.pattern }
        }
    }
}

/// One window of a document.
@MainActor @Observable final class DocView: Identifiable {
    let id = UUID()
    let doc: DocumentModel
    /// "Listing:2"
    let number: Int
    /// Its view and size while another window of the document has the document's.
    fileprivate(set) var saved = DocViewState()
    fileprivate var savedSize = CGSize.zero

    init(_ doc: DocumentModel, number: Int) { self.doc = doc; self.number = number }

    /// The document's own view is this window's.
    var leads: Bool { doc.shownViewID == id }
    var state: DocViewState {
        get { leads ? doc.viewState : saved }
        set { if leads { doc.viewState = newValue } else if saved != newValue { saved = newValue } }
    }
    var size: CGSize {
        let s = leads ? doc.viewSize : savedSize
        return s.width > 0 ? s : PSView.lastViewSize
    }
    func laidOut(_ s: CGSize) {
        if leads {
            if doc.viewSize != s { doc.viewSize = s }
            let k = doc.mapping(view: s).scale
            if doc.viewScale != k { doc.viewScale = k }
        } else if savedSize != s { savedSize = s }
    }

    func mapping(in view: CGSize) -> CanvasMapping { leads ? doc.mapping(view: view) : saved.mapping(doc.canvasSize, in: view) }
    var effectiveZoom: CGFloat { state.scale(doc.canvasSize, in: size) * PSView.backing }
    var zoomLabel: String { DocumentModel.zoomLabel(effectiveZoom) }
    /// The canvas point in the middle of the window.
    var centre: CGPoint { mapping(in: size).toCanvas(CGPoint(x: size.width / 2, y: size.height / 2)) }

    func panBy(_ dx: CGFloat, _ dy: CGFloat) {
        if leads { doc.panBy(dx, dy); return }
        let m = mapping(in: size)
        state.put(CGPoint(x: doc.canvasSize.width / 2, y: doc.canvasSize.height / 2), at: CGPoint(x: m.center.x + dx, y: m.center.y + dy), doc.canvasSize, in: size)
    }
    /// The canvas point at `anchor` (the middle) stays there.
    func setZoom(_ z: CGFloat, anchor: CGPoint? = nil) {
        if leads { doc.setZoom(z, anchor: anchor); return }
        let a = anchor ?? CGPoint(x: size.width / 2, y: size.height / 2), p = mapping(in: size).toCanvas(a)
        let fit = ViewTransform.fitScale(doc.canvasSize, in: size, rotation: saved.rotation) * PSView.backing
        var s = saved
        s.zoom = min(DocumentModel.maxZoom, max(min(fit, 1) / 4, z))
        s.put(p, at: a, doc.canvasSize, in: size)
        saved = s
    }
}

extension DocumentSession {
    var activeView: DocView? {
        guard let d = active else { return nil }
        return views.first { $0.id == activeViewID && $0.doc === d } ?? views.first { $0.doc === d && $0.leads }
    }
    func view(_ id: UUID?) -> DocView? { views.first { $0.id == id } }
    func views(of doc: DocumentModel) -> [DocView] { views.filter { $0.doc === doc } }
    func title(_ v: DocView) -> String { views(of: v.doc).count > 1 ? "\(v.doc.title):\(v.number)" : v.doc.title }

    /// After a document opened or closed.
    func syncViews() {
        for v in views where !documents.contains(where: { $0 === v.doc }) { drop(v) }
        for d in documents where !views.contains(where: { $0.doc === d }) { open(DocView(d, number: 1)) }
    }
    private func open(_ v: DocView) {
        let beside = activeView?.id
        if v.doc.shownViewID == nil { v.doc.shownViewID = v.id }
        views.append(v)
        windows.add(v.id, beside: beside)
    }
    private func drop(_ v: DocView) {
        views.removeAll { $0 === v }
        windows.remove(v.id)
        if v.leads { v.doc.shownViewID = nil }
    }

    func activate(_ v: DocView) {
        lead(v)
        activeViewID = v.id
        if activeID != v.doc.id { activeID = v.doc.id }
        windows.show(v.id)
        DocFloats.shared.front(windows.group(of: v.id))
    }
    /// Gives the document this window's view, and the window that had it its own back.
    private func lead(_ v: DocView) {
        guard !v.leads else { return }
        if let old = views.first(where: { $0.doc === v.doc && $0.leads }) { old.saved = v.doc.viewState; old.savedSize = v.doc.viewSize }
        v.doc.viewState = v.saved
        if v.savedSize.width > 0 { v.doc.viewSize = v.savedSize }
        v.doc.shownViewID = v.id
    }

    /// Window ▸ Arrange ▸ New Window for…: another view of the document in front.
    func newWindow() {
        guard let old = activeView else { return }
        let v = DocView(old.doc, number: (views(of: old.doc).map(\.number).max() ?? 0) + 1)
        v.saved = old.state
        open(v)
        activate(v)
    }

    /// Closes a tab; the document itself (asking first) when it's the last one it has.
    @discardableResult func close(_ v: DocView) -> Bool {
        guard views(of: v.doc).count > 1 else { return close(v.doc) }
        let was = activeView === v, pane = windows.pane(of: v.id)?.id
        drop(v)
        let rest = views(of: v.doc)
        if v.doc.shownViewID == nil, let r = rest.first { v.doc.viewState = r.saved; if r.savedSize.width > 0 { v.doc.viewSize = r.savedSize }; v.doc.shownViewID = r.id }
        // the tab that took its place; else another window of the document
        if was, let next = view(windows.front(of: pane)) ?? rest.first { activate(next) }
        return true
    }
    func closeOthers(_ v: DocView) {
        for d in documents where d !== v.doc { guard close(d) else { return } }
        for o in views(of: v.doc) where o !== v { close(o) }
        activate(v)
    }

    // MARK: Arrange

    /// Tile, with windows floating, lays those out; every other layout brings them back into the main window.
    func arrange(_ a: DocPanes.Arrangement) {
        if a == .tile, !windows.floating.isEmpty { DocFloats.shared.place(cascade: false); return }
        windows.arrange(a, active: activeView?.id)
    }
    /// Float in Window, at a point on the screen when it was dragged there.
    func float(_ v: DocView, at p: CGPoint? = nil) {
        guard let g = windows.float(v.id) else { return }
        DocFloats.shared.sync()
        if let p { DocFloats.shared.move(g, under: p) }
        activate(v)
    }
    func floatAll() {
        let a = activeView
        windows.floatAll()
        DocFloats.shared.sync()
        DocFloats.shared.place(cascade: true)
        if let a { activate(a) }
    }

    enum Match { case zoom, location, rotation, all }
    /// Match Zoom, Location, Rotation, All: every other window as the one in front.
    func match(_ m: Match) {
        guard let a = activeView else { return }
        let z = a.effectiveZoom, c = a.centre, r = a.state.rotation, from = a.doc.canvasSize
        for v in views where v !== a {
            let canvas = v.doc.canvasSize, old = v.centre
            var s = v.state
            if m == .rotation || m == .all { s.rotation = r }
            if m == .zoom || m == .all { s.zoom = z }
            // the same place on a picture of another size is the same part of the way across it
            let p = m == .location || m == .all ? CGPoint(x: c.x / max(from.width, 1) * canvas.width, y: c.y / max(from.height, 1) * canvas.height) : old
            s.put(p, canvas, in: v.size)
            v.state = s
        }
    }

    /// Scroll All Windows and Zoom All Windows (or ⇧ held): the other windows on screen do what the one in front did.
    func carryView(from old: DocViewState, area: CGSize, anchor: CGPoint? = nil) {
        guard let a = activeView, windows.shown.count > 1 else { return }
        let canvas = a.doc.canvasSize, was = old.mapping(canvas, in: area), now = a.mapping(in: area), k = now.scale / max(was.scale, 1e-9)
        for v in views where v !== a && windows.shown.contains(v.id) {
            if abs(k - 1) > 1e-6 {
                let at = anchor.map { CGPoint(x: $0.x / max(area.width, 1) * v.size.width, y: $0.y / max(area.height, 1) * v.size.height) }
                v.setZoom(v.effectiveZoom * k, anchor: at)
            } else { v.panBy(now.center.x - was.center.x, now.center.y - was.center.y) }
        }
    }
}
