import Foundation
import PhotonCore

/// `doc photomerge` / photon_doc_photomerge: File ▸ Automate ▸ Photomerge.
enum DocPhotomergeTools {
    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON { DocAutoAlignTools.prop(type, description, extra) }

    static let all: [Tool] = [
        Tool(name: "photon_doc_photomerge", command: "doc photomerge",
             summary: "Photoshop's File ▸ Automate ▸ Photomerge: overlapping photos into one new panorama document, a layer per photo, lined up and masked so that the edges don't show. The photos aren't touched; their Photon edits count. They need to overlap by about 40%. A photo that doesn't belong stays as a hidden layer (listed in “notAligned”). For one merged DNG instead of layers use photo-merge.",
             properties: [
                "doc": prop("string", "Where to save the new document (.photon is added if missing)."),
                "photos": prop(["array", "string"], "Two or more photos, .photon, PSD or PSB files, or folders of them.", ["items": ["type": "string"]]),
                "layout": prop("string", "auto (default), perspective, cylindrical, spherical, collage or reposition.", ["enum": .array(AutoAlign.Projection.allCases.map { .string($0.rawValue) })]),
                "no_blend": prop("boolean", "Without Blend Images Together: the layers are lined up and get no masks."),
                "fill": prop("boolean", "Content-Aware Fill Transparent Areas: a merged layer on top with the ragged edges filled."),
                "replace": prop("boolean", "Start over if the document exists (the old one goes to the Trash)."),
             ], required: ["doc", "photos"], positionals: ["doc", "photos"], aliases: ["photo": "photos", "folder": "photos", "projection": "layout"], run: run),
    ]

    static func run(_ a: Arguments) throws -> ToolOutput {
        var o = Photomerge.Options()
        if let l = try a.optString("layout") {
            guard let v = AutoAlign.Projection(rawValue: l.lowercased()) else { throw AgentError.badArgument("“layout” is auto, perspective, cylindrical, spherical, collage or reposition.") }
            o.layout = v
        }
        o.blend = try !a.bool("no_blend"); o.fill = try a.bool("fill")
        return try DocLoadStackTools.make(a) { photos, package in
            try Photomerge.make(photos, options: o, package: package, progress: { _ in !Task.isCancelled })
        }
    }
}
