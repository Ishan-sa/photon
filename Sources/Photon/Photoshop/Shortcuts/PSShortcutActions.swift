import AppKit
import PhotonCore
import SwiftUI

// What each dispatched entry of `PSShortcutTable` does (PSMenuActions.swift: the commands without a
// key in Photoshop's defaults). PSKeys (Chrome/PSCommands.swift) runs these for key presses, and the
// menus call the same actions through `PSMenuItem`, so a menu item and its keys can't drift apart.

@MainActor enum PSShortcutActions {
    struct Action {
        var enabled: () -> Bool = { true }
        var run: (_ combo: PSKeyCombo?) -> Void
    }

    private static var session: DocumentSession { .shared }
    private static var doc: DocumentModel? { session.active }
    private static var ws: WorkspaceController { .shared }

    static func isEnabled(_ id: String) -> Bool { action(id)?.enabled() ?? false }

    /// Runs `id` if it's enabled; false if it isn't (or has no action).
    @discardableResult static func perform(_ id: String, combo: PSKeyCombo? = nil) -> Bool {
        guard let a = action(id), a.enabled() else { return false }
        a.run(combo)
        return true
    }

    // MARK: Keys → table

    /// The key press as a table combo (the unshifted US-layout character for printable keys).
    static func combo(_ e: NSEvent) -> PSKeyCombo? {
        let f = e.modifierFlags
        let base: PSKeyBase
        switch e.keyCode {
        case 48: base = .tab
        case 49: base = .space
        case 51, 117: base = .delete
        case 53: base = .escape
        case 36, 76: base = .enter
        case 123: base = .left
        case 124: base = .right
        case 125: base = .down
        case 126: base = .up
        default:
            if let n = functionKeys[e.keyCode] { base = .function(n); break }
            if let c = baseCharacters[e.keyCode] { base = .char(c); break }
            var s = (e.characters(byApplyingModifiers: []) ?? e.charactersIgnoringModifiers ?? "").lowercased()
            s = PSKeyCombo.unshifted[s] ?? s
            guard s.count == 1 else { return nil }
            base = .char(s)
        }
        return PSKeyCombo(key: base, command: f.contains(.command), shift: f.contains(.shift), option: f.contains(.option),
                          control: f.contains(.control))
    }

    /// US ANSI key codes → their unshifted character (layout-independent table lookups; posted
    /// harness events carry these codes too).
    static let baseCharacters: [UInt16: String] = [
        0: "a", 1: "s", 2: "d", 3: "f", 4: "h", 5: "g", 6: "z", 7: "x", 8: "c", 9: "v", 11: "b", 12: "q", 13: "w", 14: "e",
        15: "r", 16: "y", 17: "t", 18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5", 24: "=", 25: "9", 26: "7", 27: "-",
        28: "8", 29: "0", 30: "]", 31: "o", 32: "u", 33: "[", 34: "i", 35: "p", 37: "l", 38: "j", 39: "'", 40: "k", 41: ";",
        42: "\\", 43: ",", 44: "/", 45: "n", 46: "m", 47: ".", 50: "`",
        82: "0", 83: "1", 84: "2", 85: "3", 86: "4", 87: "5", 88: "6", 89: "7", 91: "8", 92: "9", 78: "-", 69: "=",
    ]
    static let functionKeys: [UInt16: Int] = [122: 1, 120: 2, 99: 3, 118: 4, 96: 5, 97: 6, 98: 7, 100: 8, 101: 9, 109: 10, 103: 11, 111: 12]
    /// The command a key press runs, if any: the user's keys, then the table's that can't be changed.
    static func command(for e: NSEvent) -> (id: String, combo: PSKeyCombo)? {
        guard let c = combo(e) else { return nil }
        if let id = PSKeySettings.shared.map.command(for: c)?.id { return (id, c) }
        return PSShortcutTable.dispatched(for: c).first { !PSCommandTable.isEditable($0.id) }.map { ($0.id, c) }
    }

    /// The same for a key without ⌘, ⌥ or ⌃: what it types, then where it is on the keyboard.
    /// ⇧ and a letter is that letter's command too (⇧F goes back, ⇧B cycles the group).
    static func single(for e: NSEvent) -> (id: String, combo: PSKeyCombo)? {
        let typed = (e.charactersIgnoringModifiers ?? "").lowercased(), shift = e.modifierFlags.contains(.shift)
        let letter = typed.count == 1 && ("a"..."z").contains(typed)
        let sign = PSKeyCombo.unshifted[typed]
        if let id = PSKeySettings.shared.map.command(for: PSKeyCombo(key: .char(sign ?? typed), shift: sign != nil))?.id {
            return (id, PSKeyCombo(key: .char(sign ?? typed), shift: letter ? shift : sign != nil))
        }
        return command(for: e)
    }

    // MARK: Actions

    /// What a command does; nil when it has no action. In a Bitmap, Indexed or Multichannel document the
    /// ones that need layers or a full picture are off (SpecialModes.swift).
    static func action(_ id: String) -> Action? {
        guard let a = plainAction(id) else { return nil }
        guard let c = doc?.canvas, c.special != nil || c.isFloat else { return a }
        return Action(enabled: { SpecialModes.allows(id, in: c, onChannels: doc?.targetsAlpha == true) && a.enabled() }, run: a.run)
    }

    private static func plainAction(_ id: String) -> Action? {
        let hasDoc: () -> Bool = { doc != nil }
        let hasLayer: () -> Bool = { doc?.activeLayer != nil }
        let hasSelection: () -> Bool = { doc?.selection != nil }
        let never: () -> Bool = { false }
        let canFill: () -> Bool = { hasLayer() || doc?.targetsAlpha == true }               // a layer, or the selected alpha channels
        func d(_ body: @escaping (DocumentModel) -> Void) -> (PSKeyCombo?) -> Void { { _ in if let x = doc { body(x) } } }

        // with the Brush, Pencil, Gradient or Paint Bucket the blend keys set the tool's Mode (BrushModes.swift), else the layers'
        let brushing: () -> Bool = { BrushMode.tools.contains(session.tool) }
        if id.hasPrefix("layer.blend."), let mode = PhotonCore.BlendMode(rawValue: String(id.dropFirst(12))) {
            return Action(enabled: { brushing() || doc?.blendableSelection.isEmpty == false }) { _ in
                if brushing() { PaintSettings.shared[mode: session.tool] = .blend(mode) } else { doc?.setBlendFromKeys(mode) }
            }
        }
        switch id {
        // File
        case "file.new": return Action { _ in session.sheet = .newDocument }
        case "file.open", "file.openAs": return Action { _ in session.presentOpenPanel() }
        case "file.close": return Action { _ in if let x = session.activeView { session.close(x) } else { NSApp.keyWindow?.performClose(nil) } }
        case "file.closeAll": return Action(enabled: { session.hasDocuments }) { _ in for x in session.documents { if !session.close(x) { break } } }
        case "file.closeOthers": return Action(enabled: { session.views.count > 1 }) { _ in if let x = session.activeView { session.closeOthers(x) } }
        case "file.revert": return Action(enabled: { doc.map { session.canRevert($0) } ?? false }, run: d { session.revert($0) })
        case "file.info": return Action(enabled: { doc != nil && !PSDialog.isOpen }, run: d { FileInfoDialog.present($0) })
        case "file.printOne": return Action(enabled: hasDoc, run: d { PSPrint.run($0, asking: false) })
        case "layer.quickExport": return Action(enabled: { doc.map { !session.exportableLayers($0).isEmpty } ?? false }, run: d { session.quickExportLayers($0) })
        case "layer.exportAs": return Action(enabled: { doc.map { !session.exportableLayers($0).isEmpty } ?? false }, run: d { session.sheet = .exportLayers(session.exportableLayers($0)) })
        case "file.save": return Action(enabled: hasDoc, run: d { session.save($0) })
        case "file.saveAs": return Action(enabled: hasDoc, run: d { session.saveAs($0) })
        case "file.saveCopyPSD": return Action(enabled: hasDoc, run: d { session.saveCopyAsPSD($0) })
        case "file.saveForWeb": return Action(enabled: hasDoc, run: d { SaveForWebDialog.present($0) })   // slices (Artboards/)
        case "file.exportAs": return Action(enabled: hasDoc) { _ in session.sheet = .exportAs }
        case "file.print": return Action(enabled: hasDoc, run: d { PSPrint.run($0) })
        // Edit
        case "edit.undo": return Action(enabled: { doc?.canUndo == true }, run: d { $0.undo() })
        case "edit.redo": return Action(enabled: { doc?.canRedo == true }, run: d { $0.redo() })
        case "edit.fade": return Action(enabled: { doc.map { FadeCommand.target($0) != nil } ?? false }, run: d { FadeCommand.present($0) })   // pixels & colour agent
        case "edit.toggleLastState": return Action(enabled: { doc.map { PSToggleLastState.canToggle($0) } ?? false }, run: d { PSToggleLastState.toggle($0) })
        case "edit.cut": return Action(enabled: { hasSelection() && canFill() }, run: d { PSClipboard.cut($0) })
        case "edit.copy": return Action(enabled: canFill, run: d { PSClipboard.copy($0, merged: false) })
        case "edit.copyMerged": return Action(enabled: hasDoc, run: d { PSClipboard.copy($0, merged: true) })
        case "edit.paste": return Action(enabled: hasDoc, run: d { PSClipboard.paste($0, inPlace: false) })
        case "edit.pasteInPlace": return Action(enabled: hasDoc, run: d { PSClipboard.paste($0, inPlace: true) })
        case "edit.pasteInto": return Action(enabled: { hasSelection() && PSClipboard.hasImage }, run: d { PSClipboard.pasteInto($0) })
        case "edit.search": return Action(enabled: { !PSDialog.isOpen }) { _ in CommandSearchDialog.present() }
        case "edit.fill", "edit.fillKey": return Action(enabled: canFill) { _ in SelectionUI.shared.sheet = .fill }
        case "edit.fillForeground": return Action(enabled: canFill, run: d { $0.fillSelection(session.foreground) })
        case "edit.fillBackground": return Action(enabled: canFill, run: d { $0.fillSelection(session.background) })
        case "edit.fillForegroundPreserve": return Action(enabled: canFill, run: d { $0.fillPreservingTransparency(session.foreground) })
        case "edit.fillBackgroundPreserve": return Action(enabled: canFill, run: d { $0.fillPreservingTransparency(session.background) })
        case "edit.freeTransform": return Action(enabled: hasLayer, run: d { $0.beginFreeTransform() })
        case "edit.transformAgain": return Action(enabled: { doc?.canTransformAgain == true }, run: d { $0.transformAgain() })
        case "edit.contentAwareScale": return Action(enabled: { doc?.editsWholePicture == true && ContentAwareScaleMode.canBegin(doc) }, run: d { ContentAwareScaleMode.begin($0) })   // content-aware agent
        case "edit.preferences": return Action { _ in PSPreferencesWindow.show() }
        case "edit.colorSettings": return Action { _ in ColorSettingsDialog.present() }
        case "edit.keyboardShortcuts": return Action { _ in PSShortcutsWindow.show() }
        case "edit.menus": return Action(enabled: { !PSDialog.isOpen }) { _ in PSShortcutsWindow.show(.menus) }              // Presets/
        case "edit.toolbar": return Action(enabled: { !PSDialog.isOpen }) { _ in ToolbarDialog.present() }
        case "edit.presetManager": return Action(enabled: { !PSDialog.isOpen }) { _ in PresetManagerDialog.present() }
        case "edit.exchangePresets": return Action(enabled: { !PSDialog.isOpen }) { _ in PresetExchangeDialog.present() }
        // Image
        case "image.levels": return adjustment(.levels)
        case "image.curves": return adjustment(.curves)
        case "image.hueSaturation": return adjustment(.hueSaturation)
        case "image.colorBalance": return adjustment(.colorBalance)
        case "image.blackWhite": return adjustment(.blackWhite)
        case "image.invert":
            return Action(enabled: { (doc?.targetsMask == true && hasLayer()) || doc?.canAdjust(.invert) == true }, run: d { x in
                if x.targetsMask, x.activeLayer?.mask != nil { x.invertMask() } else { x.addClippedAdjustment(.invert, kind: .invert) }
            })
        case "image.desaturate":
            var h = HueSaturation(); h.master.saturation = -100
            return Action(enabled: { doc?.canAdjust(.hueSaturation) == true }, run: d { $0.addClippedAdjustment(.hueSaturation(h), kind: .hueSaturation, name: "Desaturate") })
        case "image.autoTone": return Action(enabled: { doc?.canAdjust(.levels) == true }, run: d { $0.addAutoLevels(.tone) })
        case "image.autoContrast": return Action(enabled: { hasLayer() && doc?.editsWholePicture == true }, run: d { $0.addAutoLevels(.contrast) })
        case "image.autoColor": return Action(enabled: { hasLayer() && doc?.canvas.isRGB == true && doc?.editsWholePicture == true }, run: d { $0.addAutoLevels(.color) })
        case "image.imageSize": return Action(enabled: hasDoc) { _ in session.sheet = .imageSize }
        case "image.canvasSize": return Action(enabled: hasDoc) { _ in session.sheet = .canvasSize }
        case "image.recordMeasurements": return Action(enabled: { doc?.measurementSource != nil }, run: d { $0.recordMeasurements() })
        // Layer
        case "layer.newDialog": return Action(enabled: hasDoc, run: d { PSNewLayerDialog.present($0) })
        case "layer.new": return Action(enabled: hasDoc, run: d { $0.newPixelLayer() })
        case "layer.viaCopy": return Action(enabled: hasLayer, run: d { $0.layerViaCopy() })
        case "layer.viaCut": return Action(enabled: hasSelection, run: d { $0.layerViaCut() })
        case "layer.group": return Action(enabled: hasLayer, run: d { $0.groupSelected() })
        case "layer.ungroup": return Action(enabled: { doc?.canUngroupSelected == true }, run: d { $0.ungroupSelected() })
        case "layer.clip": return Action(enabled: { doc?.canToggleClipping == true }, run: d { $0.toggleClipping() })
        case "layer.forward": return Action(enabled: hasLayer, run: d { $0.arrangeSelected(.forward) })
        case "layer.backward": return Action(enabled: hasLayer, run: d { $0.arrangeSelected(.backward) })
        case "layer.front": return Action(enabled: hasLayer, run: d { $0.arrangeSelected(.front) })
        case "layer.back": return Action(enabled: hasLayer, run: d { $0.arrangeSelected(.back) })
        case "layer.merge": return Action(enabled: { doc?.mergePlan != nil }, run: d { $0.mergeDown() })
        case "layer.mergeVisible": return Action(enabled: hasDoc, run: d { $0.mergeVisible() })
        case "layer.stampVisible": return Action(enabled: hasDoc, run: d { $0.stampVisible() })
        case "layer.lock": return Action(enabled: { doc?.selectedLayers.contains { !$0.isBackground } == true }, run: d { $0.toggleLockAll() })
        case "layer.hide": return Action(enabled: { doc?.selectedLayers.isEmpty == false }, run: d { $0.toggleHideSelected() })
        case "layer.lockTransparency": return Action(enabled: { doc?.selectedLayers.contains { !$0.isBackground } == true }, run: d { $0.toggleLockTransparency() })
        case "layer.find": return LayerMenuCommands.action("layer.find", doc)
        case "layer.selectAll": return Action(enabled: hasDoc, run: d { $0.selectAllLayers() })
        case "layer.selectNext": return Action(enabled: hasDoc, run: d { $0.stepLayerSelection(up: true, add: false) })
        case "layer.selectPrevious": return Action(enabled: hasDoc, run: d { $0.stepLayerSelection(up: false, add: false) })
        case "layer.addNext": return Action(enabled: hasDoc, run: d { $0.stepLayerSelection(up: true, add: true) })
        case "layer.addPrevious": return Action(enabled: hasDoc, run: d { $0.stepLayerSelection(up: false, add: true) })
        case "layer.selectTop": return Action(enabled: hasDoc, run: d { $0.selectEndLayer(top: true) })
        case "layer.selectBottom": return Action(enabled: hasDoc, run: d { $0.selectEndLayer(top: false) })
        case "layer.blendNext", "layer.blendPrevious":
            let step = id == "layer.blendNext" ? 1 : -1
            return Action(enabled: { brushing() || doc?.blendableSelection.isEmpty == false }) { _ in
                if brushing() { PaintSettings.shared[mode: session.tool] = PaintSettings.shared[mode: session.tool].stepAvailable(step, for: session.tool) } else { doc?.cycleBlend(by: step) }
            }
        case "layer.blendExtra":
            return Action(enabled: brushing) { c in PaintSettings.shared[mode: session.tool] = c == PSKeyCombo("shift+opt+r") ? .clear : .behind }
        // Masks
        case "mask.target": return Action(enabled: { doc?.activeLayer?.mask != nil }, run: d { $0.targetLayerMask() })
        case "mask.targetComposite": return Action(enabled: hasDoc, run: d { $0.targetComposite() })
        case "channel.select", "channel.load":
            func row(_ c: PSKeyCombo?) -> ChannelRow? {
                guard case .char(let s)? = c?.key, let n = Int(s) else { return nil }
                return doc?.channel(key: n)
            }
            return Action(enabled: hasDoc) { c in
                guard let doc, let r = row(c) else { NSSound.beep(); return }
                if id == "channel.select" { doc.clickChannel(r) } else { doc.loadChannel(r) }
            }
        // Select
        case "select.all": return Action(enabled: hasDoc, run: d { $0.selectAll() })
        case "select.deselect": return Action(enabled: hasSelection, run: d { $0.deselect() })
        case "select.reselect": return Action(enabled: { doc?.previousSelection != nil }, run: d { $0.reselect() })
        case "select.inverse": return Action(enabled: hasSelection, run: d { $0.inverseSelection() })
        case "select.selectAndMask": return Action(enabled: { doc != nil && !SelectAndMask.isOpen }) { _ in SelectAndMask.open(doc) }
        case "select.feather": return Action(enabled: hasSelection) { _ in session.sheet = .modifySelection("feather") }
        // Filter
        case "filter.cameraRaw": return Action(enabled: { doc?.editsWholePicture == true && CameraRawWindow.canOpen(session.active) }) { _ in CameraRawWindow.openForActiveLayer(in: session.active) }
        case "filter.adaptiveWideAngle": return Action(enabled: { WideAngleWorkspace.canOpen(doc) }) { _ in WideAngleWorkspace.open(in: doc) }
        case "filter.liquify": return Action(enabled: { LiquifyWorkspace.canOpen(doc) }) { _ in LiquifyWorkspace.open(in: doc) }
        case "filter.lensCorrection":
            return Action(enabled: { doc?.canRunFilter(.lensCorrection) == true && SmartFilterDialog.current == nil && LiquifyWorkspace.current == nil && !VanishingWorkspace.isOpen && !WideAngleWorkspace.isOpen && !NeuralWorkspace.isOpen }) { _ in
                SmartFilterDialog.open(.lensCorrection, in: doc)
            }
        case "filter.vanishingPoint": return Action(enabled: { doc?.editsWholePicture == true && VanishingWorkspace.canOpen(doc) }) { _ in VanishingWorkspace.open(in: doc) }
        case "filter.last":
            return Action(enabled: { SmartFilterUI.shared.last.map { doc?.canRunFilter($0.kind) == true } == true && SmartFilterDialog.current == nil },
                          run: d { $0.applyLastFilter() })
        // View
        case "view.zoomIn": return Action(enabled: hasDoc, run: d { $0.zoomStep(1) })
        case "view.zoomOut": return Action(enabled: hasDoc, run: d { $0.zoomStep(-1) })
        case "view.fit": return Action(enabled: hasDoc, run: d { $0.fitOnScreen() })
        case "view.actualPixels": return Action(enabled: hasDoc, run: d { $0.actualPixels() })
        case "view.proofColors": return Action { _ in PSViewOptions.shared.proofColors.toggle() }
        case "view.gamutWarning": return Action { _ in PSViewOptions.shared.gamutWarning.toggle() }
        case "view.rulers": return Action { _ in PSViewOptions.shared.rulers.toggle() }
        case "view.extras": return Action { _ in PSViewOptions.shared.extras.toggle() }
        case "view.grid": return Action { _ in PSViewOptions.shared.grid.toggle(); PSViewOptions.shared.extras = true }
        case "view.guides": return Action { _ in PSViewOptions.shared.guides.toggle(); PSViewOptions.shared.extras = true }
        case "view.snap": return Action { _ in PSViewOptions.shared.snap.toggle() }
        case "view.lockGuides": return Action { _ in PSViewOptions.shared.lockGuides.toggle() }
        // Panels and screen
        case "panels.hideAll": return Action { _ in ws.toggleChrome(.allHidden) }
        case "panels.hideKeepTools": return Action { _ in ws.toggleChrome(.docksHidden) }
        case "panels.brushSettings": return Action { _ in ws.toggle(PanelID.brushSettings) }
        case "panels.color": return Action { _ in ws.toggle(PanelID.colorPicker) }
        case "panels.layers": return Action { _ in ws.toggle(PanelID.layers) }
        case "panels.info": return Action { _ in ws.toggle(PanelID.info) }                // info agent
        case "panels.actions": return Action { _ in ws.toggle(PanelID.actions) }          // actions agent
        case "tool.screenMode": return Action { c in PSScreenMode.cycle(forward: c?.shift != true) }
        // Painting
        case "paint.previousPreset": return Action { _ in PSBrushPresets.step(-1) }
        case "paint.nextPreset": return Action { _ in PSBrushPresets.step(1) }
        default: return PSMenuActions.action(id)                              // the commands without a key of their own
        }
    }

    private static func adjustment(_ k: Adjustment.Kind) -> Action {
        Action(enabled: { doc?.canAdjust(k) == true }) { _ in doc?.addClippedAdjustment(k.defaultAdjustment, kind: k) }
    }
}

// MARK: - Menus

extension View {
    /// The first key of `id` as this menu item's shortcut (display; PSKeys runs the keys). Not there
    /// when Edit ▸ Menus… hides the command.
    func psKey(_ id: String) -> some View { psShortcut(id).hiddenByMenus(id) }

    fileprivate func psShortcut(_ id: String) -> some View { keyboardShortcut(PSKeySettings.shared.map.keys(id).first?.keyboardShortcut) }

    /// For a menu item with a title of its own that changes: the command's key and enabled state.
    func psCommand(_ id: String) -> some View {
        psKey(id).disabled(!PSShortcutActions.isEnabled(id))
    }
}

extension PSKeyCombo {
    var keyboardShortcut: KeyboardShortcut? {
        let k: KeyEquivalent
        switch key {
        case .char(let c): guard let ch = c.first else { return nil }; k = KeyEquivalent(ch)
        case .function(let n):
            let codes = [NSF1FunctionKey, NSF2FunctionKey, NSF3FunctionKey, NSF4FunctionKey, NSF5FunctionKey, NSF6FunctionKey,
                         NSF7FunctionKey, NSF8FunctionKey, NSF9FunctionKey, NSF10FunctionKey, NSF11FunctionKey, NSF12FunctionKey]
            guard n >= 1, n <= codes.count, let u = UnicodeScalar(codes[n - 1]) else { return nil }
            k = KeyEquivalent(Character(u))
        case .tab: k = .tab
        case .space: k = .space
        case .delete: k = .delete
        case .escape: k = .escape
        case .enter: k = .return
        case .left: k = .leftArrow
        case .right: k = .rightArrow
        case .up: k = .upArrow
        case .down: k = .downArrow
        }
        var m: EventModifiers = []
        if command { m.insert(.command) }
        if shift { m.insert(.shift) }
        if option { m.insert(.option) }
        if control { m.insert(.control) }
        return KeyboardShortcut(k, modifiers: m)
    }
}

/// Several commands in a row, each as a `PSMenuItem`.
struct PSMenuItems: View {
    let ids: [String]
    init(_ ids: [String]) { self.ids = ids }
    var body: some View { ForEach(ids, id: \.self) { PSMenuItem(id: $0) } }
}

/// A menu item for a command: its title (or `title`), its action, enabled state and keys.
struct PSMenuItem: View {
    let id: String
    var title: String?
    var help: String?
    @Environment(\.isMenuBar) private var isMenuBar

    var body: some View {
        let x = PSShortcutTable.entry(id), name = title ?? PSCommandTable.command(id)?.title ?? x?.title ?? id
        if !isMenuBar || !MenuSettings.shared.hides(id) {
            Button { PSShortcutActions.perform(id) } label: { if isMenuBar { MenuLabel(id, name) } else { Text(name) } }
                .psShortcut(id).disabled(!PSShortcutActions.isEnabled(id))
                .help(help ?? (x?.status == .notApplicable ? x?.note ?? "" : ""))
        }
    }
}
