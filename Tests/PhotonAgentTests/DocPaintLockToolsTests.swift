import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonAgent
@testable import PhotonCore

/// doc paint and the layer locks (Lock Transparent Pixels, Lock Image Pixels, Lock All), the
/// Eraser's modes, gradients and pen pressure, through the command line.
@Suite struct DocPaintLockToolsTests {
    init() { _ = Sandbox.ready }

    func cli(_ argv: [String]) async throws -> JSON {
        let (tool, args) = try CLI.parse(argv)
        return try await tool.call(args).json
    }

    func newDoc(_ name: String) async throws -> URL {
        let url = Sandbox.dir().appendingPathComponent("\(name).photon")
        _ = try await cli(["doc", "new", url.path, "--width", "400", "--height", "300", "--background", "white"])
        _ = try await cli(["doc", "add-layer", url.path, "--paint", "--name", "P"])
        return url
    }

    func read(_ url: URL) throws -> PhotonDocument { try DocumentPackage(directory: url).read() }
    func paint(_ url: URL) throws -> PaintContent {
        guard let l = try read(url).allLayers.first(where: { $0.name == "P" }), case .paint(let p) = l.content else { throw AgentError.badArgument("no P") }
        return p
    }

    /// Layer "P" alone: (r, g, b, a) 8-bit at canvas px (x, y), top-left origin.
    func pixels(_ url: URL) throws -> (Int, Int) -> [Int] {
        let doc = try read(url)
        let id = try #require(doc.allLayers.first { $0.name == "P" }?.id)
        let img = DocumentRenderer(package: DocumentPackage(directory: url)).render(doc, layers: [id], scale: 1)
        return { x, y in
            var px = [UInt8](repeating: 0, count: 4)
            CIContextHolder.ctx.render(img, toBitmap: &px, rowBytes: 4, bounds: CGRect(x: x, y: 299 - y, width: 1, height: 1), format: .RGBA8,
                                       colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
            return px.map(Int.init)
        }
    }

    @Test func transparencyLockIsHonouredByEveryKindOfPaint() async throws {
        let url = try await newDoc("lock")
        // a red band across the middle, then the lock
        _ = try await cli(["doc", "paint", url.path, "P", "stroke", "0,150,400,150", "--color", "#ff0000", "--size", "60"])
        _ = try await cli(["doc", "set", url.path, "P", "locks.transparency=true"])
        _ = try await cli(["doc", "paint", url.path, "P", "gradient", "0,0,400,0", "--color", "#00ff00", "--background", "#00ff00"])
        let r = try await cli(["doc", "paint", url.path, "P", "stroke", "200,0,200,300", "--color", "#0000ff", "--size", "20"])
        #expect(r["transparencyLocked"] == true && r["preserveTransparency"] == true)
        let e = try await cli(["doc", "paint", url.path, "P", "erase", "100,0,100,300", "--size", "20", "--background", "#ffff00"])
        #expect(e["notes"]?.array?.first?.string?.contains("background colour") == true)
        _ = try await cli(["doc", "paint", url.path, "P", "fill", "rect:350,0,400,300", "--color", "#ff00ff"])
        let px = try pixels(url)
        #expect(px(200, 150)[2] > 240 && px(200, 150)[0] < 15 && px(200, 150)[3] == 255, "brush over the band: \(px(200, 150))")
        #expect(px(200, 40)[3] == 0, "nothing where the layer was empty: \(px(200, 40))")
        #expect(px(100, 150) == [255, 255, 0, 255], "the eraser paints the background colour: \(px(100, 150))")
        #expect(px(100, 40)[3] == 0)
        #expect(px(300, 150)[1] > 240 && px(300, 150)[0] < 15 && px(300, 40)[3] == 0, "gradient: \(px(300, 150)) \(px(300, 40))")
        #expect(px(370, 150) == [255, 0, 255, 255] && px(370, 40)[3] == 0, "fill: \(px(370, 150))")
        // the items say so
        let p = try paint(url)
        #expect(p.strokes.dropFirst().allSatisfy { $0.preserveAlpha == true && !$0.erase })
        #expect(p.fills.allSatisfy { $0.preserveAlpha == true })
        // Behind can't paint under the lock
        await #expect(throws: AgentError.self) { try await cli(["doc", "paint", url.path, "P", "stroke", "0,0,10,10", "--mode", "behind"]) }
    }

    @Test func fillPreserveTransparencyWithoutTheLock() async throws {
        let url = try await newDoc("preserve")
        _ = try await cli(["doc", "paint", url.path, "P", "stroke", "0,150,400,150", "--color", "#ff0000", "--size", "60"])
        let r = try await cli(["doc", "paint", url.path, "P", "fill", "all", "--color", "#0000ff", "--preserve-transparency"])
        #expect(r["preserveTransparency"] == true && r["transparencyLocked"] == nil)
        let px = try pixels(url)
        #expect(px(200, 150) == [0, 0, 255, 255] && px(200, 40)[3] == 0)
    }

    @Test func pixelAndAllLocksRefuse() async throws {
        let url = try await newDoc("refuse")
        _ = try await cli(["doc", "set", url.path, "P", "locks.pixels=true"])
        await #expect(throws: AgentError.self) { try await cli(["doc", "paint", url.path, "P", "stroke", "0,0,10,10"]) }
        _ = try await cli(["doc", "set", url.path, "P", "locks.pixels=false", "locks.all=true"])
        await #expect(throws: AgentError.self) { try await cli(["doc", "paint", url.path, "P", "fill", "all"]) }
        _ = try await cli(["doc", "set", url.path, "P", "locks.all=false"])
        _ = try await cli(["doc", "paint", url.path, "P", "fill", "all"])
        #expect(try paint(url).fills.count == 1)
    }

    @Test func eraserModes() async throws {
        let url = try await newDoc("eraser")
        _ = try await cli(["doc", "paint", url.path, "P", "fill", "all", "--color", "#000000"])
        let b = try await cli(["doc", "paint", url.path, "P", "erase", "200,150", "--eraser-mode", "block", "--size", "20", "--opacity", "30"])
        #expect(b["eraserMode"] == "block")
        _ = try await cli(["doc", "paint", url.path, "P", "stroke", "100,150", "--erase", "--eraser-mode", "pencil", "--size", "20", "--hardness", "10"])
        let p = try paint(url)
        let block = p.strokes[0], pencil = p.strokes[1]
        #expect(block.erase && block.square == true && block.stroke.opacity == 1 && block.stroke.flow == 1)
        #expect(pencil.erase && pencil.aliased && pencil.square == nil && pencil.stroke.hardness == 1)
        let px = try pixels(url)
        #expect(px(200, 150)[3] == 0 && px(192, 142)[3] == 0 && px(207, 157)[3] == 0, "the square's corners: \(px(192, 142)) \(px(207, 157))")
        #expect(px(213, 150)[3] == 255)
        #expect(px(100, 150)[3] == 0 && px(91, 141)[3] == 255, "the pencil's round dab leaves the corner: \(px(91, 141))")
        await #expect(throws: AgentError.self) { try await cli(["doc", "paint", url.path, "P", "erase", "1,1", "--eraser-mode", "square"]) }
    }

    @Test func penPressure() async throws {
        let url = try await newDoc("pressure")
        let r = try await cli(["doc", "paint", url.path, "P", "stroke", "40,150,360,150", "--size", "40", "--pressure", "0.25,0.25",
                               "--pressure-controls", "opacity"])
        #expect(r["pressure"]?["controls"] == ["opacity"])
        var s = try paint(url).strokes[0]
        #expect(s.pressures == [0.25, 0.25] && s.pressureControls == .opacity)
        let px = try pixels(url)
        #expect(abs(px(200, 150)[3] - 64) <= 4 && abs(px(200, 135)[3] - 64) <= 4, "a quarter opacity, full width: \(px(200, 150)) \(px(200, 135))")
        // a ramp over three points, on size (the default)
        _ = try await cli(["doc", "paint", url.path, "P", "stroke", "40,50,200,50,360,50", "--pressure", "0.2,1"])
        s = try paint(url).strokes[1]
        #expect(zip(s.pressures ?? [], [0.2, 0.6, 1]).allSatisfy { abs($0 - $1) < 1e-9 } && s.pressureControls == .size)
        await #expect(throws: AgentError.self) { try await cli(["doc", "paint", url.path, "P", "stroke", "1,1,2,2,3,3", "--pressure", "1,1,1,1"]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "paint", url.path, "P", "stroke", "1,1,2,2", "--pressure-controls", "angle"]) }
    }

    @Test func toolDescribesTheNewOptions() throws {
        let t = try #require(Tools.named("photon_doc_paint"))
        #expect(t.summary.contains("Lock Transparent Pixels") && t.summary.contains("eraser_mode") && t.summary.contains("pressure"))
        #expect(t.properties["eraser_mode"] != nil && t.properties["pressure_controls"] != nil && t.properties["preserve_transparency"] != nil)
    }
}
