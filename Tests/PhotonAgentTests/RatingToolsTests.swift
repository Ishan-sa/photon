import Foundation
import ImageIO
import Testing
@testable import PhotonAgent
@testable import PhotonCore

@Suite struct RatingToolsTests {
    init() { _ = Sandbox.ready }

    final class Box: @unchecked Sendable { var out: [String] = []; var err: [String] = [] }

    private func cli(_ argv: [String], _ box: Box) async -> Int32 {
        await CLI.run(argv, print: { box.out.append($0) }, error: { box.err.append($0) })
    }

    @Test func commandLinePutsTheValueLast() throws {
        let (t, a) = try CLI.parse(["rate", "a.jpg", "b.jpg", "4"])
        #expect(t.name == "photon_rate" && a["photos"] == ["a.jpg", "b.jpg", "4"])
        let (f, _) = try CLI.parse(["flag", "a.jpg", "pick"])
        #expect(f.name == "photon_flag")
        let (l, _) = try CLI.parse(["label", "a.jpg", "red"])
        #expect(l.name == "photon_label")
        let (list, la) = try CLI.parse(["list", "/x", "--rating", ">=3", "--flag", "pick", "--label", "red,blue", "--kind", "raw"])
        #expect(list.name == "list_photos" && la["rating"] == ">=3" && la["flag"] == ["pick"] && la["label"] == ["red,blue"])
    }

    @Test func cliRoundTrip() async throws {
        let d = Sandbox.dir()
        let a = Sandbox.photo(d, "a.jpg"), b = Sandbox.photo(d, "b.jpg"), c = Sandbox.photo(d, "c.jpg")
        let box = Box()
        #expect(await cli(["rate", a.path, b.path, "4"], box) == 0)
        #expect(try JSON.parse(box.out.last!)["count"] == 2)
        #expect(await cli(["flag", a.path, "pick"], box) == 0)
        #expect(await cli(["flag", b.path, "reject"], box) == 0)
        #expect(await cli(["label", a.path, "red"], box) == 0)
        #expect(await cli(["rate", c.path, "1"], box) == 0)
        #expect(Sidecar.metadata(for: a) == LibraryMetadata(rating: 4, flag: .pick, label: .red))
        #expect(Sidecar.metadata(for: b) == LibraryMetadata(rating: 4, flag: .reject))
        // ratings never become edits
        #expect(try Sidecar.load(for: a) == EditSettings())

        #expect(await cli(["list", d.path, "--rating", ">=3", "--flag", "pick"], box) == 0)
        var j = try JSON.parse(box.out.last!)
        #expect(j["count"] == 1 && j["total"] == 3)
        #expect(j["photos"]?.array?.first?["name"] == "a.jpg" && j["photos"]?.array?.first?["rating"] == 4 && j["photos"]?.array?.first?["label"] == "red")
        #expect(await cli(["list", d.path, "--rating", "<=1"], box) == 0)
        j = try JSON.parse(box.out.last!)
        #expect(j["photos"]?.array?.compactMap { $0["name"]?.string } == ["c.jpg"])
        #expect(await cli(["list", d.path, "--flag", "pick,reject"], box) == 0)
        #expect(try JSON.parse(box.out.last!)["count"] == 2)
        #expect(await cli(["list", d.path, "--label", "none", "--text", "B"], box) == 0)
        #expect(try JSON.parse(box.out.last!)["photos"]?.array?.compactMap { $0["name"]?.string } == ["b.jpg"])
        // no filter: every photo, with its metadata
        #expect(await cli(["list", d.path], box) == 0)
        j = try JSON.parse(box.out.last!)
        #expect(j["count"] == 3 && j["filter"] == nil)
        #expect(j["photos"]?.array?.dropFirst().first?["flag"] == "reject")

        // clearing everything takes the metadata (and the sidecar) away again
        #expect(await cli(["rate", c.path, "0"], box) == 0)
        #expect(Sidecar.metadata(for: c) == nil)
        #expect(!FileManager.default.fileExists(atPath: Sidecar.url(for: c).path))
    }

    @Test func badValuesAreRefused() async throws {
        let d = Sandbox.dir(), a = Sandbox.photo(d, "a.jpg")
        let box = Box()
        #expect(await cli(["rate", a.path, "7"], box) == 1)
        #expect(await cli(["rate", a.path], box) == 1)
        #expect(await cli(["flag", a.path, "maybe"], box) == 1)
        #expect(await cli(["label", a.path, "teal"], box) == 1)
        #expect(await cli(["list", d.path, "--rating", "lots"], box) == 1)
        #expect(await cli(["list", d.path, "--flag", "starred"], box) == 1)
        #expect(Sidecar.metadata(for: a) == nil)
    }

    @Test func mcpToolsAndVirtualCopies() async throws {
        let d = Sandbox.dir(), a = Sandbox.photo(d, "a.jpg")
        _ = try await Sandbox.call("create_copy", ["photo": .string(a.path)])
        let copy = VirtualCopy.id(for: a, index: 1)
        var r = try await Sandbox.call("photon_rate", ["photos": .array([.string(copy.path)]), "rating": 5])
        #expect(r["photos"]?.array?.first?["rating"] == 5)
        r = try await Sandbox.call("photon_flag", ["photos": .string(a.path), "flag": "reject"])
        r = try await Sandbox.call("photon_label", ["photos": .array([.string(a.path), .string(copy.path)]), "label": "yellow"])
        #expect(r["count"] == 2)
        #expect(Sidecar.metadata(for: copy) == LibraryMetadata(rating: 5, label: .yellow))
        #expect(Sidecar.metadata(for: a) == LibraryMetadata(flag: .reject, label: .yellow))
        let list = try await Sandbox.call("list_photos", ["folder": .string(d.path), "kind": "virtualCopy"])
        #expect(list["count"] == 1 && list["photos"]?.array?.first?["copy"] == 1 && list["photos"]?.array?.first?["rating"] == 5)
        // the copy's own settings are untouched
        #expect(try Sidecar.load(for: copy) == EditSettings())
    }

    @Test func xmpRatingsShowAndAreWrittenBackOnlyWhereTheyExist() async throws {
        let d = Sandbox.dir()
        let raw = d.appendingPathComponent("IMG_9.CR3")
        FileManager.default.createFile(atPath: raw.path, contents: Data([0]))
        let xmp = d.appendingPathComponent("IMG_9.xmp")
        try """
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
         <rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmp:Rating="2" xmp:Label="Blue"/>
        </rdf:RDF></x:xmpmeta>
        """.write(to: xmp, atomically: true, encoding: .utf8)
        var list = try await Sandbox.call("list_photos", ["folder": .string(d.path)])
        #expect(list["photos"]?.array?.first?["rating"] == 2 && list["photos"]?.array?.first?["label"] == "blue" && list["photos"]?.array?.first?["metadataFrom"] == "xmp")
        list = try await Sandbox.call("list_photos", ["folder": .string(d.path), "rating": ">=2", "label": "blue"])
        #expect(list["count"] == 1)

        // rating it keeps the XMP label and writes both to the existing .xmp
        let r = try await Sandbox.call("photon_rate", ["photos": .string(raw.path), "rating": 4])
        #expect(r["photos"]?.array?.first?["xmp"]?.string == xmp.path)
        #expect(Sidecar.metadata(for: raw) == LibraryMetadata(rating: 4, label: .blue))
        #expect(LibraryMetadataXMP.read(raw) == LibraryMetadata(rating: 4, label: .blue))
        // cleared: the .xmp is cleared too, so nothing is left in the sidecar
        _ = try await Sandbox.call("photon_label", ["photos": .string(raw.path), "label": "none"])
        _ = try await Sandbox.call("photon_rate", ["photos": .string(raw.path), "rating": 0])
        #expect(Sidecar.metadata(for: raw) == nil)
        #expect(LibraryMetadataXMP.read(raw) == LibraryMetadata())
        list = try await Sandbox.call("list_photos", ["folder": .string(d.path)])
        #expect(list["photos"]?.array?.first?["rating"] == 0)

        // XMP inside a JPEG isn't written: clearing in Photon is kept in the sidecar so it wins
        let rated = d.appendingPathComponent("rated.jpg")
        let meta = CGImageMetadataCreateMutable()
        _ = CGImageMetadataSetValueWithPath(meta, nil, "xmp:Rating" as CFString, "3" as CFString)
        let src = CGImageSourceCreateWithURL(Sandbox.photo(d, "plain.jpg") as CFURL, nil)!
        let dest = CGImageDestinationCreateWithURL(rated as CFURL, "public.jpeg" as CFString, 1, nil)!
        CGImageDestinationAddImageAndMetadata(dest, CGImageSourceCreateImageAtIndex(src, 0, nil)!, meta, nil)
        #expect(CGImageDestinationFinalize(dest))
        list = try await Sandbox.call("list_photos", ["folder": .string(d.path), "text": "rated"])
        #expect(list["photos"]?.array?.first?["rating"] == 3 && list["photos"]?.array?.first?["metadataFrom"] == "xmp")
        _ = try await Sandbox.call("photon_rate", ["photos": .string(rated.path), "rating": 0])
        #expect(Sidecar.metadata(for: rated) == LibraryMetadata())
        list = try await Sandbox.call("list_photos", ["folder": .string(d.path), "text": "rated"])
        #expect(list["photos"]?.array?.first?["rating"] == 0 && list["photos"]?.array?.first?["metadataFrom"] == "photon")

        // a JPEG never gets an .xmp made for it
        let jpg = Sandbox.photo(d, "j.jpg")
        _ = try await Sandbox.call("photon_rate", ["photos": .string(jpg.path), "rating": 3])
        #expect(!FileManager.default.fileExists(atPath: d.appendingPathComponent("j.xmp").path))
    }
}
