import AppKit
import PhotonCore
import SwiftUI

// Filter ▸ Vanishing Point… (⌥⌘V): Photoshop's window. Planes are put on the picture, and what is stamped,
// painted, copied or pasted on them follows their perspective. OK puts the changed pixels in the active
// pixel layer, or on a new one above when that isn't one, and keeps the planes in the document.

@MainActor final class VanishingWorkspace: NSObject, NSWindowDelegate {
    static var current: VanishingWorkspace?
    static var isOpen: Bool { current != nil }

    let model: VanishingModel
    private(set) var panel: LiquifyPanel!
    private var monitor: Any?
    private var closing = false
    private var quiet: Bool { CommandLine.arguments.contains("--harness") || AppDelegate.targetScreen != nil }

    static func canOpen(_ doc: DocumentModel?) -> Bool {
        guard let doc, !doc.document.layers.isEmpty else { return false }
        return current == nil && LiquifyWorkspace.current == nil && !WideAngleWorkspace.isOpen && !NeuralWorkspace.isOpen && SmartFilterDialog.current == nil && !SelectAndMask.isOpen
    }

    static func open(in doc: DocumentModel?) {
        guard let doc, canOpen(doc) else {
            if let c = current { c.bringForward() } else { NSSound.beep() }
            return
        }
        if doc.transformState.isActive { doc.commitTransform() }
        let w = VanishingWorkspace(VanishingModel(doc: doc))
        current = w
        w.show()
        Task { await w.model.load() }
    }

    private init(_ m: VanishingModel) {
        model = m
        super.init()
        let p = LiquifyPanel(contentRect: NSRect(x: 0, y: 0, width: 1400, height: 900), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        p.title = "Vanishing Point"
        p.isReleasedWhenClosed = false
        p.hidesOnDeactivate = false
        p.isFloatingPanel = false
        p.becomesKeyOnlyIfNeeded = false
        p.appearance = NSAppearance(named: .darkAqua)
        p.minSize = NSSize(width: 900, height: 600)
        p.delegate = self
        p.contentView = NSHostingView(rootView: VanishingView(model: m, ok: { [weak self] in self?.commit() }, cancel: { [weak self] in self?.cancel() }))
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
        guard let e = model.engine, !model.busy else { return }
        model.busy = true
        Task { if await finish(e) { close() } else { model.busy = false } }
    }

    private func finish(_ e: VanishingPoint) async -> Bool {
        let doc = model.doc, d = doc.document, id = model.layerID, r = doc.renderer
        let out = await Task.detached(priority: .userInitiated) { () -> Result<PhotonDocument, Error> in
            Result { var n = d; try e.commit(to: &n, active: id, renderer: r); return n }
        }.value
        guard case .success(let n) = out else {
            if case .failure(let err) = out { if quiet { print("vanishing point:", err.localizedDescription) } else { NSAlert(error: err).runModal() } }
            return false
        }
        guard n != d else { return true }
        doc.change(label: "Vanishing Point") { $0 = n }
        if let new = n.allLayers.first(where: { l in d.layer(l.id) == nil }) { doc.select([new.id]) }
        return true
    }

    /// Cancel; with ⌥ it's Reset.
    func cancel() {
        guard !model.busy else { return }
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
        if e.window is NSColorPanel { return false }
        if e.type == .flagsChanged {
            m.altDown = e.modifierFlags.contains(.option)
            m.commandDown = e.modifierFlags.contains(.command)
            return false
        }
        if e.window === panel, panel.firstResponder is NSTextView { return false }
        let down = e.type == .keyDown, mods = e.modifierFlags.intersection([.command, .option, .control]), shift = e.modifierFlags.contains(.shift)
        let ch = (e.charactersIgnoringModifiers ?? "").lowercased()
        if e.keyCode == 49 { m.spaceHand = down; return true }
        if ch == "x", mods.isEmpty { if !e.isARepeat { m.closeUp(down) }; return true }
        guard down else { return false }
        guard !m.busy else { return true }
        if mods.contains(.command) {
            switch ch {
            case "z": if shift { m.redo() } else { m.undo() }
            case "v": if let img = PSClipboard.own(PSClipboard.pasteboard) ?? DocumentSession.pasteboardImage(PSClipboard.pasteboard) { m.paste(img) } else { NSSound.beep() }
            case "d": m.deselect()
            case "h": m.showEdges.toggle()
            case "=", "+": m.zoomStep(1)
            case "-": m.zoomStep(-1)
            case "0": m.fit()
            case "1": m.setZoom(1 / PSView.backing)
            case "q", "`": return false
            case "w": return e.window !== panel
            default: break
            }
            return true
        }
        let step: CGFloat = shift ? 10 : 1
        switch e.keyCode {
        case 36, 76: commit(); return true
        case 53: if m.nodes.isEmpty { cancel() } else { m.nodes = [] }; return true
        case 51, 117: m.delete(); return true
        case 123: m.nudge(-step, 0); return true
        case 124: m.nudge(step, 0); return true
        case 125: m.nudge(0, step); return true
        case 126: m.nudge(0, -step); return true
        default: break
        }
        switch ch {
        case "[", "{": m.stepBrush(false, hardness: shift)
        case "]", "}": m.stepBrush(true, hardness: shift)
        default: if let c = ch.first, ch.count == 1, let t = VanishingTool.allCases.first(where: { $0.key == c }) { m.tool = t }
        }
        return true
    }

    func snapshot(to url: URL) {
        guard let v = panel.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }
}
