import CoreGraphics
import Foundation
import ImageIO
@testable import PhotonCore
import Testing

/// Background previews: the old one goes at once, the newest save's wins, quitting can wait.
@Suite struct PackagePreviewsTests {
    func package() throws -> DocumentPackage {
        let p = DocumentPackage(directory: TestImages.dir().appendingPathComponent("Prev.photon", isDirectory: true))
        try p.ensureFolders()
        return p
    }

    /// A 4×4 image of one grey level, to tell previews apart.
    func image(_ v: UInt8) -> CGImage { TestImages.cgImage(4, 4) { _, _ in (v, v, v) } }

    func level(_ p: DocumentPackage) -> Int? {
        guard let src = CGImageSourceCreateWithURL(p.previewURL as CFURL, nil),
              let cg = CGImageSourceCreateImageAtIndex(src, 0, nil),
              let d = cg.dataProvider?.data as Data? else { return nil }
        return Int(d[0])
    }

    @Test func staleGoesAtOnceAndTheNewOneArrives() throws {
        let previews = PackagePreviews()
        let p = try package()
        try DocumentPackage.writeJPEG(image(10), to: p.previewURL, quality: 1)
        let gate = DispatchSemaphore(value: 0)
        previews.refresh(p) { gate.wait(); return self.image(200) }
        #expect(!FileManager.default.fileExists(atPath: p.previewURL.path), "the old preview is gone before the new one is made")
        #expect(previews.isPending(p))
        gate.signal()
        #expect(previews.waitForPending(timeout: 10))
        #expect(!previews.isPending(p))
        #expect(abs((level(p) ?? 0) - 200) <= 3)
    }

    @Test func theLatestSaveWins() throws {
        let previews = PackagePreviews()
        let p = try package()
        let slow = DispatchSemaphore(value: 0)
        previews.refresh(p) { slow.wait(); return self.image(50) }      // the first save, still rendering
        previews.refresh(p) { self.image(220) }                          // the second save
        Thread.sleep(forTimeInterval: 0.2)
        slow.signal()
        #expect(previews.waitForPending(timeout: 10))
        #expect(abs((level(p) ?? 0) - 220) <= 3, "the older render must not overwrite the newer one")
    }

    @Test func fillInNeverBeatsASave() throws {
        let previews = PackagePreviews()
        let p = try package()
        let slow = DispatchSemaphore(value: 0)
        previews.fillIn(p) { slow.wait(); return self.image(30) }         // the new document's first preview
        previews.refresh(p) { self.image(180) }                           // saved before it was ready
        Thread.sleep(forTimeInterval: 0.2)
        slow.signal()
        #expect(previews.waitForPending(timeout: 10))
        #expect(abs((level(p) ?? 0) - 180) <= 3)

        let q = try package()
        previews.fillIn(q) { self.image(90) }
        #expect(previews.waitForPending(timeout: 10))
        #expect(abs((level(q) ?? 0) - 90) <= 3, "with no save, the first preview is written")
    }

    @Test func aPackageDeletedMeanwhileGetsNoPreview() throws {
        let previews = PackagePreviews()
        let p = try package()
        let gate = DispatchSemaphore(value: 0)
        previews.refresh(p) { gate.wait(); return self.image(120) }
        try FileManager.default.removeItem(at: p.directory)
        gate.signal()
        #expect(previews.waitForPending(timeout: 10))
        #expect(!FileManager.default.fileExists(atPath: p.directory.path))
    }
}
