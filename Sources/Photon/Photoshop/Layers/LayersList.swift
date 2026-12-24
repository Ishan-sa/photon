import AppKit
import PhotonCore
import SwiftUI

/// One line of the Layers panel.
struct LayerRowItem: Identifiable {
    var layer: DocLayer
    var depth: Int
    var parent: UUID?
    /// Index among its siblings, bottom to top.
    var index: Int
    var siblings: Int
    var isClipBase: Bool
    var id: UUID { layer.id }
}

/// Where a dragged layer would land.
enum LayerDropTarget: Equatable {
    /// Between rows: into `parent` at `index` (bottom to top); the line is drawn at `y`, indented by `depth`.
    case between(parent: UUID?, index: Int, y: CGFloat, depth: Int)
    /// Onto a group row: inside it, at the top.
    case into(UUID)
}

private struct RowFramesKey: PreferenceKey {
    static let defaultValue: [UUID: CGRect] = [:]
    static func reduce(value: inout [UUID: CGRect], nextValue: () -> [UUID: CGRect]) { value.merge(nextValue()) { $1 } }
}

/// The Layers panel for one document: top bar (filter, blend, Opacity, locks, Fill), the rows,
/// and the bottom bar.
struct LayersPanelBody: View {
    @Bindable var doc: DocumentModel
    @Bindable var session: DocumentSession

    @State private var editingID: UUID?
    @State private var dragging: [UUID] = []
    @State private var dragY: CGFloat?
    @State private var drop: LayerDropTarget?
    @State private var frames: [UUID: CGRect] = [:]
    @State private var maskDrag: MaskDrag?
    @State private var filters: Set<LayerKindFilter> = []
    @State private var showFilters = false
    /// ⌥ held during a row drag: the drop duplicates (Photoshop's ⌥-drag).
    @State private var copyDrag = false
    /// The dragged rows are over the Trash button: the drop deletes them, without asking.
    @State private var overTrash = false
    /// Where the rows' coordinate space sits in the window, and the Trash button (both global).
    @State private var rowsOrigin: CGPoint = .zero
    @State private var trashFrame: CGRect = .null
    /// Dragging down the eye column (nil: not started, or the press was a ⌥-click).
    @State private var eyeStroke: LayerEyeStroke?
    @State private var eyePressed = false
    @FocusState private var focused: Bool

    static let space = "photon.layers.rows"

    var rows: [LayerRowItem] {
        let d = doc.document
        func visibleByFilter(_ l: DocLayer) -> Bool {
            filters.isEmpty || filters.contains { $0.matches(l) } || l.children.contains(where: visibleByFilter)
        }
        func walk(_ ls: [DocLayer], depth: Int, parent: UUID?) -> [LayerRowItem] {
            var out: [LayerRowItem] = []
            for i in ls.indices.reversed() where visibleByFilter(ls[i]) {
                let l = ls[i]
                let base = !l.clipped && i + 1 < ls.count && ls[i + 1].clipped
                out.append(LayerRowItem(layer: l, depth: depth, parent: parent, index: i, siblings: ls.count, isClipBase: base))
                if case .group(let g) = l.content, !g.collapsed || !filters.isEmpty {
                    out += walk(g.children, depth: depth + 1, parent: l.id)
                }
            }
            return out
        }
        return walk(d.layers, depth: 0, parent: nil)
    }

    var body: some View {
        let rows = self.rows
        VStack(alignment: .leading, spacing: 6) {
            topBar
            VStack(spacing: 0) {
                let maskTarget = maskDrag.flatMap { maskDropRow(at: $0, rows: rows) }
                let fxTarget = LayerFXDrag.shared.drag.flatMap { fxDropRow(at: $0, rows: rows) }   // styles agent
                ForEach(Array(rows.enumerated()), id: \.element.id) { k, row in
                    DocLayerRow(doc: doc, row: row, rows: rows.map(\.id), editingID: $editingID,
                             isDragged: dragging.contains(row.id) && dragY != nil,
                             dropInto: drop == .into(row.id),
                             clipBelow: k + 1 < rows.count && Self.isClipLine(row, rows[k + 1]),
                             clipAbove: k > 0 && Self.isClipLine(rows[k - 1], row) ? rows[k - 1].id : nil,
                             maskDropHere: maskTarget == row.id || fxTarget == row.id,
                             onDrag: { p in dragChanged(row, at: p, rows: rows) },
                             onDrop: { dragEnded(rows: rows) },
                             onEyeDrag: { y in eyeDragged(row, y: y, rows: rows) },
                             onEyeEnd: { eyeEnded() },
                             onMaskDrag: { vector, y in maskDrag = MaskDrag(source: row.id, vector: vector, y: y) },
                             onMaskDrop: { copy in maskDropped(copy: copy, rows: rows) },
                             focusPanel: { focused = true })
                        .background(GeometryReader { g in
                            Color.clear.preference(key: RowFramesKey.self, value: [row.id: g.frame(in: .named(Self.space))])
                        })
                    LayerEffectsRows(doc: doc, layer: row.layer, depth: row.depth)   // styles agent: Photoshop's effect rows
                    SmartFilterRows(doc: doc, layer: row.layer, depth: row.depth)    // smart filters agent
                }
                if rows.isEmpty {
                    Text(filters.isEmpty ? "No layers" : "No layers of this kind")
                        .font(.caption).foregroundStyle(.secondary).padding(10)
                }
            }
            .coordinateSpace(name: Self.space)
            .background(GeometryReader { g in
                Color.clear.onAppear { rowsOrigin = g.frame(in: .global).origin }
                    .onChange(of: g.frame(in: .global).origin) { _, o in rowsOrigin = o }
            })
            .onPreferenceChange(RowFramesKey.self) { frames = $0 }
            .onChange(of: LayerFXDrag.shared.serial) { fxDropped(rows: rows) }
            .overlay(alignment: .topLeading) { dropLine }
            .background(Color(white: 0.15))
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(focused ? Color.accentColor.opacity(0.6) : Color(white: 0.24), lineWidth: 1))
            .focusable()
            .focusEffectDisabled()
            .focused($focused)
            .onDeleteCommand { if editingID == nil { doc.deleteSelected() } }
            .onKeyPress(.delete) { guard editingID == nil else { return .ignored }; doc.deleteSelected(); return .handled }
            bottomBar
        }
    }

    // MARK: Top bar

    private var active: DocLayer? { doc.activeLayer }

    @ViewBuilder private var topBar: some View {
        let a = active
        let blendable = a.map(DocumentLayerOps.canChangeBlending) ?? false
        HStack(spacing: 6) {
            Button { showFilters.toggle() } label: {
                HStack(spacing: 3) {
                    Image(systemName: "line.3.horizontal.decrease").font(.system(size: 10))
                    Text("Kind").font(.caption)
                }
                .foregroundStyle(filters.isEmpty ? Color.secondary : Color.accentColor)
            }
            .buttonStyle(.borderless)
            .help("Filter layers by kind")
            if showFilters || !filters.isEmpty {
                ForEach(LayerKindFilter.allCases) { f in
                    Button {
                        if filters.contains(f) { filters.remove(f) } else { filters.insert(f) }
                    } label: {
                        Image(systemName: f.symbol).font(.system(size: 10))
                            .frame(width: 18, height: 16)
                            .foregroundStyle(filters.contains(f) ? Color.white : Color.secondary)
                            .background(filters.contains(f) ? Color(white: 0.32) : .clear, in: RoundedRectangle(cornerRadius: 3))
                    }
                    .buttonStyle(.plain).help(f.help)
                }
            }
            Spacer(minLength: 0)
        }
        HStack(spacing: 8) {
            BlendModePopup(mode: a.map { l in DocumentLayerOps.isPassThroughGroup(l) ? nil : l.blend } ?? .normal,
                           allowsPassThrough: a?.isGroup ?? false, enabled: blendable) { doc.setBlend($0) }
            Spacer(minLength: 0)
            ScrubbyField(label: "Opacity:", value: ((a?.opacity ?? 1) * 100).rounded(), enabled: blendable,
                         begin: { doc.beginGesture(label: "Master Opacity Change") },
                         set: { doc.setOpacity($0 / 100, fill: false) },
                         end: { doc.endGesture() })
        }
        HStack(spacing: 8) {
            LockButtons(locks: a?.locks, isBackground: a?.isBackground ?? false) { kind, on in doc.setLock(kind, on) }
            Spacer(minLength: 0)
            ScrubbyField(label: "Fill:", value: ((a?.fill ?? 1) * 100).rounded(), enabled: blendable && !(a?.isGroup ?? false),
                         begin: { doc.beginGesture(label: "Fill Opacity Change") },
                         set: { doc.setOpacity($0 / 100, fill: true) },
                         end: { doc.endGesture() })
        }
    }

    // MARK: Bottom bar

    private var bottomBar: some View {
        HStack(spacing: 12) {
            Spacer(minLength: 0)
            LinkLayersButton(doc: doc)                                                     // track 3: Link Layers
            LayerStyleFXMenu(doc: doc)
            Button {
                doc.addMaskButton(hide: LayerClick.modifiers.contains(.option))
            } label: { Image(systemName: "circle.square") }
            .disabled(active == nil || (active?.mask != nil && active?.vectorMask != nil))
            .help(active?.mask == nil ? "Add layer mask (⌥-click: hide all; from the selection when there is one)"
                                      : "Add vector mask (⌥-click: hide all)")
            NewFillOrAdjustmentMenu(doc: doc, session: session)
            Button {
                if LayerClick.modifiers.contains(.option) { PSNewGroupDialog.present(doc) } else { doc.newGroup() }
            } label: { Image(systemName: "folder.badge.plus") }
                .help("Create a new group (⌥-click: New Group dialog)")
            Button {
                // Photoshop: ⌥ opens the New Layer dialog, ⌘ puts the layer below the active one.
                let m = LayerClick.modifiers
                if m.contains(.option) { PSNewLayerDialog.present(doc, below: m.contains(.command)) }
                else { doc.newPixelLayer(below: m.contains(.command)) }
            } label: { Image(systemName: "plus.square") }
                .help("Create a new layer\(psKeyHint("layer.newDialog")) · ⌥-click: New Layer dialog · ⌘-click: below the active layer")
            Button { doc.trashButton(option: LayerClick.modifiers.contains(.option)) } label: {
                Image(systemName: "trash")
                    .padding(2)
                    .background(overTrash ? Color.accentColor.opacity(0.45) : .clear, in: RoundedRectangle(cornerRadius: 3))
            }
                .disabled(!doc.canDeleteSelected)
                .background(GeometryReader { g in
                    Color.clear.onAppear { trashFrame = g.frame(in: .global) }
                        .onChange(of: g.frame(in: .global)) { _, f in trashFrame = f }
                })
                .help("Delete layer (asks first; ⌥-click: without asking) · drag layers here to delete them")
        }
        .buttonStyle(.borderless)
        .font(.system(size: 13))
        .disabled(doc.document.canvas.isFlat)                   // one layer, always (SpecialModes.swift)
    }

    // MARK: Drag and drop

    /// The line between `upper` and `lower` (consecutive rows) is between two siblings, so ⌥-click
    /// there can clip `upper` to `lower`.
    static func isClipLine(_ upper: LayerRowItem, _ lower: LayerRowItem) -> Bool {
        lower.parent == upper.parent && lower.index == upper.index - 1
    }

    /// The row a dragged mask thumbnail is over (not its own row).
    private func maskDropRow(at d: MaskDrag, rows: [LayerRowItem]) -> UUID? {
        guard let row = rows.first(where: { frames[$0.id].map { d.y >= $0.minY && d.y < $0.maxY } ?? false }),
              row.id != d.source, !row.layer.isBackground else { return nil }
        return row.id
    }

    private func maskDropped(copy: Bool, rows: [LayerRowItem]) {
        defer { maskDrag = nil }
        guard let d = maskDrag, let target = maskDropRow(at: d, rows: rows) else { return }
        doc.transferMask(from: d.source, to: target, copy: copy, vector: d.vector)
    }

    /// The row a dragged fx icon or effect row is over (not its own layer's).
    private func fxDropRow(at d: LayerFXDrag.Drag, rows: [LayerRowItem]) -> UUID? {
        guard let row = rows.first(where: { frames[$0.id].map { d.y >= $0.minY && d.y < $0.maxY } ?? false }),
              row.id != d.source, doc.canHaveStyles(row.layer) else { return nil }
        return row.id
    }

    private func fxDropped(rows: [LayerRowItem]) {
        guard let (d, copy) = LayerFXDrag.shared.dropped, doc.document.layer(d.source) != nil,
              let target = fxDropRow(at: d, rows: rows) else { return }
        doc.transferStyles(from: d.source, to: target, index: d.index, copy: copy)
    }

    /// A row drag: plain moves the rows, ⌥ held at the drop duplicates them there, over the Trash
    /// deletes them (no question, as in Photoshop). A Background only moves by copy or to the Trash.
    private func dragChanged(_ row: LayerRowItem, at p: CGPoint, rows: [LayerRowItem]) {
        if dragging.isEmpty {
            if !doc.selectedLayerIDs.contains(row.id) { doc.select([row.id]) }
            dragging = DocumentLayerOps.topmost(doc.selectedLayerIDs, in: doc.document)
        }
        dragY = p.y
        copyDrag = LayerClick.modifiers.contains(.option)
        overTrash = trashFrame.insetBy(dx: -4, dy: -4).contains(CGPoint(x: p.x + rowsOrigin.x, y: p.y + rowsOrigin.y))
        drop = overTrash ? nil : target(at: p.y, rows: rows, copy: copyDrag)
        (copyDrag && !overTrash ? NSCursor.dragCopy : NSCursor.arrow).set()
    }

    private func dragEnded(rows: [LayerRowItem]) {
        let copy = LayerClick.modifiers.contains(.option)
        let ids = dragging, y = dragY, trash = overTrash
        dragging = []; dragY = nil; drop = nil; copyDrag = false; overTrash = false
        NSCursor.arrow.set()
        guard !ids.isEmpty else { return }
        if trash {
            guard DocumentLayerOps.canDelete(ids, in: doc.document) else { NSSound.beep(); return }
            doc.select(ids)
            doc.deleteSelected()
            return
        }
        // the ⌥ state at the release decides, as in Photoshop
        dragging = ids
        let t = y.flatMap { target(at: $0, rows: rows, copy: copy) }
        dragging = []
        guard let t, let (parent, index) = place(t) else { return }
        if copy { doc.duplicateLayers(ids, into: parent, at: index) } else { doc.moveLayers(ids, into: parent, at: index) }
    }

    /// The list and index (bottom to top) a drop target stands for.
    private func place(_ t: LayerDropTarget) -> (UUID?, Int)? {
        switch t {
        case .into(let g): (g, doc.document.layer(g)?.children.count ?? 0)
        case .between(let parent, let index, _, _): (parent, index)
        }
    }

    /// The drop under `y`: top/bottom half of a row = above/below it; the middle of a group row = into it.
    /// Only drops that would change something count (`copy`: that a copy can land there).
    private func target(at y: CGFloat, rows: [LayerRowItem], copy: Bool = false) -> LayerDropTarget? {
        guard let first = rows.first, let f0 = frames[first.id] else { return nil }
        let candidate: LayerDropTarget
        if y < f0.minY {
            candidate = .between(parent: first.parent, index: first.index + 1, y: f0.minY, depth: first.depth)
        } else if let row = rows.first(where: { frames[$0.id].map { y >= $0.minY && y < $0.maxY } ?? false }),
                  let f = frames[row.id] {
            let t = (y - f.minY) / max(f.height, 1)
            let expanded: Bool = { if case .group(let g) = row.layer.content { return !g.collapsed } else { return false } }()
            if row.layer.isGroup && t > 0.28 && t < 0.72 {
                candidate = .into(row.id)
            } else if t < 0.5 {
                candidate = .between(parent: row.parent, index: row.index + 1, y: f.minY, depth: row.depth)
            } else if row.layer.isGroup && expanded && !row.layer.children.isEmpty {
                candidate = .between(parent: row.id, index: row.layer.children.count, y: f.maxY, depth: row.depth + 1)
            } else {
                candidate = .between(parent: row.parent, index: row.index, y: f.maxY, depth: row.depth)
            }
        } else if let last = rows.last, let fl = frames[last.id] {
            // Below the last row: the bottom of the top-level list.
            candidate = .between(parent: nil, index: 0, y: fl.maxY, depth: 0)
        } else {
            return nil
        }
        // Only offer drops that would move (or copy) something.
        var trial = doc.document
        guard let (p, i) = place(candidate) else { return nil }
        if copy {
            guard !DocumentLayerOps.duplicate(dragging, into: p, at: i, in: &trial).isEmpty else { return nil }
        } else {
            guard DocumentLayerOps.move(dragging, into: p, at: i, in: &trial) else { return nil }
        }
        return candidate
    }

    // MARK: The eye column

    /// Pressing an eye flips its layer (⌥: shows only that layer); dragging on across other rows'
    /// eyes gives each the same state — one History step for the stroke (Photoshop).
    private func eyeDragged(_ row: LayerRowItem, y: CGFloat, rows: [LayerRowItem]) {
        let ids = rows.map(\.id)
        if !eyePressed {
            eyePressed = true
            if LayerClick.modifiers.contains(.option) { doc.showOnly(row.id); return }
            guard let i = ids.firstIndex(of: row.id),
                  let s = LayerEyeStroke(rows: ids, at: i, wasVisible: row.layer.visible) else { return }
            eyeStroke = s
            doc.beginEyeStroke(s)
            return
        }
        guard var s = eyeStroke,
              let hit = rows.firstIndex(where: { frames[$0.id].map { y >= $0.minY && y < $0.maxY } ?? false }) else { return }
        let new = s.move(to: hit, rows: ids)
        eyeStroke = s
        doc.continueEyeStroke(new, visible: s.visible)
    }

    private func eyeEnded() {
        if let s = eyeStroke { doc.endEyeStroke(s) }
        eyeStroke = nil
        eyePressed = false
    }

    @ViewBuilder private var dropLine: some View {
        if case .between(_, _, let y, let depth) = drop {
            Rectangle()
                .fill(Color.accentColor)
                .frame(height: 2)
                .padding(.leading, 30 + CGFloat(depth) * 16)
                .offset(y: y - 1)
                .allowsHitTesting(false)
        }
    }
}

extension LayerFXDisclosure {
    /// The fx triangle on a layer row: folds or opens that layer's effect rows; ⌥-click does it to
    /// every layer's in the document (Photoshop).
    func click(_ id: UUID, in doc: DocumentModel) {
        guard LayerClick.modifiers.contains(.option) else { toggle(id); return }
        LayerClick.consume()
        let ids = doc.document.allLayers.filter { !$0.styles.isEmpty }.map(\.id)
        if isOpen(id) { collapsed.formUnion(ids) } else { collapsed.subtract(ids) }
    }
}

extension DocumentLayerOps {
    static func isPassThroughGroup(_ l: DocLayer) -> Bool {
        if case .group(let g) = l.content { return g.passThrough }
        return false
    }
}

/// The half-filled circle at the bottom: new fill or adjustment layer.
struct NewFillOrAdjustmentMenu: View {
    @Bindable var doc: DocumentModel
    @Bindable var session: DocumentSession

    var body: some View {
        Menu {
            Button("Solid Color…") { doc.newFillLayer(.solid(session.foreground)) }
            Button("Gradient…") {
                var g = GradientFill()
                g.stops = [GradientStop(0, session.foreground), GradientStop(1, session.background)]
                doc.newFillLayer(.gradient(g))
            }
            Button("Pattern…") { PatternFillDialog.newLayer(in: doc) }                       // patterns agent
            ForEach(Array(DocAdjustmentKinds.groups.enumerated()), id: \.offset) { _, group in
                Divider()
                ForEach(group, id: \.self) { k in
                    Button { doc.newAdjustmentLayer(k) } label: { Label(k.label + "…", systemImage: k.symbol) }
                        .disabled(!doc.has(k))
                }
            }
        } label: { Image(systemName: "circle.lefthalf.filled") }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Create new fill or adjustment layer")
    }
}

/// The adjustment kinds Photoshop mode offers, in Photoshop's order. Retouch layers come from
/// the healing and clone tools; Solid Color is a fill layer here.
enum DocAdjustmentKinds {
    static let groups: [[Adjustment.Kind]] = [
        [.brightnessContrast, .levels, .curves, .exposure],
        [.vibrance, .hueSaturation, .colorBalance, .blackWhite, .photoFilter, .channelMixer, .colorLookup, .selectiveColor],
        [.invert, .posterize, .threshold, .gradientMap],
        [.develop],
    ]
}

// MARK: - A row

/// A mask thumbnail being dragged to another row (move; ⌥ when dropped: copy).
struct MaskDrag: Equatable {
    var source: UUID
    var vector: Bool
    var y: CGFloat
}

struct DocLayerRow: View {
    @Bindable var doc: DocumentModel
    let row: LayerRowItem
    let rows: [UUID]
    @Binding var editingID: UUID?
    let isDragged: Bool
    let dropInto: Bool
    /// The line under this row is between two siblings (⌥-click clips this layer to the one below).
    var clipBelow = false
    /// The line over this row: the layer above's id when ⌥-click there would clip it to this one.
    var clipAbove: UUID?
    /// A dragged mask would land on this row.
    var maskDropHere = false
    let onDrag: (CGPoint) -> Void
    let onDrop: () -> Void
    var onEyeDrag: (CGFloat) -> Void = { _ in }
    var onEyeEnd: () -> Void = {}
    var onMaskDrag: (Bool, CGFloat) -> Void = { _, _ in }
    var onMaskDrop: (Bool) -> Void = { _ in }
    let focusPanel: () -> Void

    @State private var draft = ""
    @FocusState private var nameFocused: Bool

    private var layer: DocLayer { row.layer }
    private var selected: Bool { doc.selectedLayerIDs.contains(layer.id) }
    private var isActive: Bool { doc.activeLayerID == layer.id }
    static let height: CGFloat = 38
    static let selection = Color(red: 0.19, green: 0.36, blue: 0.62)
    /// Height of the ⌥-click zone on each side of the line between two rows.
    static let clipZone: CGFloat = 4

    var body: some View {
        HStack(spacing: 0) {
            eye
            Rectangle().fill(Color(white: 0.1)).frame(width: 1)
            content
        }
        .frame(height: Self.height)
        .background(selected ? Self.selection : Color.clear)
        .overlay(alignment: .bottom) { Rectangle().fill(Color(white: 0.1)).frame(height: 1) }
        .overlay { if dropInto || maskDropHere { RoundedRectangle(cornerRadius: 2).stroke(Color.accentColor, lineWidth: 2).padding(1) } }
        .overlay(alignment: .bottom) { if clipBelow { clipLine(above: layer.id) } }
        .overlay(alignment: .top) { if let up = clipAbove { clipLine(above: up) } }
        .opacity(isDragged ? 0.5 : 1)
        .contextMenu { LayerContextMenu(doc: doc, layerID: layer.id, rename: { startRename() }) }
        .task(id: ThumbKey(id: layer.id, revision: doc.revision)) {
            await LayerThumbnails.of(doc).refresh(layer, in: doc)
        }
    }

    private struct ThumbKey: Equatable { var id: UUID; var revision: Int }

    // The eye column (tinted with the colour label). ⌥-click shows only this layer; dragging down
    // the column shows or hides every row passed (the panel runs the stroke).
    private var eye: some View {
        ZStack {
            (layer.colorLabel.tint ?? .clear).opacity(0.55)
            Image(systemName: layer.visible ? "eye" : "eye.slash")
                .font(.system(size: 11))
                .foregroundStyle(layer.visible ? Color(white: 0.85) : Color(white: 0.4))
                .opacity(layer.visible ? 1 : 0.0001)
        }
        .frame(width: 28)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named(LayersPanelBody.space))
            .onChanged { onEyeDrag($0.location.y) }
            .onEnded { _ in onEyeEnd() })
        .help("Show / hide (⌥-click: show only this layer · drag down the eyes: show/hide every layer passed)")
    }

    /// The thin strip on the line between two layers: ⌥-click clips `upper` to the layer below it
    /// (or releases it); with ⌥ held the pointer turns into Photoshop's clipping cursor.
    private func clipLine(above upper: UUID) -> some View {
        Color.clear
            .frame(height: Self.clipZone)
            .padding(.leading, 29)
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active:
                    if NSEvent.modifierFlags.contains(.option) { LayerClick.clipCursor.set() } else { NSCursor.arrow.set() }
                case .ended: NSCursor.arrow.set()
                }
            }
            .onTapGesture {
                if LayerClick.modifiers.contains(.option) {
                    LayerClick.consume()
                    doc.toggleClipLine(above: upper)
                } else {
                    click()
                }
            }
            .help("⌥-click: clip the layer above to the one below (again: release)")
    }

    private var content: some View {
        HStack(spacing: 4) {
            Color.clear.frame(width: CGFloat(row.depth) * 16)
            if layer.isGroup {
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .bold))
                    .rotationEffect(.degrees(isCollapsed ? 0 : 90))
                    .frame(width: 14, height: Self.height)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        // Photoshop: ⌥ folds the groups inside it too; ⌘ every group in the document.
                        let m = LayerClick.modifiers
                        if m.contains(.command) || m.contains(.option) { LayerClick.consume() }
                        if m.contains(.command) { doc.setAllCollapsed(!isCollapsed) }
                        else { doc.setCollapsed(layer.id, !isCollapsed, nested: m.contains(.option)) }
                    }
                    .help((isCollapsed ? "Expand group" : "Collapse group") + " (⌥-click: with the groups inside it · ⌘-click: every group)")
            } else if layer.clipped {
                Image(systemName: "arrow.turn.left.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Color(white: 0.75))
                    .frame(width: 14)
                    .help("Clipped to the layer below")
            } else {
                Color.clear.frame(width: 14)
            }
            thumbnail
            if let m = layer.mask {
                chain(m.linked, vector: false)
                maskThumbnail(m)
            }
            if let v = layer.vectorMask {
                chain(v.linked, vector: true)
                vectorThumbnail(v)
            }
            name.padding(.leading, 4)
            // empty space: double-click opens the Layer Style dialog (Photoshop)
            Color.clear.frame(minWidth: 2, maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
                .onTapGesture(count: 2) { emptyDoubleClick() }
            LayerLinkIcon(doc: doc, layer: layer)                                          // track 3: linked layers
            LinkedBadge(doc: doc, layer: layer)                                            // linked agent
            if !layer.styles.isEmpty { LayerFXBadge(doc: doc, layer: layer) }
            if layer.isBackground || layer.locks.all {
                Image(systemName: "lock.fill").font(.system(size: 10)).foregroundStyle(Color(white: 0.7))
                    .onTapGesture(count: 2) { if layer.isBackground { doc.convertBackground() } }
                    .help(layer.isBackground ? "Background (double-click to make it a layer)" : "Locked")
            } else if layer.locks.any {
                Image(systemName: "lock").font(.system(size: 10)).foregroundStyle(Color(white: 0.6)).help("Partly locked")
            }
            Color.clear.frame(width: 6)
        }
        .contentShape(Rectangle())
        .simultaneousGesture(TapGesture().onEnded { click() })
        .gesture(DragGesture(minimumDistance: 4, coordinateSpace: .named(LayersPanelBody.space))
            .onChanged { onDrag($0.location) }
            .onEnded { _ in onDrop() })
    }

    private var isCollapsed: Bool {
        if case .group(let g) = layer.content { return g.collapsed }
        return false
    }

    /// Plain / ⌘ / ⇧ click on the row; skipped when a thumbnail already acted on the click.
    private func click() {
        let mods = LayerClick.modifiers
        let id = layer.id, rows = rows
        LayerClick.afterThumbnails { [doc] in
            doc.clickLayer(id, toggle: mods.contains(.command), range: mods.contains(.shift), rows: rows)
        }
        focusPanel()
    }

    // MARK: Thumbnails

    private var thumbnail: some View {
        let t = LayerThumbnails.of(doc)
        let targeted = isActive && !doc.targetsMask && !doc.targetsVectorMask && (layer.mask != nil || layer.vectorMask != nil)
        return Group {
            if case .text = layer.content {
                // Photoshop shows a type layer as a "T", not a picture of its letters
                ZStack {
                    RoundedRectangle(cornerRadius: 2).fill(Color(white: 0.30))
                    Text("T").font(.system(size: 19, weight: .regular, design: .serif)).foregroundStyle(Color(white: 0.92))
                }
                .frame(width: 30, height: 30)
            } else if LayerThumbnails.hasPixels(layer), let img = t.content[layer.id] {
                ZStack {
                    Checkerboard(cell: 3)
                    Image(decorative: img, scale: 1).resizable().interpolation(.medium).aspectRatio(contentMode: .fit)
                }
                .frame(width: 30, height: 30)
                .clipShape(RoundedRectangle(cornerRadius: 2))
                .overlay(alignment: .bottomTrailing) {
                    // a shape layer's picture carries Photoshop's small shape badge in its corner
                    if case .shape = layer.content {
                        Image(systemName: "square.on.circle")
                            .font(.system(size: 7, weight: .semibold)).foregroundStyle(.white)
                            .padding(1.5).background(RoundedRectangle(cornerRadius: 2).fill(Color(white: 0.18)))
                            .offset(x: 2, y: 2)
                    }
                }
            } else {
                LayerKindIcon(layer: layer, size: 30)
            }
        }
        .overlay { if targeted { RoundedRectangle(cornerRadius: 2).stroke(Color.white, lineWidth: 1.5).padding(-2) } }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { thumbDoubleClick() }
        .simultaneousGesture(TapGesture().onEnded { thumbTap(.content) })
        .contextMenu { if layer.isGroup { LayerContextMenu(doc: doc, layerID: layer.id, rename: { startRename() }) } else { LayerThumbnailMenu(doc: doc, layerID: layer.id) } }
        .help(layer.isGroup ? layer.name : thumbHelp)
    }

    private var thumbHelp: String {
        let double: String = {
            if layer.isBackground { return "Layer from Background" }
            switch layer.content {
            case .image: return "Camera Raw Filter"
            case .text: return "edit the text"
            case .adjustment: return "its settings in Properties"
            case .fill(let f): if case .pattern = f.kind { return "Pattern Fill" } else { return "its settings in Properties" }
            default: return "Layer Style"
            }
        }()
        return "Layer thumbnail (double-click: \(double) · ⌘-click: load as selection)"
    }

    /// Double-click on the thumbnail, as in Photoshop: a pixel, shape or group layer opens Layer
    /// Style; type edits the text; an adjustment or fill layer shows its settings (Pattern: the
    /// Pattern Fill dialog); an embedded photo opens Camera Raw; the Background becomes a layer.
    private func thumbDoubleClick() {
        if layer.isBackground { doc.convertBackground(); return }
        switch layer.content {
        case .image: CameraRawWindow.open(layer: layer.id, in: doc)
        case .text: TypeEditor.shared.editLayer(layer.id, in: doc, selectAll: true)   // type agent
        case .adjustment: showSettings()
        case .fill(let f):
            if case .pattern = f.kind { PatternFillDialog.edit(layer.id, in: doc) } else { showSettings() }
        default: doc.openLayerStyle(layer: layer.id, blending: layer.styles.isEmpty)
        }
    }

    /// Double-click on the row's empty area: Layer Style (Blending Options when it has no
    /// effects). An adjustment layer (no styles here) shows its settings; the Background becomes a layer.
    private func emptyDoubleClick() {
        if layer.isBackground { doc.convertBackground(); return }
        if case .adjustment = layer.content { showSettings(); return }
        doc.openLayerStyle(layer: layer.id, blending: layer.styles.isEmpty)
    }

    /// Selects the layer and brings up the Properties panel, where its settings are.
    private func showSettings() {
        if doc.selectedLayerIDs != [layer.id] { doc.select([layer.id]) }
        TypeMenuActions.showPanel(PanelID.properties)          // open, and unfolded if it was folded
    }

    /// The chain between thumbnails: the mask moves with the layer when linked. Click to toggle.
    private func chain(_ linked: Bool, vector: Bool) -> some View {
        Image(systemName: "link")
            .font(.system(size: 8))
            .foregroundStyle(Color(white: 0.7))
            .opacity(linked ? 1 : 0.0001)
            .frame(width: 10, height: 30)
            .contentShape(Rectangle())
            .onTapGesture {
                LayerClick.consume()
                doc.toggleMaskLinked(layer.id, vector: vector)
            }
            .help(linked ? "Linked: the mask moves with the layer (click to unlink)" : "Unlinked: the mask stays put when the layer moves (click to link)")
    }

    private func maskThumbnail(_ m: LayerMask) -> some View {
        let t = LayerThumbnails.of(doc)
        let targeted = isActive && doc.targetsMask
        let dragged = isDraggingMask == .some(false)
        return Group {
            if let img = t.masks[layer.id] {
                Image(decorative: img, scale: 1).resizable().interpolation(.medium).aspectRatio(contentMode: .fit)
                    .frame(width: 30, height: 30)
                    .background(Color(white: 0.2))
            } else {
                // Until the renderer can draw it: white = reveal, black = hide.
                ZStack {
                    RoundedRectangle(cornerRadius: 2).fill((m.mask.base >= 1) != m.mask.invert ? Color.white : .black)
                    if !m.mask.items.isEmpty {
                        Image(systemName: "scribble").font(.system(size: 11, weight: .bold)).foregroundStyle(.gray)
                    }
                }
                .frame(width: 30, height: 30)
            }
        }
        .overlay { if !m.enabled { DisabledMaskX() } }
        .overlay(RoundedRectangle(cornerRadius: 2).stroke(Color(white: 0.4), lineWidth: 0.5))
        .overlay { if targeted { RoundedRectangle(cornerRadius: 2).stroke(Color.white, lineWidth: 1.5).padding(-2) } }
        .opacity(dragged ? 0.4 : 1)
        .contentShape(Rectangle())
        .simultaneousGesture(TapGesture().onEnded { thumbTap(.mask) })
        .gesture(maskDragGesture(vector: false))
        .contextMenu { LayerMaskThumbnailMenu(doc: doc, layerID: layer.id, vector: false) }
        .help("Layer mask: click to paint on it · ⇧-click disable · ⌥-click view alone · ⌘-click load as selection · drag to another layer (⌥: copy)")
    }

    private func vectorThumbnail(_ v: VectorMask) -> some View {
        let t = LayerThumbnails.of(doc)
        let targeted = isActive && doc.targetsVectorMask
        let dragged = isDraggingMask == .some(true)
        return Group {
            if let img = t.vectors[layer.id] {
                Image(decorative: img, scale: 1).resizable().interpolation(.medium).aspectRatio(contentMode: .fit)
                    .frame(width: 30, height: 30)
                    .background(Color(white: 0.55))
            } else {
                RoundedRectangle(cornerRadius: 2).fill(Color(white: 0.55)).frame(width: 30, height: 30)
            }
        }
        .overlay { if !v.enabled { DisabledMaskX() } }
        .overlay(RoundedRectangle(cornerRadius: 2).stroke(Color(white: 0.4), lineWidth: 0.5))
        .overlay { if targeted { RoundedRectangle(cornerRadius: 2).stroke(Color.white, lineWidth: 1.5).padding(-2) } }
        .opacity(dragged ? 0.4 : 1)
        .contentShape(Rectangle())
        .simultaneousGesture(TapGesture().onEnded { thumbTap(.vector) })
        .gesture(maskDragGesture(vector: true))
        .contextMenu { LayerMaskThumbnailMenu(doc: doc, layerID: layer.id, vector: true) }
        .help("Vector mask: ⇧-click disable · ⌘-click load as selection · drag to another layer (⌥: copy)")
    }

    @State private var isDraggingMask: Bool?

    private func maskDragGesture(vector: Bool) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .named(LayersPanelBody.space))
            .onChanged { g in isDraggingMask = vector; onMaskDrag(vector, g.location.y) }
            .onEnded { _ in
                isDraggingMask = nil
                onMaskDrop(LayerClick.modifiers.contains(.option))
            }
    }

    /// Photoshop's thumbnail clicks: plain targets; ⌘ (⇧ add, ⌥ subtract, ⇧⌥ intersect) loads a
    /// selection; on masks ⇧ disables, ⌥ shows the mask alone and ⇧⌥ its red overlay.
    private func thumbTap(_ part: LayerThumbPart) {
        let m = LayerClick.modifiers
        let id = layer.id
        if m.contains(.command) {
            LayerClick.consume()
            doc.loadAsSelection(id, part: part, op: DocumentModel.selectionOp(m))
            return
        }
        switch part {
        case .content:
            guard !m.contains(.shift), !m.contains(.option) else { return }     // the row's range click
            doc.target(.content, of: id)
        case .mask:
            if m.contains(.shift) && m.contains(.option) {
                LayerClick.consume()
                doc.target(.mask, of: id)
                doc.toggleMaskOverlay()
            } else if m.contains(.shift) {
                LayerClick.consume()
                doc.toggleMaskEnabled(id)
            } else if m.contains(.option) {
                LayerClick.consume()
                doc.toggleViewMaskOnly(id)
            } else {
                doc.target(.mask, of: id)
            }
        case .vector:
            if m.contains(.shift) {
                LayerClick.consume()
                doc.toggleMaskEnabled(id, vector: true)
            } else if !m.contains(.option) {
                doc.target(.vector, of: id)
            }
        }
    }

    // MARK: Name

    @ViewBuilder private var name: some View {
        if editingID == layer.id {
            TextField("", text: $draft)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .padding(.horizontal, 3)
                .background(Color(white: 0.08), in: RoundedRectangle(cornerRadius: 2))
                .focused($nameFocused)
                .onSubmit { commitRename() }
                .onExitCommand { editingID = nil }
                .onChange(of: nameFocused) { _, f in if !f && editingID == layer.id { commitRename() } }
                .onAppear { draft = layer.name; nameFocused = true }
        } else {
            Text(layer.name)
                .font(.system(size: 12))
                .italic(layer.isBackground)
                .underline(row.isClipBase)
                .lineLimit(1)
                .truncationMode(.tail)
                .foregroundStyle(layer.visible ? Color(white: 0.92) : Color(white: 0.5))
                .onTapGesture(count: 2) { startRename() }
        }
    }

    private func startRename() {
        draft = layer.name
        editingID = layer.id
    }

    private func commitRename() {
        doc.rename(layer.id, to: draft)
        editingID = nil
    }
}

/// Photoshop's red X over a disabled mask's thumbnail.
struct DisabledMaskX: View {
    var body: some View {
        Canvas { ctx, size in
            var p = Path()
            p.move(to: CGPoint(x: 2, y: 2)); p.addLine(to: CGPoint(x: size.width - 2, y: size.height - 2))
            p.move(to: CGPoint(x: size.width - 2, y: 2)); p.addLine(to: CGPoint(x: 2, y: size.height - 2))
            ctx.stroke(p, with: .color(Color(red: 0.9, green: 0.1, blue: 0.1)), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Context menu

struct LayerContextMenu: View {
    @Bindable var doc: DocumentModel
    let layerID: UUID
    let rename: () -> Void

    private func on(_ body: @escaping () -> Void) -> () -> Void {
        { if !doc.selectedLayerIDs.contains(layerID) { doc.select([layerID]) }; body() }
    }

    /// Photoshop's Layers panel menu (right-click on a layer's name), in its order. Rename is a
    /// double-click on the name, as in Photoshop.
    var body: some View {
        let l = doc.document.layer(layerID)
        let many = doc.selectedLayerIDs.count > 1 && doc.selectedLayerIDs.contains(layerID)
        let ids = doc.selectedLayerIDs.contains(layerID) ? doc.selectedLayerIDs : [layerID]
        Button("Blending Options…", action: on { doc.openLayerStyle(layer: layerID, blending: true) })
            .disabled(!doc.canHaveStyles(l))
        Divider()
        Button(many ? "Duplicate Layers" : "Duplicate Layer", action: on { doc.duplicateSelected() })
        Button(many ? "Delete Layers" : "Delete Layer", action: on { doc.deleteSelected() })
        Button("Group from Layers", action: on { doc.groupSelected() }).disabled(l?.isBackground == true)
        if l?.isGroup == true { Button("Ungroup Layers", action: on { doc.ungroupSelected() }) }
        FrameLayerMenuItems(doc: doc, layerID: layerID)                                  // frames (Frames/)
        ArtboardLayerMenuItems(doc: doc, layerID: layerID)                                // artboards (Artboards/)
        if l?.isBackground == true { Button("Layer from Background…", action: on { doc.convertBackground() }) }
        Divider()
        Button("Quick Export as PNG", action: on { DocumentSession.shared.quickExportPNG(doc) })
        Button("Export As…", action: on { DocumentSession.shared.sheet = .exportAs })
        SmartObjectContextItems(doc: doc, layerID: layerID)                                // linked agent
        Divider()
        Button("Rasterize Layer", action: on { if l?.isTextLayer == true { doc.rasterizeTypeLayer() } else if l?.isShapeLayer == true { doc.rasterizeShape() } else { doc.rasterize(.layer, layer: layerID) } })
            .disabled(l.map { !LayerRasterize.applies(.layer, to: $0) } ?? true)
        Button("Rasterize Layer Style", action: on { doc.rasterize(.layerStyle, layer: layerID) })   // track 3
            .disabled(l.map { !LayerRasterize.applies(.layerStyle, to: $0) } ?? true)
        Divider()
        if let m = l?.mask {
            Button(m.enabled ? "Disable Layer Mask" : "Enable Layer Mask", action: on { doc.toggleMaskEnabled(layerID) })
        }
        if let v = l?.vectorMask {
            Button(v.enabled ? "Disable Vector Mask" : "Enable Vector Mask", action: on { doc.toggleMaskEnabled(layerID, vector: true) })
        }
        Button(DocumentLayerOps.clippingReleases(ids, in: doc.document) ? "Release Clipping Mask" : "Create Clipping Mask",
               action: on { doc.toggleClipping() })
            .disabled(!DocumentLayerOps.canToggleClipping(ids, in: doc.document))
        Divider()
        Button(doc.document.areLinked(ids) || (ids.count == 1 && l?.link != nil) ? "Unlink Layers" : "Link Layers",   // track 3
               action: on { doc.toggleLinkLayers() })
            .disabled(ids.count < 2 && l?.link == nil)
        Button("Select Linked Layers", action: on { doc.selectLinkedLayers() }).disabled(l?.link == nil)
        Divider()
        Button("Copy Layer Style", action: on { doc.copyLayerStyle() })
            .disabled(l.map { $0.styles.isEmpty && $0.blendIf == nil && $0.advancedBlending == nil } ?? true)
        Button("Paste Layer Style", action: on { doc.pasteLayerStyle() }).disabled(LayerStyleClipboard.copied == nil || !doc.canHaveStyles(l))
        Button("Clear Layer Style", action: on { doc.clearLayerStyle() })
            .disabled(l.map { $0.styles.isEmpty && $0.blendIf == nil && $0.advancedBlending == nil } ?? true)
        Divider()
        let plan = doc.selectedLayerIDs.contains(layerID) ? doc.mergePlan : DocumentLayerOps.mergePlan([layerID], in: doc.document)
        Button(plan?.label ?? "Merge Down", action: on { doc.mergeDown() }).disabled(plan == nil)
        Button("Merge Visible", action: on { doc.mergeVisible() })
        Button("Flatten Image", action: on { doc.flatten() })
        Divider()
        ForEach(LayerColorLabel.allCases, id: \.self) { c in
            Toggle(c.label, isOn: Binding(get: { l?.colorLabel == c }, set: { _ in on { doc.setColorLabel(c) }() }))
        }
    }
}

/// Right-click on a layer's thumbnail (Photoshop: Select Pixels).
struct LayerThumbnailMenu: View {
    @Bindable var doc: DocumentModel
    let layerID: UUID

    var body: some View {
        Button("Select Pixels") { doc.loadAsSelection(layerID, part: .content, op: .replace) }
    }
}

/// Right-click on a layer mask's (or vector mask's) thumbnail: Photoshop's mask menu.
struct LayerMaskThumbnailMenu: View {
    @Bindable var doc: DocumentModel
    let layerID: UUID
    let vector: Bool

    private func on(_ body: @escaping () -> Void) -> () -> Void {
        { if doc.activeLayerID != layerID || !doc.selectedLayerIDs.contains(layerID) { doc.select([layerID]) }; body() }
    }

    var body: some View {
        let l = doc.document.layer(layerID)
        let part: LayerThumbPart = vector ? .vector : .mask
        if vector {
            Button(l?.vectorMask?.enabled == false ? "Enable Vector Mask" : "Disable Vector Mask",
                   action: on { doc.toggleMaskEnabled(layerID, vector: true) })
            Button("Delete Vector Mask", action: on { doc.deleteVectorMask() })
            Button("Rasterize Vector Mask", action: on { doc.rasterizeVectorMask() })
        } else {
            Button(l?.mask?.enabled == false ? "Enable Layer Mask" : "Disable Layer Mask", action: on { doc.toggleMaskEnabled(layerID) })
            Button("Delete Layer Mask", action: on { doc.deleteMask() })
            Button("Apply Layer Mask", action: on { doc.applyMask() }).disabled(l.map(DocumentMasks.canApply) != true)
        }
        Divider()
        let noun = vector ? "Vector Mask" : "Mask"
        Button("Add \(noun) To Selection") { doc.loadAsSelection(layerID, part: part, op: .add) }
        Button("Subtract \(noun) From Selection") { doc.loadAsSelection(layerID, part: part, op: .subtract) }.disabled(doc.selection == nil)
        Button("Intersect \(noun) With Selection") { doc.loadAsSelection(layerID, part: part, op: .intersect) }.disabled(doc.selection == nil)
        if !vector {
            Divider()
            Button("Select and Mask…", action: on { doc.target(.mask, of: layerID); SelectAndMask.open(doc) })
                .disabled(SelectAndMask.isOpen)
        }
    }
}

private extension DocLayer {
    var isTextLayer: Bool { if case .text = content { return true }; return false }
    var isShapeLayer: Bool { if case .shape = content { return true }; return false }
}
