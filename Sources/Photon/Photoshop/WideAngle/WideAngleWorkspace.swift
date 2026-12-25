import AppKit
import PhotonCore
import SwiftUI

// Filter ▸ Adaptive Wide Angle… (⌥⇧⌘A): Photoshop's window. Constraints drawn along what should be straight make it so,
// and the rest of the picture keeps its shapes. OK puts it on the layer as a smart filter (one History step);
// double-clicking the filter's row opens the window again with its constraints.

@MainActor final class WideAngleWorkspace: NSObject, NSWindowDelegate {
    static var current: WideAngleWorkspace?
    static var isOpen: Bool { current != nil }

    let model: WideAngleModel
    private(set) var panel: LiquifyPanel!
    private var monitor: Any?
    private var closing = false
    private var quiet: Bool { CommandLine.arguments.contains("--harness") || AppDelegate.targetScreen != nil }

    static func canOpen(_ doc: DocumentModel?) -> Bool {
        doc?.canAddSmartFilter == true && current == nil && LiquifyWorkspace.current == nil && !VanishingWorkspace.isOpen && !NeuralWorkspace.isOpen && SmartFilterDialog.current == nil && !SelectAndMask.isOpen
    }

    static func open(in doc: DocumentModel?) {
        guard let doc, canOpen(doc), let l = doc.activeLayer else {
            if let c = current { c.bringForward() } else { NSSound.beep() }
            return
        }
        show(WideAngleModel(doc: doc, layer: l, editIndex: nil))
    }

    static func edit(layer id: UUID, index i: Int, in doc: DocumentModel) {
        guard current == nil, let l = doc.document.layer(id), l.filters.indices.contains(i), l.filters[i].kind == .adaptiveWideAngle else { NSSound.beep(); return }
        if doc.selectedLayerIDs != [id] { doc.select([id]) }
        show(WideAngleModel(doc: doc, layer: l, editIndex: i))
    }

    private static func show(_ m: WideAngleModel) {
        if m.doc.transformState.isActive { m.doc.commitTransform() }
        let w = WideAngleWorkspace(m)
        current = w
        w.show()
        Task { await m.load() }
    }

    private init(_ m: WideAngleModel) {
        model = m
        super.init()
        let p = LiquifyPanel(contentRect: NSRect(x: 0, y: 0, width: 1400, height: 900), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        p.title = "Adaptive Wide Angle"
        p.isReleasedWhenClosed = false
        p.hidesOnDeactivate = false
        p.isFloatingPanel = false
        p.becomesKeyOnlyIfNeeded = false
        p.appearance = NSAppearance(named: .darkAqua)
        p.minSize = NSSize(width: 900, height: 600)
        p.delegate = self
        p.contentView = NSHostingView(rootView: WideAngleView(model: m, ok: { [weak self] in self?.commit() }, cancel: { [weak self] in self?.cancel() }))
        panel = p
    }

    private func show() {
        let docWindow = NSApp.mainWindow ?? NSApp.windows.first { $0.isVisible && !($0 is NSPanel) }
        if let v = (AppDelegate.targetScreen ?? docWindow?.screen ?? NSScreen.main)?.visibleFrame {
            let s = NSSize(width: min(1800, max(panel.minSize.width, v.width * 0.9)), height: min(1150, max(panel.minSize.height, v.height * 0.9)))
            panel.setFrame(NSRect(x: v.midX - s.width / 2, y: v.midY - s.height / 2, width: s.width, height: s.height), display: false)
        }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { [weak self] e in
            guard let self, e.window === self.panel else { return e }
            return self.handleKey(e) ? nil : e
        }
        bringForward()
    }

    func bringForward() { if quiet { panel.orderFrontRegardless() } else { panel.makeKeyAndOrderFront(nil) } }

    // MARK: OK / Cancel

    func commit() {
        guard model.loaded else { return }
        let doc = model.doc, id = model.layerID, f = model.filter
        if let i = model.editIndex {
            if let l = doc.document.layer(id), l.filters.indices.contains(i), l.filters[i].kind == .adaptiveWideAngle {
                if l.filters[i].values != f.values || l.filters[i].wideAngle != f.wideAngle {
                    doc.change(label: "Edit Adaptive Wide Angle") { $0.update(id) { $0.filters[i].values = f.values; $0.filters[i].wideAngle = f.wideAngle } }
                }
            } else { NSSound.beep() }
        } else { doc.addSmartFilter(f, to: id) }
        close()
    }

    /// Cancel; with ⌥ it's Reset.
    func cancel() {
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
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        panel.contentView = nil
        if Self.current === self { Self.current = nil }
        if !quiet, let w = NSApp.windows.first(where: { $0.isVisible && !($0 is NSPanel) }) { w.makeKeyAndOrderFront(nil) }
    }

    // MARK: Keys

    /// Every key while the window is open (PSKeys sends the document's here too: it's modal).
    func handleKey(_ e: NSEvent) -> Bool {
        let m = model
        if e.type == .flagsChanged { m.altDown = e.modifierFlags.contains(.option); return false }
        if e.window === panel, panel.firstResponder is NSTextView { return false }
        let down = e.type == .keyDown, mods = e.modifierFlags.intersection([.command, .option, .control]), shift = e.modifierFlags.contains(.shift)
        let ch = (e.charactersIgnoringModifiers ?? "").lowercased()
        if e.keyCode == 49 { m.spaceHand = down; return true }
        guard down else { return false }
        if mods.contains(.command) {
            switch ch {
            case "z": if shift { m.redo() } else { m.undo() }
            case "=", "+": m.zoomStep(1)
            case "-": m.zoomStep(-1)
            case "0": m.fit()
            case "1": m.setZoom(1 / PSView.backing)
            case "q", "h", "`": return false
            case "w": return e.window !== panel
            default: break
            }
            return true
        }
        switch e.keyCode {
        case 36, 76: if m.corners.isEmpty { commit() } else { m.closePolygon() }; return true
        case 53: if m.corners.isEmpty { cancel() } else { m.corners = [] }; return true
        case 51, 117: if m.corners.isEmpty { m.delete() } else { m.corners.removeLast() }; return true
        default: break
        }
        switch ch {
        case "p": m.preview.toggle()
        case "w": m.showConstraints.toggle()
        case "e": m.showMesh.toggle()
        default: if let c = ch.first, ch.count == 1, let t = WideAngleTool.allCases.first(where: { $0.key == c }) { m.tool = t }
        }
        return true
    }

    func snapshot(to url: URL) {
        guard let v = panel.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }
}
