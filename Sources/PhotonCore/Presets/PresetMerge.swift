import Foundation

// Bringing presets in. Nothing the user has is changed or dropped: a preset that's there already (the
// same name and settings) is skipped, one with a taken name and other settings is kept beside it as
// "Name 2", and everything else is added at the end, in a group of the same name when it has one.

/// What an import did, kind by kind.
public struct PresetMerge: Sendable, Equatable {
    public struct Renamed: Sendable, Equatable { public let from: String, to: String }
    public struct Line: Sendable, Equatable, Identifiable {
        public let kind: PresetKind
        /// The names they were added under.
        public var added: [String] = []
        public var skipped: [String] = []
        /// The added ones whose name was taken.
        public var renamed: [Renamed] = []
        public var id: PresetKind { kind }

        /// "3 brushes added (1 as “Chalk 2”), 2 already there"
        public var text: String {
            var a: [String] = []
            if !added.isEmpty {
                let r = renamed.isEmpty ? "" : renamed.count == 1 ? " (one as “\(renamed[0].to)”, beside yours)" : " (\(renamed.count) beside ones of yours with the same name)"
                a.append("\(kind.count(added.count)) added\(r)")
            }
            if !skipped.isEmpty { a.append(added.isEmpty ? "\(kind.count(skipped.count)) already there" : "\(skipped.count) already there") }
            return a.joined(separator: ", ")
        }
    }
    public var lines: [Line] = []
    public var notes: [String] = []
    public var added: Int { lines.reduce(0) { $0 + $1.added.count } }
    public var skipped: Int { lines.reduce(0) { $0 + $1.skipped.count } }
    public subscript(_ k: PresetKind) -> Line { lines.first { $0.kind == k } ?? Line(kind: k) }
    public var summary: String { (lines.map { $0.text + "." } + notes).joined(separator: " ") }
}

extension PresetSet {
    /// Adds these presets to the user's libraries.
    @discardableResult
    public func merge(into home: PresetHome = .user) throws -> PresetMerge {
        guard !isEmpty else { throw PresetProblem("There are no presets to import.") }
        var out = PresetMerge(notes: notes)
        func done(_ l: PresetMerge.Line) { if !l.added.isEmpty || !l.skipped.isEmpty { out.lines.append(l) } }
        // the tiles first: the presets that use them may have to go by another id here
        var ids: [String: String] = [:]
        let tiles = try mergePatterns(&ids, home)
        if !brushes.all.isEmpty { done(try mergeBrushes(PatternReferences.renamed(brushes, ids), home)) }
        if !swatches.all.isEmpty { done(try mergeSwatches(home)) }
        if !gradients.isEmpty { done(try mergeGradients(home)) }
        if !styles.isEmpty { done(try mergeStyles(PatternReferences.renamed(styles, ids), home)) }
        done(tiles)
        if !shapes.isEmpty {
            done(try home.shapes.change { mine in
                merged(.shapes, shapes, into: &mine, theirs: CustomShapes.builtIns, name: \.name, same: { PresetLikeness.alike($0.path, $1.path) }) { s, n in CustomShape(name: n, path: s.path) }
            })
        }
        if !crops.isEmpty {
            done(try home.crops.change { mine in
                merged(.crops, crops, into: &mine, theirs: CropPreset.ratios + CropPreset.sizes, name: \.name, same: { PresetLikeness.alike($0.spec, $1.spec) }) { p, n in CropPreset(n, p.spec) }
            })
        }
        if !toning.isEmpty {
            done(try home.toning.change { mine in
                merged(.toning, toning, into: &mine, theirs: HDRToningPreset.builtIn, name: \.name, same: { PresetLikeness.alike($0.toning, $1.toning) }) { p, n in HDRToningPreset(name: n, toning: p.toning) }
            })
        }
        if !actions.isEmpty {
            let list = try PatternReferences.renamed(actions, ids)
            done(try DocActionStore.update(home.actions) { mine in
                merged(.actions, list, into: &mine, theirs: [], name: \.name, same: { Self.sameSteps($0, $1) }) { a, n in
                    var b = a
                    b.id = UUID(); b.name = n
                    return b
                }
            }.result)
        }
        if !tools.isEmpty {
            for t in tips.values { try BrushTips.save(t, in: home.brushes.tips) }
            let list = try PatternReferences.renamed(tools, ids)
            done(try home.tools.change { mine in
                merged(.tools, list, into: &mine, theirs: ToolPreset.builtIn, name: \.name, same: { PresetLikeness.alike($0.bare, $1.bare) }) { p, n in
                    var q = p
                    q.id = UUID().uuidString; q.name = n
                    return q
                }
            })
        }
        return out
    }

    /// The rule, for a plain list. `theirs`: Photon's own, whose names are taken too.
    private func merged<P>(_ k: PresetKind, _ new: [P], into mine: inout [P], theirs: [P], name: (P) -> String, same: (P, P) -> Bool, make: (P, String) -> P) -> PresetMerge.Line {
        var line = PresetMerge.Line(kind: k)
        for p in new {
            let n = name(p)
            if (theirs + mine).contains(where: { PresetNames.from(n, name($0)) && same($0, p) }) { line.skipped.append(n); continue }
            let free = PresetNames.free(n) { x in (theirs + mine).contains { PresetNames.same(name($0), x) } }
            mine.append(make(p, free))
            line.added.append(free)
            if free != n { line.renamed.append(.init(from: n, to: free)) }
        }
        return line
    }

    /// The names and ids of steps don't matter, only what they do.
    private static func sameSteps(_ a: DocAction, _ b: DocAction) -> Bool {
        a.steps.count == b.steps.count && zip(a.steps, b.steps).allSatisfy { $0.enabled == $1.enabled && $0.title == $1.title && PresetLikeness.alike($0.command, $1.command) }
    }

    // MARK: Patterns

    /// `ids`: the id each of the file's patterns goes by here.
    private func mergePatterns(_ ids: inout [String: String], _ home: PresetHome) throws -> PresetMerge.Line {
        var line = PresetMerge.Line(kind: .patterns)
        let library = home.patterns, chosen = Set(patterns.map(\.id)), all = patterns + carried
        guard !all.isEmpty else { return line }
        try library.holding {
            for p in all {
                if BuiltInPattern(id: p.id) != nil { if chosen.contains(p.id) { line.skipped.append(p.name) }; continue }
                let mine = library.entries
                // the same one, renamed here or not, or the same picture by the same name
                let there = mine.first { $0.id == p.id && library.preset($0)?.looksLike(p) == true }
                    ?? mine.first { PresetNames.from(p.name, $0.name) && $0.width == p.image.width && $0.height == p.image.height && library.preset($0)?.looksLike(p) == true }
                if let there {
                    ids[p.id] = there.id
                    if chosen.contains(p.id) { line.skipped.append(p.name) }
                    continue
                }
                let free = PresetNames.free(p.name) { x in mine.contains { PresetNames.same($0.name, x) } || BuiltInPattern.allCases.contains { PresetNames.same($0.label, x) } }
                let id = mine.contains { $0.id == p.id } || !Self.isFileName(p.id) ? UUID().uuidString : p.id
                try library.add(p, id: id, name: free)
                ids[p.id] = id
                line.added.append(free)
                if free != p.name { line.renamed.append(.init(from: p.name, to: free)) }
            }
        }
        return line
    }

    private static func isFileName(_ id: String) -> Bool {
        !id.isEmpty && id.count < 100 && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }

    // MARK: The ones in groups

    private func mergeBrushes(_ new: BrushSheet, _ home: PresetHome) throws -> PresetMerge.Line {
        let library = home.brushes
        for t in tips.values { try BrushTips.save(t, in: library.tips) }
        return try library.change { mine in
            var line = PresetMerge.Line(kind: .brushes)
            var have = mine.all
            // what the user's would be, had they come in such a file too
            if rounded.contains(.brushes) {
                let names = new.all.map(\.name), mine = have.filter { h in names.contains { PresetNames.from($0, h.name) } }
                if !mine.isEmpty, let d = try? BrushFile.data(BrushSheet(loose: mine)), let r = try? BrushFile.read(d).sheet.loose { have += r }
            }
            func add(_ p: BrushPreset, to group: UUID?) {
                if have.contains(where: { PresetNames.from(p.name, $0.name) && Self.same($0, p) }) { line.skipped.append(p.name); return }
                let free = PresetNames.free(p.name) { x in have.contains { PresetNames.same($0.name, x) } }
                var q = p
                q.id = UUID(); q.name = free
                mine.add(q, to: group); have.append(q)
                line.added.append(free)
                if free != p.name { line.renamed.append(.init(from: p.name, to: free)) }
            }
            for g in new.groups {
                let id = mine.groups.first { PresetNames.same($0.name, g.name) }?.id
                let group = id ?? UUID()
                if id == nil { mine.groups.append(BrushGroup(g.name, id: group)) }
                for p in g.brushes { add(p, to: group) }
                if id == nil { mine.groups.removeAll { $0.id == group && $0.brushes.isEmpty } }
            }
            for p in new.loose { add(p, to: nil) }
            return line
        }
    }

    private static func same(_ a: BrushPreset, _ b: BrushPreset) -> Bool {
        a.keepsSize == b.keepsSize && PresetLikeness.alike(a.brush, b.brush) && PresetLikeness.alike(a.tool, b.tool) && PresetLikeness.alike(a.color, b.color)
    }

    /// Two palettes may both have a white: a swatch is there already when its own group has it.
    private func mergeSwatches(_ home: PresetHome) throws -> PresetMerge.Line {
        try home.swatches.change { mine in
            var line = PresetMerge.Line(kind: .swatches)
            func add(_ list: [Swatch], to have: inout [Swatch]) {
                var known = have
                if rounded.contains(.swatches), !have.isEmpty {
                    for f in [SwatchFile.Format.ase, .aco] { if let d = try? SwatchFile.data(SwatchSheet(loose: have), as: f), let r = try? SwatchFile.read(d) { known += r.all } }
                }
                for s in list {
                    if known.contains(where: { PresetNames.from(s.name, $0.name) && PresetLikeness.alike($0.color, s.color) }) { line.skipped.append(s.name); continue }
                    let free = PresetNames.free(s.name) { x in known.contains { PresetNames.same($0.name, x) } }
                    let q = Swatch(free, s.color)
                    have.append(q); known.append(q)
                    line.added.append(free)
                    if free != s.name { line.renamed.append(.init(from: s.name, to: free)) }
                }
            }
            for g in swatches.groups {
                if let i = mine.groups.firstIndex(where: { PresetNames.same($0.name, g.name) }) { add(g.swatches, to: &mine.groups[i].swatches); continue }
                var new: [Swatch] = []
                add(g.swatches, to: &new)
                mine.groups.append(SwatchGroup(g.name, new))
            }
            add(swatches.loose, to: &mine.loose)
            return line
        }
    }

    private func mergeGradients(_ home: PresetHome) throws -> PresetMerge.Line {
        let library = home.gradients
        return try library.change { mine in
            var known = GradientPreset.builtIn() + mine
            if rounded.contains(.gradients), let d = try? GradientFile.data(known.map { GradientPreset($0.name, $0.gradient) }), let r = try? GradientFile.read(d) { known += r.gradients }
            var line = PresetMerge.Line(kind: .gradients)
            let groups = library.groups
            for p in gradients {
                if known.contains(where: { PresetNames.from(p.name, $0.name) && ($0.gradient.looksLike(p.gradient) || PresetLikeness.alike($0.gradient, p.gradient)) }) { line.skipped.append(p.name); continue }
                let free = PresetNames.free(p.name) { x in known.contains { PresetNames.same($0.name, x) } }
                let q = GradientPreset(free, p.gradient, group: p.group.map { g in groups.first { PresetNames.same($0, g) } ?? g })
                mine.append(q); known.append(q)
                if let g = q.group { try library.addGroup(g) }
                line.added.append(free)
                if free != p.name { line.renamed.append(.init(from: p.name, to: free)) }
            }
            return line
        }
    }

    private func mergeStyles(_ new: [StylePreset], _ home: PresetHome) throws -> PresetMerge.Line {
        /// All but its id and name.
        func bare(_ p: StylePreset) -> StylePreset { var q = p; q.id = ""; q.name = ""; return q }
        return try home.styles.change { mine in
            merged(.styles, new, into: &mine, theirs: StylePreset.builtIn, name: \.name, same: { PresetLikeness.alike(bare($0), bare($1)) }) { p, n in
                var q = p
                q.id = UUID().uuidString; q.name = n
                return q
            }
        }
    }
}

/// Whether two values are the same, give or take what a number loses on its way through a file.
enum PresetLikeness {
    static func alike<T: Encodable & Equatable>(_ a: T, _ b: T) -> Bool {
        if a == b { return true }
        let e = JSONEncoder()
        guard let x = try? JSONSerialization.jsonObject(with: e.encode([a])), let y = try? JSONSerialization.jsonObject(with: e.encode([b])) else { return false }
        return alike(x, y)
    }

    private static func alike(_ a: Any, _ b: Any) -> Bool {
        switch (a, b) {
        case let (x as [Any], y as [Any]): return x.count == y.count && zip(x, y).allSatisfy { alike($0, $1) }
        case let (x as [String: Any], y as [String: Any]):
            // what a step or a layer is called inside, new each time Photon makes its own actions
            return x.count == y.count && x.allSatisfy { k, v in y[k].map { k == "id" && isUUID(v) && isUUID($0) || alike(v, $0) } == true }
        case let (x as NSNumber, y as NSNumber): return x == y || abs(x.doubleValue - y.doubleValue) <= 1e-4 * max(1, abs(x.doubleValue), abs(y.doubleValue)) && !isBool(x) && !isBool(y)
        case let (x as NSString, y as NSString): return x == y
        default: return a is NSNull && b is NSNull
        }
    }
    private static func isUUID(_ v: Any) -> Bool { (v as? String).flatMap(UUID.init(uuidString:)) != nil }
    private static func isBool(_ n: NSNumber) -> Bool { CFGetTypeID(n) == CFBooleanGetTypeID() }
}
