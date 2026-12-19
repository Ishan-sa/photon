import Foundation
import PhotonCore

/// `photon-cli doc link-layers <doc> [layers…] [--unlink] [--disable] [--enable] [--select]` and the
/// `photon_doc_link_layers` MCP tool: Photoshop's Layer ▸ Link Layers / Unlink Layers and the
/// link icon's ⇧-click (the link off for one layer). Linked layers move and transform together.
enum DocLinkTools {
    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON {
        var o = extra
        o["type"] = type
        o["description"] = .string(description)
        return .object(o)
    }

    static let all: [Tool] = [
        Tool(name: "photon_doc_link_layers", command: "doc link-layers",
             summary: """
             Layer ▸ Link Layers: the given layers (two or more) share a link, so moving or transforming one moves them all (as Photoshop's linked layers; doc transform and the app's Move tool and Free Transform carry them). unlink: the layers leave their links (Layer ▸ Unlink Layers). disable / enable: turn one layer's link off or back on (Photoshop's ⇧-click on the link icon; a red X). select: lists the layers linked to the given ones (Layer ▸ Select Linked Layers). No layers: lists the document's links. Saved in the .photon and in PSD copies (Photoshop's linked layers).
             """,
             properties: [
                "doc": DocTools.doc, "layers": DocTools.layers,
                "unlink": prop("boolean", "Unlink the layers instead."),
                "disable": prop("boolean", "Turn the layers' links off (they stay in the link)."),
                "enable": prop("boolean", "Turn the layers' links back on."),
                "select": prop("boolean", "Just list the layers linked to these (Select Linked Layers)."),
             ], required: ["doc"], positionals: ["doc", "layers"], aliases: ["layer": "layers"], run: run),
    ]

    static func run(_ a: Arguments) throws -> ToolOutput {
        var d = try DocOperations.open(a)
        let ls = try a.strings("layers").map { try DocOperations.resolve(d.doc, $0) }
        let ids = ls.map(\.id)
        var o: [String: JSON] = [:]
        if try a.bool("select") {
            guard !ids.isEmpty else { throw AgentError.badArgument("select needs a layer.") }
            let linked = d.doc.withLinked(ids)
            o["selected"] = .array(linked.compactMap { d.doc.layer($0).map { .string($0.name) } })
        } else if try a.bool("unlink") {
            guard !ids.isEmpty else { throw AgentError.badArgument("unlink needs the layers to unlink.") }
            d.doc.unlink(ids)
            try DocOperations.save(d)
        } else if try a.bool("disable") || a.bool("enable") {
            let off = try a.bool("disable")
            for l in ls {
                guard l.link != nil else { throw AgentError.badArgument("“\(l.name)” isn't linked.") }
                d.doc.update(l.id) { $0.linkDisabled = off }
            }
            try DocOperations.save(d)
        } else if !ids.isEmpty {
            guard Set(ids).count >= 2 else { throw AgentError.badArgument("Link Layers needs two or more layers.") }
            d.doc.link(ids)
            try DocOperations.save(d)
        }
        o["links"] = .array(d.doc.linkGroups.map { g in
            .array(g.compactMap { id in d.doc.layer(id).map { l in l.linkDisabled ? .string(l.name + " (off)") : .string(l.name) } })
        })
        return try DocOperations.result(d, o)
    }
}
