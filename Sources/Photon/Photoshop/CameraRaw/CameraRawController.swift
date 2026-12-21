import AppKit
import MetalKit
import PhotonCore
import SwiftUI

/// The Camera Raw window. A panel, so the document window stays the main window (and the
/// harness's window snapshot keeps finding it), but one that takes key focus like a window.
final class CameraRawPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

/// One open Camera Raw Filter: the window, the single-photo session it edits, and the layer
/// whose settings OK replaces.
@MainActor
final class CameraRawController: NSObject, NSWindowDelegate {
    let doc: DocumentModel
    let layerID: UUID
    let session: LibraryModel
    let state: CameraRawState
    let original: EditSettings
    private(set) var panel: CameraRawPanel!
    private var monitors: [Any] = []
    private var closing = false

    init(doc: DocumentModel, layer id: UUID, name: String, asset url: URL, settings: EditSettings) {
        self.doc = doc
        self.layerID = id
        self.original = settings
        self.session = LibraryModel(editing: url, settings: settings)
        self.state = CameraRawState(layerName: name)
        super.init()
        makePanel()
    }

    /// Automated runs (harness, or PHOTON_WINDOW_SCREEN set) must not take focus.
    private var quiet: Bool { CommandLine.arguments.contains("--harness") || AppDelegate.targetScreen != nil }

    private func makePanel() {
        let p = CameraRawPanel(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 800),
                               styleMask: [.titled, .closable, .resizable, .miniaturizable],
                               backing: .buffered, defer: false)
        p.title = "Camera Raw Filter — \(state.layerName)"
        p.isReleasedWhenClosed = false
        p.hidesOnDeactivate = false
        p.isFloatingPanel = false
        p.becomesKeyOnlyIfNeeded = false
        p.appearance = NSAppearance(named: .darkAqua)
        p.minSize = NSSize(width: 900, height: 560)
        p.delegate = self
        p.contentView = NSHostingView(rootView: CameraRawView(model: session, state: state,
                                                             onCancel: { [weak self] in self?.cancel() },
                                                             onOK: { [weak self] in self?.commit() }))
        panel = p
    }

    func show() {
        // the document window's screen, or with PHOTON_WINDOW_SCREEN set always that screen
        let docWindow = NSApp.mainWindow ?? NSApp.windows.first { $0.isVisible && !($0 is NSPanel) }
        let screen = AppDelegate.targetScreen ?? docWindow?.screen ?? NSScreen.main
        if let v = screen?.visibleFrame {
            let size = NSSize(width: min(1700, max(p.minSize.width, v.width * 0.88)),
                              height: min(1100, max(p.minSize.height, v.height * 0.88)))
            panel.setFrame(NSRect(x: v.midX - size.width / 2, y: v.midY - size.height / 2,
                                  width: size.width, height: size.height), display: false)
        }
        installMonitors()
        let previous = MetalPreview.current
        // no slider's number field takes the keys when the window opens (H, Z, I, \\ are shortcuts)
        panel.initialFirstResponder = panel.contentView
        if quiet { panel.orderFrontRegardless() } else { panel.makeKeyAndOrderFront(nil) }
        panel.makeFirstResponder(panel.contentView)
        // MetalPreview.current names "the" preview for the harness's main-window snapshot; give
        // it back to the document window's preview once ours has been made.
        DispatchQueue.main.async {
            if let prev = previous, prev.view.window != nil, MetalPreview.current?.view.window === self.panel {
                MetalPreview.current = prev
            }
        }
    }

    private var p: CameraRawPanel { panel }

    func bringForward() {
        if quiet { panel.orderFrontRegardless() } else { panel.makeKeyAndOrderFront(nil) }
    }

    // MARK: OK / Cancel

    /// OK: the edited settings go on the layer as one History step; the layer's pixel size
    /// follows if the developed size changed (a turn, a different crop).
    func commit() {
        committed = true
        if session.isChanging { session.endChange() }
        let settings = session.edit
        var size: CGSize?
        if let src = session.source {
            let before = Pipeline.outputSize(src, original), after = Pipeline.outputSize(src, settings)
            if before != after { size = after }
        }
        if doc.document.cameraRawSettings(of: layerID) == nil {
            NSSound.beep()                       // the layer went away meanwhile
        } else if settings != original || size != nil {
            doc.change(label: "Camera Raw Filter") { $0.applyCameraRaw(settings, size: size, to: layerID) }
        }
        close()
    }

    /// The layer was made a smart object just to open here: closing without OK undoes that.
    var converted = false
    private var committed = false

    func cancel() { close() }

    private func close() {
        guard !closing else { return }
        closing = true
        panel.close()                            // windowWillClose tears down
    }

    func windowWillClose(_ notification: Notification) {
        closing = true
        if session.isChanging { session.endChange() }
        if converted, !committed, doc.undoLabel == "Convert to Smart Object" { doc.undo() }
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        panel.contentView = nil                   // let the Metal view and session go
        if CameraRawWindow.controller === self { CameraRawWindow.controller = nil }
        // hand focus back to the document window
        if !quiet, let w = NSApp.windows.first(where: { $0.isVisible && !($0 is NSPanel) }) { w.makeKeyAndOrderFront(nil) }
    }

    // MARK: Keys and trackpad

    /// Local monitors run in no fixed order, so other windows' monitors must leave this window's
    /// events alone (`CameraRawWindow.owns(e.window)`). Keys not handled here go straight to this
    /// window, past the other monitors; command keys still reach the menus.
    private func installMonitors() {
        let keys = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] e in
            self?.handleKey(e) ?? e
        }
        let pointer = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .magnify]) { [weak self] e in
            self?.handlePointer(e) ?? e
        }
        monitors = [keys as Any, pointer as Any].compactMap { $0 }
    }

    private var editingText: Bool { panel.firstResponder is NSTextView }

    private func handleKey(_ e: NSEvent) -> NSEvent? {
        guard e.window === panel else { return e }
        let down = e.type == .keyDown
        let mods = e.modifierFlags.intersection([.command, .option, .control])
        let ch = e.charactersIgnoringModifiers?.lowercased() ?? ""
        if mods.contains(.command) {
            guard down else { return e }
            let shift = e.modifierFlags.contains(.shift)
            switch ch {
            case "z": if shift { session.redoLast() } else { session.undoLast() }
            case "0": if mods.contains(.option) { session.actualPixels() } else { session.fitOnScreen() }
            case "1": session.actualPixels()
            case "=", "+": session.zoomStep(1)
            case "-": session.zoomStep(-1)
            case "w", ".": cancel()
            default: return e                    // menus (⌘Q, ⌘C in a field…) as usual
            }
            return nil
        }
        if editingText || !mods.isEmpty { return passOn(e) }
        switch e.keyCode {
        case 53:                                 // esc
            if down {
                if session.pendingPick != nil { session.pendingPick = nil } else { cancel() }
            }
            return nil
        case 36, 76:                             // return / enter
            if down { commit() }
            return nil
        case 49:                                 // space: hold for the hand
            if session.spaceHand != down {
                session.spaceHand = down
                (down ? NSCursor.openHand : NSCursor.arrow).set()
            }
            return nil
        default: break
        }
        guard down else { return passOn(e) }
        switch ch {
        case "\\", "p": session.showOriginal.toggle()
        case "h": session.tool = .hand
        case "z": session.tool = .zoom
        case "i": session.tool = .eyedropper
        default: return passOn(e)
        }
        return nil
    }

    /// Delivers a key straight to this window, past the document window's monitors.
    private func passOn(_ e: NSEvent) -> NSEvent? {
        panel.sendEvent(e)
        return nil
    }

    private func handlePointer(_ e: NSEvent) -> NSEvent? {
        guard e.window === panel, session.source != nil, let p = canvasPoint(e) else { return e }
        switch e.type {
        case .magnify:
            session.zoom(by: 1 + e.magnification, anchor: p)
        case .scrollWheel:
            let precise = e.hasPreciseScrollingDeltas
            if !e.modifierFlags.intersection([.option, .command]).isEmpty {
                let d = e.scrollingDeltaY == 0 ? e.scrollingDeltaX : e.scrollingDeltaY
                session.zoom(by: exp(d * (precise ? 0.01 : 0.1)), anchor: p)
            } else {
                let k: CGFloat = precise ? 1 : 12
                session.panBy(e.scrollingDeltaX * k, e.scrollingDeltaY * k)
            }
        default: return e
        }
        return nil
    }

    /// This window's Metal preview.
    var metalView: MTKView? {
        MetalPreview.owners.keyEnumerator().allObjects.compactMap { $0 as? MTKView }
            .first { $0.window === panel && MetalPreview.owners.object(forKey: $0) === session }
    }

    /// Where an event lands in the preview (view points, top-left origin); nil outside it.
    private func canvasPoint(_ e: NSEvent) -> CGPoint? {
        guard let v = metalView else { return nil }
        let p = v.convert(e.locationInWindow, from: nil)
        guard v.bounds.contains(p) else { return nil }
        return CGPoint(x: p.x, y: v.isFlipped ? p.y : v.bounds.height - p.y)
    }

    // MARK: Snapshot (harness)

    /// The window's controls with the Metal preview composed underneath (cacheDisplay can't see Metal).
    func snapshot(to url: URL) {
        guard let view = panel.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        var output = rep.cgImage
        if let mtk = metalView, let coord = mtk.delegate as? MetalPreview.Coordinator, let ui = rep.cgImage {
            let backing = CGFloat(rep.pixelsWide) / view.bounds.width
            let r = mtk.convert(mtk.bounds, to: view)
            let size = CGSize(width: r.width * backing, height: r.height * backing)
            let frame = coord.compose(drawableSize: size, backing: backing)
            if let cg = CIContext().createCGImage(frame, from: frame.extent),
               let ctx = CGContext(data: nil, width: rep.pixelsWide, height: rep.pixelsHigh, bitsPerComponent: 8, bytesPerRow: 0,
                                   space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
                let y = view.isFlipped ? view.bounds.height - r.maxY : r.minY
                ctx.draw(cg, in: CGRect(x: r.minX * backing, y: y * backing, width: size.width, height: size.height))
                ctx.setBlendMode(.lighten)
                ctx.draw(ui, in: CGRect(x: 0, y: 0, width: rep.pixelsWide, height: rep.pixelsHigh))
                output = ctx.makeImage()
            }
        }
        if let output { try? NSBitmapImageRep(cgImage: output).representation(using: .png, properties: [:])?.write(to: url) }
    }
}
