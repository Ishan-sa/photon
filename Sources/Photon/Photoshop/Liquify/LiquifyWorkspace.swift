import AppKit
import PhotonCore
import SwiftUI
import UniformTypeIdentifiers

// Owner: Liquify agent. Filter ▸ Liquify… (⇧⌘X): Photoshop's Liquify workspace in a large window of
// its own: the tool strip on the left, the preview (its own zoom and pan) in the middle, the
// Properties on the right. OK puts the mesh on the layer as a Liquify smart filter (one History
// step); double-clicking that filter's row reopens the workspace with its mesh. Cancel changes
// nothing. ⌘Z / ⇧⌘Z undo and redo inside the workspace.

/// A panel, so the document window stays the main window, but one that takes key focus.
final class LiquifyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

@MainActor final class LiquifyWorkspace: NSObject, NSWindowDelegate {
    /// The open workspace (one at a time; it's modal in Photoshop).
    static var current: LiquifyWorkspace?
    static var isOpen: Bool { current != nil }
    static func owns(_ w: NSWindow?) -> Bool { w != nil && w === current?.panel }

    let model: LiquifyModel
    /// The document whose alpha channel or layer mask this is, when `model` works on its greys as a
    /// picture of their own (Channels/): OK changes them for good.
    private var greys: DocumentModel?
    private(set) var panel: LiquifyPanel!
    private var monitors: [Any] = []
    private var closing = false

    private var quiet: Bool { CommandLine.arguments.contains("--harness") || AppDelegate.targetScreen != nil }

    /// Filter ▸ Liquify…: a new Liquify on the active layer.
    static func canOpen(_ doc: DocumentModel?) -> Bool {
        (doc?.canAddSmartFilter == true || doc?.greyTargets.isEmpty == false) && current == nil && VanishingWorkspace.current == nil && !WideAngleWorkspace.isOpen && !NeuralWorkspace.isOpen && SmartFilterDialog.current == nil && !SelectAndMask.isOpen
    }

    static func open(in doc: DocumentModel?) {
        guard let doc, canOpen(doc), let l = doc.activeLayer ?? doc.document.layers.last else {
            if let c = current { c.bringForward() } else { NSSound.beep() }
            return
        }
        guard !doc.greyTargets.isEmpty else { show(LiquifyModel(doc: doc, layer: l, editIndex: nil)); return }
        if let id = doc.greyMask, let m = doc.document.layer(id), m.locks.all {
            DocumentSession.shared.alert = "Could not use Liquify because the layer “\(m.name)” is locked."
            return
        }
        guard let work = ChannelFilter(doc)?.work, let g = work.activeLayer else { NSSound.beep(); return }
        work.selection = doc.selection
        show(LiquifyModel(doc: work, layer: g, editIndex: nil), greys: doc)
    }

    /// Double-click a Liquify filter's row: the workspace with its mesh.
    static func edit(layer id: UUID, index i: Int, in doc: DocumentModel) {
        guard current == nil, let l = doc.document.layer(id), l.filters.indices.contains(i), l.filters[i].kind == .liquify else {
            NSSound.beep(); return
        }
        if doc.selectedLayerIDs != [id] { doc.select([id]) }
        show(LiquifyModel(doc: doc, layer: l, editIndex: i))
    }

    private static func show(_ m: LiquifyModel, greys: DocumentModel? = nil) {
        let w = LiquifyWorkspace(model: m)
        w.greys = greys
        if let greys { w.panel.title = "Liquify (\(greys.greyTargetName))" }
        current = w
        w.show()
        Task { await m.load() }
    }

    private init(model: LiquifyModel) {
        self.model = model
        super.init()
        let p = LiquifyPanel(contentRect: NSRect(x: 0, y: 0, width: 1400, height: 900),
                             styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        p.title = model.title
        p.isReleasedWhenClosed = false
        p.hidesOnDeactivate = false
        p.isFloatingPanel = false
        p.becomesKeyOnlyIfNeeded = false
        p.appearance = NSAppearance(named: .darkAqua)
        p.minSize = NSSize(width: 900, height: 600)
        p.delegate = self
        p.contentView = NSHostingView(rootView: LiquifyView(model: model,
                                                           ok: { [weak self] in self?.commit() },
                                                           cancel: { [weak self] in self?.cancel() }))
        panel = p
    }

    func show() {
        let docWindow = NSApp.mainWindow ?? NSApp.windows.first { $0.isVisible && !($0 is NSPanel) }
        let screen = AppDelegate.targetScreen ?? docWindow?.screen ?? NSScreen.main
        if let v = screen?.visibleFrame {
            let size = NSSize(width: min(1800, max(panel.minSize.width, v.width * 0.9)),
                              height: min(1150, max(panel.minSize.height, v.height * 0.9)))
            panel.setFrame(NSRect(x: v.midX - size.width / 2, y: v.midY - size.height / 2, width: size.width, height: size.height), display: false)
        }
        installMonitors()
        if quiet { panel.orderFrontRegardless() } else { panel.makeKeyAndOrderFront(nil) }
    }

    func bringForward() { if quiet { panel.orderFrontRegardless() } else { panel.makeKeyAndOrderFront(nil) } }

    // MARK: OK / Cancel

    /// OK: a new Liquify filter on top of the layer's stack, or the edited one's new mesh.
    func commit() {
        model.strokeEnded()
        model.commitRevert()
        let doc = model.doc, id = model.layerID, mesh = model.mesh
        LiquifyModel.rememberLast(mesh)
        if let i = model.editIndex {
            if let l = doc.document.layer(id), l.filters.indices.contains(i), l.filters[i].kind == .liquify {
                if l.filters[i].liquify != mesh {
                    doc.change(label: "Edit Liquify") { $0.update(id) { $0.filters[i].liquify = mesh } }
                }
            } else { NSSound.beep() }
        } else if doc.document.layer(id) != nil {
            var f = SmartFilter(.liquify)
            f.liquify = mesh
            if let greys { greys.filterAlphas(f) } else { doc.addSmartFilter(f, to: id) }
        } else { NSSound.beep() }
        close()
    }

    /// Cancel; with ⌥ held it's Reset (back to how Liquify opened, still open), as in Photoshop.
    func cancel() {
        model.strokeEnded()
        if model.revertBase != nil { model.cancelRevert(); return }
        if model.altDown { model.reset(); return }
        close()
    }

    private func close() {
        guard !closing else { return }
        closing = true
        panel.close()
    }

    func windowWillClose(_ notification: Notification) {
        closing = true
        model.strokeEnded()
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        panel.contentView = nil
        if Self.current === self { Self.current = nil }
        if !quiet, let w = NSApp.windows.first(where: { $0.isVisible && !($0 is NSPanel) }) { w.makeKeyAndOrderFront(nil) }
    }

    // MARK: Keys

    /// This window's keys, before the menus. Photoshop mode's own handler (PSKeys) also sends every
    /// key here while Liquify is open, so the document underneath never sees them (it's modal).
    private func installMonitors() {
        let keys = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { [weak self] e in
            guard let self, e.window === self.panel else { return e }
            return self.handleKey(e) ? nil : e
        }
        monitors = [keys as Any].compactMap { $0 }
    }

    func handleKey(_ e: NSEvent) -> Bool {
        let m = model
        if e.type == .flagsChanged {
            m.altDown = e.modifierFlags.contains(.option)
            m.ctrlDown = e.modifierFlags.contains(.control)
            return false
        }
        let down = e.type == .keyDown
        if e.window === panel, panel.firstResponder is NSTextView { return false }   // typing in a Properties field
        let mods = e.modifierFlags.intersection([.command, .option, .control])
        let shift = e.modifierFlags.contains(.shift)
        if e.keyCode == 49 {                                               // space: hold for the hand
            m.spaceHand = down
            return true
        }
        guard down else { return false }
        let ch = (e.charactersIgnoringModifiers ?? "").lowercased()
        if mods.contains(.command) {
            switch ch {
            case "z":
                if mods.contains(.option) { m.undo() } else if shift { m.redo() } else { m.undo() }
            case "=", "+": m.zoomStep(1)
            case "-": m.zoomStep(-1)
            case "0": m.fit()
            case "1": m.setZoom(1 / PSView.backing)
            case "q", "h", "`": return false                               // quit, hide, window cycling
            case "w": return e.window !== panel                            // ⌘W closes Liquify (Cancel), never the document
            default: break
            }
            return true
        }
        switch e.keyCode {
        case 36, 76: commit(); return true                                 // Return: OK
        case 53: cancel(); return true                                      // Esc: Cancel
        default: break
        }
        switch ch {
        case "[": m.brush.size = max(1, (m.brush.size / 1.15).rounded())
        case "]": m.brush.size = min(15000, (m.brush.size * 1.15).rounded())
        default:
            if let c = ch.first, ch.count == 1, let t = LiquifyTool.allCases.first(where: { $0.key == c }) { m.tool = t }
        }
        return true
    }

    // MARK: Load Mesh Options

    /// Load Mesh…: a .photonmesh file (LiquifyMeshFile), stretched to this layer.
    func chooseMeshToLoad() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [UTType(filenameExtension: LiquifyMeshFile.fileExtension) ?? .json]
        p.allowsMultipleSelection = false
        p.message = "Load a Liquify mesh"
        p.beginSheetModal(for: panel) { [weak self] r in
            guard r == .OK, let url = p.url, let self else { return }
            do { try self.model.loadMesh(from: url) } catch { self.alert(error) }
        }
    }

    /// Save Mesh…: the distortion as a .photonmesh file.
    func chooseWhereToSaveMesh() {
        let p = NSSavePanel()
        p.allowedContentTypes = [UTType(filenameExtension: LiquifyMeshFile.fileExtension) ?? .json]
        p.nameFieldStringValue = "\(model.layerName) Liquify.\(LiquifyMeshFile.fileExtension)"
        p.beginSheetModal(for: panel) { [weak self] r in
            guard r == .OK, let url = p.url, let self else { return }
            do { try self.model.saveMesh(to: url) } catch { self.alert(error) }
        }
    }

    private func alert(_ error: Error) {
        let a = NSAlert(error: error)
        a.beginSheetModal(for: panel)
    }

    // MARK: Harness

    func snapshot(to url: URL) {
        guard let v = panel.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }
}
