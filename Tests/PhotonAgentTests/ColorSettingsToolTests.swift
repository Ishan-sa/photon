import Foundation
import Testing
@testable import PhotonAgent
@testable import PhotonCore

/// `doc color-settings`. On a file of its own: the shared one changes how other tests' documents are drawn.
@Suite struct ColorSettingsToolTests {
    init() { _ = Sandbox.ready }

    private func run(_ argv: [String], _ file: URL) throws -> JSON {
        let (tool, args) = try CLI.parse(["doc", "color-settings"] + argv)
        #expect(tool.name == "photon_doc_color_settings")
        return try ColorSettingsTool.run(Arguments(args), file: file).json
    }

    @Test func itShowsAndSetsBoth() throws {
        let f = Sandbox.dir().appendingPathComponent("Color Settings.json")
        let first = try run([], f)
        #expect(first["blendRGBColorsUsingGamma"]?["on"]?.bool == false && first["blendTextColorsUsingGamma"]?["gamma"]?.number == 1.45 && first["changed"]?.bool == false)
        #expect(!FileManager.default.fileExists(atPath: f.path), "showing writes nothing")
        _ = try run(["--blend-rgb-gamma", "1.8", "--blend-text-gamma", "off"], f)
        #expect(ColorBlending.load(f) == ColorBlending(blendsRGB: true, rgbGamma: 1.8, blendsText: false))
        _ = try run(["--blend-rgb-gamma", "off", "--blend-text-gamma", "on"], f)
        #expect(ColorBlending.load(f) == ColorBlending(rgbGamma: 1.8), "the gamma is remembered")
        for bad in ["3", "0.5", "loud"] { #expect(throws: AgentError.self) { try run(["--blend-rgb-gamma", bad], f) } }
    }
}
