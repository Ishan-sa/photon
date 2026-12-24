import CryptoKit
import Foundation

/// A photo's sidecar taken apart into the things that can be changed on their own, and put together again.
///
/// Keys are `m/…` for the photo and `c<id>/…` for each virtual copy, then:
/// `d/…` develop settings (each Light slider, white balance, each other panel; crop, straightening and
/// masks are one, as they depend on each other), `rating`, `flag`, `label`, `quick`, `stack`, `location`,
/// `title`…, `kw/…` one keyword, `face/…` one face, `snap/…` a snapshot, `kept/…` a snapshot sync made
/// of a look that lost, `before`, and `copy` for a virtual copy being there at all.
enum SyncPhoto {
    static let whiteBalance = ["temperature", "tint", "whiteBalance"]
    static let placement = ["quarterTurns", "transform", "guides", "crop", "layers"]
    static let master = "m/"
    static func scope(copy: String) -> String { "c" + copy + "/" }

    // MARK: Develop settings

    static func develop(_ s: EditSettings) throws -> [String: SyncValue] {
        guard case .object(var o) = try SyncValue(encoding: s) else { throw SyncValue.Unreadable() }
        o["version"] = nil
        var out: [String: SyncValue] = [:]
        if case .object(var light)? = o.removeValue(forKey: "light") {
            var wb: [String: SyncValue] = [:]
            for k in whiteBalance { if let v = light.removeValue(forKey: k) { wb[k] = v } }
            out["d/light.wb"] = .object(wb)
            for (k, v) in light { out["d/light." + k] = v }
        }
        var place: [String: SyncValue] = [:]
        for k in placement { if let v = o.removeValue(forKey: k) { place[k] = v } }
        out["d/place"] = .object(place)
        for (k, v) in o { out["d/" + k] = v }
        return out
    }

    static let defaults: [String: SyncValue] = (try? develop(EditSettings())) ?? [:]

    static func settings(_ keys: [String: SyncValue]) throws -> EditSettings {
        var o: [String: SyncValue] = [:], light: [String: SyncValue] = [:]
        for (k, v) in keys where k.hasPrefix("d/") {
            let n = String(k.dropFirst(2))
            if n == "light.wb" { light.merge(v.object ?? [:]) { $1 } }
            else if n.hasPrefix("light.") { light[String(n.dropFirst(6))] = v }
            else if n == "place" { o.merge(v.object ?? [:]) { $1 } }
            else { o[n] = v }
        }
        o["light"] = .object(light)
        o["version"] = .int(Int64(EditSettings().version))
        let (s, whole) = try SyncValue.object(o).decode(EditSettings.self)
        guard whole else { throw SyncValue.Unreadable() }
        return s
    }

    // MARK: Everything in a sidecar

    /// The values that aren't how a photo starts. `kept`: the snapshots sync itself made.
    static func values(_ d: Sidecar.Document, kept: Set<String> = []) throws -> [String: SyncValue] {
        var out = try develop(d.settings).filter { defaults[$0.key] != $0.value }
        if let m = d.metadata {
            if m.rating != 0 { out["rating"] = .int(Int64(m.rating)) }
            if m.flag != .none { out["flag"] = .string(m.flag.rawValue) }
            if m.label != .none { out["label"] = .string(m.label.rawValue) }
            if m.quick { out["quick"] = .bool(true) }
            if let s = m.stack { out["stack"] = try SyncValue(encoding: s) }
            if let l = m.location { out["location"] = try SyncValue(encoding: l) }
            for f in PhotoTexts.fields { if let t = m.texts[keyPath: f.path] { out[f.name.lowercased()] = .string(t) } }
            for (i, k) in m.keywords.enumerated() { out["kw/" + k.lowercased()] = .object(["t": .string(k), "o": .int(Int64(i))]) }
            for f in m.faces { out["face/" + f.id.uuidString] = try SyncValue(encoding: f) }
        }
        for s in d.snapshots {
            let id = s.id.uuidString
            out[(kept.contains(id) ? "kept/" : "snap/") + id] = try snapshot(s)
        }
        if let b = d.before { out["before"] = try SyncValue(encoding: b) }
        return out
    }

    static func snapshot(_ s: Snapshot) throws -> SyncValue {
        guard case .object(var o) = try SyncValue(encoding: s) else { throw SyncValue.Unreadable() }
        o["id"] = nil
        return .object(o)
    }

    /// The value without what's only a hint (where a keyword or photo goes in its list), for telling whether it changed.
    static func plain(_ key: String, _ v: SyncValue?) -> SyncValue? {
        guard case .object(var o)? = v, key.contains("kw/") || key.contains("/in/") else { return v }
        o["o"] = nil; o["p"] = nil
        return .object(o)
    }
    static func mark(_ key: String, _ v: SyncValue?) -> String { plain(key, v)?.hash16 ?? "" }

    /// The sidecar with `shown` put in (a nil value: how a photo starts). `xmp`: the marks a photo with none of
    /// Photon's own shows, which its first ones start from.
    static func putting(_ shown: [String: SyncValue?], into d: Sidecar.Document, xmp: () -> LibraryMetadata) throws -> Sidecar.Document {
        var d = d
        let dev = shown.filter { $0.key.hasPrefix("d/") }
        if !dev.isEmpty {
            var keys = try develop(d.settings)
            for (k, v) in dev { keys[k] = v ?? defaults[k] }
            d.settings = try settings(keys)
        }
        let marks = shown.filter { k, _ in !k.hasPrefix("d/") && !k.hasPrefix("snap/") && !k.hasPrefix("kept/") && k != "before" && k != "copy" }
        if !marks.isEmpty, d.metadata != nil || marks.contains(where: { $0.value != nil }) {
            var m = d.metadata ?? xmp()
            var words = Dictionary(m.keywords.map { ($0.lowercased(), $0) }, uniquingKeysWith: { a, _ in a }), more: [(Double, String, String)] = []
            for (k, v) in marks {
                switch k {
                case "rating": m.rating = v?.int.map { Int(max(0, min(5, $0))) } ?? 0
                case "flag": m.flag = v?.string.flatMap(PhotoFlag.init) ?? .none
                case "label": m.label = v?.string.flatMap(ColorLabel.init) ?? .none
                case "quick": m.quick = v?.bool ?? false
                case "stack": m.stack = try v.map { try $0.decode(PhotoStack.self).value }
                case "location": m.location = try v.map { try $0.decode(LocationOverride.self).value }
                default:
                    if let f = PhotoTexts.fields.first(where: { $0.name.lowercased() == k }) { m.texts[keyPath: f.path] = v?.string }
                    else if k.hasPrefix("kw/") {
                        let w = String(k.dropFirst(3))
                        if let t = v?["t"]?.string { if words[w] == nil { more.append((v?["o"]?.number ?? 0, w, t)) } else { words[w] = t } } else { words[w] = nil }
                    } else if k.hasPrefix("face/"), let id = UUID(uuidString: String(k.dropFirst(5))) {
                        let f = try v.map { try $0.decode(PhotoFace.self).value }
                        if let i = m.faces.firstIndex(where: { $0.id == id }) { if let f { m.faces[i] = f } else { m.faces.remove(at: i) } } else if let f { m.faces.append(f) }
                    }
                }
            }
            m.keywords = m.keywords.compactMap { words[$0.lowercased()] } + more.sorted { ($0.0, $0.1) < ($1.0, $1.1) }.map(\.2)
            d.metadata = m
        }
        var new: [Snapshot] = []
        for (k, v) in shown where k.hasPrefix("snap/") || k.hasPrefix("kept/") {
            guard let id = UUID(uuidString: String(k.dropFirst(5))) else { continue }
            guard let v else { if k.hasPrefix("snap/") || shown["snap/" + id.uuidString] == nil { d.snapshots.removeAll { $0.id == id } }; continue }
            if k.hasPrefix("kept/"), let own = shown["snap/" + id.uuidString], own != nil { continue }       // it was changed since
            var (s, whole) = try v.decode(Snapshot.self)
            guard whole else { throw SyncValue.Unreadable() }
            s.id = id
            if let i = d.snapshots.firstIndex(where: { $0.id == id }) { d.snapshots[i] = s } else { new.append(s) }
        }
        d.snapshots += new.sorted { ($0.date, $0.id.uuidString) < ($1.date, $1.id.uuidString) }
        if let b = shown["before"] {
            d.before = try b.map { let (s, whole) = try $0.decode(EditSettings.self); guard whole else { throw SyncValue.Unreadable() }; return s }
        }
        return d
    }

    // MARK: What a photo is

    struct Identity: Sendable { var id: String; var quick: String; var size: Int64 }

    /// The photo's SHA-256, of the whole file: two photos are the same only when every byte is. `quick` is of a few
    /// pieces, to find the files worth reading in full. nil when it can't be read or changed meanwhile.
    static func identity(_ photo: URL) -> Identity? {
        let before = SafeFiles.stamp(photo)
        let fd = open(photo.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var s = stat()
        guard fstat(fd, &s) == 0, s.st_mode & S_IFMT == S_IFREG else { return nil }
        _ = fcntl(fd, F_NOCACHE, 1)
        var h = SHA256(), total: Int64 = 0
        let buf = UnsafeMutableRawBufferPointer.allocate(byteCount: 4 << 20, alignment: 16384)
        defer { buf.deallocate() }
        while true {
            let n = read(fd, buf.baseAddress!, buf.count)
            if n < 0, errno == EINTR { continue }
            guard n >= 0 else { return nil }
            if n == 0 { break }
            h.update(bufferPointer: UnsafeRawBufferPointer(rebasing: buf[0..<n])); total += Int64(n)
        }
        guard total > 0, total == s.st_size, before == SafeFiles.stamp(photo), let q = quick(fd, size: total) else { return nil }
        return Identity(id: SyncValue.hex(h.finalize()), quick: q, size: total)
    }

    static func quick(_ photo: URL) -> String? {
        let fd = open(photo.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var s = stat()
        guard fstat(fd, &s) == 0, s.st_mode & S_IFMT == S_IFREG else { return nil }
        return quick(fd, size: Int64(s.st_size))
    }

    private static func quick(_ fd: Int32, size: Int64) -> String? {
        var h = SHA256()
        let piece = 64 << 10
        var buf = [UInt8](repeating: 0, count: piece)
        for at in [0, max(0, size / 2 - Int64(piece / 2)), max(0, size - Int64(piece))] {
            let n = pread(fd, &buf, piece, at)
            guard n >= 0 else { return nil }
            h.update(data: buf[0..<n])
        }
        return SyncValue.hex(h.finalize().prefix(8))
    }

    static func info(_ photo: URL, _ i: Identity) -> [String: SyncValue] {
        let p = PhotoInfo.read(photo)
        var o: [String: SyncValue] = ["name": .string(photo.lastPathComponent), "size": .int(i.size), "quick": .string(i.quick)]
        if let c = p.camera { o["camera"] = .string(c) }
        if let d = p.captureDate { o["taken"] = .number(d.timeIntervalSince1970.rounded()) }
        return o
    }

    // MARK: Words

    static func label(_ key: String) -> String {
        guard key.hasPrefix("d/") else {
            let names = ["quick": "Quick Collection", "before": "Before", "copy": "Virtual Copy", "label": "Color Label"]
            if key.hasPrefix("snap/") || key.hasPrefix("kept/") { return "Snapshot" }
            if key.hasPrefix("kw/") { return "Keyword" }
            if key.hasPrefix("face/") { return "Face" }
            return names[key] ?? key.capitalized
        }
        let n = String(key.dropFirst(2))
        let names = ["light.wb": "White Balance", "light.treatment": "Black & White", "hsl": "Color Mixer", "toneCurve": "Tone Curve", "pointColor": "Point Color",
                     "colorGrading": "Color Grading", "lens": "Lens Corrections", "place": "Crop, Transform and Masks", "video": "Trim"]
        return names[n] ?? n.replacingOccurrences(of: "light.", with: "").capitalized
    }

    static func words(_ key: String, _ v: SyncValue?) -> String {
        guard let v else { return key == "rating" ? "No stars" : "None" }
        switch key {
        case "rating": let n = v.int ?? 0; return n == 1 ? "1 star" : "\(n) stars"
        case "flag": return v.string.flatMap(PhotoFlag.init)?.label ?? "?"
        case "label": return v.string.flatMap(ColorLabel.init)?.label ?? "?"
        case "location":
            guard let l = try? v.decode(LocationOverride.self).value else { return "?" }
            guard let g = l.location else { return "No location" }
            return String(format: "%.5f, %.5f", g.latitude, g.longitude)
        default:
            if let s = v.string { return s }
            if let n = v.number { return n == n.rounded() ? String(Int(max(-1e9, min(1e9, n)))) : String(format: "%.2f", n) }
            return "Changed"
        }
    }
}
