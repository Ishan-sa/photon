import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import PhotonCore

/// Image ▸ Variables, data sets from a text file, and a file for each.
@Suite struct VariablesTests {
    let dir: URL
    init() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("photon-variables-\(UUID().uuidString)", isDirectory: true)
        try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    /// A flat picture of a colour.
    @discardableResult func picture(_ name: String, _ w: Int, _ h: Int, _ c: (CGFloat, CGFloat, CGFloat)) throws -> URL {
        let x = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        x.setFillColor(CGColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: 1)); x.fill(CGRect(x: 0, y: 0, width: w, height: h))
        let u = dir.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        let d = try #require(CGImageDestinationCreateWithURL(u as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(d, try #require(x.makeImage()), nil)
        #expect(CGImageDestinationFinalize(d))
        return u
    }

    /// A card: a white Background, a picture in 20,20,100,60, an address and a SOLD group.
    func card() throws -> (PhotonDocument, DocumentPackage) {
        let p = DocumentPackage(directory: dir.appendingPathComponent("card-\(UUID().uuidString).photon"))
        try p.ensureFolders()
        var d = PhotonDocument(canvas: DocCanvas(width: 240, height: 160, ppi: 72))
        var back = DocLayer(.fill(FillContent(.solid(.white))), name: "Background"); back.isBackground = true
        var photo = try DocumentFactory.imageLayer(for: try picture("first.png", 100, 60, (0.5, 0.5, 0.5)), canvas: d.canvas, into: p)
        photo.name = "Photo"; photo.content.transform = LayerTransform(x: 70, y: 50)
        var run = TextRun("Address"); run.size = 14
        let words = DocLayer(.text(TextContent(runs: [run], transform: LayerTransform(x: 120, y: 120))))
        var sold = DocLayer(.group(GroupContent(children: [DocLayer(.fill(FillContent(.solid(RGB(1, 0, 0)))))])), name: "Sold")
        sold.visible = false
        d.layers = [back, photo, words, sold]
        try p.write(d)
        return (d, p)
    }
    func id(_ d: PhotonDocument, _ n: String) -> UUID { d.allLayers.first { $0.name == n }!.id }
    func defined(_ method: LayerVariables.Method = .fit, _ at: CanvasAnchor = .center, clip: Bool = false) throws -> (PhotonDocument, DocumentPackage) {
        var (d, p) = try card()
        try d.setVariables(LayerVariables(pixels: "photo", method: method, alignment: at, clip: clip), on: id(d, "Photo"))
        try d.setVariables(LayerVariables(text: "address"), on: id(d, "Address"))
        try d.setVariables(LayerVariables(visibility: "sold"), on: id(d, "Sold"))
        return (d, p)
    }
    func box(_ d: PhotonDocument, _ n: UUID) -> CGRect { DocumentRenderer.bounds(of: d.layer(n)!, in: d)! }
    func near(_ a: CGRect, _ b: CGRect) -> Bool { abs(a.minX - b.minX) < 0.01 && abs(a.minY - b.minY) < 0.01 && abs(a.width - b.width) < 0.01 && abs(a.height - b.height) < 0.01 }
    func colour(_ d: PhotonDocument, _ p: DocumentPackage, _ x: Int, _ y: Int) -> [Int] {
        let r = DocumentRenderer(package: p)
        let cg = r.cgImage(r.render(d, scale: 1), colorSpace: .sRGB)!.cropping(to: CGRect(x: x, y: y, width: 1, height: 1))!
        let c = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let b = c.data!.assumingMemoryBound(to: UInt8.self)
        return (0..<3).map { Int(b[$0]) }
    }

    @Test func definingAndNames() throws {
        var (d, _) = try defined()
        #expect(d.variables.map(\.name) == ["sold", "address", "photo"] && d.variables.map(\.kind) == [.visibility, .text, .pixels])
        for bad in ["", "1st", "two words", "price$", "é è"] { #expect(LayerVariables.problem(bad) != nil, "\(bad)") }
        for good in ["price", "_x", ":x", "a.b-c_d:9", "Ä1"] { #expect(LayerVariables.problem(good) == nil, "\(good)") }
        #expect(throws: VariableError.background) { try d.setVariables(LayerVariables(visibility: "x"), on: id(d, "Background")) }
        #expect(throws: VariableError.kind("Photo", .text)) { try d.setVariables(LayerVariables(text: "x"), on: id(d, "Photo")) }
        #expect(throws: VariableError.taken("address", .text)) { try d.setVariables(LayerVariables(visibility: "address"), on: id(d, "Photo")) }
        #expect(throws: VariableError.taken("a", .pixels)) { try d.setVariables(LayerVariables(visibility: "a", pixels: "a"), on: id(d, "Photo")) }
        // two layers with one variable
        try d.setVariables(LayerVariables(visibility: "sold", pixels: "photo"), on: id(d, "Photo"))
        #expect(d.variables.first { $0.name == "sold" }?.layers.count == 2)
        // a new name keeps the values
        d.dataSets = [DataSet(name: "One", values: ["address": "12 Fake St", "sold": "true"])]
        try d.setVariables(LayerVariables(text: "street"), on: id(d, "Address"))
        #expect(d.dataSets[0].values == ["street": "12 Fake St", "sold": "true"])
        #expect(d.freeVariableName(.text) == "TextReplacement1")
        try d.setVariables(LayerVariables(), on: id(d, "Address"))
        #expect(d.layer(id(d, "Address"))?.variables == nil)
    }

    @Test func savedWithTheDocument() throws {
        var (d, p) = try defined(.fill, .topLeft, clip: true)
        d.dataSets = [DataSet(name: "One", values: ["address": "a", "photo": try picture("x.png", 30, 30, (1, 0, 0)).path])]
        d = try d.dataSets[0].apply(to: d, package: p)
        d.appliedDataSet = d.dataSets[0].id
        try p.write(d)
        #expect(try p.read() == d)
        // a damaged data set doesn't take the document with it
        var j = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: p.documentURL)) as? [String: Any])
        j["dataSets"] = [["name": 4, "values": "no"], "what"]
        try JSONSerialization.data(withJSONObject: j).write(to: p.documentURL)
        #expect(try p.read().layers.count == 4)
    }

    /// The layer's box is 20,20,100,60; the picture is 200 × 40.
    @Test func methodsAndAlignment() throws {
        let wide = try picture("wide.png", 200, 40, (0, 0, 1))
        for (m, a, want) in [(LayerVariables.Method.fit, CanvasAnchor.center, CGRect(x: 20, y: 40, width: 100, height: 20)), (.fit, .top, CGRect(x: 20, y: 20, width: 100, height: 20)),
                             (.fit, .bottomRight, CGRect(x: 20, y: 60, width: 100, height: 20)), (.fill, .center, CGRect(x: -80, y: 20, width: 300, height: 60)),
                             (.fill, .left, CGRect(x: 20, y: 20, width: 300, height: 60)), (.asIs, .center, CGRect(x: -30, y: 30, width: 200, height: 40)),
                             (.asIs, .bottomRight, CGRect(x: -80, y: 40, width: 200, height: 40)), (.conform, .topLeft, CGRect(x: 20, y: 20, width: 100, height: 60))] {
            var (d, p) = try defined(m, a)
            let photo = id(d, "Photo")
            d = try DataSet(name: "", values: ["photo": wide.path]).apply(to: d, package: p)
            #expect(near(box(d, photo), want), "\(m) \(a): \(box(d, photo))")
            // the next one goes in the same box, not in the last picture's
            d = try DataSet(name: "", values: ["photo": try picture("tall.png", 30, 60, (0, 1, 0)).path]).apply(to: d, package: p)
            d = try DataSet(name: "", values: ["photo": wide.path]).apply(to: d, package: p)
            #expect(near(box(d, photo), want), "\(m) \(a) again: \(box(d, photo))")
        }
    }

    @Test func theBoxFollowsTheLayer() throws {
        var (d, p) = try defined()
        let photo = id(d, "Photo"), wide = try picture("wide.png", 200, 40, (0, 0, 1)), tall = try picture("tall.png", 30, 60, (0, 1, 0))
        d = try DataSet(name: "", values: ["photo": wide.path]).apply(to: d, package: p)
        d.update(photo) { $0.content.transform!.x += 50; $0.content.transform!.y += 10 }
        d = try DataSet(name: "", values: ["photo": tall.path]).apply(to: d, package: p)
        #expect(near(box(d, photo), CGRect(x: 105, y: 30, width: 30, height: 60)), "\(box(d, photo))")
        // half as big: so is the box
        d.update(photo) { $0.content.transform!.scaleX = 0.5; $0.content.transform!.scaleY = 0.5 }
        d = try DataSet(name: "", values: ["photo": wide.path]).apply(to: d, package: p)
        #expect(near(box(d, photo), CGRect(x: 95, y: 55, width: 50, height: 10)), "\(box(d, photo))")
    }

    @Test func clipToBoundingBox() throws {
        var (d, p) = try defined(.fill, .center, clip: true)
        let photo = id(d, "Photo"), wide = try picture("wide.png", 200, 40, (0, 0, 1))
        func check(_ d: PhotonDocument) {
            #expect(colour(d, p, 70, 50) == [0, 0, 255] && colour(d, p, 22, 22) == [0, 0, 255] && colour(d, p, 118, 78) == [0, 0, 255])
            #expect(colour(d, p, 17, 50) == [255, 255, 255] && colour(d, p, 123, 50) == [255, 255, 255])
        }
        d = try DataSet(name: "", values: ["photo": wide.path]).apply(to: d, package: p)
        check(d)
        d = try DataSet(name: "", values: ["photo": wide.path]).apply(to: d, package: p)
        check(d)
        #expect(d.layer(photo)?.vectorMask?.path.subpaths.count == 1)
        // without Clip the mask goes
        var v = try #require(d.layer(photo)?.variables); v.clip = false
        try d.setVariables(v, on: photo)
        d = try DataSet(name: "", values: ["photo": wide.path]).apply(to: d, package: p)
        #expect(d.layer(photo)?.vectorMask == nil && colour(d, p, 160, 50) == [0, 0, 255])

        // a vector mask of the layer's own stays, where it was
        var (e, q) = try defined(.fill, .center, clip: true)
        let l = id(e, "Photo")
        let own = PathEditing.vectorMask(canvasPath: .rectangle(CGRect(x: 60, y: 0, width: 160, height: 160)), for: e.layer(l)!, in: e)
        e.update(l) { $0.vectorMask = own }
        for _ in 0..<2 { e = try DataSet(name: "", values: ["photo": wide.path]).apply(to: e, package: q) }
        #expect(colour(e, q, 40, 50) == [255, 255, 255] && colour(e, q, 90, 50) == [0, 0, 255] && colour(e, q, 140, 50) == [255, 255, 255])
        #expect(e.layer(l)?.vectorMask?.path.subpaths.count == 2)
    }

    @Test func textAndVisibility() throws {
        var (d, p) = try defined()
        let words = id(d, "Address"), was = box(d, words)
        d.update(words) { if case .text(var t) = $0.content { t.runs[0].color = RGB(1, 0, 0); var r = TextRun(" more"); r.size = 14; r.color = RGB(0, 0, 1); t.runs.append(r); $0.content = .text(t) } }
        let start = box(d, words)
        d = try DataSet(name: "", values: ["address": "48 Imaginary Avenue\r\nNorth", "sold": "TRUE"]).apply(to: d, package: p)
        guard case .text(let t)? = d.layer(words)?.content else { Issue.record("no text"); return }
        #expect(t.plainText == "48 Imaginary Avenue\nNorth" && t.runs.count == 1 && t.runs[0].color == RGB(1, 0, 0) && t.runs[0].size == 14)
        #expect(d.layer(id(d, "Sold"))?.visible == true)
        // left-aligned point text: its left edge and first line stay
        #expect(abs(box(d, words).minX - start.minX) < 0.6 && abs(box(d, words).minY - start.minY) < 0.6 && start.minX <= was.minX + 0.01, "\(start) → \(box(d, words))")
        // nothing, then something again: the style comes back with it
        d = try DataSet(name: "", values: ["address": ""]).apply(to: d, package: p)
        d = try DataSet(name: "", values: ["address": "Back"]).apply(to: d, package: p)
        guard case .text(let u)? = d.layer(words)?.content else { Issue.record("no text"); return }
        #expect(u.plainText == "Back" && u.runs[0].size == 14 && u.runs[0].color == RGB(1, 0, 0))
        #expect(throws: VariableError.value("sold", "maybe")) { try DataSet(name: "", values: ["sold": "maybe"]).apply(to: d, package: p) }
        // what a set doesn't name stays
        #expect(try DataSet(name: "", values: ["other": "x"]).apply(to: d, package: p) == d)
        #expect(throws: VariableError.self) { try DataSet(name: "", values: ["photo": "/nowhere/x.png"]).apply(to: d, package: p) }
    }

    /// Convert to Smart Object makes one as big as the canvas: the box is what's in it.
    @Test func aSmartObjectOfLayers() throws {
        var (d, p) = try card()
        d.layers = [d.layers[0], DocLayer(.shape(ShapeContent(path: .rectangle(CGRect(x: 0, y: 0, width: 80, height: 40)), fill: FillContent(.solid(RGB(1, 0, 0))), transform: LayerTransform(x: 100, y: 60))), name: "Box")]
        let b = id(d, "Box"), made = try #require(try LinkedAssets.convertToSmartObject([b], in: &d, package: p))
        d.update(made) { $0.variables = LayerVariables(pixels: "photo", method: .conform) }
        d = try DataSet(name: "", values: ["photo": try picture("wide.png", 200, 40, (0, 0, 1)).path]).apply(to: d, package: p)
        #expect(near(box(d, made), CGRect(x: 60, y: 40, width: 80, height: 40)), "\(box(d, made))")
    }

    @Test func aFrameKeepsItsShape() throws {
        var (d, p) = try card()
        var f = try FrameOps.empty(.ellipse(in: CGRect(x: 20, y: 20, width: 100, height: 60)), shape: .ellipse, in: d)
        f.name = "Frame 1"; f.variables = LayerVariables(pixels: "photo", method: .fill)
        d.layers = [d.layers[0], f]
        d = try DataSet(name: "", values: ["photo": try picture("wide.png", 200, 40, (0, 0, 1)).path]).apply(to: d, package: p)
        #expect(d.layer(f.id)?.isFrame == true && near(FrameOps.rect(of: d.layer(f.id)!, in: d)!, CGRect(x: 20, y: 20, width: 100, height: 60)))
        #expect(colour(d, p, 70, 50) == [0, 0, 255] && colour(d, p, 23, 23) == [255, 255, 255])
    }

    // MARK: Text files

    @Test func readingTextFiles() throws {
        let t = try DataSetText("a,b,c\r\n1,\"two, three\",\"say \"\"hi\"\"\"\r\n\r\n4,\"line\r\nbreak\",\n")
        #expect(t.names == ["a", "b", "c"])
        #expect(t.rows.map(\.fields) == [["1", "two, three", "say \"hi\""], ["4", "line\nbreak", ""]] && t.rows.map(\.line) == [2, 4])
        let tabs = try DataSetText("a\tb, c\nx\ty,z")
        #expect(tabs.names == ["a", "b, c"] && tabs.rows[0].fields == ["x", "y,z"])
        #expect(throws: DocExporter.Failure.self) { try DataSetText("a,b\n1,\"open") }
        #expect(throws: DocExporter.Failure.self) { try DataSetText("\n\n") }
        // encodings
        let s = "name\n1 Rue Hébert — 日本", u = dir.appendingPathComponent("t.txt")
        for (e, bom) in [(String.Encoding.utf8, true), (.utf8, false), (.utf16, true), (.utf16LittleEndian, false), (.utf16BigEndian, false)] {
            var x = try #require(s.data(using: e))
            if e == .utf8, bom { x = Data([0xEF, 0xBB, 0xBF]) + x }
            try x.write(to: u)
            #expect(try DataSetText(u).rows[0].fields == ["1 Rue Hébert — 日本"], "\(e)")
        }
        for (e, k) in [(String.Encoding.windowsCP1252, DataSetText.Encoding.windows), (.isoLatin1, .latin1), (.macOSRoman, .macRoman)] {
            try #require("name\nHébert".data(using: e)).write(to: u)
            #expect(try DataSetText(u, encoding: k).rows[0].fields == ["Hébert"], "\(k)")
            #expect(throws: DocExporter.Failure.self) { try DataSetText(u, encoding: .utf8) }
        }
        try #require("name\n日本".data(using: .shiftJIS)).write(to: u)
        #expect(try DataSetText(u, encoding: .shiftJIS).rows[0].fields == ["日本"])
        try #require("name\nHébert".data(using: .windowsCP1252)).write(to: u)
        #expect(try DataSetText(u).rows[0].fields == ["Hébert"])
    }

    @Test func importing() throws {
        var (d, _) = try defined()
        try picture("photos/one.png", 40, 40, (1, 0, 0)); try picture("two.png", 40, 40, (0, 1, 0))
        let csv = dir.appendingPathComponent("listings.csv")
        func write(_ s: String) throws { try s.write(to: csv, atomically: true, encoding: .utf8) }
        try write("listing,address,photo,sold\nMaple,\"12 Maple Way, Unit 3\",photos/one.png,TRUE\nOak,9 Oak Row,\(dir.path)/two.png,false\nMaple,1 Elm,,false\n")
        try d.importDataSets(csv, firstColumn: true, replacing: false)
        #expect(d.dataSets.map(\.name) == ["Maple", "Oak", "Maple 2"])
        #expect(d.dataSets[0].values == ["address": "12 Maple Way, Unit 3", "photo": dir.appendingPathComponent("photos/one.png").standardizedFileURL.path, "sold": "true"])
        #expect(d.dataSets[2].values["photo"] == "")
        // added to what's there, or instead of it
        try write("address,photo,sold\nA,,true\nB,,false")
        try d.importDataSets(csv, firstColumn: false, replacing: false)
        #expect(d.dataSets.map(\.name) == ["Maple", "Oak", "Maple 2", "Data Set 4", "Data Set 5"])
        try d.importDataSets(csv, firstColumn: false, replacing: true)
        #expect(d.dataSets.map(\.name) == ["Data Set 1", "Data Set 2"])
        // what's refused, and that it changes nothing
        let kept = d
        for (s, why) in [("address,photo\nA,", "not enough variable names"), ("address,photo,sold,price\nA,,true,1", "“price”"), ("address,address,photo,sold\nA,B,,true", "twice"),
                         ("address,photo,sold\nA,", "Line 2 has 2 values"), ("address,photo,sold\nA,,yes", "Line 2: “sold”"), ("address,photo,sold\nA,gone.png,true", "line 2, gone.png"), ("address,photo,sold\n", "no lines")] {
            try write(s)
            let e = #expect(throws: DocExporter.Failure.self) { try d.importDataSets(csv, firstColumn: false, replacing: true) }
            #expect(e?.errorDescription?.contains(why) == true, "\(s): \(e?.errorDescription ?? "")")
        }
        #expect(d == kept)
        var (none, _) = try card()
        #expect(throws: DocExporter.Failure.self) { try none.importDataSets(csv, firstColumn: false, replacing: true) }
    }

    // MARK: A file for each

    @Test func names() throws {
        let day = try #require(Calendar(identifier: .gregorian).date(from: DateComponents(year: 2026, month: 3, day: 7, hour: 12)))
        func n(_ p: [String], turn: Int = 0, index: Int = 4, serial: Int = 1, set: String = "Oak Row") -> String {
            DataSetExport(naming: p, startingSerial: serial).name(document: "Card", set: DataSet(name: set), index: index, turn: turn, date: day)
        }
        #expect(n(["Document Name", "_", "Data Set Name"]) == "Card_Oak Row" && n(["document name", "-", "DATA SET NAME"]) == "card-OAK ROW")
        #expect(n(["Data Set Number"]) == "5" && n(["3 Digit Serial Number"], turn: 6, serial: 10) == "016" && n(["1 Digit Serial Number"], turn: 11) == "12")
        #expect(n(["Serial Letter (a, b, c…)"], turn: 27) == "ab" && n(["Serial Letter (A, B, C…)"]) == "A")
        #expect(n(["mmddyy (date)"]) == "030726" && n(["yyyymmdd (date)"]) == "20260307" && n(["ddmm (date)"]) == "0703" && n(["yyddmm (date)"]) == "260703")
        #expect(n(["Data Set Name"], set: "a/b:c\nd") == "a-b-c d" && n(["Data Set Name"], set: ".x") == "_x")
        #expect(DataSetExport(naming: ["", " "]).problem([]) != nil && DataSetExport().problem([]) == nil)
    }

    @Test func aFileForEachDataSet() throws {
        var (d, p) = try defined(.fill, .center, clip: true)
        let red = try picture("red.png", 40, 40, (1, 0, 0)), green = try picture("green.png", 90, 40, (0, 1, 0))
        d.dataSets = [DataSet(name: "Maple", values: ["address": "12 Maple Way", "photo": red.path, "sold": "false"]),
                      DataSet(name: "Oak", values: ["address": "9 Oak Row", "photo": green.path, "sold": "true"]),
                      DataSet(name: "Elm", values: ["address": "1 Elm", "photo": "", "sold": "false"]),
                      DataSet(name: "Gone", values: ["photo": "/nowhere/x.png"])]
        try p.write(d)
        let files = try FileManager.default.contentsOfDirectory(atPath: p.assetsDirectory.path), out = dir.appendingPathComponent("out")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        try Data([1]).write(to: out.appendingPathComponent("Card_Oak.psd"))
        var seen: [Int] = []
        let m = try DataSetExport().run(.init(d, in: p, name: "Card.photon"), to: out) { seen.append($0); return true }
        #expect(m.files.map(\.lastPathComponent) == ["Card_Maple.psd", "Card_Oak-2.psd", "Card_Elm.psd"] && seen == [0, 1, 2, 3, 4])
        #expect(m.failed.map(\.name) == ["Gone"] && m.notes.allSatisfy { !$0.contains("data sets") }, "\(m.notes)")
        #expect(try Data(contentsOf: out.appendingPathComponent("Card_Oak.psd")) == Data([1]))
        // the document's own files are as they were
        #expect(try FileManager.default.contentsOfDirectory(atPath: p.assetsDirectory.path).sorted() == files.sorted() && (try p.read()) == d)
        for (n, photo, text, sold) in [(0, [255, 0, 0], "12 Maple Way", false), (1, [255, 0, 0], "9 Oak Row", true), (2, [128, 128, 128], "1 Elm", false)] {
            let q = DocumentPackage(directory: dir.appendingPathComponent("in\(n).photon"))
            try q.ensureFolders()
            let made = try PSDImport.read(m.files[n], into: q).document
            #expect(made.allLayers.contains { if case .text(let t) = $0.content { return t.plainText == text }; return $0.name == text }, "\(made.allLayers.map(\.name))")
            #expect(made.allLayers.first { $0.name == "Sold" }?.visible == sold)
            let c = colour(made, q, 70, 50)
            #expect(zip(c, photo).allSatisfy { abs($0 - $1) <= 2 }, "\(n): \(c)")
        }
        // one of them, with a serial number
        let one = try DataSetExport(naming: ["Data Set Name", "2 Digit Serial Number"], startingSerial: 7).run(.init(d, in: p, name: "Card.photon"), sets: [d.dataSets[2].id], to: out)
        #expect(one.files.map(\.lastPathComponent) == ["Elm07.psd"])
        // the PSD of the document itself says what it leaves out
        #expect(try PSDExport.data(d, renderer: DocumentRenderer(package: p)).1.notes.contains { $0.contains("data sets") })
    }
}
