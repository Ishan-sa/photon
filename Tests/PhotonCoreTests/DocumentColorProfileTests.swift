import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// Edit ▸ Convert to Profile / Assign Profile on Compose documents.
struct DocumentColorProfileTests {
    let package: DocumentPackage
    let renderer: DocumentRenderer

    init() throws {
        package = DocumentPackage(directory: TestImages.dir().appendingPathComponent("Profile.photon", isDirectory: true))
        try package.ensureFolders()
        renderer = DocumentRenderer(package: package)
    }

    /// The document's numbers (8-bit, in its profile) at (x, y), top-left origin.
    func numbers(_ d: PhotonDocument, _ x: Int, _ y: Int, space: DocColorSpace? = nil) -> (Int, Int, Int) {
        let img = renderer.render(d, scale: 1)
        let cg = renderer.cgImage(img, colorSpace: space ?? d.canvas.colorSpace)!
        let data = cg.dataProvider!.data! as Data
        let i = y * cg.bytesPerRow + x * 4
        return (Int(data[i]), Int(data[i + 1]), Int(data[i + 2]))
    }

    func near(_ a: (Int, Int, Int), _ b: (Int, Int, Int), _ tol: Int = 2) -> Bool {
        abs(a.0 - b.0) <= tol && abs(a.1 - b.1) <= tol && abs(a.2 - b.2) <= tol
    }

    func doc(_ layers: [DocLayer], _ space: DocColorSpace = .sRGB) -> PhotonDocument {
        PhotonDocument(canvas: DocCanvas(width: 8, height: 8, colorSpace: space), layers: layers)
    }

    let mid = RGB(0.5, 0.25, 0.75)
    var midNumbers: (Int, Int, Int) { (128, 64, 191) }

    @Test func profilesHavePhotoshopsNamesAndParse() throws {
        #expect(DocColorSpace.allCases.map(\.profileName) == ["sRGB IEC61966-2.1", "Display P3", "Adobe RGB (1998)", "ProPhoto RGB"])
        #expect(DocColorSpace.parse("p3") == .displayP3 && DocColorSpace.parse("Adobe RGB (1998)") == .adobeRGB)
        #expect(DocColorSpace.parse("prophoto") == .proPhotoRGB && DocColorSpace.parse("sRGB IEC61966-2.1") == .sRGB)
        #expect(DocColorSpace.parse("cmyk") == .workingCMYK && DocColorSpace.parse("multitone") == nil)
        for p in DocColorSpace.allCases {
            #expect(DocColorSpace.matching(p.cgSpace) == p)
            #expect(DocColorSpace.matching(icc: p.cgSpace.copyICCData()! as Data) == p)
        }
        // an older document without the new cases still reads
        let json = #"{"width":10,"height":10,"colorSpace":"adobeRGB"}"#.data(using: .utf8)!
        #expect(try JSONDecoder().decode(DocCanvas.self, from: json).colorSpace == .adobeRGB)
    }

    @Test func convertKeepsTheLookAndRewritesTheNumbers() throws {
        var d = doc([DocLayer(.fill(FillContent(.solid(RGB(1, 0, 0)))), name: "Red")])
        let before = numbers(d, 2, 2)
        #expect(near(before, (255, 0, 0)))
        try DocumentColorProfile.convert(&d, to: .displayP3, renderer: renderer)
        #expect(d.canvas.colorSpace == .displayP3)
        // sRGB red written in Display P3 is about (234, 51, 35)
        #expect(near(numbers(d, 2, 2), (234, 51, 35), 3), "\(numbers(d, 2, 2))")
        // and looks the same: back in sRGB numbers it is still red
        #expect(near(numbers(d, 2, 2, space: .sRGB), before))
        // converting back gives the numbers back
        try DocumentColorProfile.convert(&d, to: .sRGB, renderer: renderer)
        #expect(near(numbers(d, 2, 2), before))
    }

    @Test func convertCanFlattenFirst() throws {
        var top = DocLayer(.fill(FillContent(.solid(RGB(0, 0, 1)))), name: "Blue")
        top.opacity = 0.5
        var d = doc([DocLayer(.fill(FillContent(.solid(RGB(1, 1, 1)))), name: "White"), top])
        let look = numbers(d, 1, 1, space: .sRGB)
        try DocumentColorProfile.convert(&d, to: .adobeRGB, flatten: true, renderer: renderer)
        #expect(d.layers.count == 1 && d.layers[0].isBackground && d.canvas.colorSpace == .adobeRGB)
        #expect(near(numbers(d, 1, 1, space: .sRGB), look, 3))
        #expect(!DocumentColorProfile.needsFlattening(d))
    }

    @Test func assignKeepsTheNumbersOfFillsTextAndStyles() throws {
        var fill = DocLayer(.fill(FillContent(.solid(mid))), name: "Fill")
        var ov = StyleColorOverlay(); ov.color = RGB(0.2, 0.6, 0.4); ov.opacity = 0; fill.styles = [.colorOverlay(ov)]
        var d = doc([fill])
        #expect(near(numbers(d, 3, 3), midNumbers))
        try DocumentColorProfile.assign(&d, to: .displayP3, package: package)
        #expect(d.canvas.colorSpace == .displayP3)
        // the same numbers, now read as Display P3: the look changed, the numbers didn't
        #expect(near(numbers(d, 3, 3), midNumbers, 3), "\(numbers(d, 3, 3))")
        #expect(!near(numbers(d, 3, 3, space: .sRGB), midNumbers, 3))
        // the style's colour was re-read too
        if case .fill(let f) = d.layers[0].content, case .solid(let c) = f.kind { #expect(c != mid) } else { Issue.record("fill") }
        #expect(d.layers[0].styles.count == 1)
        // assigning sRGB back puts the colours back
        try DocumentColorProfile.assign(&d, to: .sRGB, package: package)
        #expect(near(numbers(d, 3, 3), midNumbers, 3))
    }

    @Test func assignReReadsImageAndPixelLayers() throws {
        let asset = try package.addAsset(image: TestImages.cgImage(8, 8) { _, _ in (128, 64, 191) }, format: .legacy)
        let img = DocLayer(.image(ImageContent(assetID: asset, pixelWidth: 8, pixelHeight: 8,
                                               transform: .centred(in: DocCanvas(width: 8, height: 8)))), name: "Photo")
        var d = doc([img])
        #expect(near(numbers(d, 4, 4), midNumbers))
        try DocumentColorProfile.assign(&d, to: .adobeRGB, package: package)
        #expect(near(numbers(d, 4, 4), midNumbers, 3), "\(numbers(d, 4, 4))")
        if case .image(let i) = d.layers[0].content { #expect(i.reinterpret == [ColorReinterpretation(from: .sRGB, to: .adobeRGB)]) }

        // a pixel layer's bitmap is re-tagged: same numbers, new profile
        let bmp = try package.addAsset(image: TestImages.cgImage(8, 8) { _, _ in (128, 64, 191) }, format: .legacy)
        var p = doc([DocumentLayerOps.bitmapLayer(asset: bmp, name: "Pixels", canvas: DocCanvas(width: 8, height: 8))])
        try DocumentColorProfile.assign(&p, to: .displayP3, package: package)
        guard case .paint(let pc) = p.layers[0].content else { Issue.record("paint"); return }
        #expect(pc.bitmapAssetID != bmp)
        #expect(near(numbers(p, 4, 4), midNumbers, 3), "\(numbers(p, 4, 4))")
    }

    @Test func psdCarriesTheWideProfiles() throws {
        for p in [DocColorSpace.adobeRGB, .proPhotoRGB, .displayP3] {
            let d = doc([DocLayer(.fill(FillContent(.solid(mid))), name: "Fill")], p)
            let (data, _) = try PSDExport.data(d, renderer: renderer)
            let other = DocumentPackage(directory: TestImages.dir().appendingPathComponent("In.photon", isDirectory: true))
            try other.ensureFolders()
            let r = try PSDImport.read(data: data, into: other)
            #expect(r.document.canvas.colorSpace == p)
        }
    }

    @Test func reinterpretationStepsJoinAndCancel() {
        let a = ColorReinterpretation(from: .sRGB, to: .displayP3), b = ColorReinterpretation(from: .displayP3, to: .adobeRGB)
        #expect(ColorReinterpretation.appending(a, to: nil) == [a])
        #expect(ColorReinterpretation.appending(b, to: [a]) == [ColorReinterpretation(from: .sRGB, to: .adobeRGB)])
        #expect(ColorReinterpretation.appending(ColorReinterpretation(from: .displayP3, to: .sRGB), to: [a]) == nil)
        let c = ColorReinterpretation(from: .proPhotoRGB, to: .sRGB)
        #expect(ColorReinterpretation.appending(c, to: [a]) == [a, c])
    }

    @Test func reinterpretingAColourKeepsItsNumbersInTheNewProfile() {
        let c = DocumentColorProfile.reinterpret(mid, from: .sRGB, as: .displayP3)
        // c in Display P3 numbers is mid
        let back = CGColor(colorSpace: DocColorSpace.sRGB.cgSpace, components: [c.r, c.g, c.b, 1])!
            .converted(to: DocColorSpace.displayP3.cgSpace, intent: .relativeColorimetric, options: nil)!.components!
        #expect(abs(back[0] - 0.5) < 0.01 && abs(back[1] - 0.25) < 0.01 && abs(back[2] - 0.75) < 0.01, "\(back)")
        #expect(DocumentColorProfile.reinterpret(mid, from: .adobeRGB, as: .adobeRGB) == mid)
    }
}
