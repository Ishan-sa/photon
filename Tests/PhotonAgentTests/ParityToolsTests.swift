import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonAgent
@testable import PhotonCore

/// The Compose and Photos tools added for docs/cli-parity.md.
@Suite struct ParityToolsTests {
    init() { _ = Sandbox.ready }

    /// A white 200 × 120 document with a red square (50,30 40×40) on a pixel layer “Px”.
    func document() async throws -> (URL, JSON) {
        let u = Sandbox.dir().appendingPathComponent("d.photon"), d = JSON.string(u.path)
        _ = try await Sandbox.call("photon_doc_new", ["doc": d, "width": 200, "height": 120])
        _ = try await Sandbox.call("photon_doc_add_layer", ["doc": d, "paint": true, "name": "Px"])
        _ = try await Sandbox.call("photon_doc_paint", ["doc": d, "layer": "Px", "action": "fill", "data": ["rect:50,30,40,40"], "color": "#ff0000"])
        return (u, d)
    }
    func read(_ u: URL) throws -> PhotonDocument { try DocumentPackage(directory: u).read() }
    func hex(_ d: JSON, _ x: Int, _ y: Int) async throws -> String {
        try await Sandbox.call("photon_doc_sample_color", ["doc": d, "at": [.number(Double(x)), .number(Double(y))]])["samples"]?.array?.first?["hex"]?.string ?? ""
    }
    func numbers(_ j: JSON?) -> [Double] { j?.array?.compactMap(\.number) ?? [] }
    func cli(_ argv: [String]) async throws -> JSON {
        let (tool, args) = try CLI.parse(argv)
        return try await tool.call(args).json
    }
    func message(_ tool: String, _ args: JSON) async -> String {
        do { _ = try await Sandbox.call(tool, args); return "" } catch { return error.localizedDescription }
    }

    // MARK: Keyword List

    @Test func theKeywordListReachesThePhotos() async throws {
        let dir = Sandbox.dir(), f = JSON.string(dir.path)
        for n in ["a.png", "b.png"] {
            let c = CGContext(data: nil, width: 20, height: 20, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            try ImageWriter.encode(c.makeImage()!, format: .png, quality: 90, metadata: [:]).write(to: dir.appendingPathComponent(n))
        }
        func path(_ n: String) -> JSON { .string(dir.appendingPathComponent(n).path) }
        func words(_ n: String) -> [String] { Sidecar.metadata(for: dir.appendingPathComponent(n))?.keywords ?? [] }
        // (names of this test's own: the tests share a library folder)
        _ = try await Sandbox.call("photon_keywords", ["photos": [path("a.png")], "keywords": "kwPlaces > kwDubai, kwSun"])
        _ = try await Sandbox.call("photon_keywords", ["photos": [path("b.png")], "keywords": "kwSun"])
        #expect(words("a.png") == ["kwDubai", "kwSun"])
        let l = try await Sandbox.call("photon_keyword_list", ["action": "list", "folder": f])["keywords"]?.array ?? []
        func row(_ n: String) -> JSON? { l.first { $0["name"]?.string == n } }
        #expect(row("kwPlaces")?["photos"]?.number == 1 && row("kwDubai")?["path"]?.string == "kwPlaces|kwDubai" && row("kwSun")?["photos"]?.number == 2)
        #expect(try await Sandbox.call("photon_keyword_list", ["action": "show", "name": "kwPlaces", "folder": f])["count"]?.number == 1)
        #expect(try await Sandbox.call("photon_keyword_list", ["action": "edit", "name": "kwSun", "to": "kwGold", "synonyms": "kwDusk", "folder": f])["photosChanged"]?.number == 2)
        #expect(words("a.png") == ["kwDubai", "kwGold"] && words("b.png") == ["kwGold"])
        #expect(await message("photon_keyword_list", ["action": "edit", "name": "kwGold", "to": "kwDubai", "folder": f]).contains("already"))
        #expect(await message("photon_keyword_list", ["action": "move", "name": "kwPlaces", "inside": "kwDubai", "folder": f]).contains("inside itself"))
        #expect(await message("photon_keyword_list", ["action": "delete", "name": "kwNone", "folder": f]).contains("No keyword"))
        #expect(try await Sandbox.call("photon_keyword_list", ["action": "delete", "name": "kwPlaces", "folder": f])["photosChanged"]?.number == 1)
        #expect(words("a.png") == ["kwGold"])
        let file = dir.appendingPathComponent("k.txt")
        _ = try await Sandbox.call("photon_keyword_list", ["action": "export", "file": .string(file.path)])
        #expect(try String(contentsOf: file, encoding: .utf8).contains("kwGold\n\t{kwDusk}\n"))
        #expect(await message("photon_keyword_list", ["action": "export", "file": .string(file.path)]).contains("there already"))
        #expect(try await Sandbox.call("photon_keyword_list", ["action": "import", "file": .string(file.path)])["added"]?.number == 0)
    }

    // MARK: Ruler

    @Test func theRulerMeasuresStraightensAndRotates() async throws {
        let (u, d) = try await document()
        let was = try read(u)
        let m = try await Sandbox.call("photon_doc_measure", ["doc": d, "line": [20, 20, 120, 30]])
        #expect(m["width"]?.number == 100 && m["height"]?.number == 10 && m["length"]?.number == 100.499)
        #expect(m["angle"]?.number == -5.711 && m["level_by"]?.number == -5.711)
        let p = try await Sandbox.call("photon_doc_measure", ["doc": d, "line": "50,50,150,50,50,10"])
        #expect(p["angle"]?.number == 90 && p["length2"]?.number == 40 && p["width"] == nil)
        #expect(try read(u) == was)                                            // measuring changes nothing

        let s = try await Sandbox.call("photon_doc_measure", ["doc": d, "line": [20, 20, 120, 30], "straighten": "Px"])
        #expect(s["straightened"]?.array?.first?.string == "Px")
        let after = try read(u)
        #expect(after.canvas == was.canvas)
        #expect(abs((after.allLayers.first { $0.name == "Px" }?.content.transform?.rotation ?? 0) + 5.7106) < 0.001)

        _ = try await Sandbox.call("photon_doc_canvas", ["doc": d, "action": "rotate", "direction": -10])
        let c = try read(u).canvas
        #expect(c.width == 218 && c.height == 153)
        #expect(await message("photon_doc_canvas", ["doc": d, "action": "rotate", "direction": "sideways"]).contains("degrees"))
        #expect(await message("photon_doc_measure", ["doc": d, "line": [20, 20, 20, 20]]).contains("same point"))
        #expect(await message("photon_doc_measure", ["doc": d, "line": [20, 20, 30]]).contains("3 numbers"))
    }

    // MARK: Align and distribute

    @Test func layersAlignAndDistribute() async throws {
        let (u, d) = try await document()
        var p = try read(u)
        for (n, r) in [("A", CGRect(x: 10, y: 10, width: 20, height: 20)), ("B", CGRect(x: 40, y: 50, width: 40, height: 10)), ("C", CGRect(x: 150, y: 90, width: 20, height: 20))] {
            // painted on a sheet as big as the canvas: what's painted counts
            var c = PaintContent(width: 200, height: 200, transform: LayerTransform(x: 100, y: 100))
            c.items = [.fill(PaintFill(color: RGB(1, 0, 0), area: DocumentSelection.rect(r, canvas: CGSize(width: 200, height: 200))))]
            p.layers.append(DocLayer(.paint(c), name: n))
        }
        try DocumentPackage(directory: u).write(p)
        func box(_ n: String) throws -> CGRect { let q = try read(u); return DocumentRenderer(package: DocumentPackage(directory: u)).visibleBounds(of: q.allLayers.first { $0.name == n }!, in: q)! }
        let r = try await Sandbox.call("photon_doc_align", ["doc": d, "layers": ["A", "B", "C"], "distribute": "horizontally"])
        #expect(try box("B").minX == 70 && box("A").minX == 10 && box("C").minX == 150)                   // 40 on both sides
        #expect(numbers(r["layers"]?.array?[1]["moved"]) == [30, 0] && numbers(r["layers"]?.array?[1]["box"]) == [70, 50, 40, 10])
        _ = try await Sandbox.call("photon_doc_align", ["doc": d, "layers": ["A", "B"], "align": "top"])
        #expect(try box("B").minY == 10 && box("C").minY == 90)
        _ = try await Sandbox.call("photon_doc_align", ["doc": d, "layers": ["A", "B"], "align": "right", "to": "canvas"])
        #expect(try box("A").maxX == 200 && box("B").maxX == 200)
        _ = try await Sandbox.call("photon_doc_align", ["doc": d, "layers": "C", "align": "horizontal-centers"])
        #expect(try box("C").midX == 100)
        #expect(await message("photon_doc_align", ["doc": d, "layers": ["A", "B"], "distribute": "left"]).contains("three layers"))
        #expect(await message("photon_doc_align", ["doc": d, "layers": ["A"], "align": "middle"]).contains("vertical-centers"))
        #expect(await message("photon_doc_align", ["doc": d, "layers": ["A"]]).contains("one of them"))
    }

    // MARK: Selections

    @Test func selectionsAreMadeCombinedAndChanged() async throws {
        let (u, d) = try await document()
        let wand = try await Sandbox.call("photon_doc_selection", ["doc": d, "action": "save", "name": "Red", "selection": ["wand:60,40"]])
        let b = numbers(wand["bounds"])
        #expect(abs(b[0] - 50) <= 1 && abs(b[1] - 30) <= 1 && abs(b[2] - 40) <= 2 && abs(b[3] - 40) <= 2)
        let cut = try await Sandbox.call("photon_doc_selection", ["doc": d, "action": "save", "name": "Half", "selection": ["saved:red", "&rect:0,0,70,120"]])
        #expect(abs(numbers(cut["bounds"])[2] - 20) <= 1)
        let grown = try await Sandbox.call("photon_doc_selection", ["doc": d, "action": "save", "name": "Red", "modify": ["expand=5", "move=10,0"]])
        #expect(abs(numbers(grown["bounds"])[0] - 55) <= 2 && grown["replaced"] == true)
        let rest = try await Sandbox.call("photon_doc_selection", ["doc": d, "action": "save", "name": "Rest", "selection": ["-rect:0,0,100,120"]])
        #expect(numbers(rest["bounds"])[0] == 100)                          // a first spec that subtracts starts from everything
        #expect(try read(u).savedSelections.map(\.name) == ["Red", "Half", "Rest"])
        #expect(await message("photon_doc_selection", ["doc": d, "action": "save", "selection": ["rect:900,0,5,5"]]).contains("selects nothing"))
        #expect(await message("photon_doc_selection", ["doc": d, "action": "save", "selection": ["saved:Nope"]]).contains("Red, Half, Rest"))
        #expect(await message("photon_doc_selection", ["doc": d, "action": "save", "selection": ["blob"]]).contains("wand:x,y"))
        // Focus Area: only its limits here (FocusAreaTests has the pictures)
        #expect(await message("photon_doc_selection", ["doc": d, "action": "save", "selection": ["focus:9"]]).contains("range"))
        #expect(await message("photon_doc_selection", ["doc": d, "action": "save", "selection": ["focus:2,0.5"]]).contains("noise"))
        #expect(await message("photon_doc_selection", ["doc": d, "action": "save", "selection": ["focus:1,0,3"]]).contains("focus[:range[,noise]]"))
        let sharp = try await Sandbox.call("photon_doc_selection", ["doc": d, "action": "save", "name": "Sharp", "selection": ["focus:7.5"]])
        #expect(!numbers(sharp["bounds"]).isEmpty)
        // and as a mask
        _ = try await Sandbox.call("photon_doc_mask", ["doc": d, "layer": "Px", "spec": ["selection:saved:Half"]])
        #expect(try await hex(d, 60, 50) == "#FF0000")
        #expect(try await hex(d, 80, 50) == "#FFFFFF")
    }

    @Test func areasAreCopiedClearedFilledStrokedAndMasked() async throws {
        let (u, d) = try await document()
        func area(_ action: String, _ sel: [String], _ more: [String: JSON] = [:]) async throws -> JSON {
            try await Sandbox.call("photon_doc_area", .object(["doc": d, "layer": "Px", "action": .string(action), "selection": .array(sel.map { .string($0) })].merging(more) { $1 }))
        }
        _ = try await area("fill", ["rect:100,30,20,20"], ["color": "#0000ff"])
        #expect(try await hex(d, 110, 40) == "#0000FF")
        _ = try await area("stroke", ["rect:140,30,30,30"], ["color": "#00ff00", "width": 4, "location": "inside"])
        #expect(try await hex(d, 142, 45) == "#00FF00")
        #expect(try await hex(d, 155, 45) == "#FFFFFF")
        _ = try await area("mask-hide", ["brush:60,50,60,50;10;100"])
        #expect(try await hex(d, 60, 50) == "#FFFFFF")
        #expect(try await hex(d, 80, 50) == "#FF0000")
        _ = try await area("clear", ["rect:100,30,20,20"])
        #expect(try await hex(d, 110, 40) == "#FFFFFF")
        let count = try read(u).layers.count
        #expect(try await area("copy-to-layer", ["rect:70,30,20,40"])["newLayer"] == true)
        #expect(try read(u).layers.count == count + 1)
        #expect(await message("photon_doc_area", ["doc": d, "layer": "Px", "action": "clear"]).contains("needs a selection"))
        #expect(await message("photon_doc_area", ["doc": d, "layer": "Px", "action": "fill", "width": 3]).contains("width"))
    }

    /// A new document's Background is pixels: filled, stroked, painted and cleared itself.
    @Test func theBackgroundIsPainted() async throws {
        let u = Sandbox.dir().appendingPathComponent("bg.photon"), d = JSON.string(u.path)
        _ = try await Sandbox.call("photon_doc_new", ["doc": d, "width": 100, "height": 100])
        func layers() throws -> [String] { try read(u).layers.map { "\($0.name) \($0.isBackground) \($0.mask == nil)" } }
        let out = try await Sandbox.call("photon_doc_area", ["doc": d, "layer": "Background", "action": "fill", "selection": ["rect:0,0,50,100"], "color": "#ff8040"])
        #expect(out["filledMask"] == nil && out["newLayer"]?.bool == false)
        #expect(try await hex(d, 20, 50) == "#FF8040")
        #expect(try await hex(d, 80, 50) == "#FFFFFF")
        _ = try await Sandbox.call("photon_doc_paint", ["doc": d, "layer": "Background", "action": "stroke", "data": ["80,20,80,80"], "color": "#0000ff", "size": 20, "hardness": 100])
        #expect(try await hex(d, 80, 50) == "#0000FF")
        _ = try await Sandbox.call("photon_doc_area", ["doc": d, "layer": "Background", "action": "clear", "selection": ["rect:0,0,30,100"]])
        #expect(try await hex(d, 20, 50) == "#FFFFFF")
        #expect(try await hex(d, 40, 50) == "#FF8040")
        #expect(try layers() == ["Background true true"])
        // the Mixer Brush on a Background nothing has painted yet
        let v = Sandbox.dir().appendingPathComponent("bg2.photon"), e = JSON.string(v.path)
        _ = try await Sandbox.call("photon_doc_new", ["doc": e, "width": 100, "height": 100])
        _ = try await Sandbox.call("photon_doc_pixel_brush", ["doc": e, "layer": "Background", "tool": "mixer", "points": ["20,50,80,50"], "color": "#ff0000", "size": 30, "hardness": 100])
        #expect(try read(v).layers.count == 1 && read(v).layers[0].isBackground)
        #expect(try await hex(e, 50, 50) != "#FFFFFF")
    }

    @Test func fillAndStrokeModes() async throws {
        let (u, d) = try await document()
        func area(_ action: String, _ sel: [String], _ more: [String: JSON]) async throws {
            _ = try await Sandbox.call("photon_doc_area", .object(["doc": d, "layer": "Px", "action": .string(action), "selection": .array(sel.map { .string($0) })].merging(more) { $1 }))
        }
        // (80, 50) is red
        #expect(try await hex(d, 80, 50) == "#FF0000")
        try await area("fill", ["rect:75,45,10,10"], ["color": "#808080", "mode": "multiply"])
        #expect(try await hex(d, 80, 50) == "#800000")
        try await area("fill", ["rect:75,45,10,10"], ["mode": "clear"])
        #expect(try await hex(d, 80, 50) == "#FFFFFF")
        try await area("fill", ["all"], ["color": "#0000ff", "mode": "behind"])
        #expect(try await hex(d, 80, 50) == "#0000FF")
        #expect(try await hex(d, 65, 40) == "#FF0000")
        try await area("stroke", ["rect:60,35,20,8"], ["color": "#00ff00", "width": 4, "location": "inside", "mode": "screen"])
        #expect(try await hex(d, 62, 39) == "#FFFF00")
        _ = try await Sandbox.call("photon_doc_paint", ["doc": d, "layer": "Px", "action": "fill", "data": ["all"], "mode": "clear"])
        #expect(try await hex(d, 80, 50) == "#FFFFFF")
        _ = try await Sandbox.call("photon_doc_paint", ["doc": d, "layer": "Px", "action": "fill", "data": ["all"], "color": "#ff8040"])
        _ = try await Sandbox.call("photon_doc_paint", ["doc": d, "layer": "Px", "action": "gradient", "data": ["0,0,0,1"], "color": "#808080", "background": "#808080", "mode": "multiply"])
        #expect(try await hex(d, 80, 50) == "#804020")
        #expect(await message("photon_doc_paint", ["doc": d, "layer": "Px", "action": "gradient", "data": ["0,0,0,9"], "mode": "clear"]).contains("no Clear mode"))
        // a mask: greys, in the mode; and a pattern
        _ = try await Sandbox.call("photon_doc_area", ["doc": d, "layer": "Px", "action": "mask-reveal", "selection": ["all"]])
        let before = try read(u).layers
        try await area("fill", ["all"], ["layer": "mask:Px", "color": "#808080", "mode": "multiply"])
        #expect(try read(u).layers.count == before.count && read(u).layers.last?.content == before.last?.content && read(u).layers.last?.mask != before.last?.mask)
        #expect(await message("photon_doc_area", ["doc": d, "layer": "mask:Px", "action": "fill", "mode": "behind"]).contains("no transparent pixels"))
        #expect(await message("photon_doc_area", ["doc": d, "layer": "Px", "action": "fill", "mode": "blob"]).contains("Unknown mode"))
        #expect(await message("photon_doc_area", ["doc": d, "layer": "Px", "action": "clear", "selection": ["all"], "mode": "screen"]).contains("mode"))
    }

    // MARK: Content-aware, retouch

    @Test func patchMoveAndScale() async throws {
        let (u, d) = try await document()
        let sel: JSON = ["rect:46,26,48,48"]
        _ = try await Sandbox.call("photon_doc_content_aware_move", ["doc": d, "selection": sel, "by": [60, 0]])
        #expect(try read(u).layers.last?.name == "Content-Aware Move")
        #expect(try await hex(d, 130, 50) == "#FF0000")
        #expect(try await hex(d, 70, 50) != "#FF0000")                       // the hole is filled
        _ = try await Sandbox.call("photon_doc_arrange", ["doc": d, "action": "delete", "layers": ["#1"]])
        _ = try await Sandbox.call("photon_doc_patch", ["doc": d, "selection": sel, "by": [70, 0]])
        #expect(try await hex(d, 70, 50) != "#FF0000")                       // patched with the white beside it
        _ = try await Sandbox.call("photon_doc_arrange", ["doc": d, "action": "delete", "layers": ["#1"]])
        let s = try await Sandbox.call("photon_doc_content_aware_scale", ["doc": d, "layer": "Px", "width_percent": 200])
        #expect(numbers(s["to"])[2] == numbers(s["from"])[2] * 2)
        #expect(try read(u).layers.first { $0.name == "Px" }?.visible == false)
        #expect(await message("photon_doc_content_aware_scale", ["doc": d, "layer": "Px", "width_percent": 50]).contains("hidden"))
        #expect(await message("photon_doc_patch", ["doc": d, "selection": sel, "by": [70, 0], "structure": 3]).contains("content_aware"))
        #expect(await message("photon_doc_content_aware_move", ["doc": d, "selection": sel, "by": [70, 0], "structure": 9]).contains("1–7"))
    }

    @Test func retouchingAndDodging() async throws {
        let (u, d) = try await document()
        _ = try await Sandbox.call("photon_doc_retouch", ["doc": d, "tool": "clone", "points": "150,50", "source": [70, 50], "size": 20, "hardness": 100])
        #expect(try await hex(d, 150, 50) == "#FF0000")
        _ = try await Sandbox.call("photon_doc_retouch", ["doc": d, "tool": "remove", "selection": ["rect:46,26,48,48"]])
        #expect(try await hex(d, 70, 50) != "#FF0000")
        #expect(try read(u).layers.filter { $0.name.hasPrefix("Retouch") }.count == 1)       // both on one Retouch layer
        #expect(await message("photon_doc_retouch", ["doc": d, "tool": "clone", "points": "1,1"]).contains("source"))
        for tool in ["dodge", "burn", "sponge", "burn"] { _ = try await Sandbox.call("photon_doc_dodge_burn", ["doc": d, "tool": .string(tool), "points": "10,10,40,10"]) }
        let names = try read(u).layers.map(\.name)
        #expect(names.filter { $0 == "Dodge & Burn" }.count == 1 && names.filter { $0 == "Sponge" }.count == 1)
    }

    // MARK: Crop, merge, guides, auto, copies

    @Test func guideLayoutsAndGuidesFromShape() async throws {
        let (u, d) = try await document()                                    // 200 × 120, the red box at 50,30 40 × 40
        _ = try await Sandbox.call("photon_doc_guides", ["doc": d, "action": "layout", "columns": 2, "column_gutter": 20, "margin": 10])
        #expect(try read(u).guides.filter(\.vertical).map(\.position) == [10, 190, 90, 110])
        #expect(try read(u).guides.filter { !$0.vertical }.map(\.position) == [10, 110])
        _ = try await Sandbox.call("photon_doc_guides", ["doc": d, "action": "layout", "preset": "8 column", "clear": true])
        #expect(try read(u).guides.count == 16)
        _ = try await Sandbox.call("photon_doc_guides", ["doc": d, "action": "clear"])
        _ = try await Sandbox.call("photon_doc_guides", ["doc": d, "action": "from-shape", "layers": ["Px"]])
        #expect(try read(u).guides.map(\.position) == [50, 90, 30, 70])
        _ = try await Sandbox.call("photon_doc_guides", ["doc": d, "action": "layout", "rows": 2, "layers": ["Px"], "clear": true])
        #expect(try read(u).guides.map(\.position) == [30, 50, 70])
        #expect(await message("photon_doc_guides", ["doc": d, "action": "add", "vertical": [5], "columns": 3]).contains("columns"))
        #expect(await message("photon_doc_guides", ["doc": d, "action": "layout"]).contains("no guides"))
        #expect(await message("photon_doc_guides", ["doc": d, "action": "layout", "preset": "7"]).contains("8 column"))
        #expect(await message("photon_doc_guides", ["doc": d, "action": "layout", "margin": [1, 2]]).contains("margin"))
        _ = try await cli(["doc", "guides", u.path, "layout", "--columns", "3", "--margin", "1,2,3,4", "--clear"])
    }

    @Test func rendersProofsAndTiles() async throws {
        let (u, d) = try await document(), dir = u.deletingLastPathComponent()
        func shot(_ name: String, _ more: [String: JSON]) async throws -> (CGImage, JSON) {
            let out = dir.appendingPathComponent(name)
            let r = try await Sandbox.call("photon_doc_render", .object(["doc": d, "out": .string(out.path), "size": 1200].merging(more) { $1 }))
            let src = try #require(CGImageSourceCreateWithURL(out as CFURL, nil))
            return (try #require(CGImageSourceCreateImageAtIndex(src, 0, nil)), r)
        }
        let (tiles, r) = try await shot("tiles.png", ["tile": "3x2"])
        #expect(tiles.width == 600 && tiles.height == 240 && r["tiles"]?.string == "3x2")
        let (small, _) = try await shot("small.jpg", ["tile": 4, "size": 100])
        #expect(small.width == 100 && small.height == 60)
        for p in ["cmyk", "cyan", "black", "cmy", "protanopia", "deuteranopia", "mac", "srgb", "p3", "adobe"] {
            let (img, r) = try await shot("\(p).png", ["proof": .string(p)])
            #expect(img.width == 200 && r["proof"]?.string?.isEmpty == false, "\(p)")
        }
        #expect(await message("photon_doc_render", ["doc": d, "proof": "nothing"]).contains("protanopia"))
        #expect(await message("photon_doc_render", ["doc": d, "intent": "relative"]).contains("proof"))
        #expect(await message("photon_doc_render", ["doc": d, "tile": 0]).contains("tile"))
        #expect(await message("photon_doc_render", ["doc": d, "tile": "2x"]).isEmpty == false)
        // a pattern of a document whose layer hangs over the edge
        _ = try await Sandbox.call("photon_doc_patterns", ["define": d, "wrap": true, "name": "Wrapped"])
        #expect(await message("photon_doc_patterns", ["define": .string(dir.appendingPathComponent("tiles.png").path), "wrap": true]).contains("layers"))
    }

    @Test func cropMergeGuidesAndSaveAs() async throws {
        let (u, d) = try await document()
        let copy = u.deletingLastPathComponent().appendingPathComponent("copy.photon")
        _ = try await Sandbox.call("photon_doc_save_as", ["doc": d, "out": .string(copy.path)])
        #expect(await message("photon_doc_save_as", ["doc": d, "out": .string(copy.path)]).contains("already exists"))
        let before = try read(copy)
        _ = try await Sandbox.call("photon_doc_guides", ["doc": d, "action": "add", "vertical": [20, "50%"]])
        #expect(try read(u).guides.map(\.position) == [20, 100])
        _ = try await Sandbox.call("photon_doc_crop", ["doc": d, "selection": ["rect:50,30,40,40"]])
        #expect(try read(u).canvas.width == 40 && read(u).canvas.height == 40)
        _ = try await Sandbox.call("photon_doc_crop", ["doc": d, "reveal_all": true])
        #expect(try read(u).canvas.width >= 200)
        #expect(await message("photon_doc_crop", ["doc": d]).contains("reveal_all"))
        _ = try await Sandbox.call("photon_doc_auto", ["doc": d, "kind": "contrast", "layer": "Px"])
        #expect(try read(u).layers.last?.name == "Auto Contrast" && read(u).layers.last?.clipped == true)
        _ = try await Sandbox.call("photon_doc_merge", ["doc": d, "action": "flatten"])
        #expect(try read(u).layers.count == 1)
        #expect(try read(copy) == before)                                    // the copy is its own document
    }

    /// The Crop tool's options bar, from the command line.
    @Test func cropRatiosSizesPresetsAndStraighten() async throws {
        let (u, d) = try await document()                                    // 200 × 120
        func undo(_ doc: PhotonDocument) throws { try DocumentPackage(directory: u).write(doc) }
        let first = try read(u)
        func crop(_ args: [String: JSON]) async throws -> DocCanvas {
            _ = try await Sandbox.call("photon_doc_crop", .object(args.merging(["doc": d]) { a, _ in a }))
            let c = try read(u).canvas
            try undo(first)
            return c
        }
        var c = try await crop(["ratio": "1:1"])
        #expect(c.width == 120 && c.height == 120)
        c = try await crop(["ratio": "4:5", "swap": true])
        #expect(c.width == 150 && c.height == 120)
        c = try await crop(["preset": "2:3"])
        #expect(c.width == 80 && c.height == 120)
        c = try await crop(["size": "4x5in", "resolution": 300])
        #expect(c.width == 1200 && c.height == 1500 && c.ppi == 300)
        c = try await crop(["size": "100x"])
        #expect(c.width == 100 && c.height == 60)
        c = try await crop(["rect": [0, 0, 100, 100], "ratio": "2:1"])
        #expect(c.width == 100 && c.height == 50)
        c = try await crop(["straighten": [0, 0, 100, 10]])
        #expect(c.width < 200 && c.width > 150 && abs(Double(c.width) / Double(c.height) - 5.0 / 3) < 0.03)
        c = try await crop(["angle": 5, "fill": "content-aware"])
        #expect(c.width == 200 && c.height == 120)

        _ = try await Sandbox.call("photon_doc_crop", ["doc": d, "rect": [60, 40, 20, 20], "delete_pixels": true])
        #expect(try read(u).canvas.width == 20)
        let o = try await Sandbox.call("photon_doc_crop", ["doc": d, "reveal_all": true])
        #expect(o["changed"]?.bool == false)                                 // nothing left outside
        try undo(first)

        // Perspective Crop: four corners in any order
        c = try await crop(["corners": [40, 20, 160, 30, 150, 100, 50, 110]])
        #expect(c.width == 120 && c.height == 91)
        c = try await crop(["corners": "150,100,40,20,50,110,160,30", "size": "2x1in", "resolution": 100])
        #expect(c.width == 200 && c.height == 100 && c.ppi == 100)

        for (args, says) in [(["corners": [0, 0, 9, 0, 3, 3, 0, 9]], "dent"), (["corners": [0, 0, 9, 0]], "corners"), (["corners": [40, 20, 160, 30, 150, 100, 50, 110], "angle": 5], "doesn't go"),
                             (["corners": [40, 20, 160, 30, 150, 100, 50, 110], "preset": "16:9"], "is a ratio"), (["corners": [40, 20, 160, 30, 150, 100, 50, 110], "rect": [0, 0, 9, 9]], "one"),
                             (["ratio": "16"], "16:9"), (["size": "big"], "1200x800"), (["preset": "nope"], "no crop preset"), (["ratio": "1:1", "size": "9x9"], "Give one of"),
                             (["trim": "color", "ratio": "1:1"], "doesn't go"), (["angle": 5, "straighten": [0, 0, 9, 9]], "not both"), (["ratio": "1:1", "resolution": 9], "goes with size"),
                             (["swap": true, "angle": 1], "needs a ratio"), (["straighten": [5, 5, 5, 5]], "different points"), (["ratio": "1:1", "fill": "sky"], "content-aware")] as [([String: JSON], String)] {
            let m = await message("photon_doc_crop", .object(args.merging(["doc": d]) { a, _ in a }))
            #expect(m.contains(says), "\(args) → \(m)")
        }
        #expect(try read(u).canvas == first.canvas)
    }

    @Test func cropPresetsAreSavedAndDeleted() async throws {
        let (u, d) = try await document(), name = "Test \(UUID().uuidString)"
        let before = try read(u)
        let o = try await Sandbox.call("photon_doc_crop", ["doc": d, "save_preset": .string(name), "size": "50x40"])
        #expect(o["saved"]?.array?.contains { $0["name"]?.string == name && $0["width"]?.string == "50 px" } == true)
        #expect(try read(u) == before)                                       // nothing cropped
        _ = try await Sandbox.call("photon_doc_crop", ["doc": d, "preset": .string(name)])
        #expect(try read(u).canvas.width == 50 && read(u).canvas.height == 40)
        let gone = try await Sandbox.call("photon_doc_crop", ["doc": d, "delete_preset": .string(name)])
        #expect(gone["saved"]?.array?.contains { $0["name"]?.string == name } == false)
        #expect(await message("photon_doc_crop", ["doc": d, "delete_preset": .string(name)]).contains("no saved"))
    }

    @Test func pixelsAreCopiedBetweenDocuments() async throws {
        let (_, a) = try await document(), (u, b) = try await document()
        let r = try await Sandbox.call("photon_doc_copy", ["doc": a, "layer": "Px", "selection": ["rect:50,30,40,40"], "to": b, "into": ["rect:140,80,20,20"]])
        #expect(numbers(r["copiedArea"]) == [50, 30, 40, 40])
        #expect(try await hex(b, 150, 90) == "#FF0000")
        #expect(try await hex(b, 135, 90) == "#FFFFFF")                      // outside the area it was pasted into
        #expect(try read(u).layers.count == 3)
    }

    @Test func selectAndMaskPutsItsResultWhereAsked() async throws {
        let (u, d) = try await document()
        let sel: JSON = ["rect:50,30,40,40"]
        _ = try await Sandbox.call("photon_doc_refine_mask", ["doc": d, "layer": "Px", "selection": sel, "feather": 2, "name": "Soft"])
        #expect(try read(u).savedSelections.map(\.name) == ["Soft"])
        _ = try await Sandbox.call("photon_doc_refine_mask", ["doc": d, "layer": "Px", "selection": sel, "output": "new-layer"])
        #expect(try read(u).layers.count == 3 && read(u).layers.first { $0.name == "Px" }?.visible == false)
        let out = u.deletingLastPathComponent().appendingPathComponent("cut.photon")
        _ = try await Sandbox.call("photon_doc_refine_mask", ["doc": d, "layer": "Px", "selection": sel, "output": "new-document", "out": .string(out.path)])
        #expect(try read(out).layers.map(\.name) == ["Layer 1"])
        #expect(await message("photon_doc_refine_mask", ["doc": d, "layer": "Px", "selection": sel, "decontaminate": 30]).contains("new-layer"))
        // brought into range, and said so
        let r = try await Sandbox.call("photon_doc_refine_mask", ["doc": d, "layer": "Px", "selection": sel, "radius": -4])
        #expect(r["settings"]?["radius"] == 0 && r["notes"]?.array?.first?.string?.contains("radius") == true)
    }

    // MARK: Type, presets, slices

    @Test func typeIsStyledInPartAndWarpedTextKeepsItsShape() async throws {
        let (u, d) = try await document()
        _ = try await Sandbox.call("photon_doc_add_layer", ["doc": d, "text": "Hi there", "size": 8, "name": "T", "at": "10,10"])
        _ = try await Sandbox.call("photon_doc_type", ["doc": d, "layer": "T", "action": "style", "text": "there", "set": ["color=#00ff00", "fauxBold=on"]])
        guard case .text(let t)? = try read(u).layers.last?.content else { Issue.record("no text"); return }
        #expect(t.runs.map(\.text) == ["Hi ", "there"] && t.runs.map(\.fauxBold) == [false, true])
        #expect(await message("photon_doc_type", ["doc": d, "layer": "T", "action": "style", "text": "zebra", "set": ["size=9"]]).contains("isn't in the text"))
        // Convert to Shape and Create Work Path follow Warp Text (they gave the straight letters)
        let flat = try #require(TypeConvert.shape(t, ppi: 300)).path.bounds
        var bent = t
        bent.warp = LayerWarp(style: .arc, bend: 60)
        let arc = try #require(TypeConvert.shape(bent, ppi: 300)).path.bounds
        #expect(arc.height > flat.height * 1.2)
        #expect(TypeConvert.outline(bent, ppi: 300).bounds != TypeConvert.outline(t, ppi: 300).bounds)
    }

    @Test func gradientLayersAndSavedPresets() async throws {
        let (u, d) = try await document()
        _ = try await Sandbox.call("photon_doc_add_layer", ["doc": d, "gradient": "#ff0000,#00ff00@25%,#0000ff", "style": "radial", "name": "G"])
        guard case .fill(let f)? = try read(u).layers.last?.content, case .gradient(let g) = f.kind else { Issue.record("no gradient"); return }
        #expect(g.stops.map(\.location) == [0, 0.25, 1] && g.style == .radial)
        let name = "Mine \(UUID().uuidString.prefix(6))"
        _ = try await Sandbox.call("photon_doc_library", ["kind": "gradient", "action": "save", "name": .string(name), "doc": d, "layer": "G"])
        let list = try await Sandbox.call("photon_doc_library", ["kind": "gradient"])
        #expect(list["yours"]?.array?.contains(.string(name)) == true)
        _ = try await Sandbox.call("photon_doc_library", ["kind": "gradient", "action": "delete", "name": .string(name)])
        #expect(await message("photon_doc_library", ["kind": "gradient", "action": "delete", "name": "Copper"]).contains("built into"))
    }

    @Test func slicesAreDividedNamedAndExportedWithoutReplacing() async throws {
        let (u, d) = try await document(), dir = u.deletingLastPathComponent().appendingPathComponent("web")
        _ = try await Sandbox.call("photon_doc_slice", ["doc": d, "action": "add", "rect": [0, 0, 100, 60]])
        _ = try await Sandbox.call("photon_doc_slice", ["doc": d, "action": "divide", "slices": [1], "columns": 2])
        #expect(try read(u).slices.count == 2)
        _ = try await Sandbox.call("photon_doc_slice", ["doc": d, "action": "set", "slices": [1], "name": "logo"])
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let mine = dir.appendingPathComponent("logo.jpg")
        try Data("someone's".utf8).write(to: mine)
        let r = try await Sandbox.call("photon_doc_slice", ["doc": d, "action": "export", "folder": .string(dir.path)])
        #expect(try Data(contentsOf: mine) == Data("someone's".utf8))
        #expect(r["files"]?.array?.contains { $0.string?.hasSuffix("logo 2.jpg") == true } == true)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).allSatisfy { !$0.hasPrefix(".") })       // nothing left behind
    }

    /// A name another kind of file has isn't given to a JPEG.
    @Test func anExportIsWhatItsNameSays() async throws {
        let dir = Sandbox.dir(), doc = JSON.string(dir.appendingPathComponent("n.photon").path)
        _ = try await Sandbox.call("photon_doc_new", ["doc": doc, "width": 40, "height": 30])
        for tool in ["photon_doc_export", "photon_doc_render"] {
            for (name, says) in [("a.psd", "export-psd"), ("a.PSB", "export-psd"), ("a.gif", ".gif"), ("a.webp", ".webp"), ("a.mp4", ".mp4")] {
                let out = dir.appendingPathComponent(name)
                var why = ""
                do { _ = try await Sandbox.call(tool, ["doc": doc, "out": .string(out.path)]) } catch { why = error.localizedDescription }
                #expect(why.contains(says), "\(tool) \(name): \(why)")
                #expect(!FileManager.default.fileExists(atPath: out.path))
            }
        }
        // a dot in a name, or a format of its own, is fine
        for (name, more) in [("Living room 1.2", [:]), ("b.gif", ["format": "png"])] as [(String, [String: JSON])] {
            let out = dir.appendingPathComponent(name)
            _ = try await Sandbox.call("photon_doc_export", .object(["doc": doc, "out": .string(out.path)].merging(more) { a, _ in a }))
            #expect(FileManager.default.fileExists(atPath: out.path))
        }
    }

    @Test func documentExportsKeepAFileThatsThere() async throws {
        let (u, d) = try await document(), dir = u.deletingLastPathComponent()
        let other = Sandbox.photo(dir, "shoot.jpg"), bytes = try Data(contentsOf: other)
        let r = try await Sandbox.call("photon_doc_export", ["doc": d, "out": .string(other.path)])
        #expect(try Data(contentsOf: other) == bytes)
        #expect(r["path"]?.string?.hasSuffix("shoot 2.jpg") == true && r["note"] != nil)
        #expect(try await Sandbox.call("photon_doc_export", ["doc": d, "out": .string(other.path), "existing": "skip"])["skipped"] == true)
        _ = try await Sandbox.call("photon_doc_export", ["doc": d, "out": .string(other.path), "existing": "replace", "width": 50])
        #expect(try Data(contentsOf: other) != bytes)
    }

    // MARK: Photos

    /// Quick Develop: each photo from where it is, and nothing saved when something in the call is wrong.
    @Test func quickDevelopMovesEachPhotoFromWhereItIs() async throws {
        let dir = Sandbox.dir(), a = Sandbox.photo(dir, "a.png"), b = Sandbox.photo(dir, "b.png")
        _ = try await Sandbox.call("set_settings", ["photo": .string(b.path), "set": ["exposure=1", "contrast=95"]])
        let both: JSON = [.string(a.path), .string(b.path)]
        let r = try await Sandbox.call("photon_quick_develop", ["photos": both, "change": ["exposure=+0.33", "contrast=+20"], "treatment": "blackAndWhite", "ratio": "1:1"])
        #expect(r["changed"] == 2)
        func read(_ u: URL) throws -> EditSettings { try PhotoRef.resolve(u.path).settings() }
        let x = try read(a), y = try read(b)
        #expect(x.light.exposure == 0.33 && y.light.exposure == 1.33 && x.light.contrast == 20 && y.light.contrast == 100)
        #expect(x.light.isMonochrome && y.light.isMonochrome && x.crop.ratio == .r1x1)
        #expect(await message("photon_quick_develop", ["photos": both, "change": ["exposure=+1", "glow=5"]]).contains("glow"))
        #expect(await message("photon_quick_develop", ["photos": both]).contains("Give what to change"))
        #expect(try read(a) == x)
        _ = try await Sandbox.call("photon_quick_develop", ["photos": both, "auto_tone": true, "white_balance": "auto"])
        #expect(try read(a).crop.ratio == .r1x1, "Auto leaves the crop")
    }

    @Test func settingsAreSyncedAllOrInPart() async throws {
        let dir = Sandbox.dir(), a = Sandbox.photo(dir), b = Sandbox.photo(dir, "b.jpg"), c = Sandbox.photo(dir, "c.jpg")
        _ = try await Sandbox.call("set_settings", ["photo": .string(a.path), "set": ["exposure": 0.5, "saturation.blue": -20, "w": 0.5]])
        let r = try await Sandbox.call("sync_settings", ["from": .string(a.path), "to": [.string(b.path), .string(a.path)]])
        #expect(r["changed"] == 1)
        let e = try #require(try Sidecar.load(for: b))
        #expect(e.light.exposure == 0.5 && e.crop.isFull)                    // the crop stays the photo's own
        #expect(try await Sandbox.call("sync_settings", ["from": .string(a.path), "to": [.string(b.path)]])["changed"] == 0)
        _ = try await Sandbox.call("sync_settings", ["from": .string(a.path), "to": [.string(c.path)], "groups": ["hsl"]])
        #expect(try Sidecar.load(for: c)?.light.exposure == 0)
        #expect(await message("sync_settings", ["from": .string(a.path), "to": [.string(c.path)], "groups": ["tone"]]).contains("toneCurve"))
    }

    @Test func cropStraightenAndLayers() async throws {
        let p = Sandbox.photo(Sandbox.dir(), w: 300, h: 200), f = JSON.string(p.path)
        let c = try await Sandbox.call("crop_photo", ["photo": f, "ratio": "4:5"])
        #expect(c["outputWidth"] == 160 && c["outputHeight"] == 200)
        #expect(await message("crop_photo", ["photo": f, "rect": [0.6, 0, 0.6, 1]]).contains("inside"))
        _ = try await Sandbox.call("crop_photo", ["photo": f, "reset": true])
        // 45° at most, and the photo can still be edited after more than the slider's 10°
        let s = try await Sandbox.call("auto_straighten", ["photo": f, "line": [0.1, 0.1, 0.9, 0.7]])
        #expect((s["rotate"]?.number ?? 0) < -10)
        _ = try await Sandbox.call("set_settings", ["photo": f, "set": ["contrast": 5]])
        _ = try await Sandbox.call("add_layer", ["photo": f, "kind": "curves", "name": "A", "mask": ["brush:0.2,0.2,0.4,0.2;0.1"]])
        _ = try await Sandbox.call("add_layer", ["photo": f, "kind": "levels", "name": "B"])
        _ = try await Sandbox.call("arrange_layer", ["photo": f, "layer": "A", "action": "top"])
        _ = try await Sandbox.call("arrange_layer", ["photo": f, "layer": "A", "action": "duplicate-inverted"])
        let layers = try #require(try Sidecar.load(for: p)).layers
        #expect(layers.map(\.name) == ["B", "A", "A copy"] && layers[2].mask?.invert == true)
        #expect(await message("arrange_layer", ["photo": f, "layer": "B", "action": "down"]).contains("bottom already"))
    }

    @Test func retouchSnapshotsAndPresets() async throws {
        let dir = Sandbox.dir(), p = Sandbox.photo(dir, w: 300, h: 200), f = JSON.string(p.path)
        _ = try await Sandbox.call("retouch_photo", ["photo": f, "tool": "clone", "source": [0.1, 0.1], "strokes": [["points": [[0.5, 0.5]], "size": 0.1]]])
        guard case .retouch(let r)? = try Sidecar.load(for: p)?.layers.last?.adjustment else { Issue.record("no Retouch layer"); return }
        #expect(r.strokes.count == 1 && abs(r.strokes[0].dx + 0.4) < 1e-9)
        #expect(await message("retouch_photo", ["photo": f, "tool": "clone", "strokes": [["points": [[0.5, 0.5]], "size": 0.1]]]).contains("source"))
        _ = try await Sandbox.call("create_snapshot", ["photo": f, "name": "one"])
        _ = try await Sandbox.call("set_settings", ["photo": f, "set": ["exposure": 1]])
        _ = try await Sandbox.call("update_snapshot", ["photo": f, "snapshot": "one", "name": "two", "current_settings": true])
        #expect(Sidecar.snapshots(for: p).map(\.name) == ["two"] && Sidecar.snapshots(for: p)[0].settings.light.exposure == 1)
        let name = "P \(UUID().uuidString.prefix(6))"
        _ = try await Sandbox.call("save_preset", ["photo": f, "name": .string(name)])
        // another photo's edits are .json as well: a preset never goes over them
        #expect(await message("update_preset", ["preset": .string(name), "export_to": .string(Sidecar.url(for: p).path), "replace": true]).contains("isn't a preset"))
        _ = try await Sandbox.call("update_preset", ["preset": .string(name), "export_to": .string(dir.path)])
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).contains("\(name).json"))
    }

    @Test func trashAsksFirst() async throws {
        let dir = Sandbox.dir(), p = Sandbox.photo(dir)
        _ = try await Sandbox.call("set_settings", ["photo": .string(p.path), "set": ["exposure": 1]])
        let r = try await Sandbox.call("photon_trash_photos", ["photos": [.string(p.path)]])
        #expect(r["trashed"] == 0 && r["photos"]?.array?.first?["files"]?.array?.count == 2)
        #expect(FileManager.default.fileExists(atPath: p.path) && FileManager.default.fileExists(atPath: Sidecar.url(for: p).path))
    }

    // MARK: Arguments

    /// A number too large to be a pixel count ended the server (and with it the agent's session).
    @Test func hugeNumbersAreRefusedNotACrash() async throws {
        let p = Sandbox.photo(Sandbox.dir()), (_, d) = try await document()
        #expect(await message("render_preview", ["photo": .string(p.path), "long_edge": 1e300]).contains("out of range"))
        #expect(await message("photon_doc_render", ["doc": d, "size": 1e19]).contains("out of range"))
        #expect(await message("remove_color_swatch", ["photo": .string(p.path), "swatch": 1e300]) != "")
        #expect(await message("photon_doc_crop", ["doc": d, "rect": [1e300, 0, 1e300, 5]]).contains("out of range"))
        #expect(await message("export", ["paths": [.string(p.path)], "quality": 500]).contains("1…100"))
        #expect(await message("export", ["paths": [.string(p.path)], "suffix": "/../x"]).contains("file names"))
    }

    @Test func argumentsThatDidNothingAreNamed() async throws {
        let (_, d) = try await document()
        let r = try await Sandbox.call("photon_doc_paint", ["doc": d, "layer": "Px", "action": "gradient", "data": "0,0,50,0", "pencil": true])
        #expect(r["ignored"] == ["pencil"])
        let c = try await Sandbox.call("photon_doc_paint", ["doc": d, "layer": "Px", "action": "gradient", "data": "0,0,50,0", "preset": "copper", "color": "#ff0000"])
        #expect(c["preset"] == "Copper" && "\(c["notes"] ?? .null)".contains("its own colors") && c["ignored"] == nil)
        let t = try await Sandbox.call("photon_doc_paint", ["doc": d, "layer": "Px", "action": "gradient", "data": "0,0,50,0", "preset": "Foreground to Transparent", "color": "#ff0000", "transparency": false])
        #expect(t["preset"] == "Foreground to Transparent" && t["notes"] == nil && t["ignored"] == nil)
        #expect(await message("photon_doc_paint", ["doc": d, "layer": "Px", "action": "gradient", "data": "0,0,50,0", "preset": "Nope"]).contains("There's no gradient “Nope”"))
        #expect(try await Sandbox.call("photon_doc_canvas", ["doc": d, "action": "rotate", "direction": "180"])["ignored"] == nil)
    }
}
