import Foundation
import PhotonCore

/// `doc note` and `doc count`: Photoshop's Note and Count tools.
enum DocNoteTools {
    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON {
        var o = extra
        o["type"] = type
        o["description"] = .string(description)
        return .object(o)
    }

    static let noteActions = ["list", "add", "set", "delete", "clear"]
    static let countActions = ["list", "add", "move", "delete", "clear", "add-group", "set-group", "delete-group"]

    static let all: [Tool] = [
        Tool(name: "photon_doc_note", command: "doc note",
             summary: "Notes pinned to a spot of a document (Photoshop's Note tool); they never print or export. action add: at [x, y] in canvas px, with text, author and color. set: change the note's text, author, color or place. delete: one or several. clear: every note. list: them all, numbered from 1.",
             properties: [
                "action": prop("string", noteActions.joined(separator: ", ") + ".", ["enum": .array(noteActions.map { .string($0) })]),
                "doc": DocTools.doc,
                "note": prop(["array", "integer"], "set, delete: the note's number, as list shows it (delete takes several).", ["items": ["type": "integer"]]),
                "at": prop(["array", "string"], "add, set: where, as x,y in canvas px.", ["items": ["type": "number"]]),
                "text": prop("string", "add, set: what it says."),
                "author": prop("string", "add, set: whose it is."),
                "color": prop("string", "add, set: its colour, as #rrggbb (default yellow)."),
             ], required: ["action", "doc"], positionals: ["action", "doc", "note"], aliases: [:], run: note),
        Tool(name: "photon_doc_count", command: "doc count",
             summary: "Numbered markers in groups, for counting things in a picture (Photoshop's Count tool); they never print or export. action add: markers at the points given (x,y in canvas px; several as x,y/x,y/…), in `group` or the one used last (made if there is none). move: marker n to one point. delete: marker n; the rest are numbered anew. clear: the group's markers. add-group, set-group (name, color, marker_size, label_size, visible), delete-group. list: every group with its markers and how many.",
             properties: [
                "action": prop("string", countActions.joined(separator: ", ") + ".", ["enum": .array(countActions.map { .string($0) })]),
                "doc": DocTools.doc,
                "at": prop(["array", "string"], "add, move: points as \"x,y/x,y\" or [[x, y], …], canvas px."),
                "marker": prop("integer", "move, delete: its number in the group, from 1."),
                "group": prop("string", "The group's name or #n (default: the one used last)."),
                "name": prop("string", "add-group, set-group: its name (default Count Group N)."),
                "color": prop("string", "add-group, set-group: its colour, as #rrggbb."),
                "marker_size": prop("number", "add-group, set-group: the dots' size, 1–10 (default 2)."),
                "label_size": prop("number", "add-group, set-group: the numbers' size, 8–72 (default 12)."),
                "visible": prop("boolean", "set-group: whether it shows."),
             ], required: ["action", "doc"], positionals: ["action", "doc", "at"], aliases: [:], run: count),
    ]

    private static func hex(_ c: RGB) -> JSON {
        .string("#" + [c.r, c.g, c.b].map { String(format: "%02x", Int((min(max($0, 0), 1) * 255).rounded())) }.joined())
    }

    /// "10,20/30,40", ["10,20", "30,40"], [10, 20] or [[10, 20], [30, 40]].
    static func points(_ a: Arguments, _ key: String = "at") throws -> [CGPoint] {
        guard let v = a.raw[key], !v.isNull else { throw AgentError.badArgument("\(key) says where: x,y in canvas px.") }
        var pairs: [[Double]] = []
        func text(_ s: String) throws {
            for w in s.split(separator: "/") {
                let n = w.split(whereSeparator: { ", ".contains($0) }).map { Double($0) }
                guard n.count == 2, let x = n[0], let y = n[1] else { throw AgentError.badArgument("“\(w)” isn't a point: x,y in canvas px.") }
                pairs.append([x, y])
            }
        }
        if let s = v.string { try text(s) } else if case .array(let items) = v {
            if items.allSatisfy({ $0.number != nil }) { pairs = [items.compactMap(\.number)] } else {
                for i in items { if let s = i.string { try text(s) } else { pairs.append(try a.numbers(i, key)) } }
            }
        }
        guard !pairs.isEmpty, pairs.allSatisfy({ $0.count == 2 && $0.allSatisfy(\.isFinite) }) else { throw AgentError.badArgument("\(key) says where: x,y in canvas px.") }
        return pairs.map { CGPoint(x: $0[0], y: $0[1]) }
    }

    private static func inside(_ p: [CGPoint], _ d: PhotonDocument) throws {
        for q in p where q.x < 0 || q.y < 0 || q.x > d.size.width || q.y > d.size.height {
            throw AgentError.badArgument("\(q.x),\(q.y) is outside the canvas (\(d.canvas.width) × \(d.canvas.height)).")
        }
    }

    static func note(_ a: Arguments) throws -> ToolOutput {
        let action = try a.string("action").lowercased()
        var d = try DocOperations.open(a)
        func done(save: Bool = true) throws -> ToolOutput {
            if save { try DocOperations.save(d) }
            return try DocOperations.result(d, ["notes": .array(d.doc.notes.enumerated().map { i, n in
                ["n": .number(Double(i + 1)), "x": .number(n.x), "y": .number(n.y), "text": .string(n.text), "author": .string(n.author), "color": hex(n.color)]
            })])
        }
        func refs() throws -> [Int] {
            guard let v = a.raw["note"], !v.isNull else { throw AgentError.badArgument("\(action) needs the note's number, as list shows it.") }
            return try a.numbers(v, "note").map { n in
                guard n == n.rounded(), n >= 1, n <= Double(d.doc.notes.count) else { throw AgentError.notFound("There's no note \(Int(exactly: n).map(String.init) ?? String(n)); the document has \(d.doc.notes.count).") }
                return Int(n) - 1
            }
        }
        func edit(_ n: inout DocNote) throws {
            if a.has("at") {
                let p = try points(a)
                guard p.count == 1 else { throw AgentError.badArgument("A note has one place: at x,y.") }
                try inside(p, d.doc)
                n.point = p[0]
            }
            if let t = try a.optString("text") { n.text = t }
            if let t = try a.optString("author") { n.author = t }
            if let c = try a.optString("color") { n.color = try DocOperations.color(c) }
        }
        switch action {
        case "list": return try done(save: false)
        case "add":
            _ = try points(a)
            var n = DocNote(.zero)
            try edit(&n)
            d.doc.notes.append(n)
        case "set":
            let r = try refs()
            guard r.count == 1 else { throw AgentError.badArgument("set changes one note at a time.") }
            guard ["at", "text", "author", "color"].contains(where: a.has) else { throw AgentError.badArgument("set needs text, author, color or at.") }
            var n = d.doc.notes[r[0]]
            try edit(&n)
            d.doc.notes[r[0]] = n
        case "delete":
            let r = Set(try refs())
            d.doc.notes = d.doc.notes.enumerated().filter { !r.contains($0.offset) }.map(\.element)
        case "clear": d.doc.notes = []
        default: throw AgentError.badArgument("action is \(noteActions.joined(separator: ", ")), not “\(action)”.")
        }
        return try done()
    }

    static func count(_ a: Arguments) throws -> ToolOutput {
        let action = try a.string("action").lowercased()
        var d = try DocOperations.open(a)
        func done(save: Bool = true) throws -> ToolOutput {
            if save { try DocOperations.save(d) }
            let active = d.doc.activeCountGroup?.id
            return try DocOperations.result(d, ["total": .number(Double(d.doc.counts.reduce(0) { $0 + $1.markers.count })), "groups": .array(d.doc.counts.map { g in
                ["name": .string(g.name), "count": .number(Double(g.markers.count)), "active": .bool(g.id == active), "visible": .bool(g.visible), "color": hex(g.color),
                 "markerSize": .number(g.markerSize), "labelSize": .number(g.labelSize), "markers": .array(g.markers.map { [.number($0.x), .number($0.y)] })]
            })])
        }
        func group() throws -> CountGroup? {
            guard let r = try a.optString("group") else { return d.doc.activeCountGroup }
            if r.hasPrefix("#"), let n = Int(r.dropFirst()), d.doc.counts.indices.contains(n - 1) { return d.doc.counts[n - 1] }
            let named = d.doc.counts.filter { $0.name == r }
            if named.count > 1 { throw AgentError.badArgument("\(named.count) count groups are called “\(r)”; use #n.") }
            guard let g = named.first else {
                throw AgentError.notFound("No count group “\(r)”. " + (d.doc.counts.isEmpty ? "The document has none (doc count add-group)." : "It has: \(d.doc.counts.map(\.name).joined(separator: ", ")).") )
            }
            return g
        }
        func some() throws -> CountGroup {
            guard let g = try group() else { throw AgentError.notFound("The document has no count groups (doc count add makes one).") }
            return g
        }
        func marker(_ g: CountGroup) throws -> Int {
            guard let n = try a.optDouble("marker") else { throw AgentError.badArgument("\(action) needs marker, its number in the group.") }
            guard n == n.rounded(), n >= 1, n <= Double(g.markers.count) else { throw AgentError.notFound("“\(g.name)” has \(g.markers.count) markers.") }
            return Int(n) - 1
        }
        func edit(_ g: inout CountGroup) throws {
            if let n = try a.optString("name") {
                guard !n.trimmingCharacters(in: .whitespaces).isEmpty else { throw AgentError.badArgument("The name is empty.") }
                g.name = n
            }
            if let c = try a.optString("color") { g.color = try DocOperations.color(c) }
            func size(_ k: String, _ r: ClosedRange<Double>) throws -> Double? {
                guard let v = try a.optDouble(k) else { return nil }
                guard r.contains(v) else { throw AgentError.badArgument("\(k) is \(Int(r.lowerBound)) to \(Int(r.upperBound)).") }
                return v
            }
            if let v = try size("marker_size", CountGroup.markerSizes) { g.markerSize = v }
            if let v = try size("label_size", CountGroup.labelSizes) { g.labelSize = v }
            if a.has("visible") { g.visible = try a.bool("visible") }
        }
        switch action {
        case "list": return try done(save: false)
        case "add":
            let p = try points(a)
            try inside(p, d.doc)
            if let g = try group() { d.doc.activeCount = g.id }
            p.forEach { d.doc.addCount(at: $0) }
        case "move":
            let g = try some(), i = try marker(g), p = try points(a)
            guard p.count == 1 else { throw AgentError.badArgument("move takes one point.") }
            try inside(p, d.doc)
            d.doc.updateCountGroup(g.id) { $0.markers[i].point = p[0] }
        case "delete":
            let g = try some(), i = try marker(g)
            d.doc.updateCountGroup(g.id) { $0.markers.remove(at: i) }
        case "clear":
            let g = try some()
            d.doc.updateCountGroup(g.id) { $0.markers = [] }
        case "add-group":
            let id = d.doc.addCountGroup()
            var g = d.doc.counts.first { $0.id == id }!
            try edit(&g)
            d.doc.updateCountGroup(id) { $0 = g }
        case "set-group":
            var g = try some()
            guard ["name", "color", "marker_size", "label_size", "visible"].contains(where: a.has) else { throw AgentError.badArgument("set-group needs name, color, marker_size, label_size or visible.") }
            try edit(&g)
            d.doc.updateCountGroup(g.id) { $0 = g }
        case "delete-group": d.doc.deleteCountGroup(try some().id)
        default: throw AgentError.badArgument("action is \(countActions.joined(separator: ", ")), not “\(action)”.")
        }
        return try done()
    }
}
