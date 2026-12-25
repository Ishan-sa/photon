import Foundation

// Publish services in a Lightroom Classic catalog. One that publishes to a hard drive becomes a publish service of
// Photon's with the same folder, export settings and published folders; what Lightroom has published there already
// stays published. One that goes to a website or through a plug-in becomes plain collections, in a set with its name.
//
// A service's settings can hold a plug-in's sign-in. Only the settings named in `Settings.wanted` are ever looked at;
// nothing else is kept, shown or written.

extension LightroomCatalog {
    public struct PublishService: Sendable, Identifiable {
        public var id: Int64
        public var name: String
        /// What it publishes through: Lightroom's own Hard Drive, or a plug-in.
        public var provider: String
        /// Where a Hard Drive service publishes to; nil when that isn't a folder of its own.
        public var folder: String?
        /// nil: a format Photon doesn't write (the original, DNG, PSD).
        public var options: ExportOptions?
        /// It renames the files, or puts a watermark on them.
        public var renames = false, watermark = false
        /// Published folders (collections), smart ones and sets, each under the service's own row or a set's.
        public var folders: [Collection] = []
        /// Published folder → what's been published in it.
        public var published: [Int64: [Published]] = [:]

        static let hardDrive = "com.adobe.ag.export.file"
        public var isHardDrive: Bool { provider == Self.hardDrive }
    }

    public struct Published: Sendable, Equatable {
        public var photo: Int64
        /// The file on the drive, when Lightroom noted it.
        public var file: String?
        /// Changed since (Modified Photos to Re-Publish).
        public var modified: Bool
    }

    static func publishServices(_ db: LightroomCatalogDatabase) throws -> [PublishService] {
        var rows: [(id: Int64, kind: String, name: String, parent: Int64?)] = []
        try db.read("AgLibraryPublishedCollection", ["id_local", "creationId", "name", "parent"], "ORDER BY id_local") { r in
            if let id = r.int(0) { rows.append((id, r.text(1) ?? "", r.text(2) ?? "", r.int(3))) }
        }
        guard !rows.isEmpty else { return [] }
        let byID = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        func isService(_ r: (id: Int64, kind: String, name: String, parent: Int64?)) -> Bool { r.kind.hasSuffix(".service.connection") }
        /// The service a row is in (nil: it's in none, or in itself).
        func service(of id: Int64) -> Int64? {
            var cur = byID[id], n = 0
            while let c = cur, n < 100 { if isService(c) { return c.id }; cur = c.parent.flatMap { byID[$0] }; n += 1 }
            return nil
        }

        var members: [Int64: [(photo: Int64, at: String)]] = [:]
        try db.read("AgLibraryPublishedCollectionImage", ["collection", "image", "positionInCollection"], "ORDER BY id_local") { r in
            if let c = r.int(0), let p = r.int(1) { members[c, default: []].append((p, r.text(2) ?? "")) }
        }
        var rules: [Int64: String] = [:], settings: [Int64: Settings] = [:]
        try db.read("AgLibraryPublishedCollectionContent", ["collection", "content", "owningModule"], "ORDER BY id_local") { r in
            guard let c = r.int(0), let text = r.unpacked(1) else { return }
            if r.text(2) == "ag.library.smart_collection" { rules[c] = text; return }
            guard let row = byID[c], isService(row) else { return }
            settings[c, default: Settings()].read(text)
        }
        var digests: [Int64: String] = [:]
        try db.read("Adobe_imageDevelopSettings", ["image", "digest"]) { r in if let i = r.int(0), let d = r.text(1), !d.isEmpty { digests[i] = d } }
        var published: [Int64: [Published]] = [:]
        try db.read("AgRemotePhoto", ["collection", "photo", "remoteId", "url", "photoNeedsUpdating", "developSettingsDigest"], "ORDER BY id_local") { r in
            guard let c = r.int(0), let p = r.int(1) else { return }
            let file = [r.text(2), r.text(3)].compactMap { $0 }.compactMap { t in t.hasPrefix("file:") ? URL(string: t)?.path : t.hasPrefix("/") ? t : nil }.first
            let then = r.text(5) ?? "", now = digests[p] ?? ""
            // (2 there means that Lightroom hasn't worked it out)
            published[c, default: []].append(Published(photo: p, file: file, modified: r.number(4) == 1 || !then.isEmpty && !now.isEmpty && then != now))
        }

        return rows.filter(isService).map { row in
            let set = settings[row.id] ?? Settings()
            var s = PublishService(id: row.id, name: row.name, provider: set.provider, folder: set.folder, options: set.options, renames: set.renames, watermark: set.on("useWatermark"))
            for c in rows where c.id != row.id && !isService(c) && service(of: c.id) == row.id {
                let kind: Collection.Kind = c.kind.hasSuffix(".smart_collection") ? .smart : c.kind.hasSuffix(".group") || c.kind.hasSuffix("_set") ? .set : .collection
                // (stable: photos without a place of their own stay as they were added)
                let photos = (members[c.id] ?? []).enumerated().sorted { ($0.element.at, $0.offset) < ($1.element.at, $1.offset) }.map(\.element.photo)
                s.folders.append(Collection(id: c.id, name: c.name, kind: kind, parent: c.parent == row.id ? nil : c.parent, photos: photos, rules: rules[c.id]))
                s.published[c.id] = published[c.id]
            }
            return s
        }
    }

    /// The export settings of a publish service, by the names Lightroom's export presets give them.
    struct Settings {
        static let wanted: Set<String> = [
            "exportServiceProvider", "export_destinationType", "export_destinationPathPrefix", "export_destinationPathSuffix", "export_useSubfolder",
            "format", "jpeg_quality", "jpeg_useLimitSize", "jpeg_limitSize", "export_colorSpace", "export_bitDepth", "extensionCase",
            "size_doConstrain", "size_doNotEnlarge", "size_resizeType", "size_maxWidth", "size_maxHeight", "size_units", "size_megapixels", "size_percentage",
            "size_resolution", "size_resolutionUnits", "outputSharpeningOn", "outputSharpeningMedia", "outputSharpeningLevel",
            "embeddedMetadataOption", "removeLocationMetadata", "removeFaceMetadata", "renamingTokensOn", "tokens", "useWatermark",
        ]
        private var values: [String: LuaValue] = [:]

        mutating func read(_ text: String) {
            var p = LuaParser(text)
            if let v = try? p.document() { take(v, depth: 0) }
        }
        private mutating func take(_ v: LuaValue, depth: Int) {
            guard case .table(_, let fields) = v, depth < 4 else { return }
            for (k, x) in fields {
                let name = k.hasPrefix("LR_") ? String(k.dropFirst(3)) : k
                if case .table = x { take(x, depth: depth + 1) } else if Self.wanted.contains(name), depth == 0 || values[name] == nil { values[name] = x }
            }
        }

        func text(_ k: String) -> String { values[k]?.string ?? "" }
        func on(_ k: String) -> Bool { if case .bool(let b)? = values[k] { return b }; return number(k).map { $0 != 0 } ?? false }
        func number(_ k: String) -> Double? { if case .number(let n)? = values[k] { return n }; return Double(text(k)) }

        var provider: String { text("exportServiceProvider") }

        var folder: String? {
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            var p: String
            switch text("export_destinationType") {
            case "specificFolder", "": p = text("export_destinationPathPrefix")
            case "home": p = home
            case "desktop": p = home + "/Desktop"
            case "documents": p = home + "/Documents"
            case "pictures": p = home + "/Pictures"
            default: return nil
            }
            guard p.hasPrefix("/"), p.count > 1 else { return nil }
            let sub = text("export_destinationPathSuffix")
            if on("export_useSubfolder"), !sub.isEmpty, !sub.split(separator: "/").contains("..") { p += "/" + sub }
            return URL(fileURLWithPath: p, isDirectory: true).standardizedFileURL.path
        }

        var renames: Bool { on("renamingTokensOn") && !["", "{{image_name}}"].contains(text("tokens")) }

        var options: ExportOptions? {
            var o = ExportOptions()
            switch text("format").uppercased() {
            case "JPEG", "": o.format = .jpeg
            case "TIFF": o.format = .tiff
            case "PNG": o.format = .png
            case "AVIF": o.format = .avif
            default: return nil
            }
            if let q = number("jpeg_quality") { o.quality = Int((q <= 1 ? q * 100 : q).rounded().within(0...100)) }
            if on("jpeg_useLimitSize"), let k = number("jpeg_limitSize"), k >= 1 { o.maxKB = Int(k.within(1...1e6)) }
            switch text("export_colorSpace").lowercased().filter(\.isLetter) {
            case "adobergb": o.colorProfile = .adobeRGB
            case "prophotorgb": o.colorProfile = .proPhotoRGB
            case "displayp3", "pthree", "p": o.colorProfile = .displayP3
            default: o.colorProfile = .sRGB
            }
            if o.format == .tiff || o.format == .png, let b = number("export_bitDepth"), b == 8 || b == 16 { o.bitDepth = Int(b) }
            o.uppercaseExtension = text("extensionCase") == "uppercase"
            if let r = number("size_resolution"), r > 0 { o.resolution = (text("size_resolutionUnits") == "cm" ? r * 2.54 : r).within(1...10_000) }
            if on("size_doConstrain") {
                func pixels(_ k: String) -> Int? {
                    guard let v = number(k), v > 0 else { return nil }
                    let px = switch text("size_units") { case "inches", "inch", "in": v * o.resolution; case "cm": v / 2.54 * o.resolution; default: v }
                    return Int(px.rounded().within(1...100_000))
                }
                let w = pixels("size_maxWidth"), h = pixels("size_maxHeight")
                if let v = w ?? h { o.resizeValue = v; o.resizeHeight = h ?? v }
                switch text("size_resizeType") {
                case "longEdge" where w ?? h != nil: o.resize = .longEdge
                case "shortEdge" where w ?? h != nil: o.resize = .shortEdge
                case "dimensions" where w ?? h != nil: o.resize = .dimensions
                case "wh" where w != nil && h != nil: o.resize = .widthHeight
                case "wh" where w != nil: o.resize = .width
                case "wh" where h != nil: o.resize = .height
                case "megapixels": if let m = number("size_megapixels"), m > 0 { o.resize = .megapixels; o.megapixels = m.within(0.01...1000) }
                case "percentage": if let p = number("size_percentage"), p > 0 { o.resize = .percentage; o.percentage = p.within(1...1000) }
                default: break
                }
                if case .bool(let b)? = values["size_doNotEnlarge"] { o.enlarge = !b }
            }
            if on("outputSharpeningOn") {
                let medium: OutputSharpening.Medium = switch text("outputSharpeningMedia") { case "matte": .matte; case "glossy": .glossy; default: .screen }
                o.sharpening = OutputSharpening(medium, number("outputSharpeningLevel").map { $0 <= 1 ? .low : $0 >= 3 ? .high : .standard } ?? .standard)
            }
            switch text("embeddedMetadataOption") {
            case "copyrightOnly": o.metadata = .copyrightOnly
            case "copyrightAndContactOnly": o.metadata = .copyrightAndContact
            case "allExceptCameraInfo", "allExceptCameraRawInfo": o.metadata = .allExceptCamera
            default: break
            }
            o.stripLocation = on("removeLocationMetadata"); o.removePeople = on("removeFaceMetadata")
            return o
        }
    }
}

private extension Double {
    func within(_ r: ClosedRange<Double>) -> Double { isFinite ? Swift.min(Swift.max(self, r.lowerBound), r.upperBound) : r.lowerBound }
}

extension LightroomImporter {
    /// The services Photon can keep on publishing.
    private var drives: [LightroomCatalog.PublishService] { catalog.publishServices.filter { $0.isHardDrive && $0.folder != nil && $0.options != nil } }

    /// The others, as collections in a set of the service's name. Their ids are below zero: they're another table's.
    func servicesAsCollections() -> [LightroomCatalog.Collection] {
        guard options.publishServices else { return [] }
        var out: [LightroomCatalog.Collection] = []
        for s in catalog.publishServices where !(s.isHardDrive && s.folder != nil && s.options != nil) && !s.folders.isEmpty {
            out.append(.init(id: -s.id, name: s.name, kind: .set, parent: nil, photos: [], rules: nil))
            out += s.folders.map { f in var c = f; c.id = -f.id; c.parent = -(f.parent ?? s.id); return c }
            if ledger.collections[String(-s.id)] == nil {
                approximate[!s.isHardDrive ? "Publish services to websites and plug-ins (as plain collections)" : s.options == nil
                    ? "Publish services for originals, DNG or PSD files (as plain collections)" : "Publish services without a folder of their own (as plain collections)", default: 0] += 1
            }
        }
        return out
    }

    func publishServices(dryRun: Bool) throws {
        guard options.publishServices, !drives.isEmpty else { return }
        let store = PublishStore(folder: library)
        if dryRun { var l = store.load(); bring(&l, dryRun: true) } else { try store.update { bring(&$0, dryRun: false) } }
    }

    private func bring(_ lib: inout PublishLibrary, dryRun: Bool) {
        let originals = Set(places.values.map { CollectionLibrary.key(VirtualCopy.master(of: $0)) })
        for s in drives {
            let root = URL(fileURLWithPath: s.folder!, isDirectory: true), key = String(s.id)
            let id: UUID
            if let known = ledger.published[key] { id = known.id } else {
                var name = s.name.trimmingCharacters(in: .whitespacesAndNewlines)
                if name.isEmpty { name = root.lastPathComponent }
                if let have = lib.find(name), SafeFiles.same(have.root, root) { id = have.id } else {
                    if lib.find(name) != nil {
                        let stem = name + " (Lightroom)"
                        var n = 2
                        name = stem
                        while lib.find(name) != nil { name = "\(stem) \(n)"; n += 1 }
                    }
                    guard let made = try? lib.create(name, path: root, options: s.options!, first: nil) else { continue }
                    id = made
                    report.publishServices += 1
                    approximate["Publish services (check their export settings)", default: 0] += 1
                    if s.renames { approximate["Publish services' own file names (new files get the photo's name)", default: 0] += 1 }
                    if s.watermark { dropped["Publish services' watermarks", default: 0] += 1 }
                }
                ledger.published[key] = .init(id: id)
            }
            // (one deleted in Photon stays deleted)
            guard var mine = lib[id] else { continue }
            folders(of: s, in: &mine, originals: originals, dryRun: dryRun)
            lib[id] = mine
        }
    }

    private func folders(of s: LightroomCatalog.PublishService, in mine: inout PublishService, originals: Set<String>, dryRun: Bool) {
        let byID = Dictionary(s.folders.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var made: [Int64: UUID?] = [:], new = Set<Int64>()
        /// Smart folders some of whose rules Photon doesn't have.
        var partly = Set<Int64>()
        func add(_ c: LightroomCatalog.Collection, depth: Int) -> UUID? {
            if let m = made[c.id] { return m }
            made[c.id] = .some(nil)
            guard depth < 100 else { return nil }
            if let known = ledger.published[String(c.id)] { made[c.id] = mine.folders[known.id].map(\.id); return mine.folders[known.id]?.id }
            var parent: UUID?
            if let p = c.parent {
                guard let q = byID[p], let u = add(q, depth: depth + 1) else { return nil }
                parent = u
            }
            var rules: SmartRuleGroup?
            if c.kind == .smart {
                guard let t = c.rules, let r = try? LightroomSmartCollection.read(t) else { dropped["Smart collections that couldn't be read", default: 0] += 1; return nil }
                for x in r.skipped { dropped["Smart collection rule: \(x)", default: 0] += 1 }
                if r.rules.items.isEmpty, !r.skipped.isEmpty { dropped["Smart collections with no rule Photon has", default: 0] += 1; return nil }
                if !r.skipped.isEmpty { partly.insert(c.id) }
                rules = r.rules
            }
            let kind: CollectionKind = c.kind == .set ? .set : c.kind == .smart ? .smart : .collection
            var name = c.name.trimmingCharacters(in: .whitespacesAndNewlines)
            if name.isEmpty { name = "Untitled" }
            func same(_ n: String) -> PhotoCollection? { mine.folders.collections.first { $0.parent == parent && $0.name.caseInsensitiveCompare(n) == .orderedSame } }
            var id = same(name).flatMap { $0.kind == kind ? $0.id : nil }
            if id == nil {
                let stem = name
                var n = 2
                while same(name) != nil { name = "\(stem) \(n)"; n += 1 }
                id = try? mine.folders.create(name, kind: kind, in: parent, rules: rules)
                if id != nil { new.insert(c.id); if kind != .set { report.publishFolders += 1 } }
            }
            if let i = id { ledger.published[String(c.id)] = .init(id: i) }
            made[c.id] = id
            return id
        }
        for c in s.folders {
            guard let id = add(c, depth: 0), let folder = mine.folders[id], folder.kind != .set else { continue }
            var fresh: Set<String>?
            if folder.kind == .collection {
                var known = ledger.published[String(c.id)] ?? .init(id: id), had = Set(known.photos)
                let list = c.photos.compactMap { places[$0] }.filter { had.insert(CollectionLibrary.key($0)).inserted }
                _ = try? mine.folders.add(list, to: id)
                known.photos += list.map(CollectionLibrary.key)
                ledger.published[String(c.id)] = known
                fresh = Set(list.map(CollectionLibrary.key))
            } else if !new.contains(c.id) || partly.contains(c.id) { continue }
            alreadyPublished(s.published[c.id] ?? [], only: fresh, in: id, of: &mine, originals: originals, dryRun: dryRun)
        }
    }

    /// Photos Lightroom has published stay published when their files are in the folder. Without its file a photo is new.
    /// Never one of the catalog's own photos: a published file goes to the Trash when its photo leaves the folder.
    private func alreadyPublished(_ list: [LightroomCatalog.Published], only: Set<String>?, in id: UUID, of mine: inout PublishService, originals: Set<String>, dryRun: Bool) {
        let wanted = list.compactMap { p in places[p.photo].map { (p, CollectionLibrary.key($0)) } }.filter { only?.contains($0.1) ?? true }
        guard !wanted.isEmpty else { return }
        var look = PhotoCollection(name: "", kind: .collection)
        look.photos = wanted.map(\.1)
        var items: [String: PhotoItem] = [:]
        for it in SmartCatalog.items(of: look) {
            items[CollectionLibrary.key(it.id)] = it
            if let c = it.companion, it.copyIndex == nil, items[CollectionLibrary.key(c)] == nil { items[CollectionLibrary.key(c)] = it }
        }
        let place = mine.place(id), dir = mine.root.appendingPathComponent(place, isDirectory: true), dirKey = CollectionLibrary.folderKey(dir)
        let there = Set((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
        var files = mine.files(id), photos = Set(files.map(\.photo)), names = Set(files.map { $0.name.lowercased() }), missing = 0
        for (p, key) in wanted {
            guard let it = items[key] else { continue }
            let photo = CollectionLibrary.key(it.id)
            guard !photos.contains(photo) else { continue }
            let name: String
            if let f = p.file {
                let u = URL(fileURLWithPath: f)
                guard CollectionLibrary.folderKey(u.deletingLastPathComponent()) == dirKey else { missing += 1; continue }
                name = u.lastPathComponent
            } else { name = it.master.deletingPathExtension().lastPathComponent + "." + mine.options.fileExtension(for: it) }
            guard there.contains(name), !names.contains(name.lowercased()), !originals.contains(CollectionLibrary.key(dir.appendingPathComponent(name))) else { missing += 1; continue }
            photos.insert(photo); names.insert(name.lowercased())
            let made = (try? FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent(name).path))?[.modificationDate] as? Date
            files.append(PublishedFile(photo: photo, name: name, stamp: dryRun || p.modified ? "" : (try? PublishStamp.current(it)) ?? "",
                                       settings: mine.settingsStamp, naming: mine.namingStamp, date: made ?? Date()))
            report.publishedPhotos += 1
        }
        if missing > 0 { approximate["Published photos whose files aren't there (Publish makes them again)", default: 0] += missing }
        guard files.count != mine.files(id).count else { return }
        mine.published[id.uuidString] = files
        mine.places[id.uuidString] = place
    }
}
