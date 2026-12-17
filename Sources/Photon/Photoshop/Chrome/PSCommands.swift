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
            // PSD agent
            Button("Save a Copy as PSD…") { if let d = doc { session.saveCopyAsPSD(d) } }
                .keyboardShortcut("s", modifiers: [.command, .option]).disabled(doc == nil)
        }
        CommandGroup(replacing: .importExport) {
            Button("Place Embedded…") { if let d = doc { session.placeEmbedded(into: d) } }.disabled(doc == nil)
            Button("Place Linked…") { if let d = doc { session.placeLinked(into: d) } }.disabled(doc == nil)    // linked agent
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
            // selections: Edit ▸ Fill / Stroke
            Button("Fill…") { SelectionUI.shared.sheet = .fill }
                .keyboardShortcut(KeyEquivalent(Character(UnicodeScalar(UInt32(NSF5FunctionKey))!)), modifiers: .shift)
                .disabled(doc?.activeLayer == nil)
            Button("Stroke…") { SelectionUI.shared.sheet = .stroke }.disabled(doc?.selection == nil)
            Divider()
            Button("Define Pattern…") { DefinePatternDialog.run(doc) }.disabled(doc == nil)         // patterns agent
            Divider()
            Button("Free Transform") { doc?.beginFreeTransform() }.keyboardShortcut("t").disabled(doc == nil)
            Menu("Transform") {
                Button("Again") { doc?.transformAgain() }
                    .keyboardShortcut("t", modifiers: [.command, .shift]).disabled(doc?.canTransformAgain != true)
                Divider()
                ForEach([TransformMode.scale, .rotate, .skew, .distort, .perspective], id: \.self) { m in
                    Button(m.title) { doc?.beginFreeTransform(mode: m) }
                }
                Button("Warp") { doc?.beginWarp() }.disabled(doc?.canWarp != true)
                Divider()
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
            Button("Crop") { doc?.cropToSelection() }.disabled(doc?.selection == nil)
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
                Divider()
                Button("Layer via Copy") { doc?.layerViaCopy() }.keyboardShortcut("j")
                Button("Layer via Cut") { doc?.layerViaCut() }.keyboardShortcut("j", modifiers: [.command, .shift])
                    .disabled(doc?.selection == nil)
            }
            Button("Duplicate Layer…") { doc?.duplicateSelected() }
            Button("Delete Layer") { doc?.deleteSelected() }
            Divider()
            Menu("Layer Style") { LayerStyleMenuItems(doc: doc) }   // styles agent
            Menu("New Fill Layer") {
                Button("Solid Color…") { doc?.newFillLayer(.solid(session.foreground)) }
                Button("Gradient…") { doc?.newFillLayer(.gradient(GradientFill())) }
                Button("Pattern…") { if let d = doc { PatternFillDialog.newLayer(in: d) } }   // patterns agent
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
            Menu("Vector Mask") {
                Button("Reveal All") { doc?.addVectorMask(revealAll: true) }
                Button("Hide All") { doc?.addVectorMask(revealAll: false) }
                Button("Current Path") { doc?.vectorMaskFromCurrentPath() }.disabled(doc?.hasCurrentPath != true)
                Divider()
                Button("Delete") { doc?.deleteVectorMask() }.disabled(doc?.activeLayer?.vectorMask == nil)
                Button(doc?.activeLayer?.vectorMask?.enabled == false ? "Enable" : "Disable") { doc?.toggleVectorMaskEnabled() }
                    .disabled(doc?.activeLayer?.vectorMask == nil)
                Button("Rasterize") { doc?.rasterizeVectorMask() }.disabled(doc?.activeLayer?.vectorMask == nil)
            }
            .disabled(doc?.activeLayer == nil)
            Menu("Smart Objects") {                                                // linked agent
                let _ = LinkedWatch.install
                SmartObjectMenuItems(doc: doc)
            }
            .disabled(doc == nil)
            Menu("Rasterize") {                                                    // shapes agent
                let _ = ShapeToolOptionsBar.install()
                Button("Shape") { doc?.rasterizeShape() }.disabled(doc?.canRasterizeShape != true)
            }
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
            TypeMenuItems(session: session)   // type agent
            Divider()
            Button("Warp Text…") { if let d = session.active { WarpTextPanel.present(d) } }   // warp agent
                .disabled(!WarpTextPanel.canOpen(session.active))
        }
        CommandMenu("Select") {
            Button("All") {
                if editingText { NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil) } else { doc?.selectAll() }
            }
            .keyboardShortcut("a")
            Button("Deselect") { doc?.deselect() }.keyboardShortcut("d").disabled(doc?.selection == nil)
            Button("Reselect") { doc?.reselect() }.keyboardShortcut("d", modifiers: [.command, .shift]).disabled(doc?.previousSelection == nil)
            Button("Inverse") { doc?.inverseSelection() }.keyboardShortcut("i", modifiers: [.command, .shift]).disabled(doc?.selection == nil)
            Group {
            Divider()
            Button("All Layers") { doc?.selectAllLayers() }.keyboardShortcut("a", modifiers: [.command, .option]).disabled(doc == nil)
            Divider()
            // smart-selection agent: Color Range, Subject, Sky, Modify (and the W tools' options bars)
            let _ = SmartSelectionOptions.install()
            Button("Color Range…") { session.sheet = .colorRange }.disabled(doc == nil)
            Button("Subject") { doc?.selectSubject() }.disabled(doc == nil)
            Button("Sky") { doc?.selectSky() }.disabled(doc == nil)
            // select-and-mask agent
            Button("Select and Mask…") { SelectAndMask.open(doc) }
                .keyboardShortcut("r", modifiers: [.command, .option]).disabled(doc == nil || SelectAndMask.isOpen)
            Divider()
            Menu("Modify") {
                Button("Border…") { session.sheet = .modifySelection("border") }
                Button("Smooth…") { session.sheet = .modifySelection("smooth") }
                Button("Expand…") { session.sheet = .modifySelection("expand") }
                Button("Contract…") { session.sheet = .modifySelection("contract") }
                Button("Feather…") { session.sheet = .modifySelection("feather") }
                    .keyboardShortcut(KeyEquivalent(Character(UnicodeScalar(NSF6FunctionKey)!)), modifiers: .shift)
            }
            .disabled(doc?.selection == nil)
            Button(doc?.quickMask == true ? "Exit Quick Mask  (Q)" : "Edit in Quick Mask Mode  (Q)") { doc?.toggleQuickMask() }
                .disabled(doc == nil)
            Button("Save Selection…") { SelectionUI.shared.sheet = .save }.disabled(doc?.selection == nil)
            Button("Load Selection…") { SelectionUI.shared.sheet = .load }.disabled(doc?.document.savedSelections.isEmpty != false)
            }
        }
        CommandMenu("Filter") {
            SmartFilterMenuTop(doc: doc)                                   // smart filters agent: Last Filter (⌃⌘F)
            Divider()
            Button("Camera Raw Filter…") { CameraRawWindow.openForActiveLayer(in: session.active) }
                .keyboardShortcut("a", modifiers: [.command, .shift])
                .disabled(!CameraRawWindow.canOpen(session.active))
            Divider()
            SmartFilterMenuItems(doc: doc)                                 // Blur, Distort, Noise, Pixelate, Sharpen, Stylize, Other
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
        if SmartFilterDialog.owns(e.window) { return false }                      // a filter dialog: its own fields and buttons
        if SelectAndMask.isOpen { return SelectAndMask.handleKey(e, down: down) }  // the workspace owns the keys while open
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
        if e.keyCode == 51 || e.keyCode == 117, mods == [.option] || mods == [.command], let doc = session.active {
            // ⌥⌫ fills with the foreground colour, ⌘⌫ with the background (⇧: same, transparency kept)
            if down { doc.fillSelection(mods == [.option] ? session.foreground : session.background) }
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
        if PaintKeys.handle(e, doc: doc, session: session) { return true }          // 1…0: tool or layer opacity (⇧: flow / Fill)
        switch e.keyCode {
        case 123, 124, 125, 126:                                                   // arrows nudge with Move / Free Transform
            let step: Double = shift ? 10 : 1
            if session.tool.isSelectionTool, doc.selection != nil, !doc.transformState.isActive {   // the selection outline
                let v: (Double, Double) = [123: (-step, 0), 124: (step, 0), 125: (0, step), 126: (0, -step)][e.keyCode] ?? (0, 0)
                doc.nudgeSelection(dx: v.0, dy: v.1)
                return true
            }
            guard session.tool == .move || doc.transformState.isActive else { return false }
            let d: (Double, Double) = switch e.keyCode {
            case 123: (-step, 0)
            case 124: (step, 0)
            case 125: (0, step)
            default: (0, -step)
            }
            doc.nudge(dx: d.0, dy: d.1)
            return true
        case 51, 117:                                                              // delete: the selected area, else the selected layers
            if doc.selection != nil { doc.clearSelectedArea(); return true }
            guard !doc.selectedLayerIDs.isEmpty else { return false }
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
        case "q": doc.toggleQuickMask(); return true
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
