import Foundation
import Testing
@testable import PhotonAgent
@testable import PhotonCore

/// `doc filter` / photon_doc_filter: smart filters from the command line and MCP.
@Suite struct DocFilterToolsTests {
    init() { _ = Sandbox.ready }

    func cli(_ argv: [String]) async throws -> JSON {
        let (tool, args) = try CLI.parse(argv)
        return try await tool.call(args).json
    }

    func layer(_ url: URL) throws -> DocLayer {
        try #require(try DocumentPackage(directory: url).read().allLayers.first { $0.canHaveSmartFilters })
    }

    @Test func addListSetMoveRemoveRoundTrip() async throws {
        let dir = Sandbox.dir(), photo = Sandbox.photo(dir, "p.jpg", w: 96, h: 64)
        let r0 = try await cli(["doc", "new", "--from", photo.path])
        let url = URL(fileURLWithPath: try #require(r0["doc"]?.string))
        let name = try layer(url).name

        var r = try await cli(["doc", "filter", url.path, name, "add", "gaussian", "radius=4"])
        #expect(r["filters"]?.array?.count == 1)
        #expect(r["filters"]?.array?.first?["values"]?["radius"] == "4.0")
        #expect(r["filterMask"]?["enabled"] == true, "Photoshop adds a white filter mask with the first filter")
        _ = try await cli(["doc", "filter", url.path, name, "add", "unsharp-mask", "amount=80", "radius=1.5", "threshold=2"])
        _ = try await cli(["doc", "filter", url.path, name, "add", "add-noise", "amount=10%,distribution=gaussian", "mono=on"])
        var l = try layer(url)
        #expect(l.filters.map(\.kind) == [.gaussianBlur, .unsharpMask, .addNoise])
        #expect(l.filters[1].value("amount") == 80 && l.filters[1].value("radius") == 1.5 && l.filters[1].value("threshold") == 2)
        #expect(l.filters[2].value("distribution") == 1 && l.filters[2].value("mono") == 1)

        // set: values, eye and blending options
        _ = try await cli(["doc", "filter", url.path, name, "set", "1", "radius=6", "opacity=50%", "blend=screen"])
        _ = try await cli(["doc", "filter", url.path, name, "set", "3", "enabled=off"])
        l = try layer(url)
        #expect(l.filters[0].value("radius") == 6 && l.filters[0].opacity == 0.5 && l.filters[0].blend == .screen)
        #expect(!l.filters[2].enabled)

        // move and list
        _ = try await cli(["doc", "filter", url.path, name, "move", "1", "3"])
        r = try await cli(["doc", "filter", url.path, name])
        #expect(r["filters"]?.array?.map { $0["kind"]?.string ?? "" } == ["unsharp-mask", "add-noise", "gaussian-blur"])

        // the filtered render differs from the plain one
        let doc = try DocumentPackage(directory: url).read()
        var plain = doc
        plain.update(l.id) { $0.filters = [] }
        let renderer = DocumentRenderer(package: DocumentPackage(directory: url))
        let a = renderer.cgImage(renderer.render(doc, scale: 1), colorSpace: doc.canvas.colorSpace)
        let b = renderer.cgImage(renderer.render(plain, scale: 1), colorSpace: doc.canvas.colorSpace)
        #expect(a?.dataProvider?.data as Data? != b?.dataProvider?.data as Data?)

        // the filter mask
        r = try await cli(["doc", "filter", url.path, name, "mask", "hide"])
        #expect(r["filterMask"]?["base"] == 0)
        r = try await cli(["doc", "filter", url.path, name, "mask", "disable"])
        #expect(r["filterMask"]?["enabled"] == false)

        // remove, MCP, errors, clear
        r = try await cli(["doc", "filter", url.path, name, "remove", "2"])
        #expect(r["filters"]?.array?.count == 2)
        r = try await Sandbox.call("photon_doc_filter", ["doc": .string(url.path), "layer": .string(name), "action": "add",
                                                          "kind": "motion-blur", "set": ["angle": 30, "distance": 20]])
        #expect(r["filters"]?.array?.last?["values"]?["distance"] == "20")
        await #expect(throws: AgentError.self) { try await cli(["doc", "filter", url.path, name, "add", "no-such-filter"]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "filter", url.path, name, "add", "gaussian", "wobble=3"]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "filter", url.path, name, "remove", "9"]) }
        _ = try await cli(["doc", "filter", url.path, name, "clear"])
        l = try layer(url)
        #expect(l.filters.isEmpty && l.filterMask == nil)
    }

    @Test func customDisplaceShearAndExtrude() async throws {
        let dir = Sandbox.dir(), photo = Sandbox.photo(dir, "p.jpg", w: 96, h: 64), map = Sandbox.photo(dir, "my map.jpg", w: 32, h: 20)
        let url = URL(fileURLWithPath: try #require(try await cli(["doc", "new", "--from", photo.path])["doc"]?.string))
        let name = try layer(url).name, acf = dir.appendingPathComponent("my sharpen.acf")
        var r = try await cli(["doc", "filter", url.path, name, "add", "custom", "matrix=0:-1:0/-1:6:-1/0:-1:0", "scale=2", "save=\(acf.path)"])
        #expect(r["filters"]?.array?.last?["values"]?["matrix"] == "0:0:0:0:0/0:0:-1:0:0/0:-1:6:-1:0/0:0:-1:0:0/0:0:0:0:0")
        r = try await cli(["doc", "filter", url.path, name, "add", "custom", "load=\(acf.path)"])
        #expect(try layer(url).filters[1].weights == layer(url).filters[0].weights && layer(url).filters[1].value("scale") == 2)

        r = try await cli(["doc", "filter", url.path, name, "add", "displace", "map=\(map.path)", "horizontal=40", "fit=tile"])
        #expect(r["filters"]?.array?.last?["values"]?["map"] == "my map.jpg")
        let m = try #require(try layer(url).filters.last?.displaceMap)
        #expect(m.width == 32 && m.height == 20 && FileManager.default.fileExists(atPath: DocumentPackage(directory: url).assetURL(m.assetID).path))
        r = try await Sandbox.call("photon_doc_filter", ["doc": .string(url.path), "layer": .string(name), "action": "set", "kind": "3",
                                                          "set": ["map": .string(photo.path), "vertical": 25]])
        #expect(r["filters"]?.array?.last?["values"]?["map"] == "p.jpg" && r["filters"]?.array?.last?["values"]?["horizontal"] == "40")
        await #expect(throws: AgentError.self) { try await cli(["doc", "filter", url.path, name, "set", "3", "map=/nowhere/x.psd"]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "filter", url.path, name, "set", "1", "load=\(photo.path)"]) }

        r = try await cli(["doc", "filter", url.path, name, "add", "shear", "points=0:0/50:20/100:0", "undefined=repeat"])
        #expect(r["filters"]?.array?.last?["values"]?["points"] == "0:0/50:20/100:0")
        r = try await cli(["doc", "filter", url.path, name, "add", "extrude", "type=pyramids", "mode=level", "blend=screen"])
        #expect(try layer(url).filters.last?.value("mode") == 1 && layer(url).filters.last?.blend == .screen)
        // Diffuse's own Mode, not the blend mode
        r = try await cli(["doc", "filter", url.path, name, "add", "diffuse", "mode=anisotropic"])
        #expect(try layer(url).filters.last?.value("mode") == 3 && layer(url).filters.last?.blend == .normal)
        // `mode` still is the blend mode for a filter without one of its own
        _ = try await cli(["doc", "filter", url.path, name, "add", "gaussian", "mode=screen"])
        #expect(try layer(url).filters.last?.blend == .screen)
    }

    @Test func fillAndAdjustmentLayersRefuseFilters() async throws {
        let url = Sandbox.dir().appendingPathComponent("f.photon")
        _ = try await cli(["doc", "new", url.path, "--width", "40", "--height", "40", "--replace"])
        _ = try await cli(["doc", "add-layer", url.path, "--fill", "#3366cc", "--name", "Box"])
        await #expect(throws: AgentError.self) { try await cli(["doc", "filter", url.path, "Box", "add", "gaussian"]) }
        _ = try await cli(["doc", "add-layer", url.path, "--paint", "--name", "Paint"])
        let r = try await cli(["doc", "filter", url.path, "Paint", "add", "find-edges"])
        #expect(r["filters"]?.array?.count == 1)
    }

    @Test func lensCorrection() async throws {
        let dir = Sandbox.dir(), photo = Sandbox.photo(dir, "lens.jpg", w: 96, h: 64)
        let url = URL(fileURLWithPath: try #require(try await cli(["doc", "new", "--from", photo.path])["doc"]?.string))
        let name = try layer(url).name
        let r = try await cli(["doc", "filter", url.path, name, "add", "lens-correction", "distortion=12 vertical=-25", "scale=105,edge=black"])
        let v = try #require(r["filters"]?.array?.first?["values"])
        #expect(r["filters"]?.array?.first?["kind"] == "lens-correction")
        #expect(v["distortion"] == "12.00" && v["vertical"] == "-25" && v["scale"] == "105" && v["edge"] == "Black Color")
        let f = try layer(url).filters[0]
        #expect(f.kind == .lensCorrection && f.value("edge") == 2)
        await #expect(throws: (any Error).self) { try await cli(["doc", "filter", url.path, name, "set", "1", "edge=purple"]) }
    }

    @Test func adaptiveWideAngle() async throws {
        let dir = Sandbox.dir(), photo = Sandbox.photo(dir, "wide.jpg", w: 96, h: 64)
        let url = URL(fileURLWithPath: try #require(try await cli(["doc", "new", "--from", photo.path])["doc"]?.string))
        let name = try layer(url).name
        let r = try await cli(["doc", "filter", url.path, name, "add", "adaptive-wide-angle", "correction=fisheye", "focal=15", "line=10:10:90:12:horizontal", "line=12:15:11:85:vertical", "polygon=30:30:60:30:60:60:30:60"])
        let f = try #require(r["filters"]?.array?.first)
        #expect(f["kind"] == "adaptive-wide-angle" && f["values"]?["correction"] == "Fisheye")
        let c = try #require(f["constraints"]?.array)
        #expect(c.count == 3 && c[0]["orientation"] == "horizontal" && c[1]["orientation"] == "vertical" && c[2]["corners"] == 4)
        #expect(c.allSatisfy { $0["used"] == true } && (c[0]["straightWithin"]?.number ?? 9) < 0.1, "\(c)")
        #expect(try layer(url).filters[0].wideAngle?.lines.count == 2)
        _ = try await cli(["doc", "filter", url.path, name, "set", "1", "removeline=1", "scale=120"])
        let now = try layer(url).filters[0]
        #expect(now.wideAngle?.lines.map(\.orientation) == [.vertical] && now.value("scale") == 120 && now.wideAngle?.polygons.count == 1)
        // what the picture can't be: a panorama, or a photo with a lens profile
        await #expect(throws: AgentError.self) { try await cli(["doc", "filter", url.path, name, "set", "1", "correction=full-spherical"]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "filter", url.path, name, "set", "1", "correction=auto"]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "filter", url.path, name, "set", "1", "line=10:10"]) }
    }
}
