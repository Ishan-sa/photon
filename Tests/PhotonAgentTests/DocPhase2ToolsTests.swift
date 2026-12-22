import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import PhotonAgent
@testable import PhotonCore

/// Phase 2 agent tools: clipping, mask actions, paths, vector masks from SVG and saved paths.
@Suite struct DocPhase2ToolsTests {
    init() { _ = Sandbox.ready }

    func cli(_ argv: [String]) async throws -> JSON {
        let (tool, args) = try CLI.parse(argv)
        return try await tool.call(args).json
    }

    func newDoc(_ w: Int = 400, _ h: Int = 300) async throws -> URL {
        let url = Sandbox.dir().appendingPathComponent("p2.photon")
        _ = try await cli(["doc", "new", url.path, "--width", "\(w)", "--height", "\(h)", "--background", "transparent"])
        let pkg = DocumentPackage(directory: url)
        var doc = try pkg.read()
        doc.layers = []
        try pkg.write(doc)
        return url
    }

    func read(_ url: URL) throws -> PhotonDocument { try DocumentPackage(directory: url).read() }
    func layer(_ url: URL, _ name: String) throws -> DocLayer { try #require(try read(url).allLayers.first { $0.name == name }) }

    // MARK: clip

    @Test func clipFollowsPhotoshopsRules() async throws {
        let url = try await newDoc()
        for c in ["#111111", "#222222", "#333333", "#444444"] { _ = try await cli(["doc", "add-layer", url.path, "--fill", c]) }
        // bottom to top: Color Fill 1…4
        await #expect(throws: AgentError.self) { try await cli(["doc", "clip", url.path, "Color Fill 1", "on"]) }   // nothing below
        var r = try await cli(["doc", "clip", url.path, "Color Fill 2", "on"])
        #expect(r["layer"]?["clipped"] == true && r["base"] == "Color Fill 1")
        _ = try await cli(["doc", "clip", url.path, "Color Fill 3"])                   // toggle
        _ = try await cli(["doc", "clip", url.path, "Color Fill 4", "on"])
        #expect(try read(url).layers.map(\.clipped) == [false, true, true, true])
        #expect(try read(url).clippingBase(of: try layer(url, "Color Fill 4").id)?.name == "Color Fill 1")

        // release in the middle: it and the clipped layers above it leave the set
        r = try await cli(["doc", "clip", url.path, "Color Fill 3", "off"])
        #expect(r["changed"] == ["Color Fill 3", "Color Fill 4"])
        #expect(try read(url).layers.map(\.clipped) == [false, true, false, false])
        // off on a base releases its set; off on a plain layer is refused
        _ = try await cli(["doc", "clip", url.path, "Color Fill 1", "off"])
        #expect(try read(url).layers.allSatisfy { !$0.clipped })
        await #expect(throws: AgentError.self) { try await cli(["doc", "clip", url.path, "Color Fill 1", "off"]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "clip", url.path, "Color Fill 2", "sideways"]) }

        // MCP, with a boolean
        _ = try await Sandbox.call("photon_doc_clip", ["doc": .string(url.path), "layer": "Color Fill 2", "state": true])
        #expect(try layer(url, "Color Fill 2").clipped)

        // the bottom of a group has nothing below it either, and add-layer --clipped checks the same
        _ = try await cli(["doc", "add-layer", url.path, "--group"])
        _ = try await cli(["doc", "add-layer", url.path, "--paint", "--in-group", "Group 1"])
        await #expect(throws: AgentError.self) { try await cli(["doc", "clip", url.path, "Layer 1", "on"]) }
        _ = try await cli(["doc", "add-layer", url.path, "--fill", "#ffffff", "--above", "Layer 1", "--clipped"])
        #expect(try layer(url, "Color Fill 5").clipped)
        _ = try await cli(["doc", "add-layer", url.path, "--group"])
        await #expect(throws: AgentError.self) { try await cli(["doc", "add-layer", url.path, "--fill", "#fff", "--in-group", "Group 2", "--clipped"]) }
        #expect(try read(url).allLayers.count == 8)                  // the refusal saved nothing
    }

    @Test func theBackgroundCantBeClipped() async throws {
        let url = Sandbox.dir().appendingPathComponent("bg.photon")
        _ = try await cli(["doc", "new", url.path, "--width", "40", "--height", "40", "--background", "white"])
        let bg = try #require(try read(url).layers.first)
        guard bg.isBackground else { return }        // the factory's blank documents start with one
        _ = try await cli(["doc", "add-layer", url.path, "--fill", "#000000"])
        await #expect(throws: AgentError.self) { try await cli(["doc", "clip", url.path, bg.name, "on"]) }
        _ = try await cli(["doc", "clip", url.path, "Color Fill 1", "on"])      // clipping onto the Background is fine
        #expect(try layer(url, "Color Fill 1").clipped)
    }

    // MARK: mask actions

    @Test func maskWordsSwitchLinkAndDelete() async throws {
        let url = try await newDoc(400, 300)
        _ = try await cli(["doc", "add-layer", url.path, "--paint"])
        _ = try await cli(["doc", "set", url.path, "Layer 1", "transform.scaleX=0.5", "transform.scaleY=0.5"])   // content 400×300 at 100…300, 75…225
        // reveal a canvas rect: lands in content space (linked)
        var r = try await cli(["doc", "mask", url.path, "Layer 1", "selection:rect:100,75,100,150"])
        var m = try #require(try layer(url, "Layer 1").mask)
        #expect(m.linked && m.mask.base == 0)
        guard case .path(let p)? = m.mask.items.first?.shape else { Issue.record("no path"); return }
        #expect(abs(p.bounds.minX) < 1e-9 && abs(p.bounds.width - 0.5) < 1e-9 && abs(p.bounds.height - 1) < 1e-9)
        #expect(r["layer"]?["mask"]?["spec"] == "path:4 points")

        r = try await cli(["doc", "mask", url.path, "Layer 1", "disable", "density=50%", "feather=4"])
        m = try #require(try layer(url, "Layer 1").mask)
        #expect(!m.enabled && m.mask.density == 0.5 && m.feather == 4)
        _ = try await cli(["doc", "mask", url.path, "Layer 1", "enable", "invert"])
        m = try #require(try layer(url, "Layer 1").mask)
        #expect(m.enabled && m.mask.invert)

        // unlink keeps it where it is on the canvas: now canvas-normalised, x 100…200 of 400
        _ = try await cli(["doc", "mask", url.path, "Layer 1", "unlink"])
        m = try #require(try layer(url, "Layer 1").mask)
        #expect(!m.linked)
        if case .path(let q)? = m.mask.items.first?.shape {
            #expect(abs(q.bounds.minX - 0.25) < 1e-9 && abs(q.bounds.width - 0.25) < 1e-9 && abs(q.bounds.minY - 0.25) < 1e-9)
        } else { Issue.record("no path after unlink") }
        _ = try await cli(["doc", "mask", url.path, "Layer 1", "link"])
        if case .path(let q)? = try layer(url, "Layer 1").mask?.mask.items.first?.shape {
            #expect(abs(q.bounds.minX) < 1e-9 && abs(q.bounds.width - 0.5) < 1e-9)
        }

        // doc set mask.linked converts too
        _ = try await cli(["doc", "set", url.path, "Layer 1", "mask.linked=false"])
        if case .path(let q)? = try layer(url, "Layer 1").mask?.mask.items.first?.shape {
            #expect(abs(q.bounds.minX - 0.25) < 1e-9)
        }
        _ = try await cli(["doc", "set", url.path, "Layer 1", "mask.linked=true"])

        // several shapes, subtracting, and a saved path
        _ = try await cli(["doc", "path", url.path, "add", "Hole", "ellipse:140,140,20,20"])
        r = try await cli(["doc", "mask", url.path, "Layer 1", "selection:ellipse:100,75,200,150", "-selection:path:Hole", "feather=2"])
        m = try #require(try layer(url, "Layer 1").mask)
        #expect(m.mask.items.map(\.op) == [.add, .subtract] && m.feather == 2)
        // & keeps what's in both; a selection of several shapes is one item
        r = try await cli(["doc", "mask", url.path, "Layer 1", "selection:rect:100,75,100,150", "&selection:rect:150,75,150,150", "&linear:0,0.5,1,0.5"])
        m = try #require(try layer(url, "Layer 1").mask)
        #expect(m.mask.items.map(\.join) == [.add, .intersect, .intersect] && m.mask.base == 0)
        #expect(r["layer"]?["mask"]?["spec"] == "path:4 points &path:4 points &linear:0,0.5,1,0.5")

        await #expect(throws: AgentError.self) { try await cli(["doc", "mask", url.path, "Layer 1", "link", "unlink"]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "mask", url.path, "Layer 1", "density=lots"]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "mask", url.path, "Layer 1", "selection:path:Nope"]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "mask", url.path, "Layer 1", "delete", "invert"]) }
        r = try await cli(["doc", "mask", url.path, "Layer 1", "delete"])
        #expect(r["layer"]?["mask"] == nil)
        await #expect(throws: AgentError.self) { try await cli(["doc", "mask", url.path, "Layer 1", "enable"]) }   // no mask now
    }

    @Test func applyBakesAPixelLayersMask() async throws {
        let url = try await newDoc(40, 20)
        _ = try await cli(["doc", "add-layer", url.path, "--paint"])
        // paint the layer black through a fill, then mask its left half and apply
        let pkg = DocumentPackage(directory: url)
        var doc = try pkg.read()
        let id = try #require(doc.layers.first?.id)
        doc.update(id) { l in if case .paint(var p) = l.content { p.items = [.fill(PaintFill(color: .black, area: Mask()))]; l.content = .paint(p) } }
        try pkg.write(doc)
        _ = try await cli(["doc", "mask", url.path, "Layer 1", "selection:rect:0,0,20,20"])
        let r = try await cli(["doc", "mask", url.path, "Layer 1", "apply"])
        #expect(r["applied"] == true && r["layer"]?["mask"] == nil && r["layer"]?["paint"]?["bitmap"] == true)
        let png = Sandbox.dir().appendingPathComponent("a.png")
        _ = try await cli(["doc", "export", url.path, "--out", png.path])
        let src = try #require(CGImageSourceCreateWithURL(png as CFURL, nil))
        let cg = try #require(CGImageSourceCreateImageAtIndex(src, 0, nil))
        let ctx = CGContext(data: nil, width: 40, height: 20, bitsPerComponent: 8, bytesPerRow: 160, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: 40, height: 20))
        let px = ctx.data!.assumingMemoryBound(to: UInt8.self)
        #expect(px[(10 * 40 + 5) * 4 + 3] > 250, "left half painted")
        #expect(px[(10 * 40 + 35) * 4 + 3] < 5, "right half gone")

        // adjustment layers (and smart objects) refuse, as in Photoshop
        _ = try await cli(["doc", "add-layer", url.path, "--adjustment", "curves"])
        await #expect(throws: AgentError.self) { try await cli(["doc", "mask", url.path, "Curves 1", "apply"]) }
    }

    // MARK: paths and vector masks

    @Test func svgPathDataParsesAndRoundTrips() throws {
        // absolute and relative lines, a cubic, and close
        let p = try PathSpec.svg("M10 10 L 90 10 l0,80 H10 z")
        #expect(p.subpaths.count == 1 && p.subpaths[0].closed && p.subpaths[0].nodes.count == 4)
        #expect(p.bounds == CGRect(x: 10, y: 10, width: 80, height: 80))
        let c = try PathSpec.svg("m 0 0 c 10 0 20 10 20 20 S 30 40 40 40 Z M50,50 60,50 60,60z")
        #expect(c.subpaths.count == 2)
        #expect(c.subpaths[0].nodes[1].anchor == CGPoint(x: 20, y: 20))
        #expect(c.subpaths[0].nodes[0].outHandle == CGPoint(x: 10, y: 0) && c.subpaths[0].nodes[1].inHandle == CGPoint(x: 20, y: 10))
        // S reflects the last control point: (20,20) − ((20,10) − (20,20)) = (20,30)
        #expect(c.subpaths[0].nodes[1].outHandle == CGPoint(x: 20, y: 30) && c.subpaths[0].nodes[1].kind == .smooth)
        #expect(c.subpaths[1].nodes.count == 3)                 // implicit lines after M
        // compact numbers: signs and dots as separators, exponents
        let t = try PathSpec.svg("M1-2L.5.5 1e1,2e0Z")
        #expect(t.subpaths[0].nodes.map(\.anchor) == [CGPoint(x: 1, y: -2), CGPoint(x: 0.5, y: 0.5), CGPoint(x: 10, y: 2)])
        // a closing point that repeats the first is merged into it
        let r = try PathSpec.svg("M0 0 C 0 -5 10 -5 10 0 C 10 5 0 5 0 0 Z")
        #expect(r.subpaths[0].nodes.count == 2 && r.subpaths[0].nodes[0].inHandle == CGPoint(x: 0, y: 5))
        // round trip through svgData
        for v in [p, c, r] { #expect(try PathSpec.svg(PathSpec.svgData(v)) == v) }
        // Q becomes a cubic
        let q = try PathSpec.svg("M0 0 Q 30 30 60 0")
        #expect(q.subpaths[0].nodes[0].outHandle == CGPoint(x: 20, y: 20) && q.subpaths[0].nodes[1].inHandle == CGPoint(x: 40, y: 20))

        for bad in ["L 1 2", "M 1", "M 0 0 A 1 1 0 0 1 5 5", "M 0 0 L 1 x", ""] {
            #expect(throws: AgentError.self, "\(bad)") { try PathSpec.svg(bad) }
        }
    }

    @Test func pathsPanelAddListDelete() async throws {
        let url = try await newDoc(200, 100)
        var r = try await cli(["doc", "path", url.path, "add", "Tri", "M", "10", "10", "L", "50", "10", "L", "30", "40", "Z"])
        #expect(r["path"]?["points"] == 3 && r["path"]?["bounds"] == [10, 10, 40, 30])
        _ = try await cli(["doc", "path", url.path, "add", "Box", "rect:0,0,0.5,0.5", "--units", "fraction"])
        _ = try await cli(["doc", "path", url.path, "add", "Pts", "0,0 20,0 20,20"])
        _ = try await cli(["doc", "path", url.path, "add", "work", "ellipse:0,0,10,10"])
        r = try await cli(["doc", "path", url.path, "list"])
        #expect(r["paths"]?.array?.compactMap { $0["name"]?.string } == ["Tri", "Box", "Pts", "Work Path"])
        #expect(r["paths"]?.array?[1]["bounds"] == [0, 0, 100, 50])
        #expect(r["paths"]?.array?[0]["svg"] == "M 10 10 L 50 10 L 30 40 Z")
        let doc = try read(url)
        #expect(doc.paths.count == 3 && doc.workPath != nil)

        await #expect(throws: AgentError.self) { try await cli(["doc", "path", url.path, "add", "Tri", "rect:0,0,5,5"]) }   // exists
        _ = try await cli(["doc", "path", url.path, "add", "Tri", "rect:0,0,5,5", "--replace"])
        #expect(try read(url).paths.first?.path.bounds == CGRect(x: 0, y: 0, width: 5, height: 5))
        await #expect(throws: AgentError.self) { try await cli(["doc", "path", url.path, "add", "X", "wobble"]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "path", url.path, "add", "X"]) }

        _ = try await cli(["doc", "path", url.path, "delete", "box"])
        _ = try await cli(["doc", "path", url.path, "delete", "work"])
        #expect(try read(url).paths.map(\.name) == ["Tri", "Pts"] && (try read(url)).workPath == nil)
        await #expect(throws: AgentError.self) { try await cli(["doc", "path", url.path, "delete", "Box"]) }

        // MCP form
        let m = try await Sandbox.call("photon_doc_path", ["doc": .string(url.path), "action": "add", "name": "Line", "data": "M0 0 L 10 10"])
        #expect(m["path"]?["name"] == "Line")
    }

    @Test func vectorMasksFromSvgAndSavedPaths() async throws {
        let url = try await newDoc(400, 300)
        _ = try await cli(["doc", "add-layer", url.path, "--paint"])
        _ = try await cli(["doc", "set", url.path, "Layer 1", "transform.scaleX=2", "transform.scaleY=2"])
        // canvas rect 100,50 200×100 → content 150,100 100×50 (as rect: in the phase 1 test)
        var r = try await cli(["doc", "vector-mask", url.path, "Layer 1", "svg:M100 50 h200 v100 h-200 z"])
        #expect(r["layer"]?["vectorMask"]?["bounds"] == [150, 100, 100, 50])
        _ = try await cli(["doc", "path", url.path, "add", "Frame", "rect:100,50,200,100"])
        r = try await cli(["doc", "vector-mask", url.path, "Layer 1", "path:Frame", "--feather", "3"])
        #expect(r["layer"]?["vectorMask"]?["bounds"] == [150, 100, 100, 50] && r["layer"]?["vectorMask"]?["feather"] == 3)
        // unlink: canvas px, and it keeps its place
        r = try await cli(["doc", "vector-mask", url.path, "Layer 1", "--linked", "false"])
        #expect(r["layer"]?["vectorMask"]?["linked"] == false && r["layer"]?["vectorMask"]?["bounds"] == [100, 50, 200, 100])
        // reveal all / hide all
        r = try await cli(["doc", "vector-mask", url.path, "Layer 1", "reveal"])
        #expect(r["layer"]?["vectorMask"]?["invert"] == true && r["layer"]?["vectorMask"]?["points"] == 0)
        r = try await cli(["doc", "vector-mask", url.path, "Layer 1", "hide"])
        #expect(r["layer"]?["vectorMask"]?["invert"] == false)
        await #expect(throws: AgentError.self) { try await cli(["doc", "vector-mask", url.path, "Layer 1", "path:Nope"]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "vector-mask", url.path, "Layer 1", "svg:Q 1 2"]) }
    }

    @Test func commandLinesParse() throws {
        let (t, a) = try CLI.parse(["doc", "path", "a.photon", "add", "Notch", "M0", "0", "l", "-5", "0", "z"])
        #expect(t.name == "photon_doc_path" && a["name"] == "Notch" && a["data"] == ["M0", "0", "l", "-5", "0", "z"])
        let (c, b) = try CLI.parse(["doc", "clip", "a.photon", "#2", "off"])
        #expect(c.name == "photon_doc_clip" && b["state"] == "off")
        let (m, d) = try CLI.parse(["doc", "mask", "a.photon", "#2", "unlink", "density=0.5", "-selection:rect:0,0,5,5"])
        #expect(m.name == "photon_doc_mask" && d["spec"] == ["unlink", "density=0.5", "-selection:rect:0,0,5,5"])
        #expect(CLI.docHelp.contains("photon-cli doc clip <doc> <layer> [state]"))
    }

    // MARK: arrange through the app's layer commands

    @Test func arrangeStepsAndKeepsOneLayer() async throws {
        let url = try await newDoc()
        for c in ["#111111", "#222222", "#333333"] { _ = try await cli(["doc", "add-layer", url.path, "--fill", c]) }
        let names = { try DocOperations.rows(try read(url)).map(\.layer.name) }
        _ = try await cli(["doc", "arrange", url.path, "forward", "Color Fill 1"])
        #expect(try names() == ["Color Fill 3", "Color Fill 1", "Color Fill 2"])
        _ = try await cli(["doc", "arrange", url.path, "front", "Color Fill 2"])
        #expect(try names() == ["Color Fill 2", "Color Fill 3", "Color Fill 1"])
        _ = try await cli(["doc", "arrange", url.path, "back", "Color Fill 2"])
        _ = try await cli(["doc", "arrange", url.path, "backward", "Color Fill 3"])
        #expect(try names() == ["Color Fill 1", "Color Fill 3", "Color Fill 2"])
        // duplicate names "<name> copy" like ⌘J; deleting everything is refused
        let r = try await cli(["doc", "duplicate-layer", url.path, "Color Fill 1"])
        #expect(r["layer"]?["name"] == "Color Fill 1 copy")
        await #expect(throws: AgentError.self) { try await cli(["doc", "delete-layer", url.path, "#1", "#2", "#3", "#4"]) }
        #expect(try read(url).layers.count == 4)
    }
}
