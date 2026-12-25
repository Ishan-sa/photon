import AppKit
import PhotonCore
import SwiftUI

/// Under a layer with smart filters, as in Photoshop's Layers panel: a "Smart Filters" row with
/// its eye (all filters), the filter mask thumbnail (click: paint it; ⇧-click: disable) and a
/// fold triangle; then one row per filter, last applied on top, each with its eye, its name
/// (double-click: the filter's dialog with its values) and its blending icon (double-click:
/// Blending Options). Drag a filter row to reorder; right-click for the rest.
struct SmartFilterRows: View {
    let doc: DocumentModel
    let layer: DocLayer
    let depth: Int

    static let height: CGFloat = 20
    @State private var dragging: Int?
    @State private var dragY: CGFloat = 0

    var body: some View {
        if layer.canHaveSmartFilters, !layer.filters.isEmpty || layer.filterMask != nil {
            let open = SmartFilterUI.shared.isOpen(layer.id)
            VStack(spacing: 0) {
                header(open: open)
                if open {
                    let n = layer.filters.count
                    ForEach(Array(layer.filters.enumerated().reversed()), id: \.element.id) { i, f in
                        filterRow(f, index: i, display: n - 1 - i)
                            .offset(y: dragging == i ? dragY : 0)
                            .zIndex(dragging == i ? 1 : 0)
                    }
                }
            }
        }
    }

    // MARK: Rows

    private var selected: Bool { doc.selectedLayerIDs.contains(layer.id) }

    private func header(open: Bool) -> some View {
        let on = layer.filters.contains { $0.enabled }
        return HStack(spacing: 0) {
            eye(on, help: "Show / hide all smart filters") { doc.toggleAllSmartFilters(layer.id) }
            Rectangle().fill(Color(white: 0.1)).frame(width: 1)
            HStack(spacing: 5) {
                Color.clear.frame(width: CGFloat(depth) * 16 + 40, height: 1)
                if layer.filterMask != nil {
                    FilterMaskThumb(doc: doc, layer: layer)
                }
                Text("Smart Filters")
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 7, weight: .bold))
                    .rotationEffect(.degrees(open ? 90 : 0))
                    .foregroundStyle(Color(white: 0.7))
                    .frame(width: 16, height: Self.height)
                    .contentShape(Rectangle())
                    .onTapGesture { SmartFilterUI.shared.toggle(layer.id) }
                    .help(open ? "Hide the smart filters" : "Show the smart filters")
            }
            .font(.system(size: 11))
            .foregroundStyle(on ? Color(white: 0.82) : Color(white: 0.5))
            .contentShape(Rectangle())
            .simultaneousGesture(TapGesture().onEnded { if !selected { doc.select([layer.id]) } })
            .contextMenu { headerMenu }
        }
        .frame(height: Self.height)
        .background(selected ? DocLayerRow.selection.opacity(0.55) : Color.clear)
        .overlay(alignment: .bottom) { Rectangle().fill(Color(white: 0.1)).frame(height: 1) }
    }

    @ViewBuilder private var headerMenu: some View {
        let on = layer.filters.contains { $0.enabled }
        Button(on ? "Disable Smart Filters" : "Enable Smart Filters") { doc.toggleAllSmartFilters(layer.id) }
        Divider()
        if let m = layer.filterMask {
            Button(m.enabled ? "Disable Filter Mask" : "Enable Filter Mask") { doc.toggleFilterMaskEnabled(layer.id) }
            Button("Invert Filter Mask") { doc.invertFilterMask(layer.id) }
            Button("Delete Filter Mask") { doc.deleteFilterMask(layer.id) }
        } else {
            Button("Add Filter Mask") { doc.addFilterMask(layer.id) }
        }
        Divider()
        Button("Clear Smart Filters") { doc.clearSmartFilters(layer.id) }
    }

    private func filterRow(_ f: SmartFilter, index i: Int, display: Int) -> some View {
        HStack(spacing: 0) {
            eye(f.enabled, help: "Show / hide this filter") { doc.toggleSmartFilter(layer.id, at: i) }
            Rectangle().fill(Color(white: 0.1)).frame(width: 1)
            HStack(spacing: 4) {
                Color.clear.frame(width: CGFloat(depth) * 16 + 56, height: 1)
                if let n = f.plugInNotice ?? NeuralFilters.notice(layer, at: i, in: doc.document) { Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 9)).foregroundStyle(.yellow).help(n) }
                Text(f.label)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) { SmartFilterDialog.edit(layer: layer.id, index: i, in: doc) }
                    .help("Double-click to change the filter's settings")
                Spacer(minLength: 0)
                Image(systemName: "slider.horizontal.2.square")
                    .font(.system(size: 11))
                    .foregroundStyle(f.blend != .normal || f.opacity < 1 ? Color.accentColor : Color(white: 0.7))
                    .frame(width: 22, height: Self.height)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) { SmartFilterDialog.blending(layer: layer.id, index: i, in: doc) }
                    .help("Double-click for the filter's blending options (\(f.blend.label), \(Int((f.opacity * 100).rounded()))%)")
            }
            .font(.system(size: 11))
            .foregroundStyle(f.enabled ? Color(white: 0.82) : Color(white: 0.5))
            .contentShape(Rectangle())
            .simultaneousGesture(TapGesture().onEnded { if !selected { doc.select([layer.id]) } })
            .gesture(DragGesture(minimumDistance: 4)
                .onChanged { g in dragging = i; dragY = g.translation.height }
                .onEnded { g in
                    // rows are shown last-applied first: dragging down moves a filter earlier
                    let steps = Int((g.translation.height / Self.height).rounded())
                    let to = layer.filters.count - 1 - (display + steps)
                    dragging = nil; dragY = 0
                    doc.moveSmartFilter(layer.id, from: i, to: to)
                })
            .contextMenu {
                if f.hasDialog { Button("Edit Smart Filter…") { SmartFilterDialog.edit(layer: layer.id, index: i, in: doc) } }
                Button("Edit Smart Filter Blending Options…") { SmartFilterDialog.blending(layer: layer.id, index: i, in: doc) }
                Divider()
                Button(f.enabled ? "Disable Smart Filter" : "Enable Smart Filter") { doc.toggleSmartFilter(layer.id, at: i) }
                Button("Delete Smart Filter") { doc.deleteSmartFilter(layer.id, at: i) }
            }
        }
        .frame(height: Self.height)
        .background(dragging == i ? Color(white: 0.3) : selected ? DocLayerRow.selection.opacity(0.4) : Color(white: 0.15))
        .overlay(alignment: .bottom) { Rectangle().fill(Color(white: 0.1)).frame(height: 1) }
    }

    private func eye(_ on: Bool, help: String, _ action: @escaping () -> Void) -> some View {
        Image(systemName: on ? "eye" : "eye.slash")
            .font(.system(size: 10))
            .foregroundStyle(on ? Color(white: 0.8) : Color(white: 0.4))
            .opacity(on ? 1 : 0.0001)
            .frame(width: 28, height: Self.height)
            .contentShape(Rectangle())
            .onTapGesture(perform: action)
            .help(help)
    }
}

/// The filter mask's thumbnail: white frame when targeted, red X when disabled.
struct FilterMaskThumb: View {
    let doc: DocumentModel
    let layer: DocLayer
    @State private var image: CGImage?

    private struct Key: Hashable {
        var mask: LayerMask; var transform: LayerTransform?; var canvas: DocCanvas
        static func == (a: Key, b: Key) -> Bool { a.mask == b.mask && a.transform == b.transform && a.canvas == b.canvas }
        func hash(into h: inout Hasher) { h.combine(mask); h.combine(transform) }
    }

    var body: some View {
        let targeted = doc.activeLayerID == layer.id && doc.targetsFilterMask
        let d = doc.document.canvas
        let aspect = CGFloat(d.width) / CGFloat(max(d.height, 1))
        let h: CGFloat = 16, w = min(28, max(10, h * aspect))
        ZStack {
            Color.white
            if let image { Image(decorative: image, scale: 1).resizable() }
            if layer.filterMask?.enabled == false {
                Path { p in p.move(to: .zero); p.addLine(to: CGPoint(x: w, y: h)); p.move(to: CGPoint(x: w, y: 0)); p.addLine(to: CGPoint(x: 0, y: h)) }
                    .stroke(Color.red, lineWidth: 1.5)
            }
        }
        .frame(width: w, height: h)
        .overlay(Rectangle().stroke(targeted ? Color.white : Color(white: 0.35), lineWidth: targeted ? 1.5 : 1))
        .contentShape(Rectangle())
        .onTapGesture {
            if NSEvent.modifierFlags.contains(.shift) { doc.toggleFilterMaskEnabled(layer.id) } else { doc.targetFilterMask(layer.id) }
        }
        .help("Filter mask: click to paint it (black hides the filters), ⇧-click to disable it")
        .task(id: layer.filterMask.map { Key(mask: $0, transform: layer.content.transform, canvas: d) }) {
            try? await Task.sleep(for: .milliseconds(80))
            guard !Task.isCancelled else { return }
            let renderer = doc.renderer, document = doc.document, id = layer.id
            let scale = 48 / CGFloat(max(d.width, d.height, 1))
            let img = await Task.detached(priority: .utility) { () -> CGImage? in
                guard let ci = renderer.filterMaskImage(id, in: document, scale: scale), !ci.extent.isInfinite, !ci.extent.isEmpty else { return nil }
                return DocumentRenderer.context.createCGImage(ci, from: ci.extent)
            }.value
            guard !Task.isCancelled else { return }
            image = img
        }
    }
}
