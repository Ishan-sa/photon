import AppKit
import PhotonCore
import SwiftUI

// Owner: paths agent. The options bar for the Pen tools and Path/Direct Selection: Path / Shape
// mode, Make: Selection / Mask, path operations, Auto Add/Delete, rubber band, Curve Fit.

struct PathOptionsBar: View {
    @Bindable var session: DocumentSession
    let doc: DocumentModel?
    @Bindable private var options = PathOptions.shared

    private var tool: PSTool { session.tool }
    private var isPen: Bool { [.pen, .freeformPen, .addAnchor, .deleteAnchor, .convertPoint].contains(tool) }

    var body: some View {
        HStack(spacing: 10) {
            if isPen {
                Picker("", selection: Binding(get: { ShapeOptions.shared.penShape ? 1 : 0 }, set: { ShapeOptions.shared.penShape = $0 == 1 })) {
                    Text("Path").tag(0)
                    Text("Shape").tag(1)
                }
                .pickerStyle(.menu).labelsHidden().controlSize(.small).fixedSize()
                .help("Pick tool mode: Shape makes a shape layer (⇧ adds to the active one), Path draws into the Work Path")
                divider
                if ShapeOptions.shared.penShape {                   // shapes agent
                    ShapeFillStrokeControls(doc: doc)
                    divider
                }
                Text("Make:").foregroundStyle(.secondary)
                PSBarButton(title: "Selection…", disabled: doc?.hasCurrentPath != true) { doc?.selectionFromPath(op: .replace) }
                    .help("Load the path as a selection")
                PSBarButton(title: "Mask", disabled: doc?.hasCurrentPath != true || doc?.activeLayer == nil) { doc?.vectorMaskFromCurrentPath() }
                    .help("Make the path the active layer's vector mask")
                PSBarButton(title: "Shape", disabled: doc?.hasCurrentPath != true) { doc?.shapeLayerFromCurrentPath() }
                    .help("Make a shape layer from the path, with the shape tools' fill and stroke")
                divider
            }
            Menu {
                ForEach(PathOperation.allCases, id: \.self) { op in
                    Button { setOperation(op) } label: {
                        Label(op.label, systemImage: op.symbol)
                    }
                }
            } label: {
                Image(systemName: options.operation.symbol)
            }
            .menuStyle(.borderlessButton).fixedSize()
            .help("Path operations: how the next component (or the selected ones) combine — \(options.operation.label)")
            if tool == .pen {
                Toggle("Auto Add/Delete", isOn: $options.autoAddDelete).toggleStyle(.checkbox).controlSize(.small)
                    .help("Click a segment to add an anchor, an anchor to delete it")
                Toggle("Rubber Band", isOn: $options.rubberBand).toggleStyle(.checkbox).controlSize(.small)
                    .help("Preview the next segment as you move")
            }
            if tool == .freeformPen {
                PSValueField(title: "Curve Fit", value: $options.curveFit, range: 0.5...10, unit: "px", help: "How closely the path follows the drag")
            }
            if let doc { Text(hint(doc)).foregroundStyle(.secondary).lineLimit(1) }
        }
    }

    private var divider: some View { Rectangle().fill(Color.white.opacity(0.1)).frame(width: 1, height: 18) }

    /// With Path Selection and components selected, the operation applies to them (Photoshop).
    private func setOperation(_ op: PathOperation) {
        options.operation = op
        guard let doc, tool == .pathSelection || tool == .directSelection else { return }
        let subs = doc.pathState.selectedSubpaths.union(doc.pathState.selectedAnchors.map(\.subpath))
        guard !subs.isEmpty else { return }
        doc.editTargetPath(label: "Path Operation") { p in
            for i in subs where p.subpaths.indices.contains(i) { p.subpaths[i].operation = op }
        }
    }

    private func hint(_ doc: DocumentModel) -> String {
        let name = doc.pathState.deselected && doc.pathTarget == .work ? "a new Work Path" : doc.pathName(doc.pathTarget)
        switch tool {
        case .pen: return doc.pathState.drawing != nil ? "Click to add, drag for curves, click the first anchor to close. Return finishes." : "Drawing into \(name). ⌘ Direct Selection, ⌥ Convert Point."
        case .freeformPen: return "Drag to draw into \(name)."
        case .pathSelection: return "Click a path to select it. ⌥-drag copies, Delete removes."
        case .directSelection: return "Drag anchors and handles; drag across anchors to select them."
        case .addAnchor: return "Click a segment to add an anchor."
        case .deleteAnchor: return "Click an anchor to delete it."
        default: return "Click an anchor to toggle corner/smooth; drag to pull handles."
        }
    }
}
