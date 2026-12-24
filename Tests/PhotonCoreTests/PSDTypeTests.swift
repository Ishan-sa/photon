import CoreGraphics
import Foundation
import Testing
@testable import PhotonCore

/// Type in a PSD both ways (PSDType.swift). Every file here is made by the test.
struct PSDTypeTests {
    private func package() throws -> DocumentPackage {
        try DocumentPackage(directory: FileManager.default.temporaryDirectory.appendingPathComponent("psd-type-\(UUID().uuidString).photon")).made()
    }

    private func text(_ s: String, size: Double = 30, _ change: (inout TextRun) -> Void = { _ in }) -> TextContent {
        var r = TextRun(s)
        r.size = size
        change(&r)
        return TextContent(runs: [r], transform: LayerTransform(x: 200, y: 150))
    }

    private func document(_ ts: [TextContent], ppi: Double = 72) -> PhotonDocument {
        PhotonDocument(canvas: DocCanvas(width: 400, height: 300, ppi: ppi), layers: ts.enumerated().map { DocLayer(.text($0.element), name: "Type \($0.offset + 1)") })
    }

    /// The document as a PSD, without Photon's own record when `foreign`.
    private func file(_ d: PhotonDocument, _ p: DocumentPackage, foreign: Bool) throws -> (PSDFile, PSDExport.Report) {
        var (f, r) = try PSDExport.file(d, renderer: DocumentRenderer(package: p))
        if foreign { f.resources.removeAll { $0.id == PSDType.recordResource }; f.resourceNames[PSDType.recordResource] = nil }
        return (f, r)
    }

    private func texts(_ d: PhotonDocument) -> [TextContent] { d.allLayers.compactMap { if case .text(let t) = $0.content { return t }; return nil } }

    @Test func engineDataSyntax() throws {
        let v: EngineValue = .dict([("A", .dict([("Text", .string("(a\\b) \u{0928}\u{5C28} ಠ\r"))])), ("N", .array([.real(1), .real(0.5), .real(-0.25), .int(7)])),
                                    ("B", .bool(true)), ("L", .array([.dict([("X", .int(1))]), .dict([])])), ("S", .name("/Name"))])
        #expect(EngineValue.parse(v.data) == v)
        #expect([1, 0.5, -0.25, 33.33329, 0, -0.000001].map(EngineValue.number) == ["1.0", ".5", "-.25", "33.33329", "0.0", "0.0"])
        // a 'Txt2' block has no outer << >>
        #expect(EngineValue.parse(Data("/0 << /8 [ 1 2.5 ] >> /1 (x)".utf8))?["0"]?["8"]?.items.compactMap(\.number) == [1, 2.5])
        // damaged data ends, whatever it is
        for n in stride(from: 0, to: v.data.count, by: 7) { _ = EngineValue.parse(v.data.prefix(n)) }
    }

    @Test(arguments: [72.0, 300]) func pointTypeIsPhotoshopsOwn(_ ppi: Double) throws {
        let p = try package(), k = 72 / ppi
        var t = text("Hello ", size: 30 * k) { $0.font = "Georgia-Bold"; $0.color = RGB(0.8, 0.2, 0.1); $0.tracking = 50 }
        var second = TextRun("world\nagain"); second.size = 20 * k; second.leading = 28 * k; second.allCaps = true; second.underline = true
        t.runs.append(second)
        t = t.paragraphsStyled { $0.alignment = .center }
        t.transform.rotation = 20; t.transform.scaleX = 1.5; t.transform.scaleY = 1.5
        let (f, report) = try file(document([t], ppi: ppi), p, foreign: true)
        #expect(report.type == ["Type 1"] && report.pixels.isEmpty)
        let result = try PSDImport.read(data: f.write(), into: p)
        let u = try #require(texts(result.document).first)
        #expect(u.plainText == t.plainText && u.runs.map(\.font) == t.runs.map(\.font) && result.warnings.isEmpty)
        // the scale goes into the sizes, as Photoshop shows it
        #expect(zip(u.runs, t.runs).allSatisfy { abs($0.size - $1.size * 1.5) < 0.001 })
        #expect(abs((u.runs[1].leading ?? 0) - 42 * k) < 0.001 && u.runs[0].leading == nil && u.runs[0].tracking == 50)
        #expect(u.runs[1].allCaps && u.runs[1].underline && !u.runs[0].underline)
        #expect(abs(u.runs[0].color.r - 0.8) < 0.001 && u.paragraphStyles.map(\.alignment) == [.center, .center])
        #expect(abs(u.transform.rotation - 20) < 0.001 && abs(u.transform.scaleX - 1) < 0.001)
        // and it's in the same place, drawn from the letters too
        let a = TypeLayout(t, ppi: ppi), b = TypeLayout(u, ppi: ppi)
        let x = a.anchor.applying(t.transform.affine(content: a.size)), y = b.anchor.applying(u.transform.affine(content: b.size))
        #expect(hypot(x.x - y.x, x.y - y.y) < 0.01)
    }

    @Test func paragraphAndVerticalType() throws {
        let p = try package()
        var t = text("One two three four five six seven eight nine ten", size: 18)
        t.boxWidth = 160; t.boxHeight = 120
        t = t.paragraphsStyled { $0.alignment = .justify; $0.indentFirst = 12; $0.spaceAfter = 5; $0.hyphenate = true }
        t.transform.rotation = -90
        var v = text("Up", size: 40)
        v.orientation = .vertical; v.warp = LayerWarp(style: .arcLower, bend: 30)
        let (f, _) = try file(document([t, v]), p, foreign: true)
        let us = texts(try PSDImport.read(data: f.write(), into: p).document)
        try #require(us.count == 2)
        #expect(abs((us[0].boxWidth ?? 0) - 160) < 0.001 && abs((us[0].boxHeight ?? 0) - 120) < 0.001)
        #expect(us[0].paragraphStyle(0) == t.paragraphStyle(0))
        #expect(abs(us[0].transform.x - 200) < 0.001 && abs(us[0].transform.y - 150) < 0.001 && abs(us[0].transform.rotation + 90) < 0.001)
        #expect(us[1].orientation == .vertical && us[1].warp == v.warp)
    }

    /// What only Photon has comes back whole, and not onto pixels something else changed.
    @Test func photonsOwnRecord() throws {
        let p = try package()
        var t = text("Styled") { $0.set(.swash, true); $0.stylisticSets = [1]; $0.axes = ["wght": 300] }
        let style = CharacterTypeStyle.from(t.runs[0], name: "Strong")
        t.runs[0].characterStyle = style.id
        var round = text("Round the circle we go", size: 16)
        round.transform = LayerTransform(x: 0, y: 0)
        round.setCanvasPath(VectorPath.ellipse(in: CGRect(x: 120, y: 60, width: 160, height: 160)), kind: .onPath)
        round.path?.flipped = true
        var d = document([t, round])
        d.typeStyles = TypeStyles(paragraph: [], character: [style])
        var (f, report) = try file(d, p, foreign: false)
        #expect(report.type == ["Type 1"] && report.pixels == ["Type 2"])
        let back = try PSDImport.read(data: f.write(), into: p).document
        #expect(texts(back) == [t, round] && back.typeStyles == d.typeStyles)
        // another program painted over the second layer
        let i = try #require(f.layers.firstIndex { $0.displayName == "Type 2" })
        let blank = PSDChannelBuilder(rows: f.layers[i].rect.height)
        var c = blank
        for _ in 0..<f.layers[i].rect.height { c.append([UInt8](repeating: 255, count: f.layers[i].rect.width)) }
        let a = try #require(f.layers[i].channels.firstIndex { $0.id == -1 })
        f.layers[i].channels[a].data = c.layerChannelData(wide: false)
        let other = try PSDImport.read(data: f.write(), into: p).document
        #expect(texts(other) == [t])
    }

    @Test func variableFontInstancesHavePhotoshopsNames() {
        #expect(PSDType.photoshopFont("Some_Bold-Condensed") == "Some-BoldCondensed" && PSDType.photoshopFont("Georgia-Bold") == "Georgia-Bold")
        #expect(PSDType.fontHere("Georgia-Bold") == "Georgia-Bold" && PSDType.fontHere("No-SuchFont") == nil)
    }

    /// Photoshop's pixels and its block stay until the type is changed.
    @Test func unchangedTypeKeepsItsPixelsAndItsBlock() throws {
        let p = try package(), r = DocumentRenderer(package: p)
        var (f, _) = try file(document([text("As it was", size: 40)]), p, foreign: true)
        // something Photon doesn't know, inside the engine data
        let i = try #require(f.layers[0].blocks.firstIndex { $0.key == PSDType.key })
        var b = try PSDType.read(f.layers[0].blocks[i].data)
        b.engine = b.engine.merging(.dict([("Unknown", .int(42))]))
        let at = try #require(b.text.items.firstIndex { $0.0 == "EngineData" })
        b.text.items[at].1 = .raw(b.engine.data)
        var o = PSDBytes()
        o.bytes(f.layers[0].blocks[i].data.prefix(52)); o.bytes(b.text.blockData); o.u16(1); o.bytes(b.warp.blockData); o.zeros(16); o.align(4)
        f.layers[0].blocks[i].data = o.data
        // and pixels no layout of ours would draw: solid black
        var solid = PSDChannelBuilder(rows: f.layers[0].rect.height)
        for _ in 0..<f.layers[0].rect.height { solid.append([UInt8](repeating: 255, count: f.layers[0].rect.width)) }
        let alpha = try #require(f.layers[0].channels.firstIndex { $0.id == -1 })
        f.layers[0].channels[alpha].data = solid.layerChannelData(wide: false)
        let engine = Data("/0 << /1 1234 >>".utf8)
        f.globalBlocks.append(PSDFile.Block(key: PSDType.engineKey, data: engine))
        let rect = f.layers[0].rect

        var d = try PSDImport.read(data: f.write(), into: p).document
        let id = d.layers[0].id
        func alphaAt(_ x: Int, _ y: Int, _ d: PhotonDocument) throws -> UInt8 {
            var px = [UInt8](repeating: 0, count: 4)
            let img = r.render(d, scale: 1)
            DocumentRenderer.context.render(img, toBitmap: &px, rowBytes: 4, bounds: CGRect(x: x, y: 300 - 1 - y, width: 1, height: 1), format: .RGBA8, colorSpace: nil)
            return px[3]
        }
        #expect(texts(d)[0].plainText == "As it was" && texts(d)[0].psdOffset == .zero)
        #expect(try alphaAt(rect.left + 1, rect.top + 1, d) == 255)
        // a layer mask stays where it is, and goes along
        d.layers[0].mask = DocumentMaskOps.mask(revealing: [.rectangle(CGRect(x: rect.left - 20, y: rect.top - 20, width: rect.width / 2 + 20, height: rect.height + 40))],
                                                        layer: d.layers[0], in: d)
        let (masked, _) = try file(d, p, foreign: true)
        let m = try PSDImport.read(data: masked.write(), into: p).document
        #expect(m.layers[0].mask?.linked == true && texts(m)[0].psdOffset == .zero)
        let y = (rect.top + rect.bottom) / 2
        for x in [rect.left + 20, rect.right - 20] { #expect(try alphaAt(x, y, m) == (alphaAt(x, y, d)), "\(x)") }
        #expect(try alphaAt(rect.left + 20, y, m) == 255 && alphaAt(rect.right - 20, y, m) == 0)
        d.layers[0].mask = nil
        #expect(d.referencedFiles.count >= 3)
        // saved and opened as a Photon document: the same
        let again = try JSONDecoder().decode(PhotonDocument.self, from: JSONEncoder().encode(d))
        #expect(again == d && texts(again)[0].psdOffset == .zero)

        // moved: the pixels go along, and the block with only its place changed
        d.update(id) { $0.content.transform?.x += 30; $0.content.transform?.y -= 10 }
        #expect(try alphaAt(rect.right + 25, rect.top + 1, d) == 255)
        #expect(try alphaAt(rect.left + 1, rect.top + 1, d) == 0)
        let (g, report) = try file(d, p, foreign: false)
        #expect(report.type == ["Type 1"] && g.resource(PSDType.recordResource) == nil)
        let sent = try #require(g.layers[0].block(PSDType.key))
        #expect(sent.count == o.data.count && sent.dropFirst(50) == o.data.dropFirst(50) && sent.prefix(34) == o.data.prefix(34))
        #expect(try PSDType.read(sent).engine["Unknown"]?.number == 42)
        #expect(g.globalBlocks.first { $0.key == PSDType.engineKey }?.data == engine)
        #expect(g.layers[0].rect.left == rect.left + 30 && g.layers[0].rect.top == rect.top - 10)

        // changed: Photon's own letters, a new block, and the old engine data doesn't go
        d.update(id) { if case .text(var t) = $0.content { t.runs[0].text = "As it is"; $0.content = .text(t) } }
        #expect(texts(d)[0].psdOffset == nil)
        let (h, _) = try file(d, p, foreign: false)
        #expect(try PSDType.read(try #require(h.layers[0].block(PSDType.key))).engine["Unknown"] == nil)
        #expect(!h.globalBlocks.contains { $0.key == PSDType.engineKey } && h.resource(PSDType.recordResource) != nil)
    }

    /// 'Txt2' as the open readers name its keys: a frame's Bézier segments, its kind and its range.
    @Test func typeOnAPathFromTheEngineData() throws {
        let e = try #require(EngineValue.parse(Data("""
        /0 << /8 << /0 [ << /0 << /1 << /0 [ 0.0 0.0 10.0 0.0 20.0 0.0 30.0 0.0 30.0 0.0 40.0 0.0 50.0 10.0 60.0 10.0 ] >> \
        /2 << /0 2 /6 [ .5 2.0 ] /11 << /0 true >> >> >> >> ] >> >>
        """.utf8)))
        let p = try #require(PSDType.path(e, index: 0))
        #expect(p.kind == .onPath && p.start == 0.5 && p.end == 2 && p.flipped)
        #expect(p.path.subpaths[0].nodes.map(\.anchor) == [CGPoint(x: 0, y: 0), CGPoint(x: 30, y: 0), CGPoint(x: 60, y: 10)] && !p.path.subpaths[0].closed)
        #expect(PSDType.path(e, index: 1) == nil)
    }

    @Test func documentsWithoutTypeAreWrittenAsBefore() throws {
        let p = try package()
        let d = PhotonDocument(canvas: DocCanvas(width: 20, height: 20), layers: [DocLayer(.fill(FillContent(.solid(.white))), name: "White")])
        let (f, _) = try file(d, p, foreign: false)
        #expect(f.resource(PSDType.recordResource) == nil)
        let json = String(decoding: try JSONEncoder().encode(document([text("x")])), as: UTF8.self)
        #expect(!json.contains("psd") && !json.contains("typeStyles"))
    }
}

private extension DocumentPackage {
    func made() throws -> DocumentPackage {
        for d in [directory, assetsDirectory, masksDirectory] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        return self
    }
}
