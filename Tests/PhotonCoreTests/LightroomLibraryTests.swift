import Foundation
import Testing
@testable import PhotonCore

@Suite struct LightroomLibraryTests {
    @Test func keywordsAreTrimmedAndKeptOnce() {
        #expect(LibraryMetadata.parseKeywords(" sunset, Beach;beach ,, Dubai\nsunset ") == ["sunset", "Beach", "Dubai"])
        var m = LibraryMetadata(keywords: ["a", "A", " b "])
        #expect(m.keywords == ["a", "b"])
        m = LibraryEdit.addKeywords(["b", "c"]).apply(to: m)
        #expect(m.keywords == ["a", "b", "c"])
        m = LibraryEdit.setKeywords(["z"]).apply(to: m)
        #expect(m.keywords == ["z"])
        #expect(!m.isEmpty)
        #expect(LibraryEdit.setKeywords([]).apply(to: m).isEmpty)
    }

    @Test func newFieldsStayOutOfOldSidecarsAndRoundTrip() throws {
        let plain = try JSONSerialization.jsonObject(with: JSONEncoder().encode(LibraryMetadata(rating: 2))) as! [String: Any]
        #expect(Set(plain.keys) == ["rating", "flag", "label"])
        let full = LibraryMetadata(rating: 1, keywords: ["x"], quick: true, stack: PhotoStack(id: "s", top: true, collapsed: true))
        let back = try JSONDecoder().decode(LibraryMetadata.self, from: JSONEncoder().encode(full))
        #expect(back == full)
        // older files (no new keys) and odd values decode
        let old = try JSONDecoder().decode(LibraryMetadata.self, from: Data(#"{"rating":3,"flag":"pick","label":"red","keywords":"oops"}"#.utf8))
        #expect(old == LibraryMetadata(rating: 3, flag: .pick, label: .red))
    }

    @Test func quickCollectionTogglesLikeLabels() {
        let inQC = LibraryMetadata(quick: true), out = LibraryMetadata()
        // a mixed selection all go in; all in comes out
        #expect(LibraryEdit.toggleQuickCollection.apply(toAll: [inQC, out]).map(\.quick) == [true, true])
        #expect(LibraryEdit.toggleQuickCollection.apply(toAll: [inQC, inQC]).map(\.quick) == [false, false])
        #expect(LibraryEdit.toggleQuickCollection.message(result: inQC, count: 1) == "Added to Quick Collection")
        #expect(LibraryEdit.toggleQuickCollection.message(result: out, count: 2) == "Removed from Quick Collection (2 photos)")
    }

    @Test func collapsedStacksShowOnlyTheirTop() {
        let s = PhotoStack(id: "s", collapsed: true)
        var top = s; top.top = true
        let items: [(id: Int, stack: PhotoStack?)] = [(1, s), (2, top), (3, s), (4, nil), (5, PhotoStack(id: "lonely", collapsed: true))]
        #expect(StackLayout.hidden(items) == [1, 3])
        let pos = StackLayout.positions(items)
        #expect(pos[2]?.index == 1 && pos[2]?.count == 3)
        #expect(pos[1]?.index == 2 && pos[3]?.index == 3)
        #expect(pos[4] == nil && pos[5] == nil)          // one photo left in a stack isn't a stack
        var open = items
        for i in open.indices { open[i].stack?.collapsed = false }
        #expect(StackLayout.hidden(open).isEmpty)
        // no top marked: the first member stands for the stack
        #expect(StackLayout.hidden([(1, s), (2, s)]) == [2])
    }

    @Test func findTextAlsoMatchesKeywords() {
        let item = PhotoItem(master: URL(fileURLWithPath: "/tmp/IMG_1.jpg"))
        let f = LibraryFilter(text: "dubai")
        #expect(!f.matches(item, LibraryMetadata()))
        #expect(f.matches(item, LibraryMetadata(keywords: ["Dubai Marina"])))
    }

    @Test func xmpKeywordsAreRead() {
        let xmp = """
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
        <rdf:Description rdf:about="" xmlns:dc="http://purl.org/dc/elements/1.1/">
        <dc:subject><rdf:Bag><rdf:li>sunset</rdf:li><rdf:li>beach</rdf:li></rdf:Bag></dc:subject>
        </rdf:Description></rdf:RDF></x:xmpmeta>
        """
        #expect(LibraryMetadataXMP.parse(xmp: Data(xmp.utf8))?.keywords == ["sunset", "beach"])
    }
}
