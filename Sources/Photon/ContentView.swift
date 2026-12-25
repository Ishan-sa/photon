import AppKit
import MetalKit
import PhotonCore
import SwiftUI

struct ContentView: View {
    @Bindable var model: LibraryModel
    @State private var monitors: [Any] = []
    @State private var gesture = TrackpadState()
    @State private var docks = DockLinger()

    private var ws: WorkspaceController { .shared }

    private var photoshop: Bool { ws.mode == .photoshop }

    var body: some View {
        main
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("Mode", selection: Binding(get: { ws.mode }, set: { ws.switchMode($0) })) {
                    ForEach(WorkspaceMode.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                .help("Photos: your photos and their develop settings, with the filmstrip. Compose: documents built from layers.")
            }
            if photoshop { photoshopToolbar } else { LightroomToolbar(model: model) }
        }
        .modifier(LibrarySheets(model: model))
        .onAppear {
            installKeyMonitors()
            DocumentSession.shared.library = model
            if FloatingPanels.shared.model == nil { FloatingPanels.shared.model = model }
        }
        .onDisappear { monitors.forEach(NSEvent.removeMonitor); monitors = [] }
    }

    private var main: some View {
        Group {
            if photoshop {
                PhotoshopWorkspace(library: model, session: .shared)
            } else if model.folder == nil {
                EmptyState(model: model)
            } else {
                GeometryReader { g in workspace(size: g.size) }
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            let urls = PresetFiles.take(urls)                   // brushes and gradients load wherever they land
            guard !urls.isEmpty else { return true }
            if photoshop { urls.forEach(DocumentSession.shared.open) } else { model.open(urls: urls) }
            return true
        }
        .preferredColorScheme(.dark)
        .modifier(WindowTitles(model: model, photoshop: photoshop))
    }

    /// Photoshop mode's title bar: the mode switch, the workspace menu and the panel toggle.
    @ToolbarContentBuilder private var photoshopToolbar: some ToolbarContent {
        ToolbarItemGroup {
            Button { DocumentSession.shared.presentOpenPanel() } label: { Label("Open", systemImage: "folder") }
                .help("Open a document or a photo" + psKeyHint("file.open"))
            WorkspaceMenu()
            Toggle(isOn: Binding(get: { ws.layout.right.visible && ws.chrome == .normal }, set: { _ in ws.toggleDock(.right) })) {
                Label("Panels", systemImage: "sidebar.right")
            }
            .help("Show or hide the panels (F8). Tab hides them, ⇧Tab everything but the canvas.")
        }
    }

    /// Tool bar | left dock | the photo (options bar, canvas, filmstrip) | right dock. The docks
    /// get widths that leave the canvas room; the middle column takes what is left and clips, so
    /// nothing can push a dock off the window. In the Library module the docks hold the library
    /// panels and the centre is the Grid (G) or Loupe; F shows the photo alone, L dims the rest.
    @ViewBuilder private func workspace(size: CGSize) -> some View {
        if model.fullPreview {
            centre
                .frame(width: size.width, height: size.height)
                .background(Color.black)
                .overlay { ShortcutsHelpView(model: model) }
        } else {
            panels(size: size)
        }
    }

    /// The photo in the middle: Grid, Loupe or one of the comparison views.
    @ViewBuilder private var centre: some View {
        Group {
            switch model.viewLayout {
            case _ where model.module == .map: MapCentre(model: model)                        // Map/
            case _ where model.module == .book: BookCentre(model: model)                      // Book/
            case _ where model.module == .slideshow: SlideshowCentre(model: model)            // Slideshow/
            case _ where model.module == .print: PrintCentre(model: model)                    // Print/
            case _ where model.module == .web: WebCentre(model: model)                        // Web/
            case .grid: LibraryGrid(model: model)
            case .people: PeopleView(model: model)                                             // Library/PeopleView.swift
            case .single:
                if let clip = model.current, clip.isVideo { VideoLoupe(model: model, item: clip) }          // Video/
                else { PreviewArea(model: model).overlay { InfoOverlayView(model: model) }.overlay { FaceRegionsOverlay(model: model) } }
            default: ComparisonArea(model: model)
            }
        }
        .overlay(alignment: .top) { AutoSyncBanner(model: model) }
        .overlay { LibraryToastView(catalog: model.catalog) }
    }

    private func panels(size: CGSize) -> some View {
        let library = model.module == .library, browsing = model.module != .develop
        let toolBar = ws.showsToolBar && !browsing
        let left = ws.showsDock(.left) || (browsing && ws.chrome == .normal && ws.layout.left.visible)
        let right = ws.showsDock(.right) || (browsing && ws.chrome == .normal && ws.layout.right.visible)
        let handles: CGFloat = (left ? 5 : 0) + (right ? 5 : 0)
        let widths = ws.layout.dockWidths(available: Double(size.width - (toolBar ? 45 : 0) - handles),
                                          leftShown: left, rightShown: right)
        let filmstripHeight = CGFloat(ws.layout.filmstripHeight)
        let dim = model.lightsOut.coverOpacity
        return HStack(spacing: 0) {
            if toolBar {
                ToolBar(model: model).zIndex(1).lightsOut(dim)
                Divider()
            }
            if left {
                dock(.left, width: widths.left)
                    .lightsOut(dim)
                DockResizeHandle(side: .left, width: widths.left).zIndex(2)
            }
            VStack(spacing: 0) {
                if ws.showsOptionsBar, model.module == .library || model.module == .develop, !library || model.viewLayout == .single {
                    OptionsBar(model: model).lightsOut(dim)
                    Divider()
                }
                if model.softProof != nil { SoftProofBar(model: model).frame(minWidth: 0, maxWidth: .infinity).clipped(); Divider() }
                ActivityRows()
                centre
                if ws.showsFilmstrip {
                    Group {
                        FilmstripResizeHandle(height: filmstripHeight)
                        Filmstrip(model: model, height: filmstripHeight)
                    }
                    .lightsOut(dim)
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
            .clipped()
            .zIndex(-1)
            if right {
                DockResizeHandle(side: .right, width: widths.right).zIndex(2)
                dock(.right, width: widths.right)
                    .lightsOut(dim)
            }
        }
        .frame(width: size.width, height: size.height)
        .coordinateSpace(.named(WorkspaceController.space))
        .background { CoordinateAnchor { ws.anchors.add($0) } }
        .overlay { PanelDragOverlay() }
        .overlay { ShortcutsHelpView(model: model) }
        .onPreferenceChange(PanelFrameKey.self) { v in MainActor.assumeIsolated { ws.cardFrames = v } }
        .onPreferenceChange(DockFrameKey.self) { v in MainActor.assumeIsolated { ws.dockFrames = v } }
    }

    /// A side's dock: Library's panels or Develop's. The module just left keeps its dock, hidden,
    /// a moment longer (`DockLinger`), so taking it down isn't in the same frame as building the
    /// other: each was a long wait on the main thread, together they were longer.
    @ViewBuilder private func dock(_ side: DockSide, width: CGFloat) -> some View {
        let lingering = docks.lingering(model.module), library = model.module == .library, develop = model.module == .develop
        ZStack {
            if develop || lingering == .develop {
                DockView(side: side, width: width, model: model)
                    .opacity(develop ? 1 : 0).allowsHitTesting(develop)
            }
            if library || lingering == .library {
                LibraryDock(side: side, width: width, model: model)
                    .opacity(library ? 1 : 0).allowsHitTesting(library)
            }
            if model.module == .map { MapDock(side: side, width: width, model: model) }
            if model.module == .book { BookDock(side: side, width: width, model: model) }
            if model.module == .slideshow { SlideshowDock(side: side, width: width, model: model) }
            if model.module == .print { PrintDock(side: side, width: width, model: model) }
            if model.module == .web { WebDock(side: side, width: width, model: model) }
        }
    }

    /// Single-key shortcuts: Photoshop tool keys, X/D paint colour, O mask overlay, [ ] brush size, \\ before/after, arrows, delete, return, esc.
    private func installKeyMonitors() {
        guard monitors.isEmpty else { return }
        let down = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            handleKey(e, down: true) ? nil : e
        }
        let up = NSEvent.addLocalMonitorForEvents(matching: .keyUp) { e in
            handleKey(e, down: false) ? nil : e
        }
        let pointer = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .magnify, .rotate]) { e in
            handleTrackpad(e) ? nil : e
        }
        let mouse = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp,
                                                                .rightMouseDown, .rightMouseDragged, .rightMouseUp]) { e in
            handleBrushResize(e) ? nil : e
        }
        // each window's monitors act only on events over that window's own canvas
        monitors = [down as Any, up as Any, pointer as Any, mouse as Any].compactMap { $0 }
    }

    /// Where an event lands in the preview, in its view points (top-left origin); nil if outside it.
    private func canvasPoint(_ e: NSEvent, clamp: Bool = false) -> CGPoint? {
        guard let w = e.window,
              let v = MetalPreview.owners.keyEnumerator().allObjects.compactMap({ $0 as? MTKView })
                .first(where: { $0.window === w && MetalPreview.owners.object(forKey: $0) === model }) else { return nil }
        let p = v.convert(e.locationInWindow, from: nil)
        guard clamp || v.bounds.contains(p) else { return nil }
        return CGPoint(x: p.x, y: v.isFlipped ? p.y : v.bounds.height - p.y)
    }

    private var canvasReady: Bool {
        model.source != nil && !model.exportSheet && model.importSession == nil && NSApp.keyWindow?.attachedSheet == nil
    }

    /// Pinch to zoom, two-finger rotate to turn the view, scroll to pan, ⌥/⌘-scroll to zoom.
    private func handleTrackpad(_ e: NSEvent) -> Bool {
        guard !photoshop, canvasReady, let p = canvasPoint(e) else { return false }
        switch e.type {
        case .magnify:
            model.zoom(by: 1 + e.magnification, anchor: p)
        case .rotate:
            // ignore the small twists that come with a pinch until the turn is deliberate
            if e.phase == .began { gesture.rotation = 0; gesture.rotating = false }
            gesture.rotation += CGFloat(e.rotation)
            if !gesture.rotating, abs(gesture.rotation) > 6 { gesture.rotating = true }
            if gesture.rotating { model.setViewRotation(model.viewRotation - CGFloat(e.rotation) * .pi / 180) }
        case .scrollWheel:
            let precise = e.hasPreciseScrollingDeltas
            if !e.modifierFlags.intersection([.option, .command]).isEmpty {
                let d = e.scrollingDeltaY == 0 ? e.scrollingDeltaX : e.scrollingDeltaY
                model.zoom(by: exp(d * (precise ? 0.01 : 0.1)), anchor: p)
            } else {
                let k: CGFloat = precise ? 1 : 12
                model.panBy(e.scrollingDeltaX * k, e.scrollingDeltaY * k)
            }
        default: return false
        }
        return true
    }

    /// Photoshop's brush resize: ⌃⌥-drag (or ⌥-right-drag; plain ⌥-drag on brushes where ⌥ is free).
    /// Left/right sets the size, up/down the hardness.
    private func handleBrushResize(_ e: NSEvent) -> Bool {
        switch e.type {
        case .leftMouseDown, .rightMouseDown:
            guard !photoshop, canvasReady, !model.showOriginal, model.toolHasBrush, let p = canvasPoint(e) else { return false }
            let f = e.modifierFlags
            let free = [Tool.remove, .heal, .clone].contains(model.tool)     // ⌥-drag with the mask brush erases (Lightroom)
            let wants = e.type == .rightMouseDown
                ? f.contains(.option)
                : f.contains([.control, .option]) || (free && f.contains(.option) && !f.contains(.command))
            guard wants else { return false }
            model.brushResize = BrushResize(anchor: p, startSize: model.brushSize, startHardness: model.brushHardness)
            return true
        case .leftMouseDragged, .rightMouseDragged:
            guard model.brushResize != nil, let p = canvasPoint(e, clamp: true) else { return false }
            model.updateBrushResize(to: p)
            return true
        case .leftMouseUp, .rightMouseUp:
            guard model.brushResize != nil else { return false }
            model.brushResize = nil
            return true
        default: return false
        }
    }

    private func handleKey(_ e: NSEvent, down: Bool) -> Bool {
        if CameraRawWindow.owns(e.window) { return false }                     // it handles its own keys
        // each mode has its own keys: Lightroom's never fire in Photoshop mode and vice versa
        if photoshop { return PSKeys.handle(e, down: down) }
        if NSApp.keyWindow?.firstResponder is NSTextView { return false }      // typing in a field
        // the Import window's ⌘A / ⌘D check all / none (Lightroom's select keys there); its other keys are its own
        if let s = model.importSession {
            if down, e.window?.sheetParent != nil, NSApp.modalWindow == nil,
               e.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command {
                switch e.charactersIgnoringModifiers?.lowercased() {
                case "a": s.checkAll(); return true
                case "d": s.uncheckAll(); return true
                default: break
                }
            }
            return false
        }
        // keys typed in a sheet (Export, Keywords…) belong to it
        if model.exportSheet || e.window?.sheetParent != nil || NSApp.keyWindow?.attachedSheet != nil { return false }
        guard model.folder != nil else { return false }
        // every Lightroom Classic key (Lightroom/LRKeys.swift, from LRShortcuts)
        return LRKeys.handle(e, down: down, model: model)
    }
}

/// Lightroom mode's sheets and alert, and the workspace naming sheet.
private struct LibrarySheets: ViewModifier {
    @Bindable var model: LibraryModel

    func body(content: Content) -> some View {
        let ws = WorkspaceController.shared
        content
            .sheet(item: Binding(get: { ws.sheet }, set: { ws.sheet = $0 })) { WorkspaceNameSheet(kind: $0) }
            .sheet(isPresented: $model.exportSheet) { ExportSheet(model: model) }
            .sheet(isPresented: Binding(get: { PhotoMergeController.shared.kind != nil }, set: { if !$0 { PhotoMergeController.shared.cancel() } })) {
                PhotoMergeSheet(merge: PhotoMergeController.shared)
            }
            .sheet(item: $model.autoStack) { AutoStackSheet(model: model, session: $0) }
            .sheet(item: Binding(get: { StackMergeBatch.shared.report }, set: { StackMergeBatch.shared.report = $0 })) { StackMergeReportSheet(model: model, report: $0) }
            .sheet(isPresented: Binding(get: { model.importSession != nil }, set: { if !$0 { model.importSession = nil } })) {
                if let s = model.importSession { ImportSheet(model: model, session: s) }
            }
            .modifier(TetherSheets(model: model))
            .sheet(isPresented: Bindable(FolderSyncController.shared).showing) { FolderSyncSheet() }
            .onAppear { FolderSyncController.shared.resume(model) }
            .sheet(item: $model.lightroomCatalog) { LightroomCatalogSheet(model: model, session: $0).interactiveDismissDisabled() }
            .sheet(item: $model.keywordSheet) { KeywordSheet(model: model, kind: $0) }
            .sheet(item: $model.settingsSheet) { SettingsGroupsSheet(model: model, kind: $0) }
            .sheet(item: Bindable(model.keywords).dialog) { KeywordTagSheet(model: model, dialog: $0) }
            .sheet(item: Bindable(model.keywords.sets).dialog) { d in
                if d == .edit { KeywordSetSheet(model: model) } else { KeywordShortcutSheet(model: model) }
            }
            .sheet(isPresented: Bindable(MetadataPresetList.shared).editing) { MetadataPresetsSheet(chosen: .constant(nil)) }
            .sheet(item: Bindable(model.collections).dialog) { CollectionDialogView(model: model, dialog: $0) }
            .sheet(item: Bindable(model.publish).dialog) { PublishDialogView(model: model, dialog: $0) }
            .sheet(isPresented: $model.presetSheet) { NewPresetSheet(model: model, library: PresetLibrary.shared) }
            .sheet(isPresented: Binding(get: { model.enhance != nil }, set: { if !$0, model.enhance?.running != true { model.enhance = nil } })) {
                if let s = model.enhance { EnhanceSheet(model: model, session: s) }
            }
            .modifier(ExternalEditSheets(model: model))
            .sheet(isPresented: Binding(get: { model.peopleSheetLayer != nil }, set: { if !$0 { model.peopleSheetLayer = nil } })) {
                if let id = model.peopleSheetLayer { PeopleMaskSheet(model: model, layerID: id) }
            }
            .alert("Photon", isPresented: Binding(get: { model.alert != nil }, set: { if !$0 { model.alert = nil } })) {
                Button("OK") { model.alert = nil }
            } message: { Text(model.alert ?? "") }
    }
}

private struct EmptyState: View {
    @Bindable var model: LibraryModel

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "photo.stack").font(.system(size: 54, weight: .light)).foregroundStyle(.secondary)
            Text("Open a photo or a folder to start").font(.title2)
            HStack(spacing: 12) {
                Button("Open Photo…") { model.choose() }.controlSize(.large).keyboardShortcut("o")
                Button("Open Folder…") { model.chooseFolder() }.controlSize(.large)
                Button("Import…") { model.importPhotos() }.controlSize(.large).help("Choose photos from a folder, card or drive (⇧⌘I)")
            }
            Text("or drop photos or a folder here").font(.callout).foregroundStyle(.secondary)
            if let name = model.lastOpenedName {
                Button("Reopen “\(name)”") { model.reopenLast() }.buttonStyle(.link)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(red: 0.09, green: 0.09, blue: 0.1))
    }
}

/// Per-gesture trackpad state (rotation dead zone).
final class TrackpadState {
    var rotation: CGFloat = 0
    var rotating = false
}

extension View {
    /// L's cover over everything but the photo: none, 80% dark, black.
    func lightsOut(_ opacity: Double) -> some View {
        overlay { if opacity > 0 { Color.black.opacity(opacity).allowsHitTesting(false) } }
    }
}

/// Photos mode's title bar. Its own content, so the photo it reads (Zoom, Before need one) only
/// updates these buttons when the photo changes, not the whole window.
private struct LightroomToolbar: ToolbarContent {
    @Bindable var model: LibraryModel
    private var ws: WorkspaceController { .shared }

    var body: some ToolbarContent {
        ToolbarItemGroup {
            Button { model.choose() } label: { Label("Open", systemImage: "folder") }
                .help("Open photos or a folder (⌘O)")
            Button { model.toggleFit() } label: {
                Label("Zoom", systemImage: model.zoom != nil ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
            }
            .help("Fit / 1:1 (Z or Space). Pinch, ⌥-scroll or ⌘+ / ⌘− to zoom")
            .disabled(model.source == nil || model.mode != .normal)
            Toggle(isOn: $model.showOriginal) { Label("Before", systemImage: "rectangle.split.2x1") }
                .help("Show the photo before your edits (\\)")
                .disabled(model.source == nil)
            Button { model.exportSheet = true } label: { Label("Export", systemImage: "square.and.arrow.up") }
                .help("Export (⇧⌘E)")
                .disabled(model.items.isEmpty)
        }
        ToolbarItemGroup {
            WorkspaceMenu()
            Toggle(isOn: Binding(get: { ws.layout.left.visible && ws.chrome == .normal }, set: { _ in ws.toggleDock(.left) })) {
                Label("Left Panel", systemImage: "sidebar.left")
            }
            .help("Show or hide the left panel (F7)")
            Toggle(isOn: Binding(get: { ws.layout.right.visible && ws.chrome == .normal }, set: { _ in ws.toggleDock(.right) })) {
                Label("Right Panel", systemImage: "sidebar.right")
            }
            .help("Show or hide the right panel (F8). Tab hides both, ⇧Tab everything.")
        }
    }
}

/// The window's title (the folder or the photos) and subtitle (the photo): their own view, so a
/// photo switch updates them and not the whole window.
private struct WindowTitles: ViewModifier {
    let model: LibraryModel
    let photoshop: Bool

    func body(content: Content) -> some View {
        content
            .navigationTitle(photoshop ? (DocumentSession.shared.active?.title ?? "Photon") : model.folder == nil ? "Photon" : model.title)
            .navigationSubtitle(photoshop ? "" : model.openedPhotos?.count == 1 ? (model.folder?.lastPathComponent ?? "") : (model.current?.master.lastPathComponent ?? ""))
    }
}

/// Which module's docks stay up, hidden, for a moment after switching away from it.
@MainActor @Observable
final class DockLinger {
    @ObservationIgnored private var shown: LRModule?
    @ObservationIgnored private var left: LRModule?
    /// Bumped when the docks left go: the view reads it to be drawn again then.
    private var tick = 0

    /// The module whose docks linger (nil: none), seeing `now` is the module shown.
    func lingering(_ now: LRModule) -> LRModule? {
        _ = tick
        if let s = shown, s != now {
            left = s
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.left != nil else { return }
                    self.left = nil
                    self.tick &+= 1
                }
            }
        }
        shown = now
        return left == now ? nil : left
    }
}
