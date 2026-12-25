import Foundation
import Testing
@testable import PhotonAgent
@testable import PhotonCore

@Suite struct ImportToolsTests {
    init() { _ = Sandbox.ready }

    final class Box: @unchecked Sendable { var out: [String] = []; var err: [String] = [] }

    private func cli(_ argv: [String], _ box: Box) async -> Int32 {
        await CLI.run(argv, print: { box.out.append($0) }, error: { box.err.append($0) })
    }

    private func files(_ d: URL) -> [String] {
        ((try? FileManager.default.subpathsOfDirectory(atPath: d.path)) ?? []).filter { !$0.hasPrefix(".") }.sorted()
    }

    /// A card with a RAW+JPEG pair, a JPEG and a subfolder photo.
    private func card() -> URL {
        let c = Sandbox.dir()
        FileManager.default.createFile(atPath: c.appendingPathComponent("DSC1.ARW").path, contents: Data(repeating: 7, count: 200))
        Sandbox.photo(c, "DSC1.JPG"); Sandbox.photo(c, "DSC2.JPG")
        let sub = c.appendingPathComponent("100MSDCF")
        try! FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        Sandbox.photo(sub, "DSC3.JPG")
        return c
    }

    @Test func listsWithoutCopyingThenCopiesRAWOnly() async throws {
        let c = card(), box = Box()
        let before = files(c)
        #expect(await cli(["import", c.path], box) == 0, "\(box.err)")
        let list = try JSON.parse(box.out.last!)
        #expect(list["count"]?.number == 2)
        let pair = try #require(list["photos"]?.array?.first { $0["name"]?.string == "DSC1.ARW" })
        #expect(pair["raw"] == true && pair["partner"]?.string?.hasSuffix("DSC1.JPG") == true)
        #expect(await cli(["import", c.path, "--subfolders"], box) == 0)
        #expect(try JSON.parse(box.out.last!)["count"]?.number == 3)

        // dry run: the plan, nothing written
        let dest = Sandbox.dir().appendingPathComponent("Shoots")
        #expect(await cli(["import", c.path, "--to", dest.path, "--dry-run"], box) == 0, "\(box.err)")
        #expect(try JSON.parse(box.out.last!)["copies"]?.array?.count == 2)
        #expect(!FileManager.default.fileExists(atPath: dest.path))

        // only one photo, RAW only
        #expect(await cli(["import", c.path, "--to", dest.path, "--only", "DSC1"], box) == 0, "\(box.err)")
        let r = try JSON.parse(box.out.last!)
        #expect(r["imported"]?.array?.compactMap(\.string) == [dest.appendingPathComponent("DSC1.ARW").path])
        #expect(files(dest) == ["DSC1.ARW"])
        // again: a suspected duplicate, skipped; with the JPEG asked for and duplicates allowed, a new name
        #expect(await cli(["import", c.path, "--to", dest.path, "--only", "DSC1"], box) == 0)
        #expect(try JSON.parse(box.out.last!)["duplicates"]?.array?.count == 1)
        #expect(await cli(["import", c.path, "--to", dest.path, "--only", "DSC1", "--with-jpeg", "--allow-duplicates"], box) == 0)
        #expect(files(dest) == ["DSC1-2.ARW", "DSC1-2.JPG", "DSC1.ARW"])
        #expect(files(c) == before)                                  // the card is untouched
        #expect(await cli(["import", c.path, "--only", "nope"], box) != 0)
    }

    @Test func applyDuringImport() async throws {
        let c = card(), dest = Sandbox.dir().appendingPathComponent("in"), box = Box()
        #expect(await cli(["metadata-presets", "--save", "Listings", "--creator", "A. Sample", "--keywords", "listing"], box) == 0, "\(box.err)")
        #expect(await cli(["import", c.path, "--keywords", "harbour"], box) != 0)                      // nothing is copied: nowhere to put them
        #expect(await cli(["import", c.path, "--to", dest.path, "--metadata-preset", "Nope"], box) != 0)
        #expect(!FileManager.default.fileExists(atPath: dest.path))
        let look = try #require(Preset.builtIns.first { $0.apply(to: EditSettings()) != EditSettings() })
        #expect(await cli(["import", c.path, "--to", dest.path, "--metadata-preset", "listings", "--keywords", "Places > Harbour", "--preset", look.name], box) == 0, "\(box.err)")
        let r = try JSON.parse(box.out.last!)
        #expect(r["count"]?.number == 2 && r["notApplied"]?.array?.isEmpty == true)
        for u in (r["imported"]?.array ?? []).compactMap(\.string).map({ URL(fileURLWithPath: $0) }) {
            let m = try #require(Sidecar.metadata(for: u))
            #expect(m.keywords == ["listing", "Harbour"] && m.texts.creator == "A. Sample", "\(m.keywords)")
            #expect(Sidecar.peek(for: u).map { $0 != EditSettings() } == true)
        }
        #expect(KeywordStore().load().tags.contains { $0.name == "Harbour" && $0.parent == "Places" })

        // on photos already there
        let d = Sandbox.dir(), p = Sandbox.photo(d, "a.jpg").path
        #expect(await cli(["texts", p, "--preset", "Listings", "--title", "x"], box) != 0)
        #expect(await cli(["texts", p, "--preset", "Listings"], box) == 0, "\(box.err)")
        let m = Sidecar.metadata(for: URL(fileURLWithPath: p))
        #expect(m?.texts == PhotoTexts(creator: "A. Sample") && m?.keywords == ["listing"])
    }

    @Test func mcpImportsByDate() async throws {
        let c = card(), dest = Sandbox.dir()
        let r = try await Sandbox.call("photon_import", ["source": .array([.string(c.path)]), "to": .string(dest.path),
                                                          "subfolders": true, "by_date": true, "with_jpeg": true])
        #expect(r["count"]?.number == 3 && r["failed"]?.array?.isEmpty == true)
        // Sandbox photos carry no EXIF date: they go by the file's date
        let day = PhotoImporter.dateFolder(PhotoImporter.candidate(PhotoItem(master: c.appendingPathComponent("DSC2.JPG"))).date)
        #expect(files(dest).filter { $0.contains(".") } == ["DSC1.ARW", "DSC1.JPG", "DSC2.JPG", "DSC3.JPG"].map { "\(day)/\($0)" })
        // the copies are ready for the other tools
        let first = try #require(r["imported"]?.array?.first?.string)
        _ = try await Sandbox.call("set_settings", ["photo": .string(first), "set": .array(["exposure=0.5"])])
        #expect(try Sidecar.load(for: URL(fileURLWithPath: first))?.light.exposure == 0.5)
    }

    @Test func copiesSidecarsAndCanTreatJPEGsAsSeparatePhotos() async throws {
        let c = card(), box = Box()
        let xmp = #"<x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"><rdf:Description rdf:about="" xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/" crs:Exposure2012="+1.25"/></rdf:RDF></x:xmpmeta>"#
        FileManager.default.createFile(atPath: c.appendingPathComponent("DSC1.xmp").path, contents: Data(xmp.utf8))
        #expect(await cli(["import", c.path, "--separate-jpegs", "true"], box) == 0, "\(box.err)")
        #expect(try JSON.parse(box.out.last!)["count"]?.number == 3)
        let dest = Sandbox.dir().appendingPathComponent("Shoots")
        #expect(await cli(["import", c.path, "--to", dest.path, "--only", "DSC1"], box) == 0, "\(box.err)")
        let r = try JSON.parse(box.out.last!)
        #expect(r["sidecars"]?.array?.compactMap(\.string) == [dest.appendingPathComponent("DSC1.xmp").path])
        #expect(files(dest) == ["DSC1.ARW", "DSC1.xmp"])
        // the copy opens with the develop settings Lightroom left in its .xmp
        #expect(await cli(["info", dest.appendingPathComponent("DSC1.ARW").path], box) == 0, "\(box.err)")
        #expect(box.out.last?.contains("1.25") == true, "\(box.out.last ?? "")")
    }
}
