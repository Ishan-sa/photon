import Foundation
import PhotonCore

/// `doc stack-mode` / photon_doc_stack_mode: Layer ▸ Smart Objects ▸ Stack Mode.
enum DocStackTools {
    static let modes: JSON = .array(([nil] + StackMode.allCases).map { .string($0?.cliName ?? "none") })

    static let all: [Tool] = [
        Tool(name: "photon_doc_stack_mode", command: "doc stack-mode",
             summary: "Photoshop's Layer ▸ Smart Objects ▸ Stack Mode: a smart object made of several layers (doc smart-object) shows a statistic of them, per channel, over the layers that aren't transparent at each pixel. median takes people and noise out of several shots of one place, maximum joins light trails, mean smooths noise. Can be changed at any time; none shows the layers as they are. Without mode: says which one is set. doc statistics makes such a stack from files.",
             properties: [
                "doc": DocTools.doc, "layer": DocTools.layer,
                "mode": .object(["type": "string", "description": "none, entropy, kurtosis, maximum, mean, median, minimum, range, skewness, standard-deviation, summation or variance.", "enum": modes]),
             ], required: ["doc", "layer"], positionals: ["doc", "layer", "mode"], aliases: ["stack_mode": "mode"], run: stackMode),
    ]

    /// "none" is nil.
    static func mode(_ s: String) throws -> StackMode? {
        if s.lowercased() == "none" { return nil }
        guard let m = StackMode.named(s) else { throw AgentError.badArgument("“mode” is none, \(StackMode.allCases.map(\.cliName).joined(separator: ", ")).") }
        return m
    }

    static func stackMode(_ a: Arguments) throws -> ToolOutput {
        var d = try DocOperations.open(a)
        let l = try DocOperations.resolve(d.doc, try a.string("layer"))
        guard case .image(var i) = l.content, LayerStack.applies(to: l) else {
            throw AgentError.badArgument("“\(l.name)” isn't a smart object made of layers. Make one with doc smart-object from the layers to stack.")
        }
        if let s = try a.optString("mode") {
            i.stackMode = try mode(s)
            d.doc.update(l.id) { $0.content = .image(i) }
            try DocOperations.save(d)
        }
        return try DocOperations.result(d, ["stackMode": .string(i.stackMode?.cliName ?? "none")], layer: l.id)
    }
}
