import AppKit
import PhotonCore
import SwiftUI

// Filter ▸ Neural Filters…: Photoshop's workspace. The filters with a switch each, the chosen one's settings, a
// preview, and Output to. The ones that wait for a model say which and can't be turned on.

@MainActor final class NeuralWorkspace: NSObject, NSWindowDelegate {
    static private(set) var current: NeuralWorkspace?
    static var isOpen: Bool { current != nil }

    let session: NeuralSession
    private(set) var panel: LiquifyPanel!
    private var monitor: Any?
    private var closing = false
    private var quiet: Bool { CommandLine.arguments.contains("--harness") || AppDelegate.targetScreen != nil }

    static func canOpen(_ doc: DocumentModel?) -> Bool {
        guard let doc, doc.canAddSmartFilter, doc.editsWholePicture else { return false }
        return current == nil && LiquifyWorkspace.current == nil && !VanishingWorkspace.isOpen && !WideAngleWorkspace.isOpen && SmartFilterDialog.current == nil && !SelectAndMask.isOpen
    }

    static func open(in doc: DocumentModel?) {
        guard let doc, canOpen(doc), let id = doc.activeLayerID else {
            if let c = current { c.bringForward() } else { NSSound.beep() }
            return
        }
        guard doc.document.canvas.colorSpace.isGray || DocColorSpace.allCases.contains(doc.document.canvas.colorSpace) else { DocumentSession.shared.alert = NeuralError.mode.localizedDescription; return }
        start(NeuralSession(doc: doc, layer: id, editing: nil))
    }

    /// Double-click its Smart Filter: the settings it was run with.
    static func edit(layer id: UUID, index i: Int, in doc: DocumentModel) {
        guard current == nil, let l = doc.document.layer(id), l.filters.indices.contains(i), l.filters[i].kind == .neural else { NSSound.beep(); return }
        if doc.selectedLayerIDs != [id] { doc.select([id]) }
        guard canOpen(doc) else { NSSound.beep(); return }
        start(NeuralSession(doc: doc, layer: id, editing: l.filters[i].id))
    }

    private static func start(_ s: NeuralSession) {
        if s.doc.transformState.isActive { s.doc.commitTransform() }
        let w = NeuralWorkspace(s)
        current = w
        w.show()
        Task { await s.load() }
    }

    private init(_ s: NeuralSession) {
        session = s
        super.init()
        let p = LiquifyPanel(contentRect: NSRect(x: 0, y: 0, width: 1400, height: 860), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        p.title = "Neural Filters"
        p.isReleasedWhenClosed = false
        p.hidesOnDeactivate = false
        p.isFloatingPanel = false
        p.becomesKeyOnlyIfNeeded = false
        p.appearance = NSAppearance(named: .darkAqua)
        p.minSize = NSSize(width: 980, height: 600)
        p.delegate = self
        p.contentView = NSHostingView(rootView: NeuralView(session: s, ok: { [weak self] in self?.commit() }, cancel: { [weak self] in self?.cancel() }))
        panel = p
    }

    private func show() {
        let docWindow = NSApp.mainWindow ?? NSApp.windows.first { $0.isVisible && !($0 is NSPanel) }
        if let v = (AppDelegate.targetScreen ?? docWindow?.screen ?? NSScreen.main)?.visibleFrame {
            let s = NSSize(width: min(1700, max(panel.minSize.width, v.width * 0.85)), height: min(1050, max(panel.minSize.height, v.height * 0.85)))
            panel.setFrame(NSRect(x: v.midX - s.width / 2, y: v.midY - s.height / 2, width: s.width, height: s.height), display: false)
        }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self, e.window === self.panel else { return e }
            return self.handleKey(e) ? nil : e
        }
        bringForward()
    }

    func bringForward() { if quiet { panel.orderFrontRegardless() } else { panel.makeKeyAndOrderFront(nil) } }

    func commit() { Task { if await session.commit() { close() } } }

    /// Cancel while it runs stops it; the window stays.
    func cancel() { if session.committing { session.stopRunning() } else { close() } }

    private func close() {
        guard !closing else { return }
        closing = true
        session.stopRunning()
        panel.close()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if session.committing { session.stopRunning(); return false }
        return true
    }
    func windowWillClose(_ notification: Notification) {
        closing = true
        session.stopRunning()
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        panel.contentView = nil
        if Self.current === self { Self.current = nil }
        if !quiet, let w = NSApp.windows.first(where: { $0.isVisible && !($0 is NSPanel) }) { w.makeKeyAndOrderFront(nil) }
    }

    /// Every key while the window is open (PSKeys sends the document's here too: it's modal).
    func handleKey(_ e: NSEvent) -> Bool {
        if e.window === panel, panel.firstResponder is NSTextView { return false }
        guard e.type == .keyDown else { return false }
        let ch = (e.charactersIgnoringModifiers ?? "").lowercased()
        if e.modifierFlags.contains(.command) {
            switch ch {
            case "0", "-": session.fit = true
            case "1", "=", "+": session.fit = false
            case "q", "`": return false
            case "w": return e.window !== panel
            default: break
            }
            return true
        }
        switch e.keyCode {
        case 36, 76: commit()
        case 53: cancel()
        default: break
        }
        return true
    }
}
