import CoreGraphics
import Foundation
import Testing
@testable import PhotonCore

/// Image ▸ Trap.
@Suite struct TrapTests {
    typealias Ink = [Int]                                             // C, M, Y, K in %
    static let paper = [0, 0, 0, 0], cyan = [100, 0, 0, 0], magenta = [0, 100, 0, 0], yellow = [0, 0, 100, 0], black = [0, 0, 0, 100]

    /// Two colours side by side, 12 + 12 px, 5 rows: one row of the result, in %.
    func meet(_ a: Ink, _ b: Ink, by n: Int) -> [Ink] {
        let w = 24, h = 5
        let ink = (0..<(w * h)).flatMap { i in (i % w < 12 ? a : b).map { UInt16($0 * 65535 / 100) } }
        let out = Trap.spread(ink, w, h, by: n)
        return (0..<w).map { x in (0..<4).map { Int((Double(out[(2 * w + x) * 4 + $0]) / 655.35).rounded()) } }
    }

    @Test func lighterGoesUnderDarker() {
        for (light, dark) in [(Self.yellow, Self.cyan), (Self.yellow, Self.magenta), (Self.yellow, Self.black), (Self.cyan, Self.black), (Self.magenta, Self.black), ([30, 0, 0, 0], [0, 80, 0, 0])] {
            let both = zip(light, dark).map { max($0, $1) }
            for n in [1, 3] {
                let r = meet(light, dark, by: n)
                #expect(r[..<12].allSatisfy { $0 == light }, "\(light) \(dark)")                        // the lighter one is as it was
                #expect(r[12..<(12 + n)].allSatisfy { $0 == both } && r[(12 + n)...].allSatisfy { $0 == dark }, "\(light) \(dark) \(n): \(r)")
                #expect(meet(dark, light, by: n) == r.reversed())
            }
        }
    }

    @Test func cyanAndMagentaEqually() {
        let r = meet(Self.cyan, Self.magenta, by: 2), both = [100, 100, 0, 0]
        #expect(r[..<10].allSatisfy { $0 == Self.cyan } && r[10..<14].allSatisfy { $0 == both } && r[14...].allSatisfy { $0 == Self.magenta })
    }

    @Test func paperAndPlainPicturesStay() {
        #expect(meet(Self.paper, Self.black, by: 4) == Array(repeating: Self.paper, count: 12) + Array(repeating: Self.black, count: 12))
        // a tint beside a stronger one of the same ink needs nothing
        #expect(meet([20, 0, 0, 0], [70, 0, 0, 0], by: 4) == Array(repeating: [20, 0, 0, 0], count: 12) + Array(repeating: [70, 0, 0, 0], count: 12))
    }

    @Test func widths() {
        #expect(Trap(width: 3).pixels(ppi: 300) == 3 && Trap(width: 0.2).pixels(ppi: 300) == 1 && Trap(width: 11).pixels(ppi: 300) == nil && Trap(width: 0).pixels(ppi: 300) == nil && Trap(width: -1).problem(ppi: 300) != nil)
        #expect(Trap(width: 0.24, units: .points).pixels(ppi: 300) == 1 && Trap(width: 1, units: .points).pixels(ppi: 300) == 4)
        #expect(Trap(width: 0.25, units: .millimeters).pixels(ppi: 300) == 3 && Trap(width: 2, units: .millimeters).pixels(ppi: 300) == nil)
    }

    /// A CMYK document of layers: a yellow word box over cyan.
    @Test func aDocument() throws {
        let p = DocumentPackage(directory: FileManager.default.temporaryDirectory.appendingPathComponent("photon-trap-\(UUID().uuidString).photon"))
        try p.ensureFolders()
        defer { try? FileManager.default.removeItem(at: p.directory) }
        func solid(_ c: Ink, _ name: String, _ part: CGRect? = nil) throws -> DocLayer {
            let r = part ?? CGRect(x: 0, y: 0, width: 60, height: 40)
            func alpha(_ i: Int) -> Int { r.contains(CGPoint(x: i % 60, y: i / 60)) ? 65535 : 0 }
            func ink(_ i: Int, _ k: Int) -> Int { c[k] * 65535 / 100 }
            let made = InkBitmap.make(60, 40, bits: 8, ink: ink, alpha: alpha), b = try #require(made)
            return DocumentLayerOps.bitmapLayer(asset: try p.addAsset(ink: b), name: name, canvas: DocCanvas(width: 60, height: 40, ppi: 72))
        }
        var d = PhotonDocument(canvas: DocCanvas(width: 60, height: 40, ppi: 72))
        let renderer = DocumentRenderer(package: p)
        d.layers = [DocLayer(.fill(FillContent(.solid(.white))), name: "Background")]
        #expect(throws: DocExporter.Failure.self) { try Trap().apply(to: &d, renderer: renderer) }              // RGB
        try DocumentColorProfile.convert(&d, to: .workingCMYK, renderer: renderer)
        d.layers = [try solid(Self.cyan, "Cyan"), try solid(Self.yellow, "Box", CGRect(x: 20, y: 10, width: 20, height: 20))]
        let n = try Trap(width: 2).apply(to: &d, renderer: renderer)
        #expect(d.layers.count == 1 && d.layers[0].isBackground && d.layers[0].name == "Background")
        let ink = try #require(renderer.ink(d).bitmap(bits: 16)?.cmyk(bits: 16, alpha: false))
        func at(_ x: Int, _ y: Int) -> Ink { (0..<4).map { Int((Double(ink[(y * 60 + x) * 4 + $0]) / 655.35).rounded()) } }
        #expect(at(30, 20) == Self.yellow && at(5, 5) == Self.cyan && at(19, 20) == [100, 0, 100, 0] && at(18, 20) == [100, 0, 100, 0] && at(17, 20) == Self.cyan && at(41, 20) == [100, 0, 100, 0], "\(at(30, 20)) \(at(19, 20)) \(at(17, 20))")
        #expect(n > 160 && n < 180, "\(n)")
    }
}
