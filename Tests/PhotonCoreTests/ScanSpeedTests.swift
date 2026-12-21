import Foundation
import Testing
@testable import PhotonCore

/// The folder scan's faster paths give exactly what the per-photo ones gave.
@Suite struct ScanSpeedTests {
    @Test func copyNumbersInOnePassMatchAskingPerPhoto() {
        let names = ["a.ARW", "a.ARW.photon.json", "a.ARW.copy-1.photon.json", "a.ARW.copy-12.photon.json", "a.ARW.copy-02.photon.json",
                     "a.ARW.copy-0.photon.json", "a.ARW.copy-3.photon.jsonx", "b.jpg", "b.jpg.copy-3.photon.json", "b.jpg.copy-1.photon.json",
                     "x.copy-2.jpg", "x.copy-2.jpg.copy-1.photon.json", "c.jpg", "c.jpg.copy-x.photon.json", "c.jpg.copy--1.photon.json",
                     "d.jpg.copy-5"]
        let all = VirtualCopy.indicesByPhoto(in: names)
        for photo in ["a.ARW", "b.jpg", "x.copy-2.jpg", "c.jpg", "d.jpg", "missing.jpg"] {
            let one = VirtualCopy.indices(of: URL(fileURLWithPath: "/f/" + photo), in: names)
            #expect((all[photo] ?? []) == one, "\(photo)")
        }
        #expect(all["a.ARW"] == [1, 12])
        #expect(all["b.jpg"] == [1, 3])
    }

    @Test func scanOrderIsUnchanged() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("scan-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        var names: [String] = []
        for i in [1, 2, 10, 20, 100, 3] { names += ["IMG_\(i).jpg", "img_\(i)b.JPG", "DSC\(i).ARW", "DSC\(i).jpg", "Photo \(i).heic"] }
        names += ["DSC2.ARW.copy-2.photon.json", "DSC2.ARW.copy-1.photon.json", "IMG_10.jpg.copy-1.photon.json", "notes.txt"]
        for n in names { FileManager.default.createFile(atPath: dir.appendingPathComponent(n).path, contents: Data()) }
        let items = try PhotoScanner.scan(dir, virtualCopies: true, separateJPEGs: false)
        // what the scan gave before: copies asked for per photo, then the same comparison
        let listing = try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
        var base = try PhotoScanner.scan(dir, virtualCopies: false, separateJPEGs: false)
        base += base.flatMap { item in VirtualCopy.indices(of: item.master, in: listing).map { item.virtualCopy($0) } }
        let expected = base.sorted {
            let c = $0.master.lastPathComponent.localizedStandardCompare($1.master.lastPathComponent)
            if c != .orderedSame { return c == .orderedAscending }
            if $0.master.path != $1.master.path { return $0.master.path < $1.master.path }
            return ($0.copyIndex ?? 0) < ($1.copyIndex ?? 0)
        }
        #expect(items.map(\.id) == expected.map(\.id))
        #expect(items.contains { $0.copyIndex == 2 && $0.master.lastPathComponent == "DSC2.ARW" })
    }
}
