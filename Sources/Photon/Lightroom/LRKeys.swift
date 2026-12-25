import AppKit
import PhotonCore

/// Lightroom mode's keyboard: every key of `LRShortcuts` (docs/shortcuts.md, Lightroom Classic on a
/// Mac), ⌘ keys included, handled here before the menus see them so they work the same from the
/// keyboard, from posted events and with any window in front. Photoshop mode never gets here
/// (`PSKeys` has its keys), and these never reach it.
@MainActor enum LRKeys {
    static func handle(_ e: NSEvent, down: Bool, model: LibraryModel) -> Bool {
        let f = e.modifierFlags
        let mods = f.intersection([.command, .option, .control])
        let ws = WorkspaceController.shared

        // ⌘/'s help goes away with the next key
        if down, model.showShortcutsHelp, !(e.keyCode == LRKeyCode.slash && mods == .command) {
            model.showShortcutsHelp = false
            if e.keyCode == LRKeyCode.escape { return true }
        }
        // a slideshow playing has the keyboard; its module has no zoom of a photo, nor have Map and Print
        if SlideshowSession.shared.isPlaying { return SlideshowSession.shared.key(e, down: down) }
        // the web gallery's own keys, once it's been clicked: arrows, Return, Tab, Space and Esc
        if model.module == .web, mods.isEmpty, WebSession.shared.preview.hasKeyboard,
           [LRKeyCode.space, LRKeyCode.escape, LRKeyCode.returnKey, LRKeyCode.tab, LRKeyCode.left, LRKeyCode.right, LRKeyCode.up, LRKeyCode.down].contains(e.keyCode) { return false }
        if [.map, .book, .slideshow, .print, .web].contains(model.module), e.keyCode == LRKeyCode.space, mods.isEmpty { return true }
        // Space on a clip in the Loupe: plays and pauses it
        if e.keyCode == LRKeyCode.space, mods.isEmpty, model.module == .library, model.viewLayout == .single, model.isOnVideo {
            if down, !e.isARepeat { VideoSession.shared.toggle() }
            return true
        }
        // Space: held, drags pan; tapped, toggles the zoom
        if e.keyCode == LRKeyCode.space, mods.isEmpty {
            if down {
                if !e.isARepeat, !model.spaceHand {
                    model.spaceHand = true
                    model.spaceDragged = false
                    NSCursor.openHand.set()
                }
            } else if model.spaceHand {
                model.spaceHand = false
                NSCursor.arrow.set()
                if !model.spaceDragged { model.lrToggleZoom() }
            }
            return true
        }
        guard down else { return false }

        // ↑ / ↓ with the pointer over a Develop slider move that slider (Lightroom)
        if HoveredSlider.handle(e) { return true }

        // what the tool or view in use does with Return, Esc and Delete comes first
        if mods.isEmpty, let handled = toolKey(e, model: model) { return handled }

        let key = LRKey(e.keyCode, command: f.contains(.command), option: f.contains(.option),
                        shift: f.contains(.shift), control: f.contains(.control))
        guard let b = LRShortcuts.binding(for: key, active: scopes(model)) else { return false }
        if e.isARepeat && !b.action.repeats { return true }
        perform(b.action, e, model: model, ws: ws)
        return true
    }

    /// The scopes that apply now (see `LRScope`).
    static func scopes(_ model: LibraryModel) -> Set<LRScope> {
        var s: Set<LRScope> = []
        if model.toolHasBrush, model.viewLayout == .single { s.insert(.brush) }
        if model.mode == .crop { s.insert(.crop) }
        if model.tool == .remove, model.module == .develop, model.viewLayout == .single { s.insert(.remove) }
        if model.selectedLayer != nil, model.module != .library { s.insert(.masking) }
        if model.viewLayout == .grid { s.insert(.grid) }
        if model.module == .library { s.insert(.library) }
        if model.module == .map { s.insert(.map) }
        if model.module == .slideshow { s.insert(.slideshow) }
        if model.module == .print { s.insert(.print) }
        if model.module == .web { s.insert(.web) }
        if model.module == .book { s.insert(.book) }
        return s
    }

    /// Return, Esc and Delete where the view or tool has its own use for them; nil = not here.
    private static func toolKey(_ e: NSEvent, model: LibraryModel) -> Bool? {
        switch e.keyCode {
        case LRKeyCode.returnKey, LRKeyCode.keypadEnter:
            if [.map, .book, .slideshow, .print, .web].contains(model.module) { return nil }
            if model.viewLayout == .grid { model.goToLoupe(); return true }
            if model.mode != .normal { model.mode = .normal; return true }
            return nil
        case LRKeyCode.escape:
            if model.module == .map, MapSession.shared.escape() { return true }
            if model.module == .book, BookSession.shared.cell != nil { BookSession.shared.cell = nil; return true }
            if model.module == .print, PrintSession.shared.cell != nil { PrintSession.shared.cell = nil; return true }
            if model.fullPreview { model.fullPreview = false; return true }
            if model.painter.isActive(model) { model.painter.isOn = false; return true }
            if model.pendingPick != nil { model.pendingPick = nil; return true }
            if model.targeted != nil { model.targeted = nil; return true }
            if model.clippingPreview != nil { model.clippingPreview = nil; return true }
            if model.viewLayout != .single && model.viewLayout != .grid { model.viewLayout = .single; return true }
            if model.mode != .normal { model.mode = .normal; model.selectedGuide = nil; return true }
            if model.showOriginal { model.showOriginal = false; return true }
            if model.tool == .rotateView, model.viewRotation != 0 { model.resetViewRotation(); return true }
            if model.zoom != nil { model.fitOnScreen(); return true }
            if model.focusedSlider != nil { model.focusedSlider = nil; return true }
            return nil
        case LRKeyCode.delete, LRKeyCode.forwardDelete:
            // (in Map the key is the location's, in Print and Book the cells': it never takes a photo out of the library)
            if model.module == .map { MapSession.shared.remove(model); return true }
            if model.module == .book { BookSession.shared.removePhoto(); return true }
            if model.module == .print { PrintSession.shared.removeCell(); return true }
            if model.mode == .guides, let i = model.selectedGuide, i < model.edit.guides.count {
                model.change { $0.guides.remove(at: i); model.straightenWithGuides(&$0) }
                model.selectedGuide = nil
                return true
            }
            if model.selectedLayer != nil, model.module == .develop { model.deleteSelectedLayer(); return true }
            return nil
        default:
            return nil
        }
    }

    static func perform(_ a: LRAction, _ e: NSEvent, model m: LibraryModel, ws: WorkspaceController) {
        switch a {
        // views and panels
        case .gridView: m.goToGrid()
        case .loupeView: m.goToLoupe()
        case .compareView: m.goToCompare()
        case .surveyView: m.goToSurvey()
        case .peopleView: m.goToPeople()
        case .develop, .developModule: m.goToDevelop()
        case .libraryModule: m.goToLibrary()
        case .mapModule: m.goToMap()
        case .mapHybrid: MapSession.shared.style = .hybrid
        case .mapRoad: MapSession.shared.style = .roadMap
        case .mapSatellite: MapSession.shared.style = .satellite
        case .mapLight: MapSession.shared.style = .light
        case .mapDark: MapSession.shared.style = .dark
        case .mapNextStyle: MapSession.shared.cycleStyle()
        case .mapZoomIn: MapSession.shared.zoom(to: MapSession.shared.zoom + 1)
        case .mapZoomOut: MapSession.shared.zoom(to: MapSession.shared.zoom - 1)
        case .mapLock: MapSession.shared.locked.toggle()
        case .mapFilterBar: MapSession.shared.showsFilter.toggle()
        case .mapInfo: MapSession.shared.showsInfo.toggle()
        case .mapSavedLocations: MapSession.shared.showsSaved.toggle()
        case .mapSearch: MapSession.shared.find()
        case .mapNextTrack: MapSession.shared.turnTrack(1)
        case .mapPreviousTrack: MapSession.shared.turnTrack(-1)
        case .mapDelete: MapSession.shared.remove(m)
        case .slideshowModule: m.goToSlideshow()
        case .printModule, .printPhotos: m.goToPrint()
        case .print: PrintSession.shared.print(m)
        case .printOne: PrintSession.shared.print(m, dialog: false)
        case .pageSetup: PrintSession.shared.pageSetup()
        case .printGuides: PrintSession.shared.guides.toggle()
        case .printRulers: PrintSession.shared.rulers.toggle()
        case .printBleed: PrintSession.shared.bleed.toggle()
        case .printMargins: PrintSession.shared.margins.toggle()
        case .printCells: PrintSession.shared.imageCells.toggle()
        case .printDimensions: PrintSession.shared.dimensions.toggle()
        case .firstPage: PrintSession.shared.turn(to: 0, m)
        case .previousPage: PrintSession.shared.turn(to: PrintSession.shared.page - 1, m)
        case .nextPage: PrintSession.shared.turn(to: PrintSession.shared.page + 1, m)
        case .lastPage: PrintSession.shared.turn(to: .max, m)
        case .webModule: m.goToWeb()
        case .bookModule: m.goToBook()
        case .bookSave: BookSession.shared.askName(m)
        case .bookMulti: BookSession.shared.looks = .multi
        case .bookSpread: BookSession.shared.looks = .spread
        case .bookSingle: BookSession.shared.looks = .single
        case .bookGuides: BookSession.shared.guides.toggle()
        case .bookAddPage: BookSession.shared.addPage()
        case .bookAddBlank: BookSession.shared.addPage(.blank)
        case .bookRemovePage: BookSession.shared.removePage()
        case .bookFirst: BookSession.shared.turn(to: 0)
        case .bookPrevious: BookSession.shared.turn(by: -1)
        case .bookNext: BookSession.shared.turn(by: 1)
        case .bookLast: BookSession.shared.turn(to: .max)
        case .webReload: WebSession.shared.reloads += 1
        case .webBrowser: WebSession.shared.openInBrowser(m)
        case .webExport: WebSession.shared.export(m)
        case .impromptuSlideshow, .slideshowPlay: SlideshowSession.shared.play(m)
        case .slideshowPreview: SlideshowSession.shared.preview(m)
        case .slideshowPDF: SlideshowSession.shared.export(.pdf, m)
        case .slideshowJPEG: SlideshowSession.shared.export(.jpegs, m)
        case .slideshowVideo: SlideshowSession.shared.export(.video, m)
        case .slideshowGuides: SlideshowSession.shared.showGuides.toggle()
        case .toggleSidePanels: ws.toggleChrome(.docksHidden)
        case .toggleAllPanels: ws.toggleChrome(.allHidden)
        case .toggleTopPanel: m.toggleTopPanel()
        case .toggleFilmstrip: ws.update(animated: false) { $0.filmstripVisible.toggle() }
        case .toggleLeftPanel: ws.toggleDock(.left)
        case .toggleRightPanel: ws.toggleDock(.right)
        case .toggleToolbar: ws.update(animated: false) { $0.optionsBarVisible.toggle() }
        case .lightsOut: m.lightsOut = m.lightsOut.cycled
        case .fullScreenPreview: m.fullPreview.toggle()
        case .cycleScreenMode: m.cycleScreenMode()
        case .cycleInfoOverlay: m.cycleInfoOverlay()
        case .toggleInfoOverlay: m.toggleInfoOverlay()
        case .shortcutsHelp: m.showShortcutsHelp.toggle()
        // zoom and navigation
        case .toggleZoom, .spaceZoom: m.lrToggleZoom()
        case .zoomIn: m.lrZoom(1)
        case .zoomOut: m.lrZoom(-1)
        case .previousPhoto: m.lrStep(-1)
        case .nextPhoto: m.lrStep(1)
        case .firstPhoto: m.selectEnd(last: false)
        case .lastPhoto: m.selectEnd(last: true)
        // rating, flags, labels, Quick Collection
        case .libraryKey: _ = LibraryKeys.handle(e, model: m)
        case .quickCollection:
            if !m.collections.toggleInTarget(model: m) { m.applyLibrary(.toggleQuickCollection, advance: e.modifierFlags.contains(.capsLock)) }
        case .showQuickCollection: m.toggleShowQuickCollection()
        case .saveQuickCollection: m.collections.dialog = .saveQuick
        case .clearQuickCollection: m.collections.clearQuickCollection(model: m)
        case .quickCollectionTarget: m.collections.toggleTarget(nil, model: m)
        case .newCollection: m.collections.dialog = .collection(parent: nil)
        // selection and library
        case .selectAll: m.selection = Set(m.visibleItems.map(\.id))
        case .selectNone: m.selection = []
        case .virtualCopy: m.createVirtualCopy()
        case .groupStack: m.stack(.group)
        case .unstack: m.stack(.unstack)
        case .toggleStack: m.stack(.toggle)
        case .stackTop: m.stack(.moveToTop)
        case .stackUp: m.stack(.moveUp)
        case .stackDown: m.stack(.moveDown)
        case .showInFinder: m.showInFinder()
        case .saveMetadata: m.saveMetadataToFile()
        case .enhance: m.openEnhance()
        case .find:
            if m.viewLayout == .grid { m.gridFilterBar = true } else if !ws.layout.filmstripVisible { ws.update(animated: false) { $0.filmstripVisible = true } }
            m.catalog.focusSearch += 1
        case .filterBar: m.gridFilterBar.toggle()
        case .toggleFilters: m.toggleFilters()
        case .addKeywords: if !m.libraryTargets.isEmpty { m.keywordSheet = .add }
        case .editKeywords: if m.current != nil { m.keywordSheet = .edit }
        case .keywordFromSet: if let n = LRKeyCode.digits.firstIndex(of: e.keyCode) ?? LRKeyCode.keypadDigits.firstIndex(of: e.keyCode) { m.keywords.sets.toggle(n, model: m) }
        case .nextKeywordSet: m.keywords.sets.cycle(back: false, model: m)
        case .previousKeywordSet: m.keywords.sets.cycle(back: true, model: m)
        case .toggleKeywordShortcut: m.keywords.sets.toggleShortcut(model: m)
        case .setKeywordShortcut: m.keywords.sets.dialog = .shortcut
        case .enablePainting: m.painter.toggle(m)
        case .rotateLeft: m.rotate(clockwise: false)
        case .rotateRight: m.rotate(clockwise: true)
        case .importPhotos: m.importPhotos()
        case .triggerCapture: TetherController.shared.trigger()
        case .toggleTetherBar: if TetherController.shared.isOn { TetherController.shared.barHidden.toggle() }
        case .newShot: if TetherController.shared.options.segmentByShots { TetherController.shared.newShot() }
        case .removePhoto: if !m.collections.removeSelectedFromActive(model: m) { m.confirmRemovePhotos() }
        // develop
        case .beforeAfter: m.toggleBefore()
        case .copyAfterToBefore: m.copyAfterToBefore()
        case .copyBeforeToAfter: m.copyBeforeToAfter()
        case .swapBeforeAfter: m.swapBeforeAndAfter()
        case .beforeAfterLeftRight: m.beforeAfter(split: false, leftRight: true)
        case .beforeAfterTopBottom: m.beforeAfter(split: false, leftRight: false)
        case .beforeAfterSplit: m.beforeAfter(split: true, leftRight: true)
        case .clipping: m.showClipping.toggle()
        case .nextSlider: m.focusSlider(1)
        case .previousSlider: m.focusSlider(-1)
        case .sliderUp: m.nudgeSlider(up: true, large: false)
        case .sliderDown: m.nudgeSlider(up: false, large: false)
        case .sliderUpLarge: m.nudgeSlider(up: true, large: true)
        case .sliderDownLarge: m.nudgeSlider(up: false, large: true)
        case .blackAndWhite: m.toggleBlackAndWhite()
        case .whiteBalanceSelector: m.whiteBalanceSelector()
        case .targetToneCurve: m.toggleTargeted(.toneCurve)
        case .targetHue: m.toggleTargeted(.hue)
        case .targetSaturation: m.toggleTargeted(.saturation)
        case .targetLuminance: m.toggleTargeted(.luminance)
        case .targetBWMix: m.toggleTargeted(.bwMix)
        case .targetOff: m.targeted = nil
        case .autoTone: m.autoTone()
        case .autoWhiteBalance: m.autoWhiteBalance()
        case .resetAll: m.resetAll()
        case .cropOverlay: m.toggleCropOverlay()
        case .cropLockAspect: m.toggleCropLock()
        case .cropSwapOrientation: m.swapCropOrientation()
        case .cropAutoStraighten: m.autoStraighten()
        case .cropCycleGuide: m.cycleCropGuide()
        case .cropCycleGuideOrientation: m.cycleCropGuideOrientation()
        case .guidedUpright: m.goToDevelop(); m.mode = m.mode == .guides ? .normal : .guides
        case .removeTool: m.toggleTool(.remove)
        case .visualizeSpots: m.toggleVisualizeSpots()
        case .togglePins: m.showPins.toggle()
        case .maskingPanel: m.toggleMaskingPanel()
        case .brushMask: m.toggleTool(.brush)
        case .linearMask: m.toggleTool(.gradient)
        case .radialMask: m.toggleTool(.radial)
        case .rangeMask: m.addRangeMask()
        case .maskOverlay: m.toggleMaskOverlay()
        case .maskOverlayColor: m.cycleMaskOverlayColor()
        case .brushSmaller: m.brushSize = max(2, m.brushSize / 1.2)
        case .brushLarger: m.brushSize = min(1500, m.brushSize * 1.2)
        case .featherSmaller: m.changeFeather(by: -10)
        case .featherLarger: m.changeFeather(by: 10)
        case .newSnapshot: if m.module == .library { m.collections.dialog = .collection(parent: nil) } else if m.source != nil { m.newSnapshot() }
        case .newPreset: if m.source != nil { m.presetSheet = true }
        case .copySettings: if m.current != nil { m.copySettings(); m.catalog.showToast("Settings copied") }
        case .copySettingsDialog: if m.current != nil { m.settingsSheet = .copy }
        case .pasteSettings: m.pasteSettings()
        case .pasteFromPrevious: m.pasteFromPrevious()
        case .syncSettingsDialog:
            if m.selection.subtracting([m.currentID].compactMap { $0 }).isEmpty { NSSound.beep(); m.catalog.showToast("Select the photos to sync to") }
            else { m.settingsSheet = .sync }
        case .syncSettings: m.syncToSelected()
        case .autoSync: m.toggleAutoSync()
        case .undo: m.undoLast()
        case .redo: m.redoLast()
        // export and other apps
        case .export: if !m.items.isEmpty { m.exportSheet = true }
        case .exportWithPrevious: m.exportWithPrevious()
        case .editInPhotoshop: m.editInPrimary()
        case .editInOtherApp: m.editInAdditional()
        case .photoMergeHDR: PhotoMergeController.shared.open(.hdr, model: m)
        case .photoMergeHDRHeadless: PhotoMergeController.shared.headless(.hdr, model: m)
        case .photoMergePano: PhotoMergeController.shared.open(.pano, model: m)
        case .photoMergePanoHeadless: PhotoMergeController.shared.headless(.pano, model: m)
        }
    }
}
