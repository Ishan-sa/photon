import AppKit
import PhotonCore
import SwiftUI

extension DocumentModel {
    /// Slider drags and typed values in Properties: one History step named `label`.
    func editGesture(_ label: String) -> EditGesture {
        EditGesture(begin: { [weak self] in self?.beginGesture(label: label) }, end: { [weak self] in self?.endGesture() })
    }

    /// For controls that report every tiny change with no start or end (colour wells): the changes
    /// group into one History step until they pause.
    func coalescedChange(_ label: String, _ body: (inout PhotonDocument) -> Void) {
        CoalescedEdits.touch(self, label: label)
        live(body)
    }
}

@MainActor enum CoalescedEdits {
    private static var timers: [UUID: Timer] = [:]

    /// Ends the group now (before Undo, or another edit).
    static func finish(_ doc: DocumentModel) {
        guard let t = timers.removeValue(forKey: doc.id) else { return }
        t.invalidate()
        doc.endGesture()
    }

    static func touch(_ doc: DocumentModel, label: String) {
        if timers[doc.id] == nil { doc.beginGesture(label: label) }
        timers[doc.id]?.invalidate()
        timers[doc.id] = Timer.scheduledTimer(withTimeInterval: 0.7, repeats: false) { [weak doc] _ in
            MainActor.assumeIsolated {
                guard let doc else { return }
                timers[doc.id] = nil
                doc.endGesture()
            }
        }
    }
}

/// Photoshop's Properties for the active layer of a document.
struct DocLayerProperties: View {
    @Bindable var doc: DocumentModel
    let layer: DocLayer

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if layer.isFrame { FrameProperties(doc: doc, layer: layer) }                   // Frames/
            if layer.isGenerative { GenerativeProperties(doc: doc, layer: layer) }         // Generative/
            switch layer.content {
            case .paint where layer.isEmptyFrame: EmptyView()
            case .adjustment(.colorLookup(let p)):
                ColorLookupEditor(doc: doc, layer: layer, lookup: p)          // Adjust/ColorLookupEditor.swift
            case .adjustment(let a):
                adjustment(a)
            case .image(let i):
                TransformFields(doc: doc, layer: layer)
                Divider()
                HStack {
                    Image(systemName: "doc.richtext").foregroundStyle(.secondary)
                    Text(i.originalName ?? "Embedded image").font(.callout).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Text("\(i.pixelWidth) × \(i.pixelHeight)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                if LinkedAssets.holdsDocument(i) {                                          // linked agent: a nested document
                    Button("Edit Contents") { doc.editContents(layer.id) }.controlSize(.small)
                        .help("Opens the smart object's document in a tab; saving it updates this layer")
                } else {
                    Button("Edit in Camera Raw…") { CameraRawWindow.open(layer: layer.id, in: doc) }
                        .controlSize(.small)
                        .help("Filter ▸ Camera Raw Filter\(psKeyHint("filter.cameraRaw")): this layer's own develop settings")
                }
            case .paint, .text:
                if layer.isBackground { backgroundSection } else { TransformFields(doc: doc, layer: layer) }
            case .shape:
                LiveShapeProperties(doc: doc, layer: layer)   // shapes agent: Photoshop/Shapes/ShapeProperties.swift
            case .fill(let f):
                if layer.isBackground { backgroundSection } else { FillEditor(doc: doc, layer: layer, fill: f) }
            case .group(let g) where g.artboard != nil:
                ArtboardProperties(doc: doc, layer: layer)                 // artboards (Artboards/)
            case .group(let g):
                Toggle("Pass Through", isOn: Binding(get: { g.passThrough }, set: { doc.setBlend($0 ? nil : .normal) }))
                    .controlSize(.small)
                    .help("Pass Through: the group's layers blend with everything below. Off: they blend with each other first, then the group blends as one layer.")
                Text("\(layer.children.count) layer\(layer.children.count == 1 ? "" : "s")").font(.caption).foregroundStyle(.secondary)
            }
            if !layer.isBackground, !layer.isArtboard { DocMaskSection(doc: doc, layer: layer) }   // artboards take no masks
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            LayerKindIcon(layer: layer, size: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.callout.weight(.semibold))
                Text(layer.name).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if case .adjustment(let a) = layer.content {
                Button("Reset") {
                    doc.updateLayer(layer.id, label: "Modify \(a.kind.label) Layer") { $0.content = .adjustment(a.kind.defaultAdjustment) }
                }
                .buttonStyle(.link).font(.caption)
            }
        }
    }

    private var title: String {
        if layer.isBackground { return "Background" }
        if case .adjustment(let a) = layer.content { return a.kind.label }
        return layer.kindLabel
    }

    @ViewBuilder private func adjustment(_ a: Adjustment) -> some View {
        let label = "Modify \(a.kind.label) Layer"
        let id = layer.id
        AdjustmentEditor(adjustment: Binding(get: { a }, set: { v in doc.updateLayer(id, label: label) { $0.content = .adjustment(v) } }),
                         gesture: doc.editGesture(label), gray: doc.document.canvas.isGray, ink: doc.document.canvas.isCMYK, lab: doc.document.canvas.isLab)
            .environment(\.hueEyedropperTarget, HueEyedropperTarget(doc: doc, layer: id))
            .id(layer.id)
    }

    private var backgroundSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("The Background is locked: it can't move, be transparent, or go anywhere but the bottom.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Button("Convert to Layer") { doc.convertBackground() }.controlSize(.small).disabled(doc.document.canvas.isFlat)
        }
    }
}

// MARK: - Transform

/// W, H, X, Y and angle for layers placed on the canvas (Photoshop's Properties ▸ Transform).
/// Dragging a label scrubs, typing sets; each is one History step.
struct TransformFields: View {
    @Bindable var doc: DocumentModel
    let layer: DocLayer
    @State private var linked = true
    /// Where a pixel layer has pixels (content px): the box these fields are about.
    @State private var pixels: (layer: UUID, rect: CGRect)?

    /// What the pixels depend on: measured again when it changes, not when the layer moves.
    private struct Painted: Equatable { var layer: UUID; var paint: PaintContent? }
    private var painted: Painted {
        guard case .paint(var p) = layer.content else { return Painted(layer: layer.id) }
        p.transform = LayerTransform(x: 0, y: 0)
        return Painted(layer: layer.id, paint: p)
    }

    var body: some View {
        fields.task(id: painted) {
            guard case .paint = layer.content else { pixels = nil; return }
            // off the main thread, and once a stroke has settled: this must never hold up the brush
            if pixels?.layer == layer.id { try? await Task.sleep(for: .milliseconds(200)) }
            guard !Task.isCancelled else { return }
            let r = doc.renderer, l = layer, d = doc.document
            let rect = await Task.detached(priority: .userInitiated) { r.visibleContent(of: l, in: d) }.value
            if !Task.isCancelled { pixels = rect.map { (l.id, $0) } }
        }
    }

    @ViewBuilder private var fields: some View {
        if let t = layer.content.transform {
            let whole = DocumentRenderer.contentSize(of: layer, in: doc.document)
            let plain = !t.isDistorted && layer.content.effectiveWarp == nil
            let part = pixels.flatMap { $0.layer == layer.id && plain ? $0.rect : nil } ?? CGRect(origin: .zero, size: whole)
            let size = part.size
            let b = part.size == whole ? t.bounds(content: whole) : TransformBox(layer: t, content: whole, part: part).outerRect
            // sized, turned and flipped about the middle of what's there
            let steady = { (n: LayerTransform) -> LayerTransform in
                let from = TransformBox(layer: t, content: whole, part: part).center, to = TransformBox(layer: n, content: whole, part: part).center
                var n = n
                n.x += from.x - to.x; n.y += from.y - to.y
                return n
            }
            let movable = layer.locks.canMove && !layer.isBackground
            VStack(alignment: .leading, spacing: 6) {
                Text("TRANSFORM").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary)
                HStack(spacing: 6) {
                    field("W:", size.width * abs(t.scaleX), movable) { w in
                        var n = t
                        let s = w / max(size.width, 1)
                        let ratio = s / max(abs(t.scaleX), 1e-6)
                        n.scaleX = (t.scaleX < 0 ? -1 : 1) * s
                        if linked { n.scaleY = t.scaleY * ratio }
                        return steady(n)
                    }
                    Button { linked.toggle() } label: {
                        Image(systemName: linked ? "link" : "link.badge.plus").font(.system(size: 10))
                            .foregroundStyle(linked ? Color.primary : Color.secondary)
                    }
                    .buttonStyle(.borderless).help("Keep proportions")
                    field("H:", size.height * abs(t.scaleY), movable) { h in
                        var n = t
                        let s = h / max(size.height, 1)
                        let ratio = s / max(abs(t.scaleY), 1e-6)
                        n.scaleY = (t.scaleY < 0 ? -1 : 1) * s
                        if linked { n.scaleX = t.scaleX * ratio }
                        return steady(n)
                    }
                }
                HStack(spacing: 6) {
                    field("X:", b.minX, movable) { x in var n = t; n.x += x - b.minX; return n }
                    Color.clear.frame(width: 14, height: 1)
                    field("Y:", b.minY, movable) { y in var n = t; n.y += y - b.minY; return n }
                }
                HStack(spacing: 6) {
                    ScrubbyField(label: "Angle:", value: t.rotation, range: -180...180, suffix: "°", decimals: 1, fieldWidth: 44,
                                 pointsPerUnit: 2, showsSlider: false, enabled: movable,
                                 begin: { doc.beginGesture(label: "Transform") },
                                 set: { a in apply { var n = t; n.rotation = a; return steady(n) } },
                                 end: { doc.endGesture() })
                    Spacer()
                    Button { apply { var n = t; n.scaleX = -n.scaleX; return steady(n) } } label: {
                        Image(systemName: "arrow.left.and.right.righttriangle.left.righttriangle.right")
                    }
                    .buttonStyle(.borderless).disabled(!movable).help("Flip horizontal")
                    Button { apply { var n = t; n.scaleY = -n.scaleY; return steady(n) } } label: {
                        Image(systemName: "arrow.up.and.down.righttriangle.up.righttriangle.down")
                    }
                    .buttonStyle(.borderless).disabled(!movable).help("Flip vertical")
                }
                if !movable && !layer.isBackground {
                    Text("Position is locked.").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func field(_ label: String, _ value: Double, _ enabled: Bool, _ make: @escaping (Double) -> LayerTransform) -> some View {
        ScrubbyField(label: label, value: value.rounded() == 0 ? 0 : value.rounded(), range: -100_000...100_000, suffix: "px", decimals: 0,
                     fieldWidth: 54, pointsPerUnit: 1, showsSlider: false, enabled: enabled,
                     begin: { doc.beginGesture(label: "Transform") },
                     set: { v in apply { make(v) } },
                     end: { doc.endGesture() })
    }

    private func apply(_ make: () -> LayerTransform) {
        let t = make()
        doc.updateLayer(layer.id, label: "Transform") { $0.content.transform = t }
    }
}

// MARK: - Fill layers

struct FillEditor: View {
    @Bindable var doc: DocumentModel
    let layer: DocLayer
    let fill: FillContent

    private func set(_ kind: FillContent.Kind, label: String) {
        doc.coalescedChange(label) { d in d.update(layer.id) { $0.content = .fill(FillContent(kind)) } }
    }

    var body: some View {
        switch fill.kind {
        case .solid(let c):
            HStack {
                Text("Color").font(.callout)
                Spacer()
                RGBWell(color: Binding(get: { c }, set: { set(.solid($0), label: "Modify Color Fill Layer") }))
            }
            Button("Use Foreground Color") { set(.solid(DocumentSession.shared.foreground), label: "Modify Color Fill Layer") }
                .controlSize(.small)
        case .gradient(let g):
            let label = "Modify Gradient Fill Layer"
            let bind = Binding<GradientFill>(get: { g }, set: { set(.gradient($0), label: label) })
            GradientBar(stops: g.reverse ? g.stops.reversed().map { GradientStop(1 - $0.location, $0.color) } : g.stops)
            HStack {
                Text("From").font(.callout)
                RGBWell(color: bind.stops[0].color)
                Spacer()
                Text("To").font(.callout)
                RGBWell(color: bind.stops[g.stops.count - 1].color)
            }
            Picker("Style", selection: bind.style) {
                ForEach(GradientStyle.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
            }
            .controlSize(.small)
            HStack {
                ScrubbyField(label: "Angle:", value: g.angle, range: -180...180, suffix: "°", fieldWidth: 36, pointsPerUnit: 1,
                             showsSlider: false, begin: { doc.beginGesture(label: label) },
                             set: { v in var n = g; n.angle = v; set(.gradient(n), label: label) }, end: { doc.endGesture() })
                Spacer()
                ScrubbyField(label: "Scale:", value: g.scale, range: 10...150, begin: { doc.beginGesture(label: label) },
                             set: { v in var n = g; n.scale = v; set(.gradient(n), label: label) }, end: { doc.endGesture() })
            }
            Toggle("Reverse", isOn: bind.reverse).controlSize(.small)
        case .pattern(let p):                                                                    // patterns agent
            PatternFillEditor(doc: doc, layer: layer, pattern: p)
        }
    }
}

// MARK: - Masks

/// Properties ▸ Masks, as Photoshop lays it out: Layer Mask / Vector Mask switch, Density and
/// Feather, Refine (Select and Mask…, Color Range…, Invert), then load-as-selection, Apply Mask,
/// Disable/Enable and Delete. Shows the vector mask's settings when its thumbnail is targeted.
struct DocMaskSection: View {
    @Bindable var doc: DocumentModel
    let layer: DocLayer

    private var showsVector: Bool { layer.vectorMask != nil && (doc.targetsVectorMask || layer.mask == nil) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            HStack(spacing: 6) {
                Text("MASKS").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary)
                Spacer()
                kindButton("Layer Mask", symbol: "circle.square", on: layer.mask != nil && !showsVector) {
                    onLayer { if layer.mask == nil { doc.addMask(revealAll: true) } else { doc.target(.mask, of: layer.id) } }
                }
                kindButton("Vector Mask", symbol: "pencil.and.outline", on: showsVector) {
                    onLayer { if layer.vectorMask == nil { doc.addVectorMask(revealAll: true) } else { doc.target(.vector, of: layer.id) } }
                }
            }
            if showsVector, let v = layer.vectorMask {
                vectorSection(v)
            } else if let m = layer.mask {
                maskSection(m)
            } else {
                HStack {
                    Button("Add Mask") { onLayer { doc.addMaskButton(hide: false) } }
                    Button("Hide All") { onLayer { doc.addMask(revealAll: false) } }
                }
                .controlSize(.small)
            }
        }
    }

    private func kindButton(_ title: String, symbol: String, on: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 11))
                .frame(width: 22, height: 18)
                .background(on ? Color(white: 0.32) : .clear, in: RoundedRectangle(cornerRadius: 3))
        }
        .buttonStyle(.plain)
        .help(on ? title : "Select or add a \(title.lowercased())")
    }

    @ViewBuilder private func maskSection(_ m: LayerMask) -> some View {
        let g = doc.editGesture("Mask Properties")
        Text(m.enabled ? "Layer Mask" : "Layer Mask (disabled)").font(.callout.weight(.semibold))
        GestureSlider(gesture: g, title: "Density", value: Binding(get: { (m.mask.density * 100).rounded() }, set: { v in
            update("Mask Properties") { $0.mask?.mask.density = v / 100 }
        }), range: 0...100, defaultValue: 100, suffix: "%")
        GestureSlider(gesture: g, title: "Feather", value: Binding(get: { m.feather }, set: { v in
            update("Mask Properties") { $0.mask?.feather = v }
        }), range: 0...250, step: 0.1, decimals: 1, suffix: "px")
        Text("REFINE").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary)
        HStack {
            Button("Select and Mask…") { onLayer { SelectAndMask.open(doc, maskOf: layer.id) } }
                .help("Refine this mask's edge in the Select and Mask workspace\(psKeyHint("select.selectAndMask"))")
            Button("Color Range…") { onLayer { doc.openColorRangeForMask() } }
            Button("Invert") { onLayer { doc.invertMask() } }
        }
        .controlSize(.small)
        HStack {
            Menu("Select") {
                Button("Subject") { onLayer { doc.aiMask(.subject, subtract: false) } }
                Button("Sky") { onLayer { doc.aiMask(.sky, subtract: false) } }
                Button("Background") { onLayer { doc.aiMask(.background, subtract: false) } }
                Button("People") { onLayer { doc.aiMask(.people, subtract: false) } }
                Divider()
                Menu("Subtract") {
                    Button("Subject") { onLayer { doc.aiMask(.subject, subtract: true) } }
                    Button("Sky") { onLayer { doc.aiMask(.sky, subtract: true) } }
                    Button("People") { onLayer { doc.aiMask(.people, subtract: true) } }
                }
            }
            .fixedSize()
            Button("Luminance Range") { onLayer { doc.addLuminanceRange() } }
        }
        .controlSize(.small)
        Text(m.mask.items.isEmpty ? (m.mask.base >= 1 ? "Reveals everything (white)." : "Hides everything (black).")
                                  : "\(m.mask.items.count) mask item\(m.mask.items.count == 1 ? "" : "s"). Paint with the Brush\(psKeyHint("tool:brush")) to add, Eraser\(psKeyHint("tool:eraser")) to remove.")
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        bottomRow(enabled: m.enabled, linked: m.linked, vector: false)
    }

    @ViewBuilder private func vectorSection(_ v: VectorMask) -> some View {
        let g = doc.editGesture("Vector Mask Properties")
        Text(v.enabled ? "Vector Mask" : "Vector Mask (disabled)").font(.callout.weight(.semibold))
        GestureSlider(gesture: g, title: "Density", value: Binding(get: { (v.density * 100).rounded() }, set: { x in
            update("Vector Mask Properties") { $0.vectorMask?.density = x / 100 }
        }), range: 0...100, defaultValue: 100, suffix: "%")
        GestureSlider(gesture: g, title: "Feather", value: Binding(get: { v.feather }, set: { x in
            update("Vector Mask Properties") { $0.vectorMask?.feather = x }
        }), range: 0...250, step: 0.1, decimals: 1, suffix: "px")
        Text(v.path.isEmpty ? (v.invert ? "Reveals everything: draw a path with the Pen\(psKeyHint("tool:pen")) to cut it." : "Hides everything.")
                            : "\(v.path.subpaths.count) path\(v.path.subpaths.count == 1 ? "" : "s").")
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        bottomRow(enabled: v.enabled, linked: v.linked, vector: true)
    }

    /// Load selection · Apply Mask · link · Disable/Enable · Delete.
    private func bottomRow(enabled: Bool, linked: Bool, vector: Bool) -> some View {
        HStack(spacing: 12) {
            Spacer()
            Button { doc.loadAsSelection(layer.id, part: vector ? .vector : .mask, op: .replace) } label: {
                Image(systemName: "circle.dashed")
            }
            .help("Load selection from mask")
            if !vector {
                Button { onLayer { doc.applyMask() } } label: { Image(systemName: "square.and.arrow.down.on.square") }
                    .disabled(!DocumentMasks.canApply(layer))
                    .help(DocumentMasks.canApply(layer) ? "Apply Mask: bake it into the layer's pixels"
                                                         : "Apply Mask needs pixels: not on adjustment, fill or group layers")
            }
            Button { doc.toggleMaskLinked(layer.id, vector: vector) } label: {
                Image(systemName: linked ? "link" : "link.badge.plus")
            }
            .help(linked ? "Unlink the mask from the layer" : "Link the mask to the layer")
            Button { doc.toggleMaskEnabled(layer.id, vector: vector) } label: {
                Image(systemName: enabled ? "eye" : "eye.slash")
            }
            .help(enabled ? "Disable mask" : "Enable mask")
            Button { onLayer { if vector { doc.deleteVectorMask() } else { doc.deleteMask() } } } label: { Image(systemName: "trash") }
                .help("Delete mask")
        }
        .buttonStyle(.borderless)
    }

    private func update(_ label: String, _ body: @escaping (inout DocLayer) -> Void) {
        doc.updateLayer(layer.id, label: label, body)
    }

    /// The mask commands act on the active layer.
    private func onLayer(_ body: () -> Void) {
        if doc.activeLayerID != layer.id { doc.select([layer.id]) }
        body()
    }
}
