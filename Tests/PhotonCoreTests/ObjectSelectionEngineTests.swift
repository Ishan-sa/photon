import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

private func jsonData(_ o: Any) -> Data { try! JSONSerialization.data(withJSONObject: o) }
/// White everywhere: the "object" fills whatever the engine is shown.
private func allWhite(_ w: Int, _ h: Int) -> CGImage { TestImages.cgImage(w, h) { _, _ in (255, 255, 255) } }
private func scene(_ w: Int = 200, _ h: Int = 100) -> CIImage {
    CIImage(cgImage: TestImages.cgImage(w, h) { x, y in (UInt8(x % 256), UInt8(y * 2 % 256), 120) })
}

/// Mean grey of a mask over a normalised rect (top-left origin).
private func mean(_ m: CIImage, _ r: CGRect) -> Double {
    let cg = AIMasks.ctx.createCGImage(m, from: m.extent)!
    let g = SubjectEngines.greyBytesOf(cg), w = cg.width, h = cg.height
    var s = 0.0, n = 0.0
    for y in Int(r.minY * Double(h))..<Int(r.maxY * Double(h)) { for x in Int(r.minX * Double(w))..<Int(r.maxX * Double(w)) { s += Double(g[y * w + x]); n += 1 } }
    return s / max(n, 1) / 255
}

/// Photos mode's Object Selection with Select Subject's engines: BiRefNet (the model, fal) on the
/// box's crop, Apple Vision otherwise. In SubjectEngineTests' isolated suite (fake server,
/// temporary model and kept-mask folders).
extension CloudStubSuites.SubjectEngineTests {
    func falAnswers(_ mask: CGImage) {
        StubProtocol.handler = { req, _ in
            let u = req.url!.absoluteString
            if u.hasSuffix("/status") { return (200, jsonData(["status": "COMPLETED"])) }
            if u.hasSuffix("/requests/obj") {
                return (200, jsonData(["image": ["url": "data:image/png;base64," + CloudEngine.png(mask).base64EncodedString(),
                                                 "width": mask.width, "height": mask.height]]))
            }
            return (200, jsonData(["request_id": "obj", "status_url": "https://queue.fal.run/fal-ai/birefnet/requests/obj/status",
                                   "response_url": "https://queue.fal.run/fal-ai/birefnet/requests/obj"]))
        }
    }

    @Test func objectSelectionRunsFalOnTheBoxAndKeepsIt() async throws {
        SubjectCloudService.fal.key = "f-test"
        falAnswers(allWhite(64, 64))
        let base = scene()
        let key = "obj-\(UUID().uuidString)"
        let box = CGRect(x: 0.5, y: 0.25, width: 0.3, height: 0.5)
        let run = await ObjectSelection.prepare(base: base, box: box, key: key)
        #expect(run.engine == "fal" && run.notice == nil)
        #expect(ObjectMaskStore.engine(for: key, box: box) == "fal")
        // fal was shown the box's crop (with its margin), not the whole photo
        let (_, body) = try #require(StubProtocol.seen.first)
        let b = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        let url = try #require(b["image_url"] as? String)
        let sent = try #require(CloudEngine.decode(Data(base64Encoded: String(url.split(separator: ",")[1]))!))
        let crop = try #require(AIMasks.objectCrop(box, size: base.extent.size)).crop
        #expect(abs(Double(sent.width) / Double(sent.height) - Double(crop.width * 200) / Double(crop.height * 100)) < 0.05)

        // the mask renders from what was kept: inside the box, nothing far outside it; no network
        AIMasks.setCached(key, AIMasks.objectWhat(box), nil)
        StubProtocol.seen = []
        let m = AIMasks.render(.object(x: 0.5, y: 0.25, w: 0.3, h: 0.5), base: scene(100, 50), key: key)
        #expect(mean(m, CGRect(x: 0.55, y: 0.35, width: 0.2, height: 0.3)) > 0.9)
        #expect(mean(m, CGRect(x: 0, y: 0, width: 0.3, height: 1)) < 0.02)
        #expect(StubProtocol.seen.isEmpty)
        // asked again for the same photo and box: reused
        #expect(ObjectSelection.reuse(key: key, box: box, engine: "fal"))
        #expect(await ObjectSelection.prepare(base: base, box: box, key: key).engine == "fal")
        #expect(StubProtocol.seen.isEmpty)
    }

    @Test func objectSelectionWithTheDownloadedModel() async throws {
        defer { try? SubjectModel.uninstall() }
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        let file = tmp.appendingPathComponent("tiny.mlmodel")
        try TinyModel.write(to: file)
        try await SubjectModel.install(package: file)
        #expect(ObjectSelection.plan().engines.map(\.id) == ["model"])
        let key = "obj-\(UUID().uuidString)"
        let run = await ObjectSelection.prepare(base: scene(), box: CGRect(x: 0.1, y: 0.1, width: 0.4, height: 0.6), key: key)
        #expect(run.engine == "model" && run.notice == nil)
        #expect(ObjectMaskStore.engine(for: key, box: CGRect(x: 0.1, y: 0.1, width: 0.4, height: 0.6)) == "model")
        #expect(StubProtocol.seen.isEmpty)
    }

    @Test func objectSelectionStaysOnAppleVisionWithoutABiRefNetEngine() async throws {
        // Cloud ▸ your own server: a background remover, not for boxes, so Vision (quietly)
        SubjectSettings.customEndpoint = "http://localhost:9999/subject"
        let key = "obj-\(UUID().uuidString)"
        let box = CGRect(x: 0.2, y: 0.2, width: 0.4, height: 0.4)
        try ObjectMaskStore.save(allWhite(8, 8), key: key, box: box, engine: "fal")      // an older result is dropped
        let run = await ObjectSelection.prepare(base: scene(), box: box, key: key)
        #expect(run.engine == "vision" && run.notice == nil)
        #expect(ObjectMaskStore.engine(for: key, box: box) == nil)
        #expect(StubProtocol.seen.isEmpty)
        // named outright, it says why
        let named = await ObjectSelection.prepare(base: scene(), box: box, key: key, choice: .engine("replicate"))
        #expect(named.engine == "vision" && named.notice?.contains("can't select an object in a box") == true)
        // the model asked for but not installed: Vision, with the reason
        let model = await ObjectSelection.prepare(base: scene(), box: box, key: key, choice: .engine("model"))
        #expect(model.engine == "vision" && model.notice?.contains("isn't installed") == true)
        #expect(model.notice?.contains("Object Selection") == true)
    }

    @Test func objectSelectionCloudFailureFallsBackToVisionWithANotice() async throws {
        SubjectCloudService.fal.key = "bad"
        StubProtocol.handler = { _, _ in (401, jsonData(["detail": "Invalid key"])) }
        let key = "obj-\(UUID().uuidString)"
        let box = CGRect(x: 0.2, y: 0.2, width: 0.4, height: 0.4)
        let run = await ObjectSelection.prepare(base: scene(), box: box, key: key)
        #expect(run.engine == "vision")
        let notice = try #require(run.notice)
        #expect(notice.hasPrefix("Object Selection:") && notice.contains("fal.ai") && notice.contains("Apple Vision"))
        #expect(ObjectMaskStore.engine(for: key, box: box) == nil)
    }

    @Test func objectStoreIsSeparateFromKeptSubjects() throws {
        let key = "obj-\(UUID().uuidString)"
        try ObjectMaskStore.save(allWhite(8, 8), key: key, box: CGRect(x: 0, y: 0, width: 0.5, height: 0.5), engine: "fal")
        #expect(SubjectMaskStore.engine(for: key) == nil)
        #expect(ObjectMaskStore.engine(for: key, box: CGRect(x: 0, y: 0, width: 0.5, height: 0.5)) == "fal")
        #expect(ObjectMaskStore.engine(for: key, box: CGRect(x: 0, y: 0, width: 0.5, height: 0.6)) == nil)
    }
}
