import AppKit
import PhotonCore
import SwiftUI

// Owner: transform agent. Move tool, Free Transform (⌘T), nudges, align/distribute.

/// Free Transform in progress (the box, handles, the layers being transformed and their start transforms).
struct TransformToolState {
    var session: FreeTransformSession?
    var isActive: Bool { session != nil }
}

struct FreeTransformSession {
    /// The placed layers that follow the box (groups expanded, locked ones left out).
    var layerIDs: [UUID]
    var startTransforms: [UUID: LayerTransform]
    /// The box when Free Transform began; the layers get `box.map(from: startBox)`.
    var startBox: TransformBox
    var box: TransformBox
    /// The document before, for Esc.
    var before: PhotonDocument
    var drag: Drag?

    enum Drag {
        case move(from: CGPoint, box: TransformBox)
        case scale(TransformBox.Handle, box: TransformBox)
        case rotate(from: CGPoint, box: TransformBox)
    }

    var map: CGAffineTransform { box.map(from: startBox) }
}

/// The Move tool's own settings (the options bar shows them).
@MainActor enum MoveToolSettings {
    /// Photoshop's "Show Transform Controls": the selected layers' box with handles; dragging a
    /// handle starts Free Transform.
    static var showTransformControls: Bool {
        get { UserDefaults.standard.object(forKey: "ps.showTransformControls") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "ps.showTransformControls") }
    }
}

/// Hit radius for handles, in canvas px (8 view points at the current zoom).
@MainActor private func handleRadius(_ doc: DocumentModel) -> Double { 8 / Double(max(doc.viewScale, 0.0001)) }

final class MoveToolHandler: CanvasToolHandler {
    static let shared = MoveToolHandler()

    private var startPoint = CGPoint.zero
    private var startTransforms: [UUID: LayerTransform] = [:]
    /// The drag went to a transform handle: Free Transform handles it.
    private var forwarding = false

    func down(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        NudgeBurst.finish(doc)
        forwarding = false
        // A handle of the transform controls: switch to Free Transform for this drag.
        if MoveToolSettings.showTransformControls, let box = controlsBox(doc),
           box.handle(at: e.point, radius: handleRadius(doc)) != nil {
            doc.beginFreeTransform()
            if doc.transformState.isActive {
                forwarding = true
                TransformToolHandler.shared.down(e, doc: doc, session: session)
                return
            }
        }
        // Auto-Select (⌘ flips it for this drag): pick the layer under the pointer.
        if session.autoSelect != e.modifiers.contains(.command) {
            guard let hit = doc.document.hitTest(e.point) else { startTransforms = [:]; return }
            if e.modifiers.contains(.shift) {
                if !doc.selectedLayerIDs.contains(hit) { doc.selectedLayerIDs.append(hit) }
            } else if !doc.selectedLayerIDs.contains(hit) {
                doc.activeLayerID = hit
            }
        }
        if e.modifiers.contains(.option) { doc.duplicateSelected() }   // ⌥-drag copies, then moves the copies
        startPoint = e.point
        let ids = doc.document.movableLayers(for: doc.selectedLayerIDs)
        startTransforms = Dictionary(uniqueKeysWithValues: ids.compactMap { id in
            doc.document.layer(id)?.content.transform.map { (id, $0) }
        })
        if !startTransforms.isEmpty { doc.beginGesture(label: "Move") }
    }

    func drag(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        if forwarding { TransformToolHandler.shared.drag(e, doc: doc, session: session); return }
        guard !startTransforms.isEmpty else { return }
        var d = CGPoint(x: e.point.x - startPoint.x, y: e.point.y - startPoint.y)
        if e.modifiers.contains(.shift) { d = constrainTo45(d) }
        let starts = startTransforms
        doc.live { doc in
            for (id, t) in starts {
                var u = t; u.x += Double(d.x); u.y += Double(d.y)
                doc.update(id) { $0.content.transform = u }
            }
        }
    }

    func up(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        if forwarding {
            TransformToolHandler.shared.up(e, doc: doc, session: session)
            forwarding = false
            return
        }
        guard !startTransforms.isEmpty else { return }
        startTransforms = [:]
        doc.endGesture(label: "Move")
    }

    func key(_ event: NSEvent, doc: DocumentModel, session: DocumentSession) -> Bool {
        guard let (dx, dy) = arrowDelta(event) else { return false }
        doc.nudge(dx: dx, dy: dy)
        return true
    }

    func overlay(doc: DocumentModel, session: DocumentSession, mapping: CanvasMapping) -> AnyView? {
        guard MoveToolSettings.showTransformControls, let box = controlsBox(doc) else { return nil }
        return AnyView(box.overlay(mapping, reference: false))
    }

    /// The box the transform controls show: one layer's own (turned) box, or the union of several.
    func controlsBox(_ doc: DocumentModel) -> TransformBox? {
        doc.transformBoxForSelection()
    }
}

/// Arrow keys → px (⇧ = 10).
func arrowDelta(_ event: NSEvent) -> (Double, Double)? {
    let step: Double = event.modifierFlags.contains(.shift) ? 10 : 1
    switch event.keyCode {
    case 123: return (-step, 0)
    case 124: return (step, 0)
    case 125: return (0, step)
    case 126: return (0, -step)
    default: return nil
    }
}

final class TransformToolHandler: CanvasToolHandler {
    static let shared = TransformToolHandler()

    func down(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        guard var s = doc.transformState.session else { return }
        if e.clickCount >= 2, s.box.contains(e.point) { doc.commitTransform(); return }   // double-click inside commits
        if let h = s.box.handle(at: e.point, radius: handleRadius(doc)) {
            s.drag = .scale(h, box: s.box)
        } else if s.box.contains(e.point) {
            s.drag = .move(from: e.point, box: s.box)
        } else {
            s.drag = .rotate(from: e.point, box: s.box)
        }
        doc.transformState.session = s
    }

    func drag(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        guard var s = doc.transformState.session, let drag = s.drag else { return }
        let shift = e.modifiers.contains(.shift), option = e.modifiers.contains(.option)
        switch drag {
        case .move(let from, let box):
            var d = CGPoint(x: e.point.x - from.x, y: e.point.y - from.y)
            if shift { d = constrainTo45(d) }
            s.box = box.moved(by: d)
        case .scale(let h, let box):
            // Photoshop 2019+: proportional by default, ⇧ frees it; ⌥ from the centre.
            s.box = box.resized(h, to: e.point, proportional: !shift, fromCenter: option)
        case .rotate(let from, let box):
            s.box = box.rotated(from: from, to: e.point, snap: shift)
        }
        doc.transformState.session = s
        doc.applyTransformBox()
    }

    func up(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        doc.transformState.session?.drag = nil
    }

    func key(_ event: NSEvent, doc: DocumentModel, session: DocumentSession) -> Bool {
        switch event.keyCode {
        case 36, 76: doc.commitTransform(); return true        // Return, Enter
        case 53: doc.cancelTransform(); return true            // Esc
        default:
            guard let (dx, dy) = arrowDelta(event) else { return false }
            doc.nudge(dx: dx, dy: dy)
            return true
        }
    }

    func overlay(doc: DocumentModel, session: DocumentSession, mapping: CanvasMapping) -> AnyView? {
        guard let s = doc.transformState.session else { return nil }
        let outlines = s.layerIDs.count > 1 ? s.layerIDs.compactMap { id in doc.document.layer(id).flatMap { doc.document.corners(of: $0) } } : []
        var label: String?
        if case .rotate = s.drag { label = String(format: "%.1f°", s.box.rotation) }
        if case .scale = s.drag {
            label = String(format: "W: %.1f%%  H: %.1f%%", s.box.width / s.startBox.width * 100, s.box.height / s.startBox.height * 100)
        }
        return AnyView(s.box.overlay(mapping, outlines: outlines, label: label))
    }

    var cursor: NSCursor { .arrow }
}

/// Arrow-key nudges within ~0.6 s of each other make one History step.
@MainActor enum NudgeBurst {
    private static var tokens: [UUID: Int] = [:]

    static func nudge(_ doc: DocumentModel) {
        if tokens[doc.id] == nil { doc.beginGesture(label: "Nudge") }
        let token = (tokens[doc.id] ?? 0) &+ 1
        tokens[doc.id] = token
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(600))
            if tokens[doc.id] == token { finish(doc) }
        }
    }

    /// Ends a burst now (before another edit starts).
    static func finish(_ doc: DocumentModel) {
        guard tokens.removeValue(forKey: doc.id) != nil else { return }
        doc.endGesture(label: "Nudge")
    }
}

extension DocumentModel {
    /// ⌘T on the selected layers.
    func beginFreeTransform() {
        guard !transformState.isActive else { return }
        NudgeBurst.finish(self)
        let ids = document.movableLayers(for: selectedLayerIDs)
        guard !ids.isEmpty, let box = transformBox(for: ids) else { NSSound.beep(); return }
        let starts = Dictionary(uniqueKeysWithValues: ids.compactMap { id in document.layer(id)?.content.transform.map { (id, $0) } })
        transformState.session = FreeTransformSession(layerIDs: ids, startTransforms: starts, startBox: box, box: box, before: document)
        beginGesture(label: "Free Transform")
    }

    func commitTransform() {
        guard transformState.isActive else { return }
        transformState.session = nil
        endGesture(label: "Free Transform")
    }

    func cancelTransform() {
        guard let s = transformState.session else { return }
        transformState.session = nil
        live { $0 = s.before }
        endGesture()
    }

    /// Re-places the transformed layers from the box (during Free Transform).
    func applyTransformBox() {
        guard let s = transformState.session else { return }
        let m = s.map
        live { d in
            for (id, t) in s.startTransforms { d.update(id) { $0.content.transform = t.applying(m) } }
        }
    }

    /// One layer: its own turned box; several: the box around them all.
    func transformBox(for ids: [UUID]) -> TransformBox? {
        if ids.count == 1, let l = document.layer(ids[0]), let t = l.content.transform {
            return TransformBox(layer: t, content: l.contentSize(canvas: document.canvas))
        }
        return document.bounds(of: ids).map { TransformBox(rect: $0) }
    }

    /// The transform controls' box for what's selected (nil if nothing placed is selected).
    func transformBoxForSelection() -> TransformBox? {
        transformBox(for: document.movableLayers(for: selectedLayerIDs))
    }

    /// Arrow keys with Move (⇧ = 10 px). During Free Transform the box moves.
    func nudge(dx: Double, dy: Double) {
        if var s = transformState.session {
            s.box = s.box.moved(by: CGPoint(x: dx, y: dy))
            transformState.session = s
            applyTransformBox()
            return
        }
        let ids = document.movableLayers(for: selectedLayerIDs)
        guard !ids.isEmpty else { return }
        NudgeBurst.nudge(self)
        live { $0.transformLayers(ids, by: CGAffineTransform(translationX: dx, y: dy)) }
    }

    /// The selected layers (or groups) with bounds, for align/distribute.
    private var arrangeItems: [(id: UUID, bounds: CGRect)] {
        selectedLayerIDs.compactMap { id in
            guard let l = document.layer(id), l.locks.canMove, !l.isBackground, let b = document.bounds(of: l) else { return nil }
            return (id, b)
        }
    }

    private func move(_ offsets: [UUID: CGPoint], label: String) {
        guard offsets.values.contains(where: { $0 != .zero }) else { return }
        NudgeBurst.finish(self)
        change(label: label) { d in
            for (id, o) in offsets where o != .zero {
                d.transformLayers(d.movableLayers(for: [id]), by: CGAffineTransform(translationX: o.x, y: o.y))
            }
        }
    }

    /// Align edges of the selected layers (one layer: to the canvas).
    func align(_ edge: AlignEdge) {
        move(LayerArrange.align(arrangeItems, to: edge, canvas: document.canvasRect), label: "Align")
    }

    /// Distribute 3 or more layers.
    func distribute(_ edge: AlignEdge) {
        move(LayerArrange.distribute(arrangeItems, by: edge), label: "Distribute")
    }

    var canAlign: Bool { !arrangeItems.isEmpty }
    var canDistribute: Bool { arrangeItems.count >= 3 }

    /// Edit ▸ Transform ▸ Flip / Rotate 90° on the selected layers (about their combined centre).
    /// During Free Transform these act on the box.
    func flipSelected(horizontal: Bool) {
        transformSelected(label: horizontal ? "Flip Horizontal" : "Flip Vertical",
                          CGAffineTransform(scaleX: horizontal ? -1 : 1, y: horizontal ? 1 : -1))
    }

    func rotateSelected90(clockwise: Bool) {
        transformSelected(label: clockwise ? "Rotate 90° Clockwise" : "Rotate 90° Counter Clockwise",
                          CGAffineTransform(a: 0, b: clockwise ? 1 : -1, c: clockwise ? -1 : 1, d: 0, tx: 0, ty: 0))
    }

    func rotateSelected180() {
        transformSelected(label: "Rotate 180°", CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: 0, ty: 0))
    }

    /// `linear` about the centre of the selection (or of the Free Transform box).
    private func transformSelected(label: String, _ linear: CGAffineTransform) {
        if var s = transformState.session {
            let c = s.box.center
            let m = CGAffineTransform(translationX: -c.x, y: -c.y).concatenating(linear).concatenating(CGAffineTransform(translationX: c.x, y: c.y))
            // the box itself follows (its own frame turns/flips with it)
            let t = LayerTransform(x: c.x, y: c.y, scaleX: s.box.width, scaleY: s.box.height, rotation: s.box.rotation).applying(m)
            s.box = TransformBox(center: CGPoint(x: t.x, y: t.y), width: t.scaleX, height: t.scaleY, rotation: t.rotation)
            transformState.session = s
            applyTransformBox()
            return
        }
        let ids = document.movableLayers(for: selectedLayerIDs)
        guard let b = document.bounds(of: ids) else { return }
        NudgeBurst.finish(self)
        let m = CGAffineTransform(translationX: -b.midX, y: -b.midY).concatenating(linear)
            .concatenating(CGAffineTransform(translationX: b.midX, y: b.midY))
        change(label: label) { $0.transformLayers(ids, by: m) }
    }
}

// MARK: - Options bar pieces (the chrome agent embeds these)

/// Move tool options: Auto-Select, Show Transform Controls, align and distribute.
struct MoveOptionsView: View {
    @Bindable var session: DocumentSession
    @State private var showControls = MoveToolSettings.showTransformControls

    var body: some View {
        HStack(spacing: 12) {
            Toggle("Auto-Select", isOn: $session.autoSelect).toggleStyle(.checkbox)
            Toggle("Show Transform Controls", isOn: $showControls).toggleStyle(.checkbox)
                .onChange(of: showControls) { _, v in MoveToolSettings.showTransformControls = v }
            Divider().frame(height: 16)
            if let doc = session.active {
                AlignButtons(doc: doc)
            }
        }
        .controlSize(.small)
    }
}

struct AlignButtons: View {
    @Bindable var doc: DocumentModel

    var body: some View {
        HStack(spacing: 2) {
            ForEach(AlignEdge.allCases, id: \.self) { edge in
                Button { doc.align(edge) } label: { Image(systemName: edge.alignSymbol) }
                    .help("Align \(edge.title)")
                    .disabled(!doc.canAlign)
            }
            Divider().frame(height: 16).padding(.horizontal, 4)
            ForEach(AlignEdge.allCases, id: \.self) { edge in
                Button { doc.distribute(edge) } label: { Image(systemName: edge.distributeSymbol) }
                    .help("Distribute \(edge.title)")
                    .disabled(!doc.canDistribute)
            }
        }
        .buttonStyle(.borderless)
    }
}

extension AlignEdge {
    var title: String {
        switch self {
        case .left: "Left Edges"
        case .horizontalCenter: "Horizontal Centers"
        case .right: "Right Edges"
        case .top: "Top Edges"
        case .verticalCenter: "Vertical Centers"
        case .bottom: "Bottom Edges"
        }
    }
    var alignSymbol: String {
        switch self {
        case .left: "align.horizontal.left"
        case .horizontalCenter: "align.horizontal.center"
        case .right: "align.horizontal.right"
        case .top: "align.vertical.top"
        case .verticalCenter: "align.vertical.center"
        case .bottom: "align.vertical.bottom"
        }
    }
    var distributeSymbol: String {
        switch self {
        case .left: "distribute.horizontal.left"
        case .horizontalCenter: "distribute.horizontal.center"
        case .right: "distribute.horizontal.right"
        case .top: "distribute.vertical.top"
        case .verticalCenter: "distribute.vertical.center"
        case .bottom: "distribute.vertical.bottom"
        }
    }
}

/// Free Transform options: X/Y (reference point), W/H %, angle, then cancel / commit.
struct TransformOptionsView: View {
    @Bindable var doc: DocumentModel

    var body: some View {
        if let s = doc.transformState.session {
            HStack(spacing: 10) {
                field("X:", s.box.center.x, unit: "px") { v in edit { $0.center.x = v } }
                field("Y:", s.box.center.y, unit: "px") { v in edit { $0.center.y = v } }
                Divider().frame(height: 16)
                field("W:", s.box.width / s.startBox.width * 100, unit: "%") { v in edit { $0.width = s.startBox.width * v / 100 } }
                field("H:", s.box.height / s.startBox.height * 100, unit: "%") { v in edit { $0.height = s.startBox.height * v / 100 } }
                field("∠", s.box.rotation, unit: "°") { v in edit { $0.rotation = v } }
                Spacer().frame(width: 8)
                Button { doc.cancelTransform() } label: { Image(systemName: "nosign") }.help("Cancel transform (Esc)")
                Button { doc.commitTransform() } label: { Image(systemName: "checkmark") }.help("Commit transform (Return)")
            }
            .controlSize(.small)
        }
    }

    private func edit(_ f: (inout TransformBox) -> Void) {
        guard var s = doc.transformState.session else { return }
        f(&s.box)
        doc.transformState.session = s
        doc.applyTransformBox()
    }

    private func field(_ label: String, _ value: Double, unit: String, set: @escaping (Double) -> Void) -> some View {
        HStack(spacing: 3) {
            Text(label).foregroundStyle(.secondary)
            TextField("", value: Binding(get: { (value * 10).rounded() / 10 }, set: set), format: .number.precision(.fractionLength(0...1)))
                .textFieldStyle(.roundedBorder)
                .frame(width: 58)
            Text(unit).foregroundStyle(.secondary)
        }
    }
}

// MARK: - Harness

extension PSHarness {
    /// --ps-test-doc: a document with a white Background and two image layers, without files.
    /// --ps-transform x,y,scale,rotation (active layer) · --ps-free-transform · --ps-canvas-size WxH[:anchor]
    /// --ps-image-size WxH · --ps-rotate-canvas 90|180|270|flipH|flipV · --ps-crop x,y,w,h[,angle]
    /// --ps-reveal-all · --ps-trim · --ps-align left|horizontalCenter|… · --ps-transform-png out.png
    /// --ps-tx-tool <tool> · --ps-crop-box x,y,w,h[,angle] · --ps-tx-drag x1,y1,x2,y2[,shift,option,command] · --ps-tx-key return|esc|[shift-]left…
    static func transform(_ a: [String], session: DocumentSession) async {
        if a.contains("--ps-test-doc") { makeTestDocument(session) }
        guard let doc = session.active else { return }
        if let v = value(a, "--ps-transform") {
            let n = v.split(separator: ",").compactMap { Double($0) }
            if n.count >= 2, let id = doc.activeLayerID {
                doc.change(label: "Free Transform") { d in
                    d.update(id) { l in
                        guard var t = l.content.transform else { return }
                        t.x = n[0]; t.y = n[1]
                        if n.count > 2 { t.scaleX = n[2] * (t.scaleX < 0 ? -1 : 1); t.scaleY = n[2] * (t.scaleY < 0 ? -1 : 1) }
                        if n.count > 3 { t.rotation = n[3] }
                        l.content.transform = t
                    }
                }
            }
        }
        if let v = value(a, "--ps-image-size"), let (w, h) = size(v) { doc.resizeImage(width: w, height: h) }
        if let v = value(a, "--ps-canvas-size") {
            let parts = v.split(separator: ":")
            if let (w, h) = size(String(parts[0])) {
                doc.resizeCanvas(width: w, height: h, anchor: parts.count > 1 ? CanvasAnchor(rawValue: String(parts[1])) ?? .center : .center)
            }
        }
        for v in values(a, "--ps-rotate-canvas") {
            switch v {
            case "flipH": doc.flipCanvas(horizontal: true)
            case "flipV": doc.flipCanvas(horizontal: false)
            default: if let deg = Int(v) { doc.rotateCanvas(quarterTurns: deg / 90) }
            }
        }
        if let v = value(a, "--ps-crop") {
            let n = v.split(separator: ",").compactMap { Double($0) }
            if n.count >= 4 { doc.crop(to: CGRect(x: n[0], y: n[1], width: n[2], height: n[3]), angle: n.count > 4 ? n[4] : 0) }
        }
        if a.contains("--ps-reveal-all") { doc.revealAll() }
        if a.contains("--ps-trim") { doc.trim() }
        for v in values(a, "--ps-align") { if let e = AlignEdge(rawValue: v) { doc.align(e) } }
        if a.contains("--ps-free-transform") { doc.beginFreeTransform() }
        if let v = value(a, "--ps-tx-tool"), let t = PSTool(rawValue: v) { session.tool = t }
        if let v = value(a, "--ps-crop-box") {
            let n = v.split(separator: ",").compactMap { Double($0) }
            if n.count >= 4 {
                doc.cropState.box = TransformBox(center: CGPoint(x: n[0] + n[2] / 2, y: n[1] + n[3] / 2), width: n[2], height: n[3],
                                                 rotation: n.count > 4 ? n[4] : 0)
            }
        }
        // Simulated pointer drags through the current tool, canvas px: x1,y1,x2,y2[,shift|option|command…]
        for v in values(a, "--ps-tx-drag") { simulateDrag(v, doc: doc, session: session) }
        for v in values(a, "--ps-tx-key") { simulateKey(v, doc: doc, session: session) }
        if let v = value(a, "--ps-sheet-png") { TransformDebugRender.writeSheet(v, doc: doc) }
        if let out = value(a, "--ps-transform-png") { TransformDebugRender.write(doc: doc, session: session, to: URL(fileURLWithPath: out)) }
        print("ps-transform:", "\(doc.document.canvas.width)x\(doc.document.canvas.height)",
              doc.document.allLayers.compactMap { l in
                  doc.document.bounds(of: l).map { b in
                      "\(l.name)@\(Int(b.minX.rounded())),\(Int(b.minY.rounded())) \(Int(b.width.rounded()))x\(Int(b.height.rounded()))"
                        + (l.content.transform.map { String(format: " %.0f°", $0.rotation) } ?? "")
                  }
              },
              "history:", doc.historyLabels)
    }

    private static func simulateDrag(_ v: String, doc: DocumentModel, session: DocumentSession) {
        let parts = v.split(separator: ",")
        let n = parts.prefix(4).compactMap { Double($0) }
        guard n.count == 4 else { return }
        var mods: NSEvent.ModifierFlags = []
        for m in parts.dropFirst(4) {
            switch m {
            case "shift": mods.insert(.shift)
            case "option": mods.insert(.option)
            case "command": mods.insert(.command)
            default: break
            }
        }
        if doc.viewScale <= 0 || doc.viewScale == 1 { doc.viewScale = 0.5 }
        func ev(_ x: Double, _ y: Double) -> CanvasEvent { CanvasEvent(point: CGPoint(x: x, y: y), viewPoint: .zero, modifiers: mods) }
        func handler() -> CanvasToolHandler? { CanvasTools.handler(for: session.tool, doc: doc) }
        guard let h = handler() else { return }
        h.down(ev(n[0], n[1]), doc: doc, session: session)
        // the handler can change mid-gesture (Move → Free Transform on a handle), as in the app
        for i in 1...8 {
            let t = Double(i) / 8
            h.drag(ev(n[0] + (n[2] - n[0]) * t, n[1] + (n[3] - n[1]) * t), doc: doc, session: session)
        }
        h.up(ev(n[2], n[3]), doc: doc, session: session)
    }

    private static func simulateKey(_ v: String, doc: DocumentModel, session: DocumentSession) {
        let codes: [String: UInt16] = ["return": 36, "enter": 76, "esc": 53, "left": 123, "right": 124, "down": 125, "up": 126]
        let shift = v.hasPrefix("shift-")
        guard let code = codes[shift ? String(v.dropFirst(6)) : v],
              let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: shift ? .shift : [], timestamp: 0,
                                       windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                                       isARepeat: false, keyCode: code)
        else { return }
        _ = CanvasTools.handler(for: session.tool, doc: doc)?.key(e, doc: doc, session: session)
    }

    private static func size(_ v: String) -> (Int, Int)? {
        let p = v.lowercased().split(separator: "x").compactMap { Int($0) }
        return p.count == 2 ? (p[0], p[1]) : nil
    }

    private static func makeTestDocument(_ session: DocumentSession) {
        guard let pkg = try? DocumentPackage.newUntitled() else { return }
        let canvas = DocCanvas(width: 1600, height: 1000, ppi: 300)
        var bg = DocLayer(.fill(FillContent(.solid(RGB(1, 1, 1)))), name: "Background")
        bg.isBackground = true; bg.locks.all = true
        let a = DocLayer(.image(ImageContent(assetID: "missing-a.jpg", pixelWidth: 600, pixelHeight: 400,
                                             transform: LayerTransform(x: 500, y: 400))), name: "Photo A")
        let b = DocLayer(.image(ImageContent(assetID: "missing-b.jpg", pixelWidth: 400, pixelHeight: 500,
                                             transform: LayerTransform(x: 1100, y: 550, rotation: 15))), name: "Photo B")
        let model = DocumentModel(document: PhotonDocument(canvas: canvas, layers: [bg, a, b]), package: pkg, fileURL: nil)
        model.activeLayerID = b.id
        session.add(model)
    }
}
