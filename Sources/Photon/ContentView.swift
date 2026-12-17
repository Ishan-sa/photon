import AppKit
import MetalKit
import PhotonCore
import SwiftUI

struct ContentView: View {
    @Bindable var model: LibraryModel
    @State private var monitors: [Any] = []
    @State private var gesture = TrackpadState()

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
                .help("Lightroom: your photos and their develop settings, with the filmstrip. Photoshop: documents built from layers.")
            }
            if photoshop { photoshopToolbar } else { lightroomToolbar }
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
            guard !urls.isEmpty else { return false }
            if photoshop { urls.forEach(DocumentSession.shared.open) } else { model.open(urls: urls) }
            return true
        }
        .preferredColorScheme(.dark)
        .navigationTitle(photoshop ? (DocumentSession.shared.active?.title ?? "Photon") : model.folder == nil ? "Photon" : model.title)
        .navigationSubtitle(photoshop ? "" : model.openedPhotos?.count == 1 ? (model.folder?.lastPathComponent ?? "") : (model.current?.master.lastPathComponent ?? ""))
    }

    /// Photoshop mode's title bar: the mode switch, the workspace menu and the panel toggle.
    @ToolbarContentBuilder private var photoshopToolbar: some ToolbarContent {
        ToolbarItemGroup {
            Button { DocumentSession.shared.presentOpenPanel() } label: { Label("Open", systemImage: "folder") }
                .help("Open a document or a photo (⌘O)")
            WorkspaceMenu()
            Toggle(isOn: Binding(get: { ws.layout.right.visible && ws.chrome == .normal }, set: { _ in ws.toggleDock(.right) })) {
                Label("Panels", systemImage: "sidebar.right")
            }
            .help("Show or hide the panels (F8). Tab hides them, ⇧Tab everything but the canvas.")
        }
    }

    @ToolbarContentBuilder private var lightroomToolbar: some ToolbarContent {
        ToolbarItemGroup {
            Button { model.choose() } label: { Label("Open", systemImage: "folder") }
                .help("Open photos or a folder (⌘O)")
            Button { model.toggleFit() } label: {
                Label("Zoom", systemImage: model.zoom != nil ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
            }
            .help("Fit / 100% (F). Pinch, ⌥-scroll or ⌘+ / ⌘− to zoom")
            .disabled(model.source == nil || model.mode != .normal)
            Toggle(isOn: $model.showOriginal) { Label("Before", systemImage: "rectangle.split.2x1") }
                .help("Show the photo before your edits (or hold \\)")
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

    /// Tool bar | left dock | the photo (options bar, canvas, filmstrip) | right dock. The docks
    /// get widths that leave the canvas room; the middle column takes what is left and clips, so
    /// nothing can push a dock off the window.
    private func workspace(size: CGSize) -> some View {
        let toolBar = ws.showsToolBar
        let left = ws.showsDock(.left), right = ws.showsDock(.right)
        let handles: CGFloat = (left ? 5 : 0) + (right ? 5 : 0)
        let widths = ws.layout.dockWidths(available: Double(size.width - (toolBar ? 45 : 0) - handles),
                                          leftShown: left, rightShown: right)
        let filmstripHeight = CGFloat(ws.layout.filmstripHeight)
        return HStack(spacing: 0) {
            if toolBar {
                ToolBar(model: model).zIndex(1)
                Divider()
            }
            if left {
                DockView(side: .left, width: widths.left, model: model)
                DockResizeHandle(side: .left, width: widths.left).zIndex(2)
            }
            VStack(spacing: 0) {
                if ws.showsOptionsBar {
                    OptionsBar(model: model)
                    Divider()
                }
                if model.softProof != nil { SoftProofBar(model: model).frame(minWidth: 0, maxWidth: .infinity).clipped(); Divider() }
                Group {
                    if model.viewLayout == .single { PreviewArea(model: model) } else { ComparisonArea(model: model) }
                }
                .overlay { LibraryToastView(catalog: model.catalog) }
                if ws.showsFilmstrip {
                    FilmstripResizeHandle(height: filmstripHeight)
                    Filmstrip(model: model, height: filmstripHeight)
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
            .clipped()
            .zIndex(-1)
            if right {
                DockResizeHandle(side: .right, width: widths.right).zIndex(2)
                DockView(side: .right, width: widths.right, model: model)
            }
        }
        .frame(width: size.width, height: size.height)
        .coordinateSpace(.named(WorkspaceController.space))
        .background { CoordinateAnchor { ws.anchors.add($0) } }
        .overlay { PanelDragOverlay() }
        .onPreferenceChange(PanelFrameKey.self) { v in MainActor.assumeIsolated { ws.cardFrames = v } }
        .onPreferenceChange(DockFrameKey.self) { v in MainActor.assumeIsolated { ws.dockFrames = v } }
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
        model.source != nil && !model.exportSheet && NSApp.keyWindow?.attachedSheet == nil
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
            let free = [Tool.brush, .eraser, .remove].contains(model.tool)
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
        if model.exportSheet || NSApp.keyWindow?.attachedSheet != nil { return false }
        // Lightroom's rating, flag and label keys (Library/LibraryKeys.swift)
        if down, model.folder != nil, LibraryKeys.handle(e, model: model) { return true }
        let mods = e.modifierFlags.intersection([.command, .option, .control])
        guard mods.isEmpty, model.folder != nil else { return false }
        if e.keyCode == 48 {                      // Tab: hide the docks; ⇧Tab: everything but the photo
            if down { ws.toggleChrome(e.modifierFlags.contains(.shift) ? .allHidden : .docksHidden) }
            return true
        }
        if e.keyCode == 49 {                      // space: hold for the hand
            if model.spaceHand != down {
                model.spaceHand = down
                (down ? NSCursor.openHand : NSCursor.arrow).set()
            }
            return true
        }
        if e.keyCode == 42 {                      // backslash: hold for before
            model.showOriginal = down
            return true
        }
        guard down else { return false }
        switch e.keyCode {
        case 123, 124:                            // ← →: the next photo, or Compare's next candidate
            let d = e.keyCode == 123 ? -1 : 1
            if model.viewLayout == .compare {
                model.compareID = CompareCycle.step(model.compareID, by: d, items: model.items.map(\.id),
                                                    selection: model.selection, select: model.currentID)
            } else {
                model.step(d)
            }
            return true
        case 51, 117:                             // delete
            if model.mode == .guides, let i = model.selectedGuide, i < model.edit.guides.count {
                model.change { $0.guides.remove(at: i) }
                model.selectedGuide = nil
                return true
            }
            if model.selectedLayer != nil { model.deleteSelectedLayer(); return true }
            return false
        case 36, 76:                              // return / enter
            if model.mode != .normal { model.mode = .normal; return true }
            return false
        case 53:                                  // esc
            if model.pendingPick != nil { model.pendingPick = nil; return true }
            if model.viewLayout != .single { model.viewLayout = .single; return true }
            if model.mode != .normal { model.mode = .normal; model.selectedGuide = nil; return true }
            if model.tool == .rotateView, model.viewRotation != 0 { model.resetViewRotation(); return true }
            if model.zoom != nil { model.fitOnScreen(); return true }
            return false
        default: break
        }
        let ch = e.charactersIgnoringModifiers?.lowercased() ?? ""
        if ch == "t", e.modifierFlags.contains(.shift) {          // ⇧T: Guided Upright (U is Unflag)
            model.mode = model.mode == .guides ? .normal : .guides
            return true
        }
        if let t = Tool.allCases.first(where: { $0.key.lowercased() == ch }) {
            model.tool = t
            return true
        }
        switch ch {
        case "x": model.paintReveals.toggle(); return true
        case "d": model.paintReveals = false; return true
        case "o": if model.selectedLayer?.mask != nil { model.showMaskOverlay.toggle() }; return true
        case "[": model.brushSize = max(2, model.brushSize / 1.2); return true
        case "]": model.brushSize = min(1500, model.brushSize * 1.2); return true
        case "f": model.toggleFit(); return true
        case "y": model.viewLayout = model.viewLayout == .beforeAfter ? .single : .beforeAfter; return true
        case "n": model.viewLayout = model.viewLayout == .survey ? .single : .survey; return true
        default: return false
        }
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
