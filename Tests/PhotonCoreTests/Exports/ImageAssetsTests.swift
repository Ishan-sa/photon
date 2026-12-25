import CoreGraphics
import Foundation
import Testing
@testable import PhotonCore

/// File ▸ Generate ▸ Image Assets.
@Suite struct ImageAssetsTests {
    @Test func names() {
        func f(_ s: String) -> [String] {
            ImageAssets.parse(s, ppi: 100).specs.map { x in
                let z = x.size.map { z in z.percent.map { "\($0)% " } ?? "\(z.width.map { "\($0)" } ?? "?")x\(z.height.map { "\($0)" } ?? "?") " } ?? ""
                return "\(z)\(x.file) \(x.kind.rawValue)\(x.kind == .jpg ? " \(x.quality)" : "")"
            }
        }
        #expect(f("logo.png") == ["logo.png png32"] && f("logo.PNG24") == ["logo.png png24"] && f("a.png8") == ["a.png png8"] && f("a.gif") == ["a.gif gif"] && f("a.svg") == ["a.svg svg"])
        #expect(f("50% hero@0.5x.jpg8") == ["50.0% hero@0.5x.jpg jpg 80"])
        #expect(f("a.jpg") == ["a.jpg jpg 90"] && f("a.jpg75%") == ["a.jpg jpg 75"] && f("a.jpeg-10") == ["a.jpeg jpg 100"])
        #expect(f("200x100 a.png, 48x? b.gif + ? x 2in c.png") == ["200.0x100.0 a.png png32", "48.0x? b.gif gif", "?x200.0 c.png png32"])
        #expect(f("3 x 4 in d.png") == ["300.0x400.0 d.png png32"] && f("254mm x 2.54cm e.png") == ["1000.0x100.0 e.png png32"])
        #expect(f("icons/small/logo.png, 200% logo@2x.png") == ["icons/small/logo.png png32", "200.0% logo@2x.png png32"])
        #expect(f("100x100.png") == ["100x100.png png32"] && f("2x.png") == ["2x.png png32"])
        for plain in ["Layer 1", "photo.jpg copy", "v1.2", "Background", "a.tiff", ""] { #expect(ImageAssets.parse(plain).specs.isEmpty && ImageAssets.parse(plain).wrong.isEmpty, "\(plain)") }
        for bad in ["a.png12", "a.jpg11", "a.jpg0%", "a.gif5", "../a.png", "/a.png", "x/../../a.png", ".hidden/a.png", "0% a.png", "?x? a.png", ".png"] {
            let r = ImageAssets.parse(bad)
            #expect(r.specs.isEmpty && r.wrong.count == 1, "\(bad) \(r)")
        }
        let p = ImageAssets.presets("default 50% lo/ + 200% hi/@2x, plain/")
        #expect(p == [.init(scale: 0.5, folder: "lo/"), .init(scale: 2, folder: "hi/", ending: "@2x"), .init(folder: "plain/")])
        #expect(ImageAssets.presets("Default") == nil && ImageAssets.presets("defaults 5%") == nil)
    }

    static func files(_ u: URL) -> [String] {
        ((try? FileManager.default.subpathsOfDirectory(atPath: u.path)) ?? []).filter { var d: ObjCBool = false; return FileManager.default.fileExists(atPath: u.appendingPathComponent($0).path, isDirectory: &d) && !d.boolValue }.sorted()
    }
    static func size(_ u: URL) throws -> [Int] { let i = try ExportsBench.image(u); return [i.width, i.height] }

    @Test func making() throws {
        var b = try ExportsBench(100, 80)
        defer { b.clean() }
        let f = ImageAssets.folder(for: b.package.directory)
        #expect(f.lastPathComponent == "doc-assets")
        // partly off the canvas, and hidden: made whole all the same
        var logo = try b.solid("logo.png, 50% small/logo.jpg9, 80x10 wide.gif, logo.svg, l8.png8, l24.png24", CGRect(x: -10, y: 20, width: 40, height: 20), [1, 0, 0])
        logo.visible = false
        let group = DocLayer(.group(GroupContent(children: [try b.solid("In", CGRect(x: 50, y: 10, width: 10, height: 10), [0, 0, 1]), try b.solid("In 2", CGRect(x: 80, y: 40, width: 10, height: 20), [0, 1, 0])])), name: "both.png")
        b.doc.layers = [try b.solid("Back", CGRect(x: 0, y: 0, width: 100, height: 80), [1, 1, 1]), logo, group, try b.solid("empty.png", CGRect(x: 0, y: 0, width: 5, height: 5), [0, 0, 0, 0]), DocLayer(.adjustment(.invert), name: "adjust.png")]
        let one = try ImageAssets.update(b.doc, renderer: b.renderer, folder: f)
        #expect(Self.files(f) == ["both.png", "errors.txt", "l24.png", "l8.png", "logo.png", "logo.svg", "small/logo.jpg", "wide.gif"], "\(Self.files(f))")
        let errors = try String(contentsOf: f.appendingPathComponent("errors.txt"), encoding: .utf8)
        #expect(one.wrong.count == 2 && errors.contains("adjust.png"), "\(errors)")
        for (n, s) in [("logo.png", [40, 20]), ("small/logo.jpg", [20, 10]), ("wide.gif", [80, 10]), ("both.png", [40, 50]), ("l8.png", [40, 20])] { #expect(try Self.size(f.appendingPathComponent(n)) == s, "\(n)") }
        let both = ExportsBench.rgba(try ExportsBench.image(f.appendingPathComponent("both.png")))
        #expect(near(both(5, 5), [0, 0, 255, 255]) && both(20, 5)[3] == 0 && near(both(35, 40), [0, 255, 0, 255]))
        #expect(near(ExportsBench.rgba(try ExportsBench.image(f.appendingPathComponent("small/logo.jpg")))(10, 5), [255, 0, 0, 255], 4))

        // nothing to do; then only what changed
        let two = try ImageAssets.update(b.doc, renderer: b.renderer, folder: f, state: one.state)
        #expect(two.written.isEmpty && two.removed.isEmpty)
        b.doc.layers[4].name = "Invert"; b.doc.layers[3].name = "Empty"
        b.doc.layers[2].opacity = 0.5
        let three = try ImageAssets.update(b.doc, renderer: b.renderer, folder: f, state: two.state)
        #expect(three.written.map(\.lastPathComponent) == ["both.png"] && !Self.files(f).contains("errors.txt"))
        // a file of somebody else's stays when a layer is renamed; its own goes, and the empty folder
        try Data("mine".utf8).write(to: f.appendingPathComponent("mine.txt"))
        b.doc.layers[1].name = "logo.png"
        let four = try ImageAssets.update(b.doc, renderer: b.renderer, folder: f, state: three.state)
        #expect(four.removed.count == 5 && Self.files(f) == ["both.png", "logo.png", "mine.txt"] && !FileManager.default.fileExists(atPath: f.appendingPathComponent("small").path))
        // one somebody threw away comes back
        try FileManager.default.removeItem(at: f.appendingPathComponent("logo.png"))
        #expect(try ImageAssets.update(b.doc, renderer: b.renderer, folder: f, state: four.state).written.count == 1)
    }

    @Test func defaultLayer() throws {
        var b = try ExportsBench(100, 80)
        defer { b.clean() }
        b.doc.layers = [try b.solid("50% a.png, sub/b.png", CGRect(x: 0, y: 0, width: 40, height: 20), [1, 0, 0]), DocLayer(.group(GroupContent()), name: "default 50% lo/ + 200% hi/@2x")]
        let f = b.folder.appendingPathComponent("doc-assets"), made = try ImageAssets.update(b.doc, renderer: b.renderer, folder: f)
        #expect(made.wrong.isEmpty && Self.files(f) == ["hi/a@2x.png", "hi/sub/b@2x.png", "lo/a.png", "lo/sub/b.png"], "\(Self.files(f)) \(made.wrong)")
        #expect(try Self.size(f.appendingPathComponent("hi/sub/b@2x.png")) == [80, 40] && Self.size(f.appendingPathComponent("lo/a.png")) == [10, 5])
    }

    @Test func theSwitchIsSaved() throws {
        var b = try ExportsBench()
        defer { b.clean() }
        b.doc.imageAssets = true
        try b.package.write(b.doc)
        #expect(try b.package.read().imageAssets == true)
    }
}

/// File ▸ Package.
@Suite struct DocumentPackagingTests {
    /// Every file under `u`: its bytes and date.
    static func state(_ u: URL) -> [String: String] {
        let fm = FileManager.default
        return ((try? fm.subpathsOfDirectory(atPath: u.path)) ?? []).reduce(into: [:]) { o, p in
            let f = u.appendingPathComponent(p), a = try? fm.attributesOfItem(atPath: f.path)
            guard a?[.type] as? FileAttributeType == .typeRegular else { return }
            o[p] = "\((try? Data(contentsOf: f))?.hashValue ?? 0) \(String(describing: a?[.modificationDate]))"
        }
    }

    @Test func aFolderToHandOver() throws {
        let fm = FileManager.default
        var b = try ExportsBench(100, 80)
        defer { b.clean() }
        let away = b.folder.appendingPathComponent("originals"), other = away.appendingPathComponent("more")
        try fm.createDirectory(at: other, withIntermediateDirectories: true)
        func photo(_ u: URL, _ c: [Double]) throws {
            var x = LayersToFiles(); x.file = LayerFileOptions(.png24)
            var s = try ExportsBench(20, 10); defer { s.clean() }
            s.doc.layers = [try s.solid("a", CGRect(x: 0, y: 0, width: 20, height: 10), c)]
            try fm.moveItem(at: try x.run(s.doc, renderer: s.renderer, to: s.out).files[0], to: u)
        }
        try photo(away.appendingPathComponent("photo.png"), [1, 0, 0]); try photo(other.appendingPathComponent("photo.png"), [0, 1, 0]); try photo(other.appendingPathComponent("deep.png"), [0, 0, 1])
        try photo(other.appendingPathComponent("gone.png"), [0, 0, 0])
        // a linked document that links to a photo itself
        var inner = try ExportsBench(20, 10)
        defer { inner.clean() }
        inner.doc.layers = [try LinkedAssets.linkedLayer(for: other.appendingPathComponent("deep.png"), canvas: inner.doc.canvas)]
        try inner.package.write(inner.doc)
        try fm.moveItem(at: inner.package.directory, to: away.appendingPathComponent("logo.photon"))
        b.doc.layers = try [away.appendingPathComponent("photo.png"), other.appendingPathComponent("photo.png"), away.appendingPathComponent("logo.photon"), other.appendingPathComponent("gone.png")].enumerated().map { i, u in
            var l = try LinkedAssets.linkedLayer(for: u, canvas: b.doc.canvas)
            l.name = "Layer \(i + 1)"
            if case .image(var c) = l.content { c.transform = LayerTransform(x: 15 + Double(i) * 22, y: 40); l.content = .image(c) }
            return l
        }
        // and one nested in a smart object
        let nest = DocLayer(.image({ guard case .image(let c) = b.doc.layers[0].content else { fatalError() }; return c }()), name: "Inside")
        b.doc.layers.append(nest)
        _ = try LinkedAssets.convertToSmartObject([nest.id], in: &b.doc, package: b.package)
        b.doc.source = "/somewhere/of/mine.jpg"
        try b.package.write(b.doc)
        let gone = LayerFileOptions.picture(b.doc, renderer: b.renderer, inks: false, transparent: false)
        #expect(gone != nil)
        try fm.removeItem(at: other.appendingPathComponent("gone.png"))
        let before = Self.state(away), own = Self.state(b.package.directory)
        let want = ExportsBench.rgba(try #require(LayerFileOptions.picture(b.doc, renderer: b.renderer, inks: false, transparent: false)))

        let made = try DocumentPackaging.run(b.doc, package: b.package, name: "Card", to: b.out)
        #expect(Self.state(away) == before && Self.state(b.package.directory) == own)
        #expect(made.folder.lastPathComponent == "Card Folder" && Set(made.linked.map(\.lastPathComponent)) == ["photo.png", "photo-2.png", "logo.photon", "deep.png"] && made.missing.count == 1)
        #expect(Set(try fm.contentsOfDirectory(atPath: made.folder.path)) == ["Card.photon", "Card Report.txt", "Links"])
        let report = try String(contentsOf: made.report, encoding: .utf8)
        #expect(report.contains("Links/photo.png") && report.contains("MISSING FILES") && report.contains("gone.png") && report.contains("in “logo.photon”"), "\(report)")

        // the originals away and the folder moved: everything is still found, and nothing says it needs updating
        try fm.moveItem(at: away, to: b.folder.appendingPathComponent("elsewhere"))
        let moved = b.folder.appendingPathComponent("moved")
        try fm.moveItem(at: made.folder, to: moved)
        let p = DocumentPackage(directory: moved.appendingPathComponent("Card.photon")), d = try p.read()
        #expect(d.source == nil)
        #expect(d.layers.prefix(3).allSatisfy { l in if case .image(let i) = l.content { return LinkedAssets.state(i, package: p) == .linked && i.linkedPath!.contains("/moved/Links/") }; return false })
        let got = ExportsBench.rgba(try #require(LayerFileOptions.picture(d, renderer: DocumentRenderer(package: p), inks: false, transparent: false)))
        for x in [15, 37, 59] { #expect(near(got(x, 40), want(x, 40)) && got(x, 40) != [255, 255, 255, 255], "\(x) \(got(x, 40)) \(want(x, 40))") }

        // never over the one that's there
        #expect(try DocumentPackaging.run(b.doc, package: b.package, name: "Card", to: b.out).folder.lastPathComponent == "Card Folder")
        #expect(try DocumentPackaging.run(b.doc, package: b.package, name: "Card", to: b.out).folder.lastPathComponent == "Card Folder 2")
        #expect(throws: CancellationError.self) { try DocumentPackaging.run(b.doc, package: b.package, name: "Stopped", to: b.out) { _ in false } }
        #expect(try fm.contentsOfDirectory(atPath: b.out.path).allSatisfy { !$0.hasPrefix(".") && !$0.hasPrefix("Stopped") })
    }
}

/// File ▸ Import ▸ Video Frames to Layers.
@Suite struct VideoFramesToLayersTests {
    static func clip(_ seconds: Double = 1, turn: Int = 0) throws -> (folder: URL, clip: URL) {
        let f = FileManager.default.temporaryDirectory.appendingPathComponent("photon-frames-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: f, withIntermediateDirectories: true)
        var o = VideoSynth.Options()
        o.seconds = seconds; o.keyframes = 10; o.turn = turn
        try VideoSynth.write(to: f.appendingPathComponent("clip.mov"), o)
        return (f, f.appendingPathComponent("clip.mov"))
    }
    static func numbers(_ m: VideoFramesToLayers.Made) -> [Int?] {
        m.layers.map { id in
            guard case .paint(let p)? = m.document.layer(id)?.content, let a = p.bitmapAssetID, let cg = m.package.bitmap(a) else { return nil }
            return VideoSynth.number(of: cg)
        }
    }

    @Test func wholeClipAndRange() throws {
        let (f, u) = try Self.clip()
        defer { try? FileManager.default.removeItem(at: f) }
        func run(_ v: VideoFramesToLayers) throws -> VideoFramesToLayers.Made { try v.run(u, package: { DocumentPackage(directory: f.appendingPathComponent("\(UUID().uuidString).photon")) }) }
        let all = try run(VideoFramesToLayers()), info = VideoInfo.read(u)
        #expect(Self.numbers(all) == (0..<30).map { $0 } && VideoFramesToLayers().count(info) == 30)
        #expect(all.document.layers.map(\.name).first == "Layer 1" && all.document.canvas.width == 320 && all.document.canvas.height == 180 && all.document.canvas.bitDepth == 8)
        let a = try #require(all.document.animation)
        // 30 a second in hundredths: some are 0.03 and some 0.04, and together they last as long as the clip
        #expect(a.frames.count == 30 && abs(a.duration - 1) < 0.011 && Set(a.frames.map(\.delay)).isSubset(of: [0.03, 0.04]), "\(a.duration)")
        for (i, x) in a.frames.enumerated() { #expect(all.document.showing(frame: x.id).layers.enumerated().allSatisfy { $0.element.visible == ($0.offset == i) }) }

        var v = VideoFramesToLayers()
        v.start = 0.5; v.end = 0.8; v.every = 3; v.makeAnimation = false
        let some = try run(v)
        #expect(Self.numbers(some) == [15, 18, 21] && v.count(info) == 3 && some.document.animation == nil && some.document.layers.map(\.visible) == [false, false, true], "\(Self.numbers(some))")
        v.start = 0.51; v.end = nil; v.every = 5                                     // the frame that's on at 0.51 s
        #expect(Self.numbers(try run(v)) == [15, 20, 25])
        v.start = 5
        #expect(throws: (any Error).self) { try run(v) }
        v.start = nil; v.every = 0
        #expect(throws: (any Error).self) { try run(v) }
        #expect(throws: CancellationError.self) { try VideoFramesToLayers().run(u, package: { DocumentPackage(directory: f.appendingPathComponent("x.photon")) }) { $0 < 4 } }
    }

    @Test func standsUpAndSaves() throws {
        let (f, u) = try Self.clip(0.2, turn: 90)
        defer { try? FileManager.default.removeItem(at: f) }
        let m = try VideoFramesToLayers().run(u, package: { DocumentPackage(directory: f.appendingPathComponent("up.photon")) })
        #expect(m.document.canvas.width == 180 && m.document.canvas.height == 320 && m.layers.count == 6)
        try m.package.write(m.document)
        #expect(try m.package.read().animation?.frames.count == 6)
    }

    @Test func tooMany() throws {
        let (f, u) = try Self.clip(0.2)
        defer { try? FileManager.default.removeItem(at: f) }
        var i = VideoInfo.read(u)
        i.duration = 100
        #expect(VideoFramesToLayers().count(i) == 3000)
    }
}
