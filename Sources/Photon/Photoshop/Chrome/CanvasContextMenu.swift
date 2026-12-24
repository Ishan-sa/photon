import AppKit
import PhotonCore
import SwiftUI

// Photoshop's canvas context menus (right-click or ⌃-click on the canvas): the Free Transform
// menu, the Move tool's layer picker, the selection tools' menu, the brush preset picker for the
// painting tools, the Type, path, Crop, Zoom and Hand menus. Which items show, in which order,
// is `CanvasMenuModel` (PhotonCore); this file reads the state at the click, builds the NSMenu and
// runs the items with the commands the menu bar uses.

@MainActor enum CanvasContextMenu {
    /// The tool's menu family.
    static func family(_ tool: PSTool) -> CanvasMenuState.Tool {
        switch tool {
        case .move: .move
        case .rectMarquee, .ellipseMarquee, .lasso, .polygonLasso, .objectSelection, .magicWand,
             .singleRowMarquee, .singleColumnMarquee, .magneticLasso: .selection
        case .quickSelection, .brush, .pencil, .eraser, .cloneStamp, .historyBrush, .spotHealing, .healing, .remove,
             .dodge, .burn, .sponge, .blur, .sharpen, .smudge, .mixerBrush: .painting
        case .type, .verticalType, .typeMask, .verticalTypeMask: .type
        case .pen, .freeformPen, .addAnchor, .deleteAnchor, .convertPoint: .pen
        case .pathSelection, .directSelection: .pathSelection
        case .rectangle, .ellipse, .polygon, .line, .triangle, .customShape: .shape
        case .crop: .crop
        case .perspectiveCrop: .perspectiveCrop
        case .zoom: .zoom
        case .hand: .hand
        default: .other
        }
    }

    /// The text the Type tool's menu acts on: the one being edited, else the active text layer.
    private static func text(_ doc: DocumentModel) -> TextContent? {
        let ed = TypeEditor.shared
        if ed.isEditing(doc), let t = ed.content { return t }
        if case .text(let t)? = doc.activeLayer?.content { return t }
        return nil
    }

    /// The state at a click: `point` in canvas px, `viewPoint` in the canvas view's points.
    static func state(doc: DocumentModel, session: DocumentSession, point: CGPoint, viewPoint: CGPoint) -> CanvasMenuState {
        var s = CanvasMenuState(tool: family(session.tool))
        let movable = doc.document.movableLayers(for: doc.selectedLayerIDs)
        s.transforming = doc.transformState.isActive
        s.canTransform = !movable.isEmpty
        s.canWarp = doc.canWarp
        s.canContentAwareScale = ContentAwareScaleMode.canBegin(doc)
        s.warping = doc.transformState.session?.mode == .warp                              // track 3: Split / Puppet Warp
        s.overWarpSplit = SplitWarp.line(at: point, doc: doc) != nil
        s.canPuppetWarp = PuppetWarpWorkspace.canOpen(doc)
        if s.tool == .move, MoveToolSettings.showTransformControls, let q = MoveToolHandler.shared.controlsQuad(doc) {
            s.insideTransformControls = Quad.contains(q, point)
        }
        if s.tool == .move {
            s.layersUnderPointer = doc.layerHits(point).compactMap { id in
                doc.document.layer(id).map { .init(id: id.uuidString, name: $0.name) }
            }
        }
        s.hasSelection = doc.selection != nil
        s.canReselect = doc.previousSelection != nil
        s.hasSavedSelections = !doc.document.savedSelections.isEmpty
        s.hasLayer = doc.activeLayer != nil
        s.canLastFilter = PSShortcutActions.isEnabled("filter.last")
        s.canSelectAndMask = PSShortcutActions.isEnabled("select.selectAndMask")
        s.canContentAwareFill = doc.selection != nil && !ContentAwareFillWorkspace.isOpen
        s.canFade = PSShortcutActions.isEnabled("edit.fade")
        if s.tool == .type, let t = text(doc) {
            let first = TypeEditor.shared.currentStyles(doc: doc).first ?? t.runs.first ?? TextRun("")
            s.type = .init(fauxBold: first.fauxBold, fauxItalic: first.fauxItalic, vertical: t.orientation == .vertical,
                           antiAlias: t.antiAlias, isParagraph: t.isParagraph, canWarpText: WarpTextPanel.canOpen(doc))
        }
        if [.pen, .pathSelection, .shape].contains(s.tool) {
            let path = doc.targetPath
            var p = CanvasMenuState.PathState(hasPath: path.subpaths.contains { !$0.nodes.isEmpty })
            switch PathHits.hit(doc, viewPoint, handles: false) {
            case .anchor?: p.overAnchor = true
            case .segment?: p.overSegment = true
            default: break
            }
            let target = doc.pathTarget
            if case .shape = target { p.isShape = true; p.canDelete = false }
            if case .type = target { p.canDelete = false }
            if case .vectorMask = target { p.canMakeVectorMask = false }
            if doc.activeLayer == nil || doc.activeLayer?.isBackground == true || doc.activeLayer?.vectorMask != nil { p.canMakeVectorMask = false }
            s.path = p
        }
        s.cropActive = s.tool == .perspectiveCrop ? doc.perspectiveCrop.isActive : doc.cropState.isActive
        s.canCommitCrop = doc.perspectiveCrop.quad != nil
        s.cropGrid = PerspectiveCropOptions.shared.settings.showGrid
        return s
    }

    static func menu(doc: DocumentModel, session: DocumentSession, point: CGPoint, viewPoint: CGPoint) -> CanvasMenu {
        CanvasMenuModel.menu(state(doc: doc, session: session, point: point, viewPoint: viewPoint))
    }

    // MARK: Running an item

    /// Runs a menu item. False if the id isn't a canvas menu command (or it's disabled).
    @discardableResult
    static func perform(_ id: String, doc: DocumentModel, session: DocumentSession, point: CGPoint, viewPoint: CGPoint) -> Bool {
        if id.hasPrefix("pick."), let u = UUID(uuidString: String(id.dropFirst(5))) {
            guard doc.document.layer(u) != nil else { return false }
            doc.select([u])
            return true
        }
        if let m = transformModes[id] {
            if m == .warp, !doc.transformState.isActive { doc.beginWarp() } else { doc.beginFreeTransform(mode: m) }
            return true
        }
        let ed = TypeEditor.shared
        if id.hasPrefix("type.aa."), let aa = TextAntiAlias(rawValue: String(id.dropFirst(8))) {
            ed.applyParagraph("Anti-Alias") { $0.antiAlias = aa }
            return true
        }
        if let r = CanvasMenuModel.cropRatios.first(where: { $0.id == id }) {
            let canvas = doc.document.canvasRect
            let ratio = r.ratio ?? Double(canvas.width / max(canvas.height, 1))
            // in the picture's orientation, and the options bar's fields follow
            let f = CanvasMenuModel.fit(ratio: ratio, in: canvas)
            let flipped = r.ratio != nil && abs(Double(f.width / max(f.height, 1)) - ratio) > 1e-6
            let spec = CropPreset.ratios.first { $0.name == r.title }?.spec ?? CropPreset.original(doc.document.canvas)
            doc.setCropSpec(flipped ? spec.swapped : spec, showBox: true)
            return true
        }
        switch id {
        case "transform.splitHorizontal": doc.splitWarp(.horizontal, at: point)          // track 3
        case "transform.splitVertical": doc.splitWarp(.vertical, at: point)
        case "transform.splitCrosswise": doc.splitWarp(.crosswise, at: point)
        case "transform.removeWarpSplit": doc.removeWarpSplit(at: point)
        case "edit.puppetWarp": PuppetWarpWorkspace.begin(doc)
        case "transform.rotate180": doc.rotateSelected180()
        case "transform.rotateCW": doc.rotateSelected90(clockwise: true)
        case "transform.rotateCCW": doc.rotateSelected90(clockwise: false)
        case "transform.flipH": doc.flipSelected(horizontal: true)
        case "transform.flipV": doc.flipSelected(horizontal: false)
        // selections
        case "selection.save": SelectionUI.shared.sheet = .save
        case "selection.load": SelectionUI.shared.sheet = .load
        case "selection.stroke": SelectionUI.shared.sheet = .stroke
        case "selection.makeWorkPath": doc.workPathFromSelection()
        case "selection.colorRange": session.sheet = .colorRange
        case "selection.contentAwareFill": ContentAwareFillWorkspace.open(doc)
        case "select.transformSelection": doc.beginTransformSelection()       // pixels & colour agent
        // type
        case "type.fauxBold":
            let v = !(ed.currentStyles(doc: doc).first?.fauxBold ?? false)
            ed.applyCharacter("Faux Bold") { $0.fauxBold = v }
        case "type.fauxItalic":
            let v = !(ed.currentStyles(doc: doc).first?.fauxItalic ?? false)
            ed.applyCharacter("Faux Italic") { $0.fauxItalic = v }
        case "type.rasterize": doc.rasterizeTypeLayer()
        case "type.workPath": doc.createWorkPathFromType()
        case "type.convertToShape": doc.convertTypeToShape()
        case "type.horizontal": ed.applyParagraph("Orientation") { $0.orientation = .horizontal }
        case "type.vertical": ed.applyParagraph("Orientation") { $0.orientation = .vertical }
        case "type.toggleParagraph": doc.toggleParagraphText()
        case "type.warp": WarpTextPanel.present(doc)
        // paths
        case "path.deleteAnchor", "path.addAnchor":
            switch PathHits.hit(doc, viewPoint, handles: false) {
            case .anchor(let r)? where id == "path.deleteAnchor":
                doc.editTargetPath(label: "Delete Anchor Point") { PathEditing.deleteAnchor(&$0, r) }
                doc.pathState.selectedAnchors = []
            case .segment(let s, let i, let t)? where id == "path.addAnchor":
                doc.editTargetPath(label: "Add Anchor Point") { _ = PathEditing.insertAnchor(&$0, subpath: s, segment: i, t: t) }
            default: return false
            }
        case "path.delete": doc.deleteTargetPath()
        case "path.makeSelection": doc.selectionFromPath(op: .replace)
        case "path.fill": doc.fillPath(color: session.foreground)
        case "path.stroke": doc.strokePath(session: session)
        case "path.vectorMask": doc.vectorMaskFromCurrentPath()
        case "path.freeTransform": doc.beginFreeTransform()
        // crop, zoom
        case "crop.reset": doc.resetCrop()
        case "crop.perspective.commit": doc.commitPerspectiveCrop()
        case "crop.perspective.cancel": doc.cancelPerspectiveCrop()
        case "crop.perspective.grid": PerspectiveCropOptions.shared.settings.showGrid.toggle()
        case "view.200": doc.setZoom(2)
        default:
            // the rest are the menu bar's own commands (Deselect, Layer via Copy, Fill…, Last Filter…)
            return PSShortcutActions.perform(id)
        }
        return true
    }

    private static let transformModes: [String: TransformMode] = [
        "transform.free": .free, "transform.scale": .scale, "transform.rotate": .rotate, "transform.skew": .skew,
        "transform.distort": .distort, "transform.perspective": .perspective, "transform.warp": .warp,
    ]

    // MARK: The AppKit menu

    /// Called when a canvas menu opens (the harness reads and closes it).
    static var onOpen: ((NSMenu) -> Void)?
    private static let target = MenuTarget()

    final class MenuTarget: NSObject, NSMenuDelegate {
        var run: (String) -> Void = { _ in }
        @objc func choose(_ sender: NSMenuItem) {
            guard let id = sender.representedObject as? String else { return }
            run(id)
        }
        func menuWillOpen(_ menu: NSMenu) { CanvasContextMenu.onOpen?(menu) }
    }

    /// The NSMenu for some items (separators, disabled items, ticks and Photoshop's keys).
    static func nsMenu(_ items: [CanvasMenuItem], run: @escaping (String) -> Void) -> NSMenu {
        let m = NSMenu(title: "Canvas")
        m.autoenablesItems = false
        m.delegate = target
        target.run = run
        for it in items {
            if it.isSeparator {
                // no doubled or trailing lines
                if let last = m.items.last, !last.isSeparatorItem { m.addItem(.separator()) }
                continue
            }
            let mi = NSMenuItem(title: it.title, action: #selector(MenuTarget.choose(_:)), keyEquivalent: "")
            mi.target = target
            mi.representedObject = it.id
            mi.isEnabled = it.enabled
            mi.state = it.checked ? .on : .off
            if let c = it.shortcut, let ks = c.keyboardShortcut, let ch = ks.key.character.description.first {
                mi.keyEquivalent = String(ch)
                var f: NSEvent.ModifierFlags = []
                if c.command { f.insert(.command) }
                if c.shift { f.insert(.shift) }
                if c.option { f.insert(.option) }
                if c.control { f.insert(.control) }
                mi.keyEquivalentModifierMask = f
            }
            m.addItem(mi)
        }
        while m.items.last?.isSeparatorItem == true { m.removeItem(at: m.numberOfItems - 1) }
        return m
    }

    /// Right-click / ⌃-click on the canvas: the menu (or the brush picker) for the tool and state.
    static func show(in view: NSView, event: NSEvent, doc: DocumentModel, session: DocumentSession, point: CGPoint, viewPoint: CGPoint) {
        if ArtboardSliceMenus.show(in: view, event: event, doc: doc, session: session, point: point) { return }   // slice tools (Artboards/)
        switch menu(doc: doc, session: session, point: point, viewPoint: viewPoint) {
        case .none:
            return
        case .brushPicker:
            PSBrushPicker.show(in: view, at: viewPoint)
        case .items(let items):
            let m = nsMenu(items) { [weak doc] id in
                guard let doc else { return }
                perform(id, doc: doc, session: session, point: point, viewPoint: viewPoint)
            }
            m.open(with: event, for: view)
        }
    }
}

// MARK: - Brush preset picker

/// Photoshop's brush preset picker, which the painting tools show at the pointer on a right-click:
/// Size and Hardness, then the presets.
@MainActor enum PSBrushPicker {
    private static var popover: NSPopover?
    static var isShown: Bool { popover?.isShown == true }

    static func show(in view: NSView, at p: CGPoint) {
        close()
        let pop = NSPopover()
        pop.behavior = .transient
        pop.animates = false
        pop.appearance = NSAppearance(named: .darkAqua)
        pop.contentViewController = NSHostingController(rootView: PSBrushPickerView(session: .shared))
        pop.show(relativeTo: NSRect(x: p.x - 1, y: p.y - 1, width: 2, height: 2), of: view, preferredEdge: .maxY)
        popover = pop
    }

    static func close() {
        popover?.performClose(nil)
        popover = nil
    }
}

struct PSBrushPickerView: View {
    @Bindable var session: DocumentSession

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            row("Size:", $session.brushSize, 1...5000, "px")
            row("Hardness:", $session.brushHardness, 0...100, "%")
            Divider()
            VStack(spacing: 1) {
                ForEach(Array(PSBrushPresets.all.enumerated()), id: \.offset) { i, p in
                    Button { PSBrushPresets.apply(i) } label: {
                        HStack {
                            Circle().fill(RadialGradient(colors: [.white, .white.opacity(p.hardness / 100)], center: .center,
                                                         startRadius: 0, endRadius: 8))
                                .frame(width: 14, height: 14)
                            Text(p.name)
                            Spacer()
                            Text("\(Int(p.size))").monospacedDigit().foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 6).padding(.vertical, 3)
                        .background(PSBrushPresets.index == i ? Color.accentColor.opacity(0.35) : .clear, in: RoundedRectangle(cornerRadius: 4))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .font(.system(size: 11))
        .padding(12)
        .frame(width: 260)
        .environment(\.colorScheme, .dark)
    }

    private func row(_ title: String, _ v: Binding<Double>, _ r: ClosedRange<Double>, _ unit: String) -> some View {
        HStack {
            Text(title).frame(width: 60, alignment: .leading)
            Slider(value: v, in: r)
            Text("\(Int(v.wrappedValue.rounded())) \(unit)").monospacedDigit().frame(width: 56, alignment: .trailing)
        }
    }
}
