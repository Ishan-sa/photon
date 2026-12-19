import AppKit
import PhotonCore
import SwiftUI

// Owner: track 3. The Triangle tool (Photoshop 2021+) and the Custom Shape tool in the U group, and
// Edit ▸ Define Custom Shape…. Both tools run through ShapeToolHandler (drag, click for exact sizes,
// Shape / Path / Pixels modes, path operations); this file holds their geometry, options-bar
// controls and dialogs. The shapes themselves are in PhotonCore/CustomShapes.swift.

@MainActor @Observable final class CustomShapeSettings {
    static let shared = CustomShapeSettings()
    /// The picked shape's id (a built-in or one defined with Define Custom Shape…).
    var shapeID = "builtin.heart"
    /// The gear menu: Unconstrained, Defined Proportions or Defined Size.
    var sizing: CustomShapeSizing = .unconstrained
    /// The Triangle tool's corner radius, px.
    var triangleCorner: Double = 0
    /// Bumped when a shape is defined, so pickers reload the library.
    var libraryVersion = 0

    var shape: CustomShape {
        CustomShapeLibrary.shared.find(shapeID) ?? CustomShapes.builtIns[0]
    }
}

@MainActor enum CustomShapeTool {
    /// A drag from `a` to `b`: a triangle in the box (⇧ equilateral, ⌥ from the centre), or the
    /// picked custom shape in it (⇧ keeps its proportions).
    static func geometry(_ tool: PSTool, from a: CGPoint, to b: CGPoint, shift: Bool, option: Bool) -> ShapeDraft {
        let st = CustomShapeSettings.shared
        if tool == .customShape {
            let shape = st.shape
            let box = CustomShapes.box(for: shape, from: a, to: b, shift: shift, option: option, sizing: st.sizing)
            var d = ShapeDraft(live: .rectangle(width: box.width, height: box.height, radii: [0, 0, 0, 0]),
                               centre: CGPoint(x: box.midX, y: box.midY), rotation: 0, baseName: "Shape")
            d.custom = (shape, box)
            return d
        }
        var dx = b.x - a.x, dy = b.y - a.y
        if shift {
            // equilateral: the height follows the width
            let w = max(abs(dx), abs(dy) * 2 / 3.0.squareRoot())
            dx = dx < 0 ? -w : w
            dy = (dy < 0 ? -1 : 1) * w * 3.0.squareRoot() / 2
        }
        let r: CGRect = option
            ? CGRect(x: a.x - abs(dx), y: a.y - abs(dy), width: 2 * abs(dx), height: 2 * abs(dy))
            : CGRect(x: min(a.x, a.x + dx), y: min(a.y, a.y + dy), width: abs(dx), height: abs(dy))
        let w = max(r.width, 1), h = max(r.height, 1)
        return ShapeDraft(live: .triangle(width: w, height: h, cornerRadius: max(st.triangleCorner, 0)),
                          centre: CGPoint(x: r.midX, y: r.midY), rotation: 0, baseName: "Triangle")
    }

    private static var last: [String: Double] = [:]

    /// A click without a drag: Photoshop's Create Triangle (Width, Height, Equilateral, Corner
    /// Radius) or Create Custom Shape (Width, Height, Preserve Proportions, From Center).
    static func createDialog(_ tool: PSTool, at p: CGPoint) -> ShapeDraft? {
        let st = CustomShapeSettings.shared
        let custom = tool == .customShape
        let a = NSAlert()
        a.messageText = custom ? "Create Custom Shape" : "Create Triangle"
        a.addButton(withTitle: "OK")
        a.addButton(withTitle: "Cancel")
        let shape = st.shape
        let w0 = custom ? (last["cw"] ?? Double(shape.size.width)) : (last["tw"] ?? 100)
        let h0 = custom ? (last["ch"] ?? Double(shape.size.height)) : (last["th"] ?? 100)
        let grid = NSGridView()
        grid.rowSpacing = 6; grid.columnSpacing = 8
        func field(_ label: String, _ v: Double) -> NSTextField {
            let tf = NSTextField(string: v.rounded() == v ? String(Int(v)) : String(format: "%.1f", v))
            tf.widthAnchor.constraint(equalToConstant: 90).isActive = true
            grid.addRow(with: [NSTextField(labelWithString: label), tf])
            return tf
        }
        let wf = field("Width (px):", w0), hf = field("Height (px):", h0)
        let rf: NSTextField? = custom ? nil : field("Corner Radius (px):", st.triangleCorner)
        let keep = NSButton(checkboxWithTitle: custom ? "Preserve Proportions" : "Equilateral", target: nil, action: nil)
        keep.state = (last[custom ? "ckeep" : "teq"] ?? 0) > 0 ? .on : .off
        let centre = NSButton(checkboxWithTitle: "From Center", target: nil, action: nil)
        centre.state = (last["centre"] ?? 0) > 0 ? .on : .off
        grid.addRow(with: [NSView(), keep])
        grid.addRow(with: [NSView(), centre])
        grid.column(at: 0).xPlacement = .trailing
        grid.layoutSubtreeIfNeeded()
        grid.frame.size = grid.fittingSize
        a.accessoryView = grid
        a.window.initialFirstResponder = wf
        guard a.runModal() == .alertFirstButtonReturn else { return nil }
        func v(_ f: NSTextField?, _ d: Double) -> Double { f.flatMap { Double($0.stringValue.replacingOccurrences(of: ",", with: ".")) } ?? d }
        var w = max(v(wf, w0), 1), h = max(v(hf, h0), 1)
        let kept = keep.state == .on
        if kept {
            if custom, shape.size.width > 0 { h = w * Double(shape.size.height / shape.size.width) }
            if !custom { h = w * 3.0.squareRoot() / 2 }
        }
        let fromCentre = centre.state == .on
        last[custom ? "cw" : "tw"] = w; last[custom ? "ch" : "th"] = h
        last[custom ? "ckeep" : "teq"] = kept ? 1 : 0; last["centre"] = fromCentre ? 1 : 0
        if let rf { st.triangleCorner = max(v(rf, 0), 0) }
        let box = fromCentre ? CGRect(x: p.x - w / 2, y: p.y - h / 2, width: w, height: h) : CGRect(x: p.x, y: p.y, width: w, height: h)
        return geometry(tool, from: CGPoint(x: box.minX, y: box.minY), to: CGPoint(x: box.maxX, y: box.maxY), shift: false, option: false)
    }
}

// MARK: - Options bar

/// The Triangle's corner radius, or the Custom Shape picker and its gear menu.
struct CustomShapeToolOptions: View {
    let tool: PSTool
    @Bindable private var st = CustomShapeSettings.shared
    @State private var picking = false

    var body: some View {
        if tool == .triangle {
            PSNumberField(title: "Radius", value: $st.triangleCorner, range: 0...5000, unit: "px",
                          help: "Rounds the triangle's corners (Properties edits the active one)")
            Text("⇧ equilateral, ⌥ from the centre. Click for exact sizes.").foregroundStyle(.secondary).lineLimit(1)
        } else {
            Text("Shape:").foregroundStyle(.secondary)
            Button { picking.toggle() } label: {
                HStack(spacing: 4) {
                    ShapeThumb(path: st.shape.path).frame(width: 18, height: 18)
                    Image(systemName: "chevron.down").font(.system(size: 8))
                }
            }
            .buttonStyle(.borderless)
            .help("Custom shape picker: \(st.shape.name)")
            .popover(isPresented: $picking, arrowEdge: .bottom) { CustomShapePicker(close: { picking = false }) }
            Menu {
                Picker("", selection: $st.sizing) { ForEach(CustomShapeSizing.allCases, id: \.self) { Text($0.label).tag($0) } }
                    .pickerStyle(.inline).labelsHidden()
            } label: { Image(systemName: "gearshape") }
                .menuStyle(.borderlessButton).fixedSize()
                .help("Path options: \(st.sizing.label)")
            Text("⇧ keeps the proportions, ⌥ from the centre").foregroundStyle(.secondary).lineLimit(1)
        }
    }
}

/// Photoshop's shape picker: a grid of the built-in and defined shapes.
struct CustomShapePicker: View {
    let close: () -> Void
    @Bindable private var st = CustomShapeSettings.shared

    var body: some View {
        let _ = st.libraryVersion
        let shapes = CustomShapeLibrary.shared.all
        ScrollView {
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(44), spacing: 6), count: 6), spacing: 6) {
                ForEach(shapes) { s in
                    Button { st.shapeID = s.id; close() } label: {
                        ShapeThumb(path: s.path).padding(6).frame(width: 44, height: 44)
                            .background(RoundedRectangle(cornerRadius: 4).fill(st.shapeID == s.id ? Color.accentColor.opacity(0.45) : Color.white.opacity(0.06)))
                    }
                    .buttonStyle(.plain)
                    .help(s.name)
                    .contextMenu {
                        if !s.isBuiltIn {
                            Button("Delete Shape") {
                                try? CustomShapeLibrary.shared.remove(s.id)
                                if st.shapeID == s.id { st.shapeID = CustomShapes.builtIns[0].id }
                                st.libraryVersion += 1
                            }
                        }
                    }
                }
            }
            .padding(10)
        }
        .frame(width: 320, height: 240)
    }
}

/// A shape's outline, filled, fitted into the view.
struct ShapeThumb: View {
    let path: VectorPath

    var body: some View {
        Canvas { ctx, size in
            let b = path.bounds
            guard b.width > 0, b.height > 0 else { return }
            let k = min(size.width / b.width, size.height / b.height)
            let t = CGAffineTransform(translationX: -b.minX, y: -b.minY).concatenating(CGAffineTransform(scaleX: k, y: k))
                .concatenating(CGAffineTransform(translationX: (size.width - b.width * k) / 2, y: (size.height - b.height * k) / 2))
            ctx.fill(Path(ShapeThumb.flattened(path).applying(t).cgPath), with: .color(Color(white: 0.85)), style: FillStyle(eoFill: true))
        }
    }

    /// Holes (subtract components) as an even-odd fill, for the thumbnail.
    static func flattened(_ p: VectorPath) -> VectorPath {
        var v = p
        v.evenOdd = true
        return v
    }
}

// MARK: - Edit ▸ Define Custom Shape…

extension DocumentModel {
    /// The outline Define Custom Shape keeps: the current path (Work Path, a saved path, a shape's
    /// or a vector mask's), else the active shape layer's outline, canvas px.
    var definableShapePath: VectorPath? {
        if let p = currentPath(), !p.isEmpty { return p }
        return activeLayer.flatMap(CustomShapes.definable)
    }

    var canDefineCustomShape: Bool { definableShapePath != nil }
}

/// Photoshop's Shape Name dialog.
struct DefineCustomShapeDialog: View {
    let path: VectorPath
    let close: () -> Void
    @State private var name: String
    private let opening: String

    init(path: VectorPath, close: @escaping () -> Void) {
        self.path = path; self.close = close
        opening = CustomShapeLibrary.shared.nextName
        _name = State(initialValue: opening)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Shape Name").font(.headline)
            HStack(alignment: .center, spacing: 14) {
                ShapeThumb(path: path).frame(width: 64, height: 64).padding(6)
                    .overlay(Rectangle().stroke(Color.white.opacity(0.25)))
                VStack(alignment: .leading, spacing: 6) {
                    HStack { Text("Name:"); TextField("", text: $name).textFieldStyle(.roundedBorder).frame(width: 200) }
                    Text("\(Int(path.bounds.width.rounded())) × \(Int(path.bounds.height.rounded())) px").font(.caption).foregroundStyle(.secondary)
                }
            }
            HStack {
                Spacer()
                PSCancelButton(cancel: close, reset: { name = opening })
                Button("OK") { Self.define(name: name, path: path); close() }.keyboardShortcut(.defaultAction)
            }
        }
        .frame(width: 360)
    }

    /// Keeps the shape and picks it in the Custom Shape tool.
    @MainActor @discardableResult
    static func define(name: String, path: VectorPath) -> CustomShape? {
        do {
            let s = try CustomShapeLibrary.shared.add(name: name, path: path)
            CustomShapeSettings.shared.shapeID = s.id
            CustomShapeSettings.shared.libraryVersion += 1
            return s
        } catch {
            DocumentSession.shared.alert = "Couldn't save the shape: \(error.localizedDescription)"
            return nil
        }
    }

    @MainActor static func run(_ doc: DocumentModel?) {
        guard let doc, let p = doc.definableShapePath else { NSSound.beep(); return }
        PSDialog.present { close in DefineCustomShapeDialog(path: p, close: close) }
    }
}
