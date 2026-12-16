import AppKit
import MetalKit
import PhotonCore
import SwiftUI

struct ContentView: View {
    @Bindable var model: LibraryModel
    @State private var monitors: [Any] = []
    @State private var gesture = TrackpadState()

    var body: some View {
        Group {
            if model.folder == nil {
                EmptyState(model: model)
            } else {
                HStack(spacing: 0) {
                    ToolBar(model: model).zIndex(1)
                    Divider()
                    VStack(spacing: 0) {
                        OptionsBar(model: model)
                        Divider()
                        if model.softProof != nil { SoftProofBar(model: model); Divider() }
                        if model.viewLayout == .single { PreviewArea(model: model) } else { ComparisonArea(model: model) }
                        Divider()
                        Filmstrip(model: model)
                    }
                    Divider()
                    EditPanel(model: model)
                }
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard !urls.isEmpty else { return false }
            model.open(urls: urls)
            return true
        }
        .preferredColorScheme(.dark)
        .navigationTitle(model.folder == nil ? "Photon" : model.title)
        .navigationSubtitle(model.openedPhotos?.count == 1 ? (model.folder?.lastPathComponent ?? "") : (model.current?.master.lastPathComponent ?? ""))
        .toolbar {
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
                    .help("Export (⌘E)")
                    .disabled(model.items.isEmpty)
            }
        }
        .sheet(isPresented: $model.exportSheet) { ExportSheet(model: model) }
        .sheet(isPresented: Binding(get: { model.peopleSheetLayer != nil }, set: { if !$0 { model.peopleSheetLayer = nil } })) {
            if let id = model.peopleSheetLayer { PeopleMaskSheet(model: model, layerID: id) }
        }
        .alert("Photon", isPresented: Binding(get: { model.alert != nil }, set: { if !$0 { model.alert = nil } })) {
            Button("OK") { model.alert = nil }
        } message: { Text(model.alert ?? "") }
        .onAppear(perform: installKeyMonitors)
        .onDisappear { monitors.forEach(NSEvent.removeMonitor); monitors = [] }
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
        guard canvasReady, let p = canvasPoint(e) else { return false }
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
            guard canvasReady, !model.showOriginal, model.toolHasBrush, let p = canvasPoint(e) else { return false }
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
        if NSApp.keyWindow?.firstResponder is NSTextView { return false }      // typing in a field
        if model.exportSheet || NSApp.keyWindow?.attachedSheet != nil { return false }
        let mods = e.modifierFlags.intersection([.command, .option, .control])
        guard mods.isEmpty, model.folder != nil else { return false }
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
