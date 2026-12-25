import AppKit
import PhotonCore
import SwiftUI

// Owner: chrome agent. The Photoshop-mode window: document tabs, options bar, tool bar, canvas,
// docks, status bar, start screen. ContentView shows this in Photoshop mode. The pieces live in
// Photoshop/Chrome/.

/// Photoshop mode, laid out like Photoshop: options bar across the top; tool bar | (tabs, canvas,
/// status bar) | panels. With no document open it's the start screen.
struct PhotoshopWorkspace: View {
    @Bindable var library: LibraryModel
    @Bindable var session: DocumentSession
    private var ws: WorkspaceController { .shared }

    var body: some View {
        GeometryReader { g in
            if session.hasDocuments {
                workspace(size: g.size)
            } else {
                PSStartScreen(session: session)
            }
        }
        .background(PSLook.deep)
        .overlay { SelectAndMaskOverlay() }                // select-and-mask agent: the workspace takes the window
        .overlay { ContentAwareOverlay() }                 // content-aware agent: Content-Aware Fill workspace, Scale bar
        .background { SettingsBridge() }                   // the way to Settings for the Generative dialogs
        .onAppear { PathTools.registerOptions() }
        .sheet(item: $session.sheet) { PSSheetView(sheet: $0, session: session) }
        .alert("Photon", isPresented: Binding(get: { session.alert != nil }, set: { if !$0 { session.alert = nil } })) {
            Button("OK") { session.alert = nil }
        } message: { Text(session.alert ?? "") }
        .onChange(of: session.tool) { _, t in
            if let gi = PSTool.groups.firstIndex(of: t.group) { session.groupChoice[gi] = t }
            // picking another tool applies Free Transform, as in Photoshop
            if let d = session.active, d.transformState.isActive { d.commitTransform() }
            PSCropToolHandler.toolChanged(to: t, session: session)
            PerspectiveCropToolHandler.toolChanged(to: t, session: session)
        }
    }

    private func workspace(size: CGSize) -> some View {
        let toolBar = ws.showsToolBar
        let left = ws.showsDock(.left), right = ws.showsDock(.right)
        let handles: CGFloat = (left ? 5 : 0) + (right ? 5 : 0)
        let widths = ws.layout.dockWidths(available: Double(size.width - (toolBar ? PSLook.toolBarWidth + 1 : 0) - handles),
                                          leftShown: left, rightShown: right)
        return VStack(spacing: 0) {
            if ws.showsOptionsBar {
                PSOptionsBar(session: session)
                Rectangle().fill(PSLook.line).frame(height: 1)
            }
            HStack(spacing: 0) {
                if toolBar {
                    PSToolBar(session: session).zIndex(1)
                    Rectangle().fill(PSLook.line).frame(width: 1)
                }
                if left {
                    PSDockView(side: .left, width: widths.left, library: library, session: session)
                    DockResizeHandle(side: .left, width: widths.left).zIndex(2)
                }
                VStack(spacing: 0) {
                    PSTabBar(session: session)
                    if let doc = session.active {
                        DocCanvasView(doc: doc, session: session)
                            .id(doc.id)
                            .dropDestination(for: URL.self) { urls, loc in
                                let urls = PresetFiles.take(urls)
                                guard !urls.isEmpty else { return true }
                                session.place(urls, into: doc, at: doc.mapping.toCanvas(loc))
                                return true
                            }
                        Rectangle().fill(PSLook.line).frame(height: 1)
                        PSStatusBar(doc: doc)
                        if ws.showsTimeline {
                            Rectangle().fill(PSLook.line).frame(height: 1)
                            TimelinePanel(doc: doc).id(ObjectIdentifier(doc))
                        }
                        if ws.showsMeasurementLog {
                            Rectangle().fill(PSLook.line).frame(height: 1)
                            MeasurementLogPanel(doc: doc)
                        }
                    }
                }
                .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
                .clipped()
                .zIndex(-1)
                if right {
                    DockResizeHandle(side: .right, width: widths.right).zIndex(2)
                    PSDockView(side: .right, width: widths.right, library: library, session: session)
                }
            }
        }
        .frame(width: size.width, height: size.height)
        .coordinateSpace(.named(WorkspaceController.space))
        .background { CoordinateAnchor { ws.anchors.add($0) } }
        .overlay { PanelDragOverlay() }
        .onPreferenceChange(PanelFrameKey.self) { v in MainActor.assumeIsolated { ws.cardFrames = v } }
        .onPreferenceChange(DockFrameKey.self) { v in MainActor.assumeIsolated { ws.dockFrames = v } }
    }
}

/// Eyedropper (I): sets the foreground colour from the composite (⌥: the background colour).
final class EyedropperToolHandler: CanvasToolHandler {
    static let shared = EyedropperToolHandler()

    func down(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) { sample(e, doc, session) }
    func drag(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) { sample(e, doc, session) }
    func up(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {}

    private func sample(_ e: CanvasEvent, _ doc: DocumentModel, _ session: DocumentSession) {
        guard let c = DocCanvasNSView.sample(doc, at: e.point) else { return }
        if e.modifiers.contains(.option) { session.background = c } else { session.foreground = c }
    }

    var cursor: NSCursor { PSCursors.cursor(.eyedropper) }

    /// The eyedropper, hot spot at its tip (bottom left); Caps Lock: precise.
    func cursor(_ c: CanvasCursorContext, doc: DocumentModel, session: DocumentSession) -> NSCursor {
        c.standard(.eyedropper)
    }
}

/// The sheet for `session.sheet` (each view comes from the feature that owns it).
struct PSSheetView: View {
    let sheet: PSSheet
    @Bindable var session: DocumentSession
    var body: some View {
        switch sheet {
        case .newDocument: NewDocumentSheet(session: session)
        case .imageSize: if let d = session.active { ImageSizeSheet(doc: d) }
        case .canvasSize: if let d = session.active { CanvasSizeSheet(doc: d) }
        case .rotateArbitrary: if let d = session.active { RotateCanvasSheet(doc: d) }
        case .exportAs: if let d = session.active { DocExportSheet(doc: d) }
        case .exportLayers(let ids): if let d = session.active { DocExportSheet(doc: d, layers: ids) }
        case .layerStyle(let id): if let d = session.active { LayerStyleSheet(doc: d, layerID: id) }
        case .colorPicker(let fg): PSColorPickerSheet(session: session, foreground: fg)
        case .colorRange: if let d = session.active { ColorRangeSheet(doc: d) }
        case .focusArea: if let d = session.active { FocusAreaSheet(doc: d) }
        case .modifySelection(let k): if let d = session.active { ModifySelectionSheet(doc: d, kind: k) }
        }
    }
}

extension PSHarness {
    /// Chrome flags:
    ///   --ps-tool <rawValue>          select a tool (e.g. brush, zoom, eyedropper)
    ///   --ps-test-doc WxH             a hand-built document (fill + gradient + adjustment), repeatable
    ///   --ps-zoom <percent>           zoom the active document (fit = "fit")
    ///   --ps-view-rotate <degrees>    turn the view
    ///   --ps-sample x,y               eyedropper at a canvas point (prints the colour)
    ///   --ps-dump-menus               print the menu bar's menus and items
    ///   --ps-keys v,shift+m,],x,d     type keys through the app's key handling (prints tool, colours, brush)
    ///   --ps-switch-mode <mode>       switch mode at the end (documents stay open)
    static func chrome(_ a: [String], session: DocumentSession) async {
        for spec in values(a, "--ps-test-doc") {
            let n = spec.split(separator: "x").compactMap { Int($0) }
            session.add(testDocument(width: n.first ?? 1600, height: n.count > 1 ? n[1] : 1000, index: session.documents.count))
        }
        if let raw = value(a, "--ps-tool") {
            if let t = PSTool(rawValue: raw) { session.tool = t } else { print("ps-tool: unknown", raw) }
        }
        if a.contains("--ps-test-doc") || value(a, "--ps-zoom") != nil || value(a, "--ps-view-rotate") != nil {
            try? await Task.sleep(for: .milliseconds(400))          // let the canvas lay out first
        }
        if let d = session.active {
            if let z = value(a, "--ps-zoom") {
                if z == "fit" { d.fitOnScreen() } else if let p = Double(z) { d.setZoom(p / 100) }
            }
            if let r = value(a, "--ps-view-rotate").flatMap(Double.init) { d.setViewRotation(r * .pi / 180) }
            if let s = value(a, "--ps-sample") {
                let n = s.split(separator: ",").compactMap { Double($0) }
                if n.count == 2 {
                    let p = CGPoint(x: n[0], y: n[1])
                    EyedropperToolHandler.shared.down(CanvasEvent(point: p, viewPoint: d.mapping.toView(p), modifiers: []), doc: d, session: session)
                    print("ps-sample:", session.foreground)
                }
            }
            print("ps-view: zoom", d.zoomLabel, "scale", d.viewScale, "view", d.viewSize, "rotation", d.viewRotationDegrees)
        }
        if let keys = value(a, "--ps-keys") {
            for k in keys.split(separator: ",").map(String.init) { await typeKey(k) }
            try? await Task.sleep(for: .milliseconds(200))
            print("ps-keys:", keys, "tool:", session.tool.rawValue, "fg:", session.foreground, "bg:", session.background,
                  "brush:", Int(session.brushSize), Int(session.brushHardness), "chrome:", WorkspaceController.shared.chrome,
                  "groupChoice:", session.groupChoice.mapValues(\.rawValue))
        }
        if let m = value(a, "--ps-switch-mode").flatMap(WorkspaceMode.init(rawValue:)) {
            WorkspaceController.shared.switchMode(m)
            try? await Task.sleep(for: .milliseconds(500))
        }
        if a.contains("--ps-dump-menus") {
            try? await Task.sleep(for: .milliseconds(300))
            dumpMenus()
        }
    }

    /// Posts a key press (e.g. "v", "shift+m", "]", "space") to the main window.
    static func typeKey(_ spec: String) async {
        guard let w = NSApp.windows.first(where: { $0.isVisible && !($0 is NSPanel) }) else { return }
        let parts = spec.split(separator: "+").map(String.init)
        var mods: NSEvent.ModifierFlags = []
        for p in parts.dropLast() {
            switch p {
            case "shift": mods.insert(.shift)
            case "cmd": mods.insert(.command)
            case "opt": mods.insert(.option)
            case "ctrl": mods.insert(.control)
            default: break
            }
        }
        let key = parts.last ?? ""
        let codes: [String: UInt16] = ["a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11,
                                       "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "o": 31, "u": 32, "[": 33, "i": 34,
                                       "p": 35, "l": 37, "j": 38, "]": 30, "\\": 42, "n": 45, "m": 46, "tab": 48, "space": 49,
                                       "delete": 51, "esc": 53, "left": 123, "right": 124, "down": 125, "up": 126]
        let named = ["tab": "\t", "space": " ", "delete": "\u{7f}", "esc": "\u{1b}", "left": "\u{F702}", "right": "\u{F703}",
                     "down": "\u{F701}", "up": "\u{F700}"]
        let ch = named[key] ?? key
        let shifted = mods.contains(.shift) ? (["[": "{", "]": "}"][ch] ?? ch.uppercased()) : ch
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            if let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime,
                                        windowNumber: w.windowNumber, context: nil, characters: shifted,
                                        charactersIgnoringModifiers: shifted, isARepeat: false, keyCode: codes[key] ?? 0) {
                NSApp.postEvent(e, atStart: false)
            }
            try? await Task.sleep(for: .milliseconds(60))
        }
    }

    static func dumpMenus() {
        for item in NSApp.mainMenu?.items ?? [] {
            // SwiftUI fills menus lazily, when they open
            if let m = item.submenu { m.delegate?.menuNeedsUpdate?(m); m.update() }
            let sub = item.submenu?.items.filter { !$0.isSeparatorItem && !$0.isHidden }.map { i -> String in
                let k = i.keyEquivalent.isEmpty ? "" : " [\(modifierString(i.keyEquivalentModifierMask))\(i.keyEquivalent)]"
                return i.title + k + (i.submenu != nil ? " ▸" : "")
            } ?? []
            print("menu \(item.title):", sub.joined(separator: " | "))
        }
    }

    private static func modifierString(_ m: NSEvent.ModifierFlags) -> String {
        (m.contains(.control) ? "⌃" : "") + (m.contains(.option) ? "⌥" : "") + (m.contains(.shift) ? "⇧" : "") + (m.contains(.command) ? "⌘" : "")
    }

    /// A document made by hand for screenshots while the real factory is elsewhere: a colour
    /// Background, a half-opacity gradient fill, a Hue/Saturation adjustment and a group.
    static func testDocument(width: Int, height: Int, index: Int) -> DocumentModel {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("photon-harness-\(UUID().uuidString).photon")
        let package = DocumentPackage(directory: dir)
        var doc = PhotonDocument(canvas: DocCanvas(width: width, height: height, ppi: 300))
        let colors = [RGB(0.85, 0.32, 0.2), RGB(0.2, 0.45, 0.8), RGB(0.25, 0.65, 0.35)]
        var bg = DocLayer(.fill(FillContent(.solid(colors[index % colors.count]))), name: "Background")
        bg.isBackground = true
        bg.locks.all = true
        var grad = DocLayer(.fill(FillContent(.gradient(GradientFill()))), name: "Gradient Fill 1")
        grad.opacity = 0.5
        grad.blend = .multiply
        let adj = DocLayer(.adjustment(Adjustment.Kind.hueSaturation.defaultAdjustment), name: "Hue/Saturation 1")
        var white = DocLayer(.fill(FillContent(.solid(.white))), name: "Color Fill 1")
        white.opacity = 0.2
        let group = DocLayer(.group(GroupContent(children: [white])), name: "Group 1")
        doc.layers = [bg, grad, group, adj]
        return DocumentModel(document: doc, package: package, fileURL: nil)
    }

    /// `--snapshot` in Photoshop mode: the window with the canvas drawn in (Core Animation
    /// content isn't captured by `cacheDisplay`), plus the active document's composite as
    /// `<out>.preview.png`.
    static func snapshot(to url: URL) {
        guard let view = NSApp.windows.first(where: { $0.isVisible && !($0 is NSPanel) && $0.contentView?.className.contains("Hosting") == true })?.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        guard let ui = rep.cgImage,
              let ctx = CGContext(data: nil, width: rep.pixelsWide, height: rep.pixelsHigh, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        let backing = CGFloat(rep.pixelsWide) / view.bounds.width
        ctx.setFillColor(NSColor(white: 0.075, alpha: 1).cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: rep.pixelsWide, height: rep.pixelsHigh))
        for canvas in DocCanvasNSView.live.allObjects where canvas.window === view.window {
            guard let img = canvas.snapshotImage() else { continue }
            let r = canvas.convert(canvas.bounds, to: view)
            let y = view.isFlipped ? view.bounds.height - r.maxY : r.minY
            ctx.draw(img, in: CGRect(x: r.minX * backing, y: y * backing, width: r.width * backing, height: r.height * backing))
        }
        ctx.draw(ui, in: CGRect(x: 0, y: 0, width: rep.pixelsWide, height: rep.pixelsHigh))
        if let out = ctx.makeImage() {
            try? NSBitmapImageRep(cgImage: out).representation(using: .png, properties: [:])?.write(to: url)
        }
        if let d = DocumentSession.shared.active {
            let c = d.document.canvas
            let scale = min(1, 2000 / CGFloat(max(c.width, c.height, 1)))
            let img = d.renderer.picture(d.document, scale: scale)
            try? DocCanvasNSView.context.writePNGRepresentation(of: img, to: url.deletingPathExtension().appendingPathExtension("preview.png"),
                                                                format: .RGBA8, colorSpace: c.lookSpace.cgSpace)
        }
    }
}
