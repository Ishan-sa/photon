import CoreGraphics
import Foundation
import Testing
@testable import PhotonAgent
@testable import PhotonCore

/// A fake Select Subject server: answers every request with `reply` and counts them.
final class SubjectStub: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var reply: (Int, Data) = (500, Data())
    nonisolated(unsafe) static var count = 0
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.count += 1
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: Self.reply.0, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.reply.1)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

/// Each test in its own `EngineScope`: in-memory keys, its own settings, the fake server and
/// temporary folders, so the core tests running alongside (same process) never see them.
struct IsolatedSubjectEngines: TestTrait, SuiteTrait, TestScoping {
    var isRecursive: Bool { true }

    func provideScope(for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void) async throws {
        guard testCase != nil else { try await function(); return }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("photon-agent-subject-\(UUID().uuidString)", isDirectory: true)
        // a suite name that is a path keeps the settings file in the temporary folder, so
        // no empty plist is left in ~/Library/Preferences after the test
        let name = tmp.appendingPathComponent("settings").path
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [SubjectStub.self]
        let scope = EngineScope(keys: .init(), store: UserDefaults(suiteName: name)!, session: URLSession(configuration: c),
                                subjectMasks: tmp.appendingPathComponent("masks"), models: tmp.appendingPathComponent("models"))
        defer {
            try? FileManager.default.removeItem(at: tmp)
        }
        try await EngineScope.$current.withValue(scope) { try await function() }
    }
}

@Suite(.serialized, IsolatedSubjectEngines()) struct SubjectToolsTests {
    init() {
        _ = Sandbox.ready
        Self.reset()
    }

    static func reset() {
        SubjectStub.reply = (500, Data()); SubjectStub.count = 0
    }

    /// A mask PNG, white on the left half, as the server's JSON answer.
    static func serverMask() -> Data {
        let w = 40, h = 30
        var px = [UInt8](repeating: 0, count: w * h)
        for y in 0..<h { for x in 0..<(w / 2) { px[y * w + x] = 255 } }
        let cg = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(),
                         bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue), provider: CGDataProvider(data: Data(px) as CFData)!,
                         decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        return try! JSONSerialization.data(withJSONObject: ["mask": CloudEngine.png(cg).base64EncodedString()])
    }

    @Test func listsEnginesAndWhatAutoUses() async throws {
        let j = try await Sandbox.call("list_subject_engines", [:])
        let ids = j["engines"]?.array?.compactMap { $0["id"]?.string }
        #expect(ids == ["vision", "model", "fal", "replicate", "leonardo", "custom"])
        #expect(j["autoUses"] == "vision" && j["processing"] == "auto" && j["effectiveProcessing"] == "device")
        #expect(j["engines"]?.array?.first { $0["id"] == "model" }?["ready"] == false)

        SubjectSettings.customEndpoint = "http://localhost:9999/subject"
        let k = try await Sandbox.call("list_subject_engines", [:])
        #expect(k["autoUses"] == "custom" && k["effectiveProcessing"] == "cloud" && k["fallbacks"] == ["vision"])
    }

    @Test func commandLineOptions() throws {
        let (t, a) = try CLI.parse(["add-layer", "p.jpg", "develop", "--mask", "subject", "--subject-engine", "cloud"])
        #expect(t.name == "add_layer" && a["subject_engine"] == "cloud")
        let (u, b) = try CLI.parse(["subject-mask", "p.jpg", "--subject-engine", "fal", "--out", "m.png"])
        #expect(u.name == "subject_mask" && b["engine"] == "fal" && b["out"] == "m.png")
        #expect(try CLI.parse(["subject-engines"]).0.name == "list_subject_engines")
        #expect(try CLI.parse(["update-layer", "p.jpg", "0", "--subject-engine", "device"]).1["subject_engine"] == "device")
    }

    @Test func unknownEngineIsRefused() async throws {
        let d = Sandbox.dir(), p = Sandbox.photo(d)
        await #expect(throws: AgentError.self) {
            _ = try await Sandbox.call("add_layer", ["photo": .string(p.path), "kind": "develop", "mask": ["subject"], "subject_engine": "magic"])
        }
    }

    @Test func subjectMaskWithAppleVision() async throws {
        let d = Sandbox.dir(), p = Sandbox.photo(d)
        let out = d.appendingPathComponent("subject.png")
        let j = try await Sandbox.call("subject_mask", ["photo": .string(p.path), "engine": "vision", "out": .string(out.path)])
        #expect(j["engine"] == "vision")
        #expect(j["width"] == 96 && j["height"] == 64)
        #expect(FileManager.default.fileExists(atPath: out.path))
        #expect(SubjectStub.count == 0)
    }

    @Test func cloudSubjectIsKeptForThePhotoAndReused() async throws {
        SubjectSettings.customEndpoint = "http://localhost:9999/subject"
        SubjectStub.reply = (200, Self.serverMask())
        let d = Sandbox.dir(), p = Sandbox.photo(d)
        let j = try await Sandbox.call("subject_mask", ["photo": .string(p.path), "engine": "custom"])
        #expect(j["engine"] == "custom" && j["notice"] == nil)
        let cov = try #require(j["coverage"]?.number)
        #expect(abs(cov - 0.5) < 0.05)
        #expect(SubjectStub.count == 1)
        let ref = try PhotoRef.resolve(p.path)
        let key = Pipeline.subjectKey(try ref.source(), try ref.settings())
        #expect(SubjectMaskStore.engine(for: key) == "custom")

        // a subject mask with no engine named reuses it: no second call
        let a = try await Sandbox.call("add_layer", ["photo": .string(p.path), "kind": "develop", "mask": ["subject"]])
        #expect(a["subjectEngine"] == "custom")
        #expect(SubjectStub.count == 1)
        // masks that don't use the subject never run an engine
        _ = try await Sandbox.call("add_layer", ["photo": .string(p.path), "kind": "develop", "mask": ["linear:0,0,0,1"]])
        #expect(SubjectStub.count == 1)
        // naming Apple Vision goes back to it
        let v = try await Sandbox.call("update_layer", ["photo": .string(p.path), "layer": 0, "mask": ["background"], "subject_engine": "vision"])
        #expect(v["subjectEngine"] == "vision")
        #expect(SubjectMaskStore.engine(for: key) == nil)
    }

    @Test func cloudFailureFallsBackAndSaysWhy() async throws {
        SubjectCloudService.leonardo.key = "bad-key"
        SubjectStub.reply = (401, try JSONSerialization.data(withJSONObject: ["error": ["message": "Invalid API key"]]))
        let d = Sandbox.dir(), p = Sandbox.photo(d)
        let j = try await Sandbox.call("add_layer", ["photo": .string(p.path), "kind": "develop", "mask": ["subject"], "subject_engine": "cloud"])
        #expect(j["subjectEngine"] == "vision")
        let note = try #require(j["subjectNote"]?.string)
        #expect(note.contains("Leonardo") && note.contains("401") && note.contains("Apple Vision"))
        #expect(j["layers"]?.array?.count == 1)             // the layer is there either way
    }

    @Test func mcpListsTheToolsAndTheOption() async throws {
        let s = MCPServer()
        guard let line = await s.handle(JSON.object(["jsonrpc": "2.0", "id": 1, "method": "tools/list"]).serialized()) else { Issue.record("no reply"); return }
        let tools = try #require(try JSON.parse(line)["result"]?["tools"]?.array)
        #expect(tools.contains { $0["name"] == "list_subject_engines" })
        #expect(tools.contains { $0["name"] == "subject_mask" })
        let add = try #require(tools.first { $0["name"] == "add_layer" })
        #expect(add["inputSchema"]?["properties"]?["subject_engine"]?["enum"]?.array?.contains("fal") == true)
    }
}
