import AppKit
import PhotonCore

// Owner: shapes agent. Clicking with a shape tool without dragging: Photoshop's Create
// Rectangle / Ellipse / Polygon / Line dialog with exact sizes.

@MainActor enum ShapeCreateDialog {
    /// Remembered between uses, like Photoshop.
    private static var last: [String: Double] = [:]

    /// Asks for the sizes; the shape's top-left (or centre, with From Center; a polygon's centre;
    /// a line's start) is the click. Nil when cancelled.
    static func run(_ tool: PSTool, at p: CGPoint) -> ShapeDraft? {
        if tool == .triangle || tool == .customShape { return CustomShapeTool.createDialog(tool, at: p) }   // track 3
        let o = ShapeOptions.shared
        let name = ShapeToolHandler.baseName(tool)
        let fields: [(key: String, label: String, value: Double)] = switch tool {
        case .ellipse:
            [("w", "Width (px)", last["ew"] ?? 100), ("h", "Height (px)", last["eh"] ?? 100)]
        case .polygon:
            [("r", "Radius (px)", last["pr"] ?? 50), ("n", "Number of Sides", Double(o.sides)),
             ("s", "Star Ratio (%)", o.starRatio), ("c", "Corner Radius (px)", o.polygonCorner)]
        case .line:
            [("l", "Length (px)", last["ll"] ?? 200), ("w", "Weight (px)", o.lineWeight), ("a", "Angle (°)", last["la"] ?? 0)]
        default:
            [("w", "Width (px)", last["rw"] ?? 100), ("h", "Height (px)", last["rh"] ?? 100), ("r", "Radius (px)", o.cornerRadius)]
        }
        let a = NSAlert()
        a.messageText = "Create \(name)"
        a.addButton(withTitle: "OK")
        a.addButton(withTitle: "Cancel")
        let grid = NSGridView()
        grid.rowSpacing = 6; grid.columnSpacing = 8
        var inputs: [String: NSTextField] = [:]
        for f in fields {
            let label = NSTextField(labelWithString: f.label + ":")
            let tf = NSTextField(string: Self.format(f.value))
            tf.frame.size.width = 90
            tf.widthAnchor.constraint(equalToConstant: 90).isActive = true
            inputs[f.key] = tf
            grid.addRow(with: [label, tf])
        }
        let centre = NSButton(checkboxWithTitle: "From Center", target: nil, action: nil)
        centre.state = (last["centre"] ?? 0) > 0 ? .on : .off
        if tool == .rectangle || tool == .ellipse { grid.addRow(with: [NSView(), centre]) }
        grid.column(at: 0).xPlacement = .trailing
        grid.layoutSubtreeIfNeeded()
        grid.frame.size = grid.fittingSize
        a.accessoryView = grid
        a.window.initialFirstResponder = inputs[fields[0].key]
        guard a.runModal() == .alertFirstButtonReturn else { return nil }
        func v(_ k: String, _ d: Double) -> Double { inputs[k].flatMap { Double($0.stringValue.replacingOccurrences(of: ",", with: ".")) } ?? d }
        let fromCentre = centre.state == .on
        last["centre"] = fromCentre ? 1 : 0
        switch tool {
        case .polygon:
            let r = max(v("r", 50), 1)
            o.sides = min(max(Int(v("n", 5)), 3), 100)
            o.starRatio = min(max(v("s", 100), 1), 100)
            o.polygonCorner = max(v("c", 0), 0)
            last["pr"] = r
            return ShapeDraft(live: .polygon(radius: r, sides: o.sides, starRatio: o.starRatio / 100, cornerRadius: o.polygonCorner),
                              centre: p, rotation: 0, baseName: name)
        case .line:
            let l = max(v("l", 200), 1), ang = v("a", 0)
            o.lineWeight = max(v("w", 3), 0.5)
            last["ll"] = l; last["la"] = ang
            let rad = ang * .pi / 180
            let end = CGPoint(x: p.x + l * cos(rad), y: p.y - l * sin(rad))   // counter-clockwise, as Photoshop
            return ShapeToolHandler.geometry(.line, from: p, to: end, shift: false, option: false, options: o)
        default:
            let w = max(v("w", 100), 1), h = max(v("h", 100), 1)
            if tool == .ellipse { last["ew"] = w; last["eh"] = h } else {
                last["rw"] = w; last["rh"] = h
                o.cornerRadius = max(v("r", 0), 0)
            }
            let c = fromCentre ? p : CGPoint(x: p.x + w / 2, y: p.y + h / 2)
            let live: LiveShape = tool == .ellipse ? .ellipse(width: w, height: h)
                : .rectangle(width: w, height: h, radii: Array(repeating: o.cornerRadius, count: 4))
            return ShapeDraft(live: live, centre: c, rotation: 0, baseName: name)
        }
    }

    private static func format(_ v: Double) -> String {
        v.rounded() == v ? String(Int(v)) : String(format: "%.1f", v)
    }
}
