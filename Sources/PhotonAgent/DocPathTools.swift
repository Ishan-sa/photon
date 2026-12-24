import Foundation
import PhotonCore

/// The Paths panel's Fill Path, Stroke Path, Rename and Duplicate, for `doc path`.
enum DocPathTools {
    static func run(_ action: String, _ a: Arguments, _ d: inout DocOperations.Doc) throws -> (fields: [String: JSON], layer: UUID?) {
        let name = try a.string("name").trimmingCharacters(in: .whitespaces)
        let work = ["work", "work path", "workpath"].contains(name.lowercased())
        let path = try PathSpec.saved(name, in: d.doc)
        func index() -> Int? { d.doc.paths.firstIndex { $0.name == name } ?? d.doc.paths.firstIndex { $0.name.caseInsensitiveCompare(name) == .orderedSame } }
        switch action {
        case "rename":
            let to = (try a.optString("to") ?? "").trimmingCharacters(in: .whitespaces)
            guard !to.isEmpty else { throw AgentError.badArgument("rename needs “to”: the new name.") }
            guard !d.doc.paths.contains(where: { $0.name == to }) else { throw AgentError.badArgument("There's already a path “\(to)”.") }
            if work { d.doc.paths.append(NamedPath(name: to, path: path)); d.doc.workPath = nil } else if let i = index() { d.doc.paths[i].name = to }
            return (["renamed": .string(name), "to": .string(to)], nil)
        case "duplicate":
            guard !work, let i = index() else { throw AgentError.badArgument("The Work Path can't be duplicated: rename it first, which saves it.") }
            let base = "\(d.doc.paths[i].name) copy"
            var copy = base, n = 2
            while d.doc.paths.contains(where: { $0.name == copy }) { copy = "\(base) \(n)"; n += 1 }
            d.doc.paths.insert(NamedPath(name: copy, path: path), at: i + 1)
            return (["duplicated": .string(name), "as": .string(copy)], nil)
        default:
            let color = try a.optString("color").map { try DocOperations.color($0) } ?? .black
            var opacity = try a.optDouble("opacity") ?? 1
            if opacity > 1 { opacity /= 100 }
            try Operations.checkRange("opacity", opacity, 0...1)
            let active = try a.optString("layer").map { try DocOperations.resolve(d.doc, $0).id } ?? d.doc.layers.last?.id
            var made: UUID?
            if action == "fill" { made = PathEditing.fill(path, color: color, opacity: opacity, active: active, in: &d.doc) } else {
                let size = try DocRetouchTools.number(a, "size", 60, 1...5000), hard = try DocRetouchTools.number(a, "hardness", 50, 0...100) / 100
                let held = try BrushTools.held(a, size: size)
                made = PathEditing.stroke(path, color: color, size: held?.tip.diameter ?? size, hardness: held?.tip.hardness ?? hard, opacity: opacity, flow: 1,
                                          brush: try BrushTools.mark(held, .brush, a, in: d), active: active, in: &d.doc)
            }
            guard let made else { throw AgentError.badArgument("“\(name)” has nothing to \(action).") }
            return ([action == "fill" ? "filledPath" : "strokedPath": .string(name)], made)
        }
    }
}
