import CoreGraphics
import Foundation
import Testing
@testable import PhotonCore

/// Notes and count markers: kept with the document and in their places on the picture.
struct DocumentNotesTests {
    func doc() -> PhotonDocument {
        var d = PhotonDocument(canvas: DocCanvas(width: 400, height: 300))
        d.notes = [DocNote(CGPoint(x: 100, y: 50), text: "Sky", author: "A", color: RGB(1, 0, 0)), DocNote(CGPoint(x: 390, y: 290))]
        d.addCount(at: CGPoint(x: 200, y: 150)); d.addCount(at: CGPoint(x: 20, y: 30))
        return d
    }

    @Test func savedAndRead() throws {
        let d = doc()
        #expect(try JSONDecoder().decode(PhotonDocument.self, from: JSONEncoder().encode(d)) == d)
        // a document from before has none
        #expect(try JSONDecoder().decode(PhotonDocument.self, from: Data(#"{"canvas":{"width":10,"height":10}}"#.utf8)).notes.isEmpty)
        // sizes out of range are brought into it, a broken note is dropped alone
        let odd = try JSONDecoder().decode(PhotonDocument.self, from: Data(#"{"canvas":{"width":10,"height":10},"notes":[{"x":1,"y":2},{"y":2}],"counts":[{"name":"C","markerSize":900,"labelSize":-4,"markers":[{"x":1,"y":1}]}]}"#.utf8))
        #expect(odd.notes.map(\.point) == [CGPoint(x: 1, y: 2)] && odd.counts[0].markerSize == 10 && odd.counts[0].labelSize == 8 && odd.counts[0].markers.count == 1)
    }

    @Test func groups() {
        var d = doc()
        #expect(d.counts.count == 1 && d.counts[0].name == "Count Group 1" && d.counts[0].markers.count == 2)
        let two = d.addCountGroup(), three = d.addCountGroup("Lamps")
        #expect(d.activeCountGroup?.id == three && Set(d.counts.map { "\($0.color)" }).count == 3)
        d.deleteCountGroup(three)
        #expect(d.activeCountGroup?.id == two)
        d.deleteCountGroup(d.counts[0].id)
        #expect(d.nextCountGroupName == "Count Group 3")
        d.deleteCountGroup(two)
        #expect(d.counts.isEmpty && d.activeCount == nil)
        d.addCount(at: .zero)
        #expect(d.counts.count == 1)
    }

    @Test func theyStayOnThePicture() {
        let d = doc()
        let crop = DocumentOps.crop(d, to: CGRect(x: 50, y: 20, width: 200, height: 200))
        #expect(crop.notes[0].point == CGPoint(x: 50, y: 30) && crop.counts[0].markers[0].point == CGPoint(x: 150, y: 130))
        let half = CanvasRemap(map: CGAffineTransform(scaleX: 0.5, y: 0.5), oldSize: d.size, newSize: CGSize(width: 200, height: 150)).apply(to: d)
        #expect(half.notes[0].point == CGPoint(x: 50, y: 25) && half.notes[0].text == "Sky" && half.counts[0].markers[1].point == CGPoint(x: 10, y: 15))
        var e = d
        e.moveRemarks { $0.x < 150 ? $0 : nil }
        #expect(e.notes.count == 1 && e.counts[0].markers.map(\.x) == [20])
        e.clearRemarks()
        #expect(e.notes.isEmpty && e.counts.isEmpty)
    }
}
