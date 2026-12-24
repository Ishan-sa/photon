import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonAgent
@testable import PhotonCore

/// `doc vanishing-point`, from the command line and MCP.
@Suite struct DocVanishingPointToolsTests {
    init() { _ = Sandbox.ready }

    func cli(_ argv: [String]) async throws -> JSON {
        let (tool, args) = try CLI.parse(["doc", "vanishing-point"] + argv)
        return try await tool.call(args).json
    }

    /// Grey, with a red square from 40,40 to 60,60, 300 × 200.
    func document() throws -> (DocumentPackage, String) {
        let p = DocumentPackage(directory: Sandbox.dir().appendingPathComponent("v.photon"))
        try p.ensureFolders()
        var px = [UInt8](repeating: 255, count: 300 * 200 * 4)
        for y in 0..<200 { for x in 0..<300 {
            let red = (40..<60).contains(x) && (40..<60).contains(y), i = (y * 300 + x) * 4
            px[i] = red ? 220 : 128; px[i + 1] = red ? 20 : 128; px[i + 2] = red ? 20 : 128
        } }
        var d = PhotonDocument(canvas: DocCanvas(width: 300, height: 200), layers: [])
        _ = try RefineEdgeDocument.newPixelLayer(RGBABitmap(width: 300, height: 200, pixels: px), matte: SelectionMatte(width: 300, height: 200, fill: 1), asMask: false, name: "Room", above: nil, in: &d, package: p)
        try p.write(d, preview: nil)
        return (p, p.directory.path)
    }

    func color(_ p: DocumentPackage, _ x: Double, _ y: Double) throws -> RGB {
        let d = try p.read(), v = VanishingPoint(d, active: d.layers.last?.id, renderer: DocumentRenderer(package: p))
        return try #require(v.color(at: CGPoint(x: x, y: y)))
    }
    func isRed(_ c: RGB) -> Bool { c.r > 0.75 && c.g < 0.25 }

    @Test func planesAreKept() async throws {
        let (p, doc) = try document()
        var r = try await cli(["add", doc, "20,20/200,40/200,160/20,180"])
        #expect(r["planes"]?.array?.count == 1 && r["planes"]?.array?[0]["n"] == 1 && r["planes"]?.array?[0]["grid"] != "invalid")
        r = try await cli(["tear-off", doc, "280,100", "--plane", "1", "--edge", "right"])
        #expect(r["planes"]?.array?[1]["on"] == 1 && r["planes"]?.array?[1]["edge"] == "right")
        let angle = try #require(r["planes"]?.array?[1]["angle"]?.number)
        #expect(angle == 90 || angle == 270)
        r = try await Sandbox.call("photon_doc_vanishing_point", ["action": "angle", "doc": .string(doc), "plane": 2, "angle": .number(angle + 5)])
        #expect(r["planes"]?.array?[1]["angle"]?.number == angle + 5)
        #expect(try p.read().planes.count == 2 && p.read().layers.count == 1)
        // the plane that hangs on it goes with it
        r = try await cli(["delete", doc, "--plane", "1"])
        #expect(r["planes"]?.array?.isEmpty == true)
        _ = try await cli(["add", doc, "20,20/200,40/200,160/20,180"])
        _ = try await cli(["clear", doc])
        #expect(try p.read().planes.isEmpty)
        #expect(try await cli(["list", doc])["planes"]?.array?.isEmpty == true)
    }

    @Test func worksOnThePlane() async throws {
        let (p, doc) = try document()
        _ = try await cli(["add", doc, "10,10/290,10/290,190/10,190"])
        // copied, bigger, into the pixel layer itself
        var r = try await cli(["copy", doc, "--area", "35,35/65,65", "--to", "200,100", "--scale", "200"])
        #expect(r["layer"] != nil)
        #expect(try p.read().layers.count == 1)
        #expect(try isRed(color(p, 200, 100)) && isRed(color(p, 185, 85)) && isRed(color(p, 50, 50)) && !isRed(color(p, 172, 100)))
        // stamped over with the grey
        _ = try await cli(["stamp", doc, "50,50", "--source", "100,150", "--diameter", "60", "--hardness", "100"])
        #expect(try !isRed(color(p, 50, 50)) && isRed(color(p, 200, 100)))
        _ = try await cli(["fill", doc, "--area", "90,140/110,160", "--from", "200,100"])
        #expect(try isRed(color(p, 100, 150)))
        _ = try await cli(["brush", doc, "20,120/60,120", "--color", "#0000ff", "--diameter", "20"])
        #expect(try color(p, 40, 120).b > 0.9)
        // a flat plane of 280 px across, said to be 7 m
        r = try await cli(["measure", doc, "10,100/150,100", "--plane", "1", "--length", "7"])
        #expect(abs((r["length"]?.number ?? 0) - 3.5) < 0.05)
        // only the selection changes
        _ = try await cli(["brush", doc, "250,30/280,30", "--color", "white", "--diameter", "30", "--hardness", "100", "--selection", "rect:240,0,30,200"])
        #expect(try color(p, 260, 30).r > 0.95 && color(p, 278, 30).r < 0.6)
    }

    @Test func pastesOverAPlane() async throws {
        let (p, doc) = try document()
        let c = try #require(CGContext(data: nil, width: 40, height: 40, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        c.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: 40, height: 40))
        let file = p.directory.deletingLastPathComponent().appendingPathComponent("tv.png")
        let img = try #require(c.makeImage())
        try CIContext().writePNGRepresentation(of: CIImage(cgImage: img), to: file, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        _ = try await cli(["add", doc, "100,60/250,80/250,140/100,160"])
        _ = try await cli(["paste", doc, "--image", file.path, "--plane", "1"])
        for q in [(105.0, 70.0), (245, 85), (245, 135), (105, 150), (170, 110)] { #expect(try color(p, q.0, q.1).b > 0.9, "\(q)") }
        for q in [(95.0, 110.0), (170, 60), (255, 110), (170, 165)] { #expect(try color(p, q.0, q.1).b < 0.6, "\(q)") }
        _ = try await cli(["paste", doc, "50,180", "--image", file.path, "--scale", "50"])
        #expect(try color(p, 50, 180).b > 0.9 && color(p, 65, 180).b < 0.6)
    }

    @Test func saysWhatsWrong() async throws {
        let (p, doc) = try document()
        _ = try await cli(["add", doc, "10,10/290,10/290,190/10,190"])
        let before = try p.read()
        for bad in [["add", doc], ["add", doc, "1,1/2,2/3,3"], ["add", doc, "10,10/100,100/100,10/10,100"], ["tear-off", doc, "280,100", "--plane", "1"], ["tear-off", doc, "280,100", "--edge", "right"],
                    ["angle", doc, "--plane", "1", "--angle", "90"], ["delete", doc, "--plane", "4"], ["stamp", doc, "50,50"], ["stamp", doc, "--source", "1,1"], ["brush", doc, "50,50"],
                    ["brush", doc, "50,50", "--color", "red-ish"], ["brush", doc, "50,50", "--color", "white", "--diameter", "0"], ["brush", doc, "50,50", "--color", "white", "--heal", "maybe"],
                    ["copy", doc, "--area", "35,35/65,65"], ["copy", doc, "--area", "35,35", "--to", "9,9"], ["copy", doc, "--area", "35,35/900,65", "--to", "9,9"], ["paste", doc, "9,9", "--image", "/nowhere.png"],
                    ["measure", doc, "1,1"], ["fly", doc]] {
            await #expect(throws: AgentError.self, "\(bad)") { try await cli(bad) }
        }
        #expect(try p.read() == before)
    }
}
