import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import PhotonCore

/// Slices: auto slices around the user slices, numbering, Slices From Guides, Divide Slice,
/// stacking, the canvas remap, `.photon` round trip and the Save for Web export.
struct SliceTests {
    func doc(_ slices: [CGRect], w: Int = 100, h: Int = 100) -> PhotonDocument {
        var d = PhotonDocument(canvas: DocCanvas(width: w, height: h))
        d.slices = slices.map { DocSlice(rect: $0) }
        return d
    }

    @Test func noUserSlicesIsOneAutoSlice() {
        let n = SliceOps.numbered(doc([]))
        #expect(n.count == 1)
        #expect(n[0].isAuto && n[0].rect == CGRect(x: 0, y: 0, width: 100, height: 100) && n[0].number == 1)
    }

    @Test func oneSliceInTheMiddleMakesFive() {
        let d = doc([CGRect(x: 30, y: 40, width: 20, height: 10)])
        let n = SliceOps.numbered(d)
        #expect(n.map(\.rect) == [CGRect(x: 0, y: 0, width: 100, height: 40), CGRect(x: 0, y: 40, width: 30, height: 10),
                                 CGRect(x: 30, y: 40, width: 20, height: 10), CGRect(x: 50, y: 40, width: 50, height: 10),
                                 CGRect(x: 0, y: 50, width: 100, height: 50)])
        #expect(n.map(\.number) == [1, 2, 3, 4, 5])
        #expect(n[2].userID == d.slices[0].id)
        #expect(n.filter(\.isAuto).count == 4)
    }

    @Test func autoSlicesCoverTheRestExactly() {
        let user = [CGRect(x: 0, y: 0, width: 40, height: 30), CGRect(x: 60, y: 20, width: 40, height: 50),
                    CGRect(x: 20, y: 60, width: 30, height: 40), CGRect(x: 30, y: 10, width: 20, height: 30)]   // two overlap
        let autos = SliceOps.autoSlices(user, canvas: CGRect(x: 0, y: 0, width: 100, height: 100))
        // every pixel is in exactly one auto slice, or in at least one user slice
        for y in 0..<100 { for x in 0..<100 {
            let p = CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5)
            let inUser = user.contains { $0.contains(p) }
            let inAuto = autos.filter { $0.contains(p) }.count
            #expect(inUser ? inAuto == 0 : inAuto == 1, "\(x),\(y)")
        } }
    }

    @Test func slicesFromGuidesReplaceTheSlices() {
        var d = doc([CGRect(x: 1, y: 1, width: 5, height: 5)])
        #expect(SliceOps.fromGuides(&d) == false)          // no guides: nothing happens
        d.guides = [DocGuide(vertical: true, position: 40), DocGuide(vertical: false, position: 25), DocGuide(vertical: false, position: 150)]
        #expect(SliceOps.fromGuides(&d))
        #expect(d.slices.map(\.rect) == [CGRect(x: 0, y: 0, width: 40, height: 25), CGRect(x: 40, y: 0, width: 60, height: 25),
                                        CGRect(x: 0, y: 25, width: 40, height: 75), CGRect(x: 40, y: 25, width: 60, height: 75)])
        #expect(SliceOps.numbered(d).allSatisfy { !$0.isAuto })
    }

    @Test func divideSlice() {
        var d = doc([CGRect(x: 10, y: 10, width: 30, height: 20)])
        let first = d.slices[0].id
        d.slices[0].url = "https://example.com"
        let ids = SliceOps.divide(first, rows: 2, columns: 3, in: &d)
        #expect(ids.count == 6 && ids[0] == first)
        #expect(d.slices.map(\.rect).first == CGRect(x: 10, y: 10, width: 10, height: 10))
        #expect(d.slices.map(\.rect).last == CGRect(x: 30, y: 20, width: 10, height: 10))
        #expect(d.slices.allSatisfy { $0.url == "https://example.com" })
        var e = doc([CGRect(x: 0, y: 0, width: 50, height: 25)])
        let by = SliceOps.divide(e.slices[0].id, pieceHeight: 10, pieceWidth: nil, in: &e)
        #expect(by.count == 3)
        #expect(e.slices.map(\.height) == [10, 10, 5])
    }

    @Test func combineAndArrange() {
        var d = doc([CGRect(x: 0, y: 0, width: 10, height: 10), CGRect(x: 20, y: 20, width: 10, height: 10), CGRect(x: 50, y: 0, width: 5, height: 5)])
        let ids = d.slices.map(\.id)
        SliceOps.arrange([ids[0]], .front, in: &d)
        #expect(d.slices.map(\.id) == [ids[1], ids[2], ids[0]])
        SliceOps.arrange([ids[0]], .backward, in: &d)
        #expect(d.slices.map(\.id) == [ids[1], ids[0], ids[2]])
        SliceOps.arrange([ids[2]], .back, in: &d)
        #expect(d.slices.map(\.id) == [ids[2], ids[1], ids[0]])
        let c = SliceOps.combine([ids[0], ids[1]], in: &d)
        #expect(c != nil && d.slices.count == 2)
        #expect(d.slices.first { $0.id == c }?.rect == CGRect(x: 0, y: 0, width: 30, height: 30))
        #expect(SliceOps.userSlice(at: CGPoint(x: 25, y: 25), in: d)?.id == c)
    }

    @Test func slicesFollowCanvasChangesAndSave() throws {
        var d = doc([CGRect(x: 10, y: 10, width: 20, height: 20)])
        d.slices[0].name = "hero"
        d.slices[0].kind = .noImage
        d = DocumentOps.resizeCanvas(d, width: 200, height: 100, anchor: .right)
        #expect(d.slices[0].rect == CGRect(x: 110, y: 10, width: 20, height: 20))
        let back = try JSONDecoder().decode(PhotonDocument.self, from: try DocumentPackage.encode(d))
        #expect(back.slices == d.slices)
    }

    @Test func saveForWebWritesEachSlice() throws {
        var d = doc([CGRect(x: 0, y: 0, width: 50, height: 100), CGRect(x: 50, y: 0, width: 50, height: 50)])
        d.slices[1].name = "logo"
        let composite = TestImages.cgImage(100, 100) { x, _ in x < 50 ? (255, 0, 0) : (0, 0, 255) }
        let folder = TestImages.dir().appendingPathComponent("slices-\(UUID().uuidString)", isDirectory: true)
        let user = SliceOps.numbered(d).filter { !$0.isAuto }
        let r = try SliceOps.export(user, of: composite, doc: d, documentName: "Page", format: .png, quality: 80, to: folder)
        #expect(r.files.map(\.lastPathComponent) == ["Page_01.png", "logo.png"])
        let src = try #require(CGImageSourceCreateWithURL(r.files[1] as CFURL, nil))
        let img = try #require(CGImageSourceCreateImageAtIndex(src, 0, nil))
        #expect(img.width == 50 && img.height == 50)
        let all = SliceOps.numbered(d)
        let j = try SliceOps.export(all, of: composite, doc: d, documentName: "Page", format: .jpeg, quality: 60, to: folder)
        #expect(j.files.count == 3)      // the two user slices and the auto slice under the logo
        #expect(j.files.allSatisfy { $0.pathExtension == "jpg" })
    }
}
