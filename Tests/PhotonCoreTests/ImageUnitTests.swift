import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// Image Units: found and read without running anything, and used only while they're on. The units' process is a
/// stand-in here, so no test starts a program.
@Suite struct ImageUnitTests {
    /// Counts what it was asked, and can fail.
    final class Runner: ImageUnitRunner, @unchecked Sendable {
        var described = 0, rendered = 0, values: [String: Double] = [:], fails: String?
        var filters: [ImageUnitHost.Filter] = [], left: [String] = []
        func describe(_ u: ImageUnit) throws -> ImageUnitHost.Described { described += 1; if let fails { throw PlugInError(fails) }; return .init(filters: filters, left: left) }
        func render(_ u: ImageUnit, _ c: String, _ v: [String: Double], _ img: CIImage, _ ext: CGRect, scale: CGFloat) throws -> CIImage {
            rendered += 1; values = v; if let fails { throw PlugInError(fails) }
            return CIImage(color: CIColor(red: 0, green: 1, blue: 0)).cropped(to: ext)
        }
    }

    let temp: URL, library: PlugInLibrary, runner = Runner()
    init() throws {
        temp = FileManager.default.temporaryDirectory.appendingPathComponent("photon-units-\(UUID().uuidString)", isDirectory: true)
        library = PlugInLibrary(support: temp)
        library.unitRunner = runner
        runner.filters = [.init(className: "GlowFilter", name: "Glow", parameters: [PlugInParameter("radius", "Radius", 0, 20, 5, unit: "px")])]
        try FileManager.default.createDirectory(at: library.unitFolders[0], withIntermediateDirectories: true)
    }

    @discardableResult func make(_ n: String = "Glow", id: String = "com.example.Glow Unit", program: Bool = true, _ filters: [String] = ["GlowFilter"]) throws -> URL {
        let u = library.unitFolders[0].appendingPathComponent(n + ".plugin", isDirectory: true)
        try FileManager.default.createDirectory(at: u.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
        var info: [String: Any] = ["CFBundleIdentifier": id, "CFBundleName": n, "CFBundleShortVersionString": "2.0", "CIPlugInFilterList": Dictionary(uniqueKeysWithValues: filters.map { ($0, [String: Any]()) })]
        if program { info["CFBundleExecutable"] = n }
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: u.appendingPathComponent("Contents/Info.plist"))
        // its own in every test: a crash is remembered by what the unit's files hold, until one like it is turned on
        try Data("not a program \(temp.lastPathComponent)".utf8).write(to: u.appendingPathComponent("Contents/MacOS/\(n)"))
        return u
    }

    @Test func listingAndFindingRunNothing() throws {
        #expect(library.unitFolders == [temp.appendingPathComponent("Image Units", isDirectory: true)], "a test never looks in the person's folders")
        #expect(library.units().isEmpty)
        try make(); try make("Kernels", id: "k", program: false)
        try FileManager.default.createDirectory(at: library.unitFolders[0].appendingPathComponent("Other.plugin/Contents"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: library.unitFolders[0].appendingPathComponent("Linked.plugin"), withDestinationURL: library.unitFolders[0].appendingPathComponent("Glow.plugin"))
        let u = library.units()
        #expect(u.map(\.unit.name) == ["Glow", "Kernels"] && u.map(\.id) == ["unit.com.example.glow.unit", "unit.k"] && u.allSatisfy { !$0.enabled })
        #expect(u[0].unit.filters == ["GlowFilter"] && u[0].unit.version == "2.0" && u[0].unit.problem == nil && u[1].unit.problem?.contains("only Core Image kernels") == true)
        #expect(throws: PlugInError.self) { try library.enable(unit: "kernels") }
        #expect(library.usable.isEmpty && runner.described == 0 && runner.rendered == 0)
    }

    @Test func onIsForTheFilesItHadThen() throws {
        let u = try make()
        let on = try library.enable(unit: "glow")
        #expect(on.enabled && runner.described == 1 && on.filters.map(\.name) == ["Glow"])
        let m = try #require(library.usable.first)
        #expect(m.identifier == "unit.com.example.glow.unit.glowfilter" && m.kind == .unit && library.status(PlugInUse(m)) == .ready)
        // any file of the bundle, not only its program
        try Data("x".utf8).write(to: u.appendingPathComponent("Contents/extra"))
        #expect(library.units()[0].changed && !library.units()[0].enabled && library.usable.isEmpty && library.status(PlugInUse(m)) == .off)
        try library.enable(unit: "glow")
        #expect(library.status(PlugInUse(m)) == .ready)
        try library.disable(unit: "glow")
        #expect(library.usable.isEmpty && library.status(PlugInUse(m)) == .missing)
        // a link out of it is refused, and so is one that fails to load; neither is on after it
        try FileManager.default.createSymbolicLink(at: u.appendingPathComponent("Contents/out"), withDestinationURL: URL(fileURLWithPath: "/etc/hosts"))
        #expect(throws: PlugInError.self) { try library.enable(unit: "glow") }
        try FileManager.default.removeItem(at: u.appendingPathComponent("Contents/out"))
        runner.fails = "it crashed."
        #expect { try library.enable(unit: "glow") } throws: { $0.localizedDescription.contains("crashed") }
        runner.fails = nil; runner.filters = []; runner.left = ["GlowFilter: it needs a second picture."]
        #expect { try library.enable(unit: "glow") } throws: { $0.localizedDescription.contains("second picture") }
        #expect(library.units().allSatisfy { !$0.enabled })
    }

    /// A unit is macOS's or another program's: Remove is for the plug-ins Photon copied in.
    @Test func aUnitIsNeverRemoved() throws {
        let u = try make()
        try library.enable(unit: "glow")
        let id = try #require(library.usable.first).identifier
        for name in [id, "Glow"] {
            #expect { try library.remove(name) } throws: { $0.localizedDescription.contains("Image Unit") }
        }
        #expect(FileManager.default.fileExists(atPath: u.appendingPathComponent("Contents/MacOS/Glow").path) && library.units()[0].enabled)
    }

    @Test func whatTheUnitSaysOfItselfIsChecked() throws {
        try make("Odd", id: String(repeating: "Very.Long.Identifier.", count: 8), ["A", "B", "C"])
        runner.filters = [.init(className: "A", name: "Line\nbreak", parameters: [PlugInParameter("opacity", "Taken", 0, 1, 0), PlugInParameter("fine", "Fine", 0, 1, 0.5)]),
                          .init(className: "NotListed", name: "Sneaky", parameters: []), .init(className: "B", name: "B", parameters: [PlugInParameter("a", "A", 0, 1, 0), PlugInParameter("a", "A", 0, 1, 0)])]
        let f = try library.enable(unit: "odd").filters
        #expect(f.map(\.name) == ["A", "B"] && f.allSatisfy { PlugInManifest.isIdentifier($0.identifier) } && f[0].settings.map(\.key) == ["fine"] && f[1].settings.isEmpty)
        // a plugin.json can't pass for one
        for s in [#""identifier": "unit.a.b", "kind": "filter""#, #""identifier": "a.b", "kind": "unit""#] {
            #expect(throws: PlugInError.self) { try PlugInManifest.read(Data("{\"format\": 1, \(s), \"name\": \"A\", \"version\": \"1\", \"file\": \"a.metal\"}".utf8)) }
        }
    }

    @Test func aLayersFilterRunsAndACrashShowsTheLastPicture() throws {
        try make(); try library.enable(unit: "glow")
        PlugInLibrary.$override.withValue(library) {
            var f = SmartFilter(plugIn: library.usable[0], ["radius": 7])
            #expect(f.label == "Glow" && f.hasDialog && f.plugInNotice == nil)
            let img = CIImage(color: CIColor(red: 1, green: 0, blue: 0)).cropped(to: CGRect(x: 0, y: 0, width: 8, height: 8))
            func px(_ i: CIImage) -> [UInt8] { var b = [UInt8](repeating: 0, count: 4); DocumentRenderer.context.render(i, toBitmap: &b, rowBytes: 4, bounds: CGRect(x: 2, y: 2, width: 1, height: 1), format: .RGBA8, colorSpace: nil); return b }
            var ctx = SmartFilterContext(scale: 0.5, extent: img.extent, bounds: img.extent)
            #expect(PlugInEngine.run(f, img, ctx).map(px) == [0, 255, 0, 255] && runner.values == ["radius": 7])
            runner.fails = "it crashed."
            ctx.lastResult = { _ in CIImage(color: CIColor(red: 0, green: 0, blue: 1)).cropped(to: img.extent) }
            #expect(px(SmartFilterEngine.apply(f, to: img, ctx)) == [0, 0, 255, 255])
            #expect(f.plugInNotice?.contains("crashed") == true)
            // and it isn't started again for every redraw
            let n = runner.rendered
            f["radius"] = 9; _ = SmartFilterEngine.apply(f, to: img, ctx)
            #expect(runner.rendered == n)
        }
    }

    @Test func aBadPictureFromOutsideIsMadeGood() {
        let bad: [Float16] = [.nan, 2, -1, 1, 0.9, 0.2, .infinity, 0.5, 1, 1, 1, .nan] + Array(repeating: 0.25, count: 20)
        let d = ImageUnitHost.clean(bad.withUnsafeBytes { Data($0) })
        let v = d.withUnsafeBytes { Array($0.bindMemory(to: Float16.self)) }
        #expect(Array(v[..<12]) == [0, 1, 0, 1, 0.5, 0.2, 0.5, 0.5, 0, 0, 0, 0] && v[12...].allSatisfy { $0 == 0.25 })
    }
}
