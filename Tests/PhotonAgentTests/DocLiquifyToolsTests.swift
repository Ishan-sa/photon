import CoreGraphics
import Foundation
import Testing
@testable import PhotonAgent
@testable import PhotonCore

/// `doc liquify` / photon_doc_liquify: Liquify from the command line and MCP.
@Suite struct DocLiquifyToolsTests {
    init() { _ = Sandbox.ready }

    func cli(_ argv: [String]) async throws -> JSON {
        let (tool, args) = try CLI.parse(argv)
        return try await tool.call(args).json
    }

    func layer(_ url: URL) throws -> DocLayer {
        try #require(try DocumentPackage(directory: url).read().allLayers.first { $0.canHaveSmartFilters })
    }

    @Test func brushToolsBuildOneLiquifyFilter() async throws {
        let dir = Sandbox.dir(), photo = Sandbox.photo(dir, "p.jpg", w: 120, h: 80)
        let r0 = try await cli(["doc", "new", "--from", photo.path])
        let url = URL(fileURLWithPath: try #require(r0["doc"]?.string))
        let name = try layer(url).name

        var r = try await cli(["doc", "liquify", url.path, name])
        #expect(r["liquify"] == .null)
        r = try await cli(["doc", "liquify", url.path, name, "forward-warp", "40,40,60,40", "size=40"])
        #expect(r["liquify"]?["n"] == 1)
        var l = try layer(url)
        #expect(l.filters.map(\.kind) == [.liquify] && l.filterMask != nil)
        let m = try #require(l.filters[0].liquify)
        #expect(m.maxOffset > 5 && m.source(of: CGPoint(x: 55, y: 40)).x < 52)

        // more work goes into the same filter
        _ = try await cli(["doc", "liquify", url.path, name, "twirl", "80,40", "size=30", "ticks=5", "alt=on"])
        _ = try await cli(["doc", "liquify", url.path, name, "freeze", "10,10", "size=20"])
        l = try layer(url)
        #expect(l.filters.count == 1 && l.filters[0].liquify?.hasFreeze == true)
        // reconstruct by amount, then restore
        let before = try #require(l.filters[0].liquify?.maxOffset)
        _ = try await cli(["doc", "liquify", url.path, name, "reconstruct", "amount=50"])
        #expect(abs((try layer(url).filters[0].liquify?.maxOffset ?? 0) - before / 2) < 0.5)
        _ = try await cli(["doc", "liquify", url.path, name, "restore"])
        #expect(try layer(url).filters[0].liquify?.isIdentity == true)
        // new adds a second Liquify on top
        _ = try await cli(["doc", "liquify", url.path, name, "new"])
        #expect(try layer(url).filters.map(\.kind) == [.liquify, .liquify])

        await #expect(throws: (any Error).self) { _ = try await cli(["doc", "liquify", url.path, name, "wobble", "1,1"]) }
        await #expect(throws: (any Error).self) { _ = try await cli(["doc", "liquify", url.path, name, "forward-warp", "1,1"]) }
    }

    /// A synthetic face on the layer's Liquify filter (Vision finds no face in a generated photo).
    func addFace(_ url: URL) throws {
        let pkg = DocumentPackage(directory: url)
        var d = try pkg.read()
        let l = try #require(d.allLayers.first { $0.canHaveSmartFilters })
        let rect = LiquifyRender.meshRect(of: l, in: d)
        var m = LiquifyMesh(width: rect.width, height: rect.height)
        func ring(_ x: Double, _ y: Double, _ rx: Double, _ ry: Double) -> [CGPoint] {
            (0..<8).map { CGPoint(x: x + rx * cos(Double($0) * .pi / 4), y: y + ry * sin(Double($0) * .pi / 4)) }
        }
        m.faces = [LiquifyFace(landmarks: LiquifyFaceLandmarks(box: CGRect(x: 30, y: 10, width: 60, height: 70),
                                                               leftEye: ring(48, 32, 7, 3), rightEye: ring(72, 32, 7, 3),
                                                               nose: ring(60, 45, 5, 6), outerLips: ring(60, 60, 10, 4)))]
        var f = SmartFilter(.liquify)
        f.liquify = m
        d.update(l.id) { $0.filters = [f] }
        try pkg.write(d)
    }

    @Test func faceAwareSlidersOnTheCommandLine() async throws {
        let dir = Sandbox.dir(), photo = Sandbox.photo(dir, "f.jpg", w: 120, h: 80)
        let r0 = try await cli(["doc", "new", "--from", photo.path])
        let url = URL(fileURLWithPath: try #require(r0["doc"]?.string))
        let name = try layer(url).name
        // a generated photo has no face: said plainly
        await #expect(throws: (any Error).self) { _ = try await cli(["doc", "liquify", url.path, name, "face", "smile=40"]) }

        try addFace(url)
        var r = try await cli(["doc", "liquify", url.path, name, "face", "face=1", "eye-size=30", "smile=40"])
        #expect(r["liquify"]?["faces"]?.array?.first?["sliders"]?["eye-size"] == 30)
        var f = try #require(try layer(url).filters[0].liquify?.faces.first)
        #expect(f.settings.value(.eyeSize, eye: .left) == 30 && f.settings.value(.eyeSize, eye: .right) == 30 && f.settings.value(.smile) == 40)
        #expect(try layer(url).filters[0].liquify?.isIdentity == false, "the sliders distort the mesh")
        // one eye: unlinks that slider
        r = try await cli(["doc", "liquify", url.path, name, "face", "eye-size-left=-20", "chin-height=500"])
        f = try #require(try layer(url).filters[0].liquify?.faces.first)
        #expect(f.settings.value(.eyeSize, eye: .left) == -20 && f.settings.value(.eyeSize, eye: .right) == 30 && !f.settings.isLinked(.eyeSize))
        #expect(f.settings.value(.chinHeight) == 100, "clamped to 100")
        #expect(r["liquify"]?["faces"]?.array?.first?["sliders"]?["eye-size-right"] == 30)
        // errors: another face, a slider that doesn't exist, -left on a single slider
        await #expect(throws: (any Error).self) { _ = try await cli(["doc", "liquify", url.path, name, "face", "face=2", "smile=10"]) }
        await #expect(throws: (any Error).self) { _ = try await cli(["doc", "liquify", url.path, name, "face", "ear-size=10"]) }
        await #expect(throws: (any Error).self) { _ = try await cli(["doc", "liquify", url.path, name, "face", "smile-left=10"]) }
        // Reset
        _ = try await cli(["doc", "liquify", url.path, name, "face", "reset=on"])
        #expect(try layer(url).filters[0].liquify?.faces.first?.settings.isNeutral == true)
    }

    @Test func meshSaveLoadAndMaskSources() async throws {
        let dir = Sandbox.dir(), photo = Sandbox.photo(dir, "m.jpg", w: 120, h: 80)
        let r0 = try await cli(["doc", "new", "--from", photo.path])
        let url = URL(fileURLWithPath: try #require(r0["doc"]?.string))
        let name = try layer(url).name
        _ = try await cli(["doc", "liquify", url.path, name, "forward-warp", "40,40,60,40", "size=40"])
        let mesh = try #require(try layer(url).filters[0].liquify)
        let file = dir.appendingPathComponent("warp.photonmesh")
        let r = try await cli(["doc", "liquify", url.path, name, "save-mesh", file.path])
        #expect(r["saved"]?.string == file.path && FileManager.default.fileExists(atPath: file.path))
        _ = try await cli(["doc", "liquify", url.path, name, "restore"])
        #expect(try layer(url).filters[0].liquify?.isIdentity == true)
        _ = try await cli(["doc", "liquify", url.path, name, "load-mesh", file.path])
        let back = try #require(try layer(url).filters[0].liquify)
        #expect(abs(back.maxOffset - mesh.maxOffset) < 0.1)
        let junk = dir.appendingPathComponent("junk.photonmesh")
        try Data("{}".utf8).write(to: junk)
        await #expect(throws: (any Error).self) { _ = try await cli(["doc", "liquify", url.path, name, "load-mesh", junk.path]) }

        // Mask Options: a selection rectangle freezes its nodes; Subtract thaws them again
        _ = try await cli(["doc", "liquify", url.path, name, "mask-from", "selection", "--rect", "0,0,60,80"])
        var m = try #require(try layer(url).filters[0].liquify)
        #expect(m.frozen(at: CGPoint(x: 10, y: 40)) > 0.9 && m.frozen(at: CGPoint(x: 110, y: 40)) < 0.1)
        _ = try await cli(["doc", "liquify", url.path, name, "mask-from", "selection", "--rect", "0,0,30,80", "mode=subtract"])
        m = try #require(try layer(url).filters[0].liquify)
        #expect(m.frozen(at: CGPoint(x: 10, y: 40)) < 0.1 && m.frozen(at: CGPoint(x: 50, y: 40)) > 0.9)
        // Transparency: an opaque photo freezes everything; Invert Selection inverts it all
        _ = try await cli(["doc", "liquify", url.path, name, "mask-from", "transparency"])
        #expect(try layer(url).filters[0].liquify?.freeze.allSatisfy { $0 > 250 } == true)
        _ = try await cli(["doc", "liquify", url.path, name, "mask-from", "transparency", "mode=invert"])
        #expect(try layer(url).filters[0].liquify?.hasFreeze == false)
        // no layer mask, no selection: said plainly
        await #expect(throws: (any Error).self) { _ = try await cli(["doc", "liquify", url.path, name, "mask-from", "layer-mask"]) }
        await #expect(throws: (any Error).self) { _ = try await cli(["doc", "liquify", url.path, name, "mask-from", "selection"]) }
        await #expect(throws: (any Error).self) { _ = try await cli(["doc", "liquify", url.path, name, "mask-from", "transparency", "mode=xor"]) }
    }
}
