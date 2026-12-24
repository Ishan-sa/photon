import AppKit
import ImageIO
import PhotonCore
import SwiftUI

/// A sample document for screenshots of the layer panels before the files feature (New, Open,
/// Edit in Photoshop) exists: every layer kind the Layers panel draws differently.
@MainActor enum LayersDemo {
    static func document(width: Int, height: Int, photo: URL? = nil) -> DocumentModel? {
        // In the temporary folder: demo runs leave nothing in Application Support.
        let package = DocumentPackage(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("layers-demo-\(UUID().uuidString).\(DocumentPackage.pathExtension)", isDirectory: true))
        let canvas = DocCanvas(width: width, height: height, ppi: 300)
        var doc = PhotonDocument(canvas: canvas)
        var bg = DocLayer(.fill(FillContent(.solid(.white))), name: "Background")
        bg.isBackground = true
        doc.layers = [bg]

        // Photo: an embedded image layer when one is given (a copy goes into the package).
        if let photo, let id = try? package.addAsset(copying: photo),
           let src = CGImageSourceCreateWithURL(package.assetURL(id) as CFURL, nil),
           let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
           let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int {
            let s = min(Double(width) / Double(w), Double(height) / Double(h))
            var t = LayerTransform.centred(in: canvas); t.scaleX = s; t.scaleY = s
            doc.layers.append(DocLayer(.image(ImageContent(assetID: id, originalName: photo.lastPathComponent,
                                                          pixelWidth: w, pixelHeight: h, transform: t)),
                                       name: photo.deletingPathExtension().lastPathComponent))
        }
        var curves = DocumentLayerOps.makeAdjustmentLayer(.curves, in: doc)
        curves.clipped = !doc.layers.isEmpty && doc.layers.count > 1
        doc.layers.append(curves)

        var sky = DocumentLayerOps.makePixelLayer(in: doc)
        sky.name = "Sky paint"
        sky.colorLabel = .blue
        sky.blend = .softLight
        sky.opacity = 0.6
        var glow = DocumentLayerOps.makeFillLayer(.gradient(GradientFill()), in: doc)
        glow.visible = false
        var stroke = DocLayer(.shape(ShapeContent(path: .rectangle(CGRect(x: 0, y: 0, width: 400, height: 200), radii: [12, 12, 12, 12]),
                                                transform: .centred(in: canvas))), name: "Frame")
        stroke.styles = [.dropShadow(StyleShadow())]
        stroke.locks.position = true
        var tone = DocumentLayerOps.makeGroup(in: doc, children: [sky, glow, stroke])
        tone.name = "Tone"
        tone.colorLabel = .orange
        doc.layers.append(tone)
        var title = DocLayer(.text(TextContent(runs: [TextRun("Golden hour")], transform: .centred(in: canvas))))
        title.locks.all = true
        doc.layers.append(title)
        doc.layers.append(DocumentLayerOps.makeAdjustmentLayer(.hueSaturation, in: doc))

        let model = DocumentModel(document: doc, package: package, fileURL: nil)
        model.select([doc.layers.last!.id])
        model.targetsMask = model.defaultTargetsMask
        return model
    }

    /// "#ff8800" / "ff8800" / "f80".
    static func rgb(hex: String) -> RGB? {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        if s.count == 3 { s = s.map { "\($0)\($0)" }.joined() }
        guard s.count == 6, let n = UInt32(s, radix: 16) else { return nil }
        return RGB(Double((n >> 16) & 0xff) / 255, Double((n >> 8) & 0xff) / 255, Double(n & 0xff) / 255)
    }
}

/// Puts the four layer panels in a window on the harness screen and writes it as a PNG, so they
/// can be checked before the Photoshop workspace hosts them.
@MainActor enum LayersHarnessWindow {
    static var window: NSPanel?

    /// Opens the window, plays `--ps-panels-click x,y[:cmd|shift|opt|double]` and
    /// `--ps-panels-drag x1,y1,x2,y2` (window points, top-left origin) in order, then writes the PNG.
    static func snapshot(session: DocumentSession, to url: URL, args a: [String]) async {
        let size = NSSize(width: 1180, height: 820)
        let w = QuietPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: NSWindow.StyleMask([.titled]).union(.nonactivatingPanel),
                        backing: .buffered, defer: false)
        w.title = "Layer panels"
        w.appearance = NSAppearance(named: .darkAqua)
        w.contentView = NSHostingView(rootView: LayersHarnessView(session: session).frame(width: size.width, height: size.height))
        if let screen = AppDelegate.targetScreen {
            let v = screen.visibleFrame
            w.setFrameOrigin(NSPoint(x: v.maxX - size.width - 30, y: v.maxY - size.height - 60))
        }
        w.orderFrontRegardless()
        window = w
        try? await Task.sleep(for: .milliseconds(800))
        for (i, arg) in a.enumerated() where i + 1 < a.count && arg.hasPrefix("--ps-panels-") && arg != "--ps-panels-snapshot" {
            if arg == "--ps-panels-key" {
                // delete | return | escape
                let code: UInt16 = switch a[i + 1] { case "return": 36; case "escape": 53; default: 51 }
                let chars = switch a[i + 1] { case "return": "\r"; case "escape": "\u{1b}"; default: "\u{7f}" }
                for type in [NSEvent.EventType.keyDown, .keyUp] {
                    if let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                windowNumber: w.windowNumber, context: nil, characters: chars,
                                                charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code) { post(e) }
                }
                try? await Task.sleep(for: .milliseconds(400))
                continue
            }
            let spec = a[i + 1].split(separator: ":").map(String.init)
            let n = spec[0].split(separator: ",").compactMap { Double($0) }
            var mods: NSEvent.ModifierFlags = []
            for m in (spec.count > 1 ? spec[1] : "").split(separator: "+") {
                switch m {
                case "cmd": mods.insert(.command)
                case "shift": mods.insert(.shift)
                case "opt": mods.insert(.option)
                default: break
                }
            }
            if arg == "--ps-panels-click", n.count == 2 {
                await click(w, n[0], n[1], mods: mods, double: spec.count > 1 && spec[1] == "double")
            } else if n.count == 4 {
                await drag(w, from: CGPoint(x: n[0], y: n[1]), to: CGPoint(x: n[2], y: n[3]), mods: mods)
            }
            try? await Task.sleep(for: .milliseconds(400))
        }
        // Thumbnails render asynchronously (--ps-panels-wait ms for big photos).
        let wait = a.firstIndex(of: "--ps-panels-wait").flatMap { $0 + 1 < a.count ? Int(a[$0 + 1]) : nil } ?? 800
        try? await Task.sleep(for: .milliseconds(wait))
        guard let v = w.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
        print("ps-panels-snapshot:", url.path)
    }

    private static func event(_ w: NSWindow, _ type: NSEvent.EventType, _ x: Double, _ y: Double,
                              mods: NSEvent.ModifierFlags = [], clicks: Int = 1) -> NSEvent {
        let h = w.contentView?.bounds.height ?? 0
        return NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: h - y), modifierFlags: mods,
                                  timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                                  context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)!
    }

    /// Posted through the app's queue so `NSApp.currentEvent` carries the modifiers.
    private static func post(_ e: NSEvent) { NSApp.postEvent(e, atStart: false) }

    static func click(_ w: NSWindow, _ x: Double, _ y: Double, mods: NSEvent.ModifierFlags, double: Bool) async {
        w.makeKey()
        for c in 1...(double ? 2 : 1) {
            post(event(w, .leftMouseDown, x, y, mods: mods, clicks: c))
            try? await Task.sleep(for: .milliseconds(30))
            post(event(w, .leftMouseUp, x, y, mods: mods, clicks: c))
            try? await Task.sleep(for: .milliseconds(60))
        }
    }

    static func drag(_ w: NSWindow, from a: CGPoint, to b: CGPoint, mods: NSEvent.ModifierFlags = []) async {
        w.makeKey()
        post(event(w, .leftMouseDown, a.x, a.y, mods: mods))
        for t in stride(from: 0.1, through: 1.0, by: 0.1) {
            try? await Task.sleep(for: .milliseconds(20))
            post(event(w, .leftMouseDragged, a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t, mods: mods))
        }
        try? await Task.sleep(for: .milliseconds(100))
        post(event(w, .leftMouseUp, b.x, b.y, mods: mods))
    }
}

private struct LayersHarnessView: View {
    @Bindable var session: DocumentSession
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(spacing: 10) {
                DocLayersPanel(session: session)
                DocHistoryPanel(session: session)
            }
            .frame(width: 340)
            DocPropertiesPanel(session: session).frame(width: 320)
            DocAdjustmentsPanel(session: session).frame(width: 300)
        }
        .environment(\.panelWidth, nil)
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Color(white: 0.11))
    }
}
