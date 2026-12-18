import CoreGraphics
import CoreImage
import CoreML
import Foundation
import Testing
@testable import PhotonCore

/// A grey mask PNG: white on the left half.
private func leftHalf(_ w: Int, _ h: Int) -> CGImage { TestImages.cgImage(w, h) { x, _ in x < w / 2 ? (255, 255, 255) : (0, 0, 0) } }
private func png(_ cg: CGImage) -> Data { CloudEngine.png(cg) }
private func json(_ o: Any) -> Data { try! JSONSerialization.data(withJSONObject: o) }
private func photo(_ w: Int = 120, _ h: Int = 80) -> CGImage { TestImages.cgImage(w, h) { x, y in (UInt8(x * 2 % 256), UInt8(y * 3 % 256), 90) } }

/// An RGBA cutout whose alpha is the left half.
private func cutout(_ w: Int, _ h: Int) -> CGImage {
    var px = [UInt8](repeating: 0, count: w * h * 4)
    for y in 0..<h { for x in 0..<w where x < w / 2 { let i = (y * w + x) * 4; px[i] = 200; px[i + 1] = 100; px[i + 2] = 50; px[i + 3] = 255 } }
    return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                   bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                   provider: CGDataProvider(data: Data(px) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
}

/// Mean grey of the left and right thirds.
private func sides(_ m: CGImage) -> (left: Double, right: Double) {
    let g = SubjectEngines.greyBytesOf(m), w = m.width, h = m.height
    var l = 0.0, r = 0.0, n = 0.0
    for y in 0..<h { for x in 0..<(w / 3) { l += Double(g[y * w + x]); r += Double(g[y * w + w - 1 - x]); n += 1 } }
    return (l / n / 255, r / n / 255)
}

/// A tiny Core ML segmentation model built by hand (protobuf): image [1,1,16,16] → sigmoid → mask.
enum TinyModel {
    struct PB {
        var d = Data()
        mutating func varint(_ v: UInt64) { var v = v; while v >= 0x80 { d.append(UInt8(v & 0x7f) | 0x80); v >>= 7 }; d.append(UInt8(v)) }
        mutating func tag(_ f: Int, _ w: Int) { varint(UInt64(f << 3 | w)) }
        mutating func int(_ f: Int, _ v: Int64) { tag(f, 0); varint(UInt64(bitPattern: v)) }
        mutating func bytes(_ f: Int, _ b: Data) { tag(f, 2); varint(UInt64(b.count)); d.append(b) }
        mutating func str(_ f: Int, _ s: String) { bytes(f, Data(s.utf8)) }
        mutating func msg(_ f: Int, _ build: (inout PB) -> Void) { var p = PB(); build(&p); bytes(f, p.d) }
    }

    static func write(to url: URL, side: Int64 = 16, output: String = "mask") throws {
        func array(_ name: String) -> (inout PB) -> Void {
            { fd in
                fd.str(1, name)                                                 // FeatureDescription.name
                fd.msg(3) { ft in ft.msg(5) { a in                              // FeatureType.multiArrayType
                    for s in [1, 1, side, side] { a.int(1, s) }                 // shape
                    a.int(2, 65568)                                             // FLOAT32
                } }
            }
        }
        var m = PB()
        m.int(1, 4)                                                             // specificationVersion
        m.msg(2) { d in d.msg(1, array("image")); d.msg(10, array(output)) }    // description
        m.msg(500) { nn in                                                      // neuralNetwork
            nn.msg(1) { l in l.str(1, "sigmoid"); l.str(2, "image"); l.str(3, output); l.msg(130) { a in a.msg(40) { _ in } } }
            nn.int(5, 1)                                                        // EXACT_ARRAY_MAPPING
        }
        try m.d.write(to: url)
    }
}

extension CloudStubSuites {
@Suite(.serialized, .isolatedEngines) struct SubjectEngineTests {
    init() {
        StubProtocol.seen = []
        StubProtocol.handler = nil
    }

    /// A fresh temporary folder (inside the test's scope).
    var tmp: URL { SubjectModel.folder.deletingLastPathComponent() }

    // MARK: Choosing

    @Test func choiceParsing() {
        #expect(SubjectEngineChoice("fal") == .engine("fal"))
        #expect(SubjectEngineChoice("CLOUD") == .cloud)
        #expect(SubjectEngineChoice("device") == .device)
        #expect(SubjectEngineChoice("remove.bg") == .engine("leonardo"))
        #expect(SubjectEngineChoice("settings") == .auto)
        #expect(SubjectEngineChoice("bogus") == nil)
    }

    @Test func defaultIsDeviceUntilACloudServiceIsSetUp() {
        #expect(SubjectEngines.effectiveProcessing == .device)
        #expect(SubjectEngines.plan().primary.id == "vision")
        #expect(SubjectEngines.plan().isVisionOnly)
        #expect(SubjectEngines.plan().note == nil)

        SubjectCloudService.replicate.key = "r8_test"
        #expect(SubjectEngines.effectiveProcessing == .cloud)
        let p = SubjectEngines.plan()
        #expect(p.engines.map(\.id) == ["replicate", "vision"])
        #expect(p.note == nil)

        // the user's choice wins over the automatic one
        SubjectSettings.processing = .device
        #expect(SubjectEngines.plan().primary.id == "vision")
        // and an explicit engine over the settings
        #expect(SubjectEngines.plan(.engine("replicate")).primary.id == "replicate")
    }

    @Test func cloudWithNothingSetUpRunsOnTheDeviceAndSaysSo() {
        SubjectSettings.processing = .cloud
        let p = SubjectEngines.plan()
        #expect(p.primary.id == "vision")
        #expect(p.note?.contains("No cloud service is set up") == true)
        SubjectSettings.cloud = .leonardo
        #expect(SubjectEngines.plan().note?.contains("Leonardo") == true)
        // a chosen service that isn't set up doesn't fall through to another that is
        SubjectCloudService.replicate.key = "r8_test"
        #expect(SubjectEngines.plan().primary.id == "vision")
        SubjectSettings.cloud = nil
        #expect(SubjectEngines.plan().primary.id == "replicate")
    }

    @Test func sessionOverrideReplacesAuto() {
        SubjectCloudService.replicate.key = "r8_test"
        var scope = try! #require(EngineScope.current)
        scope.subjectOverride = .engine("vision")
        EngineScope.$current.withValue(scope) {
            #expect(SubjectEngines.plan().primary.id == "vision")
            #expect(SubjectEngines.plan(.engine("replicate")).primary.id == "replicate")
        }
        #expect(SubjectEngines.plan().primary.id == "replicate")
    }

    @Test func statusesListEveryEngine() {
        SubjectCloudService.fal.key = "f-test"
        let s = SubjectEngines.statuses()
        #expect(s.map(\.id) == ["vision", "model", "fal", "replicate", "leonardo", "custom"])
        #expect(s.first { $0.id == "fal" }?.ready == true)
        #expect(s.first { $0.id == "model" }?.ready == false)
        #expect(s.first { $0.id == "custom" }?.ready == false)
    }

    // MARK: Cloud services (fake server)

    @Test func falBiRefNetRequestAndMask() async throws {
        SubjectCloudService.fal.key = "f-test"
        SubjectSettings.falModel = "Portrait"
        StubProtocol.handler = { req, _ in
            let u = req.url!.absoluteString
            if u.hasSuffix("/status") { return (200, json(["status": "COMPLETED"])) }
            if u.hasSuffix("/requests/abc") {
                return (200, json(["image": ["url": "data:image/png;base64," + png(leftHalf(64, 64)).base64EncodedString(), "width": 64, "height": 64]]))
            }
            return (200, json(["request_id": "abc", "status_url": "https://queue.fal.run/fal-ai/birefnet/requests/abc/status",
                               "response_url": "https://queue.fal.run/fal-ai/birefnet/requests/abc"]))
        }
        let img = photo(120, 80)
        let run = await SubjectEngines.run(img, choice: .engine("fal"))
        #expect(run.engineID == "fal" && run.notice == nil)
        #expect(run.mask.width == 120 && run.mask.height == 80)
        let s = sides(run.mask)
        #expect(s.left > 0.9 && s.right < 0.1)
        let (submit, body) = try #require(StubProtocol.seen.first)
        #expect(submit.url?.absoluteString == "https://queue.fal.run/fal-ai/birefnet/v2")
        #expect(submit.value(forHTTPHeaderField: "Authorization") == "Key f-test")
        let b = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(b["mask_only"] as? Bool == true)
        #expect(b["model"] as? String == "Portrait")
        #expect((b["image_url"] as? String)?.hasPrefix("data:image/jpeg;base64,") == true)
        // polls the URLs fal returned, not ones built from the model id
        #expect(StubProtocol.seen.dropFirst().allSatisfy { $0.0.url!.absoluteString.contains("/fal-ai/birefnet/requests/abc") })
    }

    @Test func replicatePollsAndUsesTheCutoutsAlpha() async throws {
        SubjectCloudService.replicate.key = "r8_test"
        StubProtocol.handler = { req, _ in
            let u = req.url!.absoluteString
            if u == "https://api.replicate.com/v1/predictions" {
                return (201, json(["id": "p1", "status": "starting", "urls": ["get": "https://api.replicate.com/v1/predictions/p1"]]))
            }
            if u.hasSuffix("/predictions/p1") {
                return (200, json(["id": "p1", "status": "succeeded", "output": "https://replicate.delivery/out.png"]))
            }
            if u == "https://replicate.delivery/out.png" { return (200, png(cutout(40, 40))) }
            return (404, Data())
        }
        let run = await SubjectEngines.run(photo(80, 80), choice: .engine("replicate"))
        #expect(run.engineID == "replicate")
        let s = sides(run.mask)
        #expect(s.left > 0.9 && s.right < 0.1)
        let (create, body) = try #require(StubProtocol.seen.first)
        #expect(create.value(forHTTPHeaderField: "Authorization") == "Bearer r8_test")
        #expect(create.value(forHTTPHeaderField: "Prefer") == "wait=60")
        let b = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(b["version"] as? String == SubjectSettings.defaultReplicateVersion)
        let input = try #require(b["input"] as? [String: Any])
        #expect((input["image"] as? String)?.hasPrefix("data:image/jpeg;base64,") == true)
        // the key goes to Replicate's API only, never to the file host
        let fetch = try #require(StubProtocol.seen.first { $0.0.url?.host == "replicate.delivery" })
        #expect(fetch.0.value(forHTTPHeaderField: "Authorization") == nil)
    }

    @Test func leonardoRemoveBgAlphaChannel() async throws {
        SubjectCloudService.leonardo.key = "leo-test"
        StubProtocol.handler = { _, _ in
            (200, json(["generateSync": ["results": [["dataB64": png(leftHalf(50, 50)).base64EncodedString(), "contentType": "image/png"]]]]))
        }
        let run = await SubjectEngines.run(photo(100, 100), choice: .engine("leonardo"))
        #expect(run.engineID == "leonardo")
        #expect(sides(run.mask).left > 0.9)
        let (req, body) = try #require(StubProtocol.seen.first)
        #expect(req.url?.absoluteString == "https://cloud.leonardo.ai/api/rest/v2/generationssync")
        #expect(req.value(forHTTPHeaderField: "Authorization") == "Bearer leo-test")
        let b = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(b["model"] as? String == "remove-bg")
        let params = try #require(b["parameters"] as? [String: Any])
        #expect(params["channels"] as? String == "alpha")
        let ref = ((params["guidances"] as? [String: Any])?["image_reference"] as? [[String: Any]])?.first?["image"] as? [String: Any]
        #expect(ref?["type"] as? String == "BASE64")

        // errors can come back with status 200
        StubProtocol.handler = { _, _ in (200, json(["errors": [["message": "Not enough credits", "extensions": ["code": "insufficient"]]]])) }
        await #expect(throws: SubjectError.self) { _ = try await CloudSubjectEngine(service: .leonardo).mask(for: photo()) }
    }

    @Test func customServerContract() async throws {
        SubjectSettings.customEndpoint = "http://localhost:9999/subject"
        SubjectCloudService.custom.key = "tok"
        StubProtocol.handler = { _, _ in (200, json(["mask": "data:image/png;base64," + png(leftHalf(30, 20)).base64EncodedString()])) }
        let run = await SubjectEngines.run(photo(), choice: .engine("custom"))
        #expect(run.engineID == "custom")
        #expect(sides(run.mask).left > 0.9)
        let (req, body) = try #require(StubProtocol.seen.last)
        #expect(req.url?.absoluteString == "http://localhost:9999/subject")
        #expect(req.value(forHTTPHeaderField: "Authorization") == "Bearer tok")
        let b = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(Array(b.keys) == ["image"])
        let sent = try #require(CloudEngine.decode(Data(base64Encoded: b["image"] as! String)!))
        #expect(sent.width == 120 && sent.height == 80)       // only the image, at its size (under the limit)

        // a plain PNG reply works too
        StubProtocol.handler = { _, _ in (200, png(leftHalf(30, 20))) }
        #expect(sides(await SubjectEngines.run(photo(), choice: .engine("custom")).mask).left > 0.9)
    }

    @Test func imagesAreScaledDownToTheServicesSize() async throws {
        SubjectSettings.customEndpoint = "http://localhost:9999/subject"
        StubProtocol.handler = { _, _ in (200, png(leftHalf(30, 20))) }
        let big = TestImages.cgImage(3000, 1500) { _, _ in (10, 20, 30) }
        let run = await SubjectEngines.run(big, choice: .engine("custom"))
        #expect(run.mask.width == 3000 && run.mask.height == 1500)
        let b = try #require(try JSONSerialization.jsonObject(with: StubProtocol.seen.last!.1) as? [String: Any])
        let sent = try #require(CloudEngine.decode(Data(base64Encoded: b["image"] as! String)!))
        #expect(sent.width == 2048 && sent.height == 1024)
    }

    @Test func cloudFailureFallsBackToTheDeviceWithANotice() async throws {
        SubjectCloudService.replicate.key = "bad"
        StubProtocol.handler = { _, _ in (401, json(["detail": "Invalid token."])) }
        let run = await SubjectEngines.run(photo(), choice: .auto)
        #expect(run.engineID == "vision")
        let notice = try #require(run.notice)
        #expect(notice.contains("Replicate") && notice.contains("401") && notice.contains("Apple Vision"))
        #expect(run.mask.width == 120 && run.mask.height == 80)

        // offline
        StubProtocol.handler = nil      // the fake server answers 500
        #expect(await SubjectEngines.run(photo(), choice: .cloud).notice?.contains("Replicate") == true)
    }

    @Test func notConfiguredEngineThrowsAReadableError() async {
        await #expect(throws: SubjectError.notConfigured("Add your fal key in Settings ▸ AI & Remove.")) {
            _ = try await CloudSubjectEngine(service: .fal).mask(for: photo())
        }
    }

    // MARK: Into the renderers

    @Test func preparedSubjectIsKeptAndRendered() async throws {
        SubjectSettings.customEndpoint = "http://localhost:9999/subject"
        StubProtocol.handler = { _, _ in (200, json(["mask": png(leftHalf(40, 40)).base64EncodedString()])) }
        let base = CIImage(cgImage: photo(200, 100))
        let key = "test-\(UUID().uuidString)"
        let (engine, notice) = await SubjectMasker.prepare(base: base, key: key, choice: .auto, persist: true)
        #expect(engine == SubjectCloudService.custom.label && notice == nil)
        #expect(SubjectMaskStore.engine(for: key) == "custom")

        // a later render (memory cache gone, as after a relaunch) reads it from disk: no network
        SubjectMasker.forget(key)
        StubProtocol.seen = []
        let preview = CIImage(cgImage: photo(100, 50))
        let m = try #require(SubjectMasker.mask(for: preview, key: key))
        #expect(m.extent == preview.extent)
        let cg = try #require(AIMasks.ctx.createCGImage(m, from: m.extent))
        let s = sides(SubjectEngines.matte(cg))
        #expect(s.left > 0.9 && s.right < 0.1)
        #expect(StubProtocol.seen.isEmpty)

        // Select Background is its inverse
        let bg = DocumentMasks.compute(.background, base: preview, key: key)
        let bgs = sides(SubjectEngines.matte(try #require(AIMasks.ctx.createCGImage(bg, from: bg.extent))))
        #expect(bgs.left < 0.1 && bgs.right > 0.9)

        // switching to Apple Vision drops the kept subject
        SubjectSettings.processing = .device
        _ = await SubjectMasker.prepare(base: base, key: key, persist: true)
        #expect(SubjectMaskStore.engine(for: key) == nil)
    }

    @Test func documentMasksUseTheEngine() async throws {
        SubjectSettings.customEndpoint = "http://localhost:9999/subject"
        StubProtocol.handler = { _, _ in (200, json(["mask": png(leftHalf(40, 40)).base64EncodedString()])) }
        let base = CIImage(cgImage: photo(160, 90))
        let (m, notice) = await DocumentMasks.compute(.subject, base: base, key: UUID().uuidString, subject: .auto)
        #expect(notice == nil)
        let s = sides(SubjectEngines.matte(try #require(AIMasks.ctx.createCGImage(m, from: m.extent))))
        #expect(s.left > 0.9 && s.right < 0.1)
        // shapes that don't read the subject never call it
        StubProtocol.seen = []
        _ = await DocumentMasks.compute(.linear(x1: 0, y1: 0, x2: 0, y2: 1), base: base, key: UUID().uuidString, subject: .auto)
        #expect(StubProtocol.seen.isEmpty)
    }

    // MARK: The downloaded model

    @Test func modelInstallsFromALocalFileAndRuns() async throws {
        defer { try? SubjectModel.uninstall() }
        let file = tmp.appendingPathComponent("tiny.mlmodel")
        #expect(SubjectModel.folder.path.hasPrefix(FileManager.default.temporaryDirectory.path))
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        try TinyModel.write(to: file)
        #expect(!SubjectModel.isInstalled)
        try await SubjectModel.install(package: file)
        #expect(SubjectModel.isInstalled)
        #expect(SubjectModel.compiled.path.hasPrefix(tmp.path))         // never the user's Application Support
        // Device ▸ automatic now means the model, with Apple Vision behind it
        #expect(SubjectEngines.plan().engines.map(\.id) == ["model", "vision"])
        let img = TestImages.cgImage(64, 32) { x, _ in x < 32 ? (0, 0, 0) : (255, 255, 255) }
        let run = await SubjectEngines.run(img, choice: .device)
        #expect(run.engineID == "model" && run.notice == nil)
        #expect(run.mask.width == 64 && run.mask.height == 32)
        let s = sides(run.mask)
        #expect(s.right > s.left + 0.15)        // sigmoid(1) vs sigmoid(0)

        try SubjectModel.uninstall()
        #expect(!SubjectModel.isInstalled)
        SubjectSettings.device = .model
        let p = SubjectEngines.plan()
        #expect(p.primary.id == "vision" && p.note?.contains("isn't installed") == true)
    }

    @Test func aFileThatIsntASegmentationModelIsRefused() async throws {
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        let bad = tmp.appendingPathComponent("bad.mlmodel")
        try Data("not a model".utf8).write(to: bad)
        await #expect(throws: (any Error).self) { try await SubjectModel.install(package: bad) }
        #expect(!SubjectModel.isInstalled)
    }

    @Test func modelOutputsLogitsProbabilitiesOrBytes() throws {
        let arr = try MLMultiArray(shape: [1, 1, 1, 3], dataType: .float32)
        arr[0] = -10; arr[1] = 0; arr[2] = 10
        var g = SubjectEngines.greyBytesOf(try SubjectModelRunner.mask(from: arr, logits: true))
        #expect(g[0] < 5 && abs(Int(g[1]) - 128) < 3 && g[2] > 250)
        arr[0] = 0; arr[1] = 0.5; arr[2] = 1
        g = SubjectEngines.greyBytesOf(try SubjectModelRunner.mask(from: arr, logits: false))
        #expect(g[0] == 0 && abs(Int(g[1]) - 128) < 3 && g[2] == 255)
        arr[0] = 0; arr[1] = 128; arr[2] = 255
        g = SubjectEngines.greyBytesOf(try SubjectModelRunner.mask(from: arr, logits: false))
        #expect(g[0] == 0 && abs(Int(g[1]) - 128) < 3 && g[2] == 255)
    }

    // MARK: Pieces

    @Test func matteAndFit() {
        #expect(sides(SubjectEngines.matte(cutout(20, 20))).left > 0.95)
        #expect(sides(SubjectEngines.matte(leftHalf(20, 20))).left > 0.95)
        let m = SubjectEngines.fit(SubjectEngines.matte(leftHalf(30, 20)), to: photo(300, 200))
        #expect(m.width == 300 && m.height == 200)
        let s = sides(m)
        #expect(s.left > 0.9 && s.right < 0.1)
    }

    @Test func subjectKeyIsStableAndFollowsGeometry() {
        let url = URL(fileURLWithPath: "/tmp/a.jpg")
        var t = TransformParams()
        let a = SubjectKey.photo(url: url, quarterTurns: 0, transform: t)
        #expect(a == SubjectKey.photo(url: url, quarterTurns: 0, transform: t))
        #expect(a != SubjectKey.photo(url: url, quarterTurns: 1, transform: t))
        #expect(a != SubjectKey.photo(url: URL(fileURLWithPath: "/tmp/b.jpg"), quarterTurns: 0, transform: t))
        t.rotate = 2
        #expect(a != SubjectKey.photo(url: url, quarterTurns: 0, transform: t))
    }
}
}
