import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import PhotonCore

/// People: faces with the photo's marks, in XMP, in exports and from a Lightroom catalog, and who looks like whom.
@Suite("Faces")
struct FacesTests {
    static let ben = CGRect(x: 0.1, y: 0.2, width: 0.2, height: 0.1)

    static func close(_ a: CGRect, _ b: CGRect, _ d: CGFloat = 0.0005) -> Bool { abs(a.minX - b.minX) < d && abs(a.minY - b.minY) < d && abs(a.width - b.width) < d && abs(a.height - b.height) < d }

    /// A photo whose file says it's turned; `W` × `H` as stored.
    static func photo(_ dir: URL, _ name: String, orientation: Int = 1, _ W: Int = 300, _ H: Int = 200) -> URL {
        let u = dir.appendingPathComponent(name)
        TestImages.write(TestImages.cgImage(W, H) { x, y in (UInt8(x % 200), UInt8(y), 120) }, to: u, type: .jpeg, props: [kCGImagePropertyOrientation: orientation])
        return u
    }

    @Test("marks and keywords without faces are written as before, and old ones still open")
    func unchanged() throws {
        let m = LibraryMetadata(rating: 3, keywords: ["Ben"])
        #expect(!String(decoding: try JSONEncoder().encode(m), as: UTF8.self).contains("faces"))
        #expect(!String(decoding: try JSONEncoder().encode(KeywordTag("Ben")), as: UTF8.self).contains("person"))
        #expect(try JSONDecoder().decode(LibraryMetadata.self, from: Data(#"{"rating":2,"flag":"none","label":"none"}"#.utf8)).faces.isEmpty)
        // one damaged face doesn't lose the others
        let two = try JSONDecoder().decode(LibraryMetadata.self, from: Data(#"{"rating":2,"faces":[{"x":"?"},{"x":0.1,"y":0.1,"w":0.2,"h":0.2,"name":"Ben"}]}"#.utf8))
        #expect(two.faces.count == 1 && two.faces[0].name == "Ben")
        var f = m
        f.setName("Ben", of: UUID(), at: Self.ben)
        #expect(try JSONDecoder().decode(LibraryMetadata.self, from: JSONEncoder().encode(f)) == f)
        #expect(!LibraryMetadata(faces: f.faces).isEmpty)
    }

    @Test("a name is a keyword: it comes and goes with it")
    func names() {
        var m = LibraryMetadata(keywords: ["Beach"])
        let a = UUID(), b = UUID()
        m.setName("Ben", of: a, at: Self.ben)
        m.setName("ben", of: b, at: Self.ben.offsetBy(dx: 0.4, dy: 0))
        #expect(m.keywords == ["Beach", "Ben"] && m.people == ["Ben"])
        m.setName("Ana Reyes", of: b, at: Self.ben)
        #expect(m.keywords == ["Beach", "Ben", "Ana Reyes"] && Set(m.people) == ["Ben", "Ana Reyes"])
        // the other one is still Ben
        m.setName(nil, of: b, at: Self.ben)
        #expect(m.keywords == ["Beach", "Ben"] && m.people == ["Ben"])
        // renamed in the Keyword List
        m.rename(KeywordPhotos.renaming("Ben", to: "Benjamin"))
        #expect(m.keywords == ["Beach", "Benjamin"] && m.people == ["Benjamin"])
        // taken off the photo by hand: nobody again
        var off = m
        off.keywords = ["Beach"]
        #expect(off.people.isEmpty)
        m.removeFace(a, at: Self.ben)
        #expect(m.keywords == ["Beach"] && m.people.isEmpty && PersonFace.on(URL(fileURLWithPath: "/a.jpg"), m, nil).filter { $0.name != nil }.isEmpty)
        // undone, with a star given since
        var star = m
        star.rating = 5
        #expect(star.changed(from: m, to: off).faces == off.faces && star.changed(from: m, to: off).rating == 5)
    }

    @Test("regions are in the file's stored pixels, whichever way up the photo is", arguments: 1...8)
    func orientations(_ o: Int) throws {
        let dir = TestImages.dir(), raw = Self.photo(dir, "a.ARW", orientation: o), x = dir.appendingPathComponent("a.xmp")
        let before = """
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"><rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/" xmp:Rating="2" crs:Exposure2012="+0.50"/></rdf:RDF></x:xmpmeta>
        """
        try Data(before.utf8).write(to: x)
        var m = LibraryMetadata(rating: 2)
        m.setName("Ana & \"Bea\"", of: UUID(), at: Self.ben)
        #expect(try LibraryMetadataXMP.write(m, toSidecarOf: raw))
        #expect(try !LibraryMetadataXMP.write(m, toSidecarOf: raw))               // nothing to change
        let text = try String(contentsOf: x, encoding: .utf8)
        #expect(text.contains("crs:Exposure2012=\"+0.50\"") && text.contains("stDim:w=\"300\" stDim:h=\"200\""))
        if o == 6 { #expect(text.contains(#"stArea:x="0.25000" stArea:y="0.80000" stArea:w="0.10000" stArea:h="0.20000""#)) }       // worked out by hand
        if o == 1 { #expect(text.contains(#"stArea:x="0.20000" stArea:y="0.25000" stArea:w="0.20000" stArea:h="0.10000""#)) }
        let back = try #require(LibraryMetadataXMP.read(raw))
        #expect(back.faces.count == 1 && back.people == ["Ana & \"Bea\""] && back.rating == 2)
        #expect(Self.close(back.faces[0].rect, Self.ben))
        #expect(LibraryMetadataXMP.read(raw)?.faces[0].id == back.faces[0].id)      // the same one each time
        // gone again, and the rest as it was
        #expect(try LibraryMetadataXMP.write(LibraryMetadata(rating: 2), toSidecarOf: raw) == false)      // somebody else's stay
        #expect(try LibraryMetadataXMP.write(LibraryMetadata(rating: 2), toSidecarOf: raw, facesChanged: true))
        #expect(LibraryMetadataXMP.read(raw) == LibraryMetadata(rating: 2))
        #expect(try String(contentsOf: x, encoding: .utf8).contains("crs:Exposure2012=\"+0.50\""))
    }

    /// As Lightroom writes them.
    static func lightroom(_ type: String = "Face", w: Int = 300, h: Int = 200) -> String {
        """
        <x:xmpmeta xmlns:x="adobe:ns:meta/" x:xmptk="Adobe XMP Core 7.0"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"><rdf:Description rdf:about=""
         xmlns:mwg-rs="http://www.metadataworkinggroup.com/schemas/regions/" xmlns:stDim="http://ns.adobe.com/xap/1.0/sType/Dimensions#" xmlns:stArea="http://ns.adobe.com/xmp/sType/Area#" xmlns:dc="http://purl.org/dc/elements/1.1/">
         <dc:subject><rdf:Bag><rdf:li>Beach</rdf:li><rdf:li>Ben</rdf:li></rdf:Bag></dc:subject>
         <mwg-rs:Regions rdf:parseType="Resource"><mwg-rs:AppliedToDimensions stDim:w="\(w)" stDim:h="\(h)" stDim:unit="pixel"/><mwg-rs:RegionList><rdf:Bag>
          <rdf:li><rdf:Description mwg-rs:Rotation="0.00000" mwg-rs:Name="Ben" mwg-rs:Type="\(type)"><mwg-rs:Area stArea:h="0.10000" stArea:w="0.20000" stArea:x="0.20000" stArea:y="0.25000"/></rdf:Description></rdf:li>
         </rdf:Bag></mwg-rs:RegionList></mwg-rs:Regions></rdf:Description></rdf:RDF></x:xmpmeta>
        """
    }

    @Test("Lightroom's regions are read; ones of another picture or another kind aren't, and those stay in the file")
    func others() throws {
        let dir = TestImages.dir(), raw = Self.photo(dir, "a.ARW"), x = dir.appendingPathComponent("a.xmp")
        try Data(Self.lightroom().utf8).write(to: x)
        let m = try #require(LibraryMetadataXMP.read(raw))
        #expect(m.people == ["Ben"] && m.keywords == ["Beach", "Ben"] && Self.close(m.faces[0].rect, Self.ben))
        try Data(Self.lightroom(w: 200, h: 300).utf8).write(to: x)
        #expect(LibraryMetadataXMP.read(raw)?.faces.isEmpty == true)
        try Data(Self.lightroom("Focus").utf8).write(to: x)
        #expect(LibraryMetadataXMP.read(raw)?.faces.isEmpty == true)
        #expect(try !LibraryMetadataXMP.write(LibraryMetadata(keywords: ["Ben"], faces: [PhotoFace(rect: Self.ben, name: "Ben")]), toSidecarOf: raw))
        #expect(try String(contentsOf: x, encoding: .utf8).contains("Focus"))
    }

    @Test("an export has the faces where its crop leaves them, and none with Remove Person Info", arguments: [ExportOptions.Format.jpeg, .tiff])
    func exports(_ format: ExportOptions.Format) async throws {
        let dir = TestImages.dir(), u = Self.photo(dir, "a.jpg", orientation: 6), item = PhotoItem(master: u)         // shown 200 × 300
        var m = LibraryMetadata(keywords: ["Beach"])
        m.setName("Ben", of: UUID(), at: CGRect(x: 0.5, y: 0.5, width: 0.2, height: 0.1))
        m.setName("Far Away", of: UUID(), at: CGRect(x: 0.02, y: 0.02, width: 0.1, height: 0.1))
        try Sidecar.saveMetadata(m, for: item.id)
        var e = EditSettings(); e.crop = CropRect(x: 0.4, y: 0.4, w: 0.5, h: 0.5)
        var o = ExportOptions(); o.format = format; o.metadata = .all
        let list = try KeywordList([KeywordTag("Ben", person: true), KeywordTag("Far Away", person: true)])
        func out(_ folder: String, _ o: ExportOptions, _ l: KeywordList) async throws -> (faces: [PhotoFace], keywords: [String]) {
            let to = dir.appendingPathComponent(folder), r = await (try Exporter(options: o, keywords: l)).run([ExportJob(item: item, settings: e)], to: to)
            let f = to.appendingPathComponent(try #require(r.first?.name)), src = try #require(CGImageSourceCreateWithURL(f as CFURL, nil)), meta = try #require(CGImageSourceCopyMetadataAtIndex(src, 0, nil))
            return (FaceRegionsXMP.read(meta, of: f), LibraryMetadataXMP.subjects(meta))
        }
        let with = try await out("with", o, list)
        #expect(with.faces.map(\.name) == ["Ben"] && Set(with.keywords) == ["Beach", "Ben", "Far Away"])
        #expect(Self.close(try #require(with.faces.first).rect, CGRect(x: 0.2, y: 0.2, width: 0.4, height: 0.2), 0.002))
        // somebody whose keyword isn't exported isn't named by their face either
        var quiet = list; try quiet.edit("Ben", to: KeywordTag("Ben", export: false, person: true))
        let home = try await out("home", o, quiet)
        #expect(home.faces.isEmpty && !home.keywords.contains("Ben"))
        o.removePeople = true
        let without = try await out("without", o, list)
        #expect(without.faces.isEmpty && without.keywords == ["Beach"])
        o.removePeople = false; o.metadata = .copyrightOnly
        #expect(try await out("bare", o, list).faces.isEmpty)
    }

    // MARK: Who's who

    /// Prints that say who it is outright.
    struct Sure: FacePrintEngine {
        let id = "sure", name = "Sure"
        let together: Float = 0.8, suggest: Float = 0.7
        func print(_ face: CGImage) -> [Float]? { [1, 0, 0] }
    }
    static func face(_ photo: String, _ v: [Float], name: String? = nil, quality: Double = 0.5) -> PersonFace {
        PersonFace(id: UUID(), photo: URL(fileURLWithPath: "/\(photo).jpg"), rect: ben, name: name, quality: quality, print: FacePrint(v), drawn: false)
    }

    @Test("faces that look alike are one stack, never two from one photo; a name is only suggested")
    func groups() {
        let a = [Float(1), 0.05, 0], b = [Float(0.05), 1, 0]
        let g = FaceGroups.people([Self.face("1", a), Self.face("2", a, quality: 0.9), Self.face("2", [1, 0.1, 0]), Self.face("3", b), Self.face("4", [0, 0, 1])], engine: Sure())
        #expect(g.named.isEmpty && g.unnamed.map(\.faces.count).sorted() == [1, 1, 1, 2])
        #expect(g.unnamed[0].faces.count == 2 && g.unnamed[0].faces[0].quality == 0.9 && g.unnamed.allSatisfy { $0.suggestion == nil })
        // Ana is named in one photo: suggested for the face like hers in another, not for one beside her
        let h = FaceGroups.people([Self.face("1", a, name: "Ana"), Self.face("1", [1, 0.1, 0]), Self.face("2", a), Self.face("3", b)], engine: Sure())
        #expect(h.named.map(\.name) == ["Ana"])
        #expect(Dictionary(uniqueKeysWithValues: h.unnamed.map { ($0.faces[0].photo.lastPathComponent, $0.suggestion) }) == ["1.jpg": nil, "2.jpg": "Ana", "3.jpg": nil])
        // faces without a print are on their own
        var bare = Self.face("5", a); bare.print = nil
        #expect(FaceGroups.people([bare, Self.face("6", a)], engine: Sure()).unnamed.count == 2)
    }

    @Test("a face is turned, sized and moved to where a face model wants it")
    func aligned() throws {
        // the wanted places, turned by 30 degrees, three times as big and elsewhere
        let there = CGAffineTransform(translationX: 400, y: 250).rotated(by: .pi / 6).scaledBy(x: 3, y: 3)
        let t = try #require(FaceFinder.similarity(FaceFinder.trained.map { $0.applying(there) }, FaceFinder.trained))
        for p in FaceFinder.trained { let q = p.applying(there).applying(t); #expect(hypot(q.x - p.x, q.y - p.y) < 1e-6) }
        #expect(FaceFinder.similarity([.zero, .zero], [.zero, CGPoint(x: 1, y: 0)]) == nil && FaceFinder.similarity([.zero], [.zero]) == nil)
    }

    @Test("a face model installs, answers and is used; one that isn't one is refused")
    func model() async throws {
        let dir = TestImages.dir()
        try await EngineScope.$current.withValue(EngineScope(models: dir.appendingPathComponent("models"))) {
            #expect(FacePrints.current.id == "vision-2" && !FaceModel.isInstalled)
            let file = dir.appendingPathComponent("tiny.mlmodel")
            try TinyModel.write(to: file)
            await #expect(throws: FaceModel.Failure.self) { try await FaceModel.install(package: file) }
            try TinyFaceModel.write(to: file, numbers: 64)
            await #expect(throws: FaceModel.Failure.self) { try await FaceModel.install(package: file) }
            #expect(!FaceModel.isInstalled)
            try TinyFaceModel.write(to: file)
            try await FaceModel.install(package: file)
            let e = FacePrints.current
            #expect(e.id == "sface-1" && e.view == .aligned)
            // it answers with how red, green and blue the picture is, over and over
            let v = try #require(e.print(TestImages.cgImage(112, 112) { _, _ in (200, 100, 50) }))
            #expect(v.count == 128 && abs(v[0] - 200) < 2 && abs(v[1] - 100) < 2 && abs(v[2] - 50) < 2 && v[3] == v[0])

            // a photo looked at before is due again, and the faces drawn on it get new prints
            let u = Self.photo(dir, "a.jpg"), f = PhotoFace(rect: Self.ben, drawn: true), m = LibraryMetadata(faces: [f, PhotoFace(rect: Self.ben.offsetBy(dx: 0.4, dy: 0), drawn: true)])
            var i = FaceIndex()
            i.set(u, [], stamp: FaceIndex.stamp(u), engine: "vision-2")
            i.photos[FaceIndex.key(u)]?.drawn = [f.id.uuidString: FacePrint([1, 0])]
            #expect(!i.has(u))
            let before = i[u]
            i.set(u, [], stamp: FaceIndex.stamp(u), engine: e.id)
            i.printDrawn(u, m, before: before, engine: e)
            #expect(i.has(u) && i[u]?.drawn?.count == 1 && i[u]?.drawn?[f.id.uuidString]?.unit.count == 128)
            #expect(PersonFace.on(u, m, i[u]).compactMap(\.print).count == 1)

            try FaceModel.uninstall()
            #expect(!FaceModel.isInstalled && FacePrints.current.id == "vision-2")
        }
    }

    @Test("two thousand faces are sorted in good time")
    func many() {
        var g = SystemRandomNumberGenerator()
        let who = (0..<100).map { _ in (0..<768).map { _ in Float.random(in: -1...1, using: &g) } }
        let faces = (0..<2000).map { i in Self.face("\(i)", who[i % 100].map { $0 + Float.random(in: -0.3...0.3, using: &g) }) }
        let t = Date(), s = FaceGroups.people(faces, engine: Sure()).unnamed
        #expect(s.count == 100 && s.allSatisfy { $0.faces.count == 20 })
        #expect(Date().timeIntervalSince(t) < 60)
    }

    @Test("found faces keep their ids, and what was said about them wins")
    func index() throws {
        let dir = TestImages.dir(), u = Self.photo(dir, "a.jpg"), store = FaceStore(folder: dir)
        func found(_ r: CGRect) -> FoundFace { FoundFace(id: UUID(), rect: r, quality: 0.7, print: FacePrint([1, 0])) }
        var i = FaceIndex()
        i.set(u, [found(Self.ben), found(Self.ben.offsetBy(dx: 0.5, dy: 0))], stamp: FaceIndex.stamp(u), engine: "x")
        #expect(i.has(u, engine: "x") && !i.has(u, engine: "y"))
        let id = i[u]!.faces[0].id
        try store.add(i.photos)
        #expect(store.load() == i)
        i.set(u, [found(Self.ben.offsetBy(dx: 0.01, dy: 0))], stamp: FaceIndex.stamp(u), engine: "y")
        #expect(i[u]!.faces[0].id == id)
        // named through XMP, a little elsewhere: one face, with the found one's print
        let m = LibraryMetadata(keywords: ["Ben"], faces: [PhotoFace(rect: Self.ben.insetBy(dx: -0.02, dy: -0.01), name: "Ben", drawn: true)])
        let on = PersonFace.on(u, m, i[u], engine: "y")
        #expect(on.count == 1 && on[0].name == "Ben" && on[0].print != nil)
        // another engine's print says nothing to this one
        #expect(PersonFace.on(u, m, i[u], engine: "x").map(\.print) == [nil] && PersonFace.on(u, LibraryMetadata(), i[u], engine: "x").map(\.print) == [nil])
        #expect(PersonFace.on(u, LibraryMetadata(faces: [PhotoFace(rect: Self.ben, removed: true)]), i[u]).isEmpty)
        // a changed photo is looked at again
        Self.photo(dir, "a.jpg", orientation: 3, 320, 200)
        #expect(!i.has(u, engine: "y"))
        try store.forget()
        #expect(store.load().photos.isEmpty)
    }

    @Test("a person's keyword is made once, and an ordinary one becomes a person")
    func person() throws {
        let s = KeywordStore(folder: TestImages.dir())
        try s.update { try $0.create(KeywordTag("Ana", synonyms: ["Annie"])) }
        #expect(try s.person("ana") == "Ana" && s.person("Ben") == "Ben")
        #expect(s.load()["Ana"]?.person == true && s.load()["Ana"]?.synonyms == ["Annie"] && s.load()["Ben"]?.person == true && s.load().tags.count == 2)
        #expect(throws: KeywordError.badName("a;b")) { try s.person("a;b") }
    }

    @Test("where a face is goes through turns, lens and Transform and back")
    func geometry() throws {
        var e = EditSettings()
        e.quarterTurns = 1; e.lens.distortion = 20; e.transform.rotate = 3
        let size = CGSize(width: 3000, height: 2000), r = CGRect(x: 0.4, y: 0.3, width: 0.1, height: 0.15)
        let on = try #require(FaceRects.edited(r, size: size, e)), back = FaceRects.original(on, size: size, e)
        #expect(FaceRects.overlap(back, r) > 0.75 && abs(back.midX - r.midX) < 0.005 && abs(back.midY - r.midY) < 0.005)       // (a box round a turned box is bigger)
        var turned = EditSettings(); turned.quarterTurns = 1
        #expect(Self.close(try #require(FaceRects.edited(r, size: size, turned)), CGRect(x: 0.55, y: 0.4, width: 0.15, height: 0.1)))
    }
}

/// A Core ML model with a 112 × 112 picture in and its mean red, green and blue out, repeated.
enum TinyFaceModel {
    static func write(to url: URL, numbers: Int64 = 128) throws {
        var m = TinyModel.PB()
        m.int(1, 4)
        m.msg(2) { d in
            d.msg(1) { f in f.str(1, "face"); f.msg(3) { t in t.msg(4) { i in i.int(1, 112); i.int(2, 112); i.int(3, 20) } } }        // an RGB picture
            d.msg(10) { f in f.str(1, "print"); f.msg(3) { t in t.msg(5) { a in for s in [1, numbers, 1, 1] { a.int(1, s) }; a.int(2, 65568) } } }
        }
        m.msg(500) { nn in
            nn.msg(1) { l in
                l.str(1, "mean"); l.str(2, "face"); l.str(3, "mean")
                l.msg(120) { p in p.int(1, 1); p.msg(30) { _ in }; p.int(60, 1) }                                                       // average, over all of it
            }
            nn.msg(1) { l in
                l.str(1, "print"); l.str(2, "mean"); l.str(3, "print")
                l.msg(140) { p in
                    p.int(1, 3); p.int(2, numbers)
                    p.msg(20) { w in
                        var d = Data()
                        for n in 0..<numbers { for c in 0..<3 { withUnsafeBytes(of: (n % 3 == c ? Float(1) : 0).bitPattern.littleEndian) { d.append(contentsOf: $0) } } }
                        w.bytes(1, d)
                    }
                }
            }
            nn.int(5, 1); nn.int(6, 1)                                                                                                  // arrays and pictures as they are
        }
        try m.d.write(to: url)
    }
}
