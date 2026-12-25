import Foundation
import Testing
@testable import PhotonAgent
@testable import PhotonCore

/// `doc variables`: a listing's cards from a spreadsheet, from the command line.
@Suite struct DocVariablesToolsTests {
    init() { _ = Sandbox.ready }

    func cli(_ argv: [String]) async throws -> JSON {
        let (tool, args) = try CLI.parse(argv)
        return try await tool.call(args).json
    }
    func names(_ j: JSON, _ k: String) -> [String] { j[k]?.array?.compactMap { ($0["name"]?.string ?? $0.string).map { URL(fileURLWithPath: $0).lastPathComponent } } ?? [] }

    @Test func cardsFromASpreadsheet() async throws {
        let dir = Sandbox.dir(), doc = dir.appendingPathComponent("Card.photon").path, first = Sandbox.photo(dir, "first.jpg", w: 120, h: 80)
        Sandbox.photo(dir, "maple.jpg", w: 90, h: 90); Sandbox.photo(dir, "oak.jpg", w: 200, h: 80)
        _ = try await cli(["doc", "new", doc, "--width", "400", "--height", "300"])
        _ = try await cli(["doc", "add-layer", doc, "--image", first.path, "--name", "Photo"])
        _ = try await cli(["doc", "add-layer", doc, "--text", "Address", "--size", "20", "--name", "Address"])
        _ = try await cli(["doc", "add-layer", doc, "--text", "Price", "--size", "20", "--name", "Price"])
        await #expect(throws: AgentError.self) { try await cli(["doc", "variables", "add", doc]) }                        // no variables yet
        await #expect(throws: AgentError.self) { try await cli(["doc", "variables", "define", doc, "--layer", "Photo", "--text", "x"]) }
        await #expect(throws: AgentError.self) { try await cli(["doc", "variables", "define", doc, "--layer", "Price", "--text", "two words"]) }
        var r = try await cli(["doc", "variables", "define", doc, "--layer", "Photo", "--pixels", "photo", "--visibility", "show", "--method", "fill", "--align", "top-left", "--clip"])
        #expect(r["variables"]?.array?.contains { $0["name"] == "photo" && $0["method"] == "fill" && $0["align"] == "top-left" && $0["clip"] == true } == true)
        _ = try await cli(["doc", "variables", "define", doc, "--layer", "Address", "--text", "address"])
        r = try await cli(["doc", "variables", "define", doc, "--layer", "Price", "--text", "price"])
        #expect(Set(names(r, "variables")) == ["photo", "show", "address", "price"])

        let csv = dir.appendingPathComponent("listings.csv")
        try "listing,address,price,photo,show\nMaple,\"12 Maple Way, Faketown\",\"$899,000\",maple.jpg,true\nOak,9 Oak Row,\"$1,250,000\",oak.jpg,false\n".write(to: csv, atomically: true, encoding: .utf8)
        await #expect(throws: AgentError.self) { try await cli(["doc", "variables", "import", doc, csv.path]) }            // “listing” is no variable
        r = try await cli(["doc", "variables", "import", doc, csv.path, "--first-column"])
        #expect(r["imported"] == 2 && names(r, "dataSets") == ["Maple", "Oak"])
        r = try await cli(["doc", "variables", "apply", doc, "--data-set", "Maple"])
        #expect(r["dataSets"]?.array?.first?["applied"] == true)
        let d = try DocumentPackage(directory: URL(fileURLWithPath: doc)).read()
        #expect(d.allLayers.contains { if case .text(let t) = $0.content { return t.plainText == "$899,000" }; return false })
        #expect(d.allLayers.contains { if case .image(let i) = $0.content { return i.originalName == "maple.jpg" }; return false })

        r = try await cli(["doc", "variables", "export", doc, "--out", dir.appendingPathComponent("cards").path])
        #expect(names(r, "files") == ["Card_Maple.psd", "Card_Oak.psd"])
        r = try await cli(["doc", "variables", "export", doc, "--out", dir.appendingPathComponent("cards").path, "--data-set", "#2", "--naming", "Data Set Name", "--naming", "-", "--naming", "3 Digit Serial Number", "--serial", "12"])
        #expect(names(r, "files") == ["Oak-012.psd"])
        await #expect(throws: AgentError.self) { try await cli(["doc", "variables", "export", doc]) }                       // no folder

        // by hand
        r = try await cli(["doc", "variables", "add", doc, "--name", "Elm", "--values", "address=1 Elm = 1", "--values", "show=false"])
        #expect(names(r, "dataSets") == ["Maple", "Oak", "Elm"] && r["dataSets"]?.array?[2]["values"]?["price"] == "$899,000" && r["dataSets"]?.array?[2]["values"]?["address"] == "1 Elm = 1")
        r = try await Sandbox.call("photon_doc_variables", ["action": "set", "doc": .string(doc), "data_set": "Elm", "values": ["price": 5, "show": true]])
        #expect(r["dataSets"]?.array?[2]["values"]?["price"] == "5" && r["dataSets"]?.array?[2]["values"]?["show"] == "true")
        for bad in [["set", doc, "--data-set", "Elm", "--values", "nope=1"], ["set", doc, "--data-set", "Elm", "--values", "show=maybe"], ["set", doc, "--data-set", "Ash", "--name", "x"], ["apply", doc], ["what", doc], ["list", doc, csv.path]] {
            await #expect(throws: AgentError.self, "\(bad)") { try await cli(["doc", "variables"] + bad) }
        }
        r = try await cli(["doc", "variables", "delete", doc, "--data-set", "#1", "--data-set", "Elm"])
        #expect(names(r, "dataSets") == ["Oak"])
        r = try await cli(["doc", "variables", "define", doc, "--layer", "Photo", "--visibility", "none"])
        #expect(!names(r, "variables").contains("show"))
    }

    @Test func notInFlatModes() async throws {
        let dir = Sandbox.dir(), doc = dir.appendingPathComponent("b.photon").path
        _ = try await cli(["doc", "new", doc, "--from", Sandbox.photo(dir).path])
        _ = try await cli(["doc", "mode", doc, "--mode", "grayscale"])
        _ = try await cli(["doc", "mode", doc, "--mode", "bitmap"])
        await #expect(throws: AgentError.self) { try await cli(["doc", "variables", "define", doc, "--layer", "#1", "--visibility", "x"]) }
    }
}
