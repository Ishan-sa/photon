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
        change(label: label, body)
    }
}

@MainActor enum CoalescedEdits {
    private static var timers: [UUID: Timer] = [:]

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
            switch layer.content {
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
                Button("Edit in Camera Raw…") { CameraRawWindow.open(layer: layer.id, in: doc) }
                    .controlSize(.small)
                    .help("Filter ▸ Camera Raw Filter (⇧⌘A): this layer's own develop settings")
            case .paint, .text, .shape:
                if layer.isBackground { backgroundSection } else { TransformFields(doc: doc, layer: layer) }
            case .fill(let f):
                if layer.isBackground { backgroundSection } else { FillEditor(doc: doc, layer: layer, fill: f) }
            case .group(let g):
                Toggle("Pass Through", isOn: Binding(get: { g.passThrough }, set: { doc.setBlend($0 ? nil : .normal) }))
                    .controlSize(.small)
                    .help("Pass Through: the group's layers blend with everything below. Off: they blend with each other first, then the group blends as one layer.")
                Text("\(layer.children.count) layer\(layer.children.count == 1 ? "" : "s")").font(.caption).foregroundStyle(.secondary)
            }
            if !layer.isBackground { DocMaskSection(doc: doc, layer: layer) }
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
                         gesture: doc.editGesture(label))
            .id(layer.id)
    }

    private var backgroundSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("The Background is locked: it can't move, be transparent, or go anywhere but the bottom.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Button("Convert to Layer") { doc.convertBackground() }.controlSize(.small)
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

    var body: some View {
        if let t = layer.content.transform {
            let size = DocumentRenderer.contentSize(of: layer, in: doc.document)
            let b = t.bounds(content: size)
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
                        return n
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
                        return n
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
                                 set: { a in apply { var n = t; n.rotation = a; return n } },
                                 end: { doc.endGesture() })
                    Spacer()
                    Button { apply { var n = t; n.scaleX = -n.scaleX; return n } } label: {
                        Image(systemName: "arrow.left.and.right.righttriangle.left.righttriangle.right")
                    }
                    .buttonStyle(.borderless).disabled(!movable).help("Flip horizontal")
                    Button { apply { var n = t; n.scaleY = -n.scaleY; return n } } label: {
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
        }
    }
}

// MARK: - Masks

/// Properties ▸ Masks: Density, Feather, Invert and the mask commands (the masks feature
/// implements them; this only calls them).
struct DocMaskSection: View {
    @Bindable var doc: DocumentModel
    let layer: DocLayer

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            HStack {
                Text("MASK").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary)
                Spacer()
                if let m = layer.mask {
                    Button { update("Enable Layer Mask") { $0.mask?.enabled.toggle() } } label: {
                        Image(systemName: m.enabled ? "eye" : "eye.slash")
                    }
                    .buttonStyle(.borderless).help(m.enabled ? "Disable mask" : "Enable mask")
                    Button { update("Link Layer Mask") { $0.mask?.linked.toggle() } } label: {
                        Image(systemName: m.linked ? "link" : "link.badge.plus")
                    }
                    .buttonStyle(.borderless).help(m.linked ? "Unlink the mask from the layer" : "Link the mask to the layer")
                    Button { doc.select([layer.id]); doc.deleteMask() } label: { Image(systemName: "trash") }
                        .buttonStyle(.borderless).help("Delete mask")
                }
            }
            if let m = layer.mask {
                let g = doc.editGesture("Mask Properties")
                GestureSlider(gesture: g, title: "Density", value: Binding(get: { (m.mask.density * 100).rounded() }, set: { v in
                    update("Mask Properties") { $0.mask?.mask.density = v / 100 }
                }), range: 0...100, defaultValue: 100, suffix: "%")
                GestureSlider(gesture: g, title: "Feather", value: Binding(get: { m.feather }, set: { v in
                    update("Mask Properties") { $0.mask?.feather = v }
                }), range: 0...250, step: 0.1, decimals: 1, suffix: "px")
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
                    Spacer()
                    Button("Invert") { onLayer { doc.invertMask() } }
                }
                .controlSize(.small)
                Text(m.mask.items.isEmpty ? (m.mask.base >= 1 ? "Reveals everything (white)." : "Hides everything (black).")
                                          : "\(m.mask.items.count) mask item\(m.mask.items.count == 1 ? "" : "s"). Paint with the Brush (B) to add, Eraser (E) to remove.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                HStack {
                    Button("Add Mask") { onLayer { doc.addMask(revealAll: true) } }
                    Button("Hide All") { onLayer { doc.addMask(revealAll: false) } }
                }
                .controlSize(.small)
            }
        }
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
