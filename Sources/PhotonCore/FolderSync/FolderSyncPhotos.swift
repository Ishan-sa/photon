import Foundation

// One part (1/256) of the photos in a sync.

extension SyncPass {
    /// A sidecar as it was read, and its stamp from before reading.
    struct Side { var doc: Sidecar.Document; var stamp: String?; var data: Data? }
    enum SideError: Error { case skip(String) }

    /// Reads a sidecar without changing anything on disk; one that can't be read whole is skipped, never replaced.
    private func side(_ id: URL) throws -> Side {
        for u in [Sidecar.url(for: id), Sidecar.legacyURL(for: id)] {
            guard let stamp = SafeFiles.stamp(u) else { continue }
            guard !env.isPlaceholder(u) else { throw SideError.skip("The edits of “\(id.lastPathComponent)” haven't been downloaded to this Mac yet, so they weren't synced.") }
            guard let d = try? Data(contentsOf: u) else { throw SideError.skip("The edits of “\(id.lastPathComponent)” can't be opened, so they weren't synced.") }
            guard let (doc, whole) = try? LibraryFile.decode(Sidecar.Document.self, d), whole, doc.settings.version <= EditSettings().version else {
                throw SideError.skip("The edits of “\(id.lastPathComponent)” are damaged or from a newer Photon, so they were left as they are.")
            }
            return Side(doc: doc, stamp: stamp, data: d)
        }
        return Side(doc: Sidecar.Document(settings: EditSettings(), snapshots: []), stamp: nil, data: nil)
    }

    private func isPerson(_ key: String, _ v: SyncValue?, _ names: Set<String>) -> Bool { Self.isPerson(key, v, names, on: settings.people) }
    private static func isPerson(_ key: String, _ v: SyncValue?, _ names: Set<String>, on: Bool) -> Bool {
        if on { return false }
        return key.hasPrefix("face/") || key.hasPrefix("kw/") && (names.contains(String(key.dropFirst(3))) || v?["p"]?.bool == true)
    }

    // MARK: Taking in

    /// Puts what changed here since the last sync into the shared values. `explicit`: things to say even though
    /// they're as a photo starts, because this photo's own file says otherwise.
    mutating func takeIn(_ local: [String: SyncValue], _ scope: String, _ r: inout SyncRecord, _ s: inout SyncShadow, shown: [String: SyncValue], explicit: Set<String> = [],
                         skip: (String, SyncValue?) -> Bool) -> [String] {
        var keys = Set(local.keys).union(explicit), out: [String] = []
        for k in s.marks.keys where k.hasPrefix(scope) { keys.insert(String(k.dropFirst(scope.count))) }
        for k in keys.sorted() {
            let full = scope + k, v = local[k], h = SyncPhoto.mark(full, v), m = s.marks[full]
            if skip(k, v) || m?.hash == h || (m == nil && v == nil && !explicit.contains(k)) { continue }
            let reg = r.values[full]
            if let reg, SyncPhoto.mark(full, shown[k]) == h { s.marks[full] = .init(hash: h, seen: reg.seen); continue }       // it came from there
            var e = next()
            e.value = v
            let new = SyncRegister(e, over: m?.seen ?? [:])
            r.values[full] = reg?.joined(new) ?? new
            s.marks[full] = .init(hash: h, seen: new.seen)
            out.append(k)
        }
        return out
    }

    private mutating func takeIn(photo id: String, _ path: String, _ r: inout SyncRecord, _ s: inout SyncShadow, sides: inout [Int: Side]) throws {
        let l = locals[path]!, people = settings.people
        // its own sidecar
        let own = try side(l.url)
        sides[0] = own
        let scope = SyncPhoto.master, marked = s.marks.keys.contains { $0.hasPrefix(scope) }
        let before = FolderSync.shown(r, scope: scope)
        if own.data == nil && marked && indexLost && request.resets == nil {
            held.insert(path); index.held = held.sorted(); index.photos[path]?.sidecars = l.sidecars.count + 1
            throw SideError.skip("")
        }
        let names = personNames.union((own.doc.metadata?.faces ?? []).compactMap { $0.name.map(KeywordList.key) })
        var values = try SyncPhoto.values(own.doc, kept: Self.kept(before))
        if settings.people { for n in names { if case .object(var o)? = values["kw/" + n] { o["p"] = .bool(true); values["kw/" + n] = .object(o) } } }
        var explicit = Set<String>()
        let first = !marked
        if first, own.data != nil {
            // the photo's own XMP says something else: what's set here is meant, also where it's zero
            if XMPDevelop.settings(for: l.url) != nil { explicit.formUnion(SyncPhoto.defaults.keys.filter { values[$0] == nil }) }
            if own.doc.metadata != nil, let x = LibraryMetadataXMP.read(l.url) {
                explicit.formUnion(["rating", "label"].filter { values[$0] == nil })
                explicit.formUnion(x.keywords.map { "kw/" + $0.lowercased() }.filter { values[$0] == nil })
            }
        }
        var mine = own.doc.settings
        if first, own.data == nil, before.contains(where: { $0.key.hasPrefix("d/") }), let x = XMPDevelop.settings(for: l.url) { mine = x }
        let shown = before.compactMapValues(\.value)
        _ = takeIn(values, scope, &r, &s, shown: shown, explicit: explicit) { Self.isPerson($0, $1, names, on: people) }
        try splitChangedKept(scope, before, &r, &s, values)
        if first { try keepBothLooks(id, scope, &r, before: before, mine: mine) }

        // virtual copies
        var number = Dictionary(s.copies.map { ($1, $0) }, uniquingKeysWith: { min($0, $1) })
        for i in l.sidecars.keys.sorted() where i > 0 {
            let c = try side(VirtualCopy.id(for: l.url, index: i))
            sides[i] = c
            guard c.data != nil else { continue }
            var plain = try SyncPhoto.values(c.doc)
            if number[i] == nil {
                let look = SyncValue.object(plain).hash16
                var u = SyncID.uuid("copy", id, String(i), look).uuidString
                let there = r.values[SyncPhoto.scope(copy: u) + "copy"]
                if s.copies[u] != nil || (there != nil && there?.latest(keep: true)?.value == nil) { u = UUID().uuidString }
                number[i] = u; s.copies[u] = i
            }
            let scope = SyncPhoto.scope(copy: number[i]!), before = FolderSync.shown(r, scope: scope)
            plain = try SyncPhoto.values(c.doc, kept: Self.kept(before))
            plain["copy"] = .bool(true)
            let new = takeIn(plain, scope, &r, &s, shown: before.compactMapValues(\.value)) { Self.isPerson($0, $1, names, on: people) }
            try splitChangedKept(scope, before, &r, &s, plain)
            if !new.isEmpty, !new.contains("copy") { again(scope + "copy", .bool(true), &r, &s) }     // a change keeps it from a deletion elsewhere
        }
        for (u, i) in s.copies where l.sidecars[i] == nil {
            // deleted here
            let k = SyncPhoto.scope(copy: u) + "copy"
            var e = next()
            e.value = nil
            let new = SyncRegister(e, over: s.marks[k]?.seen ?? [:])
            r.values[k] = r.values[k]?.joined(new) ?? new
            s.copies[u] = nil
            s.marks = s.marks.filter { !$0.key.hasPrefix(SyncPhoto.scope(copy: u)) }
        }
    }

    /// Says a thing again, so somebody deleting it elsewhere without knowing of the change doesn't win.
    mutating func again(_ key: String, _ v: SyncValue, _ r: inout SyncRecord, _ s: inout SyncShadow) {
        var e = next()
        e.value = v
        let new = SyncRegister(e, over: s.marks[key]?.seen ?? [:])
        r.values[key] = r.values[key]?.joined(new) ?? new
        s.marks[key] = .init(hash: SyncPhoto.mark(key, v), seen: new.seen)
    }

    static func kept(_ shown: [String: SyncEntry]) -> Set<String> {
        Set(shown.compactMap { k, e in
            guard k.hasPrefix("kept/"), e.value != nil else { return nil }
            let id = String(k.dropFirst(5))
            return shown["snap/" + id]?.value == nil ? id : nil
        })
    }

    /// A snapshot sync made that somebody then changed is theirs from there on.
    private mutating func splitChangedKept(_ scope: String, _ before: [String: SyncEntry], _ r: inout SyncRecord, _ s: inout SyncShadow, _ local: [String: SyncValue]) throws {
        for (k, e) in before where k.hasPrefix("kept/") {
            guard let v = local[k], e.value != nil, e.value != v, s.marks[scope + k]?.hash == SyncPhoto.mark(k, v) else { continue }
            let id = String(k.dropFirst(5))
            guard r.values[scope + k]?.entries.contains(where: { $0.mac == device.id && $0.value == v }) == true else { continue }
            again(scope + "snap/" + id, v, &r, &s)
            var gone = next()
            gone.value = nil
            r.values[scope + k] = SyncRegister(gone, over: r.values[scope + k]?.seen ?? [:])
            s.marks[scope + k] = nil
        }
    }

    // MARK: Keeping both

    private static func look(_ shown: [String: SyncEntry]) -> [String: SyncValue] {
        var out = SyncPhoto.defaults
        for (k, e) in shown where k.hasPrefix("d/") { out[k] = e.value ?? SyncPhoto.defaults[k] }
        return out
    }

    private static func snapshot(_ look: [String: SyncValue], name: String, at: Double) -> SyncValue? {
        guard let s = try? SyncPhoto.settings(look) else { return nil }
        return try? SyncPhoto.snapshot(Snapshot(name: name, settings: s, date: Date(timeIntervalSince1970: at)))
    }

    func keptName(_ mac: String, _ at: Double) -> String {
        "\(macName(mac)), \(Date(timeIntervalSince1970: at).formatted(date: .abbreviated, time: .shortened))"
    }

    private mutating func keep(_ id: UUID, _ v: SyncValue, _ scope: String, _ r: inout SyncRecord) {
        let k = scope + "kept/" + id.uuidString
        guard r.values[k] == nil else { return }        // made already, here or on another Mac, or deleted since
        var e = next()
        e.value = v
        r.values[k] = SyncRegister(e, over: [:])
    }

    /// The first time a photo edited on both sides meets: the two looks as they were, if putting them together gave another.
    private mutating func keepBothLooks(_ id: String, _ scope: String, _ r: inout SyncRecord, before: [String: SyncEntry], mine: EditSettings) throws {
        let theirs = Self.look(before)
        guard !mine.isDefault, theirs != SyncPhoto.defaults else { return }
        let own = try SyncPhoto.develop(mine), now = Self.look(FolderSync.shown(r, scope: scope))
        var full = SyncPhoto.defaults
        full.merge(own) { $1 }
        guard full != theirs else { return }
        if let last = before.filter({ $0.key.hasPrefix("d/") }).values.max(by: SyncEntry.before), theirs != now, let v = Self.snapshot(theirs, name: keptName(last.mac, last.at), at: last.at) {
            keep(SyncID.uuid("first", id, scope, SyncValue.object(theirs).hash16), v, scope, &r)
        }
        if full != now, let v = Self.snapshot(full, name: keptName(device.id, self.now), at: self.now) {
            keep(SyncID.uuid("first", id, scope, SyncValue.object(full).hash16), v, scope, &r)
        }
    }

    /// Every look (and snapshot, and Before) that lost gets kept as a snapshot named after its Mac.
    private mutating func keepLosers(_ id: String, _ r: inout SyncRecord) {
        for scope in FolderSync.scopes(r) {
            let shown = FolderSync.shown(r, scope: scope)
            var lost: [String: [(key: String, entry: SyncEntry)]] = [:]
            for (k, reg) in r.values where k.hasPrefix(scope) && reg.isConflict {
                let short = String(k.dropFirst(scope.count))
                for e in reg.entries where e.value != shown[short]?.value {
                    if short.hasPrefix("d/") { lost[e.mac, default: []].append((short, e)) }
                    else if short.hasPrefix("snap/"), case .object(var o)? = e.value {
                        o["name"] = .string((o["name"]?.string ?? "Snapshot") + " (\(macName(e.mac)))")
                        keep(SyncID.uuid("kept", id, scope, short, "\(e.mac):\(e.n)"), .object(o), scope, &r)
                    } else if short == "before", let v = e.value, let b = try? v.decode(EditSettings.self).value, !b.isDefault,
                              let s = try? SyncPhoto.snapshot(Snapshot(name: "Before, " + keptName(e.mac, e.at), settings: b, date: Date(timeIntervalSince1970: e.at))) {
                        keep(SyncID.uuid("kept", id, scope, short, "\(e.mac):\(e.n)"), s, scope, &r)
                    }
                }
            }
            for (mac, list) in lost.sorted(by: { $0.key < $1.key }) {
                var look = Self.look(shown)
                let now = look
                for (k, e) in list.sorted(by: { SyncEntry.before($0.entry, $1.entry) }) { look[k] = e.value ?? SyncPhoto.defaults[k] }
                guard look != now, look != SyncPhoto.defaults else { continue }
                let at = list.map(\.entry.at).max()!
                guard let v = Self.snapshot(look, name: keptName(mac, at), at: at) else { continue }
                keep(SyncID.uuid("kept", id, scope, mac, list.map { "\($0.key):\($0.entry.n)" }.sorted().joined(separator: ",")), v, scope, &r)
            }
        }
    }

    /// The look a photo had, when somebody chooses another.
    mutating func keepShown(_ id: String, _ scope: String, _ was: SyncRecord, _ r: inout SyncRecord) {
        let shown = FolderSync.shown(was, scope: scope), old = Self.look(shown)
        guard old != Self.look(FolderSync.shown(r, scope: scope)), old != SyncPhoto.defaults,
              let last = shown.filter({ was.values[scope + $0.key]!.isConflict && $0.key.hasPrefix("d/") }).values.max(by: SyncEntry.before),
              let v = Self.snapshot(old, name: keptName(last.mac, last.at), at: last.at) else { return }
        keep(SyncID.uuid("chosen", id, scope, SyncValue.object(old).hash16), v, scope, &r)
    }

    // MARK: Writing out

    /// The Remove pictures `v` needs, brought in from the folder if they aren't here. false: one hasn't arrived.
    private mutating func bringFills(_ v: SyncValue, _ r: SyncRecord, _ photo: URL) throws -> Bool {
        let dir = FillStore.folder(for: photo)
        for n in v.fillNames {
            guard SyncFolder.isFill(n) else { return false }
            let u = dir.appendingPathComponent(n, isDirectory: false)
            if FileManager.default.fileExists(atPath: u.path) { continue }
            guard let i = r.fills[n], let size = i["size"]?.int, let sha = i["sha"]?.string, size <= SyncFolder.maxFill, let d = folder.fill(n, size: Int(size), sha: sha) else {
                for m in folder.macIDs() where m != device.id { env.download(folder.mac(m).appendingPathComponent("fills").appendingPathComponent(n)) }
                return false
            }
            try step("fill")
            try FileHygiene.makeDirectory(dir)
            try FileHygiene.write(d, to: u)
        }
        return true
    }

    /// Writes the shared values into one sidecar. false: something has to wait for another time.
    private mutating func writeOut(_ scope: String, _ r: SyncRecord, _ s: inout SyncShadow, photo: URL, master: URL, side was: Side, names: Set<String>) throws -> Bool {
        let entries = FolderSync.shown(r, scope: scope)
        var shown: [String: SyncValue?] = [:], done = true, unknown = Set<String>()
        for (k, e) in entries where k != "copy" && !isPerson(k, e.value, names) {
            if let v = e.value {
                guard v.isSafe else { unknown.insert(k); continue }
                if k.hasPrefix("d/") || k.hasPrefix("snap/") || k.hasPrefix("kept/") || k == "before" {
                    guard try bringFills(v, r, master) else { done = false; status.filesArriving += 1; continue }
                }
            }
            shown[k] = .some(e.value)
        }
        let isCopy = scope != SyncPhoto.master
        var base = was.doc
        if was.data == nil, !isCopy, !shown.keys.contains(where: { $0.hasPrefix("d/") }), shown.contains(where: { $0.value != nil }), let x = XMPDevelop.settings(for: photo) { base.settings = x }
        let xmp = { isCopy ? LibraryMetadata() : LibraryMetadataXMP.shown(for: photo) }
        // what this version can't say exactly (from a newer Photon) stays out, and what's here stays
        var target = base
        for _ in 0..<3 {
            if let t = try? SyncPhoto.putting(shown, into: base, xmp: xmp) { target = t } else {
                for (k, v) in shown where (try? SyncPhoto.putting([k: v], into: base, xmp: xmp)) == nil { shown[k] = nil; unknown.insert(k) }
                continue
            }
            let back = try SyncPhoto.values(target, kept: Self.kept(entries))
            let wrong = shown.filter { k, v in
                if k.hasPrefix("kept/"), entries["snap/" + k.dropFirst(5)]?.value != nil { return false }
                return SyncPhoto.plain(k, back[k]) != SyncPhoto.plain(k, v)
            }
            if wrong.isEmpty { break }
            for k in wrong.keys { shown[k] = nil; unknown.insert(k) }
            target = base
        }
        if !unknown.isEmpty { problem("Some edits of “\(master.lastPathComponent)” (\(Set(unknown.map(SyncPhoto.label)).sorted().joined(separator: ", "))) are from a newer Photon. They wait until this Mac has it.") }

        let have = try SyncPhoto.values(was.doc, kept: Self.kept(entries)), want = try SyncPhoto.values(target, kept: Self.kept(entries))
        var final = want
        if have != want || (isCopy && was.data == nil) {
            var wrote = true
            func change() throws {
                try FileLock.hold(Sidecar.url(for: photo)) {
                    // refused if anybody saved it since it was read
                    let file = [Sidecar.url(for: photo), Sidecar.legacyURL(for: photo)].first { FileManager.default.fileExists(atPath: $0.path) }
                    guard file.flatMap(SafeFiles.stamp) == was.stamp, file.map({ try? Data(contentsOf: $0) }) ?? nil == was.data else { throw FolderSyncError.changed(photo.lastPathComponent) }
                    try step("backup")
                    if let file, let d = was.data { try sync.keepEarlier(file, d) }
                    try step("sidecar")
                    try Sidecar.write(target.settings, snapshots: target.snapshots, metadata: target.metadata, before: target.before, for: photo)
                }
            }
            do {
                if let h = env.host { wrote = try h.take(photo, change) } else { try change() }
            } catch FolderSyncError.changed { wrote = false }
            guard wrote else { return false }
            status.received += 1
            let now = try side(photo)
            final = try SyncPhoto.values(now.doc, kept: Self.kept(entries))
        }
        for k in shown.keys { let f = scope + k; s.marks[f] = .init(hash: SyncPhoto.mark(f, final[k]), seen: r.values[f]!.seen) }
        if isCopy { s.marks[scope + "copy"] = .init(hash: SyncPhoto.mark("copy", .bool(true)), seen: r.values[scope + "copy"]!.seen) }
        return done
    }

    private mutating func writeOut(photo id: String, _ path: String, _ r: SyncRecord, _ s: inout SyncShadow, sides: [Int: Side]) throws -> Bool {
        let url = locals[path]!.url
        let names = personNames.union((sides[0]?.doc.metadata?.faces ?? []).compactMap { $0.name.map(KeywordList.key) })
        var done = try writeOut(SyncPhoto.master, r, &s, photo: url, master: url, side: sides[0]!, names: names)
        let scopes = FolderSync.scopes(r).dropFirst(0).filter { $0 != SyncPhoto.master }
        func made(_ scope: String) -> (Double, String) { (r.values[scope + "copy"]?.entries.map(\.at).min() ?? 0, scope) }
        for scope in scopes.sorted(by: { made($0) < made($1) }) {
            let u = String(scope.dropFirst().dropLast()), alive = r.values[scope + "copy"]?.latest(keep: true)?.value != nil
            if let i = s.copies[u] {
                guard let was = sides[i], let data = was.data else { continue }
                if alive { done = try writeOut(scope, r, &s, photo: VirtualCopy.id(for: url, index: i), master: url, side: was, names: names) && done; continue }
                // deleted on another Mac: kept in `earlier`, then removed
                let copy = VirtualCopy.id(for: url, index: i), file = Sidecar.url(for: copy)
                var wrote = true
                func change() throws {
                    try FileLock.hold(file) {
                        guard SafeFiles.stamp(file) == was.stamp else { throw FolderSyncError.changed(copy.lastPathComponent) }
                        try step("backup")
                        try sync.keepEarlier(file, data)
                        try step("sidecar")
                        try FileManager.default.removeItem(at: file)
                        FileHygiene.dropAppleDouble(for: file)
                    }
                }
                do { if let h = env.host { wrote = try h.take(copy, change) } else { try change() } } catch FolderSyncError.changed { wrote = false }
                guard wrote else { done = false; continue }
                status.received += 1
                s.copies[u] = nil
                s.marks = s.marks.filter { !$0.key.hasPrefix(scope) }
            } else if alive {
                var i = (Array(sides.keys) + s.copies.values).max()! + 1
                while Sidecar.hasFile(for: VirtualCopy.id(for: url, index: i)) { i += 1 }
                s.copies[u] = i
                let ok = try writeOut(scope, r, &s, photo: VirtualCopy.id(for: url, index: i), master: url, side: Side(doc: Sidecar.Document(settings: EditSettings(), snapshots: []), stamp: nil, data: nil), names: names)
                if !FileManager.default.fileExists(atPath: VirtualCopy.sidecarURL(for: url, index: i).path) { s.copies[u] = nil }
                done = ok && done
            }
        }
        return done
    }

    // MARK: One part

    static let away = "away:"

    mutating func photos(_ part: String, _ files: [(key: String, url: URL, stamp: String)]) throws {
        var state = try sync.loadState(part)
        let was = state
        var info = index.shards[part] ?? SyncIndex.Shard()
        // notes saved by a run that didn't finish: every photo in them is gone through again
        let again = info.retry || info.state == nil || info.state != SafeFiles.stamp(sync.stateURL(part))
        info.retry = false; info.uncertain = []
        var joined: [(String, String)] = [], changed = Set<String>()
        for f in files {
            let mac = String(f.key.prefix(16))
            guard let v = read(f.url, mac: mac) else { continue }
            guard v["kind"]?.string == "photos", let recs = v["records"]?.object else { problem("“\(f.url.lastPathComponent)” from \(macName(mac)) can't be read, so it was skipped."); continue }
            var whole = true
            for (id, x) in recs {
                guard SyncID.isPhoto(id), id.hasPrefix(part), let (rec, w) = SyncRecord.read(x) else { whole = false; continue }
                whole = whole && w
                let now = state.records[id]?.joined(rec) ?? rec
                if now != state.records[id] { state.records[id] = now; changed.insert(id) }
                device.n = max(device.n, rec.highest(device.id))
            }
            if !whole { problem("Part of “\(f.url.lastPathComponent)” from \(macName(mac)) can't be read, so that part was skipped.") }
            joined.append((f.key, f.stamp))
        }
        for r in state.records.values { device.n = max(device.n, r.highest(device.id)) }

        // what changed here
        var work: [(id: String, path: String, sides: [Int: Side])] = []
        for (id, paths) in byID.filter({ $0.key.hasPrefix(part) }).sorted(by: { $0.key < $1.key }) {
            let sig = paths.sorted().map { locals[$0]!.sig }.joined(separator: "\n")
            var s = state.shadows[id] ?? SyncShadow()
            guard index.sigs[id] != sig || changed.contains(id) || again || state.records[id] == nil || state.shadows[id] == nil else { continue }
            guard let path = pick(id, paths, s, &info) else { index.sigs[id] = sig; continue }
            if paths.contains(where: held.contains) {
                if request.resets == .bringBack { s = SyncShadow() } else if request.resets == nil { continue }
            }
            // Edits missing from a photo that was away, or was put here again, aren't somebody resetting it.
            if s.path == Self.away + path || (s.path == path && replaced.contains(path)) {
                s.path = path
                let side = locals[path]!.sidecars
                for (u, i) in s.copies where side[i] == nil { s.copies[u] = nil; s.marks = s.marks.filter { !$0.key.hasPrefix(SyncPhoto.scope(copy: u)) } }
                if side[0] == nil { s.marks = s.marks.filter { !$0.key.hasPrefix(SyncPhoto.master) } }
            }
            if s.path != path { s = SyncShadow(path: path) }
            var r = state.records[id] ?? SyncRecord(), sides: [Int: Side] = [:]
            do {
                try takeIn(photo: id, path, &r, &s, sides: &sides)
            } catch SideError.skip(let why) {
                if !why.isEmpty { problem(why) }
                info.retry = true
                continue
            } catch where error is SyncValue.Unreadable || error is EncodingError || error is DecodingError {
                problem("The edits of “\(URL(fileURLWithPath: path).lastPathComponent)” can't be put in a form to sync, so they were left here.")
                info.retry = true
                continue
            }
            if r.values.isEmpty && !inCollections.contains(path) { index.photos[path]?.sidecars = locals[path]!.sidecars.count; index.sigs[id] = sig; continue }     // nothing to say about it
            if r.info["name"] == nil, let e = index.photos[path], let q = e.quick { r.info = SyncPhoto.info(locals[path]!.url, .init(id: id, quick: q, size: size(e.stamp))) }
            noteFills(&r, locals[path]!.url)
            state.shadows[id] = s
            if r != state.records[id] { state.records[id] = r; changed.insert(id) }
            work.append((id, path, sides))
        }
        for id in index.sigs.keys where id.hasPrefix(part) && byID[id] == nil {
            index.sigs[id] = nil
            guard let p = state.shadows[id]?.path, !p.hasPrefix(Self.away) else { continue }
            // gone from its folder, or the folder itself isn't there now (a drive that's away)
            if listed.contains((p as NSString).deletingLastPathComponent) { state.shadows[id] = nil } else { state.shadows[id]!.path = Self.away + p }
        }
        for id in changed.sorted() { var r = state.records[id]!; keepLosers(id, &r); state.records[id] = r }

        try keepNumbers()
        if state != was { try step("state"); try sync.saveState(state, part) }
        let taken = state

        // and what goes into the photos' sidecars
        for w in work {
            var s = state.shadows[w.id]!
            var done = false
            do { done = try writeOut(photo: w.id, w.path, state.records[w.id]!, &s, sides: w.sides) }
            catch SideError.skip(let why) { problem(why) }
            catch let e as SidecarError { problem(e.localizedDescription) }
            catch where error is CocoaError || error is SyncValue.Unreadable || error is EncodingError || error is DecodingError {
                problem("The edits of “\(URL(fileURLWithPath: w.path).lastPathComponent)” couldn't be saved here (\(error.localizedDescription)). They wait in the sync folder.")
            }
            state.shadows[w.id] = s
            refresh(w.path, copies: Set(s.copies.values))
            // anything saved here while this ran is looked at next time
            let l = locals[w.path]!
            if done && unchanged(w.path, state.records[w.id]!, s) { index.sigs[w.id] = byID[w.id]!.sorted().map { locals[$0]!.sig }.joined(separator: "\n") } else { index.sigs[w.id] = nil }
            index.photos[w.path]?.sidecars = l.sidecars.count
            if !done { info.retry = true }
        }
        if state != taken { try step("marks"); try sync.saveState(state, part) }

        info.waiting = state.records.sorted { $0.key < $1.key }.compactMap { id, r in
            guard byID[id] == nil, let n = r.info["name"]?.string, let z = r.info["size"]?.int, let q = r.info["quick"]?.string else { return nil }
            return SyncIndex.Waiting(id: id, name: String(n.prefix(255)), size: z, quick: q, taken: r.info["taken"]?.number,
                                     edits: r.values.values.contains { $0.latest(keep: true)?.value != nil })
        }
        info.conflicts = state.records.sorted { $0.key < $1.key }.flatMap { id, r in conflicts(id, r, path: state.shadows[id]?.path) }
        try send(part, "photos-\(part).json", .object(["kind": .string("photos"), "records": .object(state.records.mapValues(\.json))]), &info) { p in
            for (id, r) in state.records where !r.fills.isEmpty { if let path = state.shadows[id]?.path { try p.sendFills(r, URL(fileURLWithPath: path)) } }
        }
        info.state = SafeFiles.stamp(sync.stateURL(part))
        index.shards[part] = info
        for (k, s) in joined { index.remote[k] = s }
    }

    private func size(_ stamp: String) -> Int64 { stamp.split(separator: "-").dropFirst().first.flatMap { Int64($0) } ?? 0 }

    /// Which of the same photo's places here takes the edits: the one that has, else the only one with edits.
    private mutating func pick(_ id: String, _ paths: [String], _ s: SyncShadow, _ info: inout SyncIndex.Shard) -> String? {
        if paths.count == 1 { return paths[0] }
        let sorted = paths.sorted(), name = URL(fileURLWithPath: sorted[0]).lastPathComponent
        var one: String?
        if sorted.contains(s.path) { one = s.path } else {
            let edited = sorted.filter { !locals[$0]!.sidecars.isEmpty }
            if edited.count <= 1 { one = edited.first ?? sorted[0] } else {
                let all = edited.map { p in locals[p]!.sidecars.keys.sorted().map { i in (try? SyncPhoto.values(side(i == 0 ? locals[p]!.url : VirtualCopy.id(for: locals[p]!.url, index: i)).doc)) ?? [:] } }
                if all.dropFirst().allSatisfy({ $0 == all[0] }) { one = edited[0] }
            }
        }
        if let one { info.uncertain.append("“\(name)” is on this Mac \(paths.count) times. Only the one in “\(URL(fileURLWithPath: one).deletingLastPathComponent().lastPathComponent)” syncs.") }
        else { info.uncertain.append("“\(name)” is on this Mac \(paths.count) times with different edits, so none of them was synced.") }
        return one
    }

    /// Reads a photo's sidecar stamps again, after writing.
    private mutating func refresh(_ path: String, copies: Set<Int>) {
        var l = locals[path]!
        var side: [Int: String] = [:]
        for u in [Sidecar.url(for: l.url), Sidecar.legacyURL(for: l.url)] where side[0] == nil { side[0] = SafeFiles.stamp(u) }
        for i in copies.union(l.sidecars.keys) where i > 0 { side[i] = SafeFiles.stamp(VirtualCopy.sidecarURL(for: l.url, index: i)) }
        l.sidecars = side
        l.sig = Self.sig(path, l.stamp, side)
        locals[path] = l
    }

    /// Whether the sidecars on disk still hold what the marks say, after their stamps were taken.
    private func unchanged(_ path: String, _ r: SyncRecord, _ s: SyncShadow) -> Bool {
        let l = locals[path]!
        guard Set(l.sidecars.keys.filter { $0 > 0 }) == Set(s.copies.values) else { return false }
        for (scope, i) in [(SyncPhoto.master, 0)] + s.copies.map({ (SyncPhoto.scope(copy: $0), $1) }) {
            guard let x = try? side(i == 0 ? l.url : VirtualCopy.id(for: l.url, index: i)), x.stamp == l.sidecars[i] else { return false }
            let names = personNames.union((x.doc.metadata?.faces ?? []).compactMap { $0.name.map(KeywordList.key) })
            guard var v = try? SyncPhoto.values(x.doc, kept: Self.kept(FolderSync.shown(r, scope: scope))) else { return false }
            if i > 0 { v["copy"] = .bool(true) }
            for (k, x) in v where !isPerson(k, x, names) { if s.marks[scope + k]?.hash != SyncPhoto.mark(scope + k, x) { return false } }
            for (k, m) in s.marks where k.hasPrefix(scope) && m.hash != "" { let n = String(k.dropFirst(scope.count)); if v[n] == nil, !isPerson(n, nil, names) { return false } }
        }
        return true
    }

    // MARK: Remove pictures

    private func noteFills(_ r: inout SyncRecord, _ photo: URL) {
        var names = Set<String>()
        for reg in r.values.values { for e in reg.entries { if let v = e.value { names.formUnion(v.fillNames) } } }
        let dir = FillStore.folder(for: photo)
        for n in names where r.fills[n] == nil && SyncFolder.isFill(n) {
            guard let d = try? SyncFolder.bytes(dir.appendingPathComponent(n), limit: SyncFolder.maxFill), !d.isEmpty else { continue }
            r.fills[n] = .object(["size": .int(Int64(d.count)), "sha": .string(SyncFolder.sha(d))])
        }
    }

    mutating func sendFills(_ r: SyncRecord, _ photo: URL) throws {
        let to = folder.mac(device.id).appendingPathComponent("fills", isDirectory: true)
        if ownFills == nil { ownFills = Set((try? FileManager.default.contentsOfDirectory(atPath: to.path)) ?? []) }
        let dir = FillStore.folder(for: photo)
        for (n, i) in r.fills where SyncFolder.isFill(n) && !ownFills!.contains(n) {
            guard let d = try? SyncFolder.bytes(dir.appendingPathComponent(n), limit: SyncFolder.maxFill), let want = i["sha"]?.string, SyncFolder.sha(d) == want else { continue }
            try step("send fill")
            try folder.prepare(device.id)
            try FileHygiene.write(d, to: to.appendingPathComponent(n, isDirectory: false))
            ownFills!.insert(n)
        }
    }
}
