import AppKit
import PhotonCore
import SwiftUI

/// Photoshop mode's menu bar: File, Edit, Image, Layer, Type, Select, Filter, View (and the shared
/// Window and Help), with Photoshop's shortcuts. Items call the document/session APIs.
struct PSCommands: Commands {
    var session: DocumentSession { .shared }
    var doc: DocumentModel? { session.active }
    private var editingText: Bool { NSApp.keyWindow?.firstResponder is NSTextView }

    var body: some Commands {
        // File
        CommandGroup(replacing: .newItem) {
            Button("New…") { session.sheet = .newDocument }.keyboardShortcut("n")
            Button("Open…") { session.presentOpenPanel() }.keyboardShortcut("o")
            Menu("Open Recent") {
                ForEach(session.recentDocuments, id: \.self) { url in
                    Button(url.deletingPathExtension().lastPathComponent) { session.open(url) }
                }
                if session.recentDocuments.isEmpty { Text("No Recent Documents") }
            }
            Divider()
            Button("Close") {
                if let d = doc { session.close(d) } else { NSApp.keyWindow?.performClose(nil) }
            }
            .keyboardShortcut("w")
            Button("Close All") { for d in session.documents { if !session.close(d) { break } } }
                .keyboardShortcut("w", modifiers: [.command, .option])
                .disabled(!session.hasDocuments)
        }
        CommandGroup(replacing: .saveItem) {
            Button("Save") { if let d = doc { session.save(d) } }.keyboardShortcut("s").disabled(doc == nil)
            Button("Save As…") { if let d = doc { session.saveAs(d) } }.keyboardShortcut("s", modifiers: [.command, .shift]).disabled(doc == nil)
        }
        CommandGroup(replacing: .importExport) {
            Button("Place Embedded…") { if let d = doc { session.placeEmbedded(into: d) } }.disabled(doc == nil)
            Menu("Export") {
                Button("Quick Export as PNG") { if let d = doc { session.quickExportPNG(d) } }
                Button("Export As…") { session.sheet = .exportAs }.keyboardShortcut("w", modifiers: [.command, .option, .shift])
            }
            .disabled(doc == nil)
        }
        // Edit
        CommandGroup(replacing: .undoRedo) {
            Button(doc?.undoLabel.map { "Undo \($0)" } ?? "Undo") {
                if editingText { NSApp.sendAction(Selector(("undo:")), to: nil, from: nil) } else { doc?.undo() }
            }
            .keyboardShortcut("z")
            Button(doc?.redoLabel.map { "Redo \($0)" } ?? "Redo") {
                if editingText { NSApp.sendAction(Selector(("redo:")), to: nil, from: nil) } else { doc?.redo() }
            }
            .keyboardShortcut("z", modifiers: [.command, .shift])
            Button("Step Backward") { doc?.undo() }.keyboardShortcut("z", modifiers: [.command, .option]).disabled(doc?.canUndo != true)
        }
        CommandGroup(replacing: .pasteboard) {
            Button("Cut") { if editingText { NSApp.sendAction(#selector(NSText.cut(_:)), to: nil, from: nil) } }.keyboardShortcut("x")
            Button("Copy") { if editingText { NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: nil) } }.keyboardShortcut("c")
            Button("Paste") {
                if editingText { NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: nil) }
                else if let d = doc { session.paste(into: d) }
            }
            .keyboardShortcut("v")
            Divider()
            Button("Free Transform") { doc?.beginFreeTransform() }.keyboardShortcut("t").disabled(doc == nil)
            Menu("Transform") {
                Button("Rotate 180°") { doc?.rotateSelected180() }
                Button("Rotate 90° Clockwise") { doc?.rotateSelected90(clockwise: true) }
                Button("Rotate 90° Counter Clockwise") { doc?.rotateSelected90(clockwise: false) }
                Divider()
                Button("Flip Horizontal") { doc?.flipSelected(horizontal: true) }
                Button("Flip Vertical") { doc?.flipSelected(horizontal: false) }
            }
            .disabled(doc == nil)
        }
    }
}

/// Photoshop mode's own menus: Image, Layer, Type, Select, Filter and the View items.
struct PSMenus: Commands {
    var session: DocumentSession { .shared }
    var doc: DocumentModel? { session.active }
    private var editingText: Bool { NSApp.keyWindow?.firstResponder is NSTextView }

    var body: some Commands {
        CommandMenu("Image") {
            Button("Image Size…") { session.sheet = .imageSize }.keyboardShortcut("i", modifiers: [.command, .option])
            Button("Canvas Size…") { session.sheet = .canvasSize }.keyboardShortcut("c", modifiers: [.command, .option])
            Menu("Image Rotation") {
                Button("180°") { doc?.rotateCanvas(quarterTurns: 2) }
                Button("90° Clockwise") { doc?.rotateCanvas(quarterTurns: 1) }
                Button("90° Counter Clockwise") { doc?.rotateCanvas(quarterTurns: -1) }
                Divider()
                Button("Flip Canvas Horizontal") { doc?.flipCanvas(horizontal: true) }
                Button("Flip Canvas Vertical") { doc?.flipCanvas(horizontal: false) }
            }
            Divider()
            Button("Crop") {}.disabled(true)
            Button("Trim…") { doc?.trim() }
            Button("Reveal All") { doc?.revealAll() }
        }
        CommandMenu("Layer") {
            Group {
            Menu("New") {
                Button("Layer…") { doc?.newPixelLayer() }.keyboardShortcut("n", modifiers: [.command, .shift])
                Button("Layer from Background…") { doc?.convertBackground() }
                    .disabled(doc?.document.layers.first?.isBackground != true)
                Button("Group from Layers…") { doc?.groupSelected() }
            }
            Button("Duplicate Layer…") { doc?.duplicateSelected() }.keyboardShortcut("j")
            Button("Delete Layer") { doc?.deleteSelected() }
            Divider()
            Menu("New Fill Layer") {
                Button("Solid Color…") { doc?.newFillLayer(.solid(session.foreground)) }
                Button("Gradient…") { doc?.newFillLayer(.gradient(GradientFill())) }
            }
            Menu("New Adjustment Layer") {
                ForEach(Array(Adjustment.Kind.groups.enumerated()), id: \.offset) { i, group in
                    if i > 0 { Divider() }
                    ForEach(group, id: \.self) { k in Button(k.label + "…") { doc?.newAdjustmentLayer(k) } }
                }
            }
            }
            Group {
            Divider()
            Menu("Layer Mask") {
                let m = doc?.activeLayer?.mask
                Button("Reveal All") { doc?.addMask(revealAll: true) }.disabled(m != nil)
                Button("Hide All") { doc?.addMask(revealAll: false) }.disabled(m != nil)
                Button("Reveal Selection") { doc?.maskFromSelection(hide: false) }.disabled(m != nil || doc?.selection == nil)
                Button("Hide Selection") { doc?.maskFromSelection(hide: true) }.disabled(m != nil || doc?.selection == nil)
                Divider()
                Button("Delete") { doc?.deleteMask() }.disabled(m == nil)
                Button("Apply") { doc?.applyMask() }.disabled(doc?.canApplyMask != true)
                Divider()
                Button(m?.enabled == false ? "Enable" : "Disable") { if let d = doc, let id = d.activeLayerID { d.toggleMaskEnabled(id) } }.disabled(m == nil)
                Button(m?.linked == false ? "Link" : "Unlink") { if let d = doc, let id = d.activeLayerID { d.toggleMaskLinked(id) } }.disabled(m == nil)
                Button("Invert") { doc?.invertMask() }.disabled(m == nil)
                Divider()
                Button("Target Layer Mask") { doc?.targetLayerMask() }.keyboardShortcut("\\").disabled(m == nil)
                Button("Target Layer") { doc?.targetComposite() }.keyboardShortcut("2").disabled(doc?.activeLayer == nil)
            }
            Menu("Vector Mask") { Text("Vector masks come in phase 2") }.disabled(true)
            Button(doc?.clippingReleases == true ? "Release Clipping Mask" : "Create Clipping Mask") { doc?.toggleClipping() }
                .keyboardShortcut("g", modifiers: [.command, .option]).disabled(doc?.canToggleClipping != true)
            Divider()
            Button("Group Layers") { doc?.groupSelected() }.keyboardShortcut("g")
            Button("Ungroup Layers") { doc?.ungroupSelected() }.keyboardShortcut("g", modifiers: [.command, .shift])
            Menu("Arrange") {
                Button("Bring to Front") { doc?.arrangeSelected(.front) }.keyboardShortcut("]", modifiers: [.command, .shift])
                Button("Bring Forward") { doc?.arrangeSelected(.forward) }.keyboardShortcut("]")
                Button("Send Backward") { doc?.arrangeSelected(.backward) }.keyboardShortcut("[")
                Button("Send to Back") { doc?.arrangeSelected(.back) }.keyboardShortcut("[", modifiers: [.command, .shift])
            }
            }
            Group {
            Divider()
            Button("Merge Down") { doc?.mergeDown() }.keyboardShortcut("e")
            Button("Merge Visible") { doc?.mergeVisible() }.keyboardShortcut("e", modifiers: [.command, .shift])
            Button("Stamp Visible") { doc?.stampVisible() }.keyboardShortcut("e", modifiers: [.command, .option, .shift])
            Button("Flatten Image") { doc?.flatten() }
            }
        }
        CommandMenu("Type") {
            Button("Type tools come in phase 3") {}.disabled(true)
        }
        CommandMenu("Select") {
            Button("All") { if editingText { NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil) } }.keyboardShortcut("a")
            Button("Deselect") {}.keyboardShortcut("d").disabled(true)
            Button("Reselect") {}.keyboardShortcut("d", modifiers: [.command, .shift]).disabled(true)
            Button("Inverse") {}.keyboardShortcut("i", modifiers: [.command, .shift]).disabled(true)
            Group {
            Divider()
            Button("All Layers") { doc?.selectAllLayers() }.keyboardShortcut("a", modifiers: [.command, .option]).disabled(doc == nil)
            Divider()
            Button("Color Range…") {}.disabled(true)
            Button("Subject") { doc?.aiMask(.subject, subtract: false) }.disabled(doc == nil)
            Button("Sky") { doc?.aiMask(.sky, subtract: false) }.disabled(doc == nil)
            Divider()
            Menu("Modify") { Text("Selections come in phase 2") }.disabled(true)
            Button("Save Selection…") {}.disabled(true)
            Button("Load Selection…") {}.disabled(true)
            }
        }
        CommandMenu("Filter") {
            Button("Camera Raw Filter…") { CameraRawWindow.openForActiveLayer(in: session.active) }
                .keyboardShortcut("a", modifiers: [.command, .shift])
                .disabled(!CameraRawWindow.canOpen(session.active))
        }
        // View: into the system View menu (a second "View" can't replace it, so it sits before Image)
        CommandGroup(before: .toolbar) {
            Button("Zoom In") { doc?.zoomStep(1) }.keyboardShortcut("=").disabled(doc == nil)
            Button("Zoom Out") { doc?.zoomStep(-1) }.keyboardShortcut("-").disabled(doc == nil)
            Button("Fit on Screen") { doc?.fitOnScreen() }.keyboardShortcut("0").disabled(doc == nil)
            Button("100%") { doc?.actualPixels() }.keyboardShortcut("1").disabled(doc == nil)
            Button("Reset View Rotation") { doc?.resetViewRotation() }.keyboardShortcut(.escape, modifiers: .shift)
                .disabled((doc?.viewRotation ?? 0) == 0)
            Divider()
            Button(doc?.maskToolState.showOverlay == true ? "Hide Mask Overlay  (\\)" : "Show Mask Overlay  (\\)") {
                doc?.maskToolState.showOverlay.toggle()
            }
            .disabled(doc?.activeLayer?.mask == nil)
            Button("Rulers") {}.keyboardShortcut("r").disabled(true)
            Divider()
        }
    }
}

// MARK: - Keys

/// Photoshop mode's single keys: tools (⇧ cycles a group), D, X, [ ], { }, F, \, Tab/⇧Tab, Space
/// for the hand, arrows with Move, Delete, Return/Esc for the tool, ⌃Tab between documents.
@MainActor enum PSKeys {
    static func handle(_ e: NSEvent, down: Bool) -> Bool {
        if CameraRawWindow.owns(e.window) { return false }                        // it handles its own keys
        let session = DocumentSession.shared
        let ws = WorkspaceController.shared
        if NSApp.keyWindow?.firstResponder is NSTextView { return false }          // typing in a field
        if NSApp.keyWindow?.attachedSheet != nil || session.sheet != nil { return false }
        let mods = e.modifierFlags.intersection([.command, .option, .control])
        let shift = e.modifierFlags.contains(.shift)
        if e.keyCode == 48, mods == [.control] {                                  // ⌃Tab / ⌃⇧Tab
            if down { session.cycleTabs(forward: !shift) }
            return true
        }
        guard mods.isEmpty, let doc = session.active else { return false }
        if e.keyCode == 49 {                                                       // space: hold for the hand
            if session.spaceHand != down {
                session.spaceHand = down
                (down ? NSCursor.openHand : NSCursor.arrow).set()
            }
            return true
        }
        guard down else { return false }
        if e.keyCode == 48 {                                                       // Tab / ⇧Tab
            ws.toggleChrome(shift ? .allHidden : .docksHidden)
            return true
        }
        // the active tool first (Return commits, Esc cancels…)
        if let h = CanvasTools.handler(for: session.tool, doc: doc), h.key(e, doc: doc, session: session) { return true }
        switch e.keyCode {
        case 123, 124, 125, 126:                                                   // arrows nudge with Move / Free Transform
            guard session.tool == .move || doc.transformState.isActive else { return false }
            let step: Double = shift ? 10 : 1
            let d: (Double, Double) = switch e.keyCode {
            case 123: (-step, 0)
            case 124: (step, 0)
            case 125: (0, step)
            default: (0, -step)
            }
            doc.nudge(dx: d.0, dy: d.1)
            return true
        case 51, 117:                                                              // delete: the selected layers
            guard doc.selection == nil, !doc.selectedLayerIDs.isEmpty else { return false }
            doc.deleteSelected()
            return true
        case 36, 76:                                                               // return / enter
            if doc.transformState.isActive { doc.commitTransform(); return true }
            return false
        case 53:                                                                   // esc
            if doc.transformState.isActive { doc.cancelTransform(); return true }
            return false
        default: break
        }
        let raw = e.charactersIgnoringModifiers ?? ""
        switch raw {
        case "[": session.brushSize = max(1, (session.brushSize / 1.2).rounded()); return true
        case "]": session.brushSize = min(5000, (session.brushSize * 1.2).rounded()); return true
        case "{": session.brushHardness = max(0, session.brushHardness - 25); return true
        case "}": session.brushHardness = min(100, session.brushHardness + 25); return true
        case "\\": doc.maskToolState.showOverlay.toggle(); return true
        default: break
        }
        let ch = raw.lowercased()
        switch ch {
        case "d": session.resetColors(); return true
        case "x": session.swapColors(); return true
        case "f":                                                                  // screen modes
            ws.toggleChrome(ws.chrome == .normal ? .docksHidden : ws.chrome == .docksHidden ? .allHidden : ws.chrome)
            return true
        default: break
        }
        if let c = ch.first, ch.count == 1, PSTool.allCases.contains(where: { $0.key == c }) {
            session.selectTool(key: c, cycle: shift)
            return true
        }
        return false
    }
}
