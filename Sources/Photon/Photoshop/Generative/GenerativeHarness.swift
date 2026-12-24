import AppKit
import PhotonCore
import SwiftUI

/// `--ps-generative-suite <folder>`: Generative Fill, Expand, Generate Image and a Generative Layer's
/// Properties, with an engine of its own that paints here and sends nothing. Prints PASS or FAIL per
/// check, and saves pictures of the window and the dialogs to the folder. Best in a release build:
/// Content-Aware takes minutes in a debug one.
@MainActor final class GenerativeSuite {
    private let session = DocumentSession.shared, ui = GenerativeUI.shared
    private let folder: URL
    private let stub = SuiteEngine()
    private var passed = 0, failed = 0

    static func run(_ a: [String]) async {
        guard let i = a.firstIndex(of: "--ps-generative-suite"), a.indices.contains(i + 1) else { return }
        await GenerativeSuite(folder: URL(fileURLWithPath: a[i + 1])).run()
    }

    private init(folder: URL) {
        self.folder = folder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func check(_ n: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
        if ok { passed += 1; print("PASS", n) } else { failed += 1; print("FAIL", n, detail()) }
    }
    private func pause(_ ms: Int) async { try? await Task.sleep(for: .milliseconds(ms)) }
    private func until(_ seconds: Double, _ ok: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while !ok() { if Date() > end { return false }; await pause(30) }
        return true
    }

    private var window: NSWindow? { NSApp.windows.first { $0.isVisible && !($0 is NSPanel) && $0.sheetParent == nil } }
    private var dialog: NSWindow? { window?.attachedSheet }
    private func save(_ w: NSWindow?, _ name: String) async {
        await pause(300)
        guard let v = w?.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return check("picture \(name)", false) }
        v.cacheDisplay(in: v.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent(name))
    }

    /// Return or Esc, handed straight to the dialog.
    private func key(_ chars: String, _ code: UInt16) {
        guard let w = dialog, let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                                                       context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code) else { return }
        _ = w.performKeyEquivalent(with: e)
    }
    private func generate() async {
        await pause(300)                            // the button is back a moment after the last one ended
        key("\r", 36)
    }
    private func escape() { key("\u{1b}", 53) }

    /// A step that failed leaves its dialog: it's put away, so the next one has its own.
    private func dismiss() async {
        guard PSDialog.isOpen else { return }
        ui.cancel()
        PSDialog.closeCurrent()
        _ = await until(3) { dialog == nil }
    }

    /// A wall with a lamp on it and a floor.
    private func makeDocument(_ f: DocPixelFormat) -> DocumentModel? {
        let pkg = DocumentPackage(directory: FileManager.default.temporaryDirectory.appendingPathComponent("photon-generative-\(UUID().uuidString).photon", isDirectory: true))
        let W = 900, H = 600, canvas = DocCanvas(width: W, height: H, ppi: 72, colorSpace: f.space, bitDepth: f.bits)
        guard let c = DocumentPixels.workingContext(W, H, f),
              let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [CGColor(srgbRed: 0.72, green: 0.76, blue: 0.7, alpha: 1), CGColor(srgbRed: 0.5, green: 0.56, blue: 0.55, alpha: 1)] as CFArray, locations: nil) else { return nil }
        c.drawLinearGradient(g, start: CGPoint(x: 0, y: H), end: CGPoint(x: W, y: 150), options: [.drawsAfterEndLocation])
        c.setFillColor(CGColor(srgbRed: 0.45, green: 0.3, blue: 0.2, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: W, height: 150))
        c.setFillColor(CGColor(srgbRed: 0.15, green: 0.15, blue: 0.2, alpha: 1)); c.fillEllipse(in: CGRect(x: 432, y: 352, width: 36, height: 36))
        guard let cg = c.makeImage(), let asset = try? pkg.addAsset(image: cg, format: f) else { return nil }
        var bg = DocumentLayerOps.bitmapLayer(asset: asset, name: "Background", canvas: canvas)
        bg.isBackground = true; bg.locks.position = true; bg.locks.transparency = true
        let m = DocumentModel(document: PhotonDocument(canvas: canvas, layers: [bg]), package: pkg, fileURL: nil)
        session.add(m)
        return m
    }

    /// The picture at a canvas point, sRGB 0…255.
    private func color(_ d: DocumentModel, _ x: Int, _ y: Int) -> (Int, Int, Int) {
        let H = CGFloat(d.document.canvas.height)
        let p = CAImage(ciImage: d.renderer.render(d.document, scale: 1), rect: CGRect(x: CGFloat(x), y: H - 1 - CGFloat(y), width: 1, height: 1), format: DocPixelFormat(space: .sRGB, bits: 16)).pixel(0, 0)
        return (Int((p.0 * 255).rounded()), Int((p.1 * 255).rounded()), Int((p.2 * 255).rounded()))
    }
    private func near(_ a: (Int, Int, Int), _ b: (Int, Int, Int), _ t: Int = 8) -> Bool { abs(a.0 - b.0) <= t && abs(a.1 - b.1) <= t && abs(a.2 - b.2) <= t }

    private func run() async {
        setlinebuf(stdout)                          // a run that's stopped still says how far it got
        defer { GenerativeUI.stub = nil; print("generative suite: \(passed) passed, \(failed) failed") }
        func action(_ id: String) -> PSShortcutActions.Action? { PSMenuActions.action(id) }

        // no document
        GenerativeUI.stub = [ContentAwareEngine()]
        check("Generative Fill is grey without a document", action("edit.generativeFill")?.enabled() == false)
        check("Generate Image isn't", action("edit.generateImage")?.enabled() == true)
        check("the app's own engines send nothing in a check", { GenerativeUI.stub = nil; defer { GenerativeUI.stub = [ContentAwareEngine()] }
            return ui.engines.allSatisfy { GenerativeEngines.destination($0) == nil } }())
        guard let d = makeDocument(DocPixelFormat(space: .adobeRGB, bits: 16)) else { return check("a document", false) }
        WorkspaceController.shared.update(animated: false) { l in if !l.isShowing(PanelID.properties) { l.show(PanelID.properties) } }
        await pause(500)
        check("Settings can be opened from a dialog", ui.openSettings != nil)
        check("Generative Fill needs a selection", action("edit.generativeFill")?.enabled() == false)
        d.selection = DocumentSelection.rect(CGRect(x: 422, y: 202, width: 56, height: 56), canvas: d.document.size)   // small: Content-Aware is slow in a debug build
        check("and has one", action("edit.generativeFill")?.enabled() == true)

        // nothing takes a prompt
        action("edit.generativeFill")?.run(nil)
        check("the dialog opens", await until(3) { dialog != nil })
        await save(dialog, "1-no-prompt-engine.png")
        let opened = d.document
        let started = Date()
        await generate()
        check("an empty prompt works on this Mac", await until(60) { d.document != opened && !PSDialog.isOpen }, ui.error ?? "")
        print(String(format: "Content-Aware, three ways: %.1f s", Date().timeIntervalSince(started)))
        check("three ways", d.activeLayer?.generative?.variations.count == 3 && d.activeLayer?.name == "Generative Fill")
        check("and the lamp is gone", near(color(d, 450, 230), color(d, 300, 230), 22), "\(color(d, 450, 230)) by \(color(d, 300, 230))")
        await save(window, "2-content-aware.png")
        d.undo()
        check("undo takes it back, with the selection", d.document == opened && d.selection != nil)

        await dismiss()

        // a service: nothing before Generate, Cancel while it works
        d.selection = DocumentSelection.rect(CGRect(x: 350, y: 130, width: 200, height: 200), canvas: d.document.size)
        GenerativeUI.stub = [ContentAwareEngine(), stub]
        ui.engineID = stub.id
        GenerativeFillDialog.present(d, prompt: "a round window")
        _ = await until(3) { dialog != nil }
        await save(dialog, "3-fill.png")
        check("nothing is asked while the dialog is open", stub.calls == 0)
        stub.wait = 20
        await generate()
        check("Generate asks", await until(5) { stub.calls == 1 } && ui.busy != nil)
        await save(dialog, "4-waiting.png")
        let t0 = Date()
        escape()
        check("Cancel stops the wait at once", await until(2) { ui.busy == nil } && Date().timeIntervalSince(t0) < 2)
        check("and reaches the engine", await until(3) { stub.cancelled == 1 })
        check("nothing changed, and the dialog stays", d.document == opened && dialog != nil && ui.error == nil)

        // what a service says
        stub.wait = 0; stub.fails = "Your account has no credit left."
        await generate()
        check("an error is shown in words", await until(5) { ui.error?.contains("no credit left") == true })
        await save(dialog, "5-error.png")
        stub.fails = nil
        let below = d.document.layers
        await generate()
        check("then it's made", await until(20) { !PSDialog.isOpen && d.activeLayer?.isGenerative == true })
        check("on a masked layer above", d.document.layers.count == 2 && d.document.layers[0] == below[0] && d.activeLayer?.mask != nil && d.activeLayer?.name == "a round window")
        check("in one step, and the selection is gone", d.historyLabels == ["Open", "Generative Fill"] && d.selection == nil, "\(d.historyLabels)")
        check("right in Adobe RGB, 16 bits", near(color(d, 450, 230), SuiteEngine.colors[0]), "\(color(d, 450, 230))")
        await pause(700)
        await save(window, "6-layer.png")

        await dismiss()

        // Properties
        guard let id = d.activeLayerID else { return }
        d.selectVariation(1, of: id)
        check("another variation", near(color(d, 450, 230), SuiteEngine.colors[1]) && d.historyLabels.last == "Select Variation", "\(color(d, 450, 230))")
        d.undo()
        check("undone", near(color(d, 450, 230), SuiteEngine.colors[0]))
        d.generateMore(id, prompt: "a square window")
        check("Generate more", await until(20) { d.document.layer(id)?.generative?.variations.count == 6 }, ui.error ?? "")
        check("shows the first of them", d.document.layer(id)?.variationIndex == 3 && stub.prompts.last == "a square window")
        d.generateMore(id, prompt: "a square window", similar: true)
        check("Generate Similar", await until(20) { d.document.layer(id)?.generative?.variations.count == 9 } && stub.prompts.last??.contains("another version") == true)
        await pause(600)
        await save(window, "7-more.png")
        d.deleteVariation(6, of: id)
        check("a variation deleted", d.document.layer(id)?.generative?.variations.count == 8 && d.document.layer(id)?.variationIndex == 6)
        // an engine that's slow, and a person who isn't
        stub.wait = 1.5
        d.generateMore(id, prompt: "a door")
        await pause(300)
        await save(window, "8-working.png")
        d.updateLayer(id, label: "Rename") { $0.name = "Window" }
        check("what comes back lands in a document that moved on", await until(20) { d.document.layer(id)?.generative?.variations.count == 11 } && d.document.layer(id)?.name == "Window")
        stub.wait = 0
        if case .ask = PaintTarget.resolve(.brush, doc: d) { check("the Brush asks for a layer above", true) } else { check("the Brush asks for a layer above", false) }

        // kept
        do {
            try d.package.write(d.document)
            let back = try d.package.read()
            check("saved and read back", back == d.document && back.layer(id)?.generative?.variations.count == 11)
        } catch { check("saved and read back", false, "\(error)") }

        // Generative Expand
        session.tool = .crop
        CropToolOptions.shared.settings.fill = .generativeExpand
        d.cropState.box = TransformBox(rect: CGRect(x: -150, y: 0, width: 1200, height: 600))
        await pause(400)
        await save(window, "9-crop.png")
        let calls = stub.calls, beforeCrop = d.document
        d.commitCrop()
        check("committing the crop asks first", await until(3) { dialog != nil } && stub.calls == calls && d.document == beforeCrop)
        await save(dialog, "10-expand.png")
        await generate()
        check("Generative Expand", await until(30) { !PSDialog.isOpen && d.document.canvas.width == 1200 }, ui.error ?? "")
        await dismiss()
        check("on a layer of its own", d.activeLayer?.generative?.kind == .expand && d.historyLabels.last == "Generative Expand", "\(d.activeLayer?.kindLabel ?? "-")")
        await pause(500)
        await save(window, "11-expanded.png")
        d.undo()
        check("undone in one step", d.document == beforeCrop)
        d.cropState.box = TransformBox(rect: CGRect(x: 100, y: 0, width: 500, height: 600))
        let c2 = stub.calls
        d.commitCrop()
        check("a crop on the picture asks nobody", await until(5) { d.document.canvas.width == 500 } && stub.calls == c2 && dialog == nil)
        CropToolOptions.shared.settings.fill = .background
        session.tool = .move

        // Generate Image
        GenerateImageDialog.present(d, prompt: "a paper lantern")
        _ = await until(3) { dialog != nil }
        await save(dialog, "12-image.png")
        await generate()
        check("Generate Image, on a new layer", await until(20) { !PSDialog.isOpen && d.activeLayer?.generative?.kind == .image }, ui.error ?? "")
        await pause(500)
        await save(window, "13-image-layer.png")
        await dismiss()
        let open = session.documents.count
        GenerateImageDialog.present(nil, prompt: "a paper lantern")
        _ = await until(3) { dialog != nil }
        await save(dialog, "14-new-image.png")
        await generate()
        check("and in a new document", await until(20) { session.documents.count == open + 1 && !PSDialog.isOpen }, ui.error ?? session.alert ?? "")
        if let n = session.active, n !== d {
            check("of the size chosen", n.document.canvas.width == 1536 && n.document.canvas.height == 1536 && n.activeLayer?.generative?.variations.count == 3)
            check("with its pictures", n.activeLayer?.generative?.variations.allSatisfy { n.package.bitmap($0.assetID) != nil } == true)
            await pause(500)
            await save(window, "15-new-document.png")
        }
        await dismiss()
        // no engine for it
        GenerativeUI.stub = [ContentAwareEngine()]
        GenerateImageDialog.present(d)
        _ = await until(3) { dialog != nil }
        await save(dialog, "16-image-no-engine.png")
        await generate()
        await pause(300)
        check("without an engine Generate does nothing", dialog != nil && ui.busy == nil)
        PSDialog.closeCurrent()
    }
}

/// Paints rings where the picture is to be made: red, green, then blue ones.
private final class SuiteEngine: VariedInpaintEngine, TextToImageEngine, RemoteEngine, @unchecked Sendable {
    let id = "suite", name = "Stub Service", destination = "Stub Service", acceptsPrompt = true, needsExactSize = true, workingSize = 1024, maxVariations = 4
    static let colors = [(214, 60, 50), (50, 160, 80), (60, 90, 210)]
    private let lock = NSLock()
    private var state = (calls: 0, cancelled: 0, prompts: [String?](), wait: 0.0, fails: String?.none)
    private func read<T>(_ f: (inout (calls: Int, cancelled: Int, prompts: [String?], wait: Double, fails: String?)) -> T) -> T { lock.lock(); defer { lock.unlock() }; return f(&state) }
    var calls: Int { read { $0.calls } }
    var cancelled: Int { read { $0.cancelled } }
    var prompts: [String?] { read { $0.prompts } }
    var wait: Double { get { read { $0.wait } } set { read { $0.wait = newValue } } }
    var fails: String? { get { read { $0.fails } } set { read { $0.fails = newValue } } }

    private func asked(_ p: String?) async throws {
        read { $0.calls += 1; $0.prompts.append(p) }
        do { try await Task.sleep(for: .seconds(wait)) } catch { read { $0.cancelled += 1 }; throw error }
        if let f = fails { throw InpaintError.engine(f) }
    }

    /// Rings in colour `i` round the middle of `r`, on `under`.
    private func rings(_ w: Int, _ h: Int, _ r: CGRect, _ i: Int, clip: CGImage?, under: CGImage?) -> CGImage? {
        guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        let all = CGRect(x: 0, y: 0, width: w, height: h), k = Self.colors[i % 3], m = CGPoint(x: r.midX, y: r.midY)
        if let under { c.draw(under, in: all) }
        if let clip { c.clip(to: all, mask: clip) }
        let d = hypot(r.width, r.height)
        for n in stride(from: 6, through: 0, by: -1) {
            let s = d * CGFloat(n + 1) / 7, l = 1 + (n % 2 == 0 ? 0 : 0.35)
            c.setFillColor(CGColor(srgbRed: min(1, CGFloat(k.0) / 255 * l), green: min(1, CGFloat(k.1) / 255 * l), blue: min(1, CGFloat(k.2) / 255 * l), alpha: 1))
            c.fillEllipse(in: CGRect(x: m.x - s / 2, y: m.y - s / 2, width: s, height: s))
        }
        return c.makeImage()
    }

    func inpaint(image: CGImage, mask: CGImage, prompt: String?) async throws -> CGImage { try await inpaint(image: image, mask: mask, prompt: prompt, count: 1)[0] }
    func inpaint(image: CGImage, mask: CGImage, prompt: String?, count: Int) async throws -> [CGImage] {
        try await asked(prompt)
        let w = image.width, h = image.height, m = CAMask.from(cgImage: mask, width: w, height: h)
        guard let b = CAMask.bounds(m, width: w, height: h) else { throw InpaintError.badResult }
        return try (0..<count).map {
            guard let p = rings(w, h, CGRect(x: b.minX, y: CGFloat(h) - b.maxY, width: b.width, height: b.height), $0, clip: mask, under: image) else { throw InpaintError.badResult }
            return p
        }
    }
    func generate(prompt: String, width: Int, height: Int, count: Int) async throws -> [CGImage] {
        try await asked(prompt)
        return (0..<count).compactMap { rings(width / 2, height / 2, CGRect(x: 0, y: 0, width: width / 2, height: height / 2), $0, clip: nil, under: nil) }
    }
}
