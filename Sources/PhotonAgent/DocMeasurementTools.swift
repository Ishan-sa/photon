import Foundation
import PhotonCore

/// `doc measurement`: Photoshop's Image ▸ Analysis and the Measurement Log.
enum DocMeasurementTools {
    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON { DocScriptTools.prop(type, description, extra) }
    static let actions = ["record", "scale", "marker", "log", "data-points", "delete", "export", "presets"]
    /// A data point by its name or its column's title.
    static func point(_ s: String) throws -> DataPoint {
        let k = s.lowercased().filter(\.isLetter)
        guard let p = DataPoint.allCases.first(where: { $0.rawValue.lowercased() == k || $0.label.lowercased().filter(\.isLetter) == k }) else {
            throw AgentError.badArgument("“\(s)” isn't a data point: \(DataPoint.allCases.map(\.rawValue).joined(separator: ", ")).")
        }
        return p
    }

    static let all: [Tool] = [
        Tool(name: "photon_doc_measurement", command: "doc measurement",
             summary: "Photoshop's Image ▸ Analysis and Measurement Log. record measures a selection (area, perimeter, circularity, height, width, grey values, integrated density; one in several areas gets a row for all of it and one for each), a Ruler line (length, angle) or the markers counted, by the document's measurement scale, and adds it to the log. scale shows or sets that scale, which is saved with the document: pixel_length pixels are logical_length units. marker places a scale marker, a line with its length, as a group of layers. log lists the log, which every document and the app share; data-points chooses what it records; delete takes rows out; export writes tab-delimited text; presets saves and lists scales. log, data-points, delete, export and presets need no document.",
             properties: [
                "action": prop("string", actions.joined(separator: ", ") + ".", ["enum": .array(actions.map { .string($0) })]),
                "doc": prop("string", "record, scale, marker: the document."),
                "selection": SelectionSpec.prop("record: what to measure."),
                "line": prop(["array", "string"], "record: a Ruler line, x1,y1,x2,y2 canvas px (x3,y3 too: a protractor's second line from x1,y1).", ["items": ["type": "number"]]),
                "count": prop("string", "record: a count group by name or #n (doc count), or active."),
                "pixel_length": prop("number", "scale: this many pixels…"),
                "logical_length": prop("number", "scale: …are this many units."),
                "units": prop("string", "scale: the units' name (miles, mm, pixels…)."),
                "preset": prop("string", "scale: use a saved scale, or default (1 pixel = 1 pixel). presets: save or delete this one."),
                "length": prop("number", "marker: its length in the scale's units (default 1)."),
                "font": prop("string", "marker: the font's PostScript name (default Helvetica)."),
                "font_size": prop("number", "marker: points (default 12)."),
                "no_text": prop("boolean", "marker: without Display Text."),
                "text_position": prop("string", "marker: bottom (default) or top.", ["enum": ["bottom", "top"]]),
                "color": prop("string", "marker: black (default) or white.", ["enum": ["black", "white"]]),
                "replace": prop("boolean", "marker: in place of the markers there. export: overwrite the file."),
                "source": prop("string", "data-points: selection, ruler or count (default all three).", ["enum": .array(MeasurementSource.allCases.map { .string($0.rawValue) })]),
                "points": prop(["array", "string"], "data-points: what to record, instead of what's chosen now, or all: \(DataPoint.allCases.map(\.rawValue).joined(separator: ", ")).", ["items": ["type": "string"]]),
                "rows": prop(["array", "string"], "delete, export: which rows, by number as log lists them, or all (export's default).", ["items": ["type": ["string", "integer"]]]),
                "sort": prop("string", "log, export: by label or a data point."),
                "descending": prop("boolean", "log, export: the other way round."),
                "delete": prop("boolean", "presets: delete `preset`."),
                "out": prop("string", "export: the text file."),
             ], required: ["action"], positionals: ["action", "doc"], aliases: [:], run: run),
    ]

    static func json(_ s: MeasurementScale) -> JSON {
        ["pixelLength": .number(s.pixelLength), "logicalLength": .number(s.logicalLength), "units": .string(s.units), "factor": .number(s.factor), "text": .string(s.text)]
    }
    static func json(_ r: MeasurementRow, _ n: Int) -> JSON {
        var o: [String: JSON] = ["n": .number(Double(n)), "label": .string(r.label)]
        for p in DataPoint.allCases where r.has(p) { o[p.rawValue] = p.isText ? .string(r.text(p)) : .number(r.numbers[p.rawValue]!) }
        return .object(o)
    }
    private static func plain<T>(_ body: () throws -> T) throws -> T {
        do { return try body() } catch let e as DocExporter.Failure { throw AgentError.badArgument(e.localizedDescription) }
    }

    static func run(_ a: Arguments) async throws -> ToolOutput {
        let action = try a.string("action").lowercased(), log = MeasurementLog.shared
        guard actions.contains(action) else { throw AgentError.badArgument("action is \(actions.joined(separator: ", ")), not “\(action)”.") }
        switch action {
        case "record":
            let d = try DocOperations.open(a), ways = ["selection", "line", "count"].filter(a.has)
            guard ways.count == 1 else { throw AgentError.badArgument("record measures one of selection, line or count.") }
            let what: Measuring.What
            switch ways[0] {
            case "selection":
                let m = try await SelectionSpec.make(try a.strings("selection"), in: d).mask
                let r = try plain { try Measuring.areas(of: m, in: d.doc, renderer: DocumentRenderer(package: d.package)) }
                what = .areas(r.all, r.each)
            case "line":
                let n = try a.numbers(a.raw["line"]!, "line")
                guard n.count == 4 || n.count == 6 else { throw AgentError.badArgument("“line” is x1,y1,x2,y2 or, for a protractor, x1,y1,x2,y2,x3,y3; got \(n.count) numbers.") }
                let r = RulerMeasure(CGPoint(x: n[0], y: n[1]), CGPoint(x: n[2], y: n[3]), arm: n.count == 6 ? CGPoint(x: n[4], y: n[5]) : nil)
                guard r.start != r.end, r.arm != r.start else { throw AgentError.badArgument("The line starts and ends at the same point.") }
                what = .ruler(r)
            default:
                let g = try a.string("count"), all = d.doc.counts
                let found = g == "active" ? d.doc.activeCountGroup : g.hasPrefix("#") ? Int(g.dropFirst()).flatMap { all.indices.contains($0 - 1) ? all[$0 - 1] : nil } : all.first { $0.name == g }
                guard let found else { throw AgentError.notFound("No count group “\(g)”. " + (all.isEmpty ? "The document has none (doc count add)." : "It has: \(all.map(\.name).joined(separator: ", ")).")) }
                what = .count(found.markers.count)
            }
            let (new, first) = try log.change { s in (s.record(what, document: d.url.lastPathComponent, scale: d.doc.scale), s.rows.count) }
            return try DocOperations.result(d, ["measurements": .array(new.enumerated().map { json($1, first - new.count + $0 + 1) }), "scale": json(d.doc.scale)])
        case "scale":
            var d = try DocOperations.open(a), s = d.doc.scale
            let change = ["pixel_length", "logical_length", "units", "preset"].contains(where: a.has)
            if let p = try a.optString("preset") {
                if p.lowercased() == "default" { s = .standard } else {
                    let all = log.sheet.presets
                    guard let x = all.first(where: { $0.name == p })?.scale else { throw AgentError.notFound("No scale preset “\(p)”. There " + (all.isEmpty ? "are none." : "are: \(all.map(\.name).joined(separator: ", ")).")) }
                    s = x
                }
            }
            if let v = try a.optDouble("pixel_length") { s.pixelLength = v }
            if let v = try a.optDouble("logical_length") { s.logicalLength = v }
            if let v = try a.optString("units") { s.units = v }
            if let p = s.problem { throw AgentError.badArgument(p) }
            if change { d.doc.measurementScale = s == .standard ? nil : s; try DocOperations.save(d) }
            return try DocOperations.result(d, ["scale": json(s)])
        case "marker":
            var d = try DocOperations.open(a), m = ScaleMarker()
            if let v = try a.optDouble("length") { m.length = v }
            if let v = try a.optString("font") { m.font = v }
            if let v = try a.optDouble("font_size") { m.fontSize = v }
            func one(_ key: String, _ all: [String]) throws -> String? {
                guard let v = try a.optString(key)?.lowercased() else { return nil }
                guard all.contains(v) else { throw AgentError.badArgument("\(key) is \(all.joined(separator: " or ")).") }
                return v
            }
            m.displayText = !(try a.bool("no_text")); m.textOnTop = try one("text_position", ["bottom", "top"]) == "top"; m.white = try one("color", ["black", "white"]) == "white"
            let replace = try a.bool("replace")
            let id = try plain { try m.place(in: &d.doc, replacing: replace) }
            try DocOperations.save(d)
            return try DocOperations.result(d, ["pixels": .number(m.pixels(d.doc)), "scale": json(d.doc.scale)], layer: id)
        default: break
        }
        if a.has("doc") { throw AgentError.badArgument("\(action) is for the whole log: it takes no document.") }

        /// The rows as listed, with their numbers.
        func listed() throws -> [(n: Int, row: MeasurementRow)] {
            let s = log.sheet, by = try a.optString("sort"), down = try a.bool("descending")
            let number = Dictionary(uniqueKeysWithValues: s.rows.enumerated().map { ($1.id, $0 + 1) })
            let rows = by == nil ? (down ? s.rows.reversed() : s.rows) : s.sorted(by: by!.lowercased() == "label" ? nil : try point(by!), ascending: !down)
            return rows.map { (number[$0.id]!, $0) }
        }
        /// `rows`, by number; nil: all.
        func chosen() throws -> Set<Int>? {
            guard let v = a.raw["rows"], !v.isNull else { return nil }
            let words = (v.array ?? [v]).flatMap { j in j.number.map { [String(Int($0))] } ?? (j.string ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } }
            if words.map({ $0.lowercased() }) == ["all"] { return nil }
            let have = log.sheet.rows.count
            return Set(try words.map { w in
                guard let n = Int(w.hasPrefix("#") ? String(w.dropFirst()) : w), n >= 1, n <= have else { throw AgentError.notFound("There's no row \(w); the log has \(have).") }
                return n
            })
        }
        func state(_ more: [String: JSON] = [:]) throws -> ToolOutput {
            let rows = try listed()
            return ToolOutput(.object(["measurements": .array(rows.map { json($0.row, $0.n) }), "columns": .array(log.sheet.columns.map { .string($0.rawValue) })].merging(more) { $1 }))
        }
        switch action {
        case "log": return try state()
        case "data-points":
            let sources = try a.optString("source").map { s -> [MeasurementSource] in
                guard let x = MeasurementSource(rawValue: s.lowercased()) else { throw AgentError.badArgument("source is selection, ruler or count.") }
                return [x]
            } ?? MeasurementSource.allCases
            if a.has("points") {
                let words = try a.strings("points").flatMap { $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } }
                let p = words.map { $0.lowercased() } == ["all"] ? Set(DataPoint.allCases) : Set(try words.map(point))
                guard sources.contains(where: { !p.isDisjoint(with: $0.points) }) else { throw AgentError.badArgument("None of those is measured there.") }
                try log.change { s in for x in sources { s.setPoints(p, for: x) } }
            }
            let s = log.sheet
            return ToolOutput(.object(Dictionary(uniqueKeysWithValues: MeasurementSource.allCases.map { x in (x.rawValue, .array(x.points.filter(s.points(x).contains).map { .string($0.rawValue) })) })))
        case "delete":
            guard a.has("rows") else { throw AgentError.badArgument("delete needs rows: numbers as log lists them, or all.") }
            let gone = try chosen()
            try log.change { s in s.rows = gone.map { g in s.rows.enumerated().filter { !g.contains($0.offset + 1) }.map(\.element) } ?? [] }
            return try state()
        case "presets":
            if let n = try a.optString("preset") {
                if try a.bool("delete") {
                    guard log.sheet.presets.contains(where: { $0.name == n }) else { throw AgentError.notFound("No scale preset “\(n)”.") }
                    try log.change { $0.presets.removeAll { $0.name == n } }
                } else {
                    guard !["default", "custom", ""].contains(n.trimmingCharacters(in: .whitespaces).lowercased()) else { throw AgentError.badArgument("A preset needs a name of its own.") }
                    guard let p = try a.optDouble("pixel_length"), let l = try a.optDouble("logical_length"), let u = try a.optString("units") else { throw AgentError.badArgument("A preset is pixel_length, logical_length and units.") }
                    let s = MeasurementScale(pixelLength: p, logicalLength: l, units: u)
                    if let p = s.problem { throw AgentError.badArgument(p) }
                    try log.change { $0.presets.removeAll { $0.name == n }; $0.presets.append(.init(name: n, scale: s)) }
                }
            }
            return ToolOutput(.object(["presets": .array(log.sheet.presets.map { ["name": .string($0.name), "scale": json($0.scale)] })]))
        default:                                                    // export
            let out = Operations.path(try a.string("out")), which = try chosen()
            let over = try a.bool("replace")
            guard over || !FileManager.default.fileExists(atPath: out.path) else { throw AgentError.badArgument("\(out.path) already exists; pass replace to overwrite it.") }
            let rows = try listed().filter { which?.contains($0.n) ?? true }.map(\.row)
            try plain { try MeasurementSheet.export(rows, columns: log.sheet.columns, to: out) }
            return ToolOutput(.object(["out": .string(out.path), "rows": .number(Double(rows.count))]))
        }
    }
}
