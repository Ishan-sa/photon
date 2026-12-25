import Foundation
import PhotonCore

/// `doc trap`: Photoshop's Image ▸ Trap.
enum DocTrapTools {
    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON { DocScriptTools.prop(type, description, extra) }

    static let all: [Tool] = [
        Tool(name: "photon_doc_trap", command: "doc trap",
             summary: "Photoshop's Image ▸ Trap, for a CMYK document going to a press: where two colours meet, the lighter one goes on under the darker by the width, so a plate that shifts leaves no white line. Everything goes under black, yellow under cyan, magenta and black, and pure cyan and pure magenta equally under each other. The layers are flattened; do it last, on a copy. Convert to CMYK first (doc mode --mode cmyk).",
             properties: [
                "doc": DocTools.doc,
                "width": prop("number", "How far (default 1). At most \(Trap.widest) pixels in the end."),
                "units": prop("string", "pixels (default), points or millimeters, by the document's resolution.", ["enum": .array(Trap.Units.allCases.map { .string($0.rawValue) })]),
             ], required: ["doc"], positionals: ["doc", "width"], aliases: [:], run: run),
    ]

    static func run(_ a: Arguments) throws -> ToolOutput {
        var d = try DocOperations.open(a), t = Trap()
        guard d.doc.canvas.isCMYK, !d.doc.canvas.isFlat else { throw AgentError.badArgument("Trap is for CMYK documents; this one is \(d.doc.canvas.modeLabel). Convert it first: doc mode --mode cmyk.") }
        if let w = try a.optDouble("width") { t.width = w }
        if let u = try a.optString("units") {
            guard let x = Trap.Units.allCases.first(where: { $0.rawValue == u.lowercased() || $0.label == u.lowercased() }) ?? ["px": .pixels, "pt": .points, "millimetres": .millimeters][u.lowercased()] else {
                throw AgentError.badArgument("units is \(Trap.Units.allCases.map(\.rawValue).joined(separator: ", ")), not “\(u)”.")
            }
            t.units = x
        }
        if let p = t.problem(ppi: d.doc.canvas.ppi) { throw AgentError.badArgument(p) }
        let n: Int
        do { n = try t.apply(to: &d.doc, renderer: DocumentRenderer(package: d.package)) } catch let e as DocExporter.Failure { throw AgentError.badArgument(e.localizedDescription) }
        try DocOperations.save(d)
        return try DocOperations.result(d, ["widthPixels": .number(Double(t.pixels(ppi: d.doc.canvas.ppi) ?? 0)), "changedPixels": .number(Double(n))])
    }
}
