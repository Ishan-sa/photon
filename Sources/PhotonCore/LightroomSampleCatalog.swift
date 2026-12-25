import Compression
import Foundation
import SQLite3

/// A small Lightroom Classic catalog made from scratch, in the tables a Lightroom 14 catalog has: for the
/// tests of the catalog import and the app's own check of it. Nothing in it comes from a real catalog.
public final class LightroomSampleCatalog {
    public let url: URL
    private var db: OpaquePointer?
    private var next = 100
    public enum Value { case int(Int), real(Double), text(String), blob(Data), null }

    /// `omitting`: tables an older catalog doesn't have. `wal`: leaves the last changes in the `-wal` file, as a
    /// catalog open in Lightroom has them.
    public init(_ url: URL, omitting: Set<String> = [], version: String = "1400000") throws {
        self.url = url
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK else { throw CocoaError(.fileWriteUnknown) }
        for (name, columns) in Self.schema where !omitting.contains(name) { try run("CREATE TABLE \(name) (id_local INTEGER PRIMARY KEY, \(columns))") }
        try insert("Adobe_variablesTable", ["name": .text("Adobe_DBVersion"), "value": .text(version)])
        try insert("Adobe_variablesTable", ["name": .text("Adobe_storeProviderID"), "value": .text(UUID().uuidString)])
        if !omitting.contains("AgLibraryKeyword") {
            rootKeyword = try insert("AgLibraryKeyword", ["name": .null, "lc_name": .null])
            try insert("Adobe_variablesTable", ["name": .text("AgLibraryKeyword_rootTagID"), "value": .int(rootKeyword)])
        }
    }

    /// One made before, to change it.
    public init(adding url: URL) throws {
        self.url = url
        next = 100_000
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else { throw CocoaError(.fileReadUnknown) }
    }

    deinit { close() }
    public func close() { if let db { sqlite3_close_v2(db) }; db = nil }
    public private(set) var rootKeyword = 0

    static let schema: [(String, String)] = [
        ("Adobe_variablesTable", "id_global, name, type, value NOT NULL DEFAULT ''"),
        ("AgLibraryRootFolder", "id_global, absolutePath UNIQUE NOT NULL DEFAULT '', name NOT NULL DEFAULT '', relativePathFromCatalog"),
        ("AgLibraryFolder", "id_global, parentId INTEGER, pathFromRoot NOT NULL DEFAULT '', rootFolder INTEGER NOT NULL DEFAULT 0, visibility INTEGER"),
        ("AgLibraryFile", "id_global, baseName NOT NULL DEFAULT '', extension NOT NULL DEFAULT '', folder INTEGER NOT NULL DEFAULT 0, idx_filename NOT NULL DEFAULT '', lc_idx_filename NOT NULL DEFAULT '', originalFilename NOT NULL DEFAULT '', sidecarExtensions"),
        ("Adobe_images", "id_global, captureTime, colorLabels NOT NULL DEFAULT '', copyName, copyReason, fileFormat NOT NULL DEFAULT 'unset', fileHeight, fileWidth, masterImage INTEGER, orientation, pick NOT NULL DEFAULT 0, rating, rootFile INTEGER NOT NULL DEFAULT 0, touchTime NOT NULL DEFAULT 0"),
        ("Adobe_imageDevelopSettings", "croppedHeight, croppedWidth, digest, fileHeight, fileWidth, hasDevelopAdjustments INTEGER, hasMasks INTEGER NOT NULL DEFAULT 0, hasRetouch, image INTEGER, processVersion, text, whiteBalance"),
        ("Adobe_AdditionalMetadata", "id_global, image INTEGER, xmp NOT NULL DEFAULT ''"),
        ("Adobe_libraryImageDevelopSnapshot", "id_global, digest, hasDevelopAdjustments, image INTEGER, locked, name, snapshotID, text"),
        ("Adobe_libraryImageDevelopHistoryStep", "id_global, dateCreated, digest, image INTEGER, name, relValueString, text, valueString"),
        ("AgLibraryCollection", "creationId NOT NULL DEFAULT '', genealogy NOT NULL DEFAULT '', imageCount, name NOT NULL DEFAULT '', parent INTEGER, systemOnly NOT NULL DEFAULT ''"),
        ("AgLibraryCollectionContent", "collection INTEGER NOT NULL DEFAULT 0, content, owningModule"),
        ("AgLibraryCollectionImage", "collection INTEGER NOT NULL DEFAULT 0, image INTEGER NOT NULL DEFAULT 0, pick NOT NULL DEFAULT 0, positionInCollection"),
        ("AgLibraryPublishedCollection", "creationId NOT NULL DEFAULT '', name NOT NULL DEFAULT '', parent INTEGER, isDefaultCollection, remoteCollectionId"),
        ("AgLibraryPublishedCollectionContent", "collection INTEGER NOT NULL DEFAULT 0, content, owningModule"),
        ("AgLibraryPublishedCollectionImage", "collection INTEGER NOT NULL DEFAULT 0, image INTEGER NOT NULL DEFAULT 0, pick NOT NULL DEFAULT 0, positionInCollection"),
        ("AgRemotePhoto", "id_global, collection INTEGER NOT NULL DEFAULT 0, developSettingsDigest, photo INTEGER NOT NULL DEFAULT 0, photoNeedsUpdating DEFAULT 2, remoteId, url"),
        ("AgLibraryKeyword", "id_global, genealogy NOT NULL DEFAULT '', includeOnExport INTEGER NOT NULL DEFAULT 1, includeParents INTEGER NOT NULL DEFAULT 1, includeSynonyms INTEGER NOT NULL DEFAULT 1, keywordType, lc_name, name, parent INTEGER"),
        ("AgLibraryKeywordImage", "image INTEGER NOT NULL DEFAULT 0, tag INTEGER NOT NULL DEFAULT 0"),
        ("AgLibraryKeywordSynonym", "keyword INTEGER NOT NULL DEFAULT 0, lc_name, name"),
        ("AgHarvestedExifMetadata", "image INTEGER, gpsLatitude, gpsLongitude, hasGPS INTEGER"),
        ("AgLibraryIPTC", "caption, copyright, image INTEGER NOT NULL DEFAULT 0"),
        ("AgHarvestedIptcMetadata", "image INTEGER, creatorRef INTEGER"),
        ("AgInternedIptcCreator", "searchIndex, value"),
        ("AgLibraryFolderStack", "id_global, collapsed INTEGER NOT NULL DEFAULT 0, text NOT NULL DEFAULT ''"),
        ("AgLibraryFolderStackImage", "collapsed INTEGER NOT NULL DEFAULT 0, image INTEGER NOT NULL DEFAULT 0, position NOT NULL DEFAULT '', stack INTEGER NOT NULL DEFAULT 0"),
        ("AgLibraryCollectionStack", "id_global, collapsed INTEGER NOT NULL DEFAULT 0, collection INTEGER NOT NULL DEFAULT 0, text NOT NULL DEFAULT ''"),
        ("AgLibraryCollectionStackImage", "collapsed INTEGER NOT NULL DEFAULT 0, collection INTEGER NOT NULL DEFAULT 0, image INTEGER NOT NULL DEFAULT 0, position NOT NULL DEFAULT '', stack INTEGER NOT NULL DEFAULT 0"),
        ("AgVideoInfo", "duration, frame_rate, has_audio INTEGER NOT NULL DEFAULT 1, has_video INTEGER NOT NULL DEFAULT 1, image INTEGER NOT NULL DEFAULT 0, poster_frame NOT NULL DEFAULT '0000000000000000/0000000000000001', poster_frame_set_by_user INTEGER NOT NULL DEFAULT 0, trim_end NOT NULL DEFAULT '0000000000000000/0000000000000001', trim_start NOT NULL DEFAULT '0000000000000000/0000000000000001'"),
        ("AgLibraryFace", "bl_x, bl_y, br_x, br_y, cluster INTEGER, compatibleVersion, ignored INTEGER, image INTEGER NOT NULL DEFAULT 0, imageOrientation NOT NULL DEFAULT '', orientation, origination, propertiesCache, regionType NOT NULL DEFAULT 1, skipSuggestion INTEGER, tl_x NOT NULL DEFAULT '', tl_y NOT NULL DEFAULT '', touchCount NOT NULL DEFAULT 0, touchTime NOT NULL DEFAULT 0, tr_x, tr_y, version"),
        ("AgLibraryKeywordFace", "face INTEGER NOT NULL DEFAULT 0, keyFace INTEGER, rankOrder, tag INTEGER NOT NULL DEFAULT 0, userPick INTEGER, userReject INTEGER"),
    ]

    // MARK: SQL

    private func fail() -> Error { NSError(domain: "LightroomSampleCatalog", code: 1, userInfo: [NSLocalizedDescriptionKey: String(cString: sqlite3_errmsg(db))]) }

    public func run(_ sql: String) throws { guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw fail() } }

    /// Adds a row; `id_local` and `id_global` are filled in when the table has them. Returns its id.
    @discardableResult
    public func insert(_ table: String, _ values: [String: Value]) throws -> Int {
        next += 1
        var v = values
        let id: Int
        if case .int(let i)? = v["id_local"] { id = i } else { id = next; v["id_local"] = .int(id) }
        if Self.schema.first(where: { $0.0 == table })?.1.contains("id_global") == true, v["id_global"] == nil { v["id_global"] = .text(UUID().uuidString) }
        let keys = v.keys.sorted()
        var st: OpaquePointer?
        guard sqlite3_prepare_v2(db, "INSERT INTO \(table) (\(keys.joined(separator: ","))) VALUES (\(keys.map { _ in "?" }.joined(separator: ",")))", -1, &st, nil) == SQLITE_OK else { throw fail() }
        defer { sqlite3_finalize(st) }
        let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (i, k) in keys.enumerated() {
            let n = Int32(i + 1)
            switch v[k]! {
            case .int(let x): sqlite3_bind_int64(st, n, Int64(x))
            case .real(let x): sqlite3_bind_double(st, n, x)
            case .text(let s): sqlite3_bind_text(st, n, s, -1, copy)
            case .blob(let d): _ = d.withUnsafeBytes { sqlite3_bind_blob(st, n, $0.baseAddress, Int32(d.count), copy) }
            case .null: sqlite3_bind_null(st, n)
            }
        }
        guard sqlite3_step(st) == SQLITE_DONE else { throw fail() }
        return id
    }

    /// Lightroom's compressed text: the length (four bytes, big-endian), then a zlib stream.
    public static func packed(_ text: String) -> Data {
        let raw = Data(text.utf8)
        var out = Data([UInt8(raw.count >> 24 & 255), UInt8(raw.count >> 16 & 255), UInt8(raw.count >> 8 & 255), UInt8(raw.count & 255), 0x78, 0x9C])
        out.append((try? (raw as NSData).compressed(using: .zlib) as Data) ?? Data())
        // Adler-32
        var a: UInt32 = 1, b: UInt32 = 0
        for x in raw { a = (a + UInt32(x)) % 65521; b = (b + a) % 65521 }
        let sum = b << 16 | a
        out.append(contentsOf: [UInt8(sum >> 24), UInt8(sum >> 16 & 255), UInt8(sum >> 8 & 255), UInt8(sum & 255)])
        return out
    }

    // MARK: What a catalog holds

    @discardableResult
    public func root(_ folder: URL, relative: String? = nil) throws -> Int { try root(path: folder.path + "/", relative: relative) }

    @discardableResult
    public func root(path: String, relative: String? = nil) throws -> Int {
        try insert("AgLibraryRootFolder", ["absolutePath": .text(path), "name": .text((path as NSString).lastPathComponent), "relativePathFromCatalog": relative.map { .text($0) } ?? .null])
    }

    @discardableResult
    public func folder(_ root: Int, _ path: String = "") throws -> Int { try insert("AgLibraryFolder", ["rootFolder": .int(root), "pathFromRoot": .text(path)]) }

    /// A photo, or (`copyOf`) a virtual copy of one. `develop` is the Lua table's inside; nil for Lightroom's defaults.
    @discardableResult
    public func photo(_ folder: Int, _ name: String, rating: Int? = nil, pick: Int = 0, label: String = "", develop: String? = nil, adjusted: Int? = nil,
                      copyOf: Int? = nil, copyName: String? = nil, orientation: String = "AB", size: (Int, Int) = (6000, 4000), cropped: (Double, Double)? = nil,
                      format: String? = nil, xmp: String? = nil, compressed: Bool = true, captured: String = "2026-05-04T10:20:30") throws -> Int {
        let base = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        let file: Int
        if let copyOf { file = files[copyOf]! } else {
            file = try insert("AgLibraryFile", ["baseName": .text(base), "extension": .text(ext), "folder": .int(folder), "idx_filename": .text(name), "lc_idx_filename": .text(name.lowercased()), "originalFilename": .text(name)])
        }
        let kind = format ?? (["jpg", "jpeg"].contains(ext.lowercased()) ? "JPG" : PhotoScanner.rawExtensions.contains(ext.lowercased()) ? "RAW" : ext.uppercased())
        let id = try insert("Adobe_images", ["rootFile": .int(file), "rating": rating.map { .real(Double($0)) } ?? .null, "pick": .real(Double(pick)), "colorLabels": .text(label),
                                             "masterImage": copyOf.map { .int($0) } ?? .null, "copyName": copyName.map { .text($0) } ?? .null, "fileFormat": .text(kind),
                                             "orientation": .text(orientation), "fileWidth": .real(Double(size.0)), "fileHeight": .real(Double(size.1)), "captureTime": .text(captured)])
        files[id] = file
        let text = "s = { " + (develop ?? Self.defaults(raw: kind == "RAW")) + " }"
        try insert("Adobe_imageDevelopSettings", ["image": .int(id), "text": .text(text), "hasDevelopAdjustments": .int(adjusted ?? (develop == nil ? -1 : 1)),
                                                  "fileWidth": .real(Double(size.0)), "fileHeight": .real(Double(size.1)),
                                                  "croppedWidth": cropped.map { .real($0.0) } ?? .null, "croppedHeight": cropped.map { .real($0.1) } ?? .null, "processVersion": .text("15.4")])
        if let xmp { try insert("Adobe_AdditionalMetadata", ["image": .int(id), "xmp": compressed ? .blob(Self.packed(xmp)) : .text(xmp)]) }
        return id
    }
    private var files: [Int: Int] = [:]

    /// What Lightroom keeps about a clip, in seconds.
    public func clip(_ image: Int, duration: Double, start: Double = 0, end: Double = 0, poster: Double? = nil) throws {
        func f(_ s: Double) -> LightroomSampleCatalog.Value { .text(String(format: "%016d/%016d", Int((s * 600).rounded()), 600)) }
        try insert("AgVideoInfo", ["image": .int(image), "duration": f(duration), "trim_start": f(start), "trim_end": f(end), "poster_frame": f(poster ?? 0), "poster_frame_set_by_user": .int(poster == nil ? 0 : 1)])
    }

    /// The settings Lightroom gives a photo nobody has edited.
    public static func defaults(raw: Bool) -> String {
        """
        AutoLateralCA = 0,\nBlacks2012 = 0,\nBrightness = 0,\nCameraProfile = "Adobe Color",\nColorGradeBlending = 50,\nColorNoiseReduction = \(raw ? 25 : 0),
        Contrast2012 = 0,\nConvertToGrayscale = false,\nExposure2012 = 0,\nHighlights2012 = 0,\nLensProfileEnable = 0,\nProcessVersion = "15.4",\nSaturation = 0,
        Shadows2012 = 0,\nSharpenDetail = 25,\nSharpenEdgeMasking = 0,\nSharpenRadius = 1,\nSharpness = \(raw ? 40 : 0),\nTemperature = 5200,\nTint = 7,
        ToneCurveName2012 = "Linear",\nToneCurvePV2012 = { 0, 0, 255, 255 },\nVibrance = 0,\nWhiteBalance = "As Shot",\nWhites2012 = 0
        """
    }

    @discardableResult
    public func snapshot(_ image: Int, _ name: String, develop: String, compressed: Bool = true, id: String = UUID().uuidString) throws -> Int {
        let text = "s = { \(develop) }"
        return try insert("Adobe_libraryImageDevelopSnapshot", ["id_global": .text(id), "image": .int(image), "name": .text(name), "text": compressed ? .blob(Self.packed(text)) : .text(text)])
    }

    @discardableResult
    public func keyword(_ name: String, in parent: Int? = nil, synonyms: [String] = [], export: Bool = true, type: String? = nil, on images: [Int] = []) throws -> Int {
        let id = try insert("AgLibraryKeyword", ["name": .text(name), "lc_name": .text(name.lowercased()), "parent": .int(parent ?? rootKeyword), "includeOnExport": .int(export ? 1 : 0), "keywordType": type.map { .text($0) } ?? .null])
        for s in synonyms { try insert("AgLibraryKeywordSynonym", ["keyword": .int(id), "name": .text(s), "lc_name": .text(s.lowercased())]) }
        for i in images { try insert("AgLibraryKeywordImage", ["image": .int(i), "tag": .int(id)]) }
        return id
    }

    @discardableResult
    public func collection(_ name: String, kind: String = "com.adobe.ag.library.collection", in parent: Int? = nil, system: Bool = false, images: [Int] = []) throws -> Int {
        let id = try insert("AgLibraryCollection", ["creationId": .text(kind), "name": .text(name), "parent": parent.map { .int($0) } ?? .null, "systemOnly": .text(system ? "1.0" : "0.0")])
        for (n, i) in images.enumerated() { try insert("AgLibraryCollectionImage", ["collection": .int(id), "image": .int(i), "positionInCollection": .text(String(format: "%04d", n))]) }
        return id
    }

    /// A publish service. `settings`: the inside of the Lua table.
    @discardableResult
    public func publishService(_ name: String, _ settings: String) throws -> Int {
        let id = try insert("AgLibraryPublishedCollection", ["creationId": .text("com.adobe.ag.export.service.connection"), "name": .text(name)])
        try insert("AgLibraryPublishedCollectionContent", ["collection": .int(id), "owningModule": .text("com.adobe.ag.export"), "content": .text("s = { \(settings) }")])
        return id
    }

    /// A published collection. `files`: what's been published of its photos (nil: there, without a file named).
    @discardableResult
    public func published(_ name: String, in parent: Int, kind: String = "com.adobe.ag.library.collection", rules: String? = nil, images: [Int] = [], files: [Int: String?] = [:], modified: Set<Int> = []) throws -> Int {
        let id = try insert("AgLibraryPublishedCollection", ["creationId": .text(rules == nil ? kind : "com.adobe.ag.library.smart_collection"), "name": .text(name), "parent": .int(parent)])
        if let rules { try insert("AgLibraryPublishedCollectionContent", ["collection": .int(id), "owningModule": .text("ag.library.smart_collection"), "content": .text("s = { \(rules) }")]) }
        for (n, i) in images.enumerated() { try insert("AgLibraryPublishedCollectionImage", ["collection": .int(id), "image": .int(i), "positionInCollection": .text(String(format: "%04d", n))]) }
        for (i, f) in files.sorted(by: { $0.key < $1.key }) {
            try insert("AgRemotePhoto", ["collection": .int(id), "photo": .int(i), "remoteId": f.map { .text($0) } ?? .text(String(i)), "photoNeedsUpdating": .real(modified.contains(i) ? 1 : 0)])
        }
        return id
    }

    /// `rect`: in fractions of the stored pixels, from the top left. `sure`: somebody said so (else it's only suggested).
    @discardableResult
    public func face(_ image: Int, _ x: Double, _ y: Double, _ w: Double, _ h: Double, who keyword: Int? = nil, sure: Bool = true) throws -> Int {
        let id = try insert("AgLibraryFace", ["image": .int(image), "tl_x": .real(x), "tl_y": .real(y), "tr_x": .real(x + w), "tr_y": .real(y), "bl_x": .real(x), "bl_y": .real(y + h), "br_x": .real(x + w), "br_y": .real(y + h)])
        if let keyword { try insert("AgLibraryKeywordFace", ["face": .int(id), "tag": .int(keyword), "userPick": .int(sure ? 1 : 0)]) }
        return id
    }

    /// `rules`: the inside of the Lua table.
    @discardableResult
    public func smart(_ name: String, _ rules: String, in parent: Int? = nil) throws -> Int {
        let id = try collection(name, kind: "com.adobe.ag.library.smart_collection", in: parent)
        try insert("AgLibraryCollectionContent", ["collection": .int(id), "owningModule": .text("ag.library.smart_collection"), "content": .text("s = { \(rules) }")])
        return id
    }

    @discardableResult
    public func stack(_ images: [Int], collapsed: Bool = false) throws -> Int {
        let id = try insert("AgLibraryFolderStack", ["collapsed": .int(collapsed ? 1 : 0)])
        for (n, i) in images.enumerated() { try insert("AgLibraryFolderStackImage", ["stack": .int(id), "image": .int(i), "position": .real(Double(n + 1)), "collapsed": .int(collapsed ? 1 : 0)]) }
        return id
    }

    /// A stack in a collection, which only it shows.
    @discardableResult
    public func stack(_ images: [Int], in collection: Int, collapsed: Bool = false) throws -> Int {
        let id = try insert("AgLibraryCollectionStack", ["collection": .int(collection), "collapsed": .int(collapsed ? 1 : 0)])
        for (n, i) in images.enumerated() {
            try insert("AgLibraryCollectionStackImage", ["stack": .int(id), "collection": .int(collection), "image": .int(i), "position": .real(Double(n + 1)), "collapsed": .int(collapsed ? 1 : 0)])
        }
        return id
    }

    public func gps(_ image: Int, _ latitude: Double, _ longitude: Double) throws {
        try insert("AgHarvestedExifMetadata", ["image": .int(image), "hasGPS": .int(1), "gpsLatitude": .real(latitude), "gpsLongitude": .real(longitude)])
    }

    public func iptc(_ image: Int, caption: String? = nil, copyright: String? = nil) throws {
        try insert("AgLibraryIPTC", ["image": .int(image), "caption": caption.map { .text($0) } ?? .null, "copyright": copyright.map { .text($0) } ?? .null])
    }

    /// An XMP packet as Lightroom keeps one, with a title and creator.
    public static func xmp(title: String? = nil, creator: String? = nil) -> String {
        """
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"><rdf:Description rdf:about="" xmlns:dc="http://purl.org/dc/elements/1.1/">\
        \(title.map { "<dc:title><rdf:Alt><rdf:li xml:lang=\"x-default\">\($0)</rdf:li></rdf:Alt></dc:title>" } ?? "")\
        \(creator.map { "<dc:creator><rdf:Seq><rdf:li>\($0)</rdf:li></rdf:Seq></dc:creator>" } ?? "")\
        </rdf:Description></rdf:RDF></x:xmpmeta>
        """
    }
}
