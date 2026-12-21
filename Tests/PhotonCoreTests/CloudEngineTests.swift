import Testing
import CoreGraphics
import Foundation
@testable import PhotonCore

/// Fake server: answers by URL and records what was sent.
final class StubProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: ((URLRequest, Data) -> (Int, Data))?
    nonisolated(unsafe) static var seen: [(URLRequest, Data)] = []
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var body = request.httpBody ?? Data()
        if body.isEmpty, let s = request.httpBodyStream {
            s.open(); var buf = [UInt8](repeating: 0, count: 65536)
            while s.hasBytesAvailable { let n = s.read(&buf, maxLength: buf.count); if n <= 0 { break }; body.append(buf, count: n) }
            s.close()
        }
        Self.seen.append((request, body))
        let (code, data) = Self.handler?(request, body) ?? (500, Data())
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

private func green(_ n: Int) -> Data { CloudEngine.png(TestImages.cgImage(n, n) { _, _ in (0, 255, 0) }) }
private func input(_ w: Int = 300, _ h: Int = 200) -> (CGImage, CGImage) {
    (TestImages.cgImage(w, h) { _, _ in (128, 128, 128) }, TestImages.cgImage(w, h) { x, _ in x > 100 && x < 150 ? (255, 255, 255) : (0, 0, 0) })
}
private func stubSession() -> URLSession {
    let c = URLSessionConfiguration.ephemeral
    c.protocolClasses = [StubProtocol.self]
    return URLSession(configuration: c)
}

/// Suites that share the fake server, the test Keychain service and the settings: one at a time.
@Suite(.serialized) enum CloudStubSuites {}

extension CloudStubSuites {
@Suite(.serialized, .disabled(if: ContinuousIntegration.isRunning,
                               "writes test keys to the login Keychain, which a CI runner doesn't have unlocked"))
struct CloudEngineTests {
    init() {
        KeychainStore.service = "com.ishansachdeva.photon.tests"    // never the real keys
        CloudHTTP.session = stubSession()
        StubProtocol.seen = []
    }

    @Test func openAIRequestAndResponse() async throws {
        CloudProvider.openai.key = "sk-test"; defer { CloudProvider.openai.key = nil }
        StubProtocol.handler = { _, _ in (200, try! JSONSerialization.data(withJSONObject: ["data": [["b64_json": green(1024).base64EncodedString()]]])) }
        let (img, mask) = input()
        let out = try await CloudEngine(provider: .openai).inpaint(image: img, mask: mask, prompt: nil)
        #expect(out.width == 300 && out.height == 200)
        let (req, body) = try #require(StubProtocol.seen.last)
        #expect(req.url?.absoluteString == "https://api.openai.com/v1/images/edits")
        #expect(req.value(forHTTPHeaderField: "Authorization") == "Bearer sk-test")
        let text = String(decoding: body, as: UTF8.self)
        #expect(text.contains("name=\"image[]\"") && text.contains("name=\"mask\"") && text.contains("name=\"prompt\""))
    }

    @Test func geminiReadsInlineImage() async throws {
        CloudProvider.gemini.key = "g-test"; defer { CloudProvider.gemini.key = nil }
        StubProtocol.handler = { _, _ in
            (200, try! JSONSerialization.data(withJSONObject: ["candidates": [["content": ["parts": [["text": "done"], ["inlineData": ["mimeType": "image/png", "data": green(512).base64EncodedString()]]]]]]]))
        }
        let (img, mask) = input()
        _ = try await CloudEngine(provider: .gemini).inpaint(image: img, mask: mask, prompt: "remove")
        let (req, _) = try #require(StubProtocol.seen.last)
        #expect(req.url!.absoluteString.hasSuffix(":generateContent"))
        #expect(req.value(forHTTPHeaderField: "x-goog-api-key") == "g-test")
    }

    @Test func falQueueFlow() async throws {
        CloudProvider.fal.key = "f-test"; defer { CloudProvider.fal.key = nil }
        StubProtocol.handler = { req, _ in
            let u = req.url!.absoluteString
            if u.hasSuffix("/status") { return (200, try! JSONSerialization.data(withJSONObject: ["status": "COMPLETED"])) }
            if u.contains("/requests/") {
                return (200, try! JSONSerialization.data(withJSONObject: ["images": [["url": "data:image/png;base64," + green(512).base64EncodedString()]]]))
            }
            return (200, try! JSONSerialization.data(withJSONObject: ["request_id": "abc"]))
        }
        let (img, mask) = input()
        _ = try await CloudEngine(provider: .fal).inpaint(image: img, mask: mask, prompt: nil)
        #expect(StubProtocol.seen.first?.0.value(forHTTPHeaderField: "Authorization") == "Key f-test")
        #expect(StubProtocol.seen.count >= 3)
    }

    @Test func customServerAndErrors() async throws {
        CloudProvider.custom.endpoint = "http://localhost:9999/inpaint"; defer { CloudProvider.custom.endpoint = "" }
        StubProtocol.handler = { _, _ in (200, green(256)) }
        let (img, mask) = input()
        _ = try await CloudEngine(provider: .custom).inpaint(image: img, mask: mask, prompt: nil)
        let body = try JSONSerialization.jsonObject(with: StubProtocol.seen.last!.1) as! [String: Any]
        #expect(body["image"] is String && body["mask"] is String)
        // a bad key comes back as a readable message
        CloudProvider.openai.key = "bad"; defer { CloudProvider.openai.key = nil }
        StubProtocol.handler = { _, _ in (401, try! JSONSerialization.data(withJSONObject: ["error": ["message": "Incorrect API key"]])) }
        await #expect(throws: InpaintError.self) { try await CloudEngine(provider: .openai).inpaint(image: img, mask: mask, prompt: nil) }
    }

    @Test func openAIMaskIsTransparentWhereToFill() {
        let m = CloudEngine.alphaMask(TestImages.cgImage(4, 1) { x, _ in x < 2 ? (255, 255, 255) : (0, 0, 0) })
        var px = [UInt8](repeating: 0, count: 16)
        let ctx = CGContext(data: &px, width: 4, height: 1, bitsPerComponent: 8, bytesPerRow: 16,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(m, in: CGRect(x: 0, y: 0, width: 4, height: 1))
        #expect(px[3] == 0 && px[15] == 255)
    }
}
}
