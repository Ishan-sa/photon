import Foundation
import Testing
@testable import PhotonAgent
@testable import PhotonCore

/// photon-cli lightroom-catalog and texts, and their MCP tools, on a catalog made here.
/// (The library folder is shared with the other suites, whose smart collections look in it: these photos have names of their own.)
@Suite(.serialized) struct LightroomCatalogToolsTests {
    init() { _ = Sandbox.ready }

    final class Box: @unchecked Sendable { var out: [String] = []; var err: [String] = [] }
    private func cli(_ argv: [String], _ box: Box) async -> Int32 { await CLI.run(argv, print: { box.out.append($0) }, error: { box.err.append($0) }) }

    @Test func inspectThenImport() async throws {
        let d = Sandbox.dir(), photos = d.appendingPathComponent("Shoots/May", isDirectory: true)
        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
        let a = Sandbox.photo(photos, "harbour.jpg")
        let c = try LightroomSampleCatalog(d.appendingPathComponent("Sample.lrcat"))
        let f = try c.folder(try c.root(path: "/Volumes/No Such Disk/Shoots/May/"))
        let i = try c.photo(f, "harbour.jpg", rating: 4, develop: "Exposure2012 = 0.5, PointColors = { \"x\" }", size: (96, 64))
        let name = "Best \(UUID().uuidString.prefix(6))"
        try c.collection(name, images: [i])
        c.close()
        let box = Box()
        #expect(await cli(["lightroom-catalog", "inspect", c.url.path], box) == 0, "\(box.err)")
        var r = try JSON.parse(box.out.last!)
        #expect(r["dryRun"] == true && r["missingPhotos"] == 1 && r["library"]?["collections"] == 1)
        #expect(r["missingFolders"]?.array?.first?["driveNotConnected"]?.string == "No Such Disk")
        #expect(CollectionStore().load().find(name) == nil)

        // moved names a folder the catalog's folders are in; without write_sidecars the photo folder is left alone
        let moved = "/Volumes/No Such Disk=\(d.path)"
        // --dry-run on an import writes nothing, sidecars asked for or not
        #expect(await cli(["lightroom-catalog", "import", c.url.path, "--write-sidecars", "--dry-run", "--moved", moved], box) == 0, "\(box.err)")
        #expect(try JSON.parse(box.out.last ?? "")["dryRun"]?.bool == true)
        #expect(try FileManager.default.contentsOfDirectory(atPath: photos.path) == ["harbour.jpg"])
        #expect(CollectionStore().load().find(name) == nil)
        #expect(await cli(["lightroom-catalog", "import", c.url.path, "--moved", moved], box) == 0, "\(box.err)")
        r = try JSON.parse(box.out.last!)
        #expect(r["missingPhotos"] == 0 && r["besidePhotos"] == nil && r["note"] != nil)
        #expect(CollectionStore().load().find(name)?.photos == [CollectionLibrary.key(a)])
        #expect(try FileManager.default.contentsOfDirectory(atPath: photos.path) == ["harbour.jpg"])

        let out = try await Sandbox.call("photon_lightroom_catalog", ["action": "import", "catalog": .string(c.url.path), "write_sidecars": true, "moved": .array([.string(moved)])])
        #expect(out["besidePhotos"]?["files"] == 1 && out["besidePhotos"]?["edited"] == 1)
        #expect(out["notBroughtOver"]?.array?.contains { $0["name"]?.string == "Point Color" } == true)
        #expect(Sidecar.metadata(for: a)?.rating == 4)
        #expect(try Sidecar.load(for: a)?.light.exposure == 0.5)
    }

    @Test func publishServices() async throws {
        let d = Sandbox.dir(), site = d.appendingPathComponent("Site", isDirectory: true)
        try FileManager.default.createDirectory(at: site.appendingPathComponent("Homes"), withIntermediateDirectories: true)
        let a = Sandbox.photo(d, "harbour.jpg"), name = "Site \(UUID().uuidString.prefix(6))"
        try FileManager.default.copyItem(at: a, to: site.appendingPathComponent("Homes/harbour.jpg"))
        let c = try LightroomSampleCatalog(d.appendingPathComponent("Sample.lrcat"))
        let i = try c.photo(try c.folder(try c.root(d)), "harbour.jpg", size: (96, 64))
        let s = try c.publishService(name, "exportServiceProvider = \"com.adobe.ag.export.file\", export_destinationPathPrefix = \"\(site.path)\", format = \"JPEG\",")
        try c.published("Homes", in: s, images: [i], files: [i: site.appendingPathComponent("Homes/harbour.jpg").path])
        c.close()
        let box = Box()
        #expect(await cli(["lightroom-catalog", "import", c.url.path, "--without", "publish_services"], box) == 0, "\(box.err)")
        #expect(PublishStore().load().find(name) == nil)
        #expect(await cli(["lightroom-catalog", "import", c.url.path, "--only", "publish_services"], box) == 0, "\(box.err)")
        let r = try JSON.parse(box.out.last!)
        #expect(r["library"]?["publishServices"] == 1 && r["library"]?["publishedFolders"] == 1 && r["library"]?["alreadyPublished"] == 1)
        #expect(PublishStore().load().find(name)?.folders.find("Homes")?.photos == [CollectionLibrary.key(a)])
    }

    @Test func partsAndMistakes() async throws {
        let d = Sandbox.dir()
        let a = Sandbox.photo(d, "harbour.jpg")
        let c = try LightroomSampleCatalog(d.appendingPathComponent("Sample.lrcat"))
        try c.photo(try c.folder(try c.root(d)), "harbour.jpg", rating: 4, develop: "Exposure2012 = 0.5", size: (96, 64))
        c.close()
        let box = Box()
        #expect(await cli(["lightroom-catalog", "import", c.url.path, "--write-sidecars", "--only", "marks"], box) == 0, "\(box.err)")
        #expect(Sidecar.metadata(for: a)?.rating == 4)
        #expect(try Sidecar.load(for: a)?.isDefault ?? true)
        for bad in [["import", c.url.path, "--only", "stars"], ["import", c.url.path, "--moved", "nowhere"], ["import", c.url.path, "--moved", "/Elsewhere=\(d.path)"],
                    ["inspect", a.path], ["inspect", d.appendingPathComponent("none.lrcat").path], ["open"]] {
            #expect(await cli(["lightroom-catalog"] + bad, box) != 0, "\(bad)")
        }
    }

    @Test func texts() async throws {
        let a = Sandbox.photo(Sandbox.dir(), "harbour.jpg"), box = Box()
        #expect(await cli(["texts", a.path, "--title", "Harbour", "--creator", "Sam"], box) == 0, "\(box.err)")
        #expect(Sidecar.metadata(for: a)?.texts == PhotoTexts(title: "Harbour", creator: "Sam"))
        #expect(await cli(["texts", a.path, "--caption", "Boats"], box) == 0)
        let p = try JSON.parse(box.out.last!)["photos"]?.array?.first
        #expect(p?["title"]?.string == "Harbour" && p?["caption"]?.string == "Boats" && p?["copyright"]?.string == "")
        #expect(await cli(["texts", a.path, "--reset", "true"], box) == 0, "\(box.err)")
        #expect(Sidecar.metadata(for: a) == nil)
    }
}
