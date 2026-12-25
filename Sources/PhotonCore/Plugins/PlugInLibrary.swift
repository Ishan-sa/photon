import Foundation

// The plug-ins on this Mac: <Photon's support folder>/Plug-ins/<identifier>/, and Plug-ins.json beside it,
// which says which are turned on.
//
// Installing copies the manifest, the one file it names and a licence text, nothing else, and turns nothing
// on. Turning one on is for exactly the files that are there (their digest): if anything changes them, the
// plug-in is off again until somebody turns it back on.

/// Where a filter's plug-in stands, for a document that uses it.
public enum PlugInStatus: Equatable, Sendable {
    case ready
    case missing
    case off
    /// The files can't be used: why.
    case broken(String)
    /// Another version is installed than the filter was made with.
    case otherVersion(String)
}

public final class PlugInLibrary: @unchecked Sendable {
    /// One in the folder, usable or not.
    public struct Installed: Identifiable, Sendable {
        /// The folder's name, which is the identifier.
        public let id: String
        public let folder: URL
        public let package: PlugInPackage?
        public let problem: String?
        public let enabled: Bool
        /// It was turned on once, and its files have changed since.
        public let changed: Bool
        public var manifest: PlugInManifest? { package?.manifest }
        public var name: String { manifest?.name ?? id }
    }

    public struct Outcome: Sendable {
        public let plugIn: Installed
        /// The version that was there before.
        public let replaced: String?
    }

    /// The person's; a test or a task can use another.
    public static var current: PlugInLibrary { override ?? shared }
    @TaskLocal public static var override: PlugInLibrary?
    static let shared = PlugInLibrary()

    private let fixed: URL?
    var unitRunner: any ImageUnitRunner = ImageUnitProcess()
    /// `support`: Photon's support folder, or a test's.
    public init(support: URL? = nil) { fixed = support }
    var support: URL { fixed ?? DocumentPackage.supportDirectory }
    /// Not the person's own: a test's, or an automated run's.
    var isOwn: Bool { fixed != nil || ProcessInfo.processInfo.environment["PHOTON_SUPPORT_DIR"] != nil }
    public var folder: URL { support.appendingPathComponent("Plug-ins", isDirectory: true) }
    var stateFile: URL { support.appendingPathComponent("Plug-ins.json") }
    static let maxInstalled = 200

    private struct State: Codable, Equatable {
        /// Identifier → the digest it was turned on for.
        var on: [String: String] = [:]
        init() {}
        init(from decoder: Decoder) throws { on = (try? decoder.container(keyedBy: CodingKeys.self).decode([String: String].self, forKey: .on)) ?? [:] }
    }

    private let lock = NSLock()
    private var read: (stamp: String, list: [Installed])?

    /// Read again when something in the folder came, went or was turned on or off.
    public func installed() -> [Installed] {
        let stamp = "\(folder.path) \(SafeFiles.stamp(folder) ?? "-") \(SafeFiles.stamp(stateFile) ?? "-")"
        lock.lock(); defer { lock.unlock() }
        if let r = read, r.stamp == stamp { return r.list }
        let list = scan()
        read = (stamp, list)
        return list
    }

    /// Looks at the files themselves again (Filter ▸ Plug-ins… does when it opens).
    public func refresh() { lock.lock(); read = nil; lock.unlock() }

    private func state() -> State {
        guard let d = try? Data(contentsOf: stateFile), d.count < 1 << 20, let s = try? JSONDecoder().decode(State.self, from: d) else { return State() }
        return s
    }

    private func scan() -> [Installed] {
        let on = state().on
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { !$0.hasPrefix(".") }.sorted().prefix(Self.maxInstalled)
        return names.compactMap { n -> Installed? in
            let u = folder.appendingPathComponent(n, isDirectory: true)
            var dir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: u.path, isDirectory: &dir), dir.boolValue else { return nil }
            do {
                guard !PlugInFiles.isLink(u) else { throw PlugInError("The folder is a link. A plug-in has to be installed in Photon's own folder.") }
                let p = try PlugInPackage(folder: u)
                guard p.manifest.identifier == n else { throw PlugInError("The folder's name isn't the plug-in's identifier (\(p.manifest.identifier)).") }
                return Installed(id: n, folder: u, package: p, problem: nil, enabled: on[n] == p.digest, changed: on[n] != nil && on[n] != p.digest)
            } catch { return Installed(id: n, folder: u, package: nil, problem: error.localizedDescription, enabled: false, changed: on[n] != nil) }
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// A plug-in, or a filter of an Image Unit (ImageUnits.swift).
    public func find(_ id: String) -> Installed? { id.hasPrefix(ImageUnit.prefix) ? unitFilter(id)?.installed : installed().first { $0.id == id } }

    /// By identifier, or by a name only one of them has.
    public func named(_ s: String) throws -> Installed {
        if let p = find(s.lowercased()) { return p }
        let all = installed() + units().filter(\.enabled).flatMap(\.filters).compactMap { find($0.identifier) }, same = all.filter { $0.name.compare(s, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
        if same.count == 1 { return same[0] }
        if same.count > 1 { throw PlugInError("More than one plug-in is called “\(s)”: use \(same.map(\.id).joined(separator: " or ")).") }
        throw PlugInError("There's no plug-in “\(s)”." + (all.isEmpty ? " None is installed." : " Installed: \(all.map(\.id).joined(separator: ", "))."))
    }

    /// The ones the Filter menu lists.
    public var usable: [PlugInManifest] { installed().filter(\.enabled).compactMap(\.manifest) + units().filter(\.enabled).flatMap(\.filters) }

    public func status(_ u: PlugInUse) -> PlugInStatus {
        guard let i = find(u.identifier) else { return .missing }
        if let p = i.problem { return .broken(p) }
        guard let p = i.package else { return .missing }
        if PlugInVersion(p.manifest.version) != PlugInVersion(u.version) { return .otherVersion(p.manifest.version) }
        guard i.enabled else { return .off }
        if let why = PlugInEngine.failure(p.digest) { return .broken(why) }
        return .ready
    }

    /// Why plug-ins can't run in a document of this colour mode: they get red, green and blue (a grey three
    /// times), and nothing is turned into those behind the person's back.
    public static func refusal(for s: DocColorSpace) -> String? {
        DocColorSpace.allCases.contains(s) || s.isGray ? nil : "Plug-ins work in RGB and Grayscale documents. Change this one's mode in Image ▸ Mode first."
    }

    // MARK: Changing

    private func change(_ body: (inout State) throws -> Void) throws {
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        try FileLock.hold(stateFile) {
            var s = state()
            let was = s
            try body(&s)
            guard s != was || !FileManager.default.fileExists(atPath: stateFile.path) else { return }
            let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
            try LibraryFile.write(try e.encode(s), to: stateFile, replacing: State.self)
        }
        refresh()
    }

    /// Copies a plug-in in from a folder. It's checked, not run; it stays off until it's turned on.
    @discardableResult public func install(from url: URL, allowOlder: Bool = false) throws -> Outcome {
        if let f = ForeignPlugIn.look(at: url) { throw PlugInError(f.why) }
        var dir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &dir) else { throw PlugInError("There's nothing at \(url.path).") }
        let from = dir.boolValue ? url : url.lastPathComponent == PlugInManifest.fileName ? url.deletingLastPathComponent() : url
        guard dir.boolValue || from != url else { throw PlugInError("A Photon plug-in is a folder with a plugin.json in it.") }
        let p = try PlugInPackage(folder: from), m = p.manifest
        let licence = try ["LICENSE", "LICENSE.txt", "LICENSE.md"].first { FileManager.default.fileExists(atPath: from.appendingPathComponent($0).path) }.map { ($0, try PlugInFiles.read($0, in: from, max: PlugInManifest.maxBytes)) }
        let to = folder.appendingPathComponent(m.identifier, isDirectory: true)
        guard !SafeFiles.same(from, to) else { throw PlugInError("“\(m.name)” is installed already.") }
        var replaced: String?
        try change { s in
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if PlugInFiles.isLink(to) { throw PlugInError("\(to.path) is a link, so nothing was written there. Remove it first.") }
            refresh()
            if let old = find(m.identifier) {
                replaced = old.manifest?.version ?? "?"
                if !allowOlder, let a = old.manifest.flatMap({ PlugInVersion($0.version) }), let b = PlugInVersion(m.version), b < a {
                    throw PlugInError("“\(m.name)” \(old.manifest?.version ?? "") is installed, which is newer than this one (\(m.version)).")
                }
            } else if installed().count >= Self.maxInstalled { throw PlugInError("There are \(Self.maxInstalled) plug-ins installed, which is the most.") }
            try SafeFiles.replacing(to) { tmp in
                try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: false)
                try p.manifestData.write(to: tmp.appendingPathComponent(PlugInManifest.fileName))
                try p.payload.write(to: tmp.appendingPathComponent(m.file))
                if let (n, d) = licence { try d.write(to: tmp.appendingPathComponent(n)) }
            }
            if s.on[m.identifier] != p.digest { s.on[m.identifier] = nil }     // the same files again stay on
        }
        refresh()
        guard let i = find(m.identifier) else { throw PlugInError("“\(m.name)” couldn't be installed.") }
        return Outcome(plugIn: i, replaced: replaced)
    }

    /// Turns one on, once it's known to compile.
    @discardableResult public func enable(_ id: String) throws -> Installed {
        refresh()
        let i = try named(id)
        guard let p = i.package else { throw PlugInError("“\(i.name)” can't be turned on: \(i.problem ?? "it can't be read.")") }
        if case .failure(let e) = PlugInEngine.prepare(p, again: true) { throw PlugInError("“\(i.name)” can't be turned on: \(e.message)") }
        try change { $0.on[i.id] = p.digest }
        return find(i.id) ?? i
    }

    @discardableResult public func disable(_ id: String) throws -> Installed {
        let i = try named(id)
        try change { $0.on[i.id] = nil }
        return find(i.id) ?? i
    }

    /// Deletes Photon's copy. Documents that use it keep their last picture of it.
    @discardableResult public func remove(_ id: String) throws -> Installed {
        let i = try named(id)
        // only what Photon copied in: an Image Unit is macOS's or another program's
        guard !i.id.hasPrefix(ImageUnit.prefix), SafeFiles.same(i.folder.deletingLastPathComponent(), folder) else {
            throw PlugInError("“\(i.name)” is part of an Image Unit, which Photon didn't install, so it isn't removed. It can be turned off; to delete it, use the program it came with or the Finder.")
        }
        try change { s in
            try FileManager.default.removeItem(at: i.folder)              // (a link: the link, not what it leads to)
            s.on[i.id] = nil
        }
        return i
    }

    /// Reads, checks and compiles a plug-in that isn't installed, for the person making one.
    public static func check(_ url: URL) throws -> PlugInPackage {
        if let f = ForeignPlugIn.look(at: url) { throw PlugInError(f.why) }
        let p = try PlugInPackage(folder: url.lastPathComponent == PlugInManifest.fileName ? url.deletingLastPathComponent() : url)
        if case .failure(let e) = PlugInEngine.prepare(p, again: true) { throw e }
        return p
    }
}

extension SmartFilter {
    /// A filter of a plug-in, with its defaults.
    public init(plugIn m: PlugInManifest, _ values: [String: Double] = [:]) {
        self.init(.plugIn)
        plugIn = PlugInUse(m)
        for p in params { self.values[p.key] = p.clamp(values[p.key] ?? p.defaultValue) }
    }

    /// Its settings: the kind's, or the plug-in's own.
    public var params: [SmartFilterParam] { kind == .plugIn ? plugIn?.parameters.map(\.param) ?? [] : kind.params }
    public func param(_ key: String) -> SmartFilterParam? { kind == .plugIn ? params.first { $0.key == key } : kind.param(key) }
    /// Its name in the Layers panel and History.
    public var label: String { kind == .plugIn ? plugIn?.name ?? kind.label : neural?.label ?? kind.label }
    public var hasDialog: Bool { kind == .plugIn ? !params.isEmpty : kind == .neural || kind.hasDialog }

    /// nil for Photon's own filters.
    public var plugInStatus: PlugInStatus? { kind != .plugIn ? nil : plugIn.map { PlugInLibrary.current.status($0) } ?? .missing }

    /// Changes when the plug-in comes, goes or is turned on or off, so that a kept picture isn't used after it.
    var plugInState: String { "\(plugInStatus.map { "\($0)" } ?? "") \(plugIn.flatMap { PlugInLibrary.current.find($0.identifier)?.package?.digest } ?? "")" }

    /// The filter for the version installed now, keeping the settings it still has.
    public func updated(to m: PlugInManifest) -> SmartFilter {
        var f = self
        f.plugIn = PlugInUse(m)
        f.values = [:]
        for p in f.params { f.values[p.key] = p.clamp(values[p.key] ?? p.defaultValue) }
        return f
    }

    /// What to tell the person when the plug-in can't run; nil when it can.
    public var plugInNotice: String? {
        guard let s = plugInStatus, s != .ready else { return nil }
        guard let u = plugIn else { return "This filter's plug-in isn't named in the document." }
        let kept = "Until then the layer shows the filter's last result, if the document has one."
        switch s {
        case .ready: return nil
        case .missing: return "“\(u.name)” needs the plug-in \(u.identifier) \(u.version), which isn't installed. \(kept)"
        case .off: return "“\(u.name)” needs the plug-in \(u.identifier), which is turned off. Turn it on in Filter ▸ Plug-ins…. \(kept)"
        case .broken(let why): return "The plug-in “\(u.name)” can't run: \(why) \(kept)"
        case .otherVersion(let v): return "“\(u.name)” was made with version \(u.version) of its plug-in, and \(v) is installed. Update the filter to use it, which can change how it looks. \(kept)"
        }
    }
}
