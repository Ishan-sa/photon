import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import Testing
@testable import PhotonCore

@Suite struct LayerCompsTests {
    static func package() throws -> DocumentPackage {
        let p = DocumentPackage(directory: FileManager.default.temporaryDirectory.appendingPathComponent("comps-\(UUID().uuidString).photon"))
        try p.ensureFolders()
        return p
    }
    static func pixels(_ w: Int, _ h: Int, _ c: (Double, Double, Double), at x: Double, _ y: Double, _ name: String, in p: DocumentPackage) throws -> DocLayer {
        let img = CIImage(color: CIColor(red: c.0, green: c.1, blue: c.2)).cropped(to: CGRect(x: 0, y: 0, width: w, height: h))
        let cg = try #require(CIContext().createCGImage(img, from: img.extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!))
        return DocLayer(.paint(PaintContent(width: w, height: h, transform: LayerTransform(x: x, y: y), bitmapAssetID: try p.addAsset(image: cg, format: DocCanvas(width: 1, height: 1).pixelFormat))), name: name)
    }
    /// 200 × 100: white, a red square at the left and a blue one inside a group.
    static func doc() throws -> (PhotonDocument, DocumentPackage, red: UUID, blue: UUID, group: UUID) {
        let p = try package()
        let red = try pixels(40, 40, (1, 0, 0), at: 30, 50, "Red", in: p), blue = try pixels(40, 40, (0, 0, 1), at: 100, 50, "Blue", in: p)
        let group = DocLayer(.group(GroupContent(children: [blue])), name: "Group")
        let white = DocLayer(.fill(FillContent(.solid(.white))), name: "White")
        return (PhotonDocument(canvas: DocCanvas(width: 200, height: 100, ppi: 72), layers: [white, red, group]), p, red.id, blue.id, group.id)
    }
    static func x(_ d: PhotonDocument, _ id: UUID) -> Double { d.layer(id)?.content.transform?.x ?? .nan }

    @Test func appliesOnlyWhatItCovers() throws {
        var (d, _, red, blue, group) = try Self.doc()
        let a = d.addComp()
        #expect(d.comp(a)?.name == "Layer Comp 1" && d.currentComp == a && d.lastState == nil)
        d.update(red) { $0.content.transform?.x = 150; $0.opacity = 0.5; $0.styles = [.stroke(StyleStroke())] }
        d.update(group) { $0.visible = false; if case .group(var g) = $0.content { g.passThrough = false; $0.content = .group(g) }; $0.blend = .multiply }
        let extra = DocLayer(.fill(FillContent(.solid(.black))), name: "Added")
        d.layers.append(extra)
        #expect(d.currentComp == nil)
        let edited = d
        let b = d.addComp(name: "B", parts: [.visibility])
        #expect(d.currentComp == b)

        d.applyComp(a)
        #expect(Self.x(d, red) == 30 && d.layer(red)?.opacity == 1 && d.layer(red)?.styles.isEmpty == true && d.layer(group)?.visible == true && d.layer(group)?.blend == .normal)
        #expect(d.layer(extra.id)?.visible == false && d.currentComp == a)       // added since: hidden, as Photoshop hides it
        d.applyComp(b)
        #expect(d.layer(group)?.visible == false && d.layer(extra.id)?.visible == true && Self.x(d, red) == 30 && d.layer(red)?.opacity == 1)
        // B has only what shows, so what else was changed is kept; from one comp to another it stays
        d.applyComp(a)
        d.restoreLastState()
        #expect(d.layers == edited.layers)

        d.layers = edited.layers
        d.update(blue) { $0.content.transform?.y = 10 }
        let mine = d.layers
        d.applyComp(a)
        #expect(d.layer(blue)?.content.transform?.y == 50)
        d.restoreLastState()
        #expect(d.layers == mine && d.currentComp == nil)
        #expect(d.comp(after: nil, by: 1) == a && d.comp(after: b, by: 1) == a && d.comp(after: a, by: -1) == b)
    }

    @Test func updatesAndMissingLayers() throws {
        var (d, _, red, blue, _) = try Self.doc()
        let a = d.addComp()
        d.update(red) { $0.content.transform?.x = 80; $0.visible = false }
        d.comps[0].capture(d, .position)
        d.applyComp(a)
        #expect(Self.x(d, red) == 80 && d.layer(red)?.visible == true)
        d.layers.removeAll { $0.id == red }
        #expect(d.comps[0].missing(in: d) == 1)
        d.applyComp(a)
        #expect(d.layer(red) == nil && Self.x(d, blue) == 100)
        d.comps[0].capture(d)
        #expect(d.comps[0].missing(in: d) == 0)
    }

    @Test func savedAndReadBack() throws {
        var (d, p, red, _, _) = try Self.doc()
        d.addComp(name: "Day", comment: "for the brochure")
        d.update(red) { $0.visible = false }
        d.applyComp(d.comps[0].id)
        try p.write(d, preview: nil)
        #expect(try p.read() == d)
        // documents from before layer comps
        var o = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(d)) as? [String: Any])
        for k in ["comps", "appliedComp", "lastState", "compLook"] { o[k] = nil }
        #expect(try JSONDecoder().decode(PhotonDocument.self, from: JSONSerialization.data(withJSONObject: o)).comps.isEmpty)
    }

    /// Whatever the canvas goes through, a comp shows what it showed before, gone through the same.
    @Test func followsTheCanvas() throws {
        var (d, p, red, blue, _) = try Self.doc()
        let a = d.addComp()
        d.update(red) { $0.content.transform?.x = 150; $0.content.transform?.rotation = 30 }
        d.update(blue) { $0.content.transform?.scaleX = 0.5 }
        let r = DocumentRenderer(package: p)
        func look(_ d: PhotonDocument) throws -> [UInt8] {
            let cg = try #require(r.cgImage(r.render(d, scale: 1), colorSpace: .sRGB))
            var b = [UInt8](repeating: 0, count: 50 * 50 * 4)
            let c = try #require(CGContext(data: &b, width: 50, height: 50, bitsPerComponent: 8, bytesPerRow: 200, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            c.draw(cg, in: CGRect(x: 0, y: 0, width: 50, height: 50))
            return b
        }
        func same(_ a: [UInt8], _ b: [UInt8]) -> Bool { zip(a, b).allSatisfy { abs(Int($0) - Int($1)) <= 6 } }
        let changes: [(String, (PhotonDocument) -> PhotonDocument)] = [
            ("crop", { DocumentOps.crop($0, to: CGRect(x: 10, y: 5, width: 120, height: 80)) }),
            ("turned crop", { DocumentOps.crop($0, to: CGRect(x: 20, y: 10, width: 120, height: 70), angle: 12) }),
            ("image size", { DocumentOps.resizeImage($0, width: 400, height: 200) }),
            ("rotate", { DocumentOps.rotateCanvas($0, quarterTurns: 1) }),
            ("flip", { DocumentOps.rotateCanvas($0, quarterTurns: 0, flipHorizontal: true) }),
        ]
        for (name, f) in changes {
            var after = f(d)
            #expect(after.currentComp == nil, "\(name)")
            #expect(try same(look(after), look(f({ var x = d; x.comps = []; return x }()))), "\(name): the document itself")
            var before = d
            before.applyComp(a)
            after.applyComp(a)
            #expect(try same(look(after), look(f(before))), "\(name)")
        }
    }

    /// Delete Cropped Pixels gives layers smaller content; the comps still put them in the right place.
    @Test func followsContentOfAnotherSize() async throws {
        var (d, p, red, _, _) = try Self.doc()
        let a = d.addComp()
        d.update(red) { $0.content.transform?.x = 60 }
        let crop = CropCommit(rect: CGRect(x: 50, y: 0, width: 150, height: 100), deletePixels: true)
        var out = try await crop.apply(to: d, renderer: DocumentRenderer(package: p)).doc
        #expect(out.layer(red).flatMap { DocumentRenderer.contentSize(of: $0, in: out) } != CGSize(width: 40, height: 40))
        let now = try #require(out.layer(red).flatMap { out.bounds(of: $0) })
        out.applyComp(a)
        let then = try #require(out.layer(red).flatMap { out.bounds(of: $0) })
        #expect(abs(then.minX - now.minX + 30) < 0.01 && abs(then.minY - now.minY) < 0.01 && then.size == now.size)
    }

    @Test func throughAPSD() throws {
        var (d, p, red, blue, group) = try Self.doc()
        d.addComp(name: "One", comment: "note", parts: [.visibility, .position])
        d.update(red) { $0.content.transform?.x = 150; $0.visible = false }
        d.update(blue) { $0.content.transform?.y = 70 }
        d.addComp(name: "Two")
        d.applyComp(d.comps[1].id)
        let (data, report) = try PSDExport.data(d, renderer: DocumentRenderer(package: p))
        #expect(report.notes.contains { $0.contains("appearance (Two)") })
        let q = try Self.package()
        var back = try PSDImport.read(data: data, into: q).document
        #expect(back.comps.map(\.name) == ["One", "Two"] && back.comps[0].comment == "note")
        #expect(back.comps.allSatisfy { $0.parts == [.visibility, .position] } && back.appliedComp == back.comps[1].id)
        func l(_ n: String) throws -> DocLayer { try #require(back.allLayers.first { $0.name == n }) }
        let r0 = try #require(back.bounds(of: try l("Red"))), b0 = try #require(back.bounds(of: try l("Blue")))
        #expect(try l("Red").visible == false)
        back.applyComp(back.comps[0].id)
        let r1 = try #require(back.bounds(of: try l("Red"))), b1 = try #require(back.bounds(of: try l("Blue")))
        #expect(try l("Red").visible && l("Group").visible)
        #expect(abs(r1.minX - r0.minX + 120) < 0.6 && abs(b1.minY - b0.minY + 20) < 0.6 && abs(b1.minX - b0.minX) < 0.6)
        _ = group
    }

    @Test func exports() throws {
        var (d, p, red, _, _) = try Self.doc()
        d.addComp(name: "With: red")
        d.update(red) { $0.visible = false }
        d.addComp(name: "Without")
        let out = p.directory.deletingLastPathComponent().appendingPathComponent("comps-out-\(UUID().uuidString)"), r = DocumentRenderer(package: p)
        let files = try LayerCompExport.files(d, renderer: r, to: out, prefix: "Home", type: .png)
        #expect(files.map(\.lastPathComponent) == ["Home_0000_With- red.png", "Home_0001_Without.png"])
        func corner(_ u: URL) throws -> [Int] {
            let cg = try #require(CGImageSourceCreateWithURL(u as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })
            #expect(cg.width == 200 && cg.height == 100)
            var b = [UInt8](repeating: 0, count: 4)
            let c = try #require(CGContext(data: &b, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            c.draw(cg, in: CGRect(x: -30, y: -50, width: 200, height: 100))
            return b.map(Int.init)
        }
        #expect(try corner(files[0])[1] < 10 && corner(files[1])[1] > 245)
        let pdf = out.appendingPathComponent("both.pdf")
        #expect(try LayerCompExport.pdf(d, renderer: r, to: pdf) == 2)
        let read = try #require(CGPDFDocument(pdf as CFURL))
        #expect(read.numberOfPages == 2 && read.page(at: 1)?.getBoxRect(.mediaBox) == CGRect(x: 0, y: 0, width: 200, height: 100))
    }
}
