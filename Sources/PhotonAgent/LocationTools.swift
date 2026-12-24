import Foundation
import PhotonCore

/// Where photos were taken, as in Lightroom's Map module: read, set, remove and copy a location,
/// the photos in an area, tagging from a GPX tracklog, and the saved locations. All of it stays on
/// this Mac: nothing here looks up an address or a map.
///
///     photon-cli location set a.jpg b.arw --at "48.8584, 2.2945"
///     photon-cli location near ~/shoot --at "Eiffel Tower" --radius 500
///     photon-cli tag-from-track walk.gpx ~/shoot --offset 2
///     photon-cli saved-locations add --name "Eiffel Tower" --at "48.8584, 2.2945" --radius 300 --private
enum LocationTools {
    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON {
        var o = extra
        o["type"] = type
        o["description"] = .string(description)
        return .object(o)
    }

    private static let photos = prop(["array", "string"], "Photos or folders (paths, or virtual copy ids like photo.ARW.copy-1).", ["items": ["type": "string"]])
    private static let actions = ["get", "set", "remove", "reset", "copy", "near"]
    private static let placeActions = ["list", "add", "edit", "remove"]

    static let all: [Tool] = [
        Tool(name: "photon_location", command: "location",
             summary: "Where photos were taken (GPS), as in Lightroom's Map module. get: the location and where it's from (photon: set here; xmp: the .xmp next to a RAW; photo: the file's EXIF). set: puts photos at `at`. remove: takes the location off. reset: back to the photo's own. copy: `from`'s location to the photos. near: the photos within `radius` of `at`. Saved in the .photon.json sidecar (and a RAW's .xmp when there is one); the photo itself is never changed. Exports carry the location unless it's stripped or in a private saved location. Nothing is sent anywhere: no addresses are looked up.",
             properties: [
                "action": prop("string", actions.joined(separator: ", ") + ".", ["enum": .array(actions.map { .string($0) })]),
                "photos": photos,
                "at": prop("string", "Coordinates (\"48.8584, 2.2945\", or 48°51'30\" N 2°17'40\" E), or a saved location's name."),
                "altitude": prop("number", "set: metres above sea level."),
                "direction": prop("number", "set: the way the camera faced, 0–360 degrees from true north."),
                "from": prop("string", "copy: the photo to copy the location from."),
                "radius": prop("number", "near: metres around `at` (default: the saved location's own, else 100)."),
             ], required: ["action", "photos"], positionals: ["action", "photos"], aliases: ["photo": "photos", "folder": "photos"], run: location),
        Tool(name: "photon_tag_from_track", command: "tag-from-track",
             summary: "Puts photos on the map from a GPX tracklog, as Lightroom's Auto-Tag Selected Photos does: each gets the place the track was at when it was taken, worked out between two points when it's between them. A photo's time is read in the time zone its EXIF names, else in this Mac's; `offset` is Lightroom's Set Time Zone Offset.",
             properties: [
                "track": prop("string", "The .gpx file."),
                "photos": photos,
                "offset": prop("number", "Hours the track's times are moved by (-24…24), for a camera whose clock was on another time zone."),
                "track_name": prop("string", "Only this track of the file (its name, or 1 for the first; default: all of them)."),
                "tolerance": prop("number", "Minutes a photo may be from the nearest point (default 5)."),
                "keep": prop("boolean", "Leave photos that have a location as they are."),
                "dry_run": prop("boolean", "Only say where they would go."),
             ], required: ["track", "photos"], positionals: ["track", "photos"], aliases: ["photo": "photos", "folder": "photos", "gpx": "track", "dry": "dry_run"], run: tag),
        Tool(name: "photon_saved_locations", command: "saved-locations",
             summary: "Lightroom's Saved Locations: named places with a radius. list; add; edit (`name` with `new_name`, `at`, `radius` or `private`); remove. Files exported from photos taken inside a private one leave the location out.",
             properties: [
                "action": prop("string", placeActions.joined(separator: ", ") + " (default list).", ["enum": .array(placeActions.map { .string($0) })]),
                "name": prop("string", "The saved location."),
                "new_name": prop("string", "edit: its new name."),
                "at": prop("string", "Its middle: coordinates like \"48.8584, 2.2945\"."),
                "radius": prop("number", "Metres, 10–100000 (default 100)."),
                "private": prop("boolean", "Exports leave the location out."),
             ], required: [], positionals: ["action", "name"], aliases: [:], run: saved),
    ]

    // MARK: Photos

    /// The photos named, and those in the folders named (virtual copies too).
    private static func refs(_ a: Arguments) throws -> [PhotoRef] {
        var out: [PhotoRef] = [], seen = Set<URL>()
        for p in try a.strings("photos") {
            let u = Operations.path(p)
            var dir: ObjCBool = false
            if FileManager.default.fileExists(atPath: u.path, isDirectory: &dir), dir.boolValue {
                for i in try PhotoScanner.scan(u, virtualCopies: true) where seen.insert(i.id).inserted { out.append(PhotoRef(item: i, requested: i.id)) }
            } else {
                let r = try PhotoRef.resolve(p)
                if seen.insert(r.id).inserted { out.append(r) }
            }
        }
        guard !out.isEmpty else { throw AgentError.badArgument("Name at least one photo.") }
        return out
    }

    private static func shown(_ r: PhotoRef) -> (location: GPSLocation, source: PhotoLocation.Source)? {
        PhotoLocation.shown(r.item, own: Sidecar.metadata(for: r.id)?.location)
    }

    static func json(_ l: GPSLocation) -> [String: JSON] {
        var o: [String: JSON] = ["latitude": .number(l.latitude), "longitude": .number(l.longitude), "text": .string(l.text)]
        if let a = l.altitude { o["altitude"] = .number(a) }
        if let d = l.direction { o["direction"] = .number(d) }
        return o
    }

    private static func row(_ r: PhotoRef, _ l: (location: GPSLocation, source: PhotoLocation.Source)?) -> [String: JSON] {
        var o: [String: JSON] = ["photo": .string(r.id.path), "location": l.map { .object(json($0.location)) } ?? .null]
        if let l { o["from"] = .string(l.source.rawValue) }
        if let n = r.note { o["note"] = .string(n) }
        return o
    }

    private static func place(_ s: String) throws -> (GPSLocation, saved: SavedLocation?) {
        if let l = SavedLocationStore().load().named(s) { return (l.center, l) }
        guard let l = GPSLocation(text: s) else { throw AgentError.badArgument("“\(s)” isn't coordinates (\"48.8584, 2.2945\") or a saved location's name.") }
        return (l, nil)
    }

    enum Change { case to(LocationOverride), reset }

    /// Saves a photo's location beside its other marks, and in the `.xmp` next to a RAW when there is one.
    private static func save(_ c: Change, _ r: PhotoRef) throws -> [String: JSON] {
        try FileLock.hold(Sidecar.url(for: r.id)) {
            var (m, source) = RatingTools.current(r)
            var o: [String: JSON] = [:]
            var forXMP = m
            switch c {
            case .to(let v): m.location = v; forXMP = m
            case .reset: m.location = nil; forXMP.location = LocationOverride(PhotoLocation.inPhoto(r.item))
            }
            var behind: LibraryMetadata?
            if !r.item.isVirtualCopy {
                if (try? LibraryMetadataXMP.write(forXMP, toSidecarOf: r.master)) == true, let x = LibraryMetadataXMP.sidecar(for: r.master) { o["xmp"] = .string(x.path) }
                behind = source == nil ? nil : LibraryMetadataXMP.read(r.master, companion: r.item.companion)
            }
            try Sidecar.saveMetadata(m.isEmpty && (behind?.isEmpty ?? true) ? nil : m, for: r.id)
            return row(r, shown(r)).merging(o) { $1 }
        }
    }

    static func location(_ a: Arguments) throws -> ToolOutput {
        let action = try a.string("action").lowercased(), list = try refs(a)
        func number(_ k: String, _ range: ClosedRange<Double>) throws -> Double? {
            guard let v = try a.optDouble(k) else { return nil }
            guard range.contains(v) else { throw AgentError.badArgument("\(k) is \(range.lowerBound.formatted(.number.grouping(.never)))…\(range.upperBound.formatted(.number.grouping(.never))).") }
            return v
        }
        func all(_ c: (PhotoRef) throws -> Change) throws -> ToolOutput {
            let rows = try list.map { r in try save(c(r), r) }
            return ToolOutput(["count": .number(Double(rows.count)), "photos": .array(rows.map { .object($0) })])
        }
        switch action {
        case "get":
            let rows = list.map { row($0, shown($0)) }
            return ToolOutput(["count": .number(Double(rows.count)), "tagged": .number(Double(rows.filter { $0["from"] != nil }.count)), "photos": .array(rows.map { .object($0) })])
        case "set":
            guard let at = try a.optString("at") else { throw AgentError.badArgument("Give the place as “at”: coordinates or a saved location's name.") }
            let p = try place(at).0, alt = try number("altitude", -12_000...100_000), dir = try number("direction", 0...360)
            return try all { r in
                // (as a photo dropped on the map: an altitude and direction it had stay)
                let old = shown(r)?.location
                return .to(LocationOverride(GPSLocation(latitude: p.latitude, longitude: p.longitude, altitude: alt ?? p.altitude ?? old?.altitude, direction: dir ?? p.direction ?? old?.direction)))
            }
        case "remove": return try all { _ in .to(.removed) }
        case "reset": return try all { _ in .reset }
        case "copy":
            guard let from = try a.optString("from") else { throw AgentError.badArgument("Give the photo to copy from as “from”.") }
            guard let l = shown(try PhotoRef.resolve(from))?.location else { throw AgentError.badArgument("\((from as NSString).lastPathComponent) has no location.") }
            return try all { _ in .to(.set(l)) }
        case "near":
            guard let at = try a.optString("at") else { throw AgentError.badArgument("Give the place as “at”: coordinates or a saved location's name.") }
            let (p, saved) = try place(at), radius = try number("radius", 0...21_000_000) ?? saved?.radius ?? 100
            let rows = list.compactMap { r in shown(r).map { (r, $0, $0.location.distance(to: p)) } }.filter { $0.2 <= radius }.sorted { $0.2 < $1.2 }
            return ToolOutput(["at": .object(json(p)), "radius": .number(radius), "count": .number(Double(rows.count)), "total": .number(Double(list.count)),
                               "photos": .array(rows.map { r in .object(row(r.0, r.1).merging(["distance": .number((r.2 * 10).rounded() / 10)]) { $1 }) })])
        default: throw AgentError.badArgument("The action is \(actions.joined(separator: ", ")), not “\(action)”.")
        }
    }

    // MARK: Tracklog

    static func tag(_ a: Arguments) throws -> ToolOutput {
        let t: Tracklog
        do { t = try Tracklog(contentsOf: Operations.path(try a.string("track"))) } catch let e as Tracklog.Failure { throw AgentError.badArgument(e.localizedDescription) }
        let list = try refs(a), offset = try a.optDouble("offset") ?? 0, minutes = try a.optDouble("tolerance") ?? 5
        guard Tracklog.offsets.contains(offset) else { throw AgentError.badArgument("offset is -24…24 hours.") }
        guard (0...1440).contains(minutes) else { throw AgentError.badArgument("tolerance is 0…1440 minutes.") }
        var track: Int?
        if let n = try a.optString("track_name") {
            track = t.tracks.firstIndex { $0.name.caseInsensitiveCompare(n) == .orderedSame } ?? Int(n).flatMap { t.tracks.indices.contains($0 - 1) ? $0 - 1 : nil }
            guard track != nil else { throw AgentError.notFound("“\(t.name)” has no track “\(n)”. It has: \(t.tracks.map(\.name).joined(separator: ", ")).") }
        }
        let keep = try a.bool("keep"), dry = try a.bool("dry_run")
        var tagged: [JSON] = [], not: [JSON] = []
        for r in list {
            func leave(_ why: String) { not.append(["photo": .string(r.id.path), "why": .string(why)]) }
            if keep, shown(r) != nil { leave("has a location"); continue }
            guard let time = PhotoLocation.captureTime(r.master) else { leave("no capture time"); continue }
            guard let l = t.location(for: time, track: track, offset: offset, tolerance: minutes * 60) else { leave("the track wasn't running at \(time.ISO8601Format())"); continue }
            tagged.append(.object(dry ? ["photo": .string(r.id.path), "location": .object(json(l))] : try save(.to(.set(l)), r)))
        }
        var o: [String: JSON] = ["tagged": .number(Double(tagged.count)), "photos": .array(tagged), "notTagged": .array(not),
                                 "tracks": .array(t.tracks.map { x in
                                     var o: [String: JSON] = ["name": .string(x.name), "points": .number(Double(x.points))]
                                     if let r = x.range { o["start"] = .string(r.lowerBound.ISO8601Format()); o["end"] = .string(r.upperBound.ISO8601Format()) }
                                     return .object(o)
                                 })]
        if dry { o["dryRun"] = true }
        return ToolOutput(.object(o))
    }

    // MARK: Saved Locations

    private static func json(_ s: SavedLocation) -> JSON {
        ["name": .string(s.name), "latitude": .number(s.latitude), "longitude": .number(s.longitude), "radius": .number(s.radius), "private": .bool(s.isPrivate)]
    }

    static func saved(_ a: Arguments) throws -> ToolOutput {
        let action = try a.optString("action")?.lowercased() ?? "list", store = SavedLocationStore()
        if action == "list" { return ToolOutput(["locations": .array(store.load().sorted.map(json))]) }
        guard placeActions.contains(action) else { throw AgentError.badArgument("The action is \(placeActions.joined(separator: ", ")), not “\(action)”.") }
        let name = try a.string("name").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw AgentError.badArgument("Give the saved location's name.") }
        let at = try a.optString("at").map { s -> GPSLocation in
            guard let l = GPSLocation(text: s) else { throw AgentError.badArgument("“\(s)” isn't coordinates (\"48.8584, 2.2945\").") }
            return l
        }
        let radius = try a.optDouble("radius"), hidden = a.has("private") ? try a.bool("private") : nil
        if let radius, !SavedLocation.radiusRange.contains(radius) { throw AgentError.badArgument("radius is 10…100000 metres.") }
        return try store.update { list in
            func index() throws -> Int {
                guard let l = list.named(name), let i = list.locations.firstIndex(where: { $0.id == l.id }) else { throw AgentError.notFound("There's no saved location “\(name)” (saved-locations list shows them).") }
                return i
            }
            switch action {
            case "add":
                guard let at else { throw AgentError.badArgument("Give its middle as “at”: coordinates like \"48.8584, 2.2945\".") }
                guard list.named(name) == nil else { throw AgentError.badArgument("There's already a saved location “\(name)”; use edit.") }
                let l = SavedLocation(name: name, center: at, radius: radius ?? 100, isPrivate: hidden ?? false)
                list.locations.append(l)
                return ToolOutput(["added": json(l)])
            case "edit":
                let i = try index()
                var l = list.locations[i]
                if let at { l.latitude = at.latitude; l.longitude = at.longitude }
                if let radius { l.radius = radius }
                if let hidden { l.isPrivate = hidden }
                if let n = try a.optString("new_name")?.trimmingCharacters(in: .whitespacesAndNewlines), !n.isEmpty {
                    if let other = list.named(n), other.id != l.id { throw AgentError.badArgument("There's already a saved location “\(n)”.") }
                    l.name = n
                }
                list.locations[i] = l
                return ToolOutput(["edited": json(l)])
            default:
                let l = list.locations.remove(at: try index())
                return ToolOutput(["removed": json(l)])
            }
        }
    }
}
