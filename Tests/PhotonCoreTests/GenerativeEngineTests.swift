import CoreGraphics
import Foundation
import Testing
@testable import PhotonCore

private func flat(_ w: Int, _ h: Int, _ c: (UInt8, UInt8, UInt8) = (0, 255, 0)) -> Data { CloudEngine.png(TestImages.cgImage(w, h) { _, _ in c }) }
private func json(_ x: Any) -> Data { try! JSONSerialization.data(withJSONObject: x) }
private func object(_ d: Data) -> [String: Any] { (try? JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:] }
private func picture(_ w: Int = 256, _ h: Int = 256) -> CGImage { TestImages.cgImage(w, h) { _, _ in (128, 128, 128) } }
private func mask(_ w: Int = 256, _ h: Int = 256) -> CGImage { TestImages.cgImage(w, h) { x, _ in x > 100 && x < 150 ? (255, 255, 255) : (0, 0, 0) } }

/// The engines' two extra abilities (several results, text to a picture) against a fake server
/// with made-up keys: nothing here reaches the network or the Keychain.
extension CloudStubSuites {
@Suite(.serialized, .isolatedEngines) struct GenerativeEngineTests {
    init() { StubProtocol.seen = [] }

    private func ready(_ p: CloudProvider, _ key: String = "made-up-key", endpoint: String? = nil) -> CloudEngine {
        p.key = key; p.enabled = true
        if let endpoint { p.endpoint = endpoint }
        return CloudEngine(provider: p)
    }

    // MARK: Several results

    @Test func openAIGivesSeveralInOneRequest() async throws {
        let e = ready(.openai)
        StubProtocol.handler = { _, _ in (200, json(["data": (0..<3).map { _ in ["b64_json": flat(1024, 1024).base64EncodedString()] }])) }
        let out = try await e.inpaint(image: picture(), mask: mask(), prompt: "a lamp", count: 3)
        #expect(out.count == 3 && out.allSatisfy { $0.width == 256 && $0.height == 256 })
        #expect(StubProtocol.seen.count == 1)
        let body = String(decoding: StubProtocol.seen[0].1, as: UTF8.self)
        #expect(body.contains("name=\"n\"\r\n\r\n3\r\n"))
        #expect(body.contains("a lamp"))
    }

    @Test func geminiIsAskedOncePerResult() async throws {
        let e = ready(.gemini)
        StubProtocol.handler = { _, _ in (200, json(["candidates": [["content": ["parts": [
            ["text": "thinking", "thought": true],
            ["inlineData": ["mimeType": "image/png", "data": flat(64, 64, (255, 0, 0)).base64EncodedString()], "thought": true],
            ["inlineData": ["mimeType": "image/png", "data": flat(1024, 1024).base64EncodedString()]],
        ]]]]])) }
        let out = try await e.inpaint(image: picture(), mask: mask(), prompt: nil, count: 3)
        #expect(out.count == 3 && StubProtocol.seen.count == 3)
        // the picture, not the draft the model thought with
        let p = CAImage(cgImage: out[0]).pixel(128, 128)
        #expect(p.0 < 0.1 && p.1 > 0.9)
    }

    @Test func oneFailureOfThreeKeepsTheOthers() async throws {
        let e = ready(.gemini)
        nonisolated(unsafe) var n = 0
        StubProtocol.handler = { _, _ in
            n += 1
            if n == 2 { return (500, json(["error": ["message": "busy"]])) }
            return (200, json(["candidates": [["content": ["parts": [["inlineData": ["data": flat(1024, 1024).base64EncodedString()]]]]]]]))
        }
        #expect(try await e.inpaint(image: picture(), mask: mask(), prompt: nil, count: 3).count == 2)
        // and when none came back, the reason, in words
        StubProtocol.handler = { _, _ in (429, json(["error": ["message": "Too many requests"]])) }
        await #expect { _ = try await e.inpaint(image: picture(), mask: mask(), prompt: nil, count: 2) } throws: {
            $0.localizedDescription.contains("Too many requests")
        }
    }

    @Test func falTakesTheNumberAndItsHeldBackPicturesAreLeftOut() async throws {
        let e = ready(.fal)
        let url = "data:image/png;base64," + flat(256, 256).base64EncodedString()
        nonisolated(unsafe) var held = [false, true]
        StubProtocol.handler = { r, _ in
            let p = r.url!.path
            if r.httpMethod == "POST" { return (200, json(["request_id": "r1"])) }
            if p.hasSuffix("/status") { return (200, json(["status": "COMPLETED"])) }
            return (200, json(["images": [["url": url], ["url": url]], "has_nsfw_concepts": held]))
        }
        #expect(try await e.inpaint(image: picture(), mask: mask(), prompt: "x", count: 2).count == 1)
        #expect(object(StubProtocol.seen[0].1)["num_images"] as? Int == 2)
        held = [true, true]
        await #expect { _ = try await e.inpaint(image: picture(), mask: mask(), prompt: "x", count: 2) } throws: {
            $0.localizedDescription.contains("safety")
        }
    }

    @Test func askingForOneIsTheSameRequestAsBefore() async throws {
        let e = ready(.fal)
        let url = "data:image/png;base64," + flat(256, 256).base64EncodedString()
        StubProtocol.handler = { r, _ in
            if r.httpMethod == "POST" { return (200, json(["request_id": "r1"])) }
            return r.url!.path.hasSuffix("/status") ? (200, json(["status": "COMPLETED"])) : (200, json(["images": [["url": url]]]))
        }
        _ = try await e.inpaint(image: picture(), mask: mask(), prompt: "x")
        #expect(Set(object(StubProtocol.seen[0].1).keys) == ["prompt", "image_url", "mask_url", "output_format"])
    }

    @Test func whatAnEngineCanDoIsKnown() {
        #expect(GenerativeEngines.limit(ContentAwareEngine()) == 3)
        #expect(GenerativeEngines.limit(CloudEngine(provider: .openai)) == 4)
        #expect(GenerativeEngines.destination(ContentAwareEngine()) == nil)
        #expect(GenerativeEngines.destination(CloudEngine(provider: .gemini)) == "Google Gemini")
        CloudProvider.custom.endpoint = "https://user:secret@paint.example.org:8080/fill?token=secret"
        #expect(GenerativeEngines.destination(CloudEngine(provider: .custom)) == "your server (paint.example.org)")
        #expect(GenerativeEngines.drawing(from: [ContentAwareEngine(), CloudEngine(provider: .fal)]).map(\.id) == ["cloud-fal"])
    }

    // MARK: Text to a picture

    @Test func openAIText() async throws {
        let e = ready(.openai)
        StubProtocol.handler = { _, _ in (200, json(["data": [["b64_json": flat(1360, 768).base64EncodedString()]]])) }
        let out = try await e.generate(prompt: "a red door", width: 1920, height: 1080, count: 2)
        #expect(out.count == 1 && out[0].width == 1360)
        let (r, body) = StubProtocol.seen[0]
        #expect(r.url?.absoluteString == "https://api.openai.com/v1/images/generations")
        #expect(r.value(forHTTPHeaderField: "Authorization") == "Bearer made-up-key")
        let o = object(body)
        #expect(o["prompt"] as? String == "a red door" && o["n"] as? Int == 2 && o["model"] as? String == "gpt-image-2.6-sunburst")
        #expect(o["size"] as? String == "1360x768")
        // an older model has three sizes only
        CloudProvider.openai.model = "gpt-image-1"
        _ = try await e.generate(prompt: "a red door", width: 1920, height: 1080, count: 1)
        #expect(object(StubProtocol.seen[1].1)["size"] as? String == "1536x1024")
        _ = try await e.generate(prompt: "a red door", width: 800, height: 1000, count: 1)
        #expect(object(StubProtocol.seen[2].1)["size"] as? String == "1024x1536")
    }

    @Test func openAISizesAreOnesItTakes() {
        for (w, h) in [(1, 1), (100, 5000), (6000, 4000), (1080, 1350), (30000, 30000), (1920, 1080)] {
            let s = CloudEngine.openAISize(width: w, height: h)
            #expect(s.0 % 16 == 0 && s.1 % 16 == 0 && max(s.0, s.1) <= 3840)
            #expect(s.0 * s.1 >= 655_360 && s.0 * s.1 <= 8_294_400, "\(w)×\(h) → \(s)")
            #expect(Double(max(s.0, s.1)) / Double(min(s.0, s.1)) <= 3.0001, "\(w)×\(h) → \(s)")
        }
    }

    @Test func geminiText() async throws {
        let e = ready(.gemini)
        StubProtocol.handler = { _, _ in (200, json(["candidates": [["content": ["parts": [["inlineData": ["data": flat(864, 1184).base64EncodedString()]]]]]]])) }
        let out = try await e.generate(prompt: "a red door", width: 900, height: 1200, count: 2)
        #expect(out.count == 2 && StubProtocol.seen.count == 2)
        let c = object(StubProtocol.seen[0].1)["generationConfig"] as? [String: Any]
        #expect((c?["imageConfig"] as? [String: Any])?["aspectRatio"] as? String == "3:4")
        #expect(StubProtocol.seen[0].0.value(forHTTPHeaderField: "x-goog-api-key") == "made-up-key")
        #expect(StubProtocol.seen[0].0.url?.query == nil, "the key is never in the address")
    }

    @Test func falText() async throws {
        let e = ready(.fal)
        let url = "data:image/png;base64," + flat(1184, 880).base64EncodedString()
        StubProtocol.handler = { r, _ in
            if r.httpMethod == "POST" { return (200, json(["request_id": "r1"])) }
            return r.url!.path.hasSuffix("/status") ? (200, json(["status": "COMPLETED"])) : (200, json(["images": [["url": url]]]))
        }
        _ = try await e.generate(prompt: "a red door", width: 4000, height: 3000, count: 1)
        let (r, body) = StubProtocol.seen[0], o = object(body), s = o["image_size"] as? [String: Int]
        #expect(r.url?.absoluteString == "https://queue.fal.run/fal-ai/flux-pro/v1.1")
        let w = try #require(s?["width"]), h = try #require(s?["height"])
        #expect(w % 32 == 0 && h % 32 == 0 && w <= 1440 && abs(Double(w) / Double(h) - 4.0 / 3) < 0.05)
    }

    @Test func ownServerText() async throws {
        let e = ready(.custom, "", endpoint: "https://paint.example.org/fill")
        StubProtocol.handler = { _, _ in (200, flat(640, 480)) }
        let out = try await e.generate(prompt: "a red door", width: 640, height: 480, count: 2)
        #expect(out.count == 2)
        let o = object(StubProtocol.seen[0].1)
        #expect(o["image"] == nil && o["prompt"] as? String == "a red door" && o["width"] as? Int == 640 && o["height"] as? Int == 480)
    }

    @Test func noErrorCarriesTheKey() async throws {
        StubProtocol.handler = { r, _ in
            let said = (r.value(forHTTPHeaderField: "Authorization") ?? r.value(forHTTPHeaderField: "x-goog-api-key") ?? "")
            return (401, json(["error": ["message": "Bad key \(said)"]]))
        }
        for p in CloudProvider.allCases {
            let e = ready(p, "made-up-key-\(p.rawValue)", endpoint: p == .custom ? "https://paint.example.org/fill" : nil)
            for text in [true, false] {
                do {
                    if text { _ = try await e.generate(prompt: "x", width: 512, height: 512, count: 2) }
                    else { _ = try await e.inpaint(image: picture(), mask: mask(), prompt: "x", count: 2) }
                    Issue.record("\(p) should have failed")
                } catch {
                    #expect(!error.localizedDescription.contains("made-up-key"), "\(error.localizedDescription)")
                    #expect(error.localizedDescription.contains("401"))
                }
            }
        }
    }

    @Test func cancellingStopsTheWait() async throws {
        let e = ready(.fal)
        StubProtocol.handler = { r, _ in r.httpMethod == "POST" ? (200, json(["request_id": "r1"])) : (200, json(["status": "IN_PROGRESS"])) }
        let t = Task { try await e.inpaint(image: picture(), mask: mask(), prompt: "x", count: 2) }
        try await Task.sleep(for: .milliseconds(150))
        let start = ContinuousClock.now
        t.cancel()
        await #expect(throws: (any Error).self) { try await t.value }
        #expect(ContinuousClock.now - start < .seconds(5))
    }
}
}
