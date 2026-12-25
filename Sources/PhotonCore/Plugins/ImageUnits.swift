import CoreImage
import CryptoKit
import Foundation

// Image Units: Core Image's own plug-ins, bundles in the Image Units folders of /Library/Graphics and
// ~/Library/Graphics. They're other people's native code, so listing them reads their Info.plist and nothing
// else, and one is loaded only after somebody turned that one on, for exactly the files it had then.
//
// What macOS does with them (tried on 27.2): `CIPlugIn.load(_:allowExecutableCode:)` is deprecated since 10.15 and
// still works for a unit with code, in a process whose signature allows other people's libraries. A unit made only
// of kernels (.cikernel) is taken without a word and no filter comes of it. The code runs as soon as it's loaded
// and can't be unloaded. So Photon never loads one itself: photon-cli does, in a process of its own that can't
// write files, read the person's folders, use the network or start anything, and that is given up when it takes
// too long (ImageUnitHost.swift). A unit that crashes ends that process and not Photon.

public struct ImageUnit: Identifiable, Sendable, Equatable {
    /// "unit." and the bundle's identifier.
    public let id: String
    public let url: URL
    public let name: String
    public let version: String
    /// The classes its Info.plist lists.
    public let filters: [String]
    /// Why it can't be turned on; nil when it can.
    public let problem: String?
    let digest: String

    static let prefix = "unit."

    /// Read from the bundle's Info.plist; nil when it isn't an Image Unit.
    static func read(_ url: URL) -> ImageUnit? {
        guard !PlugInFiles.isLink(url),
              let d = try? PlugInFiles.read("Info.plist", in: url.appendingPathComponent("Contents"), max: 1 << 20),
              let info = try? PropertyListSerialization.propertyList(from: d, format: nil) as? [String: Any],
              let list = info["CIPlugInFilterList"] as? [String: Any], !list.isEmpty else { return nil }
        func text(_ k: String) -> String? { (info[k] as? String).flatMap { PlugInManifest.isPlain($0, 1...60) ? $0 : nil } }
        let base = url.deletingPathExtension().lastPathComponent
        let name = text("CFBundleName") ?? (PlugInManifest.isPlain(base, 1...60) ? base : "Image Unit")
        let v = text("CFBundleShortVersionString") ?? text("CFBundleVersion") ?? "1"
        let classes = list.keys.filter { $0.range(of: "^[A-Za-z_][A-Za-z0-9_]{0,99}$", options: .regularExpression) != nil }.sorted()
        var why: String?, sum = ""
        if text("CFBundleExecutable") == nil { why = "it holds only Core Image kernels and no program. macOS no longer makes filters of those." }
        else { do { sum = try digest(url) } catch { why = error.localizedDescription } }
        return ImageUnit(id: prefix + plain(text("CFBundleIdentifier") ?? base), url: url, name: name, version: PlugInVersion(v) == nil ? "1" : v, filters: Array(classes.prefix(64)), problem: why, digest: sum)
    }

    /// Letters a plug-in's identifier may have.
    static func plain(_ s: String) -> String {
        let parts = s.lowercased().split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }.map(String.init)
        let t = parts.isEmpty ? "unnamed" : parts.joined(separator: ".")
        return t.count <= 36 ? t : String(t.prefix(24)).trimmingCharacters(in: CharacterSet(charactersIn: ".")) + "." + SHA256.hash(data: Data(s.utf8)).prefix(5).map { String(format: "%02x", $0) }.joined()
    }

    static let maxFiles = 5000, maxBytes = 512 << 20

    nonisolated(unsafe) private static var known: [String: String] = [:]
    private static let lock = NSLock()

    /// Of every file in the bundle, so that turning it on is for these files only. The files are read again when
    /// anything about them changed.
    static func digest(_ url: URL) throws -> String {
        guard let e = FileManager.default.enumerator(atPath: url.path) else { throw PlugInError("it can't be read.") }
        var files: [(name: String, link: Bool)] = [], bytes = 0, stamp = url.path
        for case let n as String in e {
            var s = stat()
            guard lstat(url.appendingPathComponent(n).path, &s) == 0 else { continue }
            let kind = s.st_mode & S_IFMT
            stamp += "\n\(n) \(s.st_ino) \(s.st_size) \(s.st_mtimespec.tv_sec).\(s.st_mtimespec.tv_nsec) \(s.st_ctimespec.tv_sec).\(s.st_ctimespec.tv_nsec) \(s.st_mode)"
            if kind == S_IFDIR { continue }
            guard kind == S_IFREG || kind == S_IFLNK else { throw PlugInError("“\((n as NSString).lastPathComponent)” in it isn't an ordinary file.") }
            files.append((n, kind == S_IFLNK)); bytes += Int(s.st_size)
            guard files.count <= maxFiles, bytes <= maxBytes else { throw PlugInError("it's bigger than any Image Unit should be.") }
        }
        lock.lock(); let was = known[stamp]; lock.unlock()
        if let was { return was }
        var h = SHA256()
        let root = url.resolvingSymlinksInPath().path + "/"
        for f in files.sorted(by: { $0.name < $1.name }) {
            let u = url.appendingPathComponent(f.name)
            h.update(data: Data("\(f.name)\n".utf8))
            if f.link {
                // (a bundle with versions links inside itself)
                guard u.resolvingSymlinksInPath().path.hasPrefix(root) else { throw PlugInError("“\((f.name as NSString).lastPathComponent)” in it is a link to somewhere else.") }
                h.update(data: Data(((try? FileManager.default.destinationOfSymbolicLink(atPath: u.path)) ?? "").utf8))
            } else { h.update(data: try Data(contentsOf: u, options: .mappedIfSafe)) }
        }
        let sum = h.finalize().map { String(format: "%02x", $0) }.joined()
        lock.lock(); known[stamp] = sum; lock.unlock()
        return sum
    }
}

/// One filter of a unit that's on: what a document and the Filter menu see.
struct ImageUnitFilter: Codable, Equatable, Sendable {
    var className: String
    var manifest: PlugInManifest
}

extension PlugInLibrary {
    /// One Image Unit as the Plug-ins window lists it.
    public struct FoundUnit: Identifiable, Sendable {
        public let unit: ImageUnit
        public let enabled: Bool
        /// Its files have changed since it was turned on.
        public let changed: Bool
        /// Of one that's on: the filters it gave, and those that can't be used with why.
        public let filters: [PlugInManifest]
        public let left: [String]
        public var id: String { unit.id }
    }

    struct UnitState: Codable, Equatable {
        struct On: Codable, Equatable {
            var digest: String
            var filters: [ImageUnitFilter]
            var left: [String]?
        }
        var on: [String: On] = [:]
        init() {}
        init(from decoder: Decoder) throws { on = (try? decoder.container(keyedBy: CodingKeys.self).decode([String: On].self, forKey: .on)) ?? [:] }
    }

    var unitFile: URL { support.appendingPathComponent("Image Units.json") }

    /// For a test or an automated run: nothing is started.
    public func stubUnits() { unitRunner = ImageUnitStub() }

    /// Where macOS keeps them. A test, and a run with its own support folder, has its own.
    public var unitFolders: [URL] {
        if isOwn { return [support.appendingPathComponent("Image Units", isDirectory: true)] }
        return [FileManager.default.homeDirectoryForCurrentUser, URL(fileURLWithPath: "/")].map { $0.appendingPathComponent("Library/Graphics/Image Units", isDirectory: true) }
    }

    /// Photoshop plug-ins on this Mac, which Photon can only name.
    public func photoshopPlugIns() -> [ForeignPlugIn] {
        ForeignPlugIn.photoshopPlugIns(in: isOwn ? support.appendingPathComponent("Photoshop Plug-ins", isDirectory: true) : URL(fileURLWithPath: "/Library/Application Support/Adobe/Plug-Ins/CC", isDirectory: true))
    }

    private func unitState() -> UnitState {
        guard let d = try? Data(contentsOf: unitFile), d.count < 4 << 20, let s = try? JSONDecoder().decode(UnitState.self, from: d) else { return UnitState() }
        return s
    }

    /// Every unit in the folders. Nothing of theirs is loaded.
    public func units() -> [FoundUnit] {
        let on = unitState().on
        var seen = Set<String>()
        return unitFolders.flatMap { f in
            ((try? FileManager.default.contentsOfDirectory(atPath: f.path)) ?? []).filter { $0.hasSuffix(".plugin") && !$0.hasPrefix(".") }.sorted().prefix(Self.maxInstalled).map { f.appendingPathComponent($0, isDirectory: true) }
        }.compactMap(ImageUnit.read).filter { seen.insert($0.id).inserted }.map { u in
            let o = on[u.id], ok = o != nil && u.problem == nil && o?.digest == u.digest
            return FoundUnit(unit: u, enabled: ok, changed: o != nil && !ok, filters: ok ? o!.filters.map(\.manifest) : [], left: ok ? o!.left ?? [] : [])
        }.sorted { $0.unit.name.localizedStandardCompare($1.unit.name) == .orderedAscending }
    }

    public func unit(named s: String) throws -> FoundUnit {
        let all = units(), l = s.lowercased()
        if let u = all.first(where: { $0.id == l || $0.id == ImageUnit.prefix + l }) { return u }
        let same = all.filter { $0.unit.name.lowercased() == l }
        if same.count == 1 { return same[0] }
        throw PlugInError("There's no Image Unit “\(s)”." + (all.isEmpty ? " None is in \(unitFolders.map(\.path).joined(separator: " or "))." : " Found: \(all.map(\.id).joined(separator: ", "))."))
    }

    /// A filter of a unit, on or not, as the library's `find` gives it.
    func unitFilter(_ id: String) -> (installed: Installed, unit: ImageUnit, className: String)? {
        guard id.hasPrefix(ImageUnit.prefix), let e = unitState().on.first(where: { $0.value.filters.contains { $0.manifest.identifier == id } }), let f = e.value.filters.first(where: { $0.manifest.identifier == id }),
              let u = units().first(where: { $0.id == e.key }) else { return nil }
        let p = PlugInPackage(unit: f.manifest, digest: u.unit.digest + f.className)
        return (Installed(id: id, folder: u.unit.url, package: p, problem: nil, enabled: u.enabled, changed: u.changed), u.unit, f.className)
    }

    private func change(units body: (inout UnitState) -> Void) throws {
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        try FileLock.hold(unitFile) {
            var s = unitState(); body(&s)
            let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
            try LibraryFile.write(try e.encode(s), to: unitFile, replacing: UnitState.self)
        }
        refresh()
    }

    /// Runs the unit's code for the first time, in its own process, to learn what its filters are.
    @discardableResult public func enable(unit s: String) throws -> FoundUnit {
        let u = try unit(named: s).unit
        if let why = u.problem { throw PlugInError("“\(u.name)” can't be turned on: \(why)") }
        let r: ImageUnitHost.Described
        do { r = try unitRunner.describe(u) } catch { throw PlugInError("“\(u.name)” can't be turned on: \(error.localizedDescription)") }
        var used = Set<String>(), made: [ImageUnitFilter] = []
        for f in r.filters where u.filters.contains(f.className) {
            // (what came back from the other process is as little to be trusted as a manifest)
            let name = PlugInManifest.isPlain(f.name, 1...60) ? f.name : f.className
            var id = u.id + "." + ImageUnit.plain(f.className); if id.count > 80 { id = String(id.prefix(80)) }
            guard PlugInManifest.isIdentifier(id), used.insert(id).inserted else { continue }
            let keys = Set(f.parameters.map(\.key))
            made.append(ImageUnitFilter(className: f.className, manifest: PlugInManifest(identifier: id, name: String(name.prefix(60)), version: u.version, kind: .unit, file: u.url.lastPathComponent,
                                                                                       description: "From the Image Unit “\(u.name)”.", parameters: keys.count == f.parameters.count ? Array(f.parameters.filter { $0.problem == nil }.prefix(PlugInManifest.maxParameters)) : [])))
        }
        let left = r.left.prefix(64).map { String($0.prefix(200)) }.filter { PlugInManifest.isPlain($0, 1...200) }
        guard !made.isEmpty else { throw PlugInError("“\(u.name)” can't be turned on: " + (left.first ?? "no filter came of it.")) }
        for f in made { PlugInEngine.forget(u.digest + f.className) }
        try change(units: { $0.on[u.id] = .init(digest: u.digest, filters: made, left: left.isEmpty ? nil : left) })
        return try unit(named: u.id)
    }

    @discardableResult public func disable(unit s: String) throws -> FoundUnit {
        let u = try unit(named: s)
        try change(units: { $0.on[u.id] = nil })
        return try unit(named: u.id)
    }
}
