import CoreGraphics
import Foundation
import PhotonCore

/// Library ▸ People from the command line and MCP.
///
///     photon-cli faces find ~/Shoots/Wedding                   (looks for faces, on this Mac)
///     photon-cli faces list ~/Shoots/Wedding                   (who's named, and stacks of who isn't)
///     photon-cli faces name ~/Shoots/Wedding --faces 3F2A,91C0 --name "Ana Reyes"
///     photon-cli faces draw a.jpg --rect 0.4,0.2,0.1,0.15 --name Ben
enum PeopleTools {
    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON {
        var o = extra
        o["type"] = type
        o["description"] = .string(description)
        return .object(o)
    }
    static let actions = ["find", "list", "name", "confirm", "unname", "remove", "draw", "forget"]

    static func install(_ a: Arguments) async throws -> ToolOutput {
        if try a.bool("uninstall") { try FaceModel.uninstall() }
        if let p = try a.optString("path") {
            let url = Operations.path(p)
            guard FileManager.default.fileExists(atPath: url.path) else { throw AgentError.notFound("No file at \(url.path).") }
            try await FaceModel.install(package: url)
        }
        var o: [String: JSON] = ["installed": .bool(FaceModel.isInstalled), "engine": .string(FacePrints.current.name)]
        if FaceModel.isInstalled { o["path"] = .string(FaceModel.path) } else { o["howToInstall"] = .string(FaceModel.installHint) }
        return ToolOutput(.object(o))
    }

    static let all: [Tool] = [
        Tool(name: "photon_install_face_model", command: "install-face-model",
             summary: "Installs the face model People tells people apart with: SFace as a Core ML .mlpackage (scripts/face-model/install.sh downloads and converts it, 39 MB, Apache-2.0). Without one, Apple Vision's general picture comparison is used, which goes by hair, light and clothes as much as by the face. Photos are looked at again with it the next time faces are looked for. Without a path, says whether one is installed.",
             properties: ["path": prop("string", "The .mlpackage or .mlmodel."), "uninstall": prop("boolean", "Removes the installed one.")],
             required: [], positionals: ["path"], aliases: [:], run: install),
        Tool(name: "photon_faces", command: "faces",
             summary: "Library ▸ People. find looks for faces on photos or in folders (on this Mac, only when asked) and keeps them for the app's People view; list gives the named people and stacks of unnamed faces that look alike, with a suggested name where one fits; name says who some faces are (a name is a person keyword on the photo); confirm accepts the suggested names; unname and remove take a name or a face away; draw adds a face by hand; forget throws away every face found (names stay with the photos). Grouping goes by overall look: check it before naming a stack.",
             properties: [
                "action": prop("string", actions.joined(separator: ", ") + ".", ["enum": .array(actions.map { .string($0) })]),
                "photos": prop(["array", "string"], "Photos or folders.", ["items": ["type": "string"]]),
                "faces": prop(["array", "string"], "Face ids from list or find (their first letters are enough).", ["items": ["type": "string"]]),
                "name": prop("string", "Who it is."),
                "rect": prop(["array", "string"], "draw: x,y,w,h of the face as fractions (0–1) of the unedited, uncropped photo the right way up.", ["items": ["type": "number"]]),
                "again": prop("boolean", "find: look at photos that have been looked at already too."),
             ], required: ["action"], positionals: ["action", "photos"], aliases: ["face": "faces"], run: run),
    ]

    private static func items(_ a: Arguments) throws -> [PhotoItem] {
        guard a.has("photos") else { throw AgentError.badArgument("Name some photos or a folder.") }
        var out: [PhotoItem] = [], seen = Set<URL>()
        for p in try a.strings("photos") {
            let u = Operations.path(p)
            var dir: ObjCBool = false
            if FileManager.default.fileExists(atPath: u.path, isDirectory: &dir), dir.boolValue {
                do { out += try PhotoScanner.scan(u, virtualCopies: true).filter { !$0.isVideo && seen.insert($0.id).inserted } } catch { throw AgentError.notFound("Can't read \(u.path): \(error.localizedDescription)") }
            } else {
                let r = try PhotoRef.resolve(p)
                if r.item.isVideo { throw AgentError.badArgument("faces is for photos, and \(r.id.lastPathComponent) is a video.") }
                if seen.insert(r.id).inserted { out.append(r.item) }
            }
        }
        return out
    }

    private static func short(_ v: Double) -> JSON { .number((v * 1e4).rounded() / 1e4) }
    static func json(_ f: PersonFace) -> JSON {
        var o: [String: JSON] = ["id": .string(f.id.uuidString), "photo": .string(f.photo.path), "rect": .array([f.rect.minX, f.rect.minY, f.rect.width, f.rect.height].map { short($0) })]
        if let n = f.name { o["name"] = .string(n) }
        if f.drawn { o["drawn"] = true } else { o["quality"] = short(f.quality) }
        return .object(o)
    }

    /// As the app does: into a RAW's `.xmp` too, when it has one.
    private static func save(_ m: LibraryMetadata, _ i: PhotoItem) throws {
        if !i.isVirtualCopy { _ = try? LibraryMetadataXMP.write(m, toSidecarOf: i.master, facesChanged: true) }
        let behind = i.isVirtualCopy ? nil : LibraryMetadataXMP.read(i.master, companion: i.companion)
        try Sidecar.saveMetadata(m.isEmpty && (behind?.isEmpty ?? true) ? nil : m, for: i.id)
    }

    private static func faces(_ items: [PhotoItem], _ index: FaceIndex) -> [PersonFace] { items.flatMap { PersonFace.on($0.id, KeywordPhotos.marks($0), index[$0.id]) } }

    static func run(_ a: Arguments) throws -> ToolOutput {
        let action = try a.string("action").lowercased(), store = FaceStore()
        /// The faces the ids mean, among the photos given.
        func picked() throws -> [(PhotoItem, PersonFace)] {
            let list = try items(a), index = store.load(), all = list.flatMap { i in PersonFace.on(i.id, KeywordPhotos.marks(i), index[i.id]).map { (i, $0) } }
            guard a.has("faces") else {
                if all.count == 1 { return all }
                throw AgentError.badArgument(all.isEmpty ? "There are no faces on these photos: faces find looks for them, faces draw adds one." : "Say which faces, with the ids faces list gives.")
            }
            return try a.strings("faces").map { id in
                let k = id.uppercased(), hit = all.filter { $0.1.id.uuidString.hasPrefix(k) }
                guard k.count >= 4 else { throw AgentError.badArgument("“\(id)” is too short: give at least four letters of the id.") }
                guard hit.count == 1 else { throw hit.isEmpty ? AgentError.notFound("No face “\(id)” on these photos.") : AgentError.badArgument("“\(id)” is \(hit.count) faces: give more of the id.") }
                return hit[0]
            }
        }
        func change(_ list: [(PhotoItem, PersonFace)], _ body: (inout LibraryMetadata, PersonFace) throws -> Void) throws -> ToolOutput {
            var order: [URL] = [], by: [URL: (PhotoItem, [PersonFace])] = [:]
            for (i, f) in list { if by[i.id] == nil { order.append(i.id) }; by[i.id, default: (i, [])].1.append(f) }
            var out: [JSON] = []
            let index = store.load()
            for id in order {
                let (item, faces) = by[id]!
                try FileLock.hold(Sidecar.url(for: id)) {
                    var m = KeywordPhotos.marks(item)
                    for f in faces { try body(&m, f) }
                    try save(m, item)
                    out.append(["photo": .string(id.path), "people": .array(m.people.map { .string($0) }), "faces": .array(PersonFace.on(id, m, index[id]).map(json))])
                }
            }
            return ToolOutput(["photos": .array(out)])
        }
        func person() throws -> String {
            guard let n = try a.optString("name")?.trimmingCharacters(in: .whitespacesAndNewlines), !n.isEmpty else { throw AgentError.badArgument("Say who it is with --name.") }
            return try KeywordStore().person(n)
        }

        switch action {
        case "find":
            let list = try items(a), again = try a.bool("again"), engine = FacePrints.current
            var index = store.load(), new: [String: FaceIndex.Photo] = [:], rows: [JSON] = [], looked = 0, done = Set<String>()
            for i in list where done.insert(FaceIndex.key(i.id)).inserted {
                var o: [String: JSON] = ["photo": .string(i.id.path)]
                if again || !index.has(i.id, engine: engine.id) {
                    guard let f = autoreleasepool(invoking: { FaceFinder.faces(on: i.master, engine: engine) }) else { o["error"] = "Can't read it."; rows.append(.object(o)); continue }
                    let before = index[i.id]
                    index.set(i.id, f, stamp: FaceIndex.stamp(i.id), engine: engine.id)
                    index.printDrawn(i.id, KeywordPhotos.marks(i), before: before, engine: engine)
                    new[FaceIndex.key(i.id)] = index[i.id]
                    looked += 1
                    if new.count >= 50 { index = try store.add(new); new = [:] }
                }
                o["faces"] = .array(PersonFace.on(i.id, KeywordPhotos.marks(i), index[i.id]).map(json))
                rows.append(.object(o))
            }
            if !new.isEmpty { try store.add(new) }
            return ToolOutput(["photos": .array(rows), "looked": .number(Double(looked)), "engine": .string(engine.name)])
        case "list":
            let list = try items(a), index = store.load(), g = FaceGroups.people(faces(list, index))
            let engine = FacePrints.current.id, waiting = list.filter { index[$0.id]?.engine != engine }.count
            var o: [String: JSON] = [
                "named": .array(g.named.map { ["name": .string($0.name), "count": .number(Double($0.faces.count)), "faces": .array($0.faces.map(json))] }),
                "unnamed": .array(g.unnamed.map { s in
                    var o: [String: JSON] = ["count": .number(Double(s.faces.count)), "faces": .array(s.faces.map(json))]
                    if let n = s.suggestion { o["suggestion"] = .string(n) }
                    return .object(o)
                }),
            ]
            if waiting > 0 { o["notLookedAt"] = .number(Double(waiting)) }
            return ToolOutput(.object(o))
        case "name":
            let list = try picked(), n = try person()
            return try change(list) { $0.setName(n, of: $1.id, at: $1.rect) }
        case "confirm":
            let list = try items(a), index = store.load(), g = FaceGroups.people(faces(list, index))
            let only = a.has("faces") ? Set(try picked().map(\.1.id)) : nil
            var names: [UUID: String] = [:]
            for s in g.unnamed { if let n = s.suggestion { for f in s.faces where only?.contains(f.id) ?? true { names[f.id] = n } } }
            guard !names.isEmpty else { throw AgentError.notFound("No name is suggested for these faces.") }
            return try change(list.flatMap { i in PersonFace.on(i.id, KeywordPhotos.marks(i), index[i.id]).filter { names[$0.id] != nil }.map { (i, $0) } }) { $0.setName(names[$1.id], of: $1.id, at: $1.rect) }
        case "unname":
            return try change(try picked()) { $0.setName(nil, of: $1.id, at: $1.rect) }
        case "remove":
            return try change(try picked()) { $0.removeFace($1.id, at: $1.rect) }
        case "draw":
            let list = try items(a)
            guard list.count == 1 else { throw AgentError.badArgument("draw takes one photo.") }
            guard let v = a.raw["rect"], case let r = try a.numbers(v, "rect"), r.count == 4, r[2] > 0, r[3] > 0, r[0] >= 0, r[1] >= 0, r[0] + r[2] <= 1.0001, r[1] + r[3] <= 1.0001 else {
                throw AgentError.badArgument("Give the face as --rect x,y,w,h, each 0 to 1.")
            }
            let n = a.has("name") ? try person() : nil
            let f = PhotoFace(rect: CGRect(x: r[0], y: r[1], width: r[2], height: r[3]), name: n, drawn: true)
            return try FileLock.hold(Sidecar.url(for: list[0].id)) {
                var m = KeywordPhotos.marks(list[0])
                m.faces.append(f)
                if let n { m.keywords += [n] }
                try save(m, list[0])
                return ToolOutput(["photo": .string(list[0].id.path), "id": .string(f.id.uuidString), "people": .array(m.people.map { .string($0) })])
            }
        case "forget":
            let n = store.load().photos.count
            try store.forget()
            return ToolOutput(["forgotten": .number(Double(n))])
        default: throw AgentError.badArgument("The action is \(actions.joined(separator: ", ")), not “\(action)”.")
        }
    }
}
