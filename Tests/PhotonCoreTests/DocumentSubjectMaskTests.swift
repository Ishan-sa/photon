import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// Document masks written without the app (`doc mask … subject`) work the subject out with
/// Select Subject's engine and freeze it with its recipe. In SubjectEngineTests' serialized,
/// isolated suite (its fake server and temporary model folder).
extension CloudStubSuites.SubjectEngineTests {
    /// A document from a photo that's black on the left and white on the right, with a Curves
    /// layer whose mask is `items`.
    func subjectDocument(_ items: [MaskItem]) throws -> (PhotonDocument, DocumentPackage, DocLayer) {
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        let photo = tmp.appendingPathComponent("half.png")
        try CloudEngine.png(TestImages.cgImage(64, 32) { x, _ in x < 32 ? (0, 0, 0) : (255, 255, 255) }).write(to: photo)
        let package = DocumentPackage(directory: tmp.appendingPathComponent("d.photon"))
        var doc = try DocumentFactory.fromPhoto(photo, settings: EditSettings(), into: package)
        var curves = DocLayer(.adjustment(Adjustment.Kind.curves.defaultAdjustment), name: "Curves 1")
        curves.mask = LayerMask(Mask(base: 0, items: items))
        doc.layers.append(curves)
        try package.write(doc)
        return (doc, package, curves)
    }

    @Test func documentSubjectItemsFreezeWithTheDownloadedModel() async throws {
        defer { try? SubjectModel.uninstall() }
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        let file = tmp.appendingPathComponent("tiny.mlmodel")
        try TinyModel.write(to: file)
        try await SubjectModel.install(package: file)
        let (doc, package, layer) = try subjectDocument([MaskItem(.add, .subject), MaskItem(.subtract, .linear(x1: 0, y1: 0, x2: 0, y2: 1))])
        let out = try await DocumentMasks.freezeSubjectItems(of: layer, in: doc, package: package, choice: .auto)
        let (lm, run) = try #require(out)
        #expect(run.engine == "model" && run.frozen == 1 && run.notice == nil)
        guard case .raster(let id) = lm.mask.items[0].shape else { Issue.record("not frozen"); return }
        #expect(lm.recipes[id] == .subject)
        #expect(lm.mask.items[1].shape == .linear(x1: 0, y1: 0, x2: 0, y2: 1))        // the rest stays as it was
        // the model's answer (sigmoid of the grey): brighter on the white side
        let img = try #require(package.maskImage(id))
        let cg = try #require(AIMasks.ctx.createCGImage(img, from: img.extent))
        let g = SubjectEngines.greyBytesOf(cg), w = cg.width, row = cg.height / 2 * w
        #expect(Int(g[row + w - 3]) > Int(g[row + 2]) + 20)
        #expect(StubProtocol.seen.isEmpty)                                              // nothing went to the network
    }

    @Test func documentSubjectItemsStayLiveForAppleVision() async throws {
        let (doc, package, layer) = try subjectDocument([MaskItem(.add, .background)])
        let (lm, run) = try #require(try await DocumentMasks.freezeSubjectItems(of: layer, in: doc, package: package, choice: .auto))
        #expect(run.engine == "vision" && run.frozen == 0)
        #expect(lm == layer.mask)
        // nothing reads the subject: nothing to do
        var plain = layer
        plain.mask = LayerMask(Mask(base: 0, items: [MaskItem(.add, .sky)]))
        #expect(try await DocumentMasks.freezeSubjectItems(of: plain, in: doc, package: package, choice: .cloud) == nil)
    }

    @Test func documentSubjectCloudFailureFallsBackWithANotice() async throws {
        SubjectSettings.customEndpoint = "http://localhost:9999/subject"
        StubProtocol.handler = nil      // the fake server answers 500
        let (doc, package, layer) = try subjectDocument([MaskItem(.add, .subject)])
        let (lm, run) = try #require(try await DocumentMasks.freezeSubjectItems(of: layer, in: doc, package: package, choice: .auto))
        #expect(run.engine == "vision" && run.frozen == 1)
        #expect(run.notice?.contains("Your own server failed") == true && run.notice?.contains("Apple Vision") == true)
        #expect(lm.recipes.values.contains(.subject))
    }
}
