import CryptoKit
import Darwin
import Foundation
import SystemConfiguration

// Sync through a folder somebody picks (iCloud Drive, Dropbox, a NAS…), so the same photos can be edited on
// two Macs. No server and no account: each Mac writes what it knows into its own part of the folder and reads
// the others'. `SyncFolder` has the layout, `SyncRegister` the rule for putting changes together.
//
// What never happens: a photo, a RAW or an `.xmp` written; a missing, empty, half-downloaded or newer file
// taken for "deleted"; an earlier sidecar replaced without a copy of it kept in `sync/earlier`.

/// What the person chose. Off until they turn it on.
public struct FolderSyncSettings: Codable, Equatable, Sendable {
    public var on = false
    public var paused = false
    public var folder = ""
    /// Names of people and where their faces are. Off: it's biometric.
    public var people = false
    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        on = (try? c.decode(Bool.self, forKey: .on)) ?? false
        paused = (try? c.decode(Bool.self, forKey: .paused)) ?? false
        folder = (try? c.decode(String.self, forKey: .folder)) ?? ""
        people = (try? c.decode(Bool.self, forKey: .people)) ?? false
    }
    private enum CodingKeys: String, CodingKey { case on, paused, folder, people }
}

public struct FolderSyncStatus: Codable, Equatable, Sendable {
    public enum State: String, Codable, Sendable { case off, paused, upToDate, waiting, needsYou, problem }
    /// Something sync won't do without being told.
    public enum Question: String, Codable, Sendable {
        /// The folder had this Mac's files and now has none.
        case emptied
        /// Many photos' edits disappeared here at once.
        case resets
    }
    public struct Mac: Codable, Equatable, Sendable, Identifiable {
        public var id: String, name: String, date: Date
        public init(id: String, name: String, date: Date) { self.id = id; self.name = name; self.date = date }
    }

    public var state = State.off
    public var message = "Sync is off."
    public var question: Question?
    public var folder = ""
    public var lastSync: Date?
    /// The other Macs that use the folder.
    public var macs: [Mac] = []
    /// Photos with edits in the folder that aren't on this Mac: their edits wait.
    public var photosWaiting = 0
    public var waitingNames: [String] = []
    /// Photos still to be read here before their edits can go in the folder.
    public var photosToRead = 0
    public var filesArriving = 0
    public var conflicts = 0
    /// Photos that look alike but aren't the same file, or are there twice: left alone.
    public var uncertain: [String] = []
    public var problems: [String] = []
    /// How many files the last sync wrote in the folder, and here.
    public var sent = 0, received = 0

    public init() {}
}

/// One thing two Macs changed without knowing of each other's change. Both are kept.
public struct FolderSyncConflict: Codable, Equatable, Identifiable, Sendable {
    public struct Choice: Codable, Equatable, Sendable, Identifiable {
        /// The Mac it's from (its id in the folder).
        public var id: String
        public var mac: String
        public var date: Date
        public var value: String
        /// The one the photo has now.
        public var shown: Bool
    }
    public var id: String
    /// The photo's file name, or the collection or keyword.
    public var item: String
    /// Where it is on this Mac (nil: not here, or not a photo).
    public var path: String?
    public var what: String
    public var choices: [Choice]
    /// The other look is also a snapshot of the photo.
    public var hasSnapshot: Bool
}

/// An earlier version of a file sync replaced.
public struct FolderSyncEarlier: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var path: String
    public var date: Date
    public var name: String { URL(fileURLWithPath: path).lastPathComponent }
}

public enum FolderSyncError: Error, LocalizedError, Equatable {
    case notAFolder(String), notWritable(String), insidePhoton, off, busy, notFound(String), changed(String), damaged(String)
    public var errorDescription: String? {
        switch self {
        case .notAFolder(let p): "“\(p)” isn't a folder, or it isn't connected."
        case .notWritable(let p): "Photon can't write in “\(p)”. Choose a folder you can change."
        case .insidePhoton: "That folder is Photon's own library. Choose one that your other Mac can reach too."
        case .off: "Sync is off. Choose a folder to turn it on."
        case .busy: "Another Photon program is syncing this library. Try again in a moment."
        case .notFound(let s): "There's no “\(s)”."
        case .changed(let s): "“\(s)” changed meanwhile, so it was left alone."
        case .damaged(let s): "Photon's own sync notes (“\(s)”) couldn't be read. Nothing was changed."
        }
    }
}

/// What the app does so a photo it has open isn't changed under it: `take` runs `change` when nothing here is
/// waiting to be saved for `photo`, and shows what it wrote. false: not now, sync tries again next time.
public protocol FolderSyncHost: Sendable {
    func take(_ photo: URL, _ change: () throws -> Void) throws -> Bool
}

/// What a sync needs from around it; tests put in their own.
public struct FolderSyncEnvironment: Sendable {
    /// Photon's library folder (`collections.json`); sync's own notes go in `sync` inside it.
    public var library: URL
    /// Folders to look through besides those the library knows.
    public var folders: [URL] = []
    public var macName: String
    /// Different on another Mac, so a library copied to one gets an id of its own there.
    public var hardware: String
    public var now: @Sendable () -> Date = { Date() }
    public var isPlaceholder: @Sendable (URL) -> Bool = SyncFolder.isDataless
    /// Asks the cloud service for a file that isn't down yet.
    public var download: @Sendable (URL) -> Void = { try? FileManager.default.startDownloadingUbiquitousItem(at: $0) }
    /// Seconds to spend reading photos in one sync; the rest are read in the next.
    public var readingTime: Double = 20
    public var host: FolderSyncHost?
    public var progress: (@Sendable (String) -> Void)?
    /// Tests stop a sync between any two writes here.
    var step: (@Sendable (String) throws -> Void)?

    public init(library: URL = LibraryOrderStore.defaultFolder, folders: [URL] = [], macName: String = FolderSyncEnvironment.thisMacName, hardware: String = FolderSyncEnvironment.thisHardware) {
        self.library = library; self.folders = folders; self.macName = macName; self.hardware = hardware
    }

    /// The computer's name, as in System Settings. Not the network's name for it, which changes from one to the next.
    public static let thisMacName: String = {
        let n = (SCDynamicStoreCopyComputerName(nil, nil) as String? ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return n.isEmpty ? "Mac" : n
    }()

    /// A fingerprint of the Mac's own id; the id itself is never kept or sent.
    public static let thisHardware: String = {
        var u: uuid_t = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
        var t = timespec(tv_sec: 1, tv_nsec: 0)
        guard gethostuuid(&u, &t) == 0 else { return "unknown" }
        return String(SyncFolder.sha(Data(("photon-sync " + UUID(uuid: u).uuidString).utf8)).prefix(16))
    }()
}

public struct FolderSyncRequest: Sendable {
    public enum Resets: Sendable { case bringBack, accept }
    /// The folder was emptied on purpose: put this Mac's edits in it again.
    public var refill = false
    /// What to do about many edits gone at once.
    public var resets: Resets?
    public init(refill: Bool = false, resets: Resets? = nil) { self.refill = refill; self.resets = resets }
}

public final class FolderSync: @unchecked Sendable {
    public let environment: FolderSyncEnvironment
    public init(_ environment: FolderSyncEnvironment = FolderSyncEnvironment()) { self.environment = environment }

    var home: URL { environment.library.appendingPathComponent("sync", isDirectory: true) }
    var stateFolder: URL { home.appendingPathComponent("state", isDirectory: true) }
    var earlierFolder: URL { home.appendingPathComponent("earlier", isDirectory: true) }

    // MARK: Notes

    func load<T: Decodable>(_ type: T.Type, _ name: String) -> T? {
        (try? Data(contentsOf: home.appendingPathComponent(name))).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }
    func save<T: Encodable>(_ v: T, _ name: String) throws {
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        try FileHygiene.write(try enc.encode(v), to: home.appendingPathComponent(name))
    }

    public var settings: FolderSyncSettings { load(FolderSyncSettings.self, "settings.json") ?? FolderSyncSettings() }

    /// This Mac's id in the folder, and the last number it gave a change.
    struct Device: Codable, Equatable {
        var id: String, hardware: String
        var n: Int64 = 0
        /// Whether it has written into the chosen folder: from then on an empty one is a question, not a start.
        var published = false
    }

    func device() -> Device {
        if let d = load(Device.self, "device.json"), d.hardware == environment.hardware, SyncRegister.isMac(d.id) { return d }
        return Device(id: SyncValue.hex((0..<8).map { _ in UInt8.random(in: 0...255) }), hardware: environment.hardware)
    }

    // MARK: Setting up

    /// Turns sync on with `folder`. What's in it already is joined, never replaced.
    public func setUp(folder: URL) throws {
        var f = folder.standardizedFileURL
        // the "Photon Sync" folder itself picked: the one it's in
        if f.lastPathComponent == SyncFolder.name, SyncFolder.isFolder(f.appendingPathComponent("macs")) { f = f.deletingLastPathComponent() }
        guard SyncFolder(root: f).isThere else { throw FolderSyncError.notAFolder(f.lastPathComponent) }
        let own = environment.library.resolvingSymlinksInPath().path, p = f.resolvingSymlinksInPath().path
        guard p != own, !p.hasPrefix(own + "/") else { throw FolderSyncError.insidePhoton }
        guard access(f.path, W_OK) == 0 else { throw FolderSyncError.notWritable(f.lastPathComponent) }
        let done: Void? = try SyncLock.hold(home) {
            var s = settings, d = device()
            d.published = false
            s.on = true; s.paused = false; s.folder = f.path
            try save(d, "device.json")
            try save(s, "settings.json")
            var st = FolderSyncStatus()
            st.state = .waiting; st.message = "Ready to sync."; st.folder = f.path
            try save(st, "status.json")
        }
        if done == nil { throw FolderSyncError.busy }
    }

    private func change(_ body: (inout FolderSyncSettings) -> Void) throws {
        let done: Void? = try SyncLock.hold(home) { var s = settings; body(&s); try save(s, "settings.json") }
        if done == nil { throw FolderSyncError.busy }
    }

    public func setPaused(_ p: Bool) throws {
        guard settings.on else { throw FolderSyncError.off }
        try change { $0.paused = p }
    }
    /// Turns sync off. Every file here and in the folder stays as it is.
    public func stop() throws { try change { $0.on = false; $0.paused = false } }
    public func setPeople(_ on: Bool) throws { try change { $0.people = on } }

    /// How things stand, without syncing.
    public func status() -> FolderSyncStatus {
        let s = settings
        guard s.on else { return FolderSyncStatus() }
        var st = load(FolderSyncStatus.self, "status.json") ?? FolderSyncStatus()
        st.folder = s.folder
        if s.paused { st.state = .paused; st.message = "Paused. Nothing goes in or out until you resume."; return st }
        if !SyncFolder(root: URL(fileURLWithPath: s.folder)).isThere { st.state = .waiting; st.message = Self.missing(s.folder) }
        return st
    }

    static func missing(_ folder: String) -> String {
        "Waiting for “\(URL(fileURLWithPath: folder).lastPathComponent)”: it isn't there now (its drive may be disconnected). Nothing here was changed."
    }

    // MARK: The app and the command line

    /// Held for as long as the app is open and looks after the syncing. It has edits in memory that a sync by
    /// another program couldn't see, so photon-cli and photon-mcp ask it instead of syncing beside it.
    public final class AppClaim: @unchecked Sendable {
        private let fd: Int32
        init?(_ u: URL) {
            fd = open(u.path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
            guard fd >= 0 else { return nil }
            if flock(fd, LOCK_EX | LOCK_NB) != 0 { close(fd); return nil }
        }
        deinit { close(fd) }
    }
    public func claimForApp() -> AppClaim? {
        try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        return AppClaim(home.appendingPathComponent("app"))
    }
    public var appIsOpen: Bool {
        let u = home.appendingPathComponent("app")
        return FileManager.default.fileExists(atPath: u.path) && AppClaim(u) == nil
    }

    private var asked: URL { home.appendingPathComponent("ask") }
    /// Asks the open app to sync, and waits for it.
    public func askApp(wait: Double = 60) throws -> FolderSyncStatus {
        let before = SafeFiles.stamp(home.appendingPathComponent("status.json"))
        try FileHygiene.write(Data(), to: asked)
        let end = Date().addingTimeInterval(wait)
        while Date() < end {
            usleep(100_000)
            if !FileManager.default.fileExists(atPath: asked.path), SafeFiles.stamp(home.appendingPathComponent("status.json")) != before { return status() }
        }
        try? FileManager.default.removeItem(at: asked)
        throw FolderSyncError.busy
    }
    /// Whether somebody asked since the last time this was called.
    public func takeAsk() -> Bool { FileManager.default.fileExists(atPath: asked.path) && (try? FileManager.default.removeItem(at: asked)) != nil }

    // MARK: Earlier versions

    private struct Kept: Codable { var path: String, at: Double, data: Data }
    static let keepFor: Double = 90 * 86400

    /// Copies a file sync is about to replace or remove.
    func keepEarlier(_ file: URL, _ data: Data) throws {
        let now = environment.now()
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
        let day = earlierFolder.appendingPathComponent(f.string(from: now), isDirectory: true)
        try FileManager.default.createDirectory(at: day, withIntermediateDirectories: true)
        let enc = JSONEncoder()
        try FileHygiene.write(try enc.encode(Kept(path: file.path, at: now.timeIntervalSince1970, data: data)), to: day.appendingPathComponent(UUID().uuidString + ".json"))
    }

    /// Earlier versions, the newest first.
    public func earlier() -> [FolderSyncEarlier] {
        let fm = FileManager.default
        var out: [FolderSyncEarlier] = []
        for d in (try? fm.contentsOfDirectory(atPath: earlierFolder.path)) ?? [] {
            for n in (try? fm.contentsOfDirectory(atPath: earlierFolder.appendingPathComponent(d).path)) ?? [] where n.hasSuffix(".json") && !n.hasPrefix(".") {
                guard let k = load(Kept.self, "earlier/\(d)/\(n)") else { continue }
                out.append(FolderSyncEarlier(id: "\(d)/\(n.dropLast(5))", path: k.path, date: Date(timeIntervalSince1970: k.at)))
            }
        }
        return out.sorted { ($0.date, $0.id) > ($1.date, $1.id) }
    }

    /// Puts an earlier version back; the one there now is kept too, and the change syncs like any other edit.
    @discardableResult
    public func restore(_ id: String) throws -> URL {
        guard !id.contains(".."), let k = load(Kept.self, "earlier/\(id).json") else { throw FolderSyncError.notFound(id) }
        let u = URL(fileURLWithPath: k.path)
        let mine = [environment.library.appendingPathComponent("collections.json").path, environment.library.appendingPathComponent("keywords.json").path]
        guard u.lastPathComponent.hasSuffix(Sidecar.suffix) || u.lastPathComponent.hasSuffix(Sidecar.legacySuffix) || mine.contains(u.path) else { throw FolderSyncError.notFound(id) }
        try FileLock.hold(u) {
            if let now = try? Data(contentsOf: u) { if now == k.data { return }; try keepEarlier(u, now) }
            else if FileManager.default.fileExists(atPath: u.path) { throw FolderSyncError.changed(u.lastPathComponent) }
            try FileHygiene.write(k.data, to: u)
        }
        return u
    }

    func pruneEarlier() {
        let fm = FileManager.default
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
        for d in (try? fm.contentsOfDirectory(atPath: earlierFolder.path)) ?? [] {
            if let day = f.date(from: d), environment.now().timeIntervalSince(day) > Self.keepFor { try? fm.removeItem(at: earlierFolder.appendingPathComponent(d)) }
        }
    }
}

extension FolderSync {
    /// The folders inside the chosen one where another Mac's files appear. None on a network drive: it doesn't say
    /// when something changes, and one that stopped answering would hold up whoever opens it. Not for the main thread.
    public static func partsToWatch(_ folder: String) -> [URL] {
        guard !folder.isEmpty else { return [] }
        let f = SyncFolder(root: URL(fileURLWithPath: folder, isDirectory: true))
        var fs = statfs()
        guard f.isThere, statfs(f.root.path, &fs) == 0, fs.f_flags & UInt32(MNT_LOCAL) != 0 else { return [] }
        return [f.root] + (SyncFolder.isFolder(f.macs) ? [f.macs] : []) + f.macIDs().map(f.mac)
    }
}
