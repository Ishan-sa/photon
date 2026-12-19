import CoreGraphics
import Foundation
import Testing
@testable import PhotonCore

/// Layer ▸ Link Layers: links, moving together, ⇧-click disable, `.photon` and PSD round trips.
struct LayerLinkTests {
    func doc() -> PhotonDocument {
        let canvas = DocCanvas(width: 100, height: 80, ppi: 72)
        func layer(_ n: String, _ x: Double) -> DocLayer {
            DocLayer(.shape(ShapeContent(path: .rectangle(CGRect(x: 0, y: 0, width: 10, height: 10)), transform: LayerTransform(x: x, y: 40))), name: n)
        }
        return PhotonDocument(canvas: canvas, layers: [layer("A", 20), layer("B", 50), layer("C", 80)])
    }

    func id(_ d: PhotonDocument, _ n: String) -> UUID { d.allLayers.first { $0.name == n }!.id }

    @Test func linkUnlinkAndPrune() {
        var d = doc()
        let a = id(d, "A"), b = id(d, "B"), c = id(d, "C")
        let one = d.link([a])                       // one layer: nothing
        #expect(!one)
        let two = d.link([a, b])
        #expect(two)
        #expect(d.areLinked([a, b]) && !d.areLinked([a, c]))
        #expect(Set(d.withLinked([a])) == [a, b])
        #expect(d.linkedLayers(of: b) == [a, b])
        // linking B with C: A's link is left alone, so it goes (one member)
        d.link([b, c])
        #expect(d.layer(a)?.link == nil && d.areLinked([b, c]))
        let toggled = d.toggleLink([b, c])          // all linked: unlinks
        #expect(toggled)
        #expect(d.linkGroups.isEmpty)
    }

    @Test func linkedLayersMoveTogetherUnlessTheLinkIsOff() {
        var d = doc()
        let a = id(d, "A"), b = id(d, "B"), c = id(d, "C")
        d.link([a, b])
        #expect(Set(d.movableLayers(for: [a])) == [a, b])
        #expect(d.movableLayers(for: [c]) == [c])
        d.transformLayers(d.movableLayers(for: [a]), by: CGAffineTransform(translationX: 5, y: 0))
        #expect(d.layer(b)?.content.transform?.x == 55)
        // ⇧-click on B's icon: B stays put, and moving B alone doesn't take A
        d.toggleLinkEnabled(b)
        #expect(d.movableLayers(for: [a]) == [a])
        #expect(d.movableLayers(for: [b]) == [b])
        // a position-locked linked layer stays put
        d.toggleLinkEnabled(b)
        d.update(b) { $0.locks.position = true }
        #expect(d.movableLayers(for: [a]) == [a])
    }

    @Test func savedInTheDocumentJSON() throws {
        var d = doc()
        d.link([id(d, "A"), id(d, "C")])
        d.toggleLinkEnabled(id(d, "C"))
        let back = try JSONDecoder().decode(PhotonDocument.self, from: try JSONEncoder().encode(d))
        #expect(back.areLinked([id(back, "A"), id(back, "C")]))
        #expect(back.layer(id(back, "C"))?.linkDisabled == true)
        // older files without the keys: no links
        #expect(try JSONDecoder().decode(PhotonDocument.self, from: try JSONEncoder().encode(doc())).linkGroups.isEmpty)
    }

    @Test func psdResources() throws {
        let g1 = UUID(), g2 = UUID()
        let res = PSDLinks.resources([(g1, true), (nil, true), (g1, false), (g2, true), (g2, true)])
        #expect(res.map(\.id) == [1026, 1072])
        #expect([UInt8](res[0].data) == [0, 1, 0, 0, 0, 1, 0, 2, 0, 2])
        #expect([UInt8](res[1].data) == [1, 1, 0, 1, 1])
        let back = PSDLinks.read(groups: res[0].data, enabled: res[1].data, records: 5)
        #expect(back[0].link != nil && back[0].link == back[2].link && back[1].link == nil)
        #expect(back[3].link != nil && back[3].link != back[0].link)
        #expect(back[2].enabled == false && back[0].enabled)
        #expect(PSDLinks.resources([(nil, true)]).isEmpty)
    }

    @Test func psdRoundTrip() throws {
        let package = DocumentPackage(directory: TestImages.dir().appendingPathComponent("Links.photon", isDirectory: true))
        try package.ensureFolders()
        let renderer = DocumentRenderer(package: package)
        var d = doc()
        d.link([id(d, "A"), id(d, "C")])
        d.toggleLinkEnabled(id(d, "C"))
        let (data, _) = try PSDExport.data(d, renderer: renderer)
        let back = try PSDImport.read(data: data, into: package).document
        let a = back.allLayers.first { $0.name == "A" }, b = back.allLayers.first { $0.name == "B" }, c = back.allLayers.first { $0.name == "C" }
        #expect(a?.link != nil && a?.link == c?.link && b?.link == nil)
        #expect(c?.linkDisabled == true && a?.linkDisabled == false)
    }
}
