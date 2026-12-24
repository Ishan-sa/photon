import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonAgent
@testable import PhotonCore

/// Phase 3 agent tools: text and shape layers, doc set text.* / shape.*, doc paint and
/// doc transform (Skew / Distort / Perspective), through the command line.
@Suite struct DocPhase3ToolsTests {
    init() { _ = Sandbox.ready }

    func cli(_ argv: [String]) async throws -> JSON {
        let (tool, args) = try CLI.parse(argv)
        return try await tool.call(args).json
    }

    func newDoc(_ name: String, _ w: Int = 400, _ h: Int = 300) async throws -> URL {
        let url = Sandbox.dir().appendingPathComponent("\(name).photon")
        _ = try await cli(["doc", "new", url.path, "--width", "\(w)", "--height", "\(h)", "--background", "white"])
        return url
    }

    func read(_ url: URL) throws -> PhotonDocument { try DocumentPackage(directory: url).read() }
    func layer(_ url: URL, _ name: String) throws -> DocLayer { try #require(try read(url).allLayers.first { $0.name == name }) }
    func close(_ a: CGPoint, _ b: CGPoint, _ tol: CGFloat = 1e-6) -> Bool { abs(a.x - b.x) < tol && abs(a.y - b.y) < tol }

    @Test func textLayersRoundTrip() async throws {
        let url = try await newDoc("text")
        _ = try await cli(["doc", "add-layer", url.path, "--text", "Hello", "--font", "Georgia", "--size", "12", "--color", "#ff0000", "--at", "20,30"])
        var l = try layer(url, "Hello")
        guard case .text(let t) = l.content else { Issue.record("not text"); return }
        #expect(t.runs.first?.font == "Georgia" && t.runs.first?.size == 12 && t.runs.first?.color == RGB(1, 0, 0))
        // --at is the top-left corner of the text's bounds
        let b = try #require(read(url).bounds(of: l))
        #expect(abs(b.minX - 20) < 1e-6 && abs(b.minY - 30) < 1e-6)

        // set: content (the layer is renamed after it), size, colour; left text keeps its left edge
        _ = try await cli(["doc", "set", url.path, "Hello", "text.content=Hello world", "text.size=20", "text.color=#00ff00", "text.align=left"])
        l = try layer(url, "Hello world")
        guard case .text(let u) = l.content else { Issue.record("not text"); return }
        #expect(u.plainText == "Hello world" && u.runs[0].size == 20 && u.runs[0].color == RGB(0, 1, 0))
        let b2 = try #require(read(url).bounds(of: l))
        #expect(abs(b2.minX - 20) < 1e-6 && abs(b2.minY - 30) < 1e-6 && b2.width > b.width)

        // paragraph text in a box, and info shows the style
        let r = try await cli(["doc", "add-layer", url.path, "--text", "A paragraph", "--box", "10,10,200,80", "--align", "center", "--name", "Para"])
        #expect(r["layer"]?["textStyle"]?["align"] == "center")
        guard case .text(let p) = try layer(url, "Para").content else { Issue.record("not text"); return }
        #expect(p.boxWidth == 200 && p.boxHeight == 80 && p.transform.x == 110 && p.transform.y == 50)

        await #expect(throws: AgentError.self) { try await cli(["doc", "add-layer", url.path, "--text", "x", "--font", "NoSuchFont-Zzz"]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "add-layer", url.path, "--fill", "#fff", "--font", "Georgia"]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "set", url.path, "Para", "shape.fill=#fff"]) }
    }

    @Test func paragraphSettingsPerParagraph() async throws {
        let url = try await newDoc("paragraphs", 600, 400)
        // one alignment per paragraph on add-layer; a return starts a paragraph
        let r = try await cli(["doc", "add-layer", url.path, "--text", "Title\nBody text\nSigned", "--box", "20,20,400,300",
                               "--align", "center,justify", "--name", "Card"])
        #expect(r["layer"]?["textStyle"]?["align"] == "mixed")
        guard case .text(let t) = try layer(url, "Card").content else { Issue.record("not text"); return }
        #expect(t.paragraphStyles.map(\.alignment) == [.center, .justify, .justify])

        // text.paragraph.<n>.<key> changes one paragraph; text.<key> all of them
        _ = try await cli(["doc", "set", url.path, "Card", "text.paragraph.3.align=right", "text.paragraph.2.indentLeft=12",
                           "text.paragraph.2.spaceBefore=6", "text.paragraph.1.hyphenate=true", "text.spaceAfter=4"])
        guard case .text(let u) = try layer(url, "Card").content else { Issue.record("not text"); return }
        let ps = u.paragraphStyles
        #expect(ps.map(\.alignment) == [.center, .justify, .right])
        #expect(ps[1].indentLeft == 12 && ps[1].spaceBefore == 6 && ps[0].indentLeft == 0 && ps[0].hyphenate && !ps[1].hyphenate)
        #expect(ps.allSatisfy { $0.spaceAfter == 4 })

        // doc info lists each paragraph's settings
        let info = try await cli(["doc", "info", url.path, "Card"])
        let paras = try #require(info["layer"]?["textStyle"]?["paragraphs"]?.array)
        #expect(paras.count == 3)
        #expect(paras[0]["text"] == "Title" && paras[0]["align"] == "center" && paras[0]["hyphenate"] == true)
        #expect(paras[1]["indentLeft"] == 12 && paras[1]["spaceBefore"] == 6 && paras[2]["align"] == "right")

        // text.align sets every paragraph again
        _ = try await cli(["doc", "set", url.path, "Card", "text.align=justifyAll"])
        guard case .text(let v) = try layer(url, "Card").content else { Issue.record("not text"); return }
        #expect(v.paragraphStyles.allSatisfy { $0.alignment == .justifyAll } && v.paragraphStyles[1].indentLeft == 12)

        // new text gets the paragraph count; out-of-range paragraphs and bad keys are refused
        _ = try await cli(["doc", "set", url.path, "Card", "text.content=One\nTwo"])
        guard case .text(let w) = try layer(url, "Card").content else { Issue.record("not text"); return }
        #expect(w.paragraphStyles.count == 2)
        await #expect(throws: AgentError.self) { try await cli(["doc", "set", url.path, "Card", "text.paragraph.3.align=left"]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "set", url.path, "Card", "text.paragraph.0.align=left"]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "set", url.path, "Card", "text.paragraph.1.bogus=1"]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "set", url.path, "Card", "text.align=sideways"]) }

        // point text: the anchor stays put when a paragraph's alignment changes
        _ = try await cli(["doc", "add-layer", url.path, "--text", "Left\nLonger line", "--at", "100,200", "--name", "Point"])
        let d0 = try read(url)
        let p0 = try #require(d0.allLayers.first { $0.name == "Point" })
        let b0 = try #require(d0.bounds(of: p0))
        _ = try await cli(["doc", "set", url.path, "Point", "text.paragraph.1.align=right"])
        let d1 = try read(url)
        let p1 = try #require(d1.allLayers.first { $0.name == "Point" })
        guard case .text(let pt) = p1.content else { Issue.record("not text"); return }
        #expect(pt.paragraphStyles.map(\.alignment) == [.right, .left])
        let b1 = try #require(d1.bounds(of: p1))
        // the left paragraph still starts at x = 100 (the anchor); the right one ends there
        #expect(abs(b0.minX - 100) < 1e-6 && abs(b1.maxX - b0.maxX) < 0.5 && b1.minX < 90, "\(b0) → \(b1)")
        #expect(abs(b1.minY - b0.minY) < 1e-6)
    }

    @Test func shapeLayersRoundTrip() async throws {
        let url = try await newDoc("shapes")
        _ = try await cli(["doc", "add-layer", url.path, "--shape", "rect:10,20,100,50", "--fill", "#0000ff", "--stroke", "#ffffff,4,outside", "--radius", "8"])
        let rect = try layer(url, "Rectangle")
        guard case .shape(let s) = rect.content else { Issue.record("not a shape"); return }
        #expect(s.live == .rectangle(width: 100, height: 50, radii: [8, 8, 8, 8]))
        #expect(s.fill == FillContent(.solid(RGB(0, 0, 1))) && s.stroke?.width == 4 && s.stroke?.alignment == .outside)
        #expect(try read(url).bounds(of: rect) == CGRect(x: 10, y: 20, width: 100, height: 50))

        _ = try await cli(["doc", "add-layer", url.path, "--shape", "ellipse:200,100,80,60", "--fill", "none", "--stroke", "#000000,2"])
        guard case .shape(let e) = try layer(url, "Ellipse").content else { Issue.record("not a shape"); return }
        #expect(e.fill == nil && e.live == .ellipse(width: 80, height: 60))

        _ = try await cli(["doc", "add-layer", url.path, "--shape", "polygon:0,0,100,100", "--sides", "6"])
        guard case .shape(let g) = try layer(url, "Polygon").content else { Issue.record("not a shape"); return }
        #expect(g.path.subpaths.first?.nodes.count == 6)

        _ = try await cli(["doc", "add-layer", url.path, "--shape", "line:0,0,100,100", "--weight", "4"])
        let line = try layer(url, "Line")
        #expect(abs((line.content.transform?.rotation ?? 0) - 45) < 1e-9)
        // it runs from (0, 0) to (100, 100): its centre line's ends are there
        let lc = try #require(read(url).corners(of: line))
        #expect(close(CGPoint(x: (lc[0].x + lc[3].x) / 2, y: (lc[0].y + lc[3].y) / 2), .zero, 1e-6))
        #expect(close(CGPoint(x: (lc[1].x + lc[2].x) / 2, y: (lc[1].y + lc[2].y) / 2), CGPoint(x: 100, y: 100), 1e-6))

        // set: fill, stroke, radius
        _ = try await cli(["doc", "set", url.path, "Rectangle", "shape.fill=none", "shape.stroke=#ff0000,3,center", "shape.radius=0"])
        guard case .shape(let s2) = try layer(url, "Rectangle").content else { Issue.record("not a shape"); return }
        #expect(s2.fill == nil && s2.stroke?.color == RGB(1, 0, 0) && s2.live == .rectangle(width: 100, height: 50, radii: [0, 0, 0, 0]))
        await #expect(throws: AgentError.self) { try await cli(["doc", "set", url.path, "Rectangle", "shape.stroke=none"]) }   // nothing left to see
        await #expect(throws: AgentError.self) { try await cli(["doc", "add-layer", url.path, "--shape", "star:0,0,10,10"]) }
    }

    @Test func paintStrokesAndFills() async throws {
        let url = try await newDoc("paint")
        _ = try await cli(["doc", "add-layer", url.path, "--paint", "--name", "P"])
        _ = try await cli(["doc", "paint", url.path, "P", "stroke", "40,150,360,150", "--color", "#ff0000", "--size", "20", "--hardness", "50"])
        _ = try await cli(["doc", "paint", url.path, "P", "fill", "selection:rect:0,0,200,100", "--color", "#00ff00"])
        guard case .paint(let p) = try layer(url, "P").content else { Issue.record("not paint"); return }
        #expect(p.strokes.count == 1 && p.fills.count == 1)
        _ = try await cli(["doc", "add-layer", url.path, "--paint", "--name", "Q"])
        _ = try await cli(["doc", "paint", url.path, "Q", "fill", "linear:0,0,1,0", "&rect:0,0,200,100", "--color", "#00ff00"])
        if case .paint(let q) = try layer(url, "Q").content { #expect(q.fills.first?.area.items.map(\.join) == [.add, .intersect]) } else { Issue.record("not paint") }
        let s = p.strokes[0].stroke
        // canvas px → the layer's own normalised space (here the canvas)
        #expect(abs(s.points[0].x - 0.1) < 1e-9 && abs(s.points[0].y - 0.5) < 1e-9 && abs(s.size - 0.05) < 1e-9 && s.hardness == 0.5)
        #expect(p.strokes[0].color == RGB(1, 0, 0) && p.fills[0].color == RGB(0, 1, 0))
        // the render shows both
        let pkg = DocumentPackage(directory: url)
        let img = DocumentRenderer(package: pkg).render(try read(url), scale: 1)
        let ctx = CIContextHolder.ctx
        var px = [UInt8](repeating: 0, count: 4)
        func at(_ x: Int, _ y: Int) -> [UInt8] {
            ctx.render(img, toBitmap: &px, rowBytes: 4, bounds: CGRect(x: x, y: 299 - y, width: 1, height: 1), format: .RGBA8,
                       colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
            return px
        }
        #expect(at(300, 150)[0] > 240 && at(300, 150)[1] < 20)      // the red stroke
        #expect(at(50, 50)[1] > 240 && at(50, 50)[0] < 20)          // the green fill
        #expect(at(300, 50) == [255, 255, 255, 255])               // untouched
        // a Color Fill layer isn't pixels; a new document's Background is, as in Photoshop
        _ = try await cli(["doc", "add-layer", url.path, "--fill", "#336699", "--name", "Blue"])
        await #expect(throws: AgentError.self) { try await cli(["doc", "paint", url.path, "Blue", "stroke", "0,0,10,10"]) }
        _ = try await cli(["doc", "paint", url.path, "Background", "stroke", "0,0,10,10"])
        #expect(try read(url).layers.contains { $0.isBackground && $0.isPixelBackground && !$0.isPlainBackground })
        await #expect(throws: AgentError.self) { try await cli(["doc", "paint", url.path, "P", "stroke", "1,2,3"]) }
    }

    @Test func transformDistortSkewPerspective() async throws {
        let url = try await newDoc("tx")
        _ = try await cli(["doc", "add-layer", url.path, "--shape", "rect:100,100,200,100", "--name", "R"])
        // distort: the corners land exactly
        let r = try await cli(["doc", "transform", url.path, "R", "distort", "120,90", "280,110", "320,210", "90,190"])
        #expect(r["layer"]?["corners"]?.array?.count == 4)
        let q = try #require(read(url).corners(of: try layer(url, "R")))
        for (a, b) in zip(q, [CGPoint(x: 120, y: 90), CGPoint(x: 280, y: 110), CGPoint(x: 320, y: 210), CGPoint(x: 90, y: 190)]) {
            #expect(close(a, b, 1e-6))
        }
        // perspective: the top narrows by 30 at each end, the bottom stays
        _ = try await cli(["doc", "transform", url.path, "R", "none"])
        #expect(try layer(url, "R").content.transform?.isDistorted == false)
        _ = try await cli(["doc", "transform", url.path, "R", "perspective", "top,30"])
        let p = try #require(read(url).corners(of: try layer(url, "R")))
        #expect(close(p[0], CGPoint(x: 130, y: 100), 1e-6) && close(p[1], CGPoint(x: 270, y: 100), 1e-6))
        #expect(close(p[2], CGPoint(x: 300, y: 200), 1e-6) && close(p[3], CGPoint(x: 100, y: 200), 1e-6))
        // skew: 45° horizontal slides the top edge right by half the height each side of the centre
        _ = try await cli(["doc", "transform", url.path, "R", "skew", "45"])
        let k = try #require(read(url).corners(of: try layer(url, "R")))
        #expect(close(k[0], CGPoint(x: 150, y: 100), 1e-6) && close(k[3], CGPoint(x: 50, y: 200), 1e-6))
        // moving keeps the distortion
        _ = try await cli(["doc", "set", url.path, "R", "transform.x=250"])
        let m = try #require(read(url).corners(of: try layer(url, "R")))
        #expect(close(m[0], CGPoint(x: 200, y: 100), 1e-6))
        // folds are refused, full-canvas kinds have no transform
        await #expect(throws: AgentError.self) { try await cli(["doc", "transform", url.path, "R", "distort", "0,0,100,0,0,100,100,100"]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "transform", url.path, "Background", "skew", "10"]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "transform", url.path, "R", "skew", "95"]) }
    }

    @Test func transformRotateAndFlip() async throws {
        let url = try await newDoc("rf")
        _ = try await cli(["doc", "add-layer", url.path, "--shape", "rect:100,100,200,100", "--name", "R"])
        func box() throws -> CGRect { try #require(read(url).bounds(of: try layer(url, "R"))) }
        let start = try box()
        // 90° clockwise about the centre: 200 × 100 becomes 100 × 200, same centre
        _ = try await cli(["doc", "transform", url.path, "R", "rotate-cw"])
        let r = try box()
        let rot = try layer(url, "R").content.transform?.rotation ?? 0
        #expect(abs(r.width - 100) < 1e-6 && abs(r.height - 200) < 1e-6 && abs(r.midX - start.midX) < 1e-6 && abs(r.midY - start.midY) < 1e-6)
        #expect(abs(rot - 90) < 1e-6)
        _ = try await cli(["doc", "transform", url.path, "R", "rotate-ccw"])
        let back = try layer(url, "R").content.transform?.rotation ?? 1
        #expect(abs(back) < 1e-6)
        // 180°, and the flips (a negative scale, the box stays put)
        _ = try await cli(["doc", "transform", url.path, "R", "rotate-180"])
        let half = try layer(url, "R").content.transform?.rotation ?? 0
        #expect(abs(abs(half) - 180) < 1e-6)
        _ = try await cli(["doc", "transform", url.path, "R", "rotate-180"])
        _ = try await cli(["doc", "transform", url.path, "R", "flip-h"])
        let f = try layer(url, "R").content.transform
        #expect((f?.scaleX ?? 1) < 0 && (f?.scaleY ?? -1) > 0)
        let flipped = try box()
        #expect(close(flipped.origin, start.origin, 1e-6))
        _ = try await cli(["doc", "transform", url.path, "R", "flip-v"])
        let v = try layer(url, "R").content.transform
        let after = try box()
        #expect(v != f && close(after.origin, start.origin, 1e-6) && abs(after.width - start.width) < 1e-6)
        await #expect(throws: AgentError.self) { try await cli(["doc", "transform", url.path, "Background", "flip-h"]) }
    }

    @Test func phase3CommandsAreListed() throws {
        for c in ["doc paint", "doc transform"] { #expect(Tools.command(c) != nil) }
        #expect(Tools.named("photon_doc_transform") != nil && Tools.named("photon_doc_paint") != nil)
        let (t, args) = try CLI.parse(["doc", "transform", "a.photon", "R", "skew", "-10,5"])
        #expect(t.name == "photon_doc_transform" && args["values"]?.array?.first == "-10,5")
    }
}

enum CIContextHolder { nonisolated(unsafe) static let ctx = CIContext() }
