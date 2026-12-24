import Foundation

// Collections and the keyword list in a sync, sending, and the clashes.

extension SyncPass {
    private static func isPersonTag(_ n: String, _ v: SyncValue?, _ names: Set<String>, on: Bool) -> Bool { !on && (names.contains(n) || v?["person"]?.bool == true) }
    private func isPersonTag(_ n: String, _ v: SyncValue?) -> Bool { Self.isPersonTag(n, v, personNames, on: settings.people) }

    mutating func library(_ c: Collections, _ files: [(key: String, url: URL, stamp: String)], photosChanged: Bool) throws {
        let cs = CollectionStore(folder: env.library), ks = KeywordStore(folder: env.library)
        func stamp() -> String { (SafeFiles.stamp(cs.file) ?? "-") + "|" + (SafeFiles.stamp(ks.file) ?? "-") }
        let start = stamp()
        guard photosChanged || !files.isEmpty || index.libraryStamp != start || index.library.retry || index.library.sent == nil
                || SafeFiles.stamp(sync.stateURL(FolderSync.libraryKey)) != index.library.state || SafeFiles.stamp(folder.mac(device.id).appendingPathComponent("library.json")) != index.remote[device.id + "/library.json"] else { return }
        var state = try sync.loadState(FolderSync.libraryKey)
        let was = state, key = FolderSync.libraryKey
        var r = state.records[key] ?? SyncRecord(), s = state.shadows[key] ?? SyncShadow(), info = SyncIndex.Shard(state: nil, sent: index.library.sent)
        var joined: [(String, String)] = []
        for f in files {
            let mac = String(f.key.prefix(16))
            guard let v = read(f.url, mac: mac) else { continue }
            guard v["kind"]?.string == "library", let (rec, whole) = v["records"]?[key].flatMap(SyncRecord.read) else { problem("“\(f.url.lastPathComponent)” from \(macName(mac)) can't be read, so it was skipped."); continue }
            if !whole { problem("Part of “\(f.url.lastPathComponent)” from \(macName(mac)) can't be read, so that part was skipped.") }
            r = r.joined(rec)
            joined.append((f.key, f.stamp))
        }
        device.n = max(device.n, r.highest(device.id))

        // where a photo in a collection is here, and what a path here is
        var copies: [String: [String: Int]] = [:]
        func copiesOf(_ id: String) -> [String: Int] {
            if let c = copies[id] { return c }
            let sh = (try? sync.loadState(String(id.prefix(2))))?.shadows ?? [:]
            for (k, v) in sh { copies[k] = v.copies }
            return copies[id] ?? [:]
        }
        let byID = byID
        func path(_ m: String) -> String? {
            let p = m.split(separator: "~", maxSplits: 1).map(String.init)
            guard let id = p.first, SyncID.isPhoto(id), let here = byID[id]?.sorted().first else { return nil }
            guard p.count == 2 else { return here }
            return copiesOf(id)[p[1]].map { VirtualCopy.id(for: URL(fileURLWithPath: here, isDirectory: false), index: $0).path }
        }
        func member(_ p: String) -> String? {
            let u = URL(fileURLWithPath: p, isDirectory: false), m = VirtualCopy.parse(u)
            guard let id = index.photos[(m?.master ?? u).path]?.id else { return nil }
            guard let m else { return id }
            return copiesOf(id).first { $0.value == m.index }.map { id + "~" + $0.key }
        }

        // collections
        var lib = c.library
        if c.ok {
            let known = s.marks.keys.contains { $0.hasPrefix("col/") }
            // a file that's gone, or a new one with none of the collections it had, is a new start and not a clear-out
            if known, c.data == nil || (!lib.collections.isEmpty && !lib.collections.contains { s.ids[$0.id.uuidString] != nil }) {
                s.ids = [:]; s.members = [:]; s.marks = s.marks.filter { !$0.key.hasPrefix("col/") }
            }
            for col in lib.collections { for p in col.photos where s.members[p] == nil || FileManager.default.fileExists(atPath: VirtualCopy.master(of: URL(fileURLWithPath: p, isDirectory: false)).path) { if let m = member(p) { s.members[p] = m } } }
            SyncLibrary.assignIDs(lib, r, &s)
            var local = try SyncLibrary.values(lib, s)
            var probe = s
            let p = SyncLibrary.putting(r, into: lib, &probe, macName: macName, path: path)
            let shown = try SyncLibrary.values(p.library, probe)
            // a collection that's gone: only that is said, so one changed elsewhere comes back whole
            let here = Set(lib.collections.compactMap { s.ids[$0.id.uuidString] })
            for id in Set(s.marks.keys.filter { $0.hasPrefix("col/") && $0.hasSuffix("/kind") }.map { String($0.dropFirst(4).dropLast(5)) }).subtracting(here).sorted() {
                let k = SyncLibrary.key(id, "kind")
                var e = next()
                e.value = nil
                let new = SyncRegister(e, over: s.marks[k]!.seen)
                r.values[k] = r.values[k]?.joined(new) ?? new
                s.marks = s.marks.filter { !$0.key.hasPrefix("col/" + id + "/") }
                s.ids = s.ids.filter { $0.value != id }
            }
            // a photo that isn't on this Mac any more leaves no collection because of that
            for k in s.marks.keys where k.hasPrefix("col/") && local[k] == nil {
                guard let at = k.range(of: "/in/") else { continue }
                if path(String(k[at.upperBound...])) == nil { s.marks[k] = nil }
            }
            // one made again under an id that was deleted starts afresh
            for id in here where s.marks[SyncLibrary.key(id, "kind")] == nil {
                if let reg = r.values[SyncLibrary.key(id, "kind")], reg.latest(keep: true)?.value == nil {
                    for (k, v) in r.values where k.hasPrefix("col/" + id + "/") { s.marks[k] = .init(hash: "-", seen: v.seen) }
                }
            }
            let new = takeIn(local, "", &r, &s, shown: shown) { k, _ in !k.hasPrefix("col/") }
            for id in Set(new.compactMap { $0.hasPrefix("col/") ? String($0.dropFirst(4).prefix(36)) : nil }).sorted() where !new.contains(SyncLibrary.key(id, "kind")) {
                if let v = local[SyncLibrary.key(id, "kind")] { again(SyncLibrary.key(id, "kind"), v, &r, &s) }
            }
            local = [:]
        }

        // keywords
        var words = KeywordList(), wordsData: Data?, wordsOK = false
        if let d = try? Data(contentsOf: ks.file) {
            if let (l, whole) = try? LibraryFile.decode(KeywordList.self, d), whole, l.version <= KeywordList.currentVersion { words = l; wordsData = d; wordsOK = true }
            else { problem("Photon's keyword list is damaged or from a newer Photon, so it wasn't synced.") }
        } else { wordsOK = !FileManager.default.fileExists(atPath: ks.file.path) }
        if wordsOK {
            let known = s.marks.keys.filter { $0.hasPrefix("kw/") }
            if !known.isEmpty, wordsData == nil || (!words.tags.isEmpty && !words.tags.contains { s.marks["kw/" + KeywordList.key($0.name)] != nil }) { for k in known { s.marks[k] = nil } }
            let shown = try SyncLibrary.values(SyncLibrary.putting(r, into: words, skip: isPersonTag).list)
            let people = settings.people, names = personNames
            _ = takeIn(try SyncLibrary.values(words), "", &r, &s, shown: shown) { k, v in !k.hasPrefix("kw/") || Self.isPersonTag(String(k.dropFirst(3)), v, names, on: people) }
        }

        state.records[key] = r; state.shadows[key] = s
        try keepNumbers()
        if state != was { try step("state"); try sync.saveState(state, key) }
        let taken = state

        // into the files here
        if c.ok {
            var after = s
            let p = SyncLibrary.putting(r, into: lib, &after, macName: macName, path: path)
            var ok = true
            if p.library != lib || (c.data == nil && !p.library.collections.isEmpty) {
                ok = try replace(cs.file, c.data) { try cs.save(p.library) }
                if ok { lib = p.library; status.received += 1 } else { info.retry = true }
            }
            if ok {
                s = after
                for (k, v) in try SyncLibrary.values(lib, s) { s.marks[k] = .init(hash: SyncPhoto.mark(k, v), seen: r.values[k]?.seen ?? s.marks[k]?.seen ?? [:]) }
                let list = try SyncLibrary.values(lib, s)
                for (k, reg) in r.values where k.hasPrefix("col/") && list[k] == nil && reg.latest(keep: true)?.value == nil && s.marks[k] != nil { s.marks[k] = .init(hash: "", seen: reg.seen) }
                let here = Set(lib.collections.map(\.id.uuidString))
                let dead = Set(s.ids.filter { !here.contains($0.key) }.map(\.value)).subtracting(lib.collections.compactMap { s.ids[$0.id.uuidString] })
                s.ids = s.ids.filter { here.contains($0.key) }
                if !dead.isEmpty { s.marks = s.marks.filter { k, _ in !(k.hasPrefix("col/") && dead.contains(String(k.dropFirst(4).prefix(36)))) } }
                for k in s.marks.keys where k.hasPrefix("col/") && list[k] == nil && !here.contains(where: { s.ids[$0] == String(k.dropFirst(4).prefix(36)) }) { s.marks[k] = nil }
            }
            if !p.held.isEmpty { problem("Some collections are from a newer Photon. They wait until this Mac has it.") }
        }
        if wordsOK {
            let p = SyncLibrary.putting(r, into: words, skip: isPersonTag)
            var ok = true
            if p.list != words {
                ok = try replace(ks.file, wordsData) { try ks.update { $0 = p.list } }
                if ok { words = p.list; status.received += 1 } else { info.retry = true }
            }
            if ok {
                let now = try SyncLibrary.values(words)
                for (k, reg) in r.values where k.hasPrefix("kw/") && !p.held.contains(k) && !isPersonTag(String(k.dropFirst(3)), reg.latest(keep: true)?.value) { s.marks[k] = .init(hash: SyncPhoto.mark(k, now[k]), seen: reg.seen) }
            }
            if !p.held.isEmpty { problem("Some keywords are from a newer Photon. They wait until this Mac has it.") }
        }
        state.shadows[key] = s
        if state != taken { try step("marks"); try sync.saveState(state, key) }

        info.conflicts = libraryConflicts(r)
        try send(key, "library.json", .object(["kind": .string("library"), "records": .object([key: r.json])]), &info) { _ in }
        info.state = SafeFiles.stamp(sync.stateURL(key))
        index.library = info
        // files somebody saved meanwhile are read again next time
        index.libraryStamp = (try? Data(contentsOf: cs.file)).flatMap { try? JSONDecoder().decode(CollectionLibrary.self, from: $0) } == (c.ok && c.data != nil || !lib.collections.isEmpty ? lib : nil) ? stamp() : nil
        for (k, st) in joined { index.remote[k] = st }
    }

    /// Replaces one of the library's files: the earlier one is kept, and it's refused if it changed since it was read.
    private func replace(_ file: URL, _ was: Data?, _ write: () throws -> Void) throws -> Bool {
        func change() throws {
            try FileLock.hold(file) {
                let now = try? Data(contentsOf: file)
                guard now == was, now != nil || !FileManager.default.fileExists(atPath: file.path) else { throw FolderSyncError.changed(file.lastPathComponent) }
                try step("backup")
                if let now { try sync.keepEarlier(file, now) }
                try step("library file")
                try write()
            }
        }
        do { if let h = env.host { return try h.take(file, change) }; try change(); return true } catch FolderSyncError.changed { return false }
    }

    // MARK: Sending

    mutating func send(_ part: String, _ name: String, _ v: SyncValue, _ info: inout SyncIndex.Shard, _ before: (inout SyncPass) throws -> Void) throws {
        let d = SyncFolder.sealed(v), hash = SyncFolder.sha(d), key = device.id + "/" + name
        let file = folder.mac(device.id).appendingPathComponent(name)
        if info.sent == hash, let s = index.remote[key], SafeFiles.stamp(file) == s { return }
        guard d.count <= SyncFolder.maxFile else { problem("There are too many edits to put in one file, so some weren't sent."); return }
        try before(&self)
        try step("send")
        try folder.write(d, name: name, mac: device.id)
        if !device.published { device.published = true; try keepNumbers() }
        index.remote[key] = SafeFiles.stamp(file)
        info.sent = hash
        status.sent += 1
    }

    mutating func sendMac() throws {
        let key = device.id + "/mac.json", file = folder.mac(device.id).appendingPathComponent("mac.json")
        let there = index.remote[key].map { SafeFiles.stamp(file) == $0 } ?? false
        // written when there's news, or once a day so the other Mac can say when this one was last here
        if there, status.sent == 0, let m = index.macs[device.id], m.name == env.macName, now - m.date.timeIntervalSince1970 < 86400, now >= m.date.timeIntervalSince1970 { return }
        try step("send mac")
        try folder.write(SyncFolder.sealed(.object(["kind": .string("mac"), "name": .string(env.macName), "at": .number(now.rounded())])), name: "mac.json", mac: device.id)
        if !device.published { device.published = true; try keepNumbers() }
        index.macs[device.id] = .init(id: device.id, name: env.macName, date: Date(timeIntervalSince1970: now.rounded()))
        index.remote[key] = SafeFiles.stamp(file)
    }

    // MARK: Clashes

    static func conflictID(_ words: String...) -> String { String(SyncFolder.sha(Data(words.joined(separator: "\u{1}").utf8)).prefix(12)) }

    private func choice(_ mac: String, _ at: Double, _ value: String, _ shown: Bool) -> FolderSyncConflict.Choice {
        .init(id: mac, mac: macName(mac), date: Date(timeIntervalSince1970: at), value: String(value.prefix(500)), shown: shown)
    }

    func conflicts(_ id: String, _ r: SyncRecord, path: String?) -> [FolderSyncConflict] {
        var out: [FolderSyncConflict] = []
        for scope in FolderSync.scopes(r) {
            if scope != SyncPhoto.master, r.values[scope + "copy"]?.latest(keep: true)?.value == nil { continue }
            let shown = FolderSync.shown(r, scope: scope)
            var item = String((r.info["name"]?.string ?? "A photo").prefix(255))
            if scope != SyncPhoto.master { item += " (virtual copy)" }
            let there = byID[id] == nil ? nil : path
            var dev: [String] = []
            for (k, reg) in r.values where k.hasPrefix(scope) && reg.isConflict {
                let short = String(k.dropFirst(scope.count))
                if short.hasPrefix("d/") { dev.append(short); continue }
                if FolderSync.isQuiet(short) || (short.hasPrefix("snap/") && shown[short]?.value == nil) { continue }
                let what = short.hasPrefix("snap/") ? "Snapshot “\(shown[short]?.value?["name"]?.string ?? "")”" : SyncPhoto.label(short)
                out.append(.init(id: Self.conflictID(id, scope, short), item: item, path: there, what: what,
                                 choices: reg.distinct.map { choice($0.mac, $0.at, short.hasPrefix("snap/") ? $0.value?["name"]?.string ?? "Deleted" : SyncPhoto.words(short, $0.value), $0.value == shown[short]?.value) },
                                 hasSnapshot: short.hasPrefix("snap/") || short == "before"))
            }
            guard !dev.isEmpty else { continue }
            dev.sort { SyncPhoto.label($0) < SyncPhoto.label($1) }
            var macs: [String: [String: SyncEntry]] = [:]
            for k in dev { for e in r.values[scope + k]!.entries { if macs[e.mac]?[k].map({ SyncEntry.before($0, e) }) ?? true { macs[e.mac, default: [:]][k] = e } } }
            let choices = macs.map { mac, es in
                choice(mac, es.values.map(\.at).max()!, dev.compactMap { k in es[k].map { "\(SyncPhoto.label(k)) \(SyncPhoto.words(k, $0.value ?? SyncPhoto.defaults[k]).lowercased())" } }.joined(separator: ", "),
                       es.allSatisfy { $0.value.value == shown[$0.key]?.value })
            }
            out.append(.init(id: Self.conflictID(id, scope, "d/"), item: item, path: there, what: dev.map(SyncPhoto.label).joined(separator: ", "),
                             choices: choices.sorted { ($0.shown ? 0 : 1, -$0.date.timeIntervalSince1970, $0.id) < ($1.shown ? 0 : 1, -$1.date.timeIntervalSince1970, $1.id) }, hasSnapshot: true))
        }
        return out.sorted { ($0.item, $0.what, $0.id) < ($1.item, $1.what, $1.id) }
    }

    func libraryConflicts(_ r: SyncRecord) -> [FolderSyncConflict] {
        let alive = Set(SyncLibrary.alive(r))
        func name(_ id: String) -> String { String((r.values[SyncLibrary.key(id, "name")]?.latest(keep: true)?.value?.string ?? "A collection").prefix(255)) }
        var out: [FolderSyncConflict] = []
        for (k, reg) in r.values where reg.isConflict {
            guard let shown = reg.latest(keep: true) else { continue }
            var item = "", what = "", words: (SyncValue?) -> String = { _ in "" }
            if k.hasPrefix("col/") {
                let id = String(k.dropFirst(4).prefix(36)), part = String(k.dropFirst(41))
                guard alive.contains(id), ["name", "parent", "rules"].contains(part) else { continue }
                item = name(id); what = ["name": "Name", "parent": "Collection Set", "rules": "Rules"][part]!
                words = { v in part == "parent" ? v?.string.map(name) ?? "At the top" : part == "rules" ? "\(v?["rules"]?.array?.count ?? 0) rules" : v?.string ?? "None" }
            } else if k.hasPrefix("kw/") {
                guard shown.value != nil, reg.entries.allSatisfy({ $0.value != nil }) else { continue }
                if isPersonTag(String(k.dropFirst(3)), shown.value) { continue }
                item = String((shown.value?["name"]?.string ?? String(k.dropFirst(3))).prefix(255)); what = "Keyword"
                words = { v in
                    var w = [v?["parent"]?.string.map { "inside \($0)" } ?? "at the top"]
                    if let s = v?["synonyms"]?.array, !s.isEmpty { w.append("synonyms " + s.compactMap(\.string).joined(separator: ", ")) }
                    if v?["export"]?.bool == false { w.append("not exported") }
                    return w.joined(separator: ", ")
                }
            } else { continue }
            out.append(.init(id: Self.conflictID(FolderSync.libraryKey, k), item: item, path: nil, what: what, choices: reg.distinct.map { choice($0.mac, $0.at, words($0.value), $0.value == shown.value) }, hasSnapshot: false))
        }
        return out.sorted { ($0.item, $0.what, $0.id) < ($1.item, $1.what, $1.id) }
    }

    // MARK: In words

    func finish() -> FolderSyncStatus {
        var st = status
        st.lastSync = Date(timeIntervalSince1970: now)
        st.macs = index.macs.values.filter { $0.id != device.id }.sorted { ($0.name, $0.id) < ($1.name, $1.id) }
        let waiting = index.shards.values.flatMap(\.waiting).filter(\.edits)
        st.photosWaiting = waiting.count
        st.waitingNames = Array(waiting.map(\.name).sorted().prefix(200))
        st.uncertain = Array(Set(status.uncertain + index.shards.values.flatMap(\.uncertain)).sorted().prefix(200))
        st.conflicts = index.library.conflicts.count + index.shards.values.reduce(0) { $0 + $1.conflicts.count }
        st.problems = problems
        if !index.held.isEmpty {
            st.state = .needsYou; st.question = .resets
            st.message = "The edits of \(index.held.count) photos disappeared here at once. They're safe in the sync folder. Bring them back, or say the photos should start over on every Mac."
        } else if !problems.isEmpty { st.state = .problem; st.message = problems[0] }
        else if st.photosToRead > 0 { st.state = .waiting; st.message = "\(st.photosToRead) \(st.photosToRead == 1 ? "photo is" : "photos are") still to be read before \(st.photosToRead == 1 ? "its" : "their") edits sync." }
        else if st.filesArriving > 0 { st.state = .waiting; st.message = "Waiting for \(st.filesArriving) \(st.filesArriving == 1 ? "file" : "files") the sync folder hasn't brought down yet." }
        else { st.state = .upToDate; st.message = "Up to date." }
        return st
    }
}

extension FolderSync {
    /// The things two Macs changed without knowing of each other.
    public func conflicts() -> [FolderSyncConflict] {
        guard let i = load(SyncIndex.self, "index.json") else { return [] }
        return (i.shards.values.flatMap(\.conflicts) + i.library.conflicts).sorted { ($0.item, $0.what, $0.id) < ($1.item, $1.what, $1.id) }
    }

    /// Chooses one Mac's value everywhere (`mac`: a choice's id, or nil for the one showing now). A look that isn't
    /// chosen stays a snapshot. Takes effect at the next sync.
    public func settle(_ conflict: String, mac: String? = nil) throws {
        let s = settings
        guard s.on else { throw FolderSyncError.off }
        let done: Void? = try SyncLock.hold(home) {
            guard var i = load(SyncIndex.self, "index.json") else { throw FolderSyncError.notFound(conflict) }
            var pass = SyncPass(self, s, FolderSyncRequest())
            let part = i.library.conflicts.contains { $0.id == conflict } ? Self.libraryKey : i.shards.first { $0.value.conflicts.contains { $0.id == conflict } }?.key
            guard let part else { throw FolderSyncError.notFound(conflict) }
            var state = try loadState(part)
            for (id, was) in state.records {
                var r = was
                pass.device.n = max(pass.device.n, r.highest(pass.device.id))
                func set(_ k: String, _ v: SyncValue?) {
                    var e = pass.next()
                    e.value = v
                    r.values[k] = SyncRegister(e, over: r.values[k]?.seen ?? [:])
                }
                var found = false
                if part == Self.libraryKey {
                    for (k, reg) in was.values where reg.isConflict && SyncPass.conflictID(Self.libraryKey, k) == conflict {
                        guard let e = mac == nil ? reg.latest(keep: true) : reg.entries.filter({ $0.mac == mac }).max(by: SyncEntry.before) else { throw FolderSyncError.notFound(mac ?? "") }
                        set(k, e.value); found = true
                    }
                } else {
                    for scope in Self.scopes(was) {
                        let shown = Self.shown(was, scope: scope)
                        let look = SyncPass.conflictID(id, scope, "d/") == conflict
                        var chose = mac == nil
                        for (k, reg) in was.values where k.hasPrefix(scope) && reg.isConflict {
                            let short = String(k.dropFirst(scope.count))
                            guard look ? short.hasPrefix("d/") : SyncPass.conflictID(id, scope, short) == conflict else { continue }
                            found = true
                            let e = mac.flatMap { m in reg.entries.filter { $0.mac == m }.max(by: SyncEntry.before) }
                            if e != nil { chose = true }
                            set(k, (e ?? shown[short])?.value)
                        }
                        if found, !chose { throw FolderSyncError.notFound(mac ?? "") }
                        if found, look { pass.keepShown(id, scope, was, &r) }
                        if found { break }
                    }
                }
                guard found else { continue }
                state.records[id] = r
                try pass.keepNumbers()
                try saveState(state, part)
                i.sigs[id] = nil
                i.library.retry = i.library.retry || part == Self.libraryKey
                i.library.conflicts.removeAll { $0.id == conflict }
                i.shards[part]?.conflicts.removeAll { $0.id == conflict }
                if var st = load(FolderSyncStatus.self, "status.json") { st.conflicts = max(0, st.conflicts - 1); try save(st, "status.json") }
                try save(i, "index.json")
                return
            }
            throw FolderSyncError.notFound(conflict)
        }
        if done == nil { throw FolderSyncError.busy }
    }
}
