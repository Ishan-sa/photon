import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import PhotonAgent
@testable import PhotonCore

/// What the parallel phase-1 work has landed yet: tests that need it switch themselves on.
enum DocProbe {
    static let imageLayers: Bool = {
        let d = Sandbox.dir(), p = Sandbox.photo(d)
        let pkg = DocumentPackage(directory: d.appendingPathComponent("probe.photon"))
        return (try? DocumentFactory.imageLayer(for: p, canvas: DocCanvas(width: 10, height: 10), into: pkg)) != nil
    }()
    static let fromPhoto: Bool = {
        let d = Sandbox.dir(), p = Sandbox.photo(d)
        let pkg = DocumentPackage(directory: d.appendingPathComponent("probe.photon"))
        return (try? DocumentFactory.fromPhoto(p, settings: EditSettings(), into: pkg)) != nil
    }()
    static let blank: Bool = !DocumentFactory.blank(width: 10, height: 10, background: .white).layers.isEmpty
    static let canvasOps: Bool =
        DocumentOps.resizeCanvas(PhotonDocument(canvas: DocCanvas(width: 10, height: 10)), width: 20, height: 10, anchor: .center).canvas.width == 20
}

@Suite struct DocToolsTests {
    init() { _ = Sandbox.ready }

    /// Runs a photon-cli command line (`doc …`) through the parser and the tool.
    func cli(_ argv: [String]) async throws -> JSON {
        let (tool, args) = try CLI.parse(argv)
        return try await tool.call(args).json
    }

    func newDoc(_ w: Int = 400, _ h: Int = 300, background: String = "transparent") async throws -> URL {
        let url = Sandbox.dir().appendingPathComponent("t.photon")
        _ = try await cli(["doc", "new", url.path, "--width", "\(w)", "--height", "\(h)", "--background", background])
        // start from an empty stack, whatever the factory's blank document holds (a Background, or Layer 1)
        let pkg = DocumentPackage(directory: url)
        var doc = try pkg.read()
        doc.layers = []
        try pkg.write(doc)
        return url
    }

    func read(_ url: URL) throws -> PhotonDocument { try DocumentPackage(directory: url).read() }

    func names(_ url: URL) throws -> [String] { DocOperations.rows(try read(url)).map(\.layer.name) }

    // MARK: new / info

    @Test func newWritesAPackageAndInfoReadsIt() async throws {
        let url = try await newDoc(640, 480)
        #expect(DocumentPackage.isDocument(url))
        #expect(FileManager.default.fileExists(atPath: url.appendingPathComponent("document.json").path))
        #expect(FileManager.default.fileExists(atPath: url.appendingPathComponent("preview.jpg").path))
        let doc = try read(url)
        #expect(doc.canvas.width == 640 && doc.canvas.height == 480)

        let info = try await cli(["doc", "info", url.path])
        #expect(info["canvas"]?["width"] == 640 && info["canvas"]?["height"] == 480)
        #expect(info["layers"]?.array != nil)

        // presets, ppi, the extension added, and no overwriting without replace
        let dir = Sandbox.dir()
        let p = try await cli(["doc", "new", dir.appendingPathComponent("post").path, "--preset", "instagram square"])
        #expect(p["doc"]?.string?.hasSuffix("post.photon") == true)
        #expect(p["canvas"]?["width"] == 1080 && p["canvas"]?["ppi"] == 72)
        await #expect(throws: AgentError.self) { try await cli(["doc", "new", dir.appendingPathComponent("post.photon").path, "--width", "10", "--height", "10"]) }
        _ = try await cli(["doc", "new", dir.appendingPathComponent("post.photon").path, "--width", "10", "--height", "10", "--replace"])
        #expect(try read(dir.appendingPathComponent("post.photon")).canvas.width == 10)
        await #expect(throws: AgentError.self) { try await cli(["doc", "new", dir.appendingPathComponent("x").path, "--width", "10"]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "new", dir.appendingPathComponent("x").path, "--width", "10", "--height", "10", "--background", "#zz0000"]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "info", dir.path]) }      // a folder, not a document
    }

    // MARK: add-layer

    @Test func addLayerMakesEachKindWhereAsked() async throws {
        let url = try await newDoc()
        var r = try await cli(["doc", "add-layer", url.path, "--adjustment", "brightnessContrast", "--json", #"{"brightness":20}"#])
        #expect(r["layer"]?["params"]?["brightness"] == 20)
        // named and masked as the app makes them (Photoshop's "Curves 1", with a white mask)
        #expect(r["layer"]?["name"] == "Brightness/Contrast 1")
        #expect(r["layer"]?["mask"]?["spec"] == "all")
        r = try await cli(["doc", "add-layer", url.path, "--fill", "#FF8000", "--opacity", "0.5", "--blend", "multiply"])
        #expect(r["layer"]?["color"] == "#FF8000" && r["layer"]?["opacity"] == 0.5 && r["layer"]?["blend"] == "multiply")
        #expect(r["layer"]?["name"] == "Color Fill 1")
        _ = try await cli(["doc", "add-layer", url.path, "--group"])
        _ = try await cli(["doc", "add-layer", url.path, "--paint", "--in-group", "Group 1"])
        _ = try await cli(["doc", "add-layer", url.path, "--adjustment", "curves", "--above", "Brightness/Contrast 1", "--name", "Tone"])
        #expect(try names(url) == ["Group 1", "Layer 1", "Color Fill 1", "Tone", "Brightness/Contrast 1"])

        let doc = try read(url)
        let paint = try #require(doc.allLayers.first { $0.name == "Layer 1" })
        #expect(doc.location(of: paint.id)?.parent == doc.allLayers.first { $0.name == "Group 1" }?.id)
        guard case .paint(let p) = paint.content else { Issue.record("not a paint layer"); return }
        #expect(p.width == 400 && p.height == 300 && p.transform.x == 200)

        // info nests the group's children and numbers rows in panel order
        let info = try await cli(["doc", "info", url.path])
        let top = try #require(info["layers"]?.array?.first)
        #expect(top["index"] == 1 && top["kind"] == "group" && top["children"]?.array?.first?["index"] == 2)

        await #expect(throws: AgentError.self) { try await cli(["doc", "add-layer", url.path]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "add-layer", url.path, "--fill", "#fff", "--group"]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "add-layer", url.path, "--adjustment", "sparkle"]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "add-layer", url.path, "--text", "Hello", "--shape", "rect:0,0,5,5"]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "add-layer", url.path, "--fill", "#fff", "--in-group", "Tone"]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "add-layer", url.path, "--adjustment", "curves", "--json", #"{"nope":1}"#]) }
        #expect(try read(url).allLayers.count == 5)                    // refusals saved nothing
    }

    // MARK: addressing

    @Test func layersAreNamedByIdNameOrIndex() throws {
        var doc = PhotonDocument(canvas: DocCanvas(width: 10, height: 10))
        let a = DocLayer(.adjustment(.invert), name: "A"), b = DocLayer(.adjustment(.invert), name: "B")
        var g = DocLayer(.group(GroupContent(children: [b])), name: "G")
        g.id = UUID()
        doc.layers = [a, g]
        #expect(try DocOperations.resolve(doc, "#1").id == g.id)
        #expect(try DocOperations.resolve(doc, "#2").id == b.id)
        #expect(try DocOperations.resolve(doc, "#3").id == a.id)
        #expect(try DocOperations.resolve(doc, a.id.uuidString.lowercased()).id == a.id)
        #expect(try DocOperations.resolve(doc, "b").id == b.id)       // case-insensitive when unique
        #expect(throws: AgentError.self) { try DocOperations.resolve(doc, "#4") }
        #expect(throws: AgentError.self) { try DocOperations.resolve(doc, "missing") }
        doc.layers.append(DocLayer(.adjustment(.invert), name: "A"))
        #expect(throws: AgentError.self) { try DocOperations.resolve(doc, "A") }
    }

    // MARK: set

    @Test func setChangesLayerFieldsAndRefusesNonsense() async throws {
        let url = try await newDoc()
        _ = try await cli(["doc", "add-layer", url.path, "--adjustment", "brightnessContrast"])
        _ = try await cli(["doc", "add-layer", url.path, "--paint"])
        _ = try await cli(["doc", "add-layer", url.path, "--group"])
        // the bottom layer has nothing to clip to
        await #expect(throws: AgentError.self) { try await cli(["doc", "set", url.path, "Brightness/Contrast 1", "clipped=true"]) }
        var r = try await cli(["doc", "set", url.path, "Layer 1", "opacity=40%", "fill=0.8", "blend=screen", "hidden=true",
                               "clipped=true", "locks.position=true", "colorLabel=red", "transform.x=50", "transform.scaleX=-0.5", "transform.rotation=15"])
        let l = try #require(r["layer"])
        #expect(l["opacity"] == 0.4 && l["fill"] == 0.8 && l["blend"] == "screen" && l["visible"] == false && l["clipped"] == true)
        #expect(l["locks"]?["position"] == true && l["colorLabel"] == "red")
        #expect(l["transform"]?["x"] == 50 && l["transform"]?["scaleX"] == -0.5 && l["transform"]?["rotation"] == 15)
        let saved = try #require(try read(url).allLayers.first { $0.name == "Layer 1" })
        #expect(saved.content.transform?.scaleX == -0.5 && saved.locks.position && saved.colorLabel == .red)

        r = try await cli(["doc", "set", url.path, "Brightness/Contrast 1", "params.brightness=35", "name=42"])
        #expect(r["layer"]?["params"]?["brightness"] == 35 && r["layer"]?["name"] == "42")

        // groups: Pass Through and back
        r = try await cli(["doc", "set", url.path, "Group 1", "blend=multiply"])
        #expect(r["layer"]?["passThrough"] == false && r["layer"]?["blend"] == "multiply")
        r = try await cli(["doc", "set", url.path, "Group 1", "blend=passThrough"])
        #expect(r["layer"]?["passThrough"] == true)

        // MCP form: an object
        _ = try await Sandbox.call("photon_doc_set", ["doc": .string(url.path), "layer": "42", "set": ["visible": false, "opacity": 0.25]])
        let bc = try #require(try read(url).allLayers.first { $0.name == "42" })
        #expect(!bc.visible && bc.opacity == 0.25)

        for bad in [["opacity=2"], ["blend=sparkly"], ["visible=maybe"], ["develop.exposure=1"], ["frobs=1"],
                    ["mask.enabled=false"], ["colorLabel=pink"], ["transform.skew=3"]] {
            await #expect(throws: AgentError.self, "\(bad)") { try await cli(["doc", "set", url.path, "Layer 1"] + bad) }
        }
        await #expect(throws: AgentError.self) { try await cli(["doc", "set", url.path, "42", "transform.x=3"]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "set", url.path, "42", "params.nope=3"]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "set", url.path, "Layer 1"]) }
    }

    /// An image layer made by hand (no factory needed): develop.* goes through set_settings' setter.
    @Test func developPathsEditAnImageLayersOwnSettings() async throws {
        let url = try await newDoc(200, 200)
        let pkg = DocumentPackage(directory: url)
        let photo = Sandbox.photo(Sandbox.dir(), w: 96, h: 64)
        let asset = try pkg.addAsset(copying: photo)
        var doc = try pkg.read()
        let layer = DocLayer(.image(ImageContent(assetID: asset, originalName: "a.jpg", pixelWidth: 96, pixelHeight: 64,
                                                 transform: .centred(in: doc.canvas))), name: "Photo")
        doc.layers.append(layer)
        try pkg.write(doc)

        var r = try await cli(["doc", "set", url.path, "Photo", "develop.exposure=0.5", "develop.saturation.blue=-30", "develop.crop.w=0.5"])
        #expect(r["layer"]?["image"]?["edited"] == true)
        #expect(r["layer"]?["image"]?["pixelWidth"] == 48 && r["layer"]?["image"]?["pixelHeight"] == 64)
        let saved = try read(url).layer(layer.id)
        guard case .image(let i) = saved?.content else { Issue.record("not an image"); return }
        #expect(i.settings.light.exposure == 0.5 && i.settings.crop.w == 0.5)
        #expect(i.settings.hsl.saturation[Operations.band("blue")!] == -30)

        r = try await cli(["doc", "info", url.path, "Photo"])
        #expect(r["layer"]?["develop"]?["light"]?["exposure"] == 0.5)
        await #expect(throws: AgentError.self) { try await cli(["doc", "set", url.path, "Photo", "develop.exposure=9"]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "set", url.path, "Photo", "develop.wobble=1"]) }
        #expect(try read(url).layer(layer.id) == saved)                // refused edits change nothing
    }

    // MARK: masks

    @Test func maskSpecsLandOnTheLayer() async throws {
        let url = try await newDoc()
        _ = try await cli(["doc", "add-layer", url.path, "--adjustment", "curves"])
        var r = try await cli(["doc", "mask", url.path, "Curves 1", "reveal"])
        #expect(r["layer"]?["mask"]?["spec"] == "all")
        r = try await cli(["doc", "mask", url.path, "Curves 1", "hide"])
        #expect(r["layer"]?["mask"]?["spec"] == "none")
        r = try await cli(["doc", "mask", url.path, "Curves 1", "linear:0,0,0,0.5", "-subject", "--feather", "12", "--invert"])
        #expect(r["layer"]?["mask"]?["spec"] == "linear:0,0,0,0.5 -subject (inverted)")
        #expect(r["layer"]?["mask"]?["feather"] == 12)
        #expect(r["notes"]?.array?.contains { $0.string?.contains("Apple Vision") == true } == true)
        let m = try #require(try read(url).allLayers.first?.mask)
        #expect(m.linked && m.enabled && m.feather == 12 && m.mask.items.count == 2)

        // no spec: just the switches
        r = try await cli(["doc", "mask", url.path, "Curves 1", "--enabled", "false", "--linked", "false", "--density", "0.5"])
        #expect(r["layer"]?["mask"]?["enabled"] == false && r["layer"]?["mask"]?["linked"] == false && r["layer"]?["mask"]?["density"] == 0.5)
        _ = try await cli(["doc", "set", url.path, "Curves 1", "mask.enabled=true", "mask.invert=false"])
        #expect(try read(url).allLayers.first?.mask?.enabled == true)
        #expect(try read(url).allLayers.first?.mask?.mask.invert == false)

        r = try await cli(["doc", "mask", url.path, "Curves 1", "none"])
        #expect(r["layer"]?["mask"] == nil)
        await #expect(throws: AgentError.self) { try await cli(["doc", "mask", url.path, "Curves 1", "wobble:1"]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "mask", url.path, "Curves 1"]) }

        // the Background takes no mask
        var doc = try read(url)
        var bg = DocLayer(.fill(FillContent(.solid(.white))), name: "Background")
        bg.isBackground = true
        doc.layers.insert(bg, at: 0)
        try DocumentPackage(directory: url).write(doc)
        await #expect(throws: AgentError.self) { try await cli(["doc", "mask", url.path, "Background", "reveal"]) }
    }

    @Test func vectorMasksAreStoredInTheLayersOwnSpace() async throws {
        let url = try await newDoc(400, 300)
        _ = try await cli(["doc", "add-layer", url.path, "--paint"])
        _ = try await cli(["doc", "set", url.path, "Layer 1", "transform.scaleX=2", "transform.scaleY=2"])
        // canvas rect 100,50 200×100 → the 400×300 content scaled 2× about the centre: content 150,100 100×50
        var r = try await cli(["doc", "vector-mask", url.path, "Layer 1", "rect:100,50,200,100", "--feather", "4"])
        #expect(r["layer"]?["vectorMask"]?["bounds"] == [150, 100, 100, 50])
        #expect(r["layer"]?["vectorMask"]?["linked"] == true && r["layer"]?["vectorMask"]?["feather"] == 4)
        r = try await cli(["doc", "vector-mask", url.path, "Layer 1", "ellipse:0,0,0.5,0.5", "--units", "fraction"])
        #expect(r["layer"]?["vectorMask"]?["bounds"] == [100, 75, 100, 75])
        r = try await cli(["doc", "vector-mask", url.path, "Layer 1", "--invert"])
        #expect(r["layer"]?["vectorMask"]?["invert"] == true)
        r = try await cli(["doc", "vector-mask", url.path, "Layer 1", "polygon:0,0,10,0,10,10"])
        #expect(r["layer"]?["vectorMask"]?["points"] == 3)
        r = try await cli(["doc", "vector-mask", url.path, "Layer 1", "none"])
        #expect(r["layer"]?["vectorMask"] == nil)
        await #expect(throws: AgentError.self) { try await cli(["doc", "vector-mask", url.path, "Layer 1", "rect:1,2,3"]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "vector-mask", url.path, "Layer 1", "star:1,2,3,4"]) }
    }

    // MARK: arrange

    @Test func moveGroupUngroupDeleteDuplicate() async throws {
        let url = try await newDoc()
        for c in ["#111111", "#222222", "#333333", "#444444"] { _ = try await cli(["doc", "add-layer", url.path, "--fill", c]) }
        #expect(try names(url) == ["Color Fill 4", "Color Fill 3", "Color Fill 2", "Color Fill 1"])

        _ = try await cli(["doc", "move-layer", url.path, "Color Fill 4", "--bottom"])
        #expect(try names(url) == ["Color Fill 3", "Color Fill 2", "Color Fill 1", "Color Fill 4"])
        _ = try await cli(["doc", "move-layer", url.path, "#4", "--above", "Color Fill 2"])
        #expect(try names(url) == ["Color Fill 3", "Color Fill 4", "Color Fill 2", "Color Fill 1"])
        _ = try await cli(["doc", "move-layer", url.path, "Color Fill 3", "--below", "Color Fill 1"])
        #expect(try names(url) == ["Color Fill 4", "Color Fill 2", "Color Fill 1", "Color Fill 3"])

        // group two non-adjacent layers: the group sits where the topmost was, their order kept
        var r = try await cli(["doc", "group", url.path, "Color Fill 4", "Color Fill 1", "--name", "Pair"])
        #expect(try names(url) == ["Pair", "Color Fill 4", "Color Fill 1", "Color Fill 2", "Color Fill 3"])
        #expect(r["layer"]?["children"]?.array?.count == 2)
        // into and out of a group
        _ = try await cli(["doc", "move-layer", url.path, "Color Fill 3", "--into", "Pair", "--bottom"])
        #expect(try names(url) == ["Pair", "Color Fill 4", "Color Fill 1", "Color Fill 3", "Color Fill 2"])
        _ = try await cli(["doc", "move-layer", url.path, "Color Fill 4", "--into", "root"])
        #expect(try names(url) == ["Color Fill 4", "Pair", "Color Fill 1", "Color Fill 3", "Color Fill 2"])
        #expect(try read(url).layers.count == 3)

        // duplicate a group: new ids all the way down, placed just above
        r = try await cli(["doc", "duplicate-layer", url.path, "Pair"])
        #expect(try names(url) == ["Color Fill 4", "Pair copy", "Color Fill 1", "Color Fill 3", "Pair", "Color Fill 1", "Color Fill 3", "Color Fill 2"])
        let doc = try read(url)
        #expect(Set(doc.allLayers.map(\.id)).count == doc.allLayers.count)

        _ = try await cli(["doc", "ungroup", url.path, "Pair copy"])
        #expect(try names(url) == ["Color Fill 4", "Color Fill 1", "Color Fill 3", "Pair", "Color Fill 1", "Color Fill 3", "Color Fill 2"])
        r = try await cli(["doc", "delete-layer", url.path, "Pair", "#1"])
        #expect(r["deleted"] == ["Pair", "Color Fill 4"])
        #expect(try names(url) == ["Color Fill 1", "Color Fill 3", "Color Fill 2"])

        // the MCP tool does the same
        _ = try await Sandbox.call("photon_doc_arrange", ["doc": .string(url.path), "action": "move", "layers": ["#3"], "top": true])
        #expect(try names(url) == ["Color Fill 2", "Color Fill 1", "Color Fill 3"])

        await #expect(throws: AgentError.self) { try await cli(["doc", "move-layer", url.path, "#1"]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "move-layer", url.path, "#1", "--above", "#1"]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "move-layer", url.path, "#1", "--into", "#2"]) }  // not a group
        await #expect(throws: AgentError.self) { try await cli(["doc", "ungroup", url.path, "#1"]) }
        await #expect(throws: AgentError.self) { try await Sandbox.call("photon_doc_arrange", ["doc": .string(url.path), "action": "spin", "layers": ["#1"]]) }
    }

    @Test func aGroupCantMoveIntoItself() async throws {
        let url = try await newDoc()
        _ = try await cli(["doc", "add-layer", url.path, "--group"])
        _ = try await cli(["doc", "add-layer", url.path, "--group", "--in-group", "Group 1"])
        await #expect(throws: AgentError.self) { try await cli(["doc", "move-layer", url.path, "Group 1", "--into", "Group 2"]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "move-layer", url.path, "Group 1", "--into", "Group 1"]) }
        #expect(try names(url) == ["Group 1", "Group 2"])
    }

    // MARK: render / export

    @Test func renderAndExportWriteImagesOfTheCanvas() async throws {
        let url = try await newDoc(300, 200)
        _ = try await cli(["doc", "add-layer", url.path, "--fill", "#00ff00"])
        let r = try await Tools.call("photon_doc_render", ["doc": .string(url.path), "size": 150])
        #expect(r.json["width"] == 150 && r.json["height"] == 100)
        #expect(r.mimeType == "image/jpeg" && r.image?.starts(with: [0xFF, 0xD8]) == true)

        let png = url.deletingLastPathComponent().appendingPathComponent("out/flat.png")
        let e = try await cli(["doc", "export", url.path, "--out", png.path])
        #expect(e["format"] == "png" && e["width"] == 300 && e["height"] == 200)
        let src = try #require(CGImageSourceCreateWithURL(png as CFURL, nil))
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        #expect(props?[kCGImagePropertyPixelWidth] as? Int == 300)

        // default name beside the document, never over an existing file
        let a = try await cli(["doc", "export", url.path])
        let b = try await cli(["doc", "export", url.path])
        #expect(a["path"]?.string?.hasSuffix("t.jpg") == true && b["path"]?.string?.hasSuffix("t-2.jpg") == true)
        await #expect(throws: AgentError.self) { try await cli(["doc", "export", url.path, "--format", "gif"]) }
    }

    // MARK: command line and MCP

    @Test func docCommandsParseAndAreListed() throws {
        let (t, a) = try CLI.parse(["doc", "set", "a.photon", "#2", "opacity=0.5", "blend=multiply"])
        #expect(t.name == "photon_doc_set")
        #expect(a == ["doc": "a.photon", "layer": "#2", "set": ["opacity=0.5", "blend=multiply"]])
        let (m, b) = try CLI.parse(["doc", "mask", "a.photon", "Curves", "subject", "-luminance:0.8,1", "--feather=3"])
        #expect(m.name == "photon_doc_mask" && b["spec"] == ["subject", "-luminance:0.8,1"] && b["feather"] == 3)
        let (n, c) = try CLI.parse(["doc", "add-layer", "a.photon", "--adjustment", "curves", "--json", "{}"])
        #expect(n.name == "photon_doc_add_layer" && c["params"] == "{}")
        let (g, d) = try CLI.parse(["doc", "group", "a.photon", "A", "B"])
        #expect(g.command == "doc group" && d["layers"] == ["A", "B"])
        #expect(throws: AgentError.self) { try CLI.parse(["doc", "frobnicate", "a.photon"]) }

        let mcp = Set(Tools.all.map(\.name))
        for name in ["photon_doc_new", "photon_doc_info", "photon_doc_add_layer", "photon_doc_set", "photon_doc_mask", "photon_doc_vector_mask",
                     "photon_doc_clip", "photon_doc_path", "photon_doc_arrange", "photon_doc_canvas", "photon_doc_render", "photon_doc_export"] {
            #expect(mcp.contains(name), "\(name)")
        }
        #expect(Tools.commandOnly.allSatisfy { !mcp.contains($0.name) && Tools.command($0.command) != nil })
        for t in Tools.commandOnly {
            for p in t.positionals { #expect(t.properties[p] != nil, "\(t.name).\(p)") }
            for r in t.required { #expect(t.properties[r] != nil, "\(t.name).\(r)") }
        }
        #expect(CLI.docHelp.contains("photon-cli doc move-layer <doc> <layer>"))
        #expect(CLI.help.contains("doc --help"))
    }

    @Test func cliRunPrintsDocHelpAndSavesRenders() async throws {
        let url = try await newDoc(64, 64)
        final class Box: @unchecked Sendable { var out: [String] = [] }
        let box = Box()
        #expect(await CLI.run(["doc"], print: { box.out.append($0) }, error: { _ in }) == 0)
        #expect(box.out.last?.contains("doc add-layer") == true)
        #expect(await CLI.run(["doc", "render", url.path], print: { box.out.append($0) }, error: { _ in }) == 0)
        let path = try #require(try JSON.parse(box.out.last ?? "")["path"]?.string)
        #expect(FileManager.default.fileExists(atPath: path))
    }

    // MARK: needs the files agent's factory

    @Test(.enabled(if: DocProbe.imageLayers)) func addLayerPlacesAnImage() async throws {
        let url = try await newDoc(400, 300)
        let photo = Sandbox.photo(Sandbox.dir(), w: 96, h: 64)
        _ = try await Sandbox.call("set_settings", ["photo": .string(photo.path), "set": ["exposure": 0.4]])
        let r = try await cli(["doc", "add-layer", url.path, "--image", photo.path])
        #expect(r["layer"]?["kind"] == "image")
        #expect(r["layer"]?["image"]?["edited"] == true)
        let doc = try read(url)
        guard case .image(let i) = doc.allLayers.last?.content else { Issue.record("no image layer"); return }
        #expect(i.settings.light.exposure == 0.4)
        #expect(FileManager.default.fileExists(atPath: DocumentPackage(directory: url).assetURL(i.assetID).path))
    }

    @Test(.enabled(if: DocProbe.fromPhoto)) func newFromAPhotoSitsBesideIt() async throws {
        let dir = Sandbox.dir(), photo = Sandbox.photo(dir, "p.jpg", w: 96, h: 64)
        let r = try await cli(["doc", "new", "--from", photo.path])
        #expect(r["doc"]?.string?.hasSuffix("/p.photon") == true)
        #expect(r["canvas"]?["width"] == 96 && r["canvas"]?["height"] == 64)
        await #expect(throws: AgentError.self) { try await cli(["doc", "new", "--from", photo.path, "--width", "5"]) }
    }

    @Test(.enabled(if: DocProbe.blank)) func aColouredBackgroundIsALockedBackgroundLayer() async throws {
        let url = Sandbox.dir().appendingPathComponent("bg.photon")
        let r = try await cli(["doc", "new", url.path, "--width", "100", "--height", "50", "--background", "#336699"])
        let bg = try #require(try read(url).layers.first)
        #expect(bg.isBackground)
        guard case .fill(let f) = bg.content, case .solid(let c) = f.kind else { Issue.record("not a colour fill"); return }
        #expect(DocOperations.hex(c) == "#336699")
        #expect(r["stack"]?.array?.count == 1)
        // Photoshop's Background: no mask, no moving, no grouping, stays at the bottom
        _ = try await cli(["doc", "add-layer", url.path, "--fill", "#ffffff"])
        await #expect(throws: AgentError.self) { try await cli(["doc", "mask", url.path, bg.name, "reveal"]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "move-layer", url.path, bg.name, "--top"]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "group", url.path, bg.name]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "move-layer", url.path, "#1", "--below", bg.name]) }
        _ = try await cli(["doc", "move-layer", url.path, "#1", "--bottom"])
        #expect(try read(url).layers.first?.id == bg.id)
        // made a normal layer, it can
        _ = try await cli(["doc", "set", url.path, bg.name, "isBackground=false"])
        _ = try await cli(["doc", "move-layer", url.path, bg.name, "--top"])
        #expect(try read(url).layers.last?.id == bg.id)
    }

    // MARK: needs the transform agent's DocumentOps

    @Test(.enabled(if: DocProbe.canvasOps)) func canvasCommandsResizeAndRotate() async throws {
        let url = try await newDoc(400, 200)
        var r = try await cli(["doc", "canvas-size", url.path, "--width", "500", "--anchor", "topLeft"])
        #expect(r["canvas"]?["width"] == 500 && r["before"]?["width"] == 400)
        r = try await cli(["doc", "image-size", url.path, "--width", "250"])
        #expect(r["canvas"]?["width"] == 250 && r["canvas"]?["height"] == 100)
        r = try await cli(["doc", "rotate", url.path, "cw"])
        #expect(r["canvas"]?["width"] == 100 && r["canvas"]?["height"] == 250)
        _ = try await Sandbox.call("photon_doc_canvas", ["doc": .string(url.path), "action": "image_size", "percent": 200])
        #expect(try read(url).canvas.width == 200)
    }

    /// The Background can't be see-through: what the canvas grows by, and what is cut from it, takes a colour.
    @Test func theBackgroundTakesTheBackgroundColour() async throws {
        let dir = Sandbox.dir(), photo = Sandbox.photo(dir, "b.jpg", w: 96, h: 64)
        let made = try await cli(["doc", "new", "--from", photo.path])
        let url = URL(fileURLWithPath: try #require(made["doc"]?.string)), name = try #require(try read(url).layers.first?.name)
        func hex(_ x: Int, _ y: Int) async throws -> String? { try await cli(["doc", "sample-color", url.path, "\(x),\(y)"])["samples"]?.array?.first?["hex"]?.string?.lowercased() }
        _ = try await cli(["doc", "area", url.path, name, "clear", "rect:10,10,20,20", "--color", "#0000ff"])
        #expect(try await hex(20, 20) == "#0000ff")
        _ = try await cli(["doc", "area", url.path, name, "cut-to-layer", "rect:40,10,20,20"])
        #expect(try read(url).layers.count == 2 && read(url).layers[0].isBackground)
        _ = try await cli(["doc", "delete-layer", url.path, try #require(try read(url).layers.last?.name)])
        #expect(try await hex(50, 20) == "#ffffff")
        _ = try await cli(["doc", "canvas-size", url.path, "--width", "120", "--anchor", "left", "--color", "#00ff00"])
        #expect(try await hex(110, 30) == "#00ff00")
        #expect(try await hex(20, 20) == "#0000ff")
        #expect(try read(url).layers.map(\.isBackground) == [true])
        // an ordinary layer is see-through there, so a colour makes no sense
        _ = try await cli(["doc", "set", url.path, name, "isBackground=false"])
        #expect(try read(url).layers[0].backgroundFills == nil)
        #expect(try await hex(110, 30) == "#00ff00")
        await #expect(throws: AgentError.self) { try await cli(["doc", "area", url.path, name, "clear", "rect:0,0,5,5", "--color", "#0000ff"]) }
    }

    @Test func canvasArgumentsAreChecked() async throws {
        let url = try await newDoc(40, 20)
        await #expect(throws: AgentError.self) { try await cli(["doc", "rotate", url.path, "sideways"]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "canvas-size", url.path, "--anchor", "middle"]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "image-size", url.path]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "canvas-size", url.path, "--width", "0"]) }
    }
}
