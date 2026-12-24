import CoreGraphics
import Foundation
import Testing
@testable import PhotonCore

/// Notes and counts written into a PSD and read back.
struct PSDNotesTests {
    private func folder() throws -> URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("psd-notes-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    private func sample() -> PhotonDocument {
        var d = PhotonDocument(canvas: DocCanvas(width: 120, height: 80),
                               layers: [DocLayer(.fill(FillContent(.solid(RGB(0.2, 0.4, 0.6)))), name: "Fill")])
        d.notes = [DocNote(CGPoint(x: 20, y: 30), text: "Fix the wall\nand the “lamp” ✨", author: "José", color: RGB(1, 0, 0)),
                   DocNote(CGPoint(x: -4, y: 70))]
        var g = CountGroup(name: "Windows é")
        g.color = RGB(0, 1, 0.2); g.markerSize = 5; g.labelSize = 20; g.visible = false
        g.markers = [CGPoint(x: 10.5, y: 12.25), CGPoint(x: 90, y: 40)].map { CountGroup.Marker($0) }
        d.counts = [g, CountGroup(name: "Doors")]
        return d
    }

    @Test func theyGoThroughAPSD() throws {
        let at = try folder(), package = DocumentPackage(directory: at.appendingPathComponent("a.photon"))
        let d = sample(), file = at.appendingPathComponent("a.psd")
        try PSDExport.write(d, renderer: DocumentRenderer(package: package), to: file)
        let back = try PSDImport.read(file, into: DocumentPackage(directory: at.appendingPathComponent("b.photon"))).document
        #expect(back.notes.map(\.text) == d.notes.map(\.text))
        #expect(back.notes.map(\.author) == ["José", ""] && back.notes.map(\.point) == d.notes.map(\.point))
        #expect(back.notes[0].color == RGB(1, 0, 0))
        #expect(back.counts.map(\.name) == ["Windows é", "Doors"] && back.counts.map(\.visible) == [false, true])
        #expect(back.counts[0].markers == d.counts[0].markers && back.counts[1].markers.isEmpty)
        #expect(back.counts[0].color == RGB(0, 1, 0.2) && back.counts[0].markerSize == 5 && back.counts[0].labelSize == 20)
        #expect(back.layers.count == 1 && back.canvas.width == 120)
    }

    @Test func aDocumentWithoutThemHasNeitherPart() {
        let d = PhotonDocument(canvas: DocCanvas(width: 10, height: 10))
        #expect(PSDNotes.block(d) == nil && PSDNotes.counts(d).isEmpty)
    }

    @Test func oldTextAndSoundsAndBrokenOnesAreHandled() throws {
        func one(_ kind: String, _ marker: String, _ text: [UInt8]) -> Data {
            var a = PSDBytes()
            a.key(kind); a.u8(1); a.u8(0); a.u16(1)
            for v in [5, 7, 23, 25, 5, 7, 100, 200] { a.i32(v) }
            a.u16(0); for v in [0, 0, 65535, 0] { a.u16(UInt16(v)) }
            a.pascal("Ann", pad: 2); a.pascal("x", pad: 2); a.pascal("today", pad: 2)
            a.u32(UInt32(text.count + 12)); a.key(marker); a.u32(UInt32(text.count)); a.bytes(text)
            var b = PSDBytes(); b.u32(UInt32(a.data.count + 4)); b.bytes(a.data)
            return b.data
        }
        var b = PSDBytes()
        b.u16(2); b.u16(1); b.u32(3)
        b.bytes(one("sndM", "sndM", [1, 2, 3])); b.bytes(one("txtA", "txtC", Array("plain".utf8)))
        let notes = PSDNotes.notes(b.data)                        // the third isn't there
        #expect(notes.count == 1 && notes.first?.text == "plain" && notes.first?.author == "Ann" && notes.first?.point == CGPoint(x: 7, y: 5))
        for cut in stride(from: 0, to: b.data.count, by: 3) { _ = PSDNotes.notes(b.data.prefix(cut)) }
        #expect(PSDNotes.counts(Data([0, 0, 0, 16, 1, 2])).isEmpty)
    }
}
