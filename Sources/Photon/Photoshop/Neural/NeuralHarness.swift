import AppKit
import CoreImage
import PhotonCore
import SwiftUI

/// `--ps-neural-suite <dir>`: Filter ▸ Neural Filters… with a made picture and small stand-ins for the networks, the
/// depth and the faces. Prints PASS or FAIL per check and leaves pictures in <dir>.
@MainActor final class NeuralSuite {
    let dir: URL
    private let session = DocumentSession.shared
    private var passed = 0, failed = 0
    private var holder: NSPanel?

    static func run(_ a: [String]) async {
        guard let d = PSHarness.value(a, "--ps-neural-suite") else { return }
        guard ProcessInfo.processInfo.environment["PHOTON_SUPPORT_DIR"] != nil else { return print("ps-neural suite: needs PHOTON_SUPPORT_DIR") }
        await NeuralSuite(URL(fileURLWithPath: d, isDirectory: true)).run()
        NeuralModels.override = nil
    }
    init(_ d: URL) { dir = d; try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }

    // MARK: Stand-ins

    private struct Soft: EnhanceTileModel {
        var tile = 64, scale = 1, workers = 2
        func run(worker: Int, input: UnsafePointer<Float>, output: UnsafeMutablePointer<Float>) throws {
            let t = tile
            for c in 0..<3 { for y in 0..<t { for x in 0..<t {
                var s: Float = 0
                for dy in -1...1 { for dx in -1...1 { s += input[c * t * t + min(max(y + dy, 0), t - 1) * t + min(max(x + dx, 0), t - 1)] } }
                output[c * t * t + y * t + x] = s / 9
            } } }
        }
    }
    private struct Double: EnhanceTileModel {
        var tile = 64, scale = 2, workers = 2
        func run(worker: Int, input: UnsafePointer<Float>, output: UnsafeMutablePointer<Float>) throws {
            let t = tile, u = t * 2
            for c in 0..<3 { for y in 0..<u { for x in 0..<u { output[c * u * u + y * u + x] = input[c * t * t + y / 2 * t + x / 2] } } }
        }
    }
    private struct Floor: DepthEngine {
        let name = "Stand-in"
        func depth(of image: CGImage) throws -> DepthMap { DepthMap(width: 40, height: 30, values: (0..<1200).map { 1 - Float($0 / 40) / 29 }) }
    }
    private nonisolated static func models(_ there: Bool) -> NeuralModels {
        NeuralModels(denoiser: { there ? Soft() : nil }, upscaler: { there ? Double() : nil }, depth: { there ? Floor() : nil }, installed: { m in there && m.install != nil },
                     skin: { _ in
                         var v = [Float](repeating: 0, count: 120 * 80)
                         for y in 0..<80 { for x in 0..<120 { let a = (Float(x) - 60) / 22, b = (Float(y) - 36) / 28; v[y * 120 + x] = max(0, min(1, (1.05 - (a * a + b * b).squareRoot()) * 8)) } }
                         return NeuralSkin(values: v, width: 120, height: 80, face: 0.36)
                     }, subject: { _ in nil })
    }

    // MARK: Checking

    private func check(_ n: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
        if ok { passed += 1; print("PASS", n) } else { failed += 1; print("FAIL", n, detail()) }
    }
    private func pause(_ ms: Int = 400) async { try? await Task.sleep(for: .milliseconds(ms)) }
    private func wait(_ done: () -> Bool) async { for _ in 0..<1600 where !done() { await pause(50) } }
    private func settled(_ s: NeuralSession) async { await pause(250); await wait { !s.rendering && !s.committing } }
    private func item(_ path: String...) -> NSMenuItem? {
        var menu = NSApp.mainMenu, hit: NSMenuItem?
        for title in path {
            guard let m = menu else { return nil }
            m.delegate?.menuNeedsUpdate?(m); m.update()
            hit = m.items.first { $0.title == title }
            menu = hit?.submenu
        }
        return hit
    }
    private func choose(_ i: NSMenuItem?) async {
        if let i, let m = i.menu { m.performActionForItem(at: m.index(of: i)) }
        await pause()
    }
    private func save(_ v: NSView?, _ name: String) async {
        await pause(500)
        guard let v else { return }
        v.layoutSubtreeIfNeeded()
        guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent(name + ".png"))
    }
    private func picture(_ d: DocumentModel) -> CGImage? { d.renderer.cgImage(d.renderer.render(d.document, scale: 1), colorSpace: .sRGB) }
    private func savePicture(_ d: DocumentModel, _ name: String) {
        guard let cg = picture(d) else { return }
        try? NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent(name + ".png"))
    }
    private func bytes(_ cg: CGImage?) -> [UInt8] {
        guard let cg else { return [] }
        var b = [UInt8](repeating: 0, count: cg.width * cg.height * 4)
        CGContext(data: &b, width: cg.width, height: cg.height, bitsPerComponent: 8, bytesPerRow: cg.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?
            .draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        return b
    }
    private func bytes(_ d: DocumentModel) -> [UInt8] { bytes(picture(d)) }
    private func pixel(_ b: [UInt8], _ x: Int, _ y: Int) -> [Int] { let i = (y * Self.W + x) * 4; return i + 3 < b.count ? b[i..<(i + 4)].map(Int.init) : [] }
    private func rows(_ d: DocumentModel) -> NSView {
        let v = NSHostingView(rootView: DocLayersPanel(session: session).environment(\.panelWidth, nil).environment(\.colorScheme, .dark).padding(10).frame(width: 320, height: 460, alignment: .top).background(Color(white: 0.11)))
        let w = QuietPanel(contentRect: NSRect(x: -20000, y: -20000, width: 320, height: 460), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        w.appearance = NSAppearance(named: .darkAqua); w.contentView = v; w.isReleasedWhenClosed = false
        holder = w
        return v
    }

    // MARK: A picture

    static let W = 1200, H = 800
    /// A face-coloured oval with blotches before a room that gets finer towards the top, and grain all over.
    private static func scene() -> CGImage? {
        var b = [UInt8](repeating: 255, count: W * H * 4)
        for y in 0..<H { for x in 0..<W {
            let X = Swift.Double(x), Y = Swift.Double(y)
            var c = (0.30 + 0.25 * Y / 800, 0.36 + 0.14 * Y / 800, 0.46 - 0.08 * Y / 800)
            if (x / 50 + y / 50) % 2 == 0 { c = (c.0 + 0.07, c.1 + 0.07, c.2 + 0.07) }
            let a = (X - 600) / 220, d = (Y - 360) / 280
            if a * a + d * d < 1 {
                let s = 0.045 * sin(X / 5.5) * sin(Y / 5) + 0.02 * a
                c = (0.80 + s, 0.59 + s * 1.2, 0.48 + s)
                for ex in [-0.38, 0.38] where pow((a - ex) / 0.14, 2) + pow((d + 0.15) / 0.06, 2) < 1 { c = (0.15, 0.12, 0.12) }
                if pow(a / 0.3, 2) + pow((d - 0.5) / 0.05, 2) < 1 { c = (0.62, 0.28, 0.28) }
            }
            let n = sin(X * 12.9898 + Y * 78.233) * 43758.5453, g = (n - n.rounded(.down) - 0.5) * 0.05, i = (y * W + x) * 4
            for (k, v) in [c.0, c.1, c.2].enumerated() { b[i + k] = UInt8(min(max(v + g, 0), 1) * 255) }
        } }
        return b.withUnsafeMutableBytes { CGContext(data: $0.baseAddress, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?.makeImage() }
    }

    private func open(_ make: () async -> Void) async -> NeuralSession? {
        await make()
        guard let s = NeuralWorkspace.current?.session else { return nil }
        await settled(s)
        return s
    }
    private func finish(_ w: NeuralWorkspace?) async { w?.commit(); await pause(200); await wait { NeuralWorkspace.current == nil || w?.session.committing == false }; await pause() }

    func run() async {
        NeuralModels.override = Self.models(false)
        session.newDocument(width: Self.W, height: Self.H, ppi: 72, background: .white, color: .white, colorSpace: .sRGB, name: "neural")
        guard let doc = session.active, let cg = Self.scene(), let asset = try? doc.package.addAsset(image: cg, format: doc.document.canvas.pixelFormat) else { return check("a document to work on", false) }
        doc.change(label: "Picture") { d in
            d.layers.append(DocLayer(.shape(ShapeContent(path: .rectangle(CGRect(x: 0, y: 0, width: 300, height: 200)), fill: FillContent(.solid(RGB(0.95, 0.55, 0.2))), transform: LayerTransform(x: 150, y: 100))), name: "Warm"))
            d.layers.append(DocLayer(.paint(PaintContent(width: Self.W, height: Self.H, transform: .centred(in: d.canvas), bitmapAssetID: asset)), name: "Picture"))
        }
        let layer = doc.document.layers.last!.id, warm = doc.document.layers[1].id
        doc.select([layer])
        await pause(800)
        let plain = bytes(doc), was = doc.document, steps = doc.historyLabels.count
        savePicture(doc, "0-picture")

        // without the models
        guard let bare = await open({ await self.choose(self.item("Filter", "Neural Filters…")) }) else { return check("Filter ▸ Neural Filters… opens its window", false) }
        check("Filter ▸ Neural Filters… opens its window", NeuralWorkspace.current?.panel.isVisible == true && bare.shown != nil)
        let only = NeuralWorkspace.current
        check("one workspace at a time", !NeuralWorkspace.canOpen(doc) && !LiquifyWorkspace.canOpen(doc) && !VanishingWorkspace.canOpen(doc) && NeuralWorkspace.current === only)
        for k in NeuralKind.allCases where k.isWaiting || [.depthBlur, .jpegArtifacts, .superZoom].contains(k) { bare.setOn(k, true) }
        check("a filter without its model can't be turned on", bare.on.isEmpty && bare.cannotRun != nil)
        check("and says what it needs", NeuralKind.allCases.filter { bare.missing($0) != nil }.count == 8, "\(NeuralKind.allCases.filter { bare.missing($0) != nil }.map(\.label))")
        await save(NeuralWorkspace.current?.panel.contentView, "1-waiting")
        bare.selected = .jpegArtifacts
        await save(NeuralWorkspace.current?.panel.contentView, "2-not-installed")
        NeuralWorkspace.current?.cancel()
        await pause()
        check("Cancel leaves nothing", NeuralWorkspace.current == nil && doc.document == was && doc.historyLabels.count == steps)

        NeuralModels.override = Self.models(true)
        guard let s = await open({ await self.choose(self.item("Filter", "Neural Filters…")) }) else { return check("opens again", false) }
        let untouched = bytes(s.shown)
        s.setOn(.skinSmoothing, true); s.set(.skinSmoothing, "blur", 80)
        await settled(s)
        check("Skin Smoothing shows in the preview", bytes(s.shown) != untouched && s.problem == nil, s.problem ?? "")
        await save(NeuralWorkspace.current?.panel.contentView, "3-skin")
        s.preview = false; await settled(s)
        check("Preview off: as it was", bytes(s.shown) == untouched)
        s.preview = true
        s.selected = .colorTransfer
        s.useReference(layer: warm); await pause(); await settled(s)
        check("a layer is a reference", s[.colorTransfer].reference?.name == "Warm" && s.on == [.skinSmoothing, .colorTransfer])
        await save(NeuralWorkspace.current?.panel.contentView, "4-color-transfer")
        s.setOn(.colorTransfer, false)
        s.setOn(.jpegArtifacts, true); await settled(s)
        check("a filter for detail says where to see it", s.note.contains("100%"), s.note)
        s.fit = false; await settled(s)
        await save(NeuralWorkspace.current?.panel.contentView, "5-actual-pixels")
        check("100% shows a part of the layer, pixel for pixel", s.shown.map { CGSize(width: $0.width, height: $0.height) == s.part.size } == true, "\(s.part) \(s.shown?.width ?? 0)")
        s.fit = true
        s.setOn(.superZoom, true); await settled(s)
        check("Super Zoom runs by itself", s.on == [.superZoom] && s.zoomFrame?.width == 0.5)
        s.moveZoom(to: CGPoint(x: 0.5, y: 0.4)); await settled(s)
        await save(NeuralWorkspace.current?.panel.contentView, "6-super-zoom")
        s.setOn(.depthBlur, true); s.set(.depthBlur, "subject", 0); s.set(.depthBlur, "strength", 100); s.set(.depthBlur, "distance", 0); await settled(s)
        await save(NeuralWorkspace.current?.panel.contentView, "7-depth-blur")
        s.resetAll(); await settled(s)
        check("Reset", s.on.isEmpty && s[.depthBlur]["strength"] == 50 && bytes(s.shown) == untouched)

        // OK: a new layer, with only the skin
        s.setOn(.skinSmoothing, true); s.set(.skinSmoothing, "blur", 80)
        await finish(NeuralWorkspace.current)
        let skin = bytes(doc)
        check("New Layer: one step, a layer above", NeuralWorkspace.current == nil && doc.historyLabels.last == "Skin Smoothing" && doc.document.layers.count == 4 && doc.activeLayer?.name == "Skin Smoothing" && doc.document.layer(layer) == was.layer(layer))
        check("only the skin has changed", pixel(skin, 60, 700) == pixel(plain, 60, 700) && skin != plain)
        savePicture(doc, "8-new-layer")
        doc.undo(); check("⌘Z", bytes(doc) == plain)

        // Current Layer, through a selection
        doc.select([layer])
        doc.setSelection(DocumentSelection.rect(CGRect(x: 600, y: 0, width: 600, height: 800), canvas: doc.document.size))
        if let t = await open({ await self.choose(self.item("Filter", "Neural Filters…")) }) {
            t.selected = .colorTransfer; t.useReference(layer: warm); await pause()
            t.output = .currentLayer
            await finish(NeuralWorkspace.current)
        }
        let half = bytes(doc)
        check("Current Layer changes its pixels inside the selection", doc.document.layers.count == 3 && pixel(half, 100, 400) == pixel(plain, 100, 400) && pixel(half, 1000, 400) != pixel(plain, 1000, 400) && doc.historyLabels.last == "Color Transfer")
        savePicture(doc, "9-current-layer")
        doc.undo(); doc.setSelection(nil); doc.select([layer])

        // New Layer Masked
        if let t = await open({ await self.choose(self.item("Filter", "Neural Filters…")) }) {
            t.setOn(.skinSmoothing, true); t.output = .newLayerMasked
            await finish(NeuralWorkspace.current)
        }
        check("New Layer Masked has a mask", doc.activeLayer?.mask != nil && doc.document.layers.count == 4)
        await save(rows(doc), "10-masked-layer")
        doc.undo(); doc.select([layer])

        // a Smart Filter: on the layer, edited again, behind when the layer changes
        if let t = await open({ await self.choose(self.item("Filter", "Neural Filters…")) }) {
            t.selected = .harmonization; t.useReference(layer: warm); await pause()
            t.output = .smartFilter
            await finish(NeuralWorkspace.current)
        }
        let smart = bytes(doc)
        check("Smart Filter", doc.document.layer(layer)?.filters.first?.label == "Harmonization" && smart != plain)
        guard let e = await open({ SmartFilterDialog.edit(layer: layer, index: 0, in: doc); await self.pause() }) else { return check("a double-click opens it again", false) }
        check("a double-click opens it with its settings", e.editing != nil && e.on == [.harmonization] && e[.harmonization].reference?.name == "Warm" && e.output == .smartFilter)
        e.set(.harmonization, "strength", 100); await settled(e)
        await save(NeuralWorkspace.current?.panel.contentView, "11-again")
        await finish(NeuralWorkspace.current)
        check("OK runs it again in its place", doc.document.layer(layer)?.filters.count == 1 && doc.document.layer(layer)?.filters[0].neural?.filters[0]["strength"] == 100 && bytes(doc) != smart)
        await save(rows(doc), "12-smart-filter")
        doc.change(label: "Blur") { $0.update(layer) { $0.filters.insert(SmartFilter(.gaussianBlur, ["radius": 4]), at: 0) } }
        await pause()
        check("changed underneath, it doesn't show and says so", NeuralFilters.notice(doc.document.layer(layer)!, at: 1, in: doc.document) != nil && abs((pixel(bytes(doc), 125, 725).first ?? 0) - (pixel(plain, 125, 725).first ?? 99)) < 12, "\(pixel(bytes(doc), 125, 725)) \(pixel(plain, 125, 725))")
        await save(rows(doc), "13-behind")
        doc.undo()

        // New Document
        doc.select([layer])
        let open = session.documents.count
        if let t = await self.open({ await self.choose(self.item("Filter", "Neural Filters…")) }) {
            t.setOn(.superZoom, true); t.output = .newDocument
            await finish(NeuralWorkspace.current)
        }
        check("New Document has the whole layer, enlarged", session.documents.count == open + 1 && session.active !== doc && session.active?.document.canvas.width == Self.W * 2 && session.active?.document.canvas.height == Self.H * 2)
        if let n = session.active, n !== doc { savePicture(n, "14-new-document"); session.remove(n) }
        session.remove(doc)
        print("ps-neural suite:", passed, "passed,", failed, "failed")
    }
}
