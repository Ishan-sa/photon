import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import PhotonCore

/// API keys go to the service they belong to and nowhere else: not into messages, not to other
/// hosts. Photos go out without their metadata.
@Suite struct KeyLeakTests {
    let key = "test-key-not-real-1234567890"

    @Test(arguments: ["Bearer ", "Key ", ""])
    func aServersErrorNeverShowsTheKey(_ scheme: String) throws {
        var req = URLRequest(url: URL(string: "https://x.test/inpaint")!)
        req.setValue(scheme + key, forHTTPHeaderField: scheme.isEmpty ? "x-goog-api-key" : "Authorization")
        let r = HTTPURLResponse(url: req.url!, statusCode: 500, httpVersion: nil, headerFields: nil)!
        for body in ["echo: Authorization: \(scheme)\(key)", "{\"error\":{\"message\":\"bad key \(key)\"}}", "{\"detail\":\"\(key)\"}"] {
            do { try CloudEngine.check(r, Data(body.utf8), service: "Your server", sent: req); Issue.record("no error") } catch {
                #expect(!error.localizedDescription.contains(key), "\(error.localizedDescription)")
                #expect(error.localizedDescription.contains("500"))
            }
        }
    }

    @Test func theKeyFollowsOnlyToTheServicesOwnHosts() {
        for bad in ["https://evil.test/status", "http://queue.fal.run/x", "https://fal.run.evil.test/x", "https://notfal.run/x", "file:///etc/hosts"] {
            #expect(CloudEngine.follow(URL(string: bad)!, domain: "fal.run", authorization: "Key \(key)") == nil, "\(bad)")
        }
        let ok = CloudEngine.follow(URL(string: "https://queue.fal.run/x/status")!, domain: "fal.run", authorization: "Key \(key)")
        #expect(ok?.value(forHTTPHeaderField: "Authorization") == "Key \(key)")
    }

    @Test func whatGoesOutHasNoLocationOrCamera() throws {
        let u = TestImages.dir().appendingPathComponent("gps.jpg")
        TestImages.write(TestImages.cgImage(40, 30) { _, _ in (90, 80, 70) }, to: u, type: .jpeg, props: [
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 25.2, kCGImagePropertyGPSLatitudeRef: "N", kCGImagePropertyGPSLongitude: 55.3, kCGImagePropertyGPSLongitudeRef: "E"],
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "ACME", kCGImagePropertyTIFFModel: "C1"],
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2026:01:02 03:04:05"],
        ])
        func props(_ d: Data) -> [CFString: Any] {
            CGImageSourceCreateWithData(d as CFData, nil).flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] } ?? [:]
        }
        #expect(props(try Data(contentsOf: u))[kCGImagePropertyGPSDictionary] != nil)         // the photo has it
        let cg = try #require(CloudEngine.decode(try Data(contentsOf: u)))
        for d in [CloudEngine.png(cg), CloudSubjectEngine.jpeg(cg), CloudSubjectEngine.jpeg(cg, under: 1000), CloudEngine.png(CloudEngine.pad(cg, to: 64, fill: nil))] {
            let p = props(d)
            #expect(p[kCGImagePropertyGPSDictionary] == nil)
            #expect((p[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFMake] == nil)
            #expect((p[kCGImagePropertyExifDictionary] as? [CFString: Any])?[kCGImagePropertyExifDateTimeOriginal] == nil)
        }
    }
}
