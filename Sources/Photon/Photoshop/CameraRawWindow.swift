import AppKit
import PhotonCore
import SwiftUI

// Owner: camera raw agent. Filter ▸ Camera Raw Filter… (⇧⌘A): the Develop panels for one image
// layer's settings, with its own preview, OK and Cancel. The window lives in
// Photoshop/CameraRaw/ (CameraRawController, CameraRawView).

@MainActor enum CameraRawWindow {
    /// The open Camera Raw window, if any (only one at a time, as in Photoshop).
    static var controller: CameraRawController?

    static var isOpen: Bool { controller != nil }

    /// True for the Camera Raw window: other windows' key monitors should leave its events alone.
    static func owns(_ window: NSWindow?) -> Bool { window != nil && window === controller?.panel }

    /// Whether the menu item can open it: none is open, and the active layer is an image layer or
    /// one that can become a smart object first (pixel, text or shape).
    static func canOpen(_ doc: DocumentModel?) -> Bool {
        guard let doc, let id = doc.activeLayerID else { return false }
        return controller == nil && (doc.document.cameraRawSettings(of: id) != nil
            || (doc.canConvertForSmartFilters && doc.activeLayer?.canHaveSmartFilters == true))
    }

    /// Filter ▸ Camera Raw Filter… for the document's active layer. A pixel, text or shape layer
    /// becomes a smart object first (asking, as Photoshop does for type), so its settings stay
    /// editable; Cancel in Camera Raw takes that back too.
    static func openForActiveLayer(in doc: DocumentModel?) {
        guard let doc, let id = doc.activeLayerID, canOpen(doc) else { NSSound.beep(); return }
        if doc.document.cameraRawSettings(of: id) != nil { open(layer: id, in: doc); return }
        guard doc.convertForSmartFilters(), let made = doc.activeLayerID else { return }
        open(layer: made, in: doc)
        controller?.converted = true
    }

    /// Opens the Camera Raw window on image layer `layer`'s settings. Not an image layer (or its
    /// photo is missing from the package): a beep. Already open: brings it forward if it's this
    /// layer's, otherwise beeps.
    static func open(layer: UUID, in doc: DocumentModel) {
        if let c = controller {
            if c.layerID == layer, c.doc === doc { c.bringForward() } else { NSSound.beep() }
            return
        }
        guard let l = doc.document.layer(layer), case .image(let content) = l.content else { NSSound.beep(); return }
        var url = LinkedAssets.url(content, package: doc.package)
        // a smart object made of layers: its flattened picture
        if LinkedAssets.hasLayers(url) {
            guard let flat = doc.renderer.flattened(url, stack: content.stackMode) else { NSSound.beep(); return }
            url = flat
        }
        guard FileManager.default.fileExists(atPath: url.path) else {
            NSSound.beep()
            DocumentSession.shared.alert = "The photo of “\(l.name)” is missing from the document."
            return
        }
        let c = CameraRawController(doc: doc, layer: layer, name: l.name, asset: url, settings: content.settings)
        controller = c
        c.show()
    }
}

/// Harness flags (applied in this order):
///   --ps-camera-raw            opens the window for the active image layer. With no document
///                              open (or no image layer), first makes an untitled document of the
///                              library's current photo (a copy goes into the package).
///   --ps-cr-tab edit|presets   --ps-cr-set key=value (repeatable; see `CameraRawHarness.keys`)
///   --ps-cr-rotate cw|ccw      --ps-cr-preset <name>   --ps-cr-wb x,y (white balance eyedropper)
///   --ps-cr-zoom fit|100|<pct> --ps-cr-before   --ps-cr-scroll <panel id> (Edit column)
///   --ps-cr-key esc|return|backslash|h|z|i|cmd-z|cmd-1|cmd-0 (repeatable; posted like real key presses)
///   --snapshot out.png         also writes out.cameraraw.png (the Camera Raw window)
///   --ps-cr-ok | --ps-cr-cancel  closes it; prints the layer's settings and History
extension PSHarness {
    static func cameraRaw(_ a: [String], session: DocumentSession) async {
        guard a.contains("--ps-camera-raw") else { return }
        if session.active.map({ !CameraRawWindow.canOpen($0) }) ?? true {
            if let d = session.active, let img = d.document.allLayers.first(where: { d.document.cameraRawSettings(of: $0.id) != nil }) {
                d.activeLayerID = img.id
            } else if let photo = session.library?.current?.master ?? AppDelegate.model?.current?.master {
                CameraRawHarness.makeDocument(from: photo, session: session)
            }
        }
        guard let doc = session.active else { print("camera-raw: no document"); return }
        CameraRawWindow.openForActiveLayer(in: doc)
        guard let c = CameraRawWindow.controller else { print("camera-raw: didn't open (active layer isn't an image layer)"); return }
        let m = c.session
        for _ in 0..<200 where m.source == nil { try? await Task.sleep(for: .milliseconds(100)) }
        print("camera-raw:", c.panel.title, "screen:", c.panel.screen?.localizedName ?? "?",
              "frame:", c.panel.frame, "key:", c.panel.isKeyWindow, "source:", m.source.map { "\(Int($0.size.width))x\(Int($0.size.height))" } ?? "none")
        if let t = PSHarness.value(a, "--ps-cr-tab").flatMap(CameraRawState.Tab.init(rawValue:)) { c.state.tab = t }
        if !PSHarness.values(a, "--ps-cr-set").isEmpty {
            m.change { e in
                for kv in PSHarness.values(a, "--ps-cr-set") {
                    let p = kv.split(separator: "=").map(String.init)
                    guard p.count == 2, let k = CameraRawHarness.keys[p[0]], let v = Double(p[1]) else { print("camera-raw: unknown --ps-cr-set", kv); continue }
                    e[keyPath: k] = v
                }
            }
        }
        if let r = PSHarness.value(a, "--ps-cr-rotate") { m.rotate(clockwise: r != "ccw") }
        if let name = PSHarness.value(a, "--ps-cr-preset") {
            if let p = (Preset.builtIns + PresetLibrary.shared.presets).first(where: { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) {
                m.change { $0 = p.apply(to: $0) }
            } else { print("camera-raw: no preset named", name) }
        }
        if let wb = PSHarness.value(a, "--ps-cr-wb") {
            let n = wb.split(separator: ",").compactMap { Double($0) }
            if n.count == 2 { m.eyedropper(at: CGPoint(x: n[0], y: n[1])) }
        }
        try? await Task.sleep(for: .milliseconds(300))      // let the window lay out before zooming
        switch PSHarness.value(a, "--ps-cr-zoom") {
        case "fit"?: m.fitOnScreen()
        case "100"?: m.actualPixels()
        case let z?: if let pct = Double(z) { m.setZoom(pct / 100) }
        case nil: break
        }
        if a.contains("--ps-cr-before") { m.showOriginal = true }
        if let panel = PSHarness.value(a, "--ps-cr-scroll") { c.state.scrollTarget = panel }
        try? await Task.sleep(for: .milliseconds(1200))     // render + histogram
        let e = m.edit
        print("camera-raw edit: exposure", e.light.exposure, "temp", e.light.temperature, "tint", e.light.tint,
              "turns", e.quarterTurns, "undo:", m.canUndo, "zoom:", Int(m.effectiveZoom * 100), "before:", m.showOriginal)
        if let out = PSHarness.value(a, "--snapshot") {
            let url = URL(fileURLWithPath: out).deletingPathExtension().appendingPathExtension("cameraraw.png")
            c.snapshot(to: url)
            print("camera-raw snapshot:", url.path)
        }
        let id = c.layerID
        let keys = PSHarness.values(a, "--ps-cr-key")
        for k in keys { CameraRawHarness.press(k, in: c.panel); try? await Task.sleep(for: .milliseconds(150)) }
        if !keys.isEmpty {
            print("camera-raw after keys", keys, "open:", CameraRawWindow.isOpen, "before:", m.showOriginal, "tool:", m.tool.rawValue,
                  "exposure:", m.edit.light.exposure, "zoom:", Int(m.effectiveZoom * 100), "first responder:", c.panel.firstResponder.map { "\(type(of: $0))" } ?? "-")
        }
        if !CameraRawWindow.isOpen {
            if case .image(let ic)? = doc.document.layer(id)?.content {
                print("camera-raw closed by key: layer exposure", ic.settings.light.exposure, "history:", doc.historyLabels)
            }
            return
        }
        if a.contains("--ps-cr-ok") { c.commit() } else if a.contains("--ps-cr-cancel") { c.cancel() } else { return }
        try? await Task.sleep(for: .milliseconds(100))
        if case .image(let ic)? = doc.document.layer(id)?.content {
            print("camera-raw closed:", CameraRawWindow.isOpen ? "still open" : "yes",
                  "layer exposure", ic.settings.light.exposure, "turns", ic.settings.quarterTurns,
                  "size \(ic.pixelWidth)x\(ic.pixelHeight)", "history:", doc.historyLabels)
        }
    }
}

@MainActor enum CameraRawHarness {
    nonisolated(unsafe) static var madePackage: URL?

    /// `--ps-cr-set` keys.
    static let keys: [String: WritableKeyPath<EditSettings, Double>] = [
        "exposure": \.light.exposure, "contrast": \.light.contrast, "highlights": \.light.highlights,
        "shadows": \.light.shadows, "whites": \.light.whites, "blacks": \.light.blacks,
        "texture": \.light.texture, "clarity": \.light.clarity, "dehaze": \.light.dehaze,
        "vibrance": \.light.vibrance, "saturation": \.light.saturation,
        "temperature": \.light.temperature, "tint": \.light.tint,
    ]

    /// Posts a key press (down and up) for the window, through the app's event queue so the
    /// local monitors see it as they would a real one.
    static func press(_ name: String, in w: NSWindow) {
        let cmd = name.hasPrefix("cmd-")
        let key = cmd ? String(name.dropFirst(4)) : name
        let table: [String: (UInt16, String)] = ["esc": (53, "\u{1b}"), "return": (36, "\r"), "backslash": (42, "\\"),
                                                  "h": (4, "h"), "z": (6, "z"), "i": (34, "i"), "1": (18, "1"), "0": (29, "0")]
        guard let (code, chars) = table[key] else { print("camera-raw: unknown key", name); return }
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            if let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: cmd ? .command : [],
                                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil,
                                        characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code) {
                NSApp.postEvent(e, atStart: false)
            }
        }
    }

    /// An untitled document holding one image layer: a copy of `photo` in a new package.
    static func makeDocument(from photo: URL, session: DocumentSession) {
        do {
            let pkg = try DocumentPackage.newUntitled()
            let asset = try pkg.addAsset(copying: photo)
            let src = try SourceImage(url: pkg.assetURL(asset), isRAW: PhotoScanner.rawExtensions.contains(photo.pathExtension.lowercased()))
            let size = Pipeline.outputSize(src, EditSettings())
            let canvas = DocCanvas(width: Int(size.width), height: Int(size.height))
            let layer = DocLayer(.image(ImageContent(assetID: asset, originalName: photo.lastPathComponent,
                                                     pixelWidth: Int(size.width), pixelHeight: Int(size.height),
                                                     transform: .centred(in: canvas))),
                                 name: photo.deletingPathExtension().lastPathComponent)
            let doc = DocumentModel(document: PhotonDocument(canvas: canvas, layers: [layer]), package: pkg, fileURL: nil)
            session.add(doc)
            doc.activeLayerID = layer.id
            // the harness's throwaway package goes when the run ends
            madePackage = pkg.directory
            atexit { if let u = CameraRawHarness.madePackage { try? FileManager.default.removeItem(at: u) } }
            print("camera-raw: made a document of", photo.lastPathComponent, "\(canvas.width)x\(canvas.height)", "in", pkg.directory.path)
        } catch {
            print("camera-raw: couldn't make a document:", error.localizedDescription)
        }
    }
}
