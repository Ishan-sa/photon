import Foundation
import PhotonCore

/// `doc library` (and its MCP tool): the Styles, Gradients, Patterns and Shapes panels' saved
/// presets: list, use, save, rename and delete them, in the same files the app keeps.
enum DocLibraryTools {
    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON {
        var o = extra
        o["type"] = type
        o["description"] = .string(description)
        return .object(o)
    }

    static let all: [Tool] = [
        Tool(name: "photon_doc_library", command: "doc library",
             summary: "The saved presets of Compose's panels: kind style (layer styles), gradient, pattern or shape. list: their names, the built-ins first. apply: puts a style or gradient preset on a layer (a gradient on a Gradient or other fill layer; add keeps the layer's styles too). save: a layer's style, with its blending options, or its gradient, as a preset. rename and delete: your own only. Gradients can be in groups: save with group puts it in one, move to another (made if it isn't there; no group: out of them), and rename or delete with only a group act on the group and, for delete, what's in it. import and export: gradients from and to a Photoshop .grd file (file; export takes a group or a name, default all of yours). Patterns are defined with doc patterns and used with doc add-layer pattern; shapes with doc define-shape and doc custom-shape.",
             properties: [
                "kind": prop("string", "style, gradient, pattern or shape.", ["enum": ["style", "gradient", "pattern", "shape"]]),
                "action": prop("string", "list (default), apply, save, rename, move, import, export (these three for gradients) or delete.", ["enum": ["list", "apply", "save", "rename", "move", "import", "export", "delete"]]),
                "file": prop("string", "import, export: the .grd file (Photoshop's gradients; versions 3 and 5 are read, 5 written)."),
                "name": prop("string", "The preset's name (any case)."), "to": prop("string", "rename: the new name."),
                "group": prop("string", "Gradients: the group to save in, move to, rename or delete."),
                "doc": prop("string", "apply, save: the document."), "layer": prop("string", "apply, save: the layer (id, exact name or #n)."),
                "add": prop("boolean", "apply a style: add to the layer's styles instead of replacing them (⇧-click)."),
             ], required: ["kind"], positionals: ["kind", "action", "name"], aliases: [:], run: run),
    ]

    static func run(_ a: Arguments) throws -> ToolOutput {
        let kind = try a.string("kind").lowercased(), action = (try a.optString("action") ?? "list").lowercased()
        guard ["style", "gradient", "pattern", "shape"].contains(kind) else { throw AgentError.badArgument("“kind” is style, gradient, pattern or shape.") }
        guard ["list", "apply", "save", "rename", "move", "import", "export", "delete"].contains(action) else { throw AgentError.badArgument("“action” is list, apply, save, rename, move, import, export or delete.") }
        let group = try a.optString("group")?.trimmingCharacters(in: .whitespaces)
        guard kind == "gradient" || group == nil && action != "move" else { throw AgentError.badArgument("Only gradients have groups here.") }
        func names() -> (builtIn: [String], own: [String]) {
            switch kind {
            case "style": (StylePreset.builtIn.map(\.name), StylePresetLibrary.shared.saved.map(\.name))
            case "gradient": (GradientPreset.builtIn().map(\.name), GradientPresetLibrary.shared.saved.map(\.name))
            case "pattern": (BuiltInPattern.allCases.map(\.rawValue), PatternLibrary.shared.entries.map(\.name))
            default: (CustomShapes.builtIns.map(\.name), CustomShapeLibrary.shared.defined.map(\.name))
            }
        }
        func answer(_ o: [String: JSON]) -> ToolOutput {
            let n = names()
            var o = o.merging(["kind": .string(kind), "builtIn": .array(n.builtIn.map { .string($0) }), "yours": .array(n.own.map { .string($0) })]) { x, _ in x }
            if kind == "gradient" {
                let l = GradientPresetLibrary.shared, saved = l.saved
                o["groups"] = .array(l.groups.map { g in ["name": .string(g), "gradients": .array(saved.filter { $0.group == g }.map { .string($0.name) })] })
            }
            return ToolOutput(.object(o))
        }
        if action == "list" { return answer([:]) }
        if action == "import" || action == "export" {
            guard kind == "gradient" else { throw AgentError.badArgument("Only gradients come and go as files here.\(kind == "pattern" ? "" : " (Styles and shapes stay in Photon.)")") }
            let url = Operations.path(try a.string(a.has("file") ? "file" : "name")), l = GradientPresetLibrary.shared
            if action == "import" {
                guard FileManager.default.fileExists(atPath: url.path) else { throw AgentError.notFound("No file at \(url.path).") }
                let c = try l.importFile(url)
                var o: [String: JSON] = ["imported": .number(Double(c.gradients.count)), "version": .number(Double(c.version)), "file": .string(url.path)]
                if let s = c.summary { o["note"] = .string(s) }
                return answer(o)
            }
            guard url.pathExtension.lowercased() == "grd" else { throw AgentError.badArgument("Name the file .grd.") }
            var list = l.saved
            if a.has("file"), let n = try a.optString("name") {
                list = (GradientPreset.builtIn() + list).filter { $0.name.caseInsensitiveCompare(n) == .orderedSame }
                if list.isEmpty { throw AgentError.notFound("No gradient “\(n)”.") }
            }
            if let group { list = list.filter { $0.group?.caseInsensitiveCompare(group) == .orderedSame } }
            guard !list.isEmpty else { throw AgentError.badArgument(group.map { "No gradients in “\($0)”." } ?? "There are no gradients of yours to export; name a built-in one to export it.") }
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try GradientFile.write(list, to: url)
            return ToolOutput(["exported": .number(Double(list.count)), "file": .string(url.path)])
        }
        if let group, !a.has("name"), action == "rename" || action == "delete" {
            let l = GradientPresetLibrary.shared
            guard let g = l.groups.first(where: { $0.caseInsensitiveCompare(group) == .orderedSame }) else { throw AgentError.notFound("No group “\(group)”. There are: \(l.groups.joined(separator: ", ")).") }
            if action == "delete" { try l.removeGroup(g); return answer(["deleted": .string(g)]) }
            let to = (try a.optString("to") ?? "").trimmingCharacters(in: .whitespaces)
            guard !to.isEmpty else { throw AgentError.badArgument("rename needs “to”: the new name.") }
            try l.renameGroup(g, to: to)
            return answer(["renamed": .string(g), "to": .string(to)])
        }
        let name = try a.string("name").trimmingCharacters(in: .whitespaces)
        let same: (String) -> Bool = { $0.caseInsensitiveCompare(name) == .orderedSame }
        func missing() -> AgentError {
            let n = names()
            return .notFound("No \(kind) “\(name)”. There are: \((n.builtIn + n.own).joined(separator: ", ")).")
        }
        /// One of the user's, for rename and delete.
        func own() throws -> String {
            let n = names()
            if let x = n.own.first(where: same) { return x }
            if n.builtIn.contains(where: same) { throw AgentError.badArgument("“\(name)” is built into Photon and can't be changed.") }
            throw missing()
        }
        switch action {
        case "delete":
            let n = try own()
            switch kind {
            case "style": if let p = StylePresetLibrary.shared.saved.first(where: { $0.name == n }) { try StylePresetLibrary.shared.remove(p.id) }
            case "gradient": try GradientPresetLibrary.shared.remove(n)
            case "pattern": if let p = PatternLibrary.shared.entries.first(where: { $0.name == n }) { try PatternLibrary.shared.remove(p.id) }
            default: if let p = CustomShapeLibrary.shared.defined.first(where: { $0.name == n }) { try CustomShapeLibrary.shared.remove(p.id) }
            }
            return answer(["deleted": .string(n)])
        case "move":
            let n = try own()
            try GradientPresetLibrary.shared.move(n, to: group?.isEmpty == false ? group : nil)
            return answer(["moved": .string(n)])
        case "rename":
            let n = try own(), to = (try a.optString("to") ?? "").trimmingCharacters(in: .whitespaces), all = names()
            guard !to.isEmpty else { throw AgentError.badArgument("rename needs “to”: the new name.") }
            guard !(all.builtIn + all.own).contains(where: { $0 != n && $0.caseInsensitiveCompare(to) == .orderedSame }) else { throw AgentError.badArgument("There's already a \(kind) “\(to)”.") }
            switch kind {
            case "style": if let p = StylePresetLibrary.shared.saved.first(where: { $0.name == n }) { try StylePresetLibrary.shared.rename(p.id, to: to) }
            case "gradient":
                try GradientPresetLibrary.shared.rename(n, to: to)
            case "pattern": if let p = PatternLibrary.shared.entries.first(where: { $0.name == n }) { try PatternLibrary.shared.rename(p.id, to: to) }
            default: if let p = CustomShapeLibrary.shared.defined.first(where: { $0.name == n }) { try CustomShapeLibrary.shared.rename(p.id, to: to) }
            }
            return answer(["renamed": .string(n), "to": .string(to)])
        default: break
        }
        guard kind == "style" || kind == "gradient" else {
            throw AgentError.badArgument(kind == "pattern" ? "Define a pattern with doc patterns define, and use one with doc add-layer pattern, doc set pattern= or doc area fill."
                                                           : "Define a shape with doc define-shape, and draw one with doc custom-shape.")
        }
        guard a.has("doc"), a.has("layer") else { throw AgentError.badArgument("\(action) needs the doc and the layer.") }
        var d = try DocOperations.open(a)
        let l = try DocOperations.resolve(d.doc, try a.string("layer"))
        if action == "save" {
            let n = names()
            guard !(n.builtIn + n.own).contains(where: same) else { throw AgentError.badArgument("There's already a \(kind) “\(name)”: choose another name, or delete it first.") }
            if kind == "style" { try StylePresetLibrary.shared.add(StylePreset(name: name, from: l)) } else {
                guard case .fill(let f) = l.content, case .gradient(let g) = f.kind else { throw AgentError.badArgument("“\(l.name)” isn't a Gradient fill layer.") }
                if let group, !group.isEmpty { try GradientPresetLibrary.shared.addGroup(group) }
                try GradientPresetLibrary.shared.add(GradientPreset(name, g, group: group?.isEmpty == false ? group : nil))
            }
            return answer(["saved": .string(name), "from": .string(l.name)])
        }
        var x = l
        if kind == "style" {
            guard let p = StylePresetLibrary.shared.find(name) else { throw missing() }
            if case .adjustment = l.content { throw AgentError.badArgument("Adjustment layers take no layer styles (as in Photoshop).") }
            if l.isBackground { throw AgentError.badArgument("The Background layer takes no styles; make it a normal layer first (doc set <doc> \"\(l.name)\" isBackground=false).") }
            p.apply(to: &x, add: try a.bool("add"))
        } else {
            guard case .fill(let f) = l.content else { throw AgentError.badArgument("“\(l.name)” is a \(l.kindLabel.lowercased()): a gradient preset goes on a fill layer (doc add-layer gradient).") }
            guard let p = (GradientPreset.builtIn() + GradientPresetLibrary.shared.saved).last(where: { same($0.name) }) else { throw missing() }
            var g = p.gradient
            // the colours come from the preset, the way they're laid out stays
            if case .gradient(let now) = f.kind { g.style = now.style; g.angle = now.angle; g.scale = now.scale; g.reverse = now.reverse }
            x.content = .fill(FillContent(.gradient(g)))
        }
        d.doc.update(l.id) { $0 = x }
        try DocOperations.save(d)
        return try DocOperations.result(d, ["applied": .string(name), "kind": .string(kind)], layer: l.id)
    }
}
