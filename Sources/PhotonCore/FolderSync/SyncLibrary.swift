import Foundation

/// The library's own things taken apart the way a photo's are: `col/<id>/kind` (that it's there), `/name`,
/// `/parent`, `/rules`, `/in/<photo>` (its place, and its stack there), and `kw/<name>` for each keyword in the list. A photo in a
/// collection is its content's id (and `~<copy>` for a virtual copy), never a path.
enum SyncLibrary {
    static func key(_ id: String, _ part: String) -> String { "col/" + id + "/" + part }

    /// The shared ids of what's in the shared values and not deleted.
    static func alive(_ r: SyncRecord) -> [String] {
        r.values.compactMap { k, v in
            guard k.hasPrefix("col/"), k.hasSuffix("/kind"), v.latest(keep: true)?.value != nil else { return nil }
            let id = String(k.dropFirst(4).dropLast(5))
            return UUID(uuidString: id)?.uuidString == id ? id : nil
        }.sorted()
    }

    /// Gives each collection here its shared id. Sets and smart collections get one made from their name and
    /// rules, so Lightroom's own (every Mac starts with them) and sets of the same name are one on all Macs.
    static func assignIDs(_ lib: CollectionLibrary, _ r: SyncRecord, _ s: inout SyncShadow) {
        var used = Set(s.ids.values)
        for c in lib.collections where s.ids[c.id.uuidString] == nil {
            var id = c.id.uuidString
            if c.kind != .collection {
                let rules = c.rules.flatMap { try? SyncValue(encoding: $0).hash16 } ?? ""
                let made = SyncID.uuid(c.kind.rawValue, lib.path(of: c.id).lowercased(), rules).uuidString
                let there = r.values[key(made, "kind")]?.latest(keep: true)?.value != nil
                let sameName = r.values[key(made, "name")]?.latest(keep: true)?.value?.string?.lowercased() == c.name.lowercased()
                if !used.contains(made), !there || sameName { id = made }
            }
            if used.contains(id) { id = UUID().uuidString }
            used.insert(id)
            s.ids[c.id.uuidString] = id
        }
    }

    static func values(_ lib: CollectionLibrary, _ s: SyncShadow) throws -> [String: SyncValue] {
        var out: [String: SyncValue] = [:]
        for c in lib.collections {
            guard let id = s.ids[c.id.uuidString] else { continue }
            out[key(id, "kind")] = .string(c.kind.rawValue)
            out[key(id, "name")] = .string(c.name)
            if let p = c.parent.flatMap({ s.ids[$0.uuidString] }) { out[key(id, "parent")] = .string(p) }
            if c.kind == .smart, let r = c.rules { out[key(id, "rules")] = try SyncValue(encoding: r) }
            for (i, p) in c.photos.enumerated() {
                guard let m = s.members[p] else { continue }
                var v: [String: SyncValue] = ["o": .int(Int64(i))]
                if let k = c.stacks[p] { v["s"] = try SyncValue(encoding: k) }
                out[key(id, "in/" + m)] = .object(v)
            }
        }
        return out
    }

    static func values(_ list: KeywordList) throws -> [String: SyncValue] {
        var out: [String: SyncValue] = [:]
        for t in list.tags { out["kw/" + KeywordList.key(t.name)] = try SyncValue(encoding: t) }
        return out
    }

    struct Projection { var library: CollectionLibrary; var held: Set<String> = []; var waiting = 0 }

    /// The collections here with the shared values put in. `path`: where a photo is on this Mac, if it is.
    static func putting(_ r: SyncRecord, into lib: CollectionLibrary, _ s: inout SyncShadow, macName: (String) -> String, path: (String) -> String?) -> Projection {
        var out = Projection(library: lib)
        let ids = alive(r), here = Set(ids)
        func shown(_ id: String, _ part: String) -> SyncValue? { r.values[key(id, part)]?.latest(keep: true)?.value }
        var local = Dictionary(s.ids.map { ($1, $0) }, uniquingKeysWith: { min($0, $1) })
        var inside: [String: [(m: String, on: Bool, o: Double, s: PhotoStack?)]] = [:]
        for (k, reg) in r.values where k.hasPrefix("col/") {
            guard let at = k.range(of: "/in/") else { continue }
            let id = String(k[k.index(k.startIndex, offsetBy: 4)..<at.lowerBound])
            guard here.contains(id) else { continue }
            let v = reg.latest(keep: true)?.value
            inside[id, default: []].append((String(k[at.upperBound...]), v != nil, v?["o"]?.number ?? 0, v?["s"].flatMap { try? $0.decode(PhotoStack.self).value }))
        }

        // parents: only sets that are there, and never in a circle
        var parent: [String: String] = [:]
        let sets = Set(ids.filter { shown($0, "kind")?.string == CollectionKind.set.rawValue })
        for id in ids { if let p = shown(id, "parent")?.string, sets.contains(p), p != id { parent[id] = p } }
        for id in ids {
            var seen: [String] = [id], cur = id
            while let p = parent[cur] {
                if let i = seen.firstIndex(of: p) { parent[seen[i...].min()!] = nil; break }
                seen.append(p); cur = p
            }
        }

        // two of one name in one place: the others say which Mac they're from
        var names: [String: String] = [:], taken = Set<String>()
        func place(_ id: String, _ n: String) -> String { (parent[id] ?? "") + "/" + n.lowercased() }
        for id in ids {
            let clean = String((shown(id, "name")?.string ?? "Untitled").prefix(500))
            var n = clean, i = 2
            if !taken.insert(place(id, n)).inserted {
                let from = macName(r.values[key(id, "kind")]?.latest(keep: true)?.mac ?? "")
                n = "\(clean) (\(from))"
                while !taken.insert(place(id, n)).inserted { n = "\(clean) (\(from) \(i))"; i += 1 }
            }
            names[id] = n
        }

        var known: [String: PhotoCollection] = [:]
        for c in lib.collections { if let id = s.ids[c.id.uuidString] { known[id] = c } }
        for id in ids where local[id] == nil {
            guard shown(id, "kind")?.string.flatMap(CollectionKind.init) != nil else { continue }
            let free = s.ids[id] == nil && lib[UUID(uuidString: id)!] == nil
            local[id] = free ? id : UUID().uuidString
        }
        var made: [String: PhotoCollection] = [:]
        for id in ids {
            guard let kind = shown(id, "kind")?.string.flatMap(CollectionKind.init), let l = local[id].flatMap(UUID.init) else { out.held.insert(id); continue }
            var c = known[id] ?? PhotoCollection(id: l, name: "", kind: kind)
            if kind == .smart {
                let v = shown(id, "rules")
                if let v, v.isSafe, let (g, whole) = try? v.decode(SmartRuleGroup.self), whole, (try? SyncValue(encoding: g)) == v { c.rules = g }
                else if known[id] == nil || v != nil { out.held.insert(id); if known[id] == nil { continue } }
            }
            c.name = names[id]!
            c.parent = parent[id].flatMap { local[$0] }.flatMap(UUID.init)
            if kind == .collection {
                var have = Set<String>(), off = Set<String>(), more: [(Double, String, String)] = []
                for p in c.photos { if let m = s.members[p] { have.insert(m) } }
                for x in inside[id] ?? [] {
                    if !x.on { off.insert(x.m) } else if !have.contains(x.m) {
                        if let p = path(x.m) { more.append((x.o, x.m, p)) } else { out.waiting += 1 }
                    }
                }
                c.take(out: Set(c.photos.filter { p in s.members[p].map(off.contains) ?? false }))
                for (_, m, p) in more.sorted(by: { ($0.0, $0.1) < ($1.0, $1.1) }) where !c.photos.contains(p) { c.photos.append(p); s.members[p] = m }
                // its stacks
                let stacks = Dictionary((inside[id] ?? []).filter(\.on).map { ($0.m, $0.s) }, uniquingKeysWith: { a, _ in a })
                for p in c.photos { if let m = s.members[p], let k = stacks[m] { c.stacks[p] = k } }
            }
            made[id] = c
            s.ids[l.uuidString] = id
        }
        // the order here stays; new ones go last; deleted ones go
        var list: [PhotoCollection] = []
        for c in lib.collections {
            guard let id = s.ids[c.id.uuidString] else { list.append(c); continue }
            if let m = made.removeValue(forKey: id) { list.append(m) } else if out.held.contains(id) || r.values[key(id, "kind")] == nil { list.append(c) }
        }
        list += made.keys.sorted().map { made[$0]! }
        let kept = Set(list.map(\.id))
        for i in list.indices { if let p = list[i].parent, !kept.contains(p) { list[i].parent = nil } }
        out.library.collections = list
        if let t = out.library.target, !kept.contains(t) { out.library.target = nil }
        return out
    }

    static func putting(_ r: SyncRecord, into list: KeywordList, skip: (String, SyncValue?) -> Bool) -> (list: KeywordList, held: Set<String>) {
        var held = Set<String>(), tags = list.tags, new: [KeywordTag] = []
        let at = Dictionary(tags.enumerated().map { (KeywordList.key($1.name), $0) }, uniquingKeysWith: { a, _ in a })
        var gone = Set<Int>()
        for (k, reg) in r.values where k.hasPrefix("kw/") {
            let v = reg.latest(keep: true)?.value, n = String(k.dropFirst(3))
            if skip(n, v) { continue }
            guard let v else { if let i = at[n] { gone.insert(i) }; continue }
            guard v.isSafe, let t = try? v.decode(KeywordTag.self).value, (try? SyncValue(encoding: t)) == v, KeywordList.key(t.name) == n, (try? KeywordList.checked(t.name)) == t.name else { held.insert(k); continue }
            if let i = at[n] { tags[i] = t } else { new.append(t) }
        }
        tags = tags.enumerated().filter { !gone.contains($0.offset) }.map(\.element) + new.sorted { $0.name < $1.name }
        return (KeywordList(tags), held)
    }
}
