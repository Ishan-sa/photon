import AppKit
import PhotonCore
import SwiftUI

/// Submenus that Edit ▸ Menus… can hide.
private typealias Menu = CommandSubmenu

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
            PSMenuItem(id: "file.openAsSmartObject")
            Divider()
            PSMenuItem(id: "file.close")
            PSMenuItem(id: "file.closeAll")
            PSMenuItem(id: "file.closeOthers")
        }
        CommandGroup(replacing: .saveItem) {
            PSMenuItem(id: "file.save")
            PSMenuItem(id: "file.saveAs")
            PSMenuItem(id: "file.saveCopyPSD")                                     // PSD agent
            PSMenuItem(id: "file.revert")                                          // Files/
        }
        CommandGroup(replacing: .importExport) {
            PSMenuItem(id: "file.placeEmbedded")
            PSMenuItem(id: "file.placeLinked")                                          // linked agent
            Menu("Export") {
                PSMenuItem(id: "file.quickExport")
                PSMenuItem(id: "file.exportAs")
                PSMenuItem(id: "file.saveForWeb")
                PSMenuItem(id: "file.artboardsToFiles")                              // artboards (Artboards/)
                PSMenuItem(id: "file.artboardsToPDF")                                // Exports/
                PSMenuItem(id: "file.compsToFiles")                                  // LayerComps/
                PSMenuItem(id: "file.compsToPDF")
                PSMenuItem(id: "file.dataSetsToFiles")                               // ImageMenu/
                Divider()
                PSMenuItem(id: "file.layersToFiles")                                 // Exports/
                PSMenuItem(id: "file.pathsToIllustrator")
                PSMenuItem(id: "file.lookupTables")
                PSMenuItem(id: "file.zoomify")
                Divider()
                PSMenuItem(id: "file.renderVideo")                                   // Timeline/
            }
            .disabled(doc == nil)
            Menu("Generate") { PSMenuItem(id: "file.imageAssets", title: (ImageAssetsWatcher.isOn(doc) ? "✓ " : "") + "Image Assets") }
            PSMenuItem(id: "file.package")
            Menu("Automate") {                                                          // actions agent
                PSMenuItem(id: "file.batch")
                PSMenuItem(id: "file.pdfPresentation")
                PSMenuItem(id: "file.createDroplet")
                Divider()
                PSMenuItem(id: "file.cropAndStraighten")
                Divider()
                PSMenuItem(id: "file.contactSheet")
                Divider()
                PSMenuItem(id: "file.conditionalMode")
                PSMenuItem(id: "file.fitImage")
                PSMenuItem(id: "file.lensCorrectionBatch")
                Divider()
                PSMenuItem(id: "file.mergeToHDRPro")
                PSMenuItem(id: "file.photomerge")
            }
            Menu("Scripts") {                                                           // Scripts/
                PSMenuItem(id: "file.imageProcessor")
                Divider()
                PSMenuItem(id: "file.deleteEmptyLayers")
                PSMenuItem(id: "file.flattenEffects")
                PSMenuItem(id: "file.flattenMasks")
                Divider()
                PSMenuItem(id: "file.loadFilesIntoStack")
                PSMenuItem(id: "file.statistics")
            }
            Menu("Import") {
                PSMenuItem(id: "file.importDataSets")                                    // ImageMenu/
                PSMenuItem(id: "file.videoFrames")                                       // Exports/
            }
        }
        CommandGroup(replacing: .printItem) {
            PSMenuItem(id: "file.info")
            Divider()
            PSMenuItem(id: "file.print")
            PSMenuItem(id: "file.printOne")
            ShowAllMenuItems(menu: "File")
        }
        // Edit
        CommandGroup(replacing: .undoRedo) {
            Button {
                if editingText { NSApp.sendAction(Selector(("undo:")), to: nil, from: nil) } else { doc?.undo() }
            } label: { MenuLabel("edit.undo", doc?.undoLabel.map { "Undo \($0)" } ?? "Undo") }
            .psKey("edit.undo")
            Button {
                if editingText { NSApp.sendAction(Selector(("redo:")), to: nil, from: nil) } else { doc?.redo() }
            } label: { MenuLabel("edit.redo", doc?.redoLabel.map { "Redo \($0)" } ?? "Redo") }
            .psKey("edit.redo")
            PSMenuItem(id: "edit.toggleLastState")
            PSMenuItem(id: "edit.fade", title: FadeCommand.menuTitle(doc))      // pixels & colour agent
        }
        CommandGroup(replacing: .pasteboard) {
            Button { if editingText { NSApp.sendAction(#selector(NSText.cut(_:)), to: nil, from: nil) } else { PSShortcutActions.perform("edit.cut") } } label: { MenuLabel("edit.cut", "Cut") }
                .psKey("edit.cut")
            Button { if editingText { NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: nil) } else { PSShortcutActions.perform("edit.copy") } } label: { MenuLabel("edit.copy", "Copy") }
                .psKey("edit.copy")
            PSMenuItem(id: "edit.copyMerged")
            Button {
                if editingText { NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: nil) } else { PSShortcutActions.perform("edit.paste") }
            } label: { MenuLabel("edit.paste", "Paste") }
            .psKey("edit.paste")
            Menu("Paste Special") {
                PSMenuItem(id: "edit.pasteWithoutFormatting")
                PSMenuItem(id: "edit.pasteInPlace")
                PSMenuItem(id: "edit.pasteInto")
                PSMenuItem(id: "edit.pasteOutside")
            }
            PSMenuItem(id: "edit.clearArea")
            Divider()
            PSMenuItem(id: "edit.search")                  // Edit/
            PSMenuItem(id: "edit.checkSpelling")
            PSMenuItem(id: "edit.findReplace")
            Divider()
            // selections: Edit ▸ Fill / Stroke
            PSMenuItem(id: "edit.fill")
            PSMenuItem(id: "selection.stroke")
            Divider()
            // content-aware agent: Content-Aware Fill workspace, Content-Aware Scale (and the J tools' options bars)
            let _ = ContentAwareToolOptions.install()
            PSMenuItem(id: "selection.contentAwareFill")
            PSMenuItem(id: "edit.generativeFill")          // Generative/
            PSMenuItem(id: "edit.generateImage")
            PSMenuItem(id: "edit.contentAwareScale")
            PSMenuItem(id: "edit.skyReplacement")          // Sky/
            PSMenuItem(id: "edit.puppetWarp")              // track 3
            PSMenuItem(id: "edit.perspectiveWarp")
            PSMenuItem(id: "edit.defineBrush")             // Brushes/
            PSMenuItem(id: "edit.definePattern")           // patterns agent
            PSMenuItem(id: "edit.defineShape")             // track 3
            Divider()
            PSMenuItem(id: "edit.freeTransform")
            Menu("Transform") {
                PSMenuItem(id: "edit.transformAgain", title: "Again")
                Divider()
                PSMenuItems(["transform.scale", "transform.rotate", "transform.skew", "transform.distort", "transform.perspective", "transform.warp"])
                Divider()
                PSMenuItems(["transform.rotate180", "transform.rotateCW", "transform.rotateCCW"])
                Divider()
                PSMenuItems(["transform.flipH", "transform.flipV"])
            }
            .disabled(doc == nil)
            PSMenuItems(["edit.autoAlign", "edit.autoBlend"])      // Automate/
            Divider()
            Menu("Purge") { PSMenuItems(["purge.undo", "purge.clipboard", "purge.histories", "purge.all"]) }
            Divider()
            Menu("Presets") { PSMenuItems(["edit.presetManager", "edit.exchangePresets"]) }    // Presets/
            Divider()
            // pixels & colour agent: Edit ▸ Assign Profile… / Convert to Profile…
            PSMenuItem(id: "edit.colorSettings")
            PSMenuItem(id: "edit.assignProfile")
            PSMenuItem(id: "edit.convertProfile")
            Divider()
            PSMenuItem(id: "edit.keyboardShortcuts")
            PSMenuItems(["edit.menus", "edit.toolbar"])    // Presets/
            ShowAllMenuItems(menu: "Edit")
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
                PSMenuItems(["image.brightnessContrast", "image.levels", "image.curves", "image.exposure"])
                Divider()
                PSMenuItems(["image.vibrance", "image.hueSaturation", "image.colorBalance", "image.blackWhite", "image.photoFilter", "image.channelMixer", "image.colorLookup"])
                Divider()
                PSMenuItems(["image.invert", "image.posterize", "image.threshold", "image.gradientMap", "image.selectiveColor"])
                Divider()
                PSMenuItems(["image.shadowsHighlights", "image.hdrToning"])        // Adjust/AdjustMenu.swift, Float32/FloatUI.swift
                Divider()
                PSMenuItems(["image.desaturate", "image.matchColor", "image.replaceColor", "image.equalize"])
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
                PSMenuItems(["image.rotate180", "image.rotate90CW", "image.rotate90CCW", "image.rotateArbitrary"])
                Divider()
                PSMenuItems(["image.flipH", "image.flipV"])
            }
            Divider()
            PSMenuItems(["image.crop", "image.trim", "image.revealAll"])
            Divider()
            PSMenuItems(["image.duplicate", "image.applyImage", "image.calculations"])
            Divider()
            Menu("Variables") { PSMenuItems(["image.variables", "image.dataSets"]) }.disabled(doc == nil)   // ImageMenu/
            PSMenuItem(id: "image.applyDataSet")
            Divider()
            PSMenuItem(id: "image.trap")
            Divider()
            Menu("Analysis") {
                Menu("Set Measurement Scale") { PSMenuItems(["image.measurementScaleDefault", "image.measurementScaleCustom"]) }
                Menu("Select Data Points") { PSMenuItem(id: "image.measurementDataPoints") }
                Divider()
                PSMenuItem(id: "image.recordMeasurements")
                Divider()
                PSMenuItems(["image.rulerTool", "image.countTool"])
                Divider()
                PSMenuItem(id: "image.placeScaleMarker")
            }
            .disabled(doc == nil)
            ShowAllMenuItems(menu: "Image")
        }
        CommandMenu("Layer") {
            Group {
            Menu("New") {
                PSMenuItem(id: "layer.newDialog", title: "Layer…")
                PSMenuItems(["layer.fromBackground", "layer.groupFromLayers"])
                PSMenuItems(["layer.frameFromLayers", "layer.convertToFrame"])                             // frames (Frames/)
                PSMenuItems(["layer.artboard", "layer.artboardFromGroup", "layer.artboardFromLayers"])     // artboards (Artboards/)
                Divider()
                PSMenuItem(id: "layer.viaCopy")
                PSMenuItem(id: "layer.viaCut")
            }
            PSMenuItems(["layer.copyCSS", "layer.copySVG"])
            PSMenuItem(id: "layer.duplicate")
            Menu("Delete") { PSMenuItems(["layer.delete", "layer.deleteHidden"]) }
            PSMenuItem(id: "layer.rename")
            Divider()
            PSMenuItems(["layer.quickExport", "layer.exportAs"])                                   // Files/
            Divider()
            Menu("Layer Style") { LayerStyleMenuItems(doc: doc) }   // styles agent
            Menu("Smart Filter") {
                let l = doc?.activeLayer
                PSMenuItem(id: "smartFilter.enable", title: l?.filters.contains { $0.enabled } == false ? "Enable Smart Filters" : "Disable Smart Filters")
                PSMenuItem(id: "smartFilter.mask", title: l?.filterMask == nil ? "Add Filter Mask" : "Delete Filter Mask")
                PSMenuItem(id: "smartFilter.maskEnable", title: l?.filterMask?.enabled == false ? "Enable Filter Mask" : "Disable Filter Mask")
                Divider()
                PSMenuItem(id: "smartFilter.clear")
            }
            .disabled(doc?.activeLayer?.filters.isEmpty != false)
            Divider()
            Menu("New Fill Layer") {
                PSMenuItems(["fillLayer.solid", "fillLayer.gradient", "fillLayer.pattern"])
            }
            Menu("New Adjustment Layer") {
                ForEach(Array(Adjustment.Kind.documentGroups.enumerated()), id: \.offset) { i, group in
                    if i > 0 { Divider() }
                    PSMenuItems(group.map { "adjustmentLayer.\($0.rawValue)" })
                }
            }
            }
            Group {
            PSMenuItem(id: "layer.contentOptions")
            Divider()
            Menu("Layer Mask") {
                let m = doc?.activeLayer?.mask
                PSMenuItems(["layerMask.revealAll", "layerMask.hideAll", "layerMask.revealSelection", "layerMask.hideSelection", "layerMask.fromTransparency"])
                Divider()
                PSMenuItems(["layerMask.delete", "layerMask.apply"])
                Divider()
                PSMenuItem(id: "layerMask.enable", title: m?.enabled == false ? "Enable" : "Disable")
                PSMenuItem(id: "layerMask.link", title: m?.linked == false ? "Link" : "Unlink")
                PSMenuItem(id: "layerMask.invert")
                Divider()
                PSMenuItem(id: "mask.target")
                PSMenuItem(id: "mask.targetComposite")
            }
            Menu("Vector Mask") {
                PSMenuItems(["vectorMask.revealAll", "vectorMask.hideAll", "vectorMask.currentPath"])
                Divider()
                PSMenuItem(id: "vectorMask.delete")
                PSMenuItem(id: "vectorMask.enable", title: doc?.activeLayer?.vectorMask?.enabled == false ? "Enable" : "Disable")
                PSMenuItem(id: "vectorMask.rasterize")
            }
            .disabled(doc?.activeLayer == nil)
            PSMenuItem(id: "layer.maskObjects")
            Menu("Smart Objects") {                                                // linked agent
                let _ = LinkedWatch.install
                SmartObjectMenuItems()
            }
            .disabled(doc == nil)
            Menu("Video Layers") { PSMenuItem(id: "videoLayer.fromFile") }.disabled(doc == nil)    // Timeline/
            Menu("Rasterize") {                                                    // shapes agent
                let _ = ShapeToolOptionsBar.install()
                RasterizeMenuItems()                                               // track 3: Photoshop's whole submenu
            }
            PSMenuItem(id: "layer.newSlice")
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
                Divider()
                PSMenuItem(id: "layer.reverse")
            }
            Menu("Combine Shapes") { PSMenuItems(["shapes.unite", "shapes.subtract", "shapes.intersect", "shapes.exclude"]) }
                .disabled(!PSShortcutActions.isEnabled("shapes.unite"))
            AlignMenus()
            }
            Group {
            PSMenuItem(id: "layer.lock")
            Divider()
            PSMenuItem(id: "layer.link", title: doc?.linkCommandTitle ?? "Link Layers")   // track 3
            PSMenuItem(id: "layer.selectLinked")
            Divider()
            PSMenuItem(id: "layer.merge", title: doc?.mergePlan?.label ?? "Merge Down")
            PSMenuItem(id: "layer.mergeVisible")
            PSMenuItem(id: "layer.stampVisible")
            PSMenuItem(id: "layer.flatten")
            Divider()
            Menu("Matting") {
                PSMenuItems(["matting.decontaminate", "matting.defringe"])
                Divider()
                PSMenuItems(["matting.black", "matting.white"])
            }
            .disabled(!PSShortcutActions.isEnabled("matting.black"))
            ShowAllMenuItems(menu: "Layer")
            }
        }
        CommandMenu("Type") {
            TypeMenuItems(session: session)   // type agent
            Divider()
            PSMenuItem(id: "type.warp")       // warp agent
            ShowAllMenuItems(menu: "Type")
        }
        CommandMenu("Select") {
            Button {
                if editingText { NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil) } else { doc?.selectAll() }
            } label: { MenuLabel("select.all", "All") }
            .psKey("select.all")
            PSMenuItem(id: "select.deselect")
            PSMenuItem(id: "select.reselect")
            PSMenuItem(id: "select.inverse")
            Group {
            Divider()
            PSMenuItem(id: "layer.selectAll", title: "All Layers")
            PSMenuItems(["layer.deselect", "layer.find"])
            PSMenuItem(id: "layer.isolate", title: (LayersPanelState.shared.isIsolating(doc) ? "✓ " : "") + "Isolate Layers")
            Divider()
            // smart-selection agent: Color Range, Subject, Sky, Modify (and the W tools' options bars)
            let _ = SmartSelectionOptions.install()
            PSMenuItems(["selection.colorRange", "select.focusArea", "select.subject", "select.sky"])
            // select-and-mask agent
            PSMenuItem(id: "select.selectAndMask")
            Divider()
            Menu("Modify") {
                PSMenuItems(["select.border", "select.smooth", "select.expand", "select.contract", "select.feather"])
            }
            .disabled(doc?.selection == nil)
            PSMenuItems(["select.grow", "select.similar"])
            Divider()
            PSMenuItem(id: "select.transformSelection")                    // pixels & colour agent
            Divider()
            // its single key isn't a menu key, so the title says it
            let quickMaskKey = psKeys("tool.quickMask").map { "  (\($0))" } ?? ""
            PSMenuItem(id: "select.quickMask", title: (doc?.quickMask == true ? "Exit Quick Mask" : "Edit in Quick Mask Mode") + quickMaskKey)
            PSMenuItems(["selection.save", "selection.load"])
            ShowAllMenuItems(menu: "Select")
            }
        }
        CommandMenu("Filter") {
            SmartFilterMenuTop(doc: doc)                                   // smart filters agent: Last Filter (⌃⌘F)
            Divider()
            PSMenuItem(id: "filter.neuralFilters")
            Divider()
            PSMenuItem(id: "filter.adaptiveWideAngle")
            PSMenuItem(id: "filter.cameraRaw")
            PSMenuItem(id: "filter.lensCorrection")
            PSMenuItem(id: "filter.liquify")
            PSMenuItem(id: "filter.vanishingPoint")
            Divider()
            SmartFilterMenuItems(doc: doc)                                 // Blur, Distort, Noise, Pixelate, Render, Sharpen, Stylize, Other
            ShowAllMenuItems(menu: "Filter")
        }
        // View: into the system View menu (a second "View" can't replace it, so it sits before Image)
        CommandGroup(before: .toolbar) {
            let v = PSViewOptions.shared
            Menu("Proof Setup") { ProofSetupMenuItems() }                                // View/ViewMenu.swift
            PSMenuItem(id: "view.proofColors", title: (v.proofColors ? "✓ " : "") + "Proof Colors")
            PSMenuItem(id: "view.gamutWarning", title: (v.gamutWarning ? "✓ " : "") + "Gamut Warning")
            PSMenuItem(id: "view.floatPreview")
            Divider()
            Group {
                PSMenuItem(id: "view.zoomIn")
                PSMenuItem(id: "view.zoomOut")
                PSMenuItem(id: "view.fit")
                PSMenuItem(id: "view.fitLayers")
                PSMenuItem(id: "view.fitArtboard")
                PSMenuItem(id: "view.actualPixels")
                PSMenuItem(id: "view.200")
                PSMenuItem(id: "view.printSize")
                PSMenuItem(id: "view.actualSize")
                PSMenuItem(id: "view.flip", title: (doc?.viewFlipped == true ? "✓ " : "") + "Flip Horizontal")
                PSMenuItem(id: "view.pattern", title: (doc?.showsPattern == true ? "✓ " : "") + "Pattern Preview")
            }
            Button("Reset View Rotation") { doc?.resetViewRotation() }.keyboardShortcut(.escape, modifiers: .shift)
                .disabled((doc?.viewRotation ?? 0) == 0)
            Menu("Screen Mode") {
                let now = PSScreenMode.current
                PSMenuItem(id: "screenMode.standard", title: (now == .standard ? "✓ " : "") + PSScreenMode.standard.label)
                PSMenuItem(id: "screenMode.menuBar", title: (now == .fullWithMenuBar ? "✓ " : "") + PSScreenMode.fullWithMenuBar.label)
                PSMenuItem(id: "screenMode.full", title: (now == .full ? "✓ " : "") + PSScreenMode.full.label)
            }
            Divider()
            Group {
            PSMenuItem(id: "view.extras", title: (v.extras ? "✓ " : "") + "Extras")
            Menu("Show") { ShowMenuItems(doc: doc) }
            PSMenuItem(id: "view.rulers", title: (v.rulers ? "✓ " : "") + "Rulers")
            PSMenuItem(id: "view.snap", title: (v.snap ? "✓ " : "") + "Snap")
            Menu("Snap To") { SnapToMenuItems() }
            PSMenuItem(id: "view.lockGuides", title: (v.lockGuides ? "✓ " : "") + "Lock Guides")
            PSMenuItem(id: "view.clearGuides")
            PSMenuItem(id: "view.newGuide")
            PSMenuItem(id: "view.guideLayout")
            PSMenuItem(id: "view.guidesFromShape")
            SliceViewMenuItems()                                                     // slices (Artboards/)
            }
            ShowAllMenuItems(menu: "View")
            Divider()
        }
        // Window: Photoshop's panel keys (the shared Window menu lists the panels themselves)
        CommandGroup(after: .windowArrangement) {
            Divider()
            let _ = DodgeBurnToolHandler.installOptionsBar()
            PSMenuItem(id: "panels.brushSettings")
            PSMenuItem(id: "panels.color")
            PSMenuItem(id: "panels.layers", title: "Layers")
            let _ = HistoryBrushToolHandler.installOptionsBar()                         // history agent
            PSMenuItem(id: "panels.info")
            PSMenuItem(id: "panels.actions")
            ShowAllMenuItems(menu: "Window")
        }
    }
}

// MARK: - Keys

/// Photoshop mode's keys. The commands' (Edit ▸ Keyboard Shortcuts…, PSKeySettings) and the ones
/// `PSShortcutTable` dispatches run from there: ⌘/⌥/⌃ combos and function keys before the active
/// tool, single keys and the tools' letters (⇧ cycles a group) after it. The rest is here: \, Space
/// for the hand, ⌘Space / ⌥⌘Space to zoom, arrows, Delete, Return/Esc for the tool, number keys,
/// ⌃Tab between documents.
@MainActor enum PSKeys {
    static func handle(_ e: NSEvent, down: Bool) -> Bool {
        // a held tool key coming up: back to the tool before it (spring-loaded tools), whatever
        // window or dialog has the keyboard by now
        if !down, DocumentSession.shared.springKeyUp(keyCode: e.keyCode, at: e.timestamp, dragging: DocCanvasNSView.isDragging) { return true }
        if PSShortcutRecorder.isRecording { return false }                         // Keyboard Shortcuts is reading a new key
        if down, PSTextKeys.handle(e) { return true }
        if CameraRawWindow.owns(e.window) { return false }                        // it handles its own keys
        if SmartFilterDialog.owns(e.window) { return false }                      // a filter dialog: its own fields and buttons
        if AdjustPanel.owns(e.window) { return false }                            // Replace Color, Match Color, Sky Replacement: their own fields
        if SkyReplacementDialog.current != nil, SkyReplacementDialog.handleKey(e, down: down) { return true }
        if let lq = LiquifyWorkspace.current { return lq.handleKey(e) }            // Liquify is modal: its keys while open
        if let vp = VanishingWorkspace.current { return vp.handleKey(e) }          // so is Vanishing Point
        if let wa = WideAngleWorkspace.current { return wa.handleKey(e) }          // and Adaptive Wide Angle
        if let nf = NeuralWorkspace.current { return nf.handleKey(e) }             // and Neural Filters
        if SelectAndMask.isOpen { return SelectAndMask.handleKey(e, down: down) }  // the workspace owns the keys while open
        if ContentAwareFillWorkspace.isOpen { return ContentAwareFillWorkspace.handleKey(e, down: down) }   // content-aware agent
        // the shortcut list, Preferences and dialogs keep their keys (search fields, OK/Cancel)
        if PSPreferencesWindow.owns(e.window) || PSDialog.isOpen || e.window?.sheetParent != nil { return false }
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
        if CloneSourceKeys.handle(e, down: down, session: session) { return true }   // ⌥⇧ with the Clone Stamp (Panels/CloneSources.swift)
        let early = !mods.isEmpty || PSShortcutActions.functionKeys[e.keyCode] != nil
        if early, let (id, c) = PSShortcutActions.command(for: e) {
            if down, !PSShortcutActions.perform(id, combo: c) { NSSound.beep() }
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
            if down, let (id, c) = PSShortcutActions.single(for: e), PSShortcutActions.perform(id, combo: c) { return true }
            return false
        }
        // the active tool first (Return commits, Esc cancels…)
        if let h = CanvasTools.handler(for: session.tool, doc: doc), h.key(e, doc: doc, session: session) { return true }
        if PaintKeys.handle(e, doc: doc, session: session) { return true }          // 1…0: tool or layer opacity (⇧: flow / Fill)
        // a tool's letter, or another single key: Tab / ⇧Tab, F / ⇧F, D, X, Q, /, [ and ], , and ., ⇧+ / ⇧−
        if let (id, c) = PSShortcutActions.single(for: e) {
            guard PSCommandTable.command(id)?.tool != nil, case .char(let s) = c.key, let letter = s.first else {
                if !PSShortcutActions.perform(id, combo: c) { NSSound.beep() }
                return true
            }
            if e.isARepeat { return true }                       // held: the tool stays, nothing cycles
            if shift {
                session.spring.cancel()
                session.selectTool(key: letter, cycle: true)
            } else {
                session.springKeyDown(key: letter, keyCode: e.keyCode, at: e.timestamp)    // held, it springs back on release
            }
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
            if doc.selection != nil { doc.deleteSelectedArea(); return true }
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
        if e.charactersIgnoringModifiers == "\\" { doc.maskToolState.showOverlay.toggle(); return true }
        return false
    }
}
