import Foundation
import Testing
@testable import PhotonCore

struct GradientFileTests {
    private static func stop(_ at: Int, _ mid: Int, _ colour: ((inout Bytes) -> Void)?, _ type: String = "UsrS") -> (inout Bytes) -> Void {
        var i: [(String, (inout Bytes) -> Void)] = [("Type", Bytes.pick("Clry", type)), ("Lctn", Bytes.long(at)), ("Mdpn", Bytes.long(mid))]
        if let colour { i.insert(("Clr ", colour), at: 0) }
        return Bytes.obj("Clrt", i)
    }
    private static func double(_ v: Double) -> (inout Bytes) -> Void { { $0.ascii("doub"); $0.f64(v) } }

    @Test func versionFive() throws {
        var f = Bytes()
        f.ascii("8BGR"); f.u16(5)
        let one = Bytes.obj("Grdn", [("Grad", Bytes.obj("Grdn", [
            ("Nm  ", Bytes.str("Mixed")), ("GrdF", Bytes.pick("GrdF", "CstS")), ("Intr", Self.double(2048)),
            ("Clrs", Bytes.list([
                Self.stop(0, 50, Bytes.obj("RGBC", [("Rd  ", Self.double(255)), ("Grn ", Self.double(51)), ("Bl  ", Self.double(0))])),
                Self.stop(1024, 25, Bytes.obj("HSBC", [("H   ", Bytes.num(120, "#Ang")), ("Strt", Self.double(100)), ("Brgh", Self.double(50))])),
                Self.stop(4096, 50, nil, "BckC"),
            ])),
            ("Trns", Bytes.list([
                Bytes.obj("TrnS", [("Opct", Bytes.pct(100)), ("Lctn", Bytes.long(0)), ("Mdpn", Bytes.long(50))]),
                Bytes.obj("TrnS", [("Opct", Bytes.pct(20)), ("Lctn", Bytes.long(4096)), ("Mdpn", Bytes.long(70))]),
            ])),
        ]))])
        let noise = Bytes.obj("Grdn", [("Grad", Bytes.obj("Grdn", [("Nm  ", Bytes.str("N")), ("GrdF", Bytes.pick("GrdF", "ClNs"))]))])
        f.d.append(Bytes.descriptor([("GrdL", Bytes.list([one, noise]))]))
        f.block("phry", Bytes.descriptor([("hierarchy", Bytes.list([Bytes.obj("Grup", [("Nm  ", Bytes.str("Set"))]), Bytes.obj("preset", []), Bytes.obj("preset", []), Bytes.obj("groupEnd", [])]))]))
        let c = try GradientFile.read(f.d)
        #expect(c.gradients.count == 1 && c.skipped == 1 && c.notes.count == 3)
        let g = try #require(c.gradients.first)
        #expect(g.name == "Mixed" && g.group == "Set")
        #expect(g.gradient.stops.map(\.location) == [0, 0.25, 1])
        #expect(g.gradient.stops[0].color == RGB(1, 0.2, 0) && abs(g.gradient.stops[1].color.g - 0.5) < 1e-6 && g.gradient.stops[1].color.r < 1e-6 && g.gradient.stops[2].color == .white)
        #expect(g.gradient.midpoints == [0.25, 0.5])
        #expect(g.gradient.opacityStops == [GradientOpacityStop(0, 1, midpoint: 0.7), GradientOpacityStop(1, 0.2)])
    }

    @Test func versionThree() throws {
        var f = Bytes()
        f.ascii("8BGR"); f.u16(3); f.u16(1)
        f.u8(3); f.ascii("Old"); f.u16(2)
        for (at, r) in [(0, 65535), (2048, 0)] { f.u32(at); f.u32(50); f.u16(0); f.u16(r); f.u16(0); f.u16(65535); f.u16(0); f.u16(0) }
        f.u16(2)
        for (at, o) in [(0, 255), (4096, 51)] { f.u32(at); f.u32(50); f.u16(o) }
        f.raw([0, 32, 16, 0, 0, 0])
        let g = try #require(try GradientFile.read(f.d).gradients.first)
        #expect(g.name == "Old" && g.gradient.stops.map(\.color) == [RGB(1, 0, 1), RGB(0, 0, 1)] && g.gradient.stops[1].location == 0.5)
        #expect(g.gradient.opacityStops.map(\.opacity) == [1, 0.2])
    }

    @Test func exportComesBackTheSame() throws {
        var list = GradientPreset.builtIn()
        list[3].gradient.midpoints = [0.3]
        list[4].group = nil
        let d = try GradientFile.data(list), back = try GradientFile.read(d)
        #expect(back.gradients.count == list.count && back.summary == nil)
        for p in back.gradients {
            let o = try #require(list.first { $0.name == p.name })
            #expect(o.group == p.group, "\(p.name)")
            for t in stride(from: 0.02, through: 0.98, by: 0.06) {
                let a = o.gradient.color(at: t), b = p.gradient.color(at: t)
                #expect(abs(a.r - b.r) + abs(a.g - b.g) + abs(a.b - b.b) < 0.02 && abs(o.gradient.opacity(at: t) - p.gradient.opacity(at: t)) < 0.02, "\(p.name) \(t)")
            }
        }
        for n in stride(from: 0, to: d.count, by: 97) { _ = try? GradientFile.read(d.prefix(n)) }
        #expect(throws: GradientFile.Problem.self) { try GradientFile.read(Data("8BPS".utf8)) }
        #expect(throws: GradientFile.Problem.version("The file", 9)) { try GradientFile.read(Data("8BGR\0\t".utf8)) }
    }

    @Test func importingAddsThemUnderTheFilesName() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("grd-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("Skies.grd")
        var g = GradientFill(); g.stops = [GradientStop(0, RGB(1, 0, 0)), GradientStop(1, RGB(0, 0, 1))]
        try GradientFile.write([GradientPreset("Dusk", g), GradientPreset("Copper", g)], to: file)
        let lib = GradientPresetLibrary(file: dir.appendingPathComponent("Gradients.json"))
        try lib.importFile(file)
        try lib.importFile(file)
        #expect(lib.saved.map(\.name) == ["Dusk", "Copper 2", "Dusk 2", "Copper 3"] && lib.groups == ["Skies"])
    }
}
