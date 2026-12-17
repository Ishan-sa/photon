import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import PhotonCore

private func touch(_ dir: URL, _ names: [String]) {
    for n in names { FileManager.default.createFile(atPath: dir.appendingPathComponent(n).path, contents: Data([0])) }
}

@Suite struct LibraryMetadataTests {
    // MARK: Sidecar

    @Test func metadataLivesBesideTheSettingsAndSurvivesSaves() throws {
        let d = TestImages.dir(); touch(d, ["a.jpg"])
        let photo = d.appendingPathComponent("a.jpg")
        #expect(Sidecar.metadata(for: photo) == nil)
        try Sidecar.saveMetadata(LibraryMetadata(rating: 4, flag: .pick, label: .red), for: photo)
        #expect(Sidecar.metadata(for: photo) == LibraryMetadata(rating: 4, flag: .pick, label: .red))
        // a sidecar that only holds metadata reads as "no edits"
        #expect(try Sidecar.load(for: photo) == EditSettings())
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: Sidecar.url(for: photo))) as! [String: Any]
        #expect((json["metadata"] as? [String: Any])?["rating"] as? Int == 4)
        #expect((json["metadata"] as? [String: Any])?["flag"] as? String == "pick")

        // saving edits (as the app and photon-cli do) keeps the metadata
        var s = EditSettings(); s.light.exposure = 0.5
        try Sidecar.save(s, for: photo)
        #expect(Sidecar.metadata(for: photo)?.rating == 4)
        try Sidecar.save(s, snapshots: [Snapshot(name: "one", settings: s)], for: photo)
        #expect(Sidecar.metadata(for: photo)?.label == .red)
        // and resetting the edits keeps the file for the metadata
        try Sidecar.save(EditSettings(), snapshots: [], for: photo)
        #expect(FileManager.default.fileExists(atPath: Sidecar.url(for: photo).path))
        #expect(Sidecar.metadata(for: photo)?.flag == .pick)
        // and metadata changes keep the settings and snapshots
        try Sidecar.save(s, snapshots: [Snapshot(name: "two", settings: s)], for: photo)
        try Sidecar.saveMetadata(LibraryMetadata(rating: 1), for: photo)
        #expect(try Sidecar.load(for: photo) == s)
        #expect(Sidecar.snapshots(for: photo).map(\.name) == ["two"])
    }

    @Test func removingTheLastThingRemovesTheSidecar() throws {
        let d = TestImages.dir(); touch(d, ["a.jpg"])
        let photo = d.appendingPathComponent("a.jpg")
        try Sidecar.saveMetadata(LibraryMetadata(rating: 2), for: photo)
        try Sidecar.saveMetadata(nil, for: photo)
        #expect(!FileManager.default.fileExists(atPath: Sidecar.url(for: photo).path))
        // an explicit "nothing" (overriding XMP) is kept
        try Sidecar.saveMetadata(LibraryMetadata(), for: photo)
        #expect(Sidecar.metadata(for: photo) == LibraryMetadata())
        // nothing to remove creates nothing (and never a virtual copy's sidecar)
        let copy = VirtualCopy.id(for: photo, index: 3)
        try Sidecar.saveMetadata(nil, for: copy)
        #expect(!FileManager.default.fileExists(atPath: Sidecar.url(for: copy).path))
    }

    @Test func aDamagedSidecarIsNeverOverwrittenForMetadata() throws {
        let d = TestImages.dir(); touch(d, ["a.jpg"])
        let photo = d.appendingPathComponent("a.jpg")
        try Data("{ not json".utf8).write(to: Sidecar.url(for: photo))
        #expect(throws: SidecarError.self) { try Sidecar.saveMetadata(LibraryMetadata(rating: 3), for: photo) }
        #expect(try String(contentsOf: Sidecar.url(for: photo), encoding: .utf8) == "{ not json")
    }

    @Test func virtualCopiesHaveTheirOwnMetadata() throws {
        let d = TestImages.dir(); touch(d, ["a.jpg"])
        let photo = d.appendingPathComponent("a.jpg")
        let copy = VirtualCopy.id(for: photo, index: 1)
        try Sidecar.save(EditSettings(), snapshots: [], for: copy)
        try Sidecar.saveMetadata(LibraryMetadata(rating: 5), for: copy)
        try Sidecar.saveMetadata(LibraryMetadata(rating: 1, flag: .reject), for: photo)
        #expect(Sidecar.metadata(for: copy) == LibraryMetadata(rating: 5))
        #expect(Sidecar.metadata(for: photo) == LibraryMetadata(rating: 1, flag: .reject))
    }

    @Test func presetsAndCopySettingsNeverCarryRatings() throws {
        let d = TestImages.dir(); touch(d, ["a.jpg", "b.jpg"])
        let a = d.appendingPathComponent("a.jpg"), b = d.appendingPathComponent("b.jpg")
        var s = EditSettings(); s.light.exposure = 0.8; s.light.contrast = 20
        try Sidecar.save(s, for: a)
        try Sidecar.saveMetadata(LibraryMetadata(rating: 5, flag: .pick, label: .green), for: a)
        try Sidecar.saveMetadata(LibraryMetadata(rating: 1), for: b)
        // what the app reads for Copy Settings / presets is the settings alone
        let loaded = try #require(try Sidecar.load(for: a))
        let encoded = String(decoding: try JSONEncoder().encode(loaded), as: UTF8.self)
        #expect(!encoded.contains("rating") && !encoded.contains("metadata"))
        let preset = Preset(name: "p", from: loaded, groups: Set(PresetGroup.allCases))
        #expect(!String(decoding: try JSONEncoder().encode(preset), as: UTF8.self).contains("\"rating\""))
        // pasting onto b and saving keeps b's own rating
        try Sidecar.save(loaded.pasting(onto: try Sidecar.load(for: b) ?? EditSettings()), for: b)
        try Sidecar.save(preset.apply(to: try Sidecar.load(for: b) ?? EditSettings()), for: b)
        #expect(Sidecar.metadata(for: b) == LibraryMetadata(rating: 1))
        // a snapshot holds settings only
        let snap = Snapshot(name: "x", settings: loaded)
        #expect(!String(decoding: try JSONEncoder().encode(snap), as: UTF8.self).contains("\"flag\""))
    }

    @Test func lenientDecoding() throws {
        let m = try JSONDecoder().decode(LibraryMetadata.self, from: Data(#"{"rating": 9, "flag": "maybe", "label": "teal"}"#.utf8))
        #expect(m == LibraryMetadata(rating: 5))
        let f = try JSONDecoder().decode(LibraryFilter.self, from: Data(#"{"flags": ["pick", "odd"], "rating": 3, "labels": ["red"]}"#.utf8))
        #expect(f.flags == [.pick] && f.rating == 3 && f.ratingOperator == .atLeast && f.labels == [.red])
        let round = try JSONDecoder().decode(LibraryFilter.self, from: JSONEncoder().encode(f))
        #expect(round == f)
    }

    // MARK: Edits

    @Test func editsFollowLightroom() {
        let m = LibraryMetadata(rating: 4, flag: .none, label: .none)
        #expect(LibraryEdit.raiseRating.apply(to: m).rating == 5)
        #expect(LibraryEdit.raiseRating.apply(to: LibraryMetadata(rating: 5)).rating == 5)
        #expect(LibraryEdit.lowerRating.apply(to: LibraryMetadata()).rating == 0)
        #expect(LibraryEdit.rating(7).apply(to: m).rating == 5)
        #expect(LibraryEdit.raiseFlag.apply(to: LibraryMetadata(flag: .reject)).flag == .none)
        #expect(LibraryEdit.raiseFlag.apply(to: m).flag == .pick)
        #expect(LibraryEdit.raiseFlag.apply(to: LibraryMetadata(flag: .pick)).flag == .pick)
        #expect(LibraryEdit.lowerFlag.apply(to: LibraryMetadata(flag: .pick)).flag == .none)
        #expect(LibraryEdit.lowerFlag.apply(to: m).flag == .reject)
        #expect(LibraryEdit.togglePick.apply(to: m).flag == .pick)
        #expect(LibraryEdit.togglePick.apply(to: LibraryMetadata(flag: .pick)).flag == .none)
        #expect(LibraryEdit.togglePick.apply(to: LibraryMetadata(flag: .reject)).flag == .pick)
        // 6–9 toggle: off only when every target already has that label
        let red = LibraryMetadata(label: .red), blue = LibraryMetadata(label: .blue)
        #expect(LibraryEdit.toggleLabel(.red).apply(to: red, all: [red, red]).label == .none)
        #expect(LibraryEdit.toggleLabel(.red).apply(to: red, all: [red, blue]).label == .red)
        #expect(LibraryEdit.toggleLabel(.red).apply(to: blue).label == .red)
        // the edit leaves the rest alone
        let full = LibraryMetadata(rating: 3, flag: .pick, label: .yellow)
        #expect(LibraryEdit.rating(1).apply(to: full) == LibraryMetadata(rating: 1, flag: .pick, label: .yellow))
    }

    @Test func keysFollowLightroom() {
        #expect(LibraryEdit.forKey(29) == .rating(0) && LibraryEdit.forKey(20) == .rating(3) && LibraryEdit.forKey(23) == .rating(5))
        #expect(LibraryEdit.forKey(85) == .rating(3))                             // keypad 3
        #expect(LibraryEdit.forKey(22) == .toggleLabel(.red) && LibraryEdit.forKey(26) == .toggleLabel(.yellow))
        #expect(LibraryEdit.forKey(28) == .toggleLabel(.green) && LibraryEdit.forKey(25) == .toggleLabel(.blue))
        #expect(LibraryEdit.forKey(30) == .raiseRating && LibraryEdit.forKey(33) == .lowerRating)
        #expect(LibraryEdit.forKey(35) == .flag(.pick) && LibraryEdit.forKey(7) == .flag(.reject) && LibraryEdit.forKey(32) == .flag(.none))
        #expect(LibraryEdit.forKey(50) == .togglePick)
        #expect(LibraryEdit.forKey(126, command: true) == .raiseFlag && LibraryEdit.forKey(125, command: true) == .lowerFlag)
        #expect(LibraryEdit.forKey(20, command: true) == nil)                     // ⌘3 isn't a rating
        // the tool in use keeps its keys
        #expect(LibraryEdit.forKey(30, brushSizing: true) == nil && LibraryEdit.forKey(7, maskPainting: true) == nil)
        #expect(LibraryEdit.forKey(11) == nil)                                    // B: a tool
        #expect(LibraryEdit.raiseRating.repeats && !LibraryEdit.togglePick.repeats && !LibraryEdit.rating(2).repeats)
    }

    @Test func aKeyActsOnTheWholeSelection() {
        let selection = [LibraryMetadata(rating: 1, label: .red), LibraryMetadata(rating: 4, flag: .reject), LibraryMetadata(label: .red)]
        #expect(LibraryEdit.rating(3).apply(toAll: selection).map(\.rating) == [3, 3, 3])
        #expect(LibraryEdit.raiseRating.apply(toAll: selection).map(\.rating) == [2, 5, 1])
        #expect(LibraryEdit.flag(.pick).apply(toAll: selection).allSatisfy { $0.flag == .pick })
        // 6 on a mixed selection sets red everywhere; on an all-red one it clears
        let red = LibraryEdit.toggleLabel(.red).apply(toAll: selection)
        #expect(red.allSatisfy { $0.label == .red })
        #expect(LibraryEdit.toggleLabel(.red).apply(toAll: red).allSatisfy { $0.label == .none })
        // the rest of each photo's metadata stays its own
        #expect(red.map(\.rating) == [1, 4, 0] && red[1].flag == .reject)
    }

    @Test func toastMessages() {
        #expect(LibraryEdit.rating(3).message(result: LibraryMetadata(rating: 3), count: 1) == "Rating set to 3 stars")
        #expect(LibraryEdit.raiseRating.message(result: LibraryMetadata(rating: 1), count: 1) == "Rating set to 1 star")
        #expect(LibraryEdit.rating(0).message(result: LibraryMetadata(), count: 1) == "Rating removed")
        #expect(LibraryEdit.flag(.pick).message(result: LibraryMetadata(flag: .pick), count: 1) == "Flag as Pick")
        #expect(LibraryEdit.flag(.reject).message(result: LibraryMetadata(flag: .reject), count: 4) == "Flag as Rejected (4 photos)")
        #expect(LibraryEdit.toggleLabel(.red).message(result: LibraryMetadata(label: .red), count: 1) == "Color label set to Red")
    }

    // MARK: Filter

    private let raw = PhotoItem(master: URL(fileURLWithPath: "/p/IMG_1.CR3"), companion: URL(fileURLWithPath: "/p/IMG_1.JPG"))
    private let jpeg = PhotoItem(master: URL(fileURLWithPath: "/p/beach.jpg"))
    private var copy: PhotoItem { jpeg.virtualCopy(2) }

    @Test func emptyFilterMatchesEverything() {
        let f = LibraryFilter()
        #expect(!f.hasCriteria)
        #expect(f.matches(raw, LibraryMetadata()) && f.matches(jpeg, LibraryMetadata(rating: 5, flag: .reject, label: .purple)))
    }

    @Test func flagCriterion() {
        let picks = LibraryFilter(flags: [.pick])
        #expect(picks.matches(jpeg, LibraryMetadata(flag: .pick)))
        #expect(!picks.matches(jpeg, LibraryMetadata()))
        #expect(!picks.matches(jpeg, LibraryMetadata(flag: .reject)))
        let unflaggedOrPick = LibraryFilter(flags: [.none, .pick])
        #expect(unflaggedOrPick.matches(jpeg, LibraryMetadata()) && unflaggedOrPick.matches(jpeg, LibraryMetadata(flag: .pick)))
        #expect(!unflaggedOrPick.matches(jpeg, LibraryMetadata(flag: .reject)))
        #expect(LibraryFilter(flags: [.reject]).matches(jpeg, LibraryMetadata(flag: .reject)))
    }

    @Test func ratingCriterion() {
        let atLeast3 = LibraryFilter(rating: 3)
        #expect(atLeast3.matches(jpeg, LibraryMetadata(rating: 3)) && atLeast3.matches(jpeg, LibraryMetadata(rating: 5)))
        #expect(!atLeast3.matches(jpeg, LibraryMetadata(rating: 2)))
        let atMost2 = LibraryFilter(rating: 2, ratingOperator: .atMost)
        #expect(atMost2.matches(jpeg, LibraryMetadata()) && atMost2.matches(jpeg, LibraryMetadata(rating: 2)))
        #expect(!atMost2.matches(jpeg, LibraryMetadata(rating: 3)))
        let unrated = LibraryFilter(rating: 0, ratingOperator: .exactly)
        #expect(unrated.matches(jpeg, LibraryMetadata()) && !unrated.matches(jpeg, LibraryMetadata(rating: 1)))
        #expect(LibraryFilter.parseRating(">=3")! == (.atLeast, 3))
        #expect(LibraryFilter.parseRating("≤ 2")! == (.atMost, 2))
        #expect(LibraryFilter.parseRating("=5")! == (.exactly, 5))
        #expect(LibraryFilter.parseRating("==0")! == (.exactly, 0))
        #expect(LibraryFilter.parseRating("4")! == (.atLeast, 4))
        #expect(LibraryFilter.parseRating(">=6") == nil && LibraryFilter.parseRating("lots") == nil)
    }

    @Test func labelCriterion() {
        let redOrBlue = LibraryFilter(labels: [.red, .blue])
        #expect(redOrBlue.matches(jpeg, LibraryMetadata(label: .red)) && redOrBlue.matches(jpeg, LibraryMetadata(label: .blue)))
        #expect(!redOrBlue.matches(jpeg, LibraryMetadata(label: .green)) && !redOrBlue.matches(jpeg, LibraryMetadata()))
        let none = LibraryFilter(labels: [.none])
        #expect(none.matches(jpeg, LibraryMetadata()) && !none.matches(jpeg, LibraryMetadata(label: .purple)))
    }

    @Test func kindAndTextCriteria() {
        #expect(PhotoKind.of(raw) == [.raw] && PhotoKind.of(jpeg) == [.jpeg] && PhotoKind.of(copy) == [.jpeg, .virtualCopy])
        let raws = LibraryFilter(kinds: [.raw])
        #expect(raws.matches(raw, LibraryMetadata()) && !raws.matches(jpeg, LibraryMetadata()))
        let copies = LibraryFilter(kinds: [.virtualCopy])
        #expect(copies.matches(copy, LibraryMetadata()) && !copies.matches(jpeg, LibraryMetadata()))
        #expect(LibraryFilter(kinds: [.document]).matches(LibraryMetadata(), kinds: [.document], names: ["x.photon"]))
        // file name text: either half of a pair, the copy label, any case
        #expect(LibraryFilter(text: "img_1").matches(raw, LibraryMetadata()))
        #expect(LibraryFilter(text: ".jpg").matches(raw, LibraryMetadata()))
        #expect(LibraryFilter(text: "copy 2").matches(copy, LibraryMetadata()))
        #expect(!LibraryFilter(text: "beach").matches(raw, LibraryMetadata()))
        #expect(!LibraryFilter(text: "  ").hasCriteria)
    }

    @Test func criteriaCombine() {
        let f = LibraryFilter(flags: [.pick], rating: 3, labels: [.red], kinds: [.raw], text: "IMG")
        #expect(f.hasCriteria)
        let good = LibraryMetadata(rating: 4, flag: .pick, label: .red)
        #expect(f.matches(raw, good))
        #expect(!f.matches(jpeg, good))                                         // kind
        #expect(!f.matches(raw, LibraryMetadata(rating: 2, flag: .pick, label: .red)))
        #expect(!f.matches(raw, LibraryMetadata(rating: 4, flag: .none, label: .red)))
        #expect(!f.matches(raw, LibraryMetadata(rating: 4, flag: .pick, label: .blue)))
        #expect(f.summary == "Pick, ≥ 3 stars, Red, RAW, “IMG”")
    }

    // MARK: XMP

    @Test func readsRatingAndLabelFromAnXMPSidecar() throws {
        let d = TestImages.dir(); touch(d, ["IMG_1.CR3"])
        let raw = d.appendingPathComponent("IMG_1.CR3")
        #expect(LibraryMetadataXMP.read(raw) == nil)
        try Self.lightroomXMP(rating: 3, label: "Red").write(to: d.appendingPathComponent("IMG_1.xmp"), atomically: true, encoding: .utf8)
        #expect(LibraryMetadataXMP.read(raw) == LibraryMetadata(rating: 3, label: .red))
        // Bridge's reject
        try Self.lightroomXMP(rating: -1, label: nil).write(to: d.appendingPathComponent("IMG_1.xmp"), atomically: true, encoding: .utf8)
        #expect(LibraryMetadataXMP.read(raw) == LibraryMetadata(flag: .reject))
    }

    @Test func readsRatingEmbeddedInAJPEG() throws {
        let d = TestImages.dir()
        let url = d.appendingPathComponent("rated.jpg")
        let meta = CGImageMetadataCreateMutable()
        #expect(CGImageMetadataSetValueWithPath(meta, nil, "xmp:Rating" as CFString, "4" as CFString))
        #expect(CGImageMetadataSetValueWithPath(meta, nil, "xmp:Label" as CFString, "Green" as CFString))
        let dest = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImageAndMetadata(dest, TestImages.cgImage(16, 16) { _, _ in (100, 120, 140) }, meta, nil)
        #expect(CGImageDestinationFinalize(dest))
        #expect(LibraryMetadataXMP.read(url) == LibraryMetadata(rating: 4, label: .green))
        // a plain JPEG has none
        let plain = d.appendingPathComponent("plain.jpg")
        TestImages.write(TestImages.cgImage(8, 8) { _, _ in (1, 2, 3) }, to: plain, type: .jpeg)
        #expect(LibraryMetadataXMP.read(plain) == nil)
    }

    @Test func writesOnlyIntoAnExistingRAWSidecar() throws {
        let d = TestImages.dir(); touch(d, ["IMG_2.ARW", "IMG_3.ARW", "pic.jpg"])
        let raw = d.appendingPathComponent("IMG_2.ARW")
        // no .xmp: nothing is created
        #expect(try LibraryMetadataXMP.write(LibraryMetadata(rating: 2), toSidecarOf: d.appendingPathComponent("IMG_3.ARW")) == false)
        #expect(try LibraryMetadataXMP.write(LibraryMetadata(rating: 2), toSidecarOf: d.appendingPathComponent("pic.jpg")) == false)
        #expect((try FileManager.default.contentsOfDirectory(atPath: d.path)).filter { $0.hasSuffix(".xmp") }.isEmpty)

        let xmp = d.appendingPathComponent("IMG_2.xmp")
        let original = Self.lightroomXMP(rating: 1, label: nil)
        try original.write(to: xmp, atomically: true, encoding: .utf8)
        #expect(try LibraryMetadataXMP.write(LibraryMetadata(rating: 5, label: .purple), toSidecarOf: raw))
        #expect(LibraryMetadataXMP.read(raw) == LibraryMetadata(rating: 5, label: .purple))
        let text = try String(contentsOf: xmp, encoding: .utf8)
        #expect(text.contains("crs:Exposure2012=\"+0.50\""))                    // Lightroom's develop settings stay
        #expect(try LibraryMetadataXMP.write(LibraryMetadata(rating: 0), toSidecarOf: raw))
        #expect(LibraryMetadataXMP.read(raw) == LibraryMetadata(rating: 0))
        #expect(!(try String(contentsOf: xmp, encoding: .utf8)).contains("xmp:Label"))
        // already equal: untouched
        #expect(try LibraryMetadataXMP.write(LibraryMetadata(rating: 0), toSidecarOf: raw) == false)
    }

    @Test func addsTheXMPNamespaceWhenMissing() throws {
        let packet = """
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
        <rdf:Description rdf:about="" xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/" crs:Version="15.0"/>
        </rdf:RDF></x:xmpmeta>
        """
        let out = try #require(LibraryMetadataXMP.updating(packet, rating: 3, label: .yellow))
        #expect(LibraryMetadataXMP.parse(xmp: Data(out.utf8)) == LibraryMetadata(rating: 3, label: .yellow))
        // element form is changed in place
        let elements = """
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
        <rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/"><xmp:Rating>2</xmp:Rating><xmp:Label>Blue</xmp:Label></rdf:Description>
        </rdf:RDF></x:xmpmeta>
        """
        let e = try #require(LibraryMetadataXMP.updating(elements, rating: 4, label: .none))
        #expect(LibraryMetadataXMP.parse(xmp: Data(e.utf8)) == LibraryMetadata(rating: 4))
    }

    static func lightroomXMP(rating: Int, label: String?) -> String {
        """
        <x:xmpmeta xmlns:x="adobe:ns:meta/" x:xmptk="Adobe XMP Core 7.0-c000 1.000000, 0000/00/00-00:00:00        ">
         <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
          <rdf:Description rdf:about=""
            xmlns:xmp="http://ns.adobe.com/xap/1.0/"
            xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/"
           xmp:Rating="\(rating)"\(label.map { "\n       xmp:Label=\"\($0)\"" } ?? "")
           crs:Exposure2012="+0.50">
          </rdf:Description>
         </rdf:RDF>
        </x:xmpmeta>
        """
    }
}
