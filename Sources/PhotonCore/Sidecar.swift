import Foundation

public enum SidecarError: Error, LocalizedError {
    case cannotWrite(URL)
    case unreadable(URL, backup: URL)
    /// A sidecar that exists but can't be read, so its library metadata couldn't be added safely.
    case damaged(URL)
    public var errorDescription: String? {
        switch self {
        case .damaged(let u): "The saved edits for \(u.lastPathComponent) couldn't be read, so its rating, flag and label weren't saved."
        case .cannotWrite(let u): "Can't save edits in “\(u.deletingLastPathComponent().lastPathComponent)” (the folder is read-only or the drive was unplugged)."
        case .unreadable(let u, let b): "The saved edits for \(u.lastPathComponent) couldn't be read. The file was kept as “\(b.lastPathComponent)” and the photo starts unedited."
        }
    }
}

/// Edits live next to each photo as `<filename>.photon.json` (like Lightroom's .xmp), with the
/// photo's snapshots in a `snapshots` array beside the settings and its rating, flag and colour
/// label in a `metadata` object (never part of the settings). A virtual copy's edits live in
/// `<filename>.copy-N.photon.json`. Sidecars from before the rename (`.infocus.json`) are still
/// read, and replaced on the next save.
public enum Sidecar {
    public static let suffix = ".photon.json"
    public static let legacySuffix = ".infocus.json"

    public static func url(for photo: URL) -> URL {
        photo.deletingLastPathComponent().appendingPathComponent(photo.lastPathComponent + suffix)
    }

    static func legacyURL(for photo: URL) -> URL {
        photo.deletingLastPathComponent().appendingPathComponent(photo.lastPathComponent + legacySuffix)
    }

    /// Whether a new photo can't be called `photo`: the file is there, or something a photo of that
    /// name left behind when it was deleted or moved in the Finder is (its edits, a virtual copy's,
    /// Remove fills, a `.xmp`), which the new photo would pick up as its own.
    public static func isNameTaken(_ photo: URL) -> Bool {
        let fm = FileManager.default
        return fm.fileExists(atPath: photo.path) || fm.fileExists(atPath: url(for: photo).path) || fm.fileExists(atPath: legacyURL(for: photo).path)
            || fm.fileExists(atPath: FillStore.folder(for: photo).path) || LibraryMetadataXMP.sidecar(for: photo) != nil
            || !VirtualCopy.indices(of: photo).isEmpty
    }

    /// Held while a sidecar is read, changed and written back: Photo Merge and Enhance save stacks
    /// in the background while the window saves edits to the same files.
    static let lock = NSRecursiveLock()

    /// nil when the photo has no sidecar. Throws (after moving the file aside to `.bak`, so it
    /// is never overwritten) when a sidecar exists but can't be read.
    public static func load(for photo: URL) throws -> EditSettings? {
        var u = url(for: photo)
        if !FileManager.default.fileExists(atPath: u.path) { u = legacyURL(for: photo) }
        guard let data = try? Data(contentsOf: u) else { return nil }
        do {
            return try JSONDecoder().decode(EditSettings.self, from: data)
        } catch {
            var bak = u.appendingPathExtension("bak")
            var n = 2
            while FileManager.default.fileExists(atPath: bak.path) { bak = u.appendingPathExtension("bak\(n)"); n += 1 }
            try? FileManager.default.moveItem(at: u, to: bak)
            FileHygiene.dropAppleDouble(for: u)
            throw SidecarError.unreadable(photo, backup: bak)
        }
    }

    /// Writes the sidecar, or removes it when the settings are back to default (and it holds no
    /// snapshots and isn't a virtual copy's). Snapshots already in the file are kept.
    public static func save(_ s: EditSettings, for photo: URL) throws {
        lock.lock(); defer { lock.unlock() }
        try save(s, snapshots: snapshots(for: photo), for: photo)
    }

    /// Writes the settings and the photo's snapshots (the whole list, replacing what was there).
    /// The library metadata already in the file is kept.
    public static func save(_ s: EditSettings, snapshots: [Snapshot], for photo: URL) throws {
        lock.lock(); defer { lock.unlock() }
        try write(s, snapshots: snapshots, metadata: metadata(for: photo), before: before(for: photo), for: photo)
    }

    /// The photo's rating, flag and label as Photon saved them; nil when it has never set any (or
    /// there's no sidecar, or it can't be read).
    public static func metadata(for photo: URL) -> LibraryMetadata? {
        var u = url(for: photo)
        if !FileManager.default.fileExists(atPath: u.path) { u = legacyURL(for: photo) }
        guard let data = try? Data(contentsOf: u), let doc = try? JSONDecoder().decode(Document.self, from: data) else { return nil }
        return doc.metadata
    }

    /// Saves the photo's library metadata, keeping its settings and snapshots. nil takes the
    /// `metadata` object out (and the sidecar with it when nothing else is left). A sidecar that
    /// exists but can't be read is never overwritten.
    public static func saveMetadata(_ m: LibraryMetadata?, for photo: URL) throws {
        lock.lock(); defer { lock.unlock() }
        var u = url(for: photo)
        if !FileManager.default.fileExists(atPath: u.path) { u = legacyURL(for: photo) }
        // a first rating keeps the develop settings Lightroom left in the photo's XMP
        let seed = FileManager.default.fileExists(atPath: u.path) || VirtualCopy.parse(photo) != nil ? nil : XMPDevelop.settings(for: photo)
        var doc = Document(settings: seed ?? EditSettings(), snapshots: [])
        if let data = try? Data(contentsOf: u) {
            guard let d = try? JSONDecoder().decode(Document.self, from: data) else { throw SidecarError.damaged(photo) }
            doc = d
        }
        guard doc.metadata != m else { return }
        try write(doc.settings, snapshots: doc.snapshots, metadata: m, before: doc.before, for: photo)
    }

    /// The photo's Before state when it's been set (Copy After's Settings to Before, Copy History
    /// Step Settings to Before, Swap); nil for Lightroom's default, the unedited photo.
    public static func before(for photo: URL) -> EditSettings? {
        var u = url(for: photo)
        if !FileManager.default.fileExists(atPath: u.path) { u = legacyURL(for: photo) }
        guard let data = try? Data(contentsOf: u), let doc = try? JSONDecoder().decode(Document.self, from: data) else { return nil }
        return doc.before
    }

    /// Sets (nil: clears) the photo's Before state, keeping its settings, snapshots and metadata.
    /// A sidecar that exists but can't be read is never overwritten.
    public static func saveBefore(_ b: EditSettings?, for photo: URL) throws {
        lock.lock(); defer { lock.unlock() }
        var u = url(for: photo)
        if !FileManager.default.fileExists(atPath: u.path) { u = legacyURL(for: photo) }
        var doc = Document(settings: ((try? loadOrXMP(for: photo)) ?? nil) ?? EditSettings(), snapshots: [])
        if let data = try? Data(contentsOf: u) {
            guard let d = try? JSONDecoder().decode(Document.self, from: data) else { throw SidecarError.damaged(photo) }
            doc = d
        }
        guard doc.before != b else { return }
        try write(doc.settings, snapshots: doc.snapshots, metadata: doc.metadata, before: b, for: photo)
    }

    static func write(_ s: EditSettings, snapshots: [Snapshot], metadata: LibraryMetadata?, before: EditSettings? = nil, for photo: URL) throws {
        let u = url(for: photo)
        let fm = FileManager.default
        let legacy = legacyURL(for: photo)
        if fm.fileExists(atPath: legacy.path) {
            try? fm.removeItem(at: legacy)
            FileHygiene.dropAppleDouble(for: legacy)
        }
        // A virtual copy exists only as its sidecar, so it's kept even with no edits.
        // So is an unedited photo's whose XMP has develop settings: without the sidecar it would
        // take them again, and Reset wouldn't last.
        if s.isDefault && snapshots.isEmpty && metadata == nil && before == nil && VirtualCopy.parse(photo) == nil
            && XMPDevelop.settings(for: photo) == nil {
            if fm.fileExists(atPath: u.path) {
                try? fm.removeItem(at: u)
                FileHygiene.dropAppleDouble(for: u)
            }
            return
        }
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        do { try FileHygiene.write(try enc.encode(Document(settings: s, snapshots: snapshots, metadata: metadata, before: before)), to: u) } catch { throw SidecarError.cannotWrite(u) }
    }

    /// The photo's snapshots, oldest first ([] when there are none or the sidecar can't be read).
    public static func snapshots(for photo: URL) -> [Snapshot] {
        var u = url(for: photo)
        if !FileManager.default.fileExists(atPath: u.path) { u = legacyURL(for: photo) }
        guard let data = try? Data(contentsOf: u), let doc = try? JSONDecoder().decode(Document.self, from: data) else { return [] }
        return doc.snapshots
    }

    /// Remove-fill images (`FillStore` file names) that the saved edits of `photo` use: its
    /// settings, snapshots and Before state, and those of its virtual copies, which share its fill folder.
    /// nil when any of those sidecars can't be read, so nothing is cleaned up by mistake.
    public static func fillsInUse(for photo: URL) -> Set<String>? {
        let master = VirtualCopy.master(of: photo)
        var used = Set<String>()
        func fills(_ e: EditSettings) -> [String] {
            e.layers.flatMap { l -> [String] in if case .retouch(let r) = l.adjustment { return r.fills.map(\.file) }; return [] }
        }
        for v in [master] + VirtualCopy.indices(of: master).map({ VirtualCopy.id(for: master, index: $0) }) {
            var u = url(for: v)
            if !FileManager.default.fileExists(atPath: u.path) { u = legacyURL(for: v) }
            guard FileManager.default.fileExists(atPath: u.path) else { continue }
            guard let data = try? Data(contentsOf: u), let doc = try? JSONDecoder().decode(Document.self, from: data) else { return nil }
            used.formUnion(fills(doc.settings))
            for s in doc.snapshots { used.formUnion(fills(s.settings)) }
            if let b = doc.before { used.formUnion(fills(b)) }
        }
        return used
    }

    /// The sidecar file: the settings' own keys at the top level (as before snapshots existed, so
    /// every reader of `EditSettings` still reads it), plus a `snapshots` array when there are any
    /// and a `metadata` object (rating, flag, label) once Photon has set any.
    struct Document: Codable {
        var settings: EditSettings
        var snapshots: [Snapshot]
        var metadata: LibraryMetadata?
        /// The Before state, once set.
        var before: EditSettings?
        private enum Keys: String, CodingKey { case snapshots, metadata, before }

        init(settings: EditSettings, snapshots: [Snapshot], metadata: LibraryMetadata? = nil, before: EditSettings? = nil) {
            self.settings = settings; self.snapshots = snapshots; self.metadata = metadata; self.before = before
        }

        init(from decoder: Decoder) throws {
            settings = try EditSettings(from: decoder)
            let c = try decoder.container(keyedBy: Keys.self)
            snapshots = (try? c.decodeIfPresent(LossyArray<Snapshot>.self, forKey: .snapshots))?.values ?? []
            metadata = (try? c.decodeIfPresent(LibraryMetadata.self, forKey: .metadata)) ?? nil
            before = (try? c.decodeIfPresent(EditSettings.self, forKey: .before)) ?? nil
        }

        func encode(to encoder: Encoder) throws {
            try settings.encode(to: encoder)
            guard !snapshots.isEmpty || metadata != nil || before != nil else { return }
            var c = encoder.container(keyedBy: Keys.self)
            if !snapshots.isEmpty { try c.encode(snapshots, forKey: .snapshots) }
            try c.encodeIfPresent(metadata, forKey: .metadata)
            try c.encodeIfPresent(before, forKey: .before)
        }
    }
}

/// A named version of a photo's full settings, saved in its sidecar (Lightroom's Snapshots).
public struct Snapshot: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var date: Date
    public var settings: EditSettings

    public init(name: String, settings: EditSettings, date: Date = Date(), id: UUID = UUID()) {
        self.id = id; self.name = name; self.date = date; self.settings = settings
    }

    private enum CodingKeys: String, CodingKey { case id, name, date, settings }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        settings = try c.decode(EditSettings.self, forKey: .settings)
        id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? "Snapshot"
        let iso = (try? c.decodeIfPresent(String.self, forKey: .date)) ?? nil
        date = iso.flatMap { try? Date($0, strategy: .iso8601) } ?? Date(timeIntervalSince1970: 0)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(date.formatted(.iso8601), forKey: .date)
        try c.encode(settings, forKey: .settings)
    }

    /// The default name: the date and time it was taken.
    public static func defaultName(_ date: Date = Date()) -> String {
        date.formatted(date: .abbreviated, time: .standard)
    }
}
