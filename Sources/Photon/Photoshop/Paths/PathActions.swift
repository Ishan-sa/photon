import AppKit
import PhotonCore

// Owner: paths agent. What paths do: vector masks (Layer ▸ Vector Mask), the Paths panel's
// commands (save, rename, delete, selection, fill, stroke, Make Work Path).

extension DocumentModel {

    // MARK: Vector masks

    /// Layer ▸ Vector Mask ▸ Reveal All / Hide All. Reveal All is an empty path shown inverted
    /// (an empty path hides everything). The new mask is targeted, so the Pen draws into it.
    func addVectorMask(revealAll: Bool) {
        guard let l = activeLayer else { return }
        if l.vectorMask == nil {
            change(label: "Add Vector Mask") { d in
                Self.makeMaskable(&d, l.id)
                var vm = VectorMask(path: VectorPath())
                vm.invert = revealAll
                d.update(l.id) { $0.vectorMask = vm }
            }
        }
        targetsVectorMask = true
    }

    /// Layer ▸ Vector Mask ▸ Current Path: the Paths panel's path (or the selected components of
    /// it) becomes the active layer's vector mask, in the layer's own space.
    func vectorMaskFromCurrentPath() {
        guard let l = activeLayer else { return }
        guard let path = currentPath(), !path.isEmpty else {
            DocumentSession.shared.alert = "Draw or select a path first (Pen tool, or the Paths panel)."
            return
        }
        change(label: "Add Vector Mask") { d in
            Self.makeMaskable(&d, l.id)
            guard let layer = d.layer(l.id) else { return }
            var vm = PathEditing.vectorMask(canvasPath: path, for: layer, in: d)
            vm.invert = false
            d.update(l.id) { $0.vectorMask = vm }
        }
        targetsVectorMask = true
    }

    func deleteVectorMask() {
        guard let l = activeLayer, l.vectorMask != nil else { return }
        change(label: "Delete Vector Mask") { d in d.update(l.id) { $0.vectorMask = nil } }
        targetsVectorMask = false
    }

    /// ⇧-click on the vector mask thumbnail / Layer ▸ Vector Mask ▸ Disable.
    func toggleVectorMaskEnabled() {
        guard let l = activeLayer, let vm = l.vectorMask else { return }
        change(label: vm.enabled ? "Disable Vector Mask" : "Enable Vector Mask") { d in
            d.update(l.id) { $0.vectorMask?.enabled.toggle() }
        }
    }

    /// Rasterize ▸ Vector Mask (merge into the layer mask).
    func rasterizeVectorMask() {
        guard let l = activeLayer, l.vectorMask != nil else { return }
        do {
            let lm = try PathEditing.rasterizedVectorMask(l, in: document, package: package)
            change(label: "Rasterize Vector Mask") { d in d.update(l.id) { $0.mask = lm; $0.vectorMask = nil } }
            targetsVectorMask = false
            targetsMask = true
        } catch {
            DocumentSession.shared.alert = "Couldn't rasterize the vector mask: \(error.localizedDescription)"
        }
    }

    // MARK: The current path

    /// What the Paths panel commands act on: the targeted path, or only its selected components
    /// (Path Selection), as in Photoshop. Nil when no path is selected in the panel.
    func currentPath() -> VectorPath? {
        let st = pathState
        if st.deselected, pathTarget == .work { return nil }
        guard var p = Self.path(pathTarget, in: document), !p.isEmpty else { return nil }
        st.validate(p)
        let subs = st.selectedSubpaths
        if !subs.isEmpty { p.subpaths = p.subpaths.indices.filter(subs.contains).map { p.subpaths[$0] } }
        return p
    }

    var hasCurrentPath: Bool { currentPath() != nil }

    // MARK: Paths panel

    /// Photoshop's next free "Path N".
    var nextPathName: String {
        let names = Set(document.paths.map(\.name))
        var n = 1
        while names.contains("Path \(n)") { n += 1 }
        return "Path \(n)"
    }

    /// Selects a row: a path to edit, or nil to deselect (the outline goes; the Pen starts afresh).
    func selectPath(_ t: PathTarget?) {
        let st = pathState
        st.clearSelection(); st.drawing = nil; st.preview = nil
        // shapes agent: picking another row stops the active shape layer's path being the target
        if case .shape? = t { shapeState.pathDeselected = nil } else { shapeState.pathDeselected = activeLayerID }
        switch t {
        case nil:
            st.deselected = true
            st.vectorMaskTargeted = false
        case .work?:
            activePathID = nil; st.vectorMaskTargeted = false; st.deselected = false
        case .saved(let id)?:
            activePathID = id; st.vectorMaskTargeted = false; st.deselected = false
        case .vectorMask(let id)?:
            if activeLayerID != id { activeLayerID = id }
            st.vectorMaskTargeted = true; st.deselected = false
        case .shape(let id)?:
            if activeLayerID != id { activeLayerID = id }
            st.vectorMaskTargeted = false; st.deselected = false
        }
    }

    /// Save Path: the Work Path becomes a saved path (and the panel's selection).
    func saveWorkPath(name: String) {
        guard let w = document.workPath, !w.isEmpty else { return }
        let np = NamedPath(name: name.isEmpty ? nextPathName : name, path: w)
        change(label: "Save Path") { d in
            d.paths.append(np)
            d.workPath = nil
        }
        selectPath(.saved(np.id))
    }

    /// New Path: an empty saved path, selected so the Pen draws into it.
    func newPath() {
        let np = NamedPath(name: nextPathName, path: VectorPath())
        change(label: "New Path") { $0.paths.append(np) }
        selectPath(.saved(np.id))
    }

    func duplicatePath(_ id: UUID) {
        guard let p = document.paths.first(where: { $0.id == id }) else { return }
        let base = "\(p.name) copy"
        var name = base, n = 2
        while document.paths.contains(where: { $0.name == name }) { name = "\(base) \(n)"; n += 1 }
        let np = NamedPath(name: name, path: p.path)
        change(label: "Duplicate Path") { d in
            let i = (d.paths.firstIndex { $0.id == id } ?? d.paths.count - 1) + 1
            d.paths.insert(np, at: i)
        }
        selectPath(.saved(np.id))
    }

    func renamePath(_ id: UUID, to name: String) {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { return }
        change(label: "Rename Path") { d in
            if let i = d.paths.firstIndex(where: { $0.id == id }) { d.paths[i].name = n }
        }
    }

    /// Deletes a saved path (nil = the Work Path).
    func deletePath(_ id: UUID?) {
        change(label: "Delete Path") { d in
            if let id { d.paths.removeAll { $0.id == id } } else { d.workPath = nil }
        }
        if id == nil || id == activePathID { activePathID = nil; pathState.deselected = id != nil }
        pathState.clearSelection(); pathState.drawing = nil
    }

    /// Deletes whatever row is selected (a vector mask goes too, as in Photoshop's panel).
    func deleteTargetPath() {
        switch pathTarget {
        case .work: deletePath(nil)
        case .saved(let id): deletePath(id)
        case .vectorMask: deleteVectorMask()
        case .shape: NSSound.beep()                           // the shape layer keeps its path
        }
    }

    /// Load path as a selection (⌘-click a row; Enter with a path tool in Photoshop).
    func selectionFromPath(op: SelectionOp) {
        guard let p = currentPath() else { return }
        setSelection(PathEditing.selectionMask(p, canvas: canvasSize), op: op, label: "Make Selection")
    }

    /// Make Work Path from the selection (tolerance in px, Photoshop's default 2).
    func workPathFromSelection(tolerance: CGFloat = 2) {
        guard let sel = selection else {
            DocumentSession.shared.alert = "Make a selection first."
            return
        }
        let pkg = package
        let path = PathEditing.path(fromSelection: sel, canvas: canvasSize, tolerance: tolerance, rasters: { pkg.maskImage($0) })
        guard !path.isEmpty else { return }
        change(label: "Make Work Path") { $0.workPath = path }
        selectPath(.work)
    }

    /// The paint layer Fill/Stroke Path paint onto: the active one, or a new one above it.
    private func paintTarget(_ d: inout PhotonDocument) -> UUID? {
        if let l = activeLayer, case .paint = l.content, l.locks.canPaint, l.visible { return l.id }
        return DocumentLayerOps.insertNew(DocumentLayerOps.makePixelLayer(in: d), active: activeLayerID, in: &d)
    }

    /// Fill path with the foreground colour, onto a paint layer.
    func fillPath(color: RGB, opacity: Double = 1) {
        guard let path = currentPath() else { return }
        var target: UUID?
        change(label: "Fill Path") { d in
            guard let id = paintTarget(&d), let l = d.layer(id) else { return }
            target = id
            let area = PathEditing.fillArea(path, layer: l, in: d)
            d.update(id) { x in
                guard case .paint(var p) = x.content else { return }
                p.items.append(.fill(PaintFill(color: color, area: area, opacity: opacity)))
                x.content = .paint(p)
            }
        }
        if let target { selectedLayerIDs = [target]; targetsMask = false }
    }

    /// Stroke path with the brush (the session's size, hardness, opacity and flow), onto a paint layer.
    func strokePath(color: RGB, size: Double, hardness: Double, opacity: Double, flow: Double) {
        guard let path = currentPath() else { return }
        let lines = PathEditing.strokePoints(path, spacing: CGFloat(max(1, size * 0.08)))
        guard !lines.isEmpty else { return }
        var target: UUID?
        change(label: "Stroke Path") { d in
            guard let id = paintTarget(&d), let l = d.layer(id) else { return }
            target = id
            let sp = DocumentMaskSpace(layer: l, in: d, linked: true)
            d.update(id) { x in
                guard case .paint(var p) = x.content else { return }
                for pts in lines {
                    p.items.append(.stroke(PaintStroke(stroke: sp.stroke(pts, diameter: size, hardness: hardness, flow: flow, opacity: opacity), color: color)))
                }
                x.content = .paint(p)
            }
        }
        if let target { selectedLayerIDs = [target]; targetsMask = false }
    }

    /// Stroke Path with the session's brush and foreground colour.
    func strokePath(session: DocumentSession) {
        strokePath(color: session.foreground, size: session.brushSize, hardness: session.brushHardness / 100,
                   opacity: session.brushOpacity / 100, flow: session.brushFlow / 100)
    }
}
