import CoreGraphics
import Foundation
import Testing
@testable import PhotonAgent
@testable import PhotonCore

@Suite(.serialized) struct BrushToolTests {
    private func groups(_ j: JSON) -> [String] { j["groups"]?.array?.compactMap { $0["name"]?.string } ?? [] }

    /// A new 200 × 120 document with one empty pixel layer, “Paint”, over white.
    private func document(_ dir: URL) async throws -> JSON {
        let f = JSON.string(dir.appendingPathComponent("art.photon").path)
        _ = try await Sandbox.call("photon_doc_new", ["doc": f, "width": 200, "height": 120, "background": "white"])
        _ = try await Sandbox.call("photon_doc_add_layer", ["doc": f, "paint": true, "name": "Paint"])
        return f
    }

    /// The document's pixels, RGBA from the top left.
    private func pixels(_ f: JSON, layer: String? = nil) throws -> (Int, Int) -> [UInt8] {
        let p = DocumentPackage(directory: URL(fileURLWithPath: f.string!)), doc = try p.read(), r = DocumentRenderer(package: p)
        var d = doc
        if let layer { d.layers = d.layers.filter { $0.name == layer } }
        let b = RGBABitmap(ciImage: r.render(d, scale: 1).cropped(to: CGRect(x: 0, y: 0, width: 200, height: 120)))
        return { x, y in let i = (y * b.width + x) * 4; return Array(b.pixels[i..<i + 4]) }
    }

    @Test func library() async throws {
        let dir = Sandbox.dir()
        try BrushLibrary.shared.change { $0 = .standard }
        var j = try await Sandbox.call("photon_brushes", [:])
        #expect(groups(j) == ["General Brushes", "Dry Media Brushes", "Wet Media Brushes", "Special Effects Brushes"])
        j = try await Sandbox.call("photon_brushes", ["action": "add", "name": "Leaves", "from": "spatter", "group": "Mine", "settings": "size=80, scatter=150, hue=20, size-control=fade:40, no-transfer"])
        #expect(j["added"]?["size"]?.number == 80 && groups(j).last == "Mine")
        let p = try #require(BrushLibrary.shared.sheet.named("mine/leaves"))
        #expect(p.brush.scatter?.scatter.jitter == 1.5 && p.brush.color?.hue == 0.2 && p.brush.shape?.size.control == .fade && p.brush.shape?.size.fade == 40)
        // the words it is described in make it again
        j = try await Sandbox.call("photon_brushes", ["action": "show", "name": "Leaves", "png": .string(dir.appendingPathComponent("s.png").path)])
        let words = try #require(j["settings"]?.string)
        var again = BrushSettings(tip: BrushTip(sample: p.brush.tip.sample))
        try BrushWords.apply(words, to: &again)
        #expect(BrushWords.describe(again) == words)
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("s.png").path))

        // out and in again
        let f = JSON.string(dir.appendingPathComponent("mine.abr").path)
        j = try await Sandbox.call("photon_brushes", ["action": "export", "name": f, "group": "Mine"])
        #expect(j["exported"]?.number == 1)
        j = try await Sandbox.call("photon_brushes", ["action": "import", "name": f])
        #expect(j["imported"]?.number == 1 && groups(j).filter { $0 == "Mine" }.count == 2)
        let back = try #require(BrushLibrary.shared.sheet.groups.last?.brushes.first)
        #expect(back.name == "Leaves" && back.brush.tip.diameter == 80 && abs((back.brush.scatter?.scatter.jitter ?? 0) - 1.5) < 0.01 && back.brush.tip.sample != nil)
        // two have the name now
        await #expect(throws: AgentError.self) { try await Sandbox.call("photon_brushes", ["action": "delete", "name": "Leaves"]) }
        _ = try await Sandbox.call("photon_brushes", ["action": "delete", "name": .string(back.id.uuidString)])
        _ = try await Sandbox.call("photon_brushes", ["action": "rename", "name": "Leaves", "to": "Dry Leaves"])
        _ = try await Sandbox.call("photon_brushes", ["action": "move", "name": "Dry Leaves", "before": "Chalk"])
        #expect(BrushLibrary.shared.sheet.groups[1].brushes.first?.name == "Dry Leaves")
        _ = try await Sandbox.call("photon_brushes", ["action": "load", "name": f])
        #expect(BrushLibrary.shared.sheet.groups.map(\.name) == ["Mine"])
        _ = try await Sandbox.call("photon_brushes", ["action": "restore-defaults"])

        // what can't be done says so, and changes nothing
        let bad = dir.appendingPathComponent("bad.abr"), before = BrushLibrary.shared.sheet
        try Data([0, 6, 0, 9, 1, 2]).write(to: bad)
        await #expect(throws: (any Error).self) { try await Sandbox.call("photon_brushes", ["action": "import", "name": .string(bad.path)]) }
        for a: JSON in [["action": "add"], ["action": "add", "name": "x", "settings": "fluff=3"], ["action": "add", "name": "x", "settings": "size-jitter=300"], ["action": "add", "name": "x", "settings": "size-control=direction"],
                        ["action": "export", "name": "/tmp/x.txt"], ["action": "delete"], ["action": "paint"], ["action": "list", "group": "nope"], ["action": "new-group", "name": "General Brushes"]] {
            await #expect(throws: AgentError.self) { try await Sandbox.call("photon_brushes", a) }
        }
        #expect(BrushLibrary.shared.sheet == before)
    }

    @Test func definingAndPainting() async throws {
        let dir = Sandbox.dir(), f = try await document(dir)
        try BrushLibrary.shared.change { $0 = .standard }
        // a black bar, 40 × 10, becomes a tip; the red beside it is outside the selection
        _ = try await Sandbox.call("photon_doc_paint", ["doc": f, "layer": "Paint", "action": "fill", "data": "rect:20,20,40,10", "color": "#000000"])
        _ = try await Sandbox.call("photon_doc_paint", ["doc": f, "layer": "Paint", "action": "fill", "data": "rect:100,20,40,60", "color": "#000000"])
        var j = try await Sandbox.call("photon_brushes", ["action": "define", "name": "Bar", "doc": f, "selection": "rect:10,10,60,40"])
        #expect(j["added"]?["size"]?.number == 40 && j["added"]?["tip"]?.string == "sampled")
        let tip = try #require(BrushLibrary.shared.sheet.named("Bar").flatMap { BrushTips.image($0.brush.tip.sample!) })
        #expect(tip.width == 40 && tip.height == 10)
        await #expect(throws: AgentError.self) { try await Sandbox.call("photon_brushes", ["action": "define", "name": "None", "doc": f, "selection": "rect:150,90,20,20"]) }

        // one dab of it is that bar
        _ = try await Sandbox.call("photon_doc_add_layer", ["doc": f, "paint": true, "name": "Dab"])
        j = try await Sandbox.call("photon_doc_paint", ["doc": f, "layer": "Dab", "action": "stroke", "data": "60,90", "color": "#ff0000", "brush": "Bar"])
        #expect(j["brush"]?.string?.contains("size=40") == true)
        var at = try pixels(f, layer: "Dab")
        #expect(at(60, 90)[3] > 250 && at(45, 90)[3] > 250 && at(60, 82)[3] == 0 && at(60, 98)[3] == 0 && at(30, 90)[3] == 0)
        // turned, and by the pen's rotation
        _ = try await Sandbox.call("photon_doc_add_layer", ["doc": f, "paint": true, "name": "Turned"])
        _ = try await Sandbox.call("photon_doc_paint", ["doc": f, "layer": "Turned", "action": "stroke", "data": "60,60", "brush": "Bar", "brush_settings": "angle-control=rotation", "rotation": "90"])
        at = try pixels(f, layer: "Turned")
        #expect(at(60, 45)[3] > 200 && at(60, 75)[3] > 200 && at(45, 60)[3] == 0)

        // Stroke Path with it: bars apart from each other
        _ = try await Sandbox.call("photon_doc_add_layer", ["doc": f, "paint": true, "name": "Along"])
        _ = try await Sandbox.call("photon_doc_path", ["doc": f, "action": "add", "name": "Line", "data": "M 30 60 L 150 60"])
        _ = try await Sandbox.call("photon_doc_path", ["doc": f, "action": "stroke", "name": "Line", "layer": "Along", "brush": "Bar", "size": 20, "brush_settings": "spacing=200"])
        at = try pixels(f, layer: "Along")
        #expect(at(30, 60)[3] > 200 && at(70, 60)[3] > 200 && at(50, 60)[3] == 0, "\(at(30, 60)) \(at(50, 60)) \(at(70, 60))")

        // the same seed paints the same stroke
        for n in ["A", "B", "C"] {
            _ = try await Sandbox.call("photon_doc_add_layer", ["doc": f, "paint": true, "name": .string(n)])
            _ = try await Sandbox.call("photon_doc_paint", ["doc": f, "layer": .string(n), "action": "stroke", "data": "20,60,180,60", "brush": "Spatter", "size": 40, "seed": n == "C" ? 8 : 7])
        }
        let a = try pixels(f, layer: "A"), b = try pixels(f, layer: "B"), c = try pixels(f, layer: "C")
        var same = true, other = false
        for y in 0..<120 { for x in 0..<200 { if a(x, y) != b(x, y) { same = false }; if a(x, y) != c(x, y) { other = true } } }
        #expect(same && other)
        // every other tool takes one
        for (tool, args) in [("photon_doc_dodge_burn", ["tool": "burn", "points": "20,60,180,60", "brush": "Chalk"] as [String: JSON]),
                             ("photon_doc_retouch", ["tool": "clone", "points": "60,60,90,60", "source": "120,40", "brush": "Bar"]),
                             ("photon_doc_pixel_brush", ["layer": "A", "tool": "smudge", "points": "20,60,90,60", "brush": "Bar", "size": 30])] {
            _ = try await Sandbox.call(tool, .object(args.merging(["doc": f]) { x, _ in x }))
        }
        for x: JSON in [["brush": "Nope"], ["tilt_x": "10"], ["brush": "Bar", "tilt_x": "1,2,3"], ["brush": "Bar", "action": "erase", "eraser_mode": "block"]] {
            var o: [String: JSON] = ["doc": f, "layer": "Dab", "action": "stroke", "data": "10,10,50,50"]
            for (k, v) in x.object! { o[k] = v }
            await #expect(throws: AgentError.self) { try await Sandbox.call("photon_doc_paint", .object(o)) }
        }
        await #expect(throws: AgentError.self) { try await Sandbox.call("photon_doc_retouch", ["doc": f, "tool": "spot-healing", "points": "60,60", "brush": "Bar"]) }
    }

    @Test func erasers() async throws {
        let dir = Sandbox.dir(), f = try await document(dir)
        _ = try await Sandbox.call("photon_doc_paint", ["doc": f, "layer": "Paint", "action": "fill", "data": "all", "color": "#2060ff"])
        _ = try await Sandbox.call("photon_doc_paint", ["doc": f, "layer": "Paint", "action": "fill", "data": "rect:80,40,40,40", "color": "#ff8020"])
        _ = try await Sandbox.call("photon_doc_background_eraser", ["doc": f, "layer": "Paint", "points": "20,30,180,30", "size": 40, "tolerance": 20])
        var at = try pixels(f, layer: "Paint")
        #expect(at(60, 30)[3] == 0 && at(100, 45)[3] == 255 && at(100, 45)[0] == 255 && at(60, 80)[3] == 255)
        _ = try await Sandbox.call("photon_doc_magic_eraser", ["doc": f, "layer": "Paint", "at": "10,100"])
        at = try pixels(f, layer: "Paint")
        #expect(at(10, 100)[3] == 0 && at(190, 100)[3] == 0 && at(100, 60)[3] == 255)
        // a Background becomes an ordinary layer
        let name = try DocumentPackage(directory: URL(fileURLWithPath: f.string!)).read().layers.first { $0.isBackground }?.name
        if let name {
            let j = try await Sandbox.call("photon_doc_magic_eraser", ["doc": f, "layer": .string(name), "at": "5,5", "selection": "rect:0,0,50,120"])
            #expect(j["note"]?.string?.contains("Layer 0") == true)
            at = try pixels(f, layer: "Layer 0")
            #expect(at(5, 5)[3] == 0 && at(100, 100)[3] == 255)
        } else { Issue.record("the new document has no Background") }
        for a: JSON in [["at": "900,900"], ["at": "5"], ["at": "5,5", "tolerance": 900]] {
            await #expect(throws: AgentError.self) { try await Sandbox.call("photon_doc_magic_eraser", .object(a.object!.merging(["doc": f, "layer": "Paint"]) { x, _ in x })) }
        }
    }

    @Test func gradientFiles() async throws {
        let dir = Sandbox.dir(), f = JSON.string(dir.appendingPathComponent("mine.grd").path)
        try GradientPresetLibrary.shared.add(GradientPreset("Grd Test", GradientFill(), group: "Grd"))
        var j = try await Sandbox.call("photon_doc_library", ["kind": "gradient", "action": "export", "file": f, "group": "Grd"])
        #expect(j["exported"]?.number == 1)
        try GradientPresetLibrary.shared.removeGroup("Grd")
        j = try await Sandbox.call("photon_doc_library", ["kind": "gradient", "action": "import", "file": f])
        #expect(j["imported"]?.number == 1 && GradientPresetLibrary.shared.saved.contains { $0.name == "Grd Test" })
        await #expect(throws: AgentError.self) { try await Sandbox.call("photon_doc_library", ["kind": "style", "action": "export", "file": f]) }
        await #expect(throws: (any Error).self) { try await Sandbox.call("photon_doc_library", ["kind": "gradient", "action": "import", "file": .string(dir.path)]) }
    }
}
