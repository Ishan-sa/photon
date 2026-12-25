import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import PhotonCore

/// To find the folder the tests are built in.
private final class Here {}

@Suite struct DropletTests {
    @Test func namesFiles() {
        let day = Calendar(identifier: .gregorian).date(from: DateComponents(year: 2026, month: 3, day: 7, hour: 12))!
        func n(_ p: [String], _ serial: Int = 1) -> String { BatchNaming.name(p, document: "Front Door", serial: serial, date: day, calendar: Calendar(identifier: .gregorian)) }
        #expect(n(["Document Name"]) == "Front Door" && n(["document name"]) == "front door" && n(["DOCUMENT NAME"]) == "FRONT DOOR")
        #expect(n(["Lot 4 ", "3 Digit Serial Number"], 7) == "Lot 4 007" && n(["1 digit serial"], 12) == "12" && n(["4 digit serial number"], 12) == "0012")
        #expect(n(["Serial Letter (a, b, c...)"], 27) == "aa" && n(["Serial Letter (A, B, C…)"], 26) == "Z")
        #expect(["mmddyy", "mmdd", "yyyymmdd", "yymmdd", "yyddmm", "ddmmyy", "ddmm (date)"].map { n([$0]) } == ["030726", "0307", "20260307", "260307", "260703", "070326", "0703"])
        #expect(n(["a/b:c"]) == "a-b-c" && n([]) == "Front Door" && n([" "]) == "Front Door")
        for p in BatchNaming.parts { #expect(BatchNaming.part(p) == p) }
    }

    @Test func optionsReadOldAndPartialFiles() throws {
        var o = DocActionBatch.Options(folder: URL(fileURLWithPath: "/a/b"), format: .png, quality: 70, longEdge: 900, saveDocuments: true)
        o.subfolders = true; o.naming = ["x", "2 Digit Serial Number"]; o.serial = 5; o.stopsForErrors = true; o.errorLog = URL(fileURLWithPath: "/a/log.txt")
        #expect(try JSONDecoder().decode(DocActionBatch.Options.self, from: JSONEncoder().encode(o)) == o)
        #expect(try JSONDecoder().decode(DocActionBatch.Options.self, from: Data("{}".utf8)) == DocActionBatch.Options())
    }

    private func photo(_ u: URL) throws {
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        let c = CGContext(data: nil, width: 40, height: 30, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.setFillColor(CGColor(red: 0.8, green: 0.3, blue: 0.2, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: 40, height: 30))
        let d = CGImageDestinationCreateWithURL(u as CFURL, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(d, c.makeImage()!, nil)
        #expect(CGImageDestinationFinalize(d))
    }

    @Test func subfoldersNamesAndErrors() throws {
        let fm = FileManager.default, dir = fm.temporaryDirectory.appendingPathComponent("droplet-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: dir) }
        let src = dir.appendingPathComponent("in")
        for n in ["b.png", "a.png", "inner/c.png", "inner/deep/d.png"] { try photo(src.appendingPathComponent(n)) }
        #expect(DocActionBatch.inputs([src]).map(\.lastPathComponent) == ["a.png", "b.png"])
        #expect(DocActionBatch.inputs([src], subfolders: true).map(\.lastPathComponent) == ["a.png", "b.png", "c.png", "d.png"])

        let out = dir.appendingPathComponent("out"), log = dir.appendingPathComponent("log.txt")
        try fm.createDirectory(at: out, withIntermediateDirectories: true)
        try Data("not a picture".utf8).write(to: src.appendingPathComponent("aa.png"))
        var o = DocActionBatch.Options(folder: out, format: .png)
        o.naming = ["Lot ", "2 Digit Serial Number"]; o.serial = 9; o.errorLog = log
        let a = DocAction(name: "Small", steps: [DocActionStep(.imageSize(width: 20, height: nil, ppi: nil))])
        let files = DocActionBatch.inputs([src])
        var r = DocActionBatch.run(a, inputs: files, options: o)
        #expect(r.map { $0.error == nil } == [true, false, true])
        #expect(try fm.contentsOfDirectory(atPath: out.path).sorted() == ["Lot 09.png", "Lot 11.png"])
        #expect(try String(contentsOf: log, encoding: .utf8).contains("aa.png: "))
        _ = DocActionBatch.run(a, inputs: files, options: o)                                  // added to, and nothing overwritten
        #expect(try String(contentsOf: log, encoding: .utf8).components(separatedBy: "aa.png: ").count == 3)
        #expect(try fm.contentsOfDirectory(atPath: out.path).count == 4)
        o.stopsForErrors = true; o.errorLog = nil
        r = DocActionBatch.run(a, inputs: files, options: o)
        #expect(r.count == 2 && r[1].error != nil)
    }

    @Test func makesAnApp() throws {
        let fm = FileManager.default, dir = fm.temporaryDirectory.appendingPathComponent("droplet-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: dir) }
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        // beside the tests in the build folder
        Droplet.helperOverride = Bundle(for: Here.self).bundleURL.deletingLastPathComponent().appendingPathComponent("photon-droplet")
        defer { Droplet.helperOverride = nil }
        var o = DocActionBatch.Options(folder: dir, format: .png)
        o.naming = ["x", "1 Digit Serial Number"]
        let d = Droplet(action: DocAction(name: "Web", steps: [DocActionStep(.imageSize(width: 20, height: nil, ppi: nil))]), options: o)
        let app = try d.write(to: dir.appendingPathComponent("For the web"))
        #expect(app.lastPathComponent == "For the web.app" && Bundle(url: app)?.executableURL?.lastPathComponent == "photon-droplet")
        #expect(try Droplet(at: app) == d && Droplet(at: Droplet.settings(at: app)!) == d)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/codesign"); p.arguments = ["--verify", "--deep", "--strict", app.path]
        p.standardError = FileHandle.nullDevice
        try p.run(); p.waitUntilExit()
        #expect(p.terminationStatus == 0)

        var other = d
        other.action.name = "Other"
        try other.write(to: app)                                                              // a droplet can be replaced
        #expect(try Droplet(at: app)?.action.name == "Other")
        let plain = dir.appendingPathComponent("Plain.app")                                   // nothing else can
        try fm.createDirectory(at: plain, withIntermediateDirectories: true)
        #expect(throws: Droplet.Failure.notADroplet("Plain.app")) { try d.write(to: plain) }
        #expect(try Droplet(at: plain) == nil && Droplet(at: dir.appendingPathComponent("x.png")) == nil)
        #expect(try fm.contentsOfDirectory(atPath: dir.path).sorted() == ["For the web.app", "Plain.app"])
    }
}
