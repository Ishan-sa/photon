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
    @State private var filters: Set<LayerKindFilter> = []
    @State private var showFilters = false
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
                ForEach(rows) { row in
                    DocLayerRow(doc: doc, row: row, rows: rows.map(\.id), editingID: $editingID,
                             isDragged: dragging.contains(row.id) && dragY != nil,
                             dropInto: drop == .into(row.id),
                             onDrag: { y in dragChanged(row, y: y, rows: rows) },
                             onDrop: { dragEnded() },
                             focusPanel: { focused = true })
                        .background(GeometryReader { g in
                            Color.clear.preference(key: RowFramesKey.self, value: [row.id: g.frame(in: .named(Self.space))])
                        })
                }
                if rows.isEmpty {
                    Text(filters.isEmpty ? "No layers" : "No layers of this kind")
                        .font(.caption).foregroundStyle(.secondary).padding(10)
                }
            }
            .coordinateSpace(name: Self.space)
            .onPreferenceChange(RowFramesKey.self) { frames = $0 }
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
            Image(systemName: "link").foregroundStyle(.tertiary).help("Link layers (later)")
            Image(systemName: "fx").foregroundStyle(.tertiary).help("Layer styles come in phase 3")
            Button {
                let hide = LayerClick.modifiers.contains(.option)
                if doc.selection != nil { doc.maskFromSelection(hide: hide) } else { doc.addMask(revealAll: !hide) }
            } label: { Image(systemName: "circle.square") }
            .disabled(active == nil || active?.isBackground == true || active?.mask != nil)
            .help("Add layer mask (⌥-click: hide all)")
            NewFillOrAdjustmentMenu(doc: doc, session: session)
            Button { doc.newGroup() } label: { Image(systemName: "folder.badge.plus") }
                .help("Create a new group")
            Button { doc.newPixelLayer() } label: { Image(systemName: "plus.square") }
                .help("Create a new layer (⇧⌘N)")
            Button { doc.deleteSelected() } label: { Image(systemName: "trash") }
                .disabled(!doc.canDeleteSelected)
                .help("Delete layer")
        }
        .buttonStyle(.borderless)
        .font(.system(size: 13))
    }

    // MARK: Drag and drop

    private func dragChanged(_ row: LayerRowItem, y: CGFloat, rows: [LayerRowItem]) {
        if dragging.isEmpty {
            guard !row.layer.isBackground else { return }
            if !doc.selectedLayerIDs.contains(row.id) { doc.select([row.id]) }
            dragging = DocumentLayerOps.topmost(doc.selectedLayerIDs, in: doc.document)
        }
        dragY = y
        drop = target(at: y, rows: rows)
    }

    private func dragEnded() {
        defer { dragging = []; dragY = nil; drop = nil }
        guard let drop else { return }
        switch drop {
        case .into(let g):
            doc.moveLayers(dragging, into: g, at: doc.document.layer(g)?.children.count ?? 0)
        case .between(let parent, let index, _, _):
            doc.moveLayers(dragging, into: parent, at: index)
        }
    }

    /// The drop under `y`: top/bottom half of a row = above/below it; the middle of a group row = into it.
    private func target(at y: CGFloat, rows: [LayerRowItem]) -> LayerDropTarget? {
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
        // Only offer drops that would move something.
        var trial = doc.document
        switch candidate {
        case .into(let g):
            guard DocumentLayerOps.move(dragging, into: g, at: trial.layer(g)?.children.count ?? 0, in: &trial) else { return nil }
        case .between(let p, let i, _, _):
            guard DocumentLayerOps.move(dragging, into: p, at: i, in: &trial) else { return nil }
        }
        return candidate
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
            Button("Pattern…") {}.disabled(true)
            ForEach(Array(DocAdjustmentKinds.groups.enumerated()), id: \.offset) { _, group in
                Divider()
                ForEach(group, id: \.self) { k in
                    Button { doc.newAdjustmentLayer(k) } label: { Label(k.label + "…", systemImage: k.symbol) }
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
        [.vibrance, .hueSaturation, .colorBalance, .blackWhite, .photoFilter, .channelMixer, .selectiveColor],
        [.invert, .posterize, .threshold, .gradientMap],
        [.develop],
    ]
}

// MARK: - A row

struct DocLayerRow: View {
    @Bindable var doc: DocumentModel
    let row: LayerRowItem
    let rows: [UUID]
    @Binding var editingID: UUID?
    let isDragged: Bool
    let dropInto: Bool
    let onDrag: (CGFloat) -> Void
    let onDrop: () -> Void
    let focusPanel: () -> Void

    @State private var draft = ""
    @FocusState private var nameFocused: Bool

    private var layer: DocLayer { row.layer }
    private var selected: Bool { doc.selectedLayerIDs.contains(layer.id) }
    private var isActive: Bool { doc.activeLayerID == layer.id }
    static let height: CGFloat = 38
    static let selection = Color(red: 0.19, green: 0.36, blue: 0.62)

    var body: some View {
        HStack(spacing: 0) {
            eye
            Rectangle().fill(Color(white: 0.1)).frame(width: 1)
            content
        }
        .frame(height: Self.height)
        .background(selected ? Self.selection : Color.clear)
        .overlay(alignment: .bottom) { Rectangle().fill(Color(white: 0.1)).frame(height: 1) }
        .overlay { if dropInto { RoundedRectangle(cornerRadius: 2).stroke(Color.accentColor, lineWidth: 2).padding(1) } }
        .opacity(isDragged ? 0.5 : 1)
        .contextMenu { LayerContextMenu(doc: doc, layerID: layer.id, rename: { startRename() }) }
        .task(id: ThumbKey(id: layer.id, revision: doc.revision)) {
            await LayerThumbnails.of(doc).refresh(layer, in: doc)
        }
    }

    private struct ThumbKey: Equatable { var id: UUID; var revision: Int }

    // The eye column (tinted with the colour label). ⌥-click shows only this layer.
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
        .onTapGesture {
            if LayerClick.modifiers.contains(.option) { doc.showOnly(layer.id) } else { doc.toggleVisibility(layer.id) }
        }
        .help("Show / hide (⌥-click: show only this layer)")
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
                    .onTapGesture { doc.setCollapsed(layer.id, !isCollapsed) }
                    .help(isCollapsed ? "Expand group" : "Collapse group")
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
                Group {
                    if m.linked { Image(systemName: "link").font(.system(size: 8)).foregroundStyle(Color(white: 0.6)) }
                }
                .frame(width: 9)
                .help(m.linked ? "The mask moves with the layer" : "The mask stays put when the layer moves")
                maskThumbnail(m)
            }
            name.padding(.leading, 4)
            Spacer(minLength: 2)
            if !layer.styles.isEmpty {
                Text("fx").font(.system(size: 10, weight: .semibold).italic()).foregroundStyle(Color(white: 0.75))
                    .help("Layer styles")
            }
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
            .onChanged { onDrag($0.location.y) }
            .onEnded { _ in onDrop() })
    }

    private var isCollapsed: Bool {
        if case .group(let g) = layer.content { return g.collapsed }
        return false
    }

    private func click() {
        let mods = LayerClick.modifiers
        doc.clickLayer(layer.id, toggle: mods.contains(.command), range: mods.contains(.shift), rows: rows)
        focusPanel()
    }

    // MARK: Thumbnails

    private var thumbnail: some View {
        let t = LayerThumbnails.of(doc)
        let targeted = isActive && !doc.targetsMask && layer.mask != nil
        return Group {
            if LayerThumbnails.hasPixels(layer), let img = t.content[layer.id] {
                ZStack {
                    Checkerboard(cell: 3)
                    Image(decorative: img, scale: 1).resizable().interpolation(.medium).aspectRatio(contentMode: .fit)
                }
                .frame(width: 30, height: 30)
                .clipShape(RoundedRectangle(cornerRadius: 2))
            } else {
                LayerKindIcon(layer: layer, size: 30)
            }
        }
        .overlay { if targeted { RoundedRectangle(cornerRadius: 2).stroke(Color.white, lineWidth: 1.5).padding(-2) } }
        .onTapGesture(count: 2) {
            if case .image = layer.content { CameraRawWindow.open(layer: layer.id, in: doc) }
        }
        .simultaneousGesture(TapGesture().onEnded { target(mask: false) })
        .help(layer.isGroup ? layer.name : thumbHelp)
    }

    private var thumbHelp: String {
        if case .image = layer.content { return "Layer thumbnail (double-click: Camera Raw Filter)" }
        return "Layer thumbnail"
    }

    private func maskThumbnail(_ m: LayerMask) -> some View {
        let t = LayerThumbnails.of(doc)
        let targeted = isActive && doc.targetsMask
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
        .overlay { if !m.enabled { Image(systemName: "xmark").font(.system(size: 18, weight: .bold)).foregroundStyle(.red) } }
        .overlay(RoundedRectangle(cornerRadius: 2).stroke(Color(white: 0.4), lineWidth: 0.5))
        .overlay { if targeted { RoundedRectangle(cornerRadius: 2).stroke(Color.white, lineWidth: 1.5).padding(-2) } }
        .simultaneousGesture(TapGesture().onEnded { target(mask: true) })
        .help("Layer mask (click to paint on the mask)")
    }

    /// Clicking a thumbnail targets the layer's pixels or its mask (a white frame shows which).
    private func target(mask: Bool) {
        let mods = LayerClick.modifiers
        guard !mods.contains(.command), !mods.contains(.shift) else { return }
        if doc.selectedLayerIDs != [layer.id] { doc.select([layer.id]) }
        doc.targetsMask = mask && layer.mask != nil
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

// MARK: - Context menu

struct LayerContextMenu: View {
    @Bindable var doc: DocumentModel
    let layerID: UUID
    let rename: () -> Void

    private func on(_ body: @escaping () -> Void) -> () -> Void {
        { if !doc.selectedLayerIDs.contains(layerID) { doc.select([layerID]) }; body() }
    }

    var body: some View {
        let l = doc.document.layer(layerID)
        let many = doc.selectedLayerIDs.count > 1 && doc.selectedLayerIDs.contains(layerID)
        Button("Rename Layer…", action: on(rename))
        Button(many ? "Duplicate Layers" : "Duplicate Layer", action: on { doc.duplicateSelected() })
        Button(many ? "Delete Layers" : "Delete Layer", action: on { doc.deleteSelected() })
        Divider()
        Button("Group from Layers", action: on { doc.groupSelected() }).disabled(l?.isBackground == true)
        if l?.isGroup == true { Button("Ungroup Layers", action: on { doc.ungroupSelected() }) }
        if l?.isBackground == true { Button("Layer from Background…", action: on { doc.convertBackground() }) }
        Divider()
        if l?.mask == nil {
            Button("Add Layer Mask", action: on { doc.addMask(revealAll: true) }).disabled(l?.isBackground == true)
        } else {
            Button("Invert Layer Mask", action: on { doc.invertMask() })
            Button("Delete Layer Mask", action: on { doc.deleteMask() })
        }
        Button(l?.clipped == true ? "Release Clipping Mask" : "Create Clipping Mask", action: on { doc.toggleClipping() })
            .disabled(l?.isBackground == true || doc.document.location(of: layerID)?.index == 0)
        Divider()
        let plan = doc.selectedLayerIDs.contains(layerID) ? doc.mergePlan : DocumentLayerOps.mergePlan([layerID], in: doc.document)
        Button(plan?.label ?? "Merge Down", action: on { doc.mergeDown() }).disabled(plan == nil)
        Button("Merge Visible", action: on { doc.mergeVisible() })
        Button("Stamp Visible", action: on { doc.stampVisible() })
        Button("Flatten Image", action: on { doc.flatten() })
        Divider()
        ForEach(LayerColorLabel.allCases, id: \.self) { c in
            Button(c.label, action: on { doc.setColorLabel(c) })
        }
    }
}
