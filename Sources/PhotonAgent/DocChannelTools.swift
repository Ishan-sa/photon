import CoreGraphics
import Foundation
import PhotonCore

/// `photon-cli doc channels` and the `photon_doc_channels` MCP tool: Compose's Channels panel. The
/// alpha channels are the document's saved selections, so `doc selection` sees the same list. What
/// the panel's selection does to the brushes and filters is an argument here: `channel:<name>` for
/// the layer of doc paint, doc area and doc filter, and `channels` (red, rg…) for some colour channels.
enum DocChannelTools {
    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON {
        var o = extra
        o["type"] = type
        o["description"] = .string(description)
        return .object(o)
    }

    static let actions = ["list", "new", "duplicate", "delete", "rename", "options", "move", "invert", "adjust", "auto-tone", "transform", "image", "split", "merge", "new-spot", "merge-spot"]

    static let all: [Tool] = [
        Tool(name: "photon_doc_channels", command: "doc channels",
             summary: """
             Compose's Channels panel: RGB, Red, Green and Blue (only Gray in a Grayscale document), then the alpha channels, which are the document's saved selections: white is selected. list (default). new: a black channel, or one made from `selection` (Save selection as channel). duplicate <channel>: Red, Green, Blue or an alpha channel into a new alpha channel; invert turns it round. transform <channel>: moves (by), scales, rotates or flips it, or the selected part. delete, rename <channel> <new name>, move <channel> to (its place among the alpha channels, from 1). options <channel>: Color Indicates, colour and opacity of the overlay. invert, auto-tone and adjust change an alpha channel's greys for good, inside `selection` if given. image: a channel as a grey picture. split: a new Grayscale document for each channel (<name>_Red.photon… in the folder `out`; the document needs only a Background layer, as doc merge flatten leaves it, and stays as it is). merge: `doc`, `green` and `blue`, three such Grayscale documents of one size, become the red, green and blue of a new RGB document, `out`. To paint, fill or filter an alpha channel give channel:<name> as the layer of doc paint, doc area or doc filter; their `channels` argument (red, rg…) keeps to some of a layer's colour channels. Load one as a selection with channel:<name> or saved:<name> in any `selection`.
             """,
             properties: [
                "doc": DocTools.doc, "action": prop("string", "\(actions.joined(separator: ", ")).", ["enum": .array(actions.map { .string($0) })]),
                "channel": prop("string", "The channel: an alpha channel's name, or its number among them (1 = the first); duplicate and image: also red, green, blue, or rgb / gray (the brightness). invert, adjust, auto-tone and transform also take mask:<layer>, that layer's mask."),
                "name": prop("string", "new, duplicate, rename, options: its name (default Alpha 1…, or “<name> copy”)."),
                "selection": SelectionSpec.prop("new: what the channel holds. invert, adjust, auto-tone, transform: only there."),
                "by": prop(["array", "string"], "transform: dx,dy in canvas px.", ["items": ["type": "number"]]),
                "scale": prop(["array", "string"], "transform: width,height in % about the centre of the selection or the canvas (one number for both).", ["items": ["type": "number"]]),
                "rotate": prop("number", "transform: degrees clockwise."), "flip": prop("string", "transform: horizontal or vertical.", ["enum": ["horizontal", "vertical"]]),
                "background": prop("string", "transform: the colour whose grey the hole takes (default #000000)."), "copy": prop("boolean", "transform: leave the original where it is (⌥)."),
                "invert": prop("boolean", "duplicate: the copy's greys turned round."),
                "to": prop("integer", "move: its new place among the alpha channels, from 1."),
                "indicates": prop("string", "new, options: Color Indicates masked areas (default), selected areas, or spot (a spot channel).", ["enum": ["masked", "selected", "spot"]]),
                "solidity": prop("number", "new-spot, and options on a spot channel: 0–1 or %, how much the ink covers what is under it on screen (default 0, a printing ink)."),
                "color": prop("string", "new, options: the overlay's colour, #rrggbb (default #ff0000). new-spot, and options on a spot channel: the ink's, also cmyk(0/60/100/0) or lab(50/20/-30)."),
                "opacity": prop("number", "new, options: the overlay's opacity, 0–1 or % (default 50%). Only how it shows."),
                "adjustment": prop("string", "adjust: \(adjustable.map(\.rawValue).joined(separator: ", ")).", ["enum": .array(adjustable.map { .string($0.rawValue) })]),
                "params": prop(["object", "string"], "adjust: its values, merged over the defaults (see list_layer_kinds)."),
                "size": prop("integer", "image: long edge, px (default 1024; never above the canvas)."),
                "green": prop("string", "merge: the document for the green channel (doc is the red one)."), "blue": prop("string", "merge: the document for the blue channel."),
                "magenta": prop("string", "merge, for a CMYK document: the magenta ink's document (doc is the cyan one)."), "yellow": prop("string", "merge: the yellow ink's document."), "a": prop("string", "merge, for a Lab document: a's document (doc is the Lightness one)."), "b": prop("string", "merge, for a Lab document: b's document."), "black": prop("string", "merge: the black ink's document."),
                "out": prop("string", "image: also save it to this path (PNG). split: the folder for the new documents (default the document's own). merge: the new document."),
             ], required: ["doc"], positionals: ["doc", "action", "channel", "name"], aliases: ["json": "params"], run: run),
    ]

    /// The adjustments that work on one channel, in the menu's order.
    static let adjustable = Adjustment.Kind.allCases.filter { DocumentChannels.adjustments.contains($0) }

    // MARK: Naming channels

    /// The layer argument's alpha channel, for `channel:<name>`; nil when it names a layer. For
    /// `mask:<layer>` that layer's mask, made a channel until the document is saved (`putMasksBack`).
    static func target(_ ref: String, in d: inout DocOperations.Doc) throws -> NamedSelection? {
        if ref.lowercased().hasPrefix("mask:") {
            let l = try DocOperations.resolve(d.doc, String(ref.dropFirst(5)).trimmingCharacters(in: .whitespaces))
            if l.locks.all { throw AgentError.badArgument("“\(l.name)” is locked (doc set \(l.name) locks.all=false).") }
            do { d.doc = try DocumentChannels.withMask(of: l.id, in: d.doc, renderer: DocumentRenderer(package: d.package)) } catch { throw AgentError.badArgument(error.localizedDescription) }
            return d.doc.alpha(l.id)
        }
        guard ref.lowercased().hasPrefix("channel:") else { return nil }
        let name = String(ref.dropFirst(8)).trimmingCharacters(in: .whitespaces)
        if alphaNamed(name, in: d.doc) == nil, ColorChannels(parsing: name, in: d.doc.canvas.colorSpace) != nil || name.lowercased() == "gray" {
            throw AgentError.badArgument("channel: is for alpha channels. For a colour channel name the layer, and give channels: \(name).")
        }
        return try alpha(name, in: d)
    }

    /// The masks `target` made channels of go back to their layers.
    static func putMasksBack(in d: inout DocOperations.Doc) throws {
        for s in d.doc.savedSelections where d.doc.layer(s.id) != nil {
            var doc = d.doc
            doc.savedSelections.removeAll { $0.id == s.id }
            try DocumentChannels.putMask(of: s.id, from: d.doc, in: &doc, renderer: DocumentRenderer(package: d.package))
            d.doc = doc
        }
    }

    private static func alphaNamed(_ ref: String, in doc: PhotonDocument) -> NamedSelection? {
        if let s = SelectionSpec.named(ref, in: doc) { return s }
        guard let n = Int(ref.hasPrefix("#") ? String(ref.dropFirst()) : ref), doc.savedSelections.indices.contains(n - 1) else { return nil }
        return doc.savedSelections[n - 1]
    }

    static func alpha(_ ref: String, in d: DocOperations.Doc) throws -> NamedSelection {
        if let s = alphaNamed(ref, in: d.doc) { return s }
        let names = d.doc.savedSelections.map(\.name)
        throw AgentError.notFound("No alpha channel “\(ref)”. " + (names.isEmpty ? "The document has none: doc channels new makes one." : "There are: \(names.joined(separator: ", "))."))
    }

    /// A channel to read: an alpha channel by name first, then the colours.
    static func readable(_ ref: String, in d: DocOperations.Doc) throws -> ApplyImage.Channel {
        if let s = alphaNamed(ref, in: d.doc) { return .saved(s.id) }
        let r = ref.lowercased().trimmingCharacters(in: .whitespaces), gray = d.doc.canvas.isGray
        if d.doc.canvas.isCMYK, let c = ColorChannels(parsingInk: r) {
            switch c {
            case .all: return .rgb
            case .red: return .red
            case .green: return .green
            case .blue: return .blue
            case .black: return .black
            default: throw AgentError.badArgument("One channel at a time: cyan, magenta, yellow or black.")
            }
        }
        if d.doc.canvas.isLab, let c = ColorChannels(parsingLab: r) {
            switch c {
            case .all: return .rgb
            case .red: return .red
            case .green: return .green
            case .blue: return .blue
            default: throw AgentError.badArgument("One channel at a time: lightness, a or b.")
            }
        }
        switch r {
        case "rgb", "gray", "grey", "composite": return .rgb
        case "red", "green", "blue", "r", "g", "b":
            if gray { throw AgentError.badArgument("A Grayscale document has one colour channel, gray.") }
            return r.hasPrefix("r") ? .red : r.hasPrefix("g") ? .green : .blue
        default: return .saved(try alpha(ref, in: d).id)
        }
    }

    static let channelsProp: JSON = ["type": "string", "description": "Only these colour channels change, as with them selected in the Channels panel: red, green, blue, or two (rg, red,blue); in a CMYK document cyan, magenta, yellow, black, or some of them (cm, k); in a Lab document lightness, a, b, or two of them (ab). Default all."]

    /// The `channels` of a tool that works on a layer, or on an alpha channel or mask by itself (`grey`), which has only one.
    static func colors(_ a: Arguments, grey: Bool, in d: DocOperations.Doc) throws -> ColorChannels? {
        if grey, a.has("channels") { throw AgentError.badArgument("“channels” goes with a layer: an alpha channel or a mask is one channel by itself.") }
        return try colors(a, in: d)
    }

    /// The `channels` argument; nil for all of them.
    static func colors(_ a: Arguments, in d: DocOperations.Doc) throws -> ColorChannels? {
        guard let s = try a.optString("channels") else { return nil }
        guard let c = ColorChannels(parsing: s, in: d.doc.canvas.colorSpace) else {
            throw AgentError.badArgument(d.doc.canvas.isCMYK ? "“channels” is cyan, magenta, yellow, black, or some of them (cm, k)." : d.doc.canvas.isLab ? "“channels” is lightness, a, b, or two of them (ab)." : "“channels” is red, green, blue, or two of them (rg, red,blue).")
        }
        if d.doc.canvas.isGray, c != .all { throw AgentError.badArgument("A Grayscale document has one colour channel, so “channels” doesn't apply.") }
        return c == .all ? nil : c
    }

    /// The layer an alpha channel is painted as: empty pixels the size of the canvas.
    static func standIn(in doc: PhotonDocument) -> DocLayer {
        DocLayer(.paint(PaintContent(width: doc.canvas.width, height: doc.canvas.height, transform: .centred(in: doc.canvas))), name: "Channel")
    }

    // MARK: Results

    static func list(_ d: DocOperations.Doc) -> JSON {
        var out: [JSON] = (d.doc.canvas.isMultichannel ? [] : [d.doc.canvas.modeName] + (d.doc.canvas.isIndexed ? [] : ColorChannels.each(in: d.doc.canvas.colorSpace)).map { $0.label(in: d.doc.canvas.colorSpace) }).map { ["name": .string($0), "kind": "color"] }
        for s in d.doc.savedSelections where d.doc.layer(s.id) == nil { out.append(describe(s, in: d)) }
        return .array(out)
    }

    static func describe(_ s: NamedSelection, in d: DocOperations.Doc) -> JSON {
        let o = s.shown
        return .object(SelectionSpec.describe(s.mask, in: d).merging([
            "name": .string(s.name), "kind": o.isSpot ? "spot" : d.doc.layer(s.id) == nil ? "alpha" : "mask", "indicates": .string(o.indicates.rawValue), "color": .string(DocOperations.hex(o.color.plain)), o.isSpot ? "solidity" : "opacity": .number(o.opacity),
        ]) { _, b in b })
    }

    private static func options(_ a: Arguments, from: AlphaOptions = AlphaOptions()) throws -> AlphaOptions {
        var o = from
        if let i = try a.optString("indicates") {
            guard let v = AlphaOptions.Indicates(rawValue: i.lowercased().components(separatedBy: " ")[0]) else { throw AgentError.badArgument("“indicates” is masked, selected or spot.") }
            o.indicates = v
        }
        if let c = try a.optString("color") { o.color = try DocOperations.color(c) }
        if a.has("solidity"), !o.isSpot { throw AgentError.badArgument("“solidity” is a spot channel's.") }
        let key = a.has("solidity") ? "solidity" : "opacity"
        if var v = try a.optDouble(key) {
            if v > 1 { v /= 100 }
            try Operations.checkRange(key, v, 0...1)
            o.opacity = v
        }
        return o
    }

    // MARK: Running

    static func run(_ a: Arguments) async throws -> ToolOutput {
        var d = try DocOperations.open(a)
        let action = (try a.optString("action") ?? "list").lowercased().replacingOccurrences(of: "_", with: "-")
        guard actions.contains(action) else { throw AgentError.badArgument("“action” is \(actions.joined(separator: ", ")).") }
        if action != "merge", let k = ["green", "blue", "magenta", "yellow", "black"].first(where: a.has) { throw AgentError.badArgument("“\(k)” goes with merge.") }
        if action == "list" { return answer([:], d) }
        if action == "image" { return try image(a, d) }
        if action == "split" { return try split(a, d) }
        if action == "merge" { return try merge(a, d) }
        let name = try a.optString("name")
        let sel = try await SelectionSpec.from(a, in: d), r = DocumentRenderer(package: d.package)
        if action != "transform", let k = ["by", "scale", "rotate", "flip", "background", "copy"].first(where: a.has) { throw AgentError.badArgument("“\(k)” goes with transform.") }
        if sel != nil, !["new", "new-spot", "invert", "adjust", "auto-tone", "transform"].contains(action) { throw AgentError.badArgument("“selection” doesn't go with \(action).") }
        func rethrow<T>(_ body: () throws -> T) throws -> T { do { return try body() } catch let e as AgentError { throw e } catch { throw AgentError.badArgument(error.localizedDescription) } }

        var changed: UUID?
        if action == "new" {
            // positionals: doc channels <doc> new <name>
            let given = try name ?? a.optString("channel")
            if let given { try free(given, in: d.doc) }
            changed = DocumentChannels.add(sel?.mask ?? Mask(base: 0), name: given, options: try options(a), in: &d.doc)
        } else if action == "new-spot" {
            let given = try name ?? a.optString("channel")
            if let given { try free(given, in: d.doc) }
            let o = try options(a, from: .spot(RGB(1, 0, 0)))
            changed = SpotChannels.add(sel?.mask, name: given, color: o.color, solidity: o.opacity, in: &d.doc)
        } else if action == "merge-spot" {
            let s = try alpha(try a.string("channel"), in: d)
            guard s.shown.isSpot else { throw AgentError.badArgument("“\(s.name)” isn't a spot channel.") }
            try rethrow { try SpotChannels.merge([s.id], in: &d.doc, renderer: r) }
        } else if action == "duplicate" {
            let from = try readable(try a.string("channel"), in: d)
            if let n = name { try free(n, in: d.doc) }
            if case .saved(let id) = from { changed = DocumentChannels.duplicate(id, name: name, invert: try a.bool("invert"), in: &d.doc) } else {
                var m = try rethrow { try DocumentChannels.selection(from, in: d.doc, renderer: r) }
                if try a.bool("invert") { m = DocumentSelection.inverse(m) }
                changed = DocumentChannels.add(m, name: name ?? DocumentChannels.copyName(of: ApplyImage.label(from, in: d.doc), in: d.doc), in: &d.doc)
            }
        } else {
            let ref = try a.string("channel")
            if ref.lowercased().hasPrefix("mask:"), !["invert", "adjust", "auto-tone", "transform"].contains(action) {
                throw AgentError.badArgument("\(action) is for alpha channels; a layer mask takes invert, adjust, auto-tone and transform.")
            }
            // all of a mask is mapped or turned round, not redrawn: what leaves the canvas isn't lost
            if ["transform", "invert"].contains(action), ref.lowercased().hasPrefix("mask:"), sel == nil, !a.has("background"), !(try a.bool("copy")) {
                let l = try DocOperations.resolve(d.doc, String(ref.dropFirst(5)).trimmingCharacters(in: .whitespaces))
                if l.locks.all { throw AgentError.badArgument("“\(l.name)” is locked (doc set \(l.name) locks.all=false).") }
                guard l.mask != nil else { throw AgentError.badArgument("“\(l.name)” has no layer mask.") }
                let H = action == "invert" ? Matrix3.identity : try map(a, about: d.doc.canvasRect)
                if action == "invert" { d.doc.update(l.id) { $0.mask?.mask.invert.toggle() } }
                var s = NamedSelection(name: "\(l.name) Mask", mask: try rethrow { try DocumentMasks.transform(l.id, by: H, in: &d.doc, renderer: r) })
                s.id = l.id
                try DocOperations.save(d)
                return answer(["done": .string(action), "channel": describe(s, in: d)], d)
            }
            let s = try target(ref.lowercased().hasPrefix("mask:") ? ref : "", in: &d) ?? alpha(ref, in: d)
            changed = s.id
            switch action {
            case "delete":
                DocumentChannels.delete([s.id], in: &d.doc)
                try DocOperations.save(d)
                return answer(["deleted": .string(s.name)], d)
            case "rename":
                guard let name, !name.trimmingCharacters(in: .whitespaces).isEmpty else { throw AgentError.badArgument("rename needs the new “name”.") }
                try free(name, in: d.doc, besides: s.id)
                DocumentChannels.rename(s.id, to: name, in: &d.doc)
            case "options":
                if let name { try free(name, in: d.doc, besides: s.id); DocumentChannels.rename(s.id, to: name, in: &d.doc) }
                DocumentChannels.setOptions(s.id, try options(a, from: s.shown), in: &d.doc)
            case "move":
                guard let to = try a.optInt("to") ?? name.flatMap({ Int($0) }), (1...d.doc.savedSelections.count).contains(to) else {
                    throw AgentError.badArgument("move needs “to”: its new place among the alpha channels, 1…\(d.doc.savedSelections.count).")
                }
                DocumentChannels.move(s.id, to: to - 1, in: &d.doc)
            case "invert": try rethrow { try DocumentChannels.invert(s.id, selection: sel?.mask, in: &d.doc, package: d.package) }
            case "transform":
                let H = try map(a, about: sel.flatMap { DocumentSelection.bounds($0.mask, canvas: d.doc.size, rasters: DocumentSelection.rasters(d.package)) } ?? d.doc.canvasRect)
                let bg = try a.optString("background").map { try DocOperations.color($0) } ?? .black, copy = try a.bool("copy")
                try rethrow { try DocumentChannels.transform(s.id, by: H, selection: sel?.mask, background: bg, keep: copy, in: &d.doc, package: d.package) }
            case "auto-tone":
                guard let l = DocumentChannels.autoTone(s.id, in: d.doc, package: d.package) else { break }
                try rethrow { try DocumentChannels.adjust(l, on: s.id, selection: sel?.mask, in: &d.doc, renderer: r) }
            default:
                let k = try a.string("adjustment")
                guard let kind = adjustable.first(where: { $0.rawValue.lowercased() == k.lowercased().filter(\.isLetter) }) else {
                    throw AgentError.badArgument("“\(k)” doesn't work on one channel. Use \(adjustable.map(\.rawValue).joined(separator: ", ")).")
                }
                let adj = try Operations.adjustment(kind.defaultAdjustment, params: a.raw["params"])
                try rethrow { try DocumentChannels.adjust(adj, on: s.id, selection: sel?.mask, in: &d.doc, renderer: r) }
            }
        }
        try DocOperations.save(d)
        var o: [String: JSON] = ["done": .string(action)]
        if let s = changed.flatMap({ d.doc.alpha($0) }) { o["channel"] = describe(s, in: d) }
        if let n = sel?.notes, !n.isEmpty { o["notes"] = .array(n.map { .string($0) }) }
        return answer(o, d)
    }

    /// transform: flipped, scaled and turned about the box's centre, then moved.
    private static func map(_ a: Arguments, about b: CGRect) throws -> Matrix3 {
        guard ["by", "scale", "rotate", "flip"].contains(where: a.has) else { throw AgentError.badArgument("transform needs by, scale, rotate or flip.") }
        var H = Matrix3.identity
        if let f = try a.optString("flip")?.lowercased() {
            guard ["horizontal", "vertical"].contains(f) else { throw AgentError.badArgument("“flip” is horizontal or vertical.") }
            H = f == "horizontal" ? .scale(-1, 1) : .scale(1, -1)
        }
        if let v = a.raw["scale"] {
            let n = try a.numbers(v, "scale")
            guard [1, 2].contains(n.count), n.allSatisfy({ $0 > 0 && $0 <= 10000 }) else { throw AgentError.badArgument("“scale” is width,height in %, above 0.") }
            H = .scale(n[0] / 100, n[n.count - 1] / 100) * H
        }
        if let r = try a.optDouble("rotate") {
            let q = r * .pi / 180, c = abs(r.truncatingRemainder(dividingBy: 90)) < 1e-9 ? cos(q).rounded() : cos(q), s = abs(r.truncatingRemainder(dividingBy: 90)) < 1e-9 ? sin(q).rounded() : sin(q)
            H = Matrix3([c, -s, 0, s, c, 0, 0, 0, 1]) * H
        }
        let by = a.has("by") ? try DocPixelsTools.numbers(a, "by", count: 2) : [0, 0]
        return Matrix3.translate(Double(b.midX) + by[0], Double(b.midY) + by[1]) * H * Matrix3.translate(-Double(b.midX), -Double(b.midY))
    }

    /// Two channels with one name couldn't be told apart here.
    private static func free(_ name: String, in doc: PhotonDocument, besides: UUID? = nil) throws {
        let n = name.trimmingCharacters(in: .whitespaces)
        if doc.savedSelections.contains(where: { $0.id != besides && $0.name.caseInsensitiveCompare(n) == .orderedSame }) { throw AgentError.badArgument("There is a channel “\(n)” already.") }
    }

    /// The whole list, or after a change the names.
    static func answer(_ o: [String: JSON], _ d: DocOperations.Doc) -> ToolOutput {
        ToolOutput(.object(o.merging(["doc": .string(d.url.path), "canvas": DocOperations.canvasJSON(d.doc.canvas),
                                      "channels": o.isEmpty ? list(d) : .array(d.doc.savedSelections.map { .string($0.name) })]) { x, _ in x }))
    }

    // MARK: Split and Merge Channels

    private static func said<T>(_ body: () throws -> T) throws -> T {
        do { return try body() } catch let e as ChannelDocuments.Failure { throw AgentError.badArgument(e.localizedDescription) }
    }

    private static func new(_ u: URL) throws -> DocumentPackage {
        guard !FileManager.default.fileExists(atPath: u.path) else { throw AgentError.badArgument("\(u.path) already exists; choose another place.") }
        return DocumentPackage(directory: u)
    }

    private static func split(_ a: Arguments, _ d: DocOperations.Doc) throws -> ToolOutput {
        let folder = try a.optString("out").map(Operations.path) ?? d.url.deletingLastPathComponent()
        let parts = ChannelDocuments.parts(of: d.doc)
        let files = ChannelDocuments.names(parts, of: d.url.deletingPathExtension().lastPathComponent).map {
            folder.appendingPathComponent($0.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-") + "." + DocumentPackage.pathExtension)
        }
        guard Set(files).count == files.count else { throw AgentError.badArgument("Two channels would have the same file name; rename one.") }
        let made = try said {
            if !ChannelDocuments.isFlat(d.doc) { throw ChannelDocuments.Failure.notFlat("split") }
            let packages = try files.map(new)
            return try ChannelDocuments.split(d.doc, renderer: DocumentRenderer(package: d.package)) { packages[$0] }
        }
        for m in made { try DocOperations.save(DocOperations.Doc(package: m.package, doc: m.doc)) }
        return ToolOutput(.object(["done": "split", "doc": .string(d.url.path), "made": .array(zip(parts, files).map { ["channel": .string($0.name), "doc": .string($1.path)] })]))
    }

    private static func merge(_ a: Arguments, _ red: DocOperations.Doc) throws -> ToolOutput {
        var out = Operations.path(try a.string("out"))
        if out.pathExtension.lowercased() != DocumentPackage.pathExtension { out = out.appendingPathExtension(DocumentPackage.pathExtension) }
        let inks = ["magenta", "yellow", "black"], cmyk = inks.contains(where: a.has)
        let lab = a.has("a") || a.has("b")
        if (cmyk ? 1 : 0) + (lab ? 1 : 0) + (a.has("green") || a.has("blue") ? 1 : 0) > 1 { throw AgentError.badArgument("merge takes green and blue, or magenta, yellow and black, or a and b.") }
        let all = [red] + (try (cmyk ? inks : lab ? ["a", "b"] : ["green", "blue"]).map { try DocOperations.open(a, $0) })
        let s: [ChannelDocuments.Source] = all.map { ($0.doc, DocumentRenderer(package: $0.package), $0.url.lastPathComponent) }
        let package = try new(out)
        let made = DocOperations.Doc(package: package, doc: try said {
            cmyk ? try ChannelDocuments.merge(cyan: s[0], magenta: s[1], yellow: s[2], black: s[3], into: package)
                : lab ? try ChannelDocuments.merge(lightness: s[0], a: s[1], b: s[2], into: package)
                : try ChannelDocuments.merge(red: s[0], green: s[1], blue: s[2], into: package)
        })
        try DocOperations.save(made)
        return answer(["done": "merge", "from": .array(all.map { .string($0.url.path) })], made)
    }

    /// The picture with its spot inks printed over it, as the canvas shows it.
    private static func spots(_ a: Arguments, _ d: DocOperations.Doc, _ r: DocumentRenderer) throws -> ToolOutput {
        guard !d.doc.spots.isEmpty else { throw AgentError.badArgument("The document has no spot channel.") }
        let edge = try a.optInt("size") ?? 1024
        guard edge > 0 else { throw AgentError.badArgument("“size” is the long edge in px.") }
        let k = min(1, CGFloat(edge) / CGFloat(max(d.doc.canvas.width, d.doc.canvas.height)))
        let i = SpotChannels.proof(d.doc, renderer: r, scale: k)
        guard let cg = r.cgImage(i, colorSpace: .sRGB) else { throw AgentError.badArgument("Couldn't draw the picture.") }
        let data = ImageWriter.encode(cg, format: .png, quality: 100, metadata: [:])
        var o: [String: JSON] = ["doc": .string(d.url.path), "channel": "spots", "width": .number(Double(cg.width)), "height": .number(Double(cg.height))]
        if let p = try a.optString("out").map(Operations.path) {
            guard p.pathExtension.lowercased() == "png" else { throw AgentError.badArgument("“out” is a .png file.") }
            try ExportArguments.checkPreview(p, madeFrom: d.doc.sourceFiles)
            try DocOperations.write(data, to: p, madeFrom: d.doc.sourceFiles)
            o["path"] = .string(p.path)
        }
        return ToolOutput(.object(o), image: data, mimeType: "image/png")
    }

    private static func image(_ a: Arguments, _ d: DocOperations.Doc) throws -> ToolOutput {
        let r = DocumentRenderer(package: d.package)
        if try a.string("channel").lowercased() == "spots" { return try spots(a, d, r) }
        let c = try readable(try a.string("channel"), in: d)
        let edge = try a.optInt("size") ?? 1024
        guard edge > 0 else { throw AgentError.badArgument("“size” is the long edge in px.") }
        let v: SelectionBitmap
        if case .saved(let id) = c, let s = d.doc.alpha(id) { v = DocumentChannels.values(s, in: d.doc, package: d.package) }
        else { do { v = try DocumentChannels.values(c, in: d.doc, renderer: r) } catch { throw AgentError.badArgument(error.localizedDescription) } }
        guard let cg = v.cgImage else { throw AgentError.badArgument("Couldn't draw the channel.") }
        let k = min(1, Double(edge) / Double(max(v.width, v.height))), w = max(1, Int((Double(v.width) * k).rounded())), h = max(1, Int((Double(v.height) * k).rounded()))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: cg.colorSpace ?? CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else {
            throw AgentError.badArgument("Couldn't draw the channel.")
        }
        ctx.interpolationQuality = .high
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let out = ctx.makeImage() else { throw AgentError.badArgument("Couldn't draw the channel.") }
        let data = ImageWriter.encode(out, format: .png, quality: 100, metadata: [:])
        var o: [String: JSON] = ["doc": .string(d.url.path), "channel": .string(ApplyImage.label(c, in: d.doc)), "width": .number(Double(w)), "height": .number(Double(h))]
        if let p = try a.optString("out").map(Operations.path) {
            guard p.pathExtension.lowercased() == "png" else { throw AgentError.badArgument("“out” is a .png file.") }
            try ExportArguments.checkPreview(p, madeFrom: d.doc.sourceFiles)
            try DocOperations.write(data, to: p, madeFrom: d.doc.sourceFiles)
            o["path"] = .string(p.path)
        }
        return ToolOutput(.object(o), image: data, mimeType: "image/png")
    }
}
