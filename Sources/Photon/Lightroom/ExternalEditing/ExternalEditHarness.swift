import AppKit
import PhotonCore
import SwiftUI

/// Photo ▸ Edit In, driven as a person would; the program is made up and nothing is started:
///   --lr-external-suite <dir>   prints PASS/FAIL lines and leaves pictures in <dir>/snapshots.
enum ExternalEditHarness {
    @MainActor static func run(_ a: [String], model: LibraryModel) async {
        guard let i = a.firstIndex(of: "--lr-external-suite"), i + 1 < a.count else { return }
        await ExternalEditSuite(dir: URL(fileURLWithPath: a[i + 1], isDirectory: true), m: model).run()
    }
}

@MainActor private final class ExternalEditSuite {
    let dir: URL, m: LibraryModel, photos: URL
    var passed = 0, failed = 0
    init(dir: URL, m: LibraryModel) { self.dir = dir; self.m = m; photos = dir.appendingPathComponent("Pictures", isDirectory: true) }

    func check(_ ok: Bool, _ what: String) { print(ok ? "PASS" : "FAIL", what); if ok { passed += 1 } else { failed += 1 } }
    func settle(_ ms: Int = 400) async { try? await Task.sleep(for: .milliseconds(ms)) }
    func wait(_ what: String, seconds: Int = 40, _ done: () -> Bool) async {
        for _ in 0..<(seconds * 20) where !done() { try? await Task.sleep(for: .milliseconds(50)) }
        if !done() { print("  (timed out waiting for \(what))") }
    }
    func snap(_ name: String) { Debug.snapshot(m, to: dir.appendingPathComponent("snapshots/\(name).png")) }
    /// A small RAW: a linear DNG, as Enhance writes.
    func raw(_ name: String) {
        var img = PlanarImage(width: 300, height: 200)
        for i in img.data.indices { img.data[i] = 0.12 + Float(i % 300) / 1500 }
        try? EnhanceDNGWriter.write(img, metadata: .init(make: "Test", model: "Camera", software: "Photon tests"), to: photos.appendingPathComponent(name))
    }
    func picture<V: View>(_ name: String, width: CGFloat, height: CGFloat, _ view: V) async {
        let v = NSHostingView(rootView: view.environment(\.colorScheme, .dark))
        let w = QuietPanel(contentRect: NSRect(x: -20000, y: -20000, width: width, height: height), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        w.appearance = NSAppearance(named: .darkAqua); w.contentView = v
        await settle(600); v.layoutSubtreeIfNeeded()
        guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("snapshots/\(name).png"))
    }
    func names() -> [String] { m.items.map(\.master.lastPathComponent) }
    func brightness(_ id: URL) -> Double {
        guard let i = m.thumbnails[id], let cg = i.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return -1 }
        var px = [UInt8](repeating: 0, count: 4)
        CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?
            .draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return Double(px[0])
    }

    func run() async {
        let fm = FileManager.default, stub = ExternalEditing.launcher as? StubLauncher
        check(stub != nil, "an automated run has the launcher that starts nothing")
        guard let stub else { return }
        for f in [photos, dir.appendingPathComponent("snapshots")] { try? fm.createDirectory(at: f, withIntermediateDirectories: true) }
        for (n, name) in ["A.jpg", "B.jpg"].enumerated() { try? FakeCamera.picture(name, shade: UInt8(60 + n * 50), width: 900, height: 600).write(to: photos.appendingPathComponent(name)) }
        raw("C.dng")
        let app = dir.appendingPathComponent("Paint.app")
        try? fm.createDirectory(at: app.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        try? PropertyListSerialization.data(fromPropertyList: ["CFBundleExecutable": "Paint", "CFBundleIdentifier": "test.paint"], format: .xml, options: 0).write(to: app.appendingPathComponent("Contents/Info.plist"))
        guard let paint = try? ExternalApp(bundle: app) else { check(false, "the made-up program is read"); return }
        try? ExternalEditingStore().change { s in
            s.additional = ExternalEditor(app: paint)
            var o = ExternalFileOptions(); o.format = .psd; o.bitDepth = 8; o.colorSpace = .sRGB
            try s.save(ExternalEditor(name: "Paint 8-bit PSD", app: paint, options: o))
        }
        m.open(photos)
        await wait("the folder") { self.m.items.count == 3 && self.m.source != nil }
        m.goToGrid(); await settle()
        let a = m.items[0], raw = m.items[2]
        m.select(a.id); await settle(300)
        m.changeTargets(label: "Exposure") { var e = $0; e.light.exposure = 1; return e }
        m.catalog.set([(a, LibraryMetadata(rating: 3, keywords: ["house"]))])

        // ⌥⌘E: the dialog
        LibraryHarness.press("opt+cmd+e")
        await wait("the dialog") { self.m.externalEdit != nil }
        check(m.externalEdit?.choices == ExternalEditWhat.allCases, "⌥⌘E asks what to edit: all three for a JPEG")
        await settle(900); snap("dialog")
        if let s = m.externalEdit {
            await picture("dialog-options", width: 500, height: 640, ExternalEditSheet(model: m, session: s, showsOptions: true))
            s.run(model: m) { self.m.externalEdit = nil }
        }
        await wait("the copy") { self.m.externalEdit == nil && stub.opened.count == 1 }
        await settle(500)
        let made = photos.appendingPathComponent("A-Edit.tif")
        check(stub.opened.first?.files.map(\.lastPathComponent) == ["A-Edit.tif"] && stub.opened.first?.app.name == "Paint", "Edit a Copy with Adjustments: A-Edit.tif goes to the program, not the original")
        check(names().contains("A-Edit.tif") && fm.fileExists(atPath: made.path), "it's listed beside the original (\(names()))")
        let copy = m.items.first { $0.master.lastPathComponent == "A-Edit.tif" }
        if let c = copy {
            let x = m.metadata(c.id), y = m.metadata(a.id)
            check(x.rating == 3 && x.keywords == ["house"] && x.stack != nil && x.stack?.id == y.stack?.id && x.stack?.top == true, "with its stars and keywords, on top of the stack with the original")
            check(!m.isEdited(c.id), "and no edits of its own: they're in its pixels")
        }
        await settle(700); snap("stacked")

        // the other program saves
        if let c = copy {
            await wait("its thumbnail") { self.m.thumbnails[c.id] != nil }
            let before = brightness(c.id), shown = ExternalEditWatch.shared.shown
            try? FakeCamera.picture("x.tif", shade: 10, width: 900, height: 600).write(to: c.master)          // (a much darker one)
            await wait("the save to be noticed") { ExternalEditWatch.shared.shown > shown }
            await wait("the new thumbnail") { abs(self.brightness(c.id) - before) > 8 }
            check(abs(brightness(c.id) - before) > 8, "saved in the other program: the photo here is shown again (\(Int(before)) to \(Int(brightness(c.id))))")
            m.select(c.id); await settle(900); snap("saved")
        }

        // a RAW
        m.select(raw.id); await settle(300)
        LibraryHarness.press("opt+cmd+e")
        await wait("the dialog") { self.m.externalEdit != nil }
        check(m.externalEdit?.choices == [.copyWithAdjustments], "a RAW: only a copy with its adjustments")
        await settle(900); snap("dialog-raw")
        let rawBefore = try? Data(contentsOf: raw.master)
        m.externalEdit?.what = .original
        m.externalEdit?.run(model: m) {}
        await settle(500)
        check(stub.opened.count == 1, "Edit Original on a RAW is refused even when asked for")
        m.externalEdit = nil; await settle(500)
        check((try? Data(contentsOf: raw.master)) == rawBefore, "and the RAW is as it was")

        // a preset, on two photos
        m.goToGrid(); m.select(m.items.first { $0.master.lastPathComponent == "B.jpg" }!.id)
        if let p = ExternalEditingStore().load().presets.first { m.editIn(p) }
        m.externalEdit?.stack = false
        m.externalEdit?.run(model: m) { self.m.externalEdit = nil }
        await wait("the preset's copy") { stub.opened.count == 2 }
        await settle(500)
        check(stub.opened.last?.files.map(\.lastPathComponent) == ["B-Edit.psd"] && names().contains("B-Edit.psd"), "a preset: B-Edit.psd, listed like any photo")
        if let b = m.items.first(where: { $0.master.lastPathComponent == "B-Edit.psd" }) { check(m.metadata(b.id).stack == nil, "without Stack With Original it isn't stacked") }

        // ⌘E
        check(ExternalEditingStore().load().primary == nil, "⌘E is Compose's until it's changed")
        try? ExternalEditingStore().change { $0.primary = ExternalEditor(app: paint) }
        LibraryHarness.press("cmd+e")
        await wait("the dialog") { self.m.externalEdit != nil }
        check(m.externalEdit?.editor.app.name == "Paint", "with another primary editor, ⌘E asks for that one")
        m.externalEdit = nil; await settle(400)
        await picture("settings", width: 580, height: 1080, Form { ExternalEditorsSettings() }.formStyle(.grouped))
        print("external suite:", passed, "passed,", failed, "failed; started:", 0)
    }
}
