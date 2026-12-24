import Foundation

/// One of Lightroom's Saved Locations: a named circle on the map.
public struct SavedLocation: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var latitude: Double
    public var longitude: Double
    /// Metres.
    public var radius: Double
    /// Photos inside it are exported without their location.
    public var isPrivate: Bool

    public static let radiusRange = 10.0...100_000.0

    public init(id: String = UUID().uuidString, name: String, center: GPSLocation, radius: Double = 100, isPrivate: Bool = false) {
        self.id = id; self.name = name; self.latitude = center.latitude; self.longitude = center.longitude
        self.radius = Self.clamp(radius); self.isPrivate = isPrivate
    }

    public static func clamp(_ r: Double) -> Double { r.isFinite ? min(max(r, radiusRange.lowerBound), radiusRange.upperBound) : 100 }

    public var center: GPSLocation { GPSLocation(latitude: latitude, longitude: longitude)! }

    public func contains(_ l: GPSLocation) -> Bool { GPSLocation.distance(latitude, longitude, l.latitude, l.longitude) <= radius }

    private enum CodingKeys: String, CodingKey { case id, name, latitude, longitude, radius, isPrivate = "private" }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let l = try GPSLocation(from: decoder)
        self.init(id: (try? c.decodeIfPresent(String.self, forKey: .id)) ?? UUID().uuidString, name: try c.decode(String.self, forKey: .name),
                  center: l, radius: try c.decode(Double.self, forKey: .radius), isPrivate: try c.decodeIfPresent(Bool.self, forKey: .isPrivate) ?? false)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id); try c.encode(name, forKey: .name)
        try c.encode(latitude, forKey: .latitude); try c.encode(longitude, forKey: .longitude)
        try c.encode(radius, forKey: .radius); try c.encode(isPrivate, forKey: .isPrivate)
    }
}

public struct SavedLocationList: Codable, Equatable, Sendable {
    public static let currentVersion = 1
    public var version = SavedLocationList.currentVersion
    public var locations: [SavedLocation] = []

    public init(_ locations: [SavedLocation] = []) { self.locations = locations }

    /// By name, as the panel shows them.
    public var sorted: [SavedLocation] { locations.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending } }

    public func named(_ name: String) -> SavedLocation? { locations.first { $0.id == name } ?? locations.first { $0.name.caseInsensitiveCompare(name) == .orderedSame } }

    /// `name`, or `name 2`, `name 3`… when it's taken.
    public func free(_ name: String, besides id: String? = nil) -> String {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines), base = n.isEmpty ? "Untitled" : n
        func taken(_ s: String) -> Bool { locations.contains { $0.id != id && $0.name.caseInsensitiveCompare(s) == .orderedSame } }
        var out = base, k = 2
        while taken(out) { out = "\(base) \(k)"; k += 1 }
        return out
    }

    private enum CodingKeys: String, CodingKey { case version, locations }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        locations = try c.decode(LossyArray<SavedLocation>.self, forKey: .locations).values
    }
}

/// Where they're kept: `saved-locations.json` in Photon's library folder, shared by the app,
/// photon-cli and photon-mcp.
public struct SavedLocationStore: Sendable {
    public let folder: URL
    public init(folder: URL = LibraryOrderStore.defaultFolder) { self.folder = folder }
    public var file: URL { folder.appending(path: "saved-locations.json", directoryHint: .notDirectory) }

    public func load() -> SavedLocationList { read()?.list ?? SavedLocationList() }

    /// The list, and whether all of it could be read; nil when the file can't be.
    private func read() -> (list: SavedLocationList, whole: Bool)? {
        guard FileManager.default.fileExists(atPath: file.path) else { return (SavedLocationList(), true) }
        guard let d = try? Data(contentsOf: file), let r = try? LibraryFile.decode(SavedLocationList.self, d) else { return nil }
        return (r.value, r.whole && r.value.version <= SavedLocationList.currentVersion)
    }

    /// Reads, changes and saves (only when it changed); another program doing the same waits its turn.
    @discardableResult
    public func update<T>(_ body: (inout SavedLocationList) throws -> T) throws -> T {
        try FileLock.hold(file) {
            var list = load()
            let before = list
            let r = try body(&list)
            if list != before {
                list.version = SavedLocationList.currentVersion
                let enc = JSONEncoder()
                enc.outputFormatting = [.prettyPrinted, .sortedKeys]
                try LibraryFile.write(try enc.encode(list), to: file, replacing: SavedLocationList.self) { $0.version <= SavedLocationList.currentVersion }
            }
            return r
        }
    }

    /// Which locations an export leaves out.
    public struct Privacy: Sendable {
        var places: [SavedLocation]
        /// The list is there but couldn't all be read, so a private place may be missing from it:
        /// no location is exported rather than one that should have stayed private.
        public var unreadable = false

        public func hides(_ l: GPSLocation) -> Bool { unreadable || places.contains { $0.contains(l) } }
    }

    public func privacy() -> Privacy {
        guard let r = read(), r.whole else { return Privacy(places: [], unreadable: true) }
        return Privacy(places: r.list.locations.filter(\.isPrivate))
    }
}
