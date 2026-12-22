import Foundation
import Testing
@testable import PhotonAgent
@testable import PhotonCore

/// `doc contact-sheet`: Photoshop's Contact Sheet II from the command line and MCP.
@Suite struct DocContactSheetToolsTests {
    init() { _ = Sandbox.ready }

    func cli(_ argv: [String]) async throws -> JSON {
        let (tool, args) = try CLI.parse(argv)
        return try await tool.call(args).json
    }

    @Test func pagesNamesAndLayers() async throws {
        let dir = Sandbox.dir(), shoot = dir.appendingPathComponent("shoot", isDirectory: true)
        try FileManager.default.createDirectory(at: shoot, withIntermediateDirectories: true)
        for n in 1...3 { _ = Sandbox.photo(shoot, "p\(n).jpg") }
        try Data("x".utf8).write(to: shoot.appendingPathComponent("p4.jpg"))
        let small = ["--width", "300", "--height", "200", "--units", "px", "--ppi", "72", "--columns", "2", "--rows", "1", "--size", "8"]
        let before = try FileManager.default.contentsOfDirectory(atPath: shoot.path).sorted()

        // more than one page: numbered; the picture that can't be read is named
        var r = try await cli(["doc", "contact-sheet", dir.appendingPathComponent("sheet").path, shoot.path, "--layers"] + small)
        #expect(r["pages"]?.array?.compactMap { $0["doc"]?.string.map { URL(fileURLWithPath: $0).lastPathComponent } } == ["sheet-001.photon", "sheet-002.photon"])
        #expect(r["photos"] == 3 && r["leftOut"]?.array?.count == 1)
        let info = try await cli(["doc", "info", dir.appendingPathComponent("sheet-001.photon").path])
        #expect(info["canvas"]?["width"] == 300 && info["layers"]?.array?.count == 5)
        #expect(try FileManager.default.contentsOfDirectory(atPath: shoot.path).sorted() == before)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).allSatisfy { !$0.hasPrefix(".contact") })

        // one page: the name given, flattened; an existing one is not written over
        let one = dir.appendingPathComponent("one.photon").path, photo = shoot.appendingPathComponent("p1.jpg").path
        r = try await cli(["doc", "contact-sheet", one, photo] + small)
        #expect(r["pages"]?.array?.first?["doc"]?.string == one && r["flattened"] == true)
        await #expect(throws: AgentError.self) { try await cli(["doc", "contact-sheet", one, photo] + small) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "contact-sheet", one, one, "--replace"] + small) }
        #expect(DocumentPackage.isDocument(URL(fileURLWithPath: one)))
    }

    @Test func settings() async throws {
        func s(_ v: [String]) throws -> ContactSheet { try DocContactSheetTools.sheet(try Arguments(CLI.parse(["doc", "contact-sheet", "x", "y"] + v).1)) }
        #expect(try s([]) == ContactSheet())
        let a4 = try s(["--width", "21", "--height", "29.7", "--units", "cm", "--horizontal", "0.5", "--place", "down", "--no-caption", "--rotate"])
        #expect(a4.width == 2480 && a4.height == 3508 && !a4.autoSpacing && abs(a4.horizontal - 59.06) < 0.01 && a4.vertical == a4.horizontal)
        #expect(a4.order == .down && !a4.caption && a4.rotate)
        #expect(try s(["--ppi", "150"]).width == 1200)
        for bad in [["--columns", "0"], ["--units", "ft"], ["--width", "900"], ["--columns", "100", "--ppi", "72"], ["--font", "No Such Font"], ["--place", "up"]] {
            #expect(throws: AgentError.self, "\(bad)") { try s(bad) }
        }
    }
}
