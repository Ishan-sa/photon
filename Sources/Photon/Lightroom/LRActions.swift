import AppKit
import PhotonCore
import SwiftUI

/// Automated runs (the harness) never open Finder, file panels or other apps: they print instead.
enum LRSystem {
    static let harness = CommandLine.arguments.contains("--harness")
}

/// What each Lightroom-mode key does (the keys themselves are `LRShortcuts`, dispatched by `LRKeys`).
@MainActor
extension LibraryModel {
    private var ws: WorkspaceController { .shared }

    // MARK: Modules and views

    /// G: Library's grid of the photos the filter shows.
    func goToGrid() {
        if mode != .normal { mode = .normal }
        module = .library
        showOriginal = false
        viewLayout = .grid
    }

    /// E (and Return or a double-click in the grid): the current photo large, in Library.
    func goToLoupe() {
        module = .library
        viewLayout = .single
    }

    /// C: Compare (needs two photos).
    func goToCompare() {
        guard items.count > 1 else { NSSound.beep(); return }
        if mode != .normal { mode = .normal }
        module = .library
        viewLayout = .compare
    }

    /// N: Survey of the selected photos.
    func goToSurvey() {
        if mode != .normal { mode = .normal }
        module = .library
        viewLayout = .survey
    }

    /// D, ⌥⌘2: Develop on the current photo.
    func goToDevelop() {
        module = .develop
        if [.grid, .compare, .survey].contains(viewLayout) { viewLayout = .single }
    }

    /// ⌥⌘1: Library, in the grid unless a Library view is already up.
    func goToLibrary() {
        if module == .library { return }
        if viewLayout == .single || viewLayout == .beforeAfter || viewLayout == .reference { goToGrid() } else { module = .library }
    }

    /// F5: the top panel (the toolbar with the Lightroom/Photoshop picker).
    func toggleTopPanel() {
        topPanelHidden.toggle()
        (WorkspaceController.mainWindow ?? NSApp.keyWindow)?.toolbar?.isVisible = !topPanelHidden
    }

    /// ⇧F: normal → full screen → full screen with the panels hidden → normal.
    func cycleScreenMode() {
        screenMode = screenMode.cycled
        let window = WorkspaceController.mainWindow ?? NSApp.keyWindow
        let isFull = window?.styleMask.contains(.fullScreen) ?? false
        switch screenMode {
        case .normal:
            if ws.chrome != .normal { ws.toggleChrome(ws.chrome) }
            if isFull, !LRSystem.harness { window?.toggleFullScreen(nil) }
        case .fullScreen:
            if !isFull, !LRSystem.harness { window?.toggleFullScreen(nil) }
        case .fullScreenHidePanels:
            if ws.chrome != .allHidden { ws.toggleChrome(.allHidden) }
        }
        catalog.showToast(["Normal Screen Mode", "Full Screen", "Full Screen and Hide Panels"][screenMode.rawValue])
    }

    /// I: Info 1 → Info 2 → off.
    func cycleInfoOverlay() {
        infoOverlay = infoOverlay.cycled
        if infoOverlay != .off { lastInfoOverlay = infoOverlay }
    }

    /// ⌘I: the last info overlay on or off.
    func toggleInfoOverlay() { infoOverlay = infoOverlay == .off ? lastInfoOverlay : .off }

    /// The current photo's EXIF, read once.
    func photoInfo(_ item: PhotoItem) -> PhotoInfo {
        if let i = infoCache[item.id] { return i }
        var i = PhotoInfo.read(item.master)
        i.fileName = item.fileNameWithPartner
        if let c = item.copyLabel { i.fileName += " (\(c))" }
        infoCache[item.id] = i
        return i
    }

    /// Lightroom's Metadata ▸ Sidecar Files: the JPEG partner's and the sidecars' extensions ("JPG, xmp").
    /// The folder is listed at most every two seconds: the Metadata panel asks on every update,
    /// and listing a folder of thousands of photos takes milliseconds.
    func sidecarFiles(_ item: PhotoItem) -> [String] {
        let dir = item.master.deletingLastPathComponent().path
        let listing: PhotoImporter.FolderListing
        // kept until something in the folder changes (the folder watcher lets it go)
        if let m = folderListingMemo, m.path == dir {
            listing = m.listing
        } else {
            listing = PhotoImporter.FolderListing((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [])
            folderListingMemo = (dir, Date(), listing)
        }
        return [item.companion?.pathExtension.uppercased()].compactMap { $0 }
            + PhotoImporter.sidecars(of: item.master, in: listing).map(\.pathExtension)
    }

    // MARK: Zoom and navigation

    /// Z: fit ↔ 1:1 (from the grid, the photo in Loupe).
    func lrToggleZoom() {
        if viewLayout == .grid { goToLoupe(); return }
        toggleFit()
    }

    func lrZoom(_ d: Int) {
        if viewLayout == .grid { gridCellSize = min(400, max(80, gridCellSize + Double(d) * 40)); return }
        guard source != nil else { return }
        zoomStep(d)
    }

    func lrStep(_ d: Int) {
        if viewLayout == .compare {
            compareID = CompareCycle.step(compareID, by: d, items: items.map(\.id), selection: selection, select: currentID)
        } else {
            step(d)
        }
    }

    /// Home / End.
    func selectEnd(last: Bool) {
        let shown = visibleItems
        guard let target = last ? shown.last : shown.first else { return }
        select(target.id)
    }

    // MARK: Quick Collection, stacks, keywords

    /// ⌘B: the Quick Collection, or back to every photo.
    func toggleShowQuickCollection() {
        catalog.showingQuickCollection.toggle()
        keepCurrentVisible()
        catalog.showToast(catalog.showingQuickCollection ? "Quick Collection (\(quickCount))" : "All Photographs")
    }

    /// The selected photos the filter shows (or the current one), as ⌘G and the like act on.
    private var stackTargets: [PhotoItem] {
        let sel = items.filter { selection.contains($0.id) }
        return sel.isEmpty ? [current].compactMap { $0 } : sel
    }

    /// ⌘G: the selected photos become one collapsed stack, the current photo on top.
    func groupIntoStack() {
        let targets = stackTargets
        guard targets.count > 1 else { NSSound.beep(); catalog.showToast("Select two or more photos to stack"); return }
        let id = UUID().uuidString
        let top = targets.contains(where: { $0.id == currentID }) ? currentID : targets.first?.id
        let list = targets.map { item -> (PhotoItem, LibraryMetadata) in
            var m = metadata(item.id)
            m.stack = PhotoStack(id: id, top: item.id == top, collapsed: true)
            return (item, m)
        }
        if let f = changeMarks(list, name: "Group into Stack") { alert = f }
        if let top { select(top) }
        keepCurrentVisible()
        catalog.showToast("Grouped \(targets.count) photos into a stack")
    }

    /// ⇧⌘G: the stacks of the selected photos come apart.
    func unstack() {
        let ids = Set(stackTargets.compactMap { metadata($0.id).stack?.id })
        guard !ids.isEmpty else { NSSound.beep(); return }
        let list = items.compactMap { item -> (PhotoItem, LibraryMetadata)? in
            guard let s = metadata(item.id).stack, ids.contains(s.id) else { return nil }
            var m = metadata(item.id)
            m.stack = nil
            return (item, m)
        }
        if let f = changeMarks(list, name: "Unstack") { alert = f }
        catalog.showToast("Unstacked \(list.count) photos")
    }

    /// S: the current photo's stack folds to its top photo, or opens.
    func toggleStackCollapsed() {
        guard let cur = current, let s = metadata(cur.id).stack else { NSSound.beep(); return }
        let members = items.filter { metadata($0.id).stack?.id == s.id }
        guard members.count > 1 else { NSSound.beep(); return }
        let collapse = !s.collapsed
        let list = members.map { item -> (PhotoItem, LibraryMetadata) in
            var m = metadata(item.id)
            m.stack?.collapsed = collapse
            return (item, m)
        }
        if let f = catalog.set(list) { alert = f }
        if collapse, let top = members.first(where: { metadata($0.id).stack?.top == true }) ?? members.first { select(top.id) }
        keepCurrentVisible()
        catalog.showToast(collapse ? "Stack collapsed" : "Stack expanded (\(members.count) photos)")
    }

    // MARK: Library commands

    /// ⌘R: the selected photos in Finder.
    func showInFinder() {
        let urls = stackTargets.map(\.master)
        guard !urls.isEmpty else { return }
        if LRSystem.harness { print("show in finder:", urls.map(\.lastPathComponent)); return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    /// ⇧⌘I: Lightroom's Import window, on the last source used (Lightroom/ImportSheet.swift):
    /// pick the photos, then Add them where they are or Copy them to a folder.
    func importPhotos(from source: ImportSession.Source? = nil) {
        if importSession != nil { return }
        let s = ImportSession()
        if let source { s.setSource(source) } else if let recent = s.availableRecents.first { s.setSource(.folder(recent)) }
        importSession = s
    }

    /// Delete: Lightroom's Remove Photo. Asks: move the files to the Trash, or only remove them
    /// from this view (they're back next time the folder opens). Nothing is ever deleted outright.
    func confirmRemovePhotos() {
        let targets = stackTargets
        guard !targets.isEmpty else { return }
        if targets.allSatisfy(\.isVirtualCopy), targets.count == 1, !LRSystem.harness { confirmRemoveVirtualCopy(targets[0].id); return }
        let photos = targets.filter { !$0.isVirtualCopy }
        let copies = targets.filter(\.isVirtualCopy)
        let a = NSAlert()
        let what = photos.count == 1 ? "“\(photos[0].master.lastPathComponent)”" : "\(photos.count) photos"
        a.messageText = photos.isEmpty ? "Remove \(copies.count) virtual copies?" : "Move \(what) to the Trash, or remove from this view?"
        a.informativeText = photos.isEmpty
            ? "Their edits and snapshots go to the Trash. The photos aren't touched."
            : "Move to Trash puts the files, their edits and virtual copies in the Trash (you can put them back from there). Remove from View only hides them until the folder is opened again."
        if !photos.isEmpty { a.addButton(withTitle: "Move to Trash") }
        a.addButton(withTitle: photos.isEmpty ? "Remove" : "Remove from View")
        a.addButton(withTitle: "Cancel")
        a.buttons.first?.hasDestructiveAction = true
        func run(_ r: NSApplication.ModalResponse) {
            if photos.isEmpty {
                if r == .alertFirstButtonReturn { copies.forEach { removeVirtualCopy($0.id) } }
            } else if r == .alertFirstButtonReturn {
                moveToTrash(photos)
                copies.forEach { removeVirtualCopy($0.id) }
            } else if r == .alertSecondButtonReturn {
                removeFromView(targets.map(\.id))
            }
        }
        // the harness answers with PHOTON_LR_REMOVE=view|trash (anything else: cancel)
        if LRSystem.harness {
            let choice = ProcessInfo.processInfo.environment["PHOTON_LR_REMOVE"]
            print("remove photo asks:", a.messageText, "answer:", choice ?? "cancel")
            run(choice == "trash" ? .alertFirstButtonReturn : choice == "view" ? (photos.isEmpty ? .alertFirstButtonReturn : .alertSecondButtonReturn) : .cancel)
            return
        }
        if let w = WorkspaceController.mainWindow ?? NSApp.keyWindow {
            a.beginSheetModal(for: w) { r in MainActor.assumeIsolated { run(r) } }
        } else {
            run(a.runModal())
        }
    }

    /// Takes photos out of the filmstrip and grid for this session.
    func removeFromView(_ ids: [URL]) {
        let gone = Set(ids)
        guard !gone.isEmpty else { return }
        if isChanging { endChange() }
        let order = visibleItems.map(\.id)
        let next = currentID.flatMap { cur -> URL? in
            guard gone.contains(cur), let i = order.firstIndex(of: cur) else { return nil }
            return order[(i + 1)...].first { !gone.contains($0) } ?? order[..<i].reversed().first { !gone.contains($0) }
        }
        items.removeAll { gone.contains($0.id) }
        takenOut.formUnion(gone)
        selection.subtract(gone)
        if let cur = currentID, gone.contains(cur) { select(next) }
        catalog.showToast("Removed \(gone.count) photo\(gone.count == 1 ? "" : "s") from view")
    }

    /// The photos' files (with RAW+JPEG partner), sidecars and virtual copies go to the Trash.
    /// Stops at the first file that can't be trashed; never deletes anything outright.
    func moveToTrash(_ photos: [PhotoItem]) {
        let fm = FileManager.default
        if isChanging { endChange() }
        flushSaves()            // the last edits go to the Trash with their photo, and aren't written again after it
        var trashed: [URL] = []
        for p in photos {
            let copies = items.filter { $0.master == p.master && $0.isVirtualCopy }
            for f in PhotoScanner.files(of: p) {
                do { try fm.trashItem(at: f, resultingItemURL: nil) } catch {
                    if f != p.master { trashed += [p.id] + copies.map(\.id) }       // its photo is in the Trash already
                    alert = "Couldn't move “\(f.lastPathComponent)” to the Trash: \(error.localizedDescription). Nothing else was moved."
                    forgetTrashed(trashed)
                    return
                }
            }
            trashed += [p.id] + copies.map(\.id)
        }
        forgetTrashed(trashed)
        catalog.showToast("Moved \(photos.count) photo\(photos.count == 1 ? "" : "s") to the Trash")
    }

    /// Photos now in the Trash: out of the window and out of every collection.
    private func forgetTrashed(_ ids: [URL]) {
        guard !ids.isEmpty else { return }
        dropEdits(of: ids)
        collections.change(self) { $0.removeEverywhere(ids) }
        removeFromView(ids)
    }

    // MARK: Develop

    /// \\: the photo before and after the edits (out of the Before/After view if it's up).
    func toggleBefore() {
        if viewLayout == .beforeAfter { viewLayout = .single; return }
        if viewLayout == .grid { goToLoupe() }
        showOriginal.toggle()
    }

    /// Y, ⌥Y, ⇧Y: Before/After left-right, top-bottom, or split; the same key again goes back to Loupe.
    func beforeAfter(split: Bool, leftRight: Bool) {
        let d = UserDefaults.standard
        let same = viewLayout == .beforeAfter && d.bool(forKey: "beforeAfterSplit") == split
            && (d.object(forKey: "beforeAfterLeftRight") as? Bool ?? true) == leftRight
        if same { viewLayout = .single; return }
        d.set(split, forKey: "beforeAfterSplit")
        d.set(leftRight, forKey: "beforeAfterLeftRight")
        if mode != .normal { mode = .normal }
        module = .develop
        showOriginal = false
        viewLayout = .beforeAfter
    }

    /// . / ,: the next or previous Basic slider gets the keys (and a ring).
    func focusSlider(_ d: Int) {
        goToDevelop()
        if selectedLayerID != nil { selectedLayerID = nil }
        if !ws.layout.isShowing(PanelID.basic) { ws.toggle(PanelID.basic) }
        focusedSlider = BasicSliderKeys.step(focusedSlider, by: d)
        if let k = focusedSlider, let t = BasicSliderKeys.title(k) { catalog.showToast(t) }
    }

    /// = / −: moves the selected slider (⇧: the larger step).
    func nudgeSlider(up: Bool, large: Bool) {
        guard source != nil else { return }
        let key = focusedSlider ?? \EditSettings.light.exposure
        focusedSlider = key
        let v = BasicSliderKeys.adjusted(edit[keyPath: key], key: key, up: up, large: large)
        guard v != edit[keyPath: key] else { return }
        change(label: BasicSliderKeys.title(key) ?? "Slider") { $0[keyPath: key] = v }
        if let t = BasicSliderKeys.title(key) {
            catalog.showToast("\(t) \(key == \EditSettings.light.exposure ? String(format: "%+.2f", v) : String(format: "%+.0f", v))")
        }
    }

    /// ⇧-double-click on Whites or Blacks: that slider's auto value.
    func autoValue(_ key: WritableKeyPath<EditSettings, Double>) {
        guard let s = source, s.url == current?.master else { return }
        let l = AutoTone.estimate(s, edit)
        let whites = key == \EditSettings.light.whites
        change(label: whites ? "Auto Whites" : "Auto Blacks") { $0[keyPath: key] = whites ? l.whites : l.blacks }
    }

    /// V: Color ↔ Black & White.
    func toggleBlackAndWhite() {
        guard source != nil else { return }
        let bw = !edit.light.isMonochrome
        change(label: bw ? "Black & White" : "Color") { e in
            e.light.treatment.monochrome = bw
            if !bw, Profiles.look(e.light.profile.name).isMonochrome { e.light.profile = ProfileSetting() }
        }
        catalog.showToast(bw ? "Black & White" : "Color")
    }

    /// W: the white balance selector (the eyedropper on the photo itself).
    func whiteBalanceSelector() {
        goToDevelop()
        if tool == .eyedropper, selectedLayerID == nil { tool = .hand; return }
        selectedLayerID = nil
        tool = .eyedropper
    }

    /// ⌥⇧⌘T / H / S / L / G: the Targeted Adjustment Tool for that panel, or off again. Its panel
    /// opens, and B&W Mix switches the photo to Black & White as Lightroom does.
    func toggleTargeted(_ t: TargetedAdjustment) {
        guard source != nil else { return }
        if targeted == t { targeted = nil; return }
        goToDevelop()
        if viewLayout != .single { viewLayout = .single }
        selectedLayerID = nil
        tool = .hand
        if t == .bwMix, !edit.light.isMonochrome { toggleBlackAndWhite() }
        let panel = t == .toneCurve ? PanelID.toneCurve : PanelID.hsl
        if !ws.layout.isShowing(panel) { ws.toggle(panel) }
        if ws.layout.collapsed.contains(panel) { ws.update(animated: false) { $0.toggleCollapsed(panel) } }
        if [.hue, .saturation, .luminance].contains(t) {
            UserDefaults.standard.set([TargetedAdjustment.hue, .saturation, .luminance].firstIndex(of: t) ?? 0, forKey: "panel.hsl.tab")
        }
        targeted = t
        catalog.showToast("Targeted Adjustment: \(t.label). Drag up or down on the photo")
    }

    /// R: the crop overlay on or off.
    func toggleCropOverlay() {
        goToDevelop()
        if viewLayout != .single { viewLayout = .single }
        mode = mode == .crop ? .normal : .crop
    }

    /// A: crop aspect locked (to the photo's) or free.
    func toggleCropLock() {
        guard let s = source, s.url == current?.master else { return }
        let locked = edit.crop.ratio != .free
        change(label: locked ? "Unlock Crop Aspect" : "Lock Crop Aspect") { e in
            e.crop = locked ? { var c = e.crop; c.ratio = .free; return c }()
                            : CropGeometry.applyRatio(e.crop, ratio: .original, imageSize: e.workingSize(s.size))
        }
        catalog.showToast(locked ? "Aspect unlocked" : "Aspect locked")
    }

    /// X: the crop turns portrait ↔ landscape.
    func swapCropOrientation() {
        guard let s = source, s.url == current?.master else { return }
        change(label: "Crop Orientation") { $0.crop = CropKeys.swapOrientation($0.crop, imageSize: $0.workingSize(s.size)) }
    }

    /// ⇧A: levels the photo from its strongest near-horizontal and near-vertical edges.
    func autoStraighten() {
        guard let s = source, s.url == current?.master else { return }
        // on top of what Upright did already
        var t = TransformParams()
        t.upright = edit.transform.upright
        guard let tilt = AutoStraighten.estimate(Pipeline.warp(Pipeline.turn(s.image(light: LightParams(), maxDimension: 900), edit.quarterTurns), t)) else {
            catalog.showToast("No clear horizon or verticals to level")
            return
        }
        change(label: "Auto Straighten") { $0.transform.rotate = max(-45, min(45, -tilt)) }
        catalog.showToast(String(format: "Straightened %+.1f°", -tilt))
    }

    /// ⌘-drag in the crop overlay: the line drawn becomes level (or plumb, whichever is closer).
    func straighten(alongViewLine a: CGPoint, _ b: CGPoint) {
        let dx = b.x - a.x, dy = b.y - a.y
        guard hypot(dx, dy) > 8 else { return }
        var deg = atan2(dy, dx) * 180 / .pi                // view y points down
        // the nearest of 0°, ±90°, 180°
        while deg > 45 { deg -= 90 }
        while deg < -45 { deg += 90 }
        change(label: "Straighten") { $0.transform.rotate = max(-45, min(45, $0.transform.rotate - deg)) }
    }

    func cycleCropGuide() {
        cropGuide = cropGuide.cycled
        cropGuideOrientation = 0
        catalog.showToast("Crop overlay: \(cropGuide.label)")
    }

    func cycleCropGuideOrientation() {
        guard cropGuide.orientations > 1 else { return }
        cropGuideOrientation = (cropGuideOrientation + 1) % cropGuide.orientations
    }

    /// Q, K, M, ⇧M: a Develop tool on, or off again (back to the hand).
    func toggleTool(_ t: Tool) {
        goToDevelop()
        if viewLayout != .single { viewLayout = .single }
        if tool == t { tool = .hand; return }
        if t.paintsMask { paintReveals = true }
        tool = t
    }

    /// ⇧W: the masks (Layers) panel.
    func toggleMaskingPanel() {
        goToDevelop()
        ws.toggle(PanelID.layers)
    }

    /// ⇧J: a luminance range on the selected mask (Lightroom's Range Mask).
    func addRangeMask() {
        guard let layer = selectedLayer else { NSSound.beep(); catalog.showToast("Select a mask first"); return }
        setMask(layer.id) { m in
            if m.items.isEmpty && m.base >= 1 { m.base = 0 }
            m.items.append(MaskItem(.add, .luminance(lo: 0.6, hi: 1, feather: 0.3)))
        }
        catalog.showToast("Luminance range added")
    }

    /// O with a mask.
    func toggleMaskOverlay() {
        guard selectedLayer?.mask != nil else { NSSound.beep(); return }
        showMaskOverlay.toggle()
    }

    /// ⇧O with a mask: the overlay's next colour (and the overlay on).
    func cycleMaskOverlayColor() {
        maskOverlayColor = (maskOverlayColor + 1) % LRMaskOverlay.colors.count
        if selectedLayer?.mask != nil { showMaskOverlay = true }
        catalog.showToast("Overlay: \(LRMaskOverlay.colors[maskOverlayColor].name)")
    }

    /// ⇧[ / ⇧]: feather is hardness the other way round.
    func changeFeather(by d: Double) { brushHardness = min(100, max(0, brushHardness - d)) }

    // MARK: Sheets and other apps

    /// ⌥⇧⌘E: exports the selected photos with the last export's settings, no dialog. Opens the
    /// dialog when there were none, or when files of the same names are already there.
    func exportWithPrevious() {
        let d = UserDefaults.standard
        guard let data = d.data(forKey: "exportOptions"), let options = try? JSONDecoder().decode(ExportOptions.self, from: data) else {
            exportSheet = true; return
        }
        let custom = d.string(forKey: "exportCustomFolder") ?? ""
        guard let dest = custom.isEmpty ? folder.map(ExportNaming.defaultFolder) : URL(fileURLWithPath: custom, isDirectory: true) else { return }
        let scope = items.filter { selection.contains($0.id) }.isEmpty ? [current].compactMap { $0 } : items.filter { selection.contains($0.id) }
        guard !scope.isEmpty else { return }
        let names = ExportNaming.names(for: scope, options: options)
        if names.contains(where: { FileManager.default.fileExists(atPath: dest.appendingPathComponent($0).path) }) {
            catalog.showToast("Files with those names are there already")
            exportSheet = true
            return
        }
        flushSaves()
        let jobs = scope.map { ExportJob(item: $0, settings: settings(for: $0.id)) }
        catalog.showToast("Exporting \(jobs.count) photo\(jobs.count == 1 ? "" : "s")…")
        Task {
            do {
                let ex = try Exporter(options: options)
                let r = await ex.run(jobs, to: dest) { _, _ in }
                let failed = r.filter { $0.error != nil }.count
                catalog.showToast(failed == 0 ? "Exported \(r.count) photo\(r.count == 1 ? "" : "s") to \(dest.lastPathComponent)"
                                             : "Exported \(r.count - failed), \(failed) failed")
                if LRSystem.harness { print("export with previous:", r.count, "to", dest.path) }
            } catch {
                alert = error.localizedDescription
            }
        }
    }

    /// ⌥⌘E: opens the photo in another app (chosen once, remembered), like Lightroom's Edit In ▸
    /// Edit in Other Application with "Edit Original".
    func editInOtherApplication() {
        guard let item = current else { return }
        if LRSystem.harness { print("edit in other application:", item.master.lastPathComponent); return }
        let p = NSOpenPanel()
        p.title = "Edit “\(item.master.lastPathComponent)” in…"
        p.prompt = "Edit"
        p.directoryURL = URL(fileURLWithPath: "/Applications")
        p.allowedContentTypes = [.applicationBundle]
        p.canChooseDirectories = false
        if let last = UserDefaults.standard.string(forKey: "lr.externalEditor") { p.directoryURL = URL(fileURLWithPath: last).deletingLastPathComponent() }
        guard p.runModal() == .OK, let app = p.url else { return }
        UserDefaults.standard.set(app.path, forKey: "lr.externalEditor")
        NSWorkspace.shared.open([item.master], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration()) { _, error in
            if let error { Task { @MainActor in self.alert = error.localizedDescription } }
        }
    }
}
