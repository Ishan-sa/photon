import AppKit
import PhotonCore
import SwiftUI

/// Photoshop mode's menu bar: File, Edit, Image, Layer, Type, Select, Filter, View (and the shared
/// Window and Help), with Photoshop's shortcuts. Items with a shortcut are `PSMenuItem`s: their
/// title, keys and action come from `PSShortcutTable` / `PSShortcutActions` (Shortcuts/), the same
/// actions PSKeys runs when the keys are pressed.
struct PSCommands: Commands {
    var session: DocumentSession { .shared }
    var doc: DocumentModel? { session.active }
    private var editingText: Bool { NSApp.keyWindow?.firstResponder is NSTextView }

    var body: some Commands {
        // App menu: ⌘H is View ▸ Extras and ⌘, Hide Layers in Photoshop, so Hide moves to ⌃⌘H and
        // Photoshop's Preferences (⌘K) take the Settings slot.
        CommandGroup(replacing: .appSettings) {
            PSMenuItem(id: "edit.preferences", title: "Preferences…")
        }
        CommandGroup(replacing: .appVisibility) {
            Button("Hide Photon") { NSApp.hide(nil) }.keyboardShortcut("h", modifiers: [.control, .command])
            Button("Hide Others") { NSApp.hideOtherApplications(nil) }.keyboardShortcut("h", modifiers: [.option, .command])
            Button("Show All") { NSApp.unhideAllApplications(nil) }
        }
        // ⌘M is Curves: Minimize moves to ⌃⌘M, as in Photoshop
        CommandGroup(replacing: .windowSize) {
            Button("Minimize") { NSApp.keyWindow?.performMiniaturize(nil) }.keyboardShortcut("m", modifiers: [.control, .command])
            Button("Zoom") { NSApp.keyWindow?.performZoom(nil) }
        }
        // File
        CommandGroup(replacing: .newItem) {
            PSMenuItem(id: "file.new")
            PSMenuItem(id: "file.open")
            Menu("Open Recent") {
                ForEach(session.recentDocuments, id: \.self) { url in
                    Button(url.deletingPathExtension().lastPathComponent) { session.open(url) }
                }
                if session.recentDocuments.isEmpty { Text("No Recent Documents") }
            }
            PSMenuItem(id: "file.openAs")
            Divider()
            PSMenuItem(id: "file.close")
            PSMenuItem(id: "file.closeAll")
        }
        CommandGroup(replacing: .saveItem) {
            PSMenuItem(id: "file.save")
            PSMenuItem(id: "file.saveAs")
            PSMenuItem(id: "file.saveCopyPSD")                                     // PSD agent
        }
        CommandGroup(replacing: .importExport) {
            Button("Place Embedded…") { if let d = doc { session.placeEmbedded(into: d) } }.disabled(doc == nil)
            Button("Place Linked…") { if let d = doc { session.placeLinked(into: d) } }.disabled(doc == nil)    // linked agent
            Menu("Export") {
                Button("Quick Export as PNG") { if let d = doc { session.quickExportPNG(d) } }
                PSMenuItem(id: "file.exportAs")
                PSMenuItem(id: "file.saveForWeb")
                ArtboardExportMenuItems(doc: doc)                                    // artboards (Artboards/)
                LayerCompsExportMenuItems(doc: doc)                                  // LayerComps/
            }
            .disabled(doc == nil)
            Menu("Automate") {                                                          // actions agent
                Button("Batch…") { ActionsBatchDialog.present(action: nil) }
                Button("Contact Sheet II…") { ContactSheetDialog.present() }
                Divider()
                Button("Crop and Straighten Photos") { CropStraighten.run(doc) }.disabled(doc == nil)
            }
        }
        CommandGroup(replacing: .printItem) {
            PSMenuItem(id: "file.print")
        }
        // Edit
        CommandGroup(replacing: .undoRedo) {
            Button(doc?.undoLabel.map { "Undo \($0)" } ?? "Undo") {
                if editingText { NSApp.sendAction(Selector(("undo:")), to: nil, from: nil) } else { doc?.undo() }
            }
            .psKey("edit.undo")
            Button(doc?.redoLabel.map { "Redo \($0)" } ?? "Redo") {
                if editingText { NSApp.sendAction(Selector(("redo:")), to: nil, from: nil) } else { doc?.redo() }
            }
            .psKey("edit.redo")
            PSMenuItem(id: "edit.toggleLastState")
            PSMenuItem(id: "edit.fade", title: FadeCommand.menuTitle(doc))      // pixels & colour agent
        }
        CommandGroup(replacing: .pasteboard) {
            Button("Cut") { if editingText { NSApp.sendAction(#selector(NSText.cut(_:)), to: nil, from: nil) } else { PSShortcutActions.perform("edit.cut") } }
                .psKey("edit.cut")
            Button("Copy") { if editingText { NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: nil) } else { PSShortcutActions.perform("edit.copy") } }
                .psKey("edit.copy")
            PSMenuItem(id: "edit.copyMerged")
            Button("Paste") {
                if editingText { NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: nil) } else { PSShortcutActions.perform("edit.paste") }
            }
            .psKey("edit.paste")
            Menu("Paste Special") {
                PSMenuItem(id: "edit.pasteInPlace")
                PSMenuItem(id: "edit.pasteInto")
            }
            Divider()
            // selections: Edit ▸ Fill / Stroke
            PSMenuItem(id: "edit.fill")
            Button("Stroke…") { SelectionUI.shared.sheet = .stroke }.disabled(doc?.selection == nil)
            Divider()
            // content-aware agent: Content-Aware Fill workspace, Content-Aware Scale (and the J tools' options bars)
            let _ = ContentAwareToolOptions.install()
            Button("Content-Aware Fill…") { ContentAwareFillWorkspace.open(doc) }.disabled(doc?.selection == nil || ContentAwareFillWorkspace.isOpen)
            PSMenuItem(id: "edit.contentAwareScale")
            Button("Sky Replacement…") { SkyReplacementDialog.present(doc) }.disabled(!SkyReplacementDialog.canOpen(doc))   // Sky/
            Button("Puppet Warp") { PuppetWarpWorkspace.begin(doc) }.disabled(!PuppetWarpWorkspace.canOpen(doc))   // track 3
            Button("Define Pattern…") { DefinePatternDialog.run(doc) }.disabled(doc == nil)         // patterns agent
            Button("Define Custom Shape…") { DefineCustomShapeDialog.run(doc) }.disabled(doc?.canDefineCustomShape != true)   // track 3
            Divider()
            PSMenuItem(id: "edit.freeTransform")
            Menu("Transform") {
                PSMenuItem(id: "edit.transformAgain", title: "Again")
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
            Divider()
            // pixels & colour agent: Edit ▸ Assign Profile… / Convert to Profile…
            Button("Assign Profile…") { if let d = doc { ProfileDialogs.presentAssign(d) } }.disabled(doc == nil)
            Button("Convert to Profile…") { if let d = doc { ProfileDialogs.presentConvert(d) } }.disabled(doc == nil)
            Divider()
            PSMenuItem(id: "edit.keyboardShortcuts")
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
            ImageModeMenu(doc: doc)                                    // Image ▸ Mode (pixels agent)
            Menu("Adjustments") {
                PSMenuItem(id: "image.levels")
                PSMenuItem(id: "image.curves")
                PSMenuItem(id: "image.hueSaturation")
                PSMenuItem(id: "image.colorBalance")
                PSMenuItem(id: "image.blackWhite")
                Button("Color Lookup…") { doc?.addClippedAdjustment(.colorLookup(ColorLookup()), kind: .colorLookup) }
                    .disabled(doc?.activeLayer == nil || doc?.has(.colorLookup) == false)
                Divider()
                PSMenuItem(id: "image.invert")
                Divider()
                ShadowsHighlightsMenuItem(doc: doc)                    // Adjust/AdjustMenu.swift
                Divider()
                PSMenuItem(id: "image.desaturate")
                PixelAdjustMenuItems(doc: doc)
            }
            .help("Photon adds these as adjustment layers clipped to the active layer")
            Divider()
            PSMenuItem(id: "image.autoTone")
            PSMenuItem(id: "image.autoContrast")
            PSMenuItem(id: "image.autoColor")
            Divider()
            PSMenuItem(id: "image.imageSize")
            PSMenuItem(id: "image.canvasSize")
            Menu("Image Rotation") {
                Button("180°") { doc?.rotateCanvas(quarterTurns: 2) }
                Button("90° Clockwise") { doc?.rotateCanvas(quarterTurns: 1) }
                Button("90° Counter Clockwise") { doc?.rotateCanvas(quarterTurns: -1) }
                Button("Arbitrary…") { session.sheet = .rotateArbitrary }.disabled(doc == nil)
                Divider()
                Button("Flip Canvas Horizontal") { doc?.flipCanvas(horizontal: true) }
                Button("Flip Canvas Vertical") { doc?.flipCanvas(horizontal: false) }
            }
            Divider()
            Button("Crop") { doc?.cropToSelection() }.disabled(doc?.selection == nil)
            Button("Trim…") { TrimDialog.present(doc) }.disabled(doc == nil)
            Button("Reveal All") { doc?.revealAll() }
            Divider()
            Button("Duplicate…") { DuplicateDocumentDialog.present(doc) }.disabled(doc == nil)
            ApplyImageMenuItem(doc: doc)                               // Adjust/ApplyImageDialog.swift
            CalculationsMenuItem(doc: doc)                             // Adjust/CalculationsDialog.swift
        }
        CommandMenu("Layer") {
            Group {
            Menu("New") {
                PSMenuItem(id: "layer.newDialog", title: "Layer…")
                Button("Layer from Background…") { doc?.convertBackground() }
                    .disabled(doc?.document.layers.first?.isBackground != true)
                Button("Group from Layers…") { doc?.groupSelected() }
                FrameNewMenuItems(doc: doc)                                         // frames (Frames/)
                ArtboardNewMenuItems(doc: doc)                                      // artboards (Artboards/)
                Divider()
                PSMenuItem(id: "layer.viaCopy")
                PSMenuItem(id: "layer.viaCut")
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
                ForEach(Array(Adjustment.Kind.documentGroups.enumerated()), id: \.offset) { i, group in
                    if i > 0 { Divider() }
                    ForEach(group, id: \.self) { k in Button(k.label + "…") { doc?.newAdjustmentLayer(k) }.disabled(doc?.has(k) == false) }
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
                PSMenuItem(id: "mask.target")
                PSMenuItem(id: "mask.targetComposite")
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
                RasterizeMenuItems(doc: doc)                                       // track 3: Photoshop's whole submenu
            }
            PSMenuItem(id: "layer.clip", title: doc?.clippingReleases == true ? "Release Clipping Mask" : "Create Clipping Mask")
            Divider()
            PSMenuItem(id: "layer.group", title: "Group Layers")
            PSMenuItem(id: "layer.ungroup", title: "Ungroup Layers")
            PSMenuItem(id: "layer.hide")
            Menu("Arrange") {
                PSMenuItem(id: "layer.front")
                PSMenuItem(id: "layer.forward")
                PSMenuItem(id: "layer.backward")
                PSMenuItem(id: "layer.back")
            }
            AlignMenus(doc: doc)
            }
            Group {
            PSMenuItem(id: "layer.lock")
            Divider()
            Button(doc?.linkCommandTitle ?? "Link Layers") { doc?.toggleLinkLayers() }.disabled(doc?.canLinkLayers != true)   // track 3
            Button("Select Linked Layers") { doc?.selectLinkedLayers() }.disabled(doc?.canSelectLinkedLayers != true)
            Divider()
            PSMenuItem(id: "layer.merge", title: doc?.mergePlan?.label ?? "Merge Down")
            PSMenuItem(id: "layer.mergeVisible")
            PSMenuItem(id: "layer.stampVisible")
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
            .psKey("select.all")
            PSMenuItem(id: "select.deselect")
            PSMenuItem(id: "select.reselect")
            PSMenuItem(id: "select.inverse")
            Group {
            Divider()
            PSMenuItem(id: "layer.selectAll", title: "All Layers")
            Divider()
            // smart-selection agent: Color Range, Subject, Sky, Modify (and the W tools' options bars)
            let _ = SmartSelectionOptions.install()
            Button("Color Range…") { session.sheet = .colorRange }.disabled(doc == nil)
            Button("Focus Area…") { session.sheet = .focusArea }.disabled(doc == nil)
            Button("Subject") { doc?.selectSubject() }.disabled(doc == nil)
            Button("Sky") { doc?.selectSky() }.disabled(doc == nil)
            // select-and-mask agent
            PSMenuItem(id: "select.selectAndMask")
            Divider()
            Menu("Modify") {
                Button("Border…") { session.sheet = .modifySelection("border") }
                Button("Smooth…") { session.sheet = .modifySelection("smooth") }
                Button("Expand…") { session.sheet = .modifySelection("expand") }
                Button("Contract…") { session.sheet = .modifySelection("contract") }
                PSMenuItem(id: "select.feather")
            }
            .disabled(doc?.selection == nil)
            Divider()
            Button("Transform Selection") { doc?.beginTransformSelection() }.disabled(doc?.selection == nil)   // pixels & colour agent
            Divider()
            Button(doc?.quickMask == true ? "Exit Quick Mask  (Q)" : "Edit in Quick Mask Mode  (Q)") { doc?.toggleQuickMask() }
                .disabled(doc == nil)
            Button("Save Selection…") { SelectionUI.shared.sheet = .save }.disabled(doc?.selection == nil)
            Button("Load Selection…") { SelectionUI.shared.sheet = .load }.disabled(doc?.document.savedSelections.isEmpty != false)
            }
        }
        CommandMenu("Filter") {
            SmartFilterMenuTop(doc: doc)                                   // smart filters agent: Last Filter (⌃⌘F)
            Divider()
            PSMenuItem(id: "filter.cameraRaw")
            PSMenuItem(id: "filter.lensCorrection")
            PSMenuItem(id: "filter.liquify")
            PSMenuItem(id: "filter.vanishingPoint")
            Divider()
            SmartFilterMenuItems(doc: doc)                                 // Blur, Distort, Noise, Pixelate, Render, Sharpen, Stylize, Other
        }
        // View: into the system View menu (a second "View" can't replace it, so it sits before Image)
        CommandGroup(before: .toolbar) {
            let v = PSViewOptions.shared
            PSMenuItem(id: "view.proofColors", title: (v.proofColors ? "✓ " : "") + "Proof Colors")
            PSMenuItem(id: "view.gamutWarning", title: (v.gamutWarning ? "✓ " : "") + "Gamut Warning")
            Divider()
            PSMenuItem(id: "view.zoomIn")
            PSMenuItem(id: "view.zoomOut")
            PSMenuItem(id: "view.fit")
            PSMenuItem(id: "view.actualPixels")
            Button("Reset View Rotation") { doc?.resetViewRotation() }.keyboardShortcut(.escape, modifiers: .shift)
                .disabled((doc?.viewRotation ?? 0) == 0)
            Menu("Screen Mode") {
                ForEach(PSScreenMode.allCases, id: \.rawValue) { m in
                    Button((PSScreenMode.current == m ? "✓ " : "") + m.label) { PSScreenMode.set(m) }
                }
            }
            Divider()
            Group {
            PSMenuItem(id: "view.extras", title: (v.extras ? "✓ " : "") + "Extras")
            Menu("Show") {
                PSMenuItem(id: "view.guides", title: (v.guides ? "✓ " : "") + "Guides")
                PSMenuItem(id: "view.grid", title: (v.grid ? "✓ " : "") + "Grid")
                Button((v.smartGuides ? "✓ " : "") + "Smart Guides") { v.smartGuides.toggle(); if v.smartGuides { v.extras = true } }
                ArtboardSliceShowMenuItems()                                         // artboards & slices (Artboards/)
                Button(doc?.maskToolState.showOverlay == true ? "Hide Mask Overlay  (\\)" : "Show Mask Overlay  (\\)") {
                    doc?.maskToolState.showOverlay.toggle()
                }
                .disabled(doc?.activeLayer?.mask == nil)
            }
            PSMenuItem(id: "view.rulers", title: (v.rulers ? "✓ " : "") + "Rulers")
            PSMenuItem(id: "view.snap", title: (v.snap ? "✓ " : "") + "Snap")
            Menu("Snap To") { SnapToMenuItems() }
            PSMenuItem(id: "view.lockGuides", title: (v.lockGuides ? "✓ " : "") + "Lock Guides")
            Button("Clear Guides") { doc?.change(label: "Clear Guides") { $0.guides.removeAll() } }
                .disabled(doc?.document.guides.isEmpty != false)
            Button("New Guide…") { if let d = doc { PSNewGuideDialog.present(d) } }.disabled(doc == nil)
            SliceViewMenuItems(doc: doc)                                             // slices (Artboards/)
            }
            Divider()
        }
        // Window: Photoshop's panel keys (the shared Window menu lists the panels themselves)
        CommandGroup(after: .windowArrangement) {
            Divider()
            let _ = DodgeBurnToolHandler.installOptionsBar()
            PSMenuItem(id: "panels.brushSettings")
            PSMenuItem(id: "panels.color", title: "Color…")
            PSMenuItem(id: "panels.layers", title: "Layers")
            let _ = HistoryBrushToolHandler.installOptionsBar()                         // history agent
            PSMenuItem(id: "panels.info")
            PSMenuItem(id: "panels.actions")
        }
    }
}

// MARK: - Keys

/// Photoshop mode's keys. Everything `PSShortcutTable` marks as dispatched runs from there (⌘/⌥/⌃
/// combos and function keys before the active tool, single keys after it); the rest is here:
/// tools (⇧ cycles a group), D, X, Q, [ ], { }, \, Space for the hand, ⌘Space / ⌥⌘Space to zoom,
/// arrows, Delete, Return/Esc for the tool, number keys, ⌃Tab between documents.
@MainActor enum PSKeys {
    static func handle(_ e: NSEvent, down: Bool) -> Bool {
        // a held tool key coming up: back to the tool before it (spring-loaded tools), whatever
        // window or dialog has the keyboard by now
        if !down, DocumentSession.shared.springKeyUp(keyCode: e.keyCode, at: e.timestamp, dragging: DocCanvasNSView.isDragging) { return true }
        if CameraRawWindow.owns(e.window) { return false }                        // it handles its own keys
        if SmartFilterDialog.owns(e.window) { return false }                      // a filter dialog: its own fields and buttons
        if AdjustPanel.owns(e.window) { return false }                            // Replace Color, Match Color, Sky Replacement: their own fields
        if SkyReplacementDialog.current != nil, SkyReplacementDialog.handleKey(e, down: down) { return true }
        if let lq = LiquifyWorkspace.current { return lq.handleKey(e) }            // Liquify is modal: its keys while open
        if let vp = VanishingWorkspace.current { return vp.handleKey(e) }          // so is Vanishing Point
        if SelectAndMask.isOpen { return SelectAndMask.handleKey(e, down: down) }  // the workspace owns the keys while open
        if ContentAwareFillWorkspace.isOpen { return ContentAwareFillWorkspace.handleKey(e, down: down) }   // content-aware agent
        // the shortcut list, Preferences and dialogs keep their keys (search fields, OK/Cancel)
        if PSShortcutsWindow.owns(e.window) || PSPreferencesWindow.owns(e.window) || PSDialog.isOpen || e.window?.sheetParent != nil { return false }
        let session = DocumentSession.shared
        if NSApp.keyWindow?.firstResponder is NSTextView { return false }          // typing in a field
        if NSApp.keyWindow?.attachedSheet != nil || session.sheet != nil { return false }
        let mods = e.modifierFlags.intersection([.command, .option, .control])
        let shift = e.modifierFlags.contains(.shift)
        if e.keyCode == 49, mods == [.command] || mods == [.option] || mods == [.command, .option] || PSViewOptions.shared.tempZoom != nil {
            // ⌘Space / ⌥Space (or ⌥⌘Space): hold to zoom in / out with a click, whatever the tool
            let want: PSViewOptions.TempZoom? = down ? (mods.contains(.option) ? .zoomOut : .zoomIn) : nil
            if PSViewOptions.shared.tempZoom != want { PSViewOptions.shared.tempZoom = want }
            DocCanvasNSView.refreshCursors()
            return true
        }
        if e.keyCode == 48, mods == [.control] {                                  // ⌃Tab / ⌃⇧Tab
            if down { session.cycleTabs(forward: !shift) }
            return true
        }
        // ⌘/⌥/⌃ combos and function keys: the table, before any tool sees them
        let early = !mods.isEmpty || PSShortcutActions.functionKeys[e.keyCode] != nil
        if early, let (x, c) = PSShortcutActions.entry(for: e) {
            if down, !PSShortcutActions.perform(x.id, combo: c) { NSSound.beep() }
            return true
        }
        guard mods.isEmpty else { return false }
        if e.keyCode == 49 {                                                       // space: hold for the hand
            if session.spaceHand != down {
                session.spaceHand = down
                DocCanvasNSView.refreshCursors()               // the hand over the canvas, then the tool's own again
            }
            return true
        }
        guard down, let doc = session.active else {
            // single-key table entries that don't need a document (Tab, F)
            if down, let (x, c) = PSShortcutActions.entry(for: e), PSShortcutActions.perform(x.id, combo: c) { return true }
            return false
        }
        // the active tool first (Return commits, Esc cancels…)
        if let h = CanvasTools.handler(for: session.tool, doc: doc), h.key(e, doc: doc, session: session) { return true }
        if PaintKeys.handle(e, doc: doc, session: session) { return true }          // 1…0: tool or layer opacity (⇧: flow / Fill)
        // single keys from the table: Tab / ⇧Tab, F / ⇧F, /, , and ., ⇧+ / ⇧−
        if let (x, c) = PSShortcutActions.entry(for: e) {
            if !PSShortcutActions.perform(x.id, combo: c) { NSSound.beep() }
            return true
        }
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
        default: break
        }
        if let c = ch.first, ch.count == 1, PSTool.allCases.contains(where: { $0.key == c }) {
            if e.isARepeat { return true }                       // held: the tool stays, nothing cycles
            if shift {
                session.spring.cancel()
                session.selectTool(key: c, cycle: true)
            } else {
                session.springKeyDown(key: c, keyCode: e.keyCode, at: e.timestamp)    // held, it springs back on release
            }
            return true
        }
        return false
    }
}
