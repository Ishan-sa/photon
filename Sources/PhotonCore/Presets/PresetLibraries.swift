import Foundation

/// The Preset Manager's buttons: rename, delete and reorder, in whichever library a kind has.
public enum PresetLibraries {
    /// The user's presets of a kind, then Photon's own when they're kept apart.
    public static func items(_ k: PresetKind, in home: PresetHome = .user) -> [PresetItem] {
        own(k, home) + (k == .patterns ? BuiltInPattern.allCases.map { PresetItem(id: $0.id, name: $0.label, group: nil, builtIn: true) } : PresetSet.builtIn([k]).items(k))
    }
    static func own(_ k: PresetKind, _ home: PresetHome) -> [PresetItem] {
        k == .patterns ? home.patterns.entries.map { PresetItem(id: $0.id, name: $0.name, group: nil, builtIn: false) } : listed(k, in: home).items(k)
    }

    /// The user's presets of a kind to show in a list, without their tips and tiles (and so not patterns).
    public static func listed(_ k: PresetKind, in home: PresetHome = .user) -> PresetSet {
        var s = PresetSet()
        switch k {
        case .brushes: s.brushes = home.brushes.sheet
        case .swatches: s.swatches = home.swatches.sheet
        case .gradients: s.gradients = home.gradients.saved; s.gradientGroups = home.gradients.groups
        case .styles: s.styles = home.styles.saved
        case .patterns: break
        case .shapes: s.shapes = home.shapes.defined
        case .crops: s.crops = home.crops.saved
        case .toning: s.toning = home.toning.saved()
        case .actions: s.actions = DocActionStore.load(from: home.actions)
        case .tools: s.tools = home.tools.saved
        }
        return s
    }

    /// The presets with these ids, the user's and Photon's, with what they need.
    public static func set(_ ids: [PresetKind: Set<String>], in home: PresetHome = .user) -> PresetSet {
        let kinds = Array(ids.keys)
        var s = PresetSet.library(kinds, in: home).picking(ids)
        s.append(PresetSet.builtIn(kinds).picking(ids))
        return s
    }

    private static func mine(_ k: PresetKind, _ ids: [String], _ what: String, _ home: PresetHome) throws -> [PresetItem] {
        let all = items(k, in: home)
        return try ids.map { id in
            guard let i = all.first(where: { $0.id == id }) else { throw PresetProblem("That \(k.one) isn't there any more.") }
            guard !i.builtIn else { throw PresetProblem("“\(i.name)” comes with Photon and can't be \(what).") }
            return i
        }
    }

    public static func rename(_ k: PresetKind, _ id: String, to name: String, in home: PresetHome = .user) throws {
        let was = try mine(k, [id], "renamed", home)[0], n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else { throw PresetProblem("Give the \(k.one) a name.") }
        guard n != was.name else { return }
        if k.uniqueNames, items(k, in: home).contains(where: { $0.id != id && PresetNames.same($0.name, n) }) { throw PresetProblem("There's already a \(k.one) called “\(n)”.") }
        switch k {
        case .brushes: try home.brushes.change { s in UUID(uuidString: id).map { s.rename($0, to: n) } }
        case .swatches: try home.swatches.change { s in UUID(uuidString: id).map { s.rename($0, to: n) } }
        case .gradients: try home.gradients.rename(id, to: n)
        case .styles: try home.styles.rename(id, to: n)
        case .patterns: try home.patterns.rename(id, to: n)
        case .shapes: try home.shapes.rename(id, to: n)
        case .crops: try home.crops.change { l in l.firstIndex { $0.id == id }.map { l[$0].name = n } }
        case .toning: try home.toning.change { l in l.firstIndex { $0.id == id }.map { l[$0].name = n } }
        case .tools: try home.tools.change { l in l.firstIndex { $0.id == id }.map { l[$0].name = n } }
        case .actions: try DocActionStore.update(home.actions) { l in l.firstIndex { $0.id.uuidString == id }.map { l[$0].name = n } }
        }
    }

    public static func delete(_ k: PresetKind, _ ids: [String], in home: PresetHome = .user) throws {
        let gone = Set(try mine(k, ids, "deleted", home).map(\.id))
        guard !gone.isEmpty else { return }
        switch k {
        case .brushes: try home.brushes.change { s in gone.compactMap(UUID.init).forEach { s.remove($0) } }
        case .swatches: try home.swatches.change { s in gone.compactMap(UUID.init).forEach { s.remove($0) } }
        case .gradients: try home.gradients.change { $0.removeAll { gone.contains($0.id) } }
        case .styles: try home.styles.change { $0.removeAll { gone.contains($0.id) } }
        case .patterns: for id in gone { try home.patterns.remove(id) }
        case .shapes: try home.shapes.change { $0.removeAll { gone.contains($0.id) } }
        case .crops: try home.crops.change { $0.removeAll { gone.contains($0.id) } }
        case .toning: try home.toning.change { $0.removeAll { gone.contains($0.id) } }
        case .tools: try home.tools.change { $0.removeAll { gone.contains($0.id) } }
        case .actions: try DocActionStore.update(home.actions) { $0.removeAll { gone.contains($0.id.uuidString) } }
        }
    }

    /// Puts presets, in the order they have now, in front of `before` (and in its group), or at the end
    /// of the group the first of them is in.
    public static func move(_ k: PresetKind, _ ids: [String], before: String?, in home: PresetHome = .user) throws {
        guard k.hasOrder else { throw PresetProblem("\(k.label) presets are listed by name.") }
        let set = Set(try mine(k, ids, "moved", home).map(\.id)), list = own(k, home).filter { set.contains($0.id) }
        guard let first = list.first, before.map({ !set.contains($0) }) ?? true else { return }
        if let before { _ = try mine(k, [before], "moved", home) }
        func reorder<P>(_ l: inout [P], _ id: (P) -> String) {
            let moving = l.filter { set.contains(id($0)) }
            l.removeAll { set.contains(id($0)) }
            l.insert(contentsOf: moving, at: before.flatMap { b in l.firstIndex { id($0) == b } } ?? l.count)
        }
        switch k {
        case .brushes:
            try home.brushes.change { s in
                let to = before.flatMap(UUID.init) ?? UUID(uuidString: first.id).flatMap { s.group(of: $0)?.id }
                for i in list { if let u = UUID(uuidString: i.id) { s.move(u, before: to) } }
            }
        case .swatches:
            try home.swatches.change { s in
                let to = before.flatMap(UUID.init) ?? UUID(uuidString: first.id).flatMap { s.group(of: $0)?.id }
                for i in list { if let u = UUID(uuidString: i.id) { s.move(u, before: to) } }
            }
        case .gradients:
            let group = before.map { b in own(k, home).first { $0.id == b }?.group } ?? first.group
            try home.gradients.change { l in
                for i in l.indices where set.contains(l[i].id) { l[i].group = group }
                reorder(&l, \.id)
            }
        case .styles: try home.styles.change { reorder(&$0, \.id) }
        case .patterns: try home.patterns.reorder { reorder(&$0, \.id) }
        case .shapes: try home.shapes.change { reorder(&$0, \.id) }
        case .crops: try home.crops.change { reorder(&$0, \.id) }
        case .tools: try home.tools.change { reorder(&$0, \.id) }
        case .actions: try DocActionStore.update(home.actions) { reorder(&$0) { $0.id.uuidString } }
        case .toning: break
        }
    }

    /// Move Up and Move Down: one place, inside their group.
    public static func nudge(_ k: PresetKind, _ ids: [String], up: Bool, in home: PresetHome = .user) throws {
        let set = Set(ids), all = own(k, home)
        guard let g = all.first(where: { set.contains($0.id) })?.group ?? Optional("") else { return }
        let peers = all.filter { ($0.group ?? "") == g }, at = peers.indices.filter { set.contains(peers[$0].id) }
        guard let a = at.first, let z = at.last else { return }
        let moving = at.map { peers[$0].id }
        if up {
            guard a > 0 else { return }
            try move(k, moving, before: peers[a - 1].id, in: home)
        } else {
            let after = peers[(z + 1)...].dropFirst().first
            guard z + 1 < peers.count else { return }
            try move(k, moving, before: after?.id, in: home)
        }
    }

    /// Load…: a file's presets of one kind (and the tiles they need) after the user's.
    @discardableResult
    public static func load(_ k: PresetKind, from url: URL, into home: PresetHome = .user) throws -> PresetMerge {
        let s = try PresetFile.read(url), only = s.only([k])
        guard !only.items(k).isEmpty else { throw PresetProblem("“\(url.lastPathComponent)” has no \(k.label.lowercased()) in it.") }
        return try only.merge(into: home)
    }
}
