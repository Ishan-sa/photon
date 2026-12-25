import Foundation

// Photos a collection holds that aren't where they were: moved, renamed or deleted in the Finder, or on
// a drive that isn't connected. Lightroom marks them and offers Locate; so does the Collections panel.

extension CollectionLibrary {
    /// Whether the photo behind this key (a path; `<photo>.copy-N` for a virtual copy) is gone from its place.
    public static func isMissing(_ key: String) -> Bool {
        let id = URL(fileURLWithPath: key, isDirectory: false), fm = FileManager.default
        guard let (master, _) = VirtualCopy.parse(id), !fm.fileExists(atPath: key) else { return !fm.fileExists(atPath: key) }
        return !fm.fileExists(atPath: master.path) || !fm.fileExists(atPath: Sidecar.url(for: id).path)
    }

    /// The missing photos of each collection that has any. (Looks at every photo's file: off the main thread.)
    public func missing() -> [UUID: [String]] {
        var known: [String: Bool] = [:]
        var out: [UUID: [String]] = [:]
        for c in collections where c.kind == .collection {
            let gone = c.photos.filter { k in
                if let m = known[k] { return m }
                let m = Self.isMissing(k)
                known[k] = m
                return m
            }
            if !gone.isEmpty { out[c.id] = gone }
        }
        return out
    }

    /// Locate: the photo `key` is at `place` now (its file, or a folder to look for it in, subfolders
    /// too), in every collection that has it. Others missing with it are found as well, as Lightroom's
    /// "Find nearby missing photos" does: the ones that were in the same folder, or in a folder that
    /// moved along. (Never by name alone anywhere else: cameras number every shoot alike.)
    /// Returns how many photos were found.
    @discardableResult
    public mutating func locate(_ key: String, at place: URL) -> Int { found(key, at: place).count }

    /// `locate`, returning each photo's old key and its new one.
    mutating func found(_ key: String, at place: URL) -> [String: String] {
        let fm = FileManager.default
        func master(_ k: String) -> String { VirtualCopy.master(of: URL(fileURLWithPath: k, isDirectory: false)).path }
        let old = master(key)
        var dir: ObjCBool = false
        guard fm.fileExists(atPath: place.path, isDirectory: &dir) else { return [:] }
        var file = place
        if dir.boolValue {
            // the file of its name whose folders are most like the ones it was in
            let name = (old as NSString).lastPathComponent, was = Array((old as NSString).pathComponents.reversed())
            var best: (url: URL, alike: Int)?
            guard let walk = fm.enumerator(at: place, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [:] }
            for case let u as URL in walk where u.lastPathComponent == name {
                let alike = zip(u.pathComponents.reversed(), was).prefix { $0 == $1 }.count
                if best == nil || alike > best!.alike { best = (u, alike) }
            }
            guard let b = best else { return [:] }
            file = b.url
        }
        let new = Self.key(file)
        // old file → new file
        var found = [old: new]
        var a = (old as NSString).pathComponents, b = (new as NSString).pathComponents
        while let x = a.last, x == b.last { a.removeLast(); b.removeLast() }
        let from = NSString.path(withComponents: a), to = NSString.path(withComponents: b)
        let was = (old as NSString).deletingLastPathComponent, now = (new as NSString).deletingLastPathComponent
        let all = Set(collections.flatMap(\.photos)).filter(Self.isMissing)
        for m in Set(all.map(master)) where found[m] == nil {
            if a.count > 1, m.hasPrefix(from + "/") {
                let there = to + m.dropFirst(from.count)
                if fm.fileExists(atPath: there) { found[m] = there; continue }
            }
            if (m as NSString).deletingLastPathComponent == was {
                let there = now + "/" + (m as NSString).lastPathComponent
                if fm.fileExists(atPath: there) { found[m] = there }
            }
        }
        let moved = all.reduce(into: [String: String]()) { out, k in
            let m = master(k)
            if let n = found[m] { out[k] = n + k.dropFirst(m.count) }              // (a virtual copy keeps its number)
        }
        guard !moved.isEmpty else { return [:] }
        for i in collections.indices where collections[i].kind == .collection {
            var seen = Set<String>()
            collections[i].photos = collections[i].photos.map { moved[$0] ?? $0 }.filter { seen.insert($0).inserted }
            for (k, s) in collections[i].stacks { if let n = moved[k] { collections[i].stacks[k] = nil; collections[i].stacks[n] = s } }
        }
        noteFolders(Set(found.values.map { ($0 as NSString).deletingLastPathComponent }).sorted().map { URL(fileURLWithPath: $0, isDirectory: true) })
        return moved
    }

    /// Takes the missing photos out of a collection; returns how many.
    @discardableResult
    public mutating func removeMissing(from id: UUID) -> Int {
        guard let i = collections.firstIndex(where: { $0.id == id }) else { return 0 }
        let n = collections[i].photos.count
        collections[i].take(out: Set(collections[i].photos.filter(Self.isMissing)))
        return n - collections[i].photos.count
    }
}
