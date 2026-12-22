import Foundation

/// photon-cli's agent subcommands: each turns its arguments into a tool call and prints JSON.
///
///     photon-cli set-settings photo.jpg --set exposure=0.4 --set contrast=10
///     photon-cli add-layer photo.jpg develop --params '{"exposure":0.5}' --mask subject
///     photon-cli remove photo.jpg --rect 0.42,0.6,0.1,0.15
public enum CLI {
    /// Parses `<command> args…` into a tool and its arguments.
    public static func parse(_ argv: [String]) throws -> (Tool, JSON) {
        let argv = normalized(argv)
        guard let cmd = argv.first, let tool = Tools.command(cmd) else {
            throw AgentError.badArgument("Unknown command “\(argv.first ?? "")”.")
        }
        var args: [String: JSON] = [:]
        var positionals: [String] = []
        var i = 1
        let rest = Array(argv)
        while i < rest.count {
            let a = rest[i]
            i += 1
            guard a.hasPrefix("--"), a.count > 2 else { positionals.append(a); continue }
            var flag = String(a.dropFirst(2))
            var inline: String?
            if let eq = flag.firstIndex(of: "=") { inline = String(flag[flag.index(after: eq)...]); flag = String(flag[..<eq]) }
            let key = tool.aliases[flag] ?? flag.replacingOccurrences(of: "-", with: "_")
            guard let schema = tool.properties[key] else {
                let has = options(tool)
                // `doc set` takes key=value words, not options
                let hint = has.isEmpty ? (tool.properties["set"] != nil ? "Write it as \(key)=<value>." : "It takes none.") : "Options: \(has)."
                throw AgentError.badArgument("\(cmd) has no --\(flag) option. \(hint)")
            }
            let types = typeList(schema)
            if types.contains("boolean") {
                if let inline { args[key] = .bool(inline != "false") }
                else if i < rest.count, ["true", "false"].contains(rest[i]) { args[key] = .bool(rest[i] == "true"); i += 1 }
                else { args[key] = true }
                continue
            }
            let value: String
            if let inline { value = inline } else {
                guard i < rest.count else { throw AgentError.badArgument("--\(flag) needs a value.") }
                value = rest[i]; i += 1
            }
            args[key] = try add(value, to: args[key], types: types, flag: flag)
        }
        // positionals fill the tool's positional parameters; an array one takes the rest
        for (n, name) in tool.positionals.enumerated() where n < positionals.count {
            let types = typeList(tool.properties[name] ?? "string")
            if types.contains("array") && n == tool.positionals.count - 1 {
                args[name] = .array((args[name]?.array ?? []) + positionals[n...].map { .string($0) })
            } else {
                args[name] = try add(positionals[n], to: nil, types: types, flag: name)
            }
        }
        if positionals.count > tool.positionals.count, !(tool.positionals.last.map { typeList(tool.properties[$0]!).contains("array") } ?? false) {
            throw AgentError.badArgument("Too many arguments for \(cmd): \(usage(tool))")
        }
        return (tool, .object(args))
    }

    static func typeList(_ schema: JSON) -> [String] {
        if let s = schema["type"]?.string { return [s] }
        return schema["type"]?.array?.compactMap(\.string) ?? ["string"]
    }

    static func add(_ value: String, to existing: JSON?, types: [String], flag: String) throws -> JSON {
        if types.contains("array") { return .array((existing?.array ?? []) + [.string(value)]) }
        if types == ["object"] {
            do { return try JSON.parse(value) } catch { throw AgentError.badArgument("--\(flag) must be JSON.") }
        }
        if types.contains("number") || types.contains("integer") {
            if let n = Double(value) { return .number(n) }
            if !types.contains("string") { throw AgentError.badArgument("--\(flag) must be a number.") }
        }
        return .string(value)
    }

    static func options(_ t: Tool) -> String {
        let byKey = Dictionary(t.aliases.map { ($0.value, $0.key) }, uniquingKeysWith: { a, _ in a })
        return t.properties.keys.filter { !t.positionals.contains($0) }.sorted()
            .map { "--" + (byKey[$0] ?? $0.replacingOccurrences(of: "_", with: "-")) }.joined(separator: " ")
    }

    public static func usage(_ t: Tool) -> String {
        let pos = t.positionals.map { t.required.contains($0) ? "<\($0)>" : "[\($0)\(typeList(t.properties[$0]!).contains("array") ? "…" : "")]" }
        return (["photon-cli", t.command] + pos).joined(separator: " ") + (options(t).isEmpty ? "" : "  " + options(t))
    }

    public static var help: String {
        Tools.all.filter { !$0.command.hasPrefix("doc ") }.map { "\(usage($0))\n      \($0.summary)" }.joined(separator: "\n")
            + "\n" + "photon-cli doc <command> …\n      Compose documents (.photon packages): `photon-cli doc --help` lists the commands."
    }

    /// The `photon-cli doc …` commands.
    public static var docHelp: String {
        "Compose documents (.photon packages). Layers are named by id, exact name or #n (top = #1).\n\n"
            + (Tools.all + Tools.commandOnly).filter { $0.command.hasPrefix("doc ") }
                .map { "\(usage($0))\n      \($0.summary)" }.joined(separator: "\n")
    }

    /// `doc new …` → the two-word command `doc new`.
    public static func normalized(_ argv: [String]) -> [String] {
        guard argv.first == "doc", argv.count > 1, !argv[1].hasPrefix("-") else { return argv }
        return ["doc \(argv[1])"] + argv.dropFirst(2)
    }

    /// `--help` anywhere after the command shows its help and does nothing else, so it can be added to
    /// one already typed. `-h` does too, unless it's an option's value (`--text=--help` writes that one).
    static func asksForHelp(_ argv: [String], _ t: Tool) -> Bool {
        for (i, a) in argv.enumerated().dropFirst() {
            if a == "--help" { return true }
            guard a == "-h" else { continue }
            let before = argv[i - 1]
            guard i > 1, before.hasPrefix("--"), !before.contains("=") else { return true }
            let flag = String(before.dropFirst(2))
            let schema = t.properties[t.aliases[flag] ?? flag.replacingOccurrences(of: "-", with: "_")]
            if schema.map({ typeList($0).contains("boolean") }) ?? true { return true }
        }
        return false
    }

    /// Runs one command. Returns the process exit code; JSON goes to stdout, errors to stderr.
    public static func run(_ argv: [String], print out: (String) -> Void = { print($0) },
                           error err: (String) -> Void = { FileHandle.standardError.write(Data(($0 + "\n").utf8)) }) async -> Int32 {
        var argv = argv
        // `help <command>` and `doc help <command>`
        if argv.first == "help", argv.count > 1 { argv = argv.dropFirst() + ["--help"] }
        if argv.first == "doc", argv.count > 2, argv[1] == "help" { argv = ["doc"] + argv.dropFirst(2) + ["--help"] }
        if argv.first == "doc", argv.count < 2 || ["-h", "--help", "help"].contains(argv[1]) {
            out(docHelp)
            return 0
        }
        argv = normalized(argv)
        let human = argv.first == "export" && !argv.contains("--json")
        if argv.first == "export" { argv.removeAll { $0 == "--json" } }
        if let cmd = argv.first, let t = Tools.command(cmd), asksForHelp(argv, t) {
            out(usage(t) + "\n\n" + t.summary)
            return 0
        }
        do {
            let (tool, args) = try parse(argv)
            var a = args
            // the command line saves previews to a file (there's no image channel)
            if ["render_preview", "photon_doc_render"].contains(tool.name), a["out"] == nil, case .object(var o) = a {
                let name = URL(fileURLWithPath: (a["photo"] ?? a["doc"])?.string ?? "photo").deletingPathExtension().lastPathComponent
                let ext = a["format"]?.string == "png" ? "png" : "jpg"
                o["out"] = .string(FileManager.default.temporaryDirectory.appendingPathComponent("photon-preview-\(name).\(ext)").path)
                a = .object(o)
            }
            let result = try await tool.call(a)
            out(human ? exportSummary(result.json) : result.json.serialized(pretty: true))
            if ["export", "photon_merge_stacks"].contains(tool.name), (result.json["failed"]?.number ?? 0) > 0 { return 1 }
            return 0
        } catch {
            err(JSON.object(["error": .string(error.localizedDescription)]).serialized())
            return 1
        }
    }

    static func exportSummary(_ j: JSON) -> String {
        // several presets: each by its name
        if let p = j["presets"]?.array { return p.map { "\n" + ($0["preset"]?.string ?? "") + exportSummary($0) }.joined(separator: "\n") }
        var lines = [""]
        for r in j["results"]?.array ?? [] {
            let name = r["name"]?.string ?? ""
            if let e = r["error"]?.string { lines.append("\(name)  ERROR \(e)"); continue }
            let w = Int(r["width"]?.number ?? 0), h = Int(r["height"]?.number ?? 0)
            let kb = Int(r["bytes"]?.number ?? 0) / 1000, q = Int(r["quality"]?.number ?? 0)
            lines.append("\(name)  \(w)x\(h)  q\(q)  \(kb) KB\(r["shrunk"]?.bool == true ? "  (shrunk)" : "")")
        }
        lines.append("Done: \(Int(j["count"]?.number ?? 0)) photos -> \(j["folder"]?.string ?? "")")
        return lines.joined(separator: "\n")
    }
}
