import CoreGraphics
import Foundation
import Testing
@testable import PhotonAgent
@testable import PhotonCore

/// `doc channels`, and channels as the target of doc paint, area and filter.
@Suite struct DocChannelToolsTests {
    init() { _ = Sandbox.ready }

    /// 120 × 80: red 200, green 60, blue 30 on the left half; 40, 120, 220 on the right.
    func document() async throws -> (URL, JSON) {
        let u = Sandbox.dir().appendingPathComponent("c.photon"), d = JSON.string(u.path)
        _ = try await call("photon_doc_new", ["doc": d, "width": 120, "height": 80])
        _ = try await call("photon_doc_add_layer", ["doc": d, "paint": true, "name": "Px"])
        _ = try await call("photon_doc_paint", ["doc": d, "layer": "Px", "action": "fill", "data": ["rect:0,0,60,80"], "color": "#c83c1e"])
        _ = try await call("photon_doc_paint", ["doc": d, "layer": "Px", "action": "fill", "data": ["rect:60,0,60,80"], "color": "#2878dc"])
        return (u, d)
    }
    @discardableResult func call(_ t: String, _ a: JSON) async throws -> JSON { try await Sandbox.call(t, a) }
    func read(_ u: URL) throws -> PhotonDocument { try DocumentPackage(directory: u).read() }
    func names(_ u: URL) throws -> [String] { try read(u).savedSelections.map(\.name) }
    func value(_ u: URL, _ name: String, _ x: Int, _ y: Int) throws -> Int {
        let d = try read(u), s = try #require(d.savedSelections.first { $0.name == name })
        let v = DocumentChannels.values(s, in: d, package: DocumentPackage(directory: u))
        return Int(v.pixels[y * v.width + x])
    }
    func rgb(_ d: JSON, _ x: Int, _ y: Int) async throws -> [Double] {
        try await call("photon_doc_sample_color", ["doc": d, "at": [.number(Double(x)), .number(Double(y))]])["samples"]?.array?.first?["rgb"]?.array?.compactMap(\.number) ?? []
    }
    func near(_ a: [Double], _ b: [Double]) -> Bool { a.count == 3 && zip(a, b).allSatisfy { abs($0 - $1) <= 2 } }
    func message(_ tool: String, _ args: JSON) async -> String { do { _ = try await call(tool, args); return "" } catch { return error.localizedDescription } }

    @Test func theListAndItsOrder() async throws {
        let (u, d) = try await document()
        func do_(_ a: [String: JSON]) async throws -> JSON { try await call("photon_doc_channels", .object(a.merging(["doc": d]) { x, _ in x })) }
        #expect(try await do_([:])["channels"]?.array?.compactMap { $0["name"]?.string } == ["RGB", "Red", "Green", "Blue"])
        #expect(try await do_(["action": "new"])["channel"]?["name"]?.string == "Alpha 1")
        #expect(try value(u, "Alpha 1", 5, 5) == 0)
        let made = try await do_(["action": "new", "name": "Sky", "selection": ["rect:0,0,60,40"], "color": "#0000ff", "opacity": 0.8, "indicates": "selected"])["channel"]
        #expect(made?["indicates"]?.string == "selected" && made?["color"]?.string?.lowercased() == "#0000ff" && made?["opacity"]?.number == 0.8)
        // shown the other way round, holding the same selection
        #expect(try value(u, "Sky", 5, 5) == 0 && value(u, "Sky", 5, 70) == 255)
        #expect(try await call("photon_doc_selection", ["doc": d])["savedSelections"]?.array?.compactMap { $0["name"]?.string } == ["Alpha 1", "Sky"])
        try await _ = do_(["action": "duplicate", "channel": "Sky"])
        try await _ = do_(["action": "duplicate", "channel": "Green", "invert": true])
        #expect(try names(u) == ["Alpha 1", "Sky", "Sky copy", "Green copy"])
        #expect(try abs(value(u, "Green copy", 5, 5) - 195) <= 1 && abs(value(u, "Green copy", 100, 5) - 135) <= 1)
        try await _ = do_(["action": "move", "channel": "Green copy", "to": 1])
        try await _ = do_(["action": "rename", "channel": "Sky copy", "name": "Trees"])
        try await _ = do_(["action": "delete", "channel": "2"])
        #expect(try names(u) == ["Green copy", "Sky", "Trees"])
        try await _ = do_(["action": "options", "channel": "Sky", "indicates": "masked"])
        #expect(try value(u, "Sky", 5, 5) == 255)
        #expect(await message("photon_doc_channels", ["doc": d, "action": "rename", "channel": "Sky", "name": "trees"]).contains("already"))
        #expect(await message("photon_doc_channels", ["doc": d, "action": "delete", "channel": "Red"]).contains("No alpha channel"))
        #expect(await message("photon_doc_channels", ["doc": d, "action": "move", "channel": "Sky", "to": 9]).contains("1…3"))
    }

    /// A 16-bit document's channels have 16 bits, through every command and a PSD.
    @Test func sixteenBits() async throws {
        for bits in [8, 16] {
            let u = Sandbox.dir().appendingPathComponent("deep.photon"), d = JSON.string(u.path)
            _ = try await call("photon_doc_new", ["doc": d, "width": 1200, "height": 40, "bits": .number(Double(bits))])
            _ = try await call("photon_doc_selection", ["doc": d, "action": "save", "name": "Soft", "selection": ["rect:0,0,600,40"], "modify": ["feather=100"]])
            _ = try await call("photon_doc_channels", ["doc": d, "action": "invert", "channel": "Soft"])
            _ = try await call("photon_doc_channels", ["doc": d, "action": "transform", "channel": "Soft", "by": [10, 0]])
            func greys(_ u: URL) throws -> Int {
                let doc = try read(u), s = try #require(doc.savedSelections.first)
                return Set(DocumentChannels.values(s, in: doc, package: DocumentPackage(directory: u)).deep ?? []).count
            }
            let psd = u.deletingPathExtension().appendingPathExtension("psd")
            _ = try await call("photon_doc_export_psd", ["doc": d, "out": .string(psd.path)])
            let f = try PSDFile.parse(Data(contentsOf: psd)), plane = try #require(try f.decodeComposite16()?.last)
            #expect(f.depth == bits)
            if bits == 16 { #expect(try greys(u) > 400 && Set(plane).count > 400) } else { #expect(try greys(u) == 0 && Set(plane).count <= 256) }
        }
    }

    @Test func dodgeAndBurn() async throws {
        let (u, d) = try await document()
        _ = try await call("photon_doc_channels", ["doc": d, "action": "duplicate", "channel": "Red", "name": "R"])      // 200, 40
        func tone(_ tool: String, _ more: [String: JSON]) -> JSON { .object(["doc": d, "tool": .string(tool), "layer": "channel:R", "size": 30, "hardness": 100].merging(more) { _, b in b }) }
        let layers = try read(u).layers
        _ = try await call("photon_doc_dodge_burn", tone("dodge", ["points": [0, 20, 120, 20], "range": "highlights", "exposure": 50]))
        #expect(try abs(value(u, "R", 20, 20) - 250) <= 2 && abs(value(u, "R", 100, 20) - 50) <= 2 && abs(value(u, "R", 20, 60) - 200) <= 1)
        _ = try await call("photon_doc_dodge_burn", tone("burn", ["points": [0, 60, 120, 60], "range": "shadows", "exposure": 50]))
        #expect(try abs(value(u, "R", 100, 60)) <= 1 && abs(value(u, "R", 20, 60) - 182) <= 2)
        #expect(try read(u).layers == layers)
        #expect(await message("photon_doc_dodge_burn", tone("sponge", ["points": [0, 20, 120, 20]])).contains("Sponge"))
        #expect(await message("photon_doc_dodge_burn", tone("burn", ["points": [0, 20, 120, 20], "range": "mids"])).contains("midtones"))
        #expect(await message("photon_doc_dodge_burn", ["doc": d, "tool": "burn", "points": [0, 20, 120, 20], "range": "shadows"]).contains("alpha channel"))
    }

    @Test func transform() async throws {
        let (u, d) = try await document()
        _ = try await call("photon_doc_channels", ["doc": d, "action": "duplicate", "channel": "Red", "name": "R"])      // 200, 40 from x = 60
        func go(_ more: [String: JSON]) -> JSON { .object(["doc": d, "action": "transform", "channel": "R"].merging(more) { _, b in b }) }
        _ = try await call("photon_doc_channels", go(["by": [30, 0]]))
        #expect(try value(u, "R", 10, 40) == 0 && value(u, "R", 80, 40) == 200 && value(u, "R", 100, 40) == 40)
        _ = try await call("photon_doc_channels", go(["flip": "horizontal"]))
        #expect(try value(u, "R", 110, 40) == 0 && value(u, "R", 40, 40) == 200 && value(u, "R", 10, 40) == 40)
        _ = try await call("photon_doc_channels", go(["scale": [50], "rotate": 90, "selection": ["rect:0,0,20,20"], "background": "#ffffff"]))
        #expect(try value(u, "R", 1, 1) == 255 && value(u, "R", 10, 10) == 40)
        #expect(await message("photon_doc_channels", go([:])).contains("needs"))
        #expect(await message("photon_doc_channels", ["doc": d, "action": "invert", "channel": "R", "by": [1, 1]]).contains("transform"))
    }

    /// `mask:<layer>`: every channel edit on a layer mask, with the picture and the channels as they were.
    @Test func layerMasks() async throws {
        let (u, d) = try await document()
        #expect(await message("photon_doc_dodge_burn", ["doc": d, "tool": "burn", "layer": "mask:Px", "points": "20,20,30,20"]).contains("no layer mask"))
        _ = try await call("photon_doc_mask", ["doc": d, "layer": "Px", "spec": ["reveal"]])
        let before = try read(u), px = try #require(before.allLayers.first { $0.name == "Px" })
        func mask(_ x: Int, _ y: Int) throws -> Int {
            let doc = try read(u), r = DocumentRenderer(package: DocumentPackage(directory: u))
            return Int(DocumentChannels.values(try #require(try DocumentChannels.withMask(of: px.id, in: doc, renderer: r).alpha(px.id)), in: doc, package: r.package).pixels[y * 120 + x])
        }
        #expect(try mask(20, 20) == 255)
        let out = try await call("photon_doc_dodge_burn", ["doc": d, "tool": "burn", "layer": "mask:Px", "range": "highlights", "points": "20,20,30,20", "size": 20, "hardness": 100])
        #expect(out["channel"]?["kind"]?.string == "mask" && out["channel"]?["name"]?.string == "Px Mask")
        #expect(try abs(mask(25, 20) - 128) <= 2 && mask(25, 60) == 255)
        _ = try await call("photon_doc_retouch", ["doc": d, "tool": "clone", "layer": "mask:Px", "points": "85,60,90,60", "source": [22, 20], "size": 14, "hardness": 100])
        #expect(try abs(mask(87, 60) - 128) <= 3)
        _ = try await call("photon_doc_pixel_brush", ["doc": d, "tool": "blur", "layer": "mask:Px", "points": "15,30,35,30", "size": 20, "hardness": 100, "strength": 100])
        #expect(try mask(25, 29) > 135)
        _ = try await call("photon_doc_channels", ["doc": d, "action": "transform", "channel": "mask:Px", "by": [0, 30]])
        // it started as Reveal All: white comes in
        #expect(try abs(mask(25, 50) - 128) <= 3 && mask(25, 10) == 255)
        _ = try await call("photon_doc_channels", ["doc": d, "action": "invert", "channel": "mask:Px"])
        #expect(try mask(25, 10) == 0 && mask(60, 45) == 0 && mask(25, 37) == 0)
        _ = try await call("photon_doc_filter", ["doc": d, "layer": "mask:Px", "action": "add", "kind": "gaussian-blur"])
        #expect(try mask(25, 39) > 5)
        // off the canvas and back: nothing is lost
        let there = try mask(25, 50)
        _ = try await call("photon_doc_channels", ["doc": d, "action": "transform", "channel": "mask:Px", "by": [200, 0]])
        #expect(try mask(25, 50) == 0)
        _ = try await call("photon_doc_channels", ["doc": d, "action": "transform", "channel": "mask:Px", "by": [-200, 0]])
        #expect(try mask(25, 50) == there)
        let after = try read(u), now = try #require(after.layer(px.id))
        // nothing refers to a mask that was only in memory
        #expect(try !String(decoding: JSONEncoder().encode(after), as: UTF8.self).contains("live-"))
        #expect(after.savedSelections == before.savedSelections && now.content == px.content && now.filters.isEmpty && after.layers.count == before.layers.count)
        #expect(await message("photon_doc_channels", ["doc": d, "action": "delete", "channel": "mask:Px"]).contains("layer mask takes"))
    }

    @Test func liquify() async throws {
        let (u, d) = try await document()
        _ = try await call("photon_doc_channels", ["doc": d, "action": "new", "name": "R", "selection": ["rect:0,0,40,80"]])      // white, black from x = 40
        let before = try read(u)
        let out = try await call("photon_doc_liquify", ["doc": d, "layer": "channel:R", "action": "forward-warp", "at": "36,40,52,40", "set": ["size=40", "density=100", "pressure=100"]])
        #expect(out["channel"]?["name"]?.string == "R")
        #expect(try value(u, "R", 45, 40) > 200 && value(u, "R", 45, 76) == 0 && value(u, "R", 45, 3) == 0)
        #expect(try read(u).layers == before.layers)
        _ = try await call("photon_doc_mask", ["doc": d, "layer": "Px", "spec": ["reveal"]])
        _ = try await call("photon_doc_dodge_burn", ["doc": d, "tool": "burn", "layer": "mask:Px", "range": "highlights", "points": "30,40,31,40", "size": 20, "hardness": 100])
        func hidden() throws -> Int {
            let doc = try read(u), r = DocumentRenderer(package: DocumentPackage(directory: u)), id = try #require(doc.allLayers.first { $0.name == "Px" }).id
            return try #require(DocumentChannels.maskPicture(of: id, in: doc, width: 120, height: 80, renderer: r)).pixels.count { $0 < 200 }
        }
        let small = try hidden()
        let made = try await call("photon_doc_liquify", ["doc": d, "layer": "mask:Px", "action": "bloat", "at": "30,40", "set": ["size=60", "ticks=30"]])
        #expect(made["channel"]?["kind"]?.string == "mask")
        let big = try hidden()
        #expect(small > 100 && big > small * 5 / 4, "\(small) \(big)")
        let doc = try read(u), px = try #require(doc.allLayers.first { $0.name == "Px" })
        #expect(px.filters.isEmpty && doc.savedSelections.count == 1)
        #expect(await message("photon_doc_liquify", ["doc": d, "layer": "channel:R", "action": "freeze", "at": "10,10"]).contains("for good"))
    }

    @Test func blurGalleryAndDisplace() async throws {
        let (u, d) = try await document()
        _ = try await call("photon_doc_channels", ["doc": d, "action": "new", "name": "R", "selection": ["rect:0,0,40,80"]])      // white, black from x = 40
        let layers = try read(u).layers
        // Tilt-Shift: sharp in the middle, blurred at the top
        _ = try await call("photon_doc_filter", ["doc": d, "layer": "channel:R", "action": "add", "kind": "tilt-shift", "set": ["tilt=50:50:20:0:5:10"]])
        let top = try value(u, "R", 42, 2), middle = try value(u, "R", 42, 40)
        let left = try value(u, "R", 5, 40)
        #expect(top > 60 && middle < 20 && left == 255, "\(top) \(middle) \(left)")
        // Displace by a mid grey map leaves it, by a white one shifts it
        _ = try await call("photon_doc_channels", ["doc": d, "action": "new", "name": "S", "selection": ["rect:0,0,40,80"]])
        func map(_ grey: CGFloat, _ name: String) throws -> URL {
            let c = try #require(CGContext(data: nil, width: 32, height: 32, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            c.setFillColor(CGColor(srgbRed: grey, green: grey, blue: grey, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
            let f = u.deletingLastPathComponent().appendingPathComponent(name)
            try DocumentPackage.writePNG(try #require(c.makeImage()), to: f)
            return f
        }
        let before = try value(u, "S", 45, 40), edge = try value(u, "S", 35, 40)
        _ = try await call("photon_doc_filter", ["doc": d, "layer": "channel:S", "action": "add", "kind": "displace", "set": [.string("map=\(try map(1, "white.png").path)"), "horizontal=20", "vertical=0"]])
        #expect(before == 0 && edge == 255)
        let inside = try value(u, "S", 35, 40), outside = try value(u, "S", 45, 40)
        #expect(outside != before || inside != edge, "the edge moves")
        #expect(try read(u).layers == layers)
        #expect(await message("photon_doc_filter", ["doc": d, "layer": "channel:S", "action": "add", "kind": "lens-flare"]).contains("doesn't work"))
    }

    @Test func contentAwareFill() async throws {
        let (u, d) = try await document()
        _ = try await call("photon_doc_channels", ["doc": d, "action": "new", "name": "R", "selection": ["rect:0,0,120,80"]])
        let layers = try read(u).layers
        let black = { (t: String) in _ = try await call("photon_doc_paint", ["doc": d, "layer": .string(t), "action": "fill", "data": ["rect:20,30,12,12"], "color": "#000000"]) }
        try await black("channel:R")
        #expect(try value(u, "R", 25, 35) == 0)
        let out = try await call("photon_doc_content_aware_fill", ["doc": d, "layer": "channel:R", "selection": ["rect:16,26,20,20"]])
        #expect(out["channel"]?["name"]?.string == "R")
        #expect(try value(u, "R", 25, 35) > 245 && value(u, "R", 5, 5) == 255 && value(u, "R", 100, 60) == 255)
        #expect(try read(u).layers == layers, "no layer is added")
        // half strength, and a mode in which white does nothing
        try await black("channel:R")
        _ = try await call("photon_doc_content_aware_fill", ["doc": d, "layer": "channel:R", "selection": ["rect:16,26,20,20"], "mode": "multiply"])
        #expect(try value(u, "R", 25, 35) == 0)
        _ = try await call("photon_doc_content_aware_fill", ["doc": d, "layer": "channel:R", "selection": ["rect:16,26,20,20"], "opacity": 0.5])
        #expect(try abs(value(u, "R", 25, 35) - 128) < 8)
        // a layer mask
        _ = try await call("photon_doc_mask", ["doc": d, "layer": "Px", "spec": ["reveal"]])
        try await black("mask:Px")
        func mask() throws -> Int {
            let doc = try read(u), r = DocumentRenderer(package: DocumentPackage(directory: u)), id = try #require(doc.allLayers.first { $0.name == "Px" }).id
            return Int(try #require(DocumentChannels.maskPicture(of: id, in: doc, width: 120, height: 80, renderer: r)).pixels[35 * 120 + 25])
        }
        #expect(try mask() == 0)
        _ = try await call("photon_doc_content_aware_fill", ["doc": d, "layer": "mask:Px", "selection": ["rect:16,26,20,20"]])
        #expect(try mask() > 245)
        #expect(await message("photon_doc_content_aware_fill", ["doc": d, "layer": "channel:R", "selection": ["rect:1,1,9,9"], "output": "newLayer"]).contains("is for layers"))
        #expect(await message("photon_doc_content_aware_fill", ["doc": d, "selection": ["rect:1,1,9,9"], "mode": "behind"]).contains("isn't a mode"))
        // on the picture: a layer with the mode and the opacity
        _ = try await call("photon_doc_content_aware_fill", ["doc": d, "selection": ["rect:16,26,20,20"], "mode": "multiply", "opacity": 0.5])
        let made = try #require(try read(u).allLayers.first { $0.name.hasPrefix("Content-Aware Fill") })
        #expect(made.blend == .multiply && made.opacity == 0.5)
    }

    @Test func patchAndContentAwareMove() async throws {
        let (u, d) = try await document()
        _ = try await call("photon_doc_channels", ["doc": d, "action": "new", "name": "R", "selection": ["rect:0,0,120,80"]])
        _ = try await call("photon_doc_paint", ["doc": d, "layer": "channel:R", "action": "fill", "data": ["rect:20,30,12,12"], "color": "#000000"])
        let layers = try read(u).layers
        #expect(try value(u, "R", 25, 35) == 0)
        // the black spot patched with the white beside it
        var out = try await call("photon_doc_patch", ["doc": d, "layer": "channel:R", "selection": ["rect:16,26,20,20"], "by": [50, 0]])
        #expect(out["channel"]?["name"]?.string == "R")
        #expect(try value(u, "R", 25, 35) > 245 && value(u, "R", 75, 35) == 255 && value(u, "R", 5, 5) == 255)
        // a spot moved: gone from where it was, black where it lands
        _ = try await call("photon_doc_paint", ["doc": d, "layer": "channel:R", "action": "fill", "data": ["rect:20,30,12,12"], "color": "#000000"])
        out = try await call("photon_doc_content_aware_move", ["doc": d, "layer": "channel:R", "selection": ["rect:14,24,24,24"], "by": [60, 0]])
        #expect(try value(u, "R", 25, 35) > 200 && value(u, "R", 85, 35) < 60 && value(u, "R", 5, 5) == 255)
        #expect(try read(u).layers == layers, "no layer is added")
        // a layer mask the same way
        _ = try await call("photon_doc_mask", ["doc": d, "layer": "Px", "spec": ["reveal"]])
        _ = try await call("photon_doc_paint", ["doc": d, "layer": "mask:Px", "action": "fill", "data": ["rect:20,30,12,12"], "color": "#000000"])
        func mask(_ x: Int, _ y: Int) throws -> Int {
            let doc = try read(u), r = DocumentRenderer(package: DocumentPackage(directory: u)), id = try #require(doc.allLayers.first { $0.name == "Px" }).id
            return Int(try #require(DocumentChannels.maskPicture(of: id, in: doc, width: 120, height: 80, renderer: r)).pixels[y * 120 + x])
        }
        #expect(try mask(25, 35) == 0)
        out = try await call("photon_doc_patch", ["doc": d, "layer": "mask:Px", "selection": ["rect:16,26,20,20"], "by": [50, 0]])
        #expect(out["channel"]?["kind"]?.string == "mask")
        #expect(try mask(25, 35) > 245 && mask(100, 70) == 255 && read(u).layers.count == layers.count)
    }

    @Test func cloneAndHeal() async throws {
        let (u, d) = try await document()
        _ = try await call("photon_doc_channels", ["doc": d, "action": "new", "name": "R", "selection": ["rect:0,0,40,80"]])      // white, black from x = 40
        func go(_ tool: String, _ more: [String: JSON]) -> JSON { .object(["doc": d, "tool": .string(tool), "layer": "channel:R", "size": 20, "hardness": 100].merging(more) { _, b in b }) }
        let layers = try read(u).layers
        let out = try await call("photon_doc_retouch", go("clone", ["points": "80,30,90,30", "source": [15, 30]]))
        #expect(out["channel"]?["name"]?.string == "R")
        #expect(try value(u, "R", 85, 30) == 255 && value(u, "R", 85, 60) == 0 && value(u, "R", 20, 30) == 255)
        // the patch it made, healed away again
        _ = try await call("photon_doc_retouch", go("spot-healing", ["points": "78,30,92,30", "size": 34]))
        #expect(try value(u, "R", 85, 30) < 90)
        #expect(try read(u).layers == layers)
        #expect(await message("photon_doc_retouch", go("red-eye", ["points": "80,30"])).contains("alpha channel"))
    }

    @Test func remove() async throws {
        let (u, d) = try await document()
        _ = try await call("photon_doc_channels", ["doc": d, "action": "new", "name": "R", "selection": ["rect:0,0,120,80"]])
        let layers = try read(u).layers
        let black = { (t: String) in _ = try await call("photon_doc_paint", ["doc": d, "layer": .string(t), "action": "fill", "data": ["rect:20,30,12,12"], "color": "#000000"]) }
        try await black("channel:R")
        #expect(try value(u, "R", 25, 35) == 0)
        let out = try await call("photon_doc_retouch", ["doc": d, "tool": "remove", "layer": "channel:R", "points": "22,36,30,36", "size": 24])
        #expect(out["channel"]?["name"]?.string == "R" && out["engine"]?.string == "content-aware")
        #expect(try value(u, "R", 25, 35) > 245 && value(u, "R", 5, 5) == 255 && value(u, "R", 100, 60) == 255)
        #expect(try read(u).layers == layers, "no Retouch layer is added")
        // a layer mask, over a selection
        _ = try await call("photon_doc_mask", ["doc": d, "layer": "Px", "spec": ["reveal"]])
        try await black("mask:Px")
        func mask() throws -> Int {
            let doc = try read(u), r = DocumentRenderer(package: DocumentPackage(directory: u)), id = try #require(doc.allLayers.first { $0.name == "Px" }).id
            return Int(try #require(DocumentChannels.maskPicture(of: id, in: doc, width: 120, height: 80, renderer: r)).pixels[35 * 120 + 25])
        }
        #expect(try mask() == 0)
        _ = try await call("photon_doc_retouch", ["doc": d, "tool": "remove", "layer": "mask:Px", "selection": ["rect:16,26,20,20"]])
        #expect(try mask() > 245 && read(u).layers.count == layers.count)
    }

    @Test func pixelBrushes() async throws {
        let (u, d) = try await document()
        _ = try await call("photon_doc_channels", ["doc": d, "action": "duplicate", "channel": "Red", "name": "R"])      // 200, 40 from x = 60
        func brush(_ tool: String, _ more: [String: JSON]) -> JSON { .object(["doc": d, "layer": "channel:R", "tool": .string(tool), "size": 20, "hardness": 100, "strength": 100].merging(more) { _, b in b }) }
        let layers = try read(u).layers
        let out = try await call("photon_doc_pixel_brush", brush("blur", ["points": "60,10,60,30"]))
        #expect(out["channel"]?["name"]?.string == "R")
        #expect(try value(u, "R", 58, 20) < 190 && value(u, "R", 61, 20) > 50 && value(u, "R", 58, 60) == 200)
        _ = try await call("photon_doc_pixel_brush", brush("smudge", ["points": "40,60,80,60"]))
        #expect(try value(u, "R", 66, 60) > 50)
        #expect(try read(u).layers == layers)
        #expect(await message("photon_doc_pixel_brush", brush("mixer", ["points": "60,10,60,30"])).contains("Mixer"))
        #expect(await message("photon_doc_pixel_brush", brush("blur", ["points": "60,10,60,30", "sample_all": true])).contains("sample_all"))
        #expect(await message("photon_doc_pixel_brush", brush("blur", ["points": "900,900,950,950"])).contains("off the canvas"))
    }

    @Test func splitAndMerge() async throws {
        let (u, d) = try await document()
        #expect(await message("photon_doc_channels", ["doc": d, "action": "split"]).contains("Flatten Image"))
        _ = try await call("photon_doc_merge", ["doc": d, "action": "flatten"])
        _ = try await call("photon_doc_channels", ["doc": d, "action": "new", "name": "In/Out", "selection": ["rect:0,0,60,40"]])
        let before = try read(u)
        let made = try await call("photon_doc_channels", ["doc": d, "action": "split"])["made"]?.array ?? []
        #expect(made.compactMap { $0["channel"]?.string } == ["Red", "Green", "Blue", "In/Out"])
        let files = made.compactMap { $0["doc"]?.string }
        #expect(files.map { URL(fileURLWithPath: $0).lastPathComponent } == ["c_Red.photon", "c_Green.photon", "c_Blue.photon", "c_In-Out.photon"])
        #expect(try read(u) == before)
        #expect(await message("photon_doc_channels", ["doc": d, "action": "split"]).contains("already exists"))
        #expect(try read(URL(fileURLWithPath: files[0])).canvas.isGray)
        let out = u.deletingLastPathComponent().appendingPathComponent("rgb").path
        _ = try await call("photon_doc_channels", ["doc": .string(files[2]), "action": "merge", "green": .string(files[1]), "blue": .string(files[0]), "out": .string(out)])
        #expect(near(try await rgb(.string(out + ".photon"), 20, 20), [30, 60, 200]))
        #expect(near(try await rgb(.string(out + ".photon"), 100, 20), [220, 120, 40]))
        #expect(await message("photon_doc_channels", ["doc": d, "action": "merge", "green": .string(files[1]), "blue": .string(files[0]), "out": .string(out + "2")]).contains("Grayscale"))
        #expect(await message("photon_doc_channels", ["doc": d, "action": "list", "green": .string(files[1])]).contains("goes with merge"))
    }

    @Test func anAlphaChannelIsPainted() async throws {
        let (u, d) = try await document()
        try await call("photon_doc_channels", ["doc": d, "action": "new", "name": "A"])
        let layers = try read(u).layers
        try await call("photon_doc_paint", ["doc": d, "layer": "channel:A", "action": "stroke", "data": ["10,20,50,20"], "color": "#ffffff", "size": 10])
        #expect(try value(u, "A", 30, 20) == 255 && value(u, "A", 30, 40) == 0)
        try await call("photon_doc_paint", ["doc": d, "layer": "channel:A", "action": "erase", "data": ["10,20,30,20"], "background": "#000000", "size": 10])
        #expect(try value(u, "A", 20, 20) == 0 && value(u, "A", 45, 20) == 255)
        try await call("photon_doc_paint", ["doc": d, "layer": "channel:A", "action": "gradient", "data": ["0,0,120,0"], "color": "#ffffff", "background": "#000000"])
        #expect(try value(u, "A", 2, 40) > 245 && value(u, "A", 117, 40) < 10)
        // a see-through gradient leaves what's under it
        try await call("photon_doc_paint", ["doc": d, "layer": "channel:A", "action": "gradient", "data": ["0,0,120,0"], "preset": "Foreground to Transparent", "color": "#000000"])
        #expect(try value(u, "A", 2, 40) < 12 && value(u, "A", 117, 40) < 12 && (50...80).contains(value(u, "A", 60, 40)))
        try await call("photon_doc_area", ["doc": d, "layer": "channel:A", "action": "fill", "color": "#808080"])
        #expect(try value(u, "A", 60, 40) == 128)
        try await call("photon_doc_area", ["doc": d, "layer": "channel:A", "action": "clear", "selection": ["rect:0,0,60,80"]])
        #expect(try value(u, "A", 30, 40) == 0 && value(u, "A", 90, 40) == 128)
        try await call("photon_doc_area", ["doc": d, "layer": "channel:A", "action": "bucket", "at": [30, 40], "color": "#ffffff"])
        #expect(try value(u, "A", 5, 5) == 255 && value(u, "A", 90, 40) == 128)
        try await call("photon_doc_channels", ["doc": d, "action": "invert", "channel": "A", "selection": ["rect:0,0,120,40"]])
        #expect(try value(u, "A", 5, 5) == 0 && value(u, "A", 5, 60) == 255 && value(u, "A", 90, 10) == 127)
        try await call("photon_doc_channels", ["doc": d, "action": "adjust", "channel": "A", "adjustment": "threshold"])
        #expect(try value(u, "A", 90, 60) == 255 && value(u, "A", 90, 10) == 0)
        try await call("photon_doc_filter", ["doc": d, "layer": "channel:A", "action": "add", "kind": "gaussianBlur", "set": ["radius=6"]])
        #expect(try (60...200).contains(value(u, "A", 90, 40)))
        #expect(try read(u).layers == layers, "the picture is left alone")
        #expect(await message("photon_doc_filter", ["doc": d, "layer": "channel:A", "action": "add", "kind": "liquify"]).contains("doesn't work"))
        #expect(await message("photon_doc_paint", ["doc": d, "layer": "channel:Red", "action": "fill", "data": ["all"]]).contains("channels: Red"))
        #expect(await message("photon_doc_channels", ["doc": d, "action": "adjust", "channel": "A", "adjustment": "hueSaturation"]).contains("one channel"))
        #expect(await message("photon_doc_area", ["doc": d, "layer": "channel:A", "action": "copy-to-layer", "selection": ["all"]]).contains("alpha channel"))
    }

    @Test func someColourChannelsOnly() async throws {
        let (u, d) = try await document()
        try await call("photon_doc_paint", ["doc": d, "layer": "Px", "action": "fill", "data": ["rect:0,0,60,20"], "color": "#ffffff", "channels": "red"])
        #expect(try await near(rgb(d, 10, 10), [255, 60, 30]))
        #expect(try await near(rgb(d, 10, 50), [200, 60, 30]))
        try await call("photon_doc_paint", ["doc": d, "layer": "Px", "action": "erase", "data": ["10,50,50,50"], "background": "#000000", "size": 12, "channels": "green,blue"])
        #expect(try await near(rgb(d, 30, 50), [200, 0, 0]))
        try await call("photon_doc_area", ["doc": d, "layer": "Px", "action": "fill", "selection": ["rect:60,0,60,20"], "color": "#000000", "channels": "b"])
        #expect(try await near(rgb(d, 90, 10), [40, 120, 0]))
        try await call("photon_doc_filter", ["doc": d, "layer": "Px", "action": "add", "kind": "gaussianBlur", "set": ["radius=8"], "channels": "green"])
        #expect(try read(u).layers.last?.filters.first?.channels == .green)
        let e = try await rgb(d, 62, 70)
        #expect(abs(e[0] - 40) <= 2 && abs(e[2] - 220) <= 2 && e[1] > 70 && e[1] < 110, "\(e)")
        // a gradient's colours count as their greys on one channel, as a brush's does
        try await call("photon_doc_paint", ["doc": d, "layer": "Px", "action": "gradient", "data": ["0,0,120,0"], "color": "#0000ff", "background": "#0000ff", "channels": "red"])
        let g = try await rgb(d, 90, 10)
        #expect(abs(g[0] - DocumentMasks.grey(RGB(0, 0, 255))) <= 2 && g[2] == 0, "\(g)")
        #expect(await message("photon_doc_paint", ["doc": d, "layer": "Px", "action": "fill", "data": ["all"], "channels": "cyan"]).contains("red, green, blue"))
        #expect(await message("photon_doc_area", ["doc": d, "layer": "Px", "action": "clear", "selection": ["all"], "channels": "red"]).contains("goes with"))
    }

    /// The retouching commands and doc move-pixels with `channels`: the others stay as they were.
    @Test func retouchingAndMovingOneChannel() async throws {
        let (u, d) = try await document()
        func go(_ t: String, _ a: [String: JSON]) async throws -> JSON { try await call(t, .object(a.merging(["doc": d, "channels": "green"]) { x, _ in x })) }
        let start = try read(u)
        func again() throws { try DocumentPackage(directory: u).write(start) }
        /// Each place's colour.
        func has(_ want: [(Int, Int, [Double])]) async throws {
            for (x, y, c) in want { let is_ = try await rgb(d, x, y); #expect(near(is_, c), "\(x),\(y): \(is_), not \(c)") }
        }
        try await has([(20, 40, [200, 60, 30]), (100, 40, [40, 120, 220])])

        _ = try await go("photon_doc_retouch", ["tool": "clone", "points": "20,40", "source": "100,40", "size": 20, "hardness": 100, "layer": "Px"])
        try await has([(20, 40, [200, 120, 30]), (20, 10, [200, 60, 30])])
        // the next one goes on the same layer, one for every channel on its own
        _ = try await go("photon_doc_retouch", ["tool": "clone", "points": "20,65", "source": "100,65", "size": 20, "hardness": 100, "layer": "Retouch"])
        #expect(try read(u).allLayers.count == start.allLayers.count + 1)
        _ = try await call("photon_doc_retouch", ["doc": d, "tool": "clone", "points": "40,10", "source": "100,10", "size": 10, "hardness": 100, "layer": "Retouch"])
        #expect(try read(u).allLayers.count == start.allLayers.count + 2)
        try await has([(40, 10, [40, 120, 220])])
        try again()

        _ = try await go("photon_doc_dodge_burn", ["tool": "burn", "points": "100,40", "size": 20, "hardness": 100])
        let burnt = try await rgb(d, 100, 40)
        #expect(burnt.count == 3 && abs(burnt[0] - 40) <= 2 && burnt[1] < 100 && abs(burnt[2] - 220) <= 2, "\(burnt)")
        try again()
        _ = try await go("photon_doc_pixel_brush", ["layer": "Px", "tool": "smudge", "points": "50,40,75,40", "size": 20, "strength": 100, "hardness": 100])
        let smeared = try await rgb(d, 66, 40)
        #expect(smeared.count == 3 && abs(smeared[0] - 40) <= 2 && smeared[1] < 110 && abs(smeared[2] - 220) <= 2, "\(smeared)")
        try again()
        _ = try await go("photon_doc_patch", ["selection": ["rect:10,30,20,20"], "by": "70,0", "layer": "Px"])
        #expect(try read(u).allLayers.last?.advancedBlending?.channels == .green)
        let patched = try await rgb(d, 20, 40)
        #expect(patched.count == 3 && abs(patched[0] - 200) <= 2 && abs(patched[2] - 30) <= 2, "\(patched)")
        try again()

        // green alone goes, white behind it; the picture's own layer holds it
        _ = try await go("photon_doc_move_pixels", ["layer": "Px", "rect": "10,30,20,20", "by": "70,0"])
        try await has([(90, 40, [40, 60, 220]), (20, 40, [200, 255, 30]), (20, 10, [200, 60, 30])])
        #expect(try read(u).allLayers.count == start.allLayers.count)
        try again()
        _ = try await go("photon_doc_move_pixels", ["layer": "Px", "by": "30,0", "background": "#000000"])         // all of it
        try await has([(10, 40, [200, 0, 30]), (80, 40, [40, 60, 220]), (100, 40, [40, 120, 220])])

        #expect(await message("photon_doc_retouch", ["doc": d, "tool": "red-eye", "points": "20,40", "channels": "green"]).contains("all the colour channels"))
        #expect(await message("photon_doc_dodge_burn", ["doc": d, "tool": "sponge", "points": "20,40", "channels": "green"]).contains("all the colour channels"))
        #expect(await message("photon_doc_move_pixels", ["doc": d, "layer": "Px", "by": "10,0"]).contains("rect"))
        _ = try await call("photon_doc_channels", ["doc": d, "action": "new", "name": "R"])
        #expect(await message("photon_doc_retouch", ["doc": d, "tool": "clone", "points": "20,40", "source": "60,40", "layer": "channel:R", "channels": "green"]).contains("by itself"))
    }

    @Test func channelsAsSelectionsAndPictures() async throws {
        let (u, d) = try await document()
        try await call("photon_doc_selection", ["doc": d, "action": "save", "selection": ["channel:red"]])
        #expect(try names(u) == ["Alpha 1"] && abs(value(u, "Alpha 1", 5, 5) - 200) <= 1 && abs(value(u, "Alpha 1", 100, 5) - 40) <= 1)
        // faint, but there
        try await call("photon_doc_channels", ["doc": d, "action": "new", "name": "Faint", "selection": ["channel:green"]])
        #expect(try abs(value(u, "Faint", 5, 5) - 60) <= 1)
        let png = u.deletingLastPathComponent().appendingPathComponent("red.png")
        let o = try await call("photon_doc_channels", ["doc": d, "action": "image", "channel": "red", "size": 60, "out": .string(png.path)])
        #expect(o["width"]?.number == 60 && o["height"]?.number == 40 && FileManager.default.fileExists(atPath: png.path))
        // Grayscale: one channel
        try await call("photon_doc_mode", ["doc": d, "mode": "grayscale"])
        #expect(try await call("photon_doc_channels", ["doc": d])["channels"]?.array?.compactMap { $0["name"]?.string } == ["Gray", "Alpha 1", "Faint"])
        #expect(await message("photon_doc_channels", ["doc": d, "action": "duplicate", "channel": "red"]).contains("one colour channel"))
        try await call("photon_doc_channels", ["doc": d, "action": "duplicate", "channel": "gray"])
        #expect(try names(u) == ["Alpha 1", "Faint", "Gray copy"])
    }
}
