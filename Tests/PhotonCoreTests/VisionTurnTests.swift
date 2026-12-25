import CoreGraphics
import CoreText
import Foundation
import os
import Testing
import Vision
@testable import PhotonCore

struct VisionTurnTests {
    /// A Vision call made directly can freeze the app (see `VisionTurn`).
    @Test func everyVisionCallUsesItsThread() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources")
        let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
        var checked = 0
        for f in files where f.pathExtension == "swift" && f.lastPathComponent != "VisionTurn.swift" {
            let text = try String(contentsOf: f, encoding: .utf8)
            guard text.contains("import Vision") else { continue }
            checked += 1
            #expect(!text.contains("andler.perform(") && !text.contains(").perform(["), "\(f.lastPathComponent) calls Vision directly: use VisionTurn.perform")
            #expect(!text.contains("VNRecognizeTextRequest("), "\(f.lastPathComponent) reads text itself: use VisionTurn.readText")
        }
        #expect(checked >= 6)
    }

    /// The Neural Engine refused it: once more, on the processor. The first error is told if that fails too.
    @Test func refusedRequestsRunAgain() throws {
        struct Refused: Error, Equatable { var n: Int }
        var runs = 0
        func work(failing n: Int) -> () throws -> Void { { runs += 1; if runs <= n { throw Refused(n: runs) } } }
        try VisionTurn.again(work(failing: 0), prepare: { Issue.record("nothing failed"); return true })
        #expect(runs == 1)
        runs = 0; try VisionTurn.again(work(failing: 1), prepare: { true })
        #expect(runs == 2)
        runs = 0; #expect(throws: Refused(n: 1)) { try VisionTurn.again(work(failing: 2), prepare: { true }) }
        #expect(runs == 2)
        runs = 0; #expect(throws: Refused(n: 1)) { try VisionTurn.again(work(failing: 1), prepare: { false }) }
        #expect(runs == 1)
        #expect(VisionTurn.onProcessor(VNRecognizeTextRequest()))
        // reading text starts over, twice at most
        func answer(failing n: Int) -> (Int) throws -> Int { { a in runs += 1; if runs <= n { throw Refused(n: runs) }; return a } }
        for (failing, attempt) in [(0, 0), (1, 1), (2, 2)] { runs = 0; #expect(try VisionTurn.patiently(pauses: [0.01, 0.01], answer(failing: failing)) == attempt) }
        runs = 0; #expect(throws: Refused(n: 1)) { try VisionTurn.patiently(pauses: [0.01, 0.01], answer(failing: 3)) }
        #expect(runs == 3)
    }

    /// Texts read while every worker waits for other Vision requests: this hung for ever when they shared a thread,
    /// or when a text's caller held its worker.
    @Test(.timeLimit(.minutes(10))) func textsAreReadWhileWorkersWait() async throws {
        let c = try #require(CGContext(data: nil, width: 640, height: 160, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        c.setFillColor(.white); c.fill(CGRect(x: 0, y: 0, width: 640, height: 160)); c.textPosition = CGPoint(x: 40, y: 60)
        CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: "Harbour View", attributes: [kCTFontAttributeName as NSAttributedString.Key: CTFontCreateWithName("Georgia" as CFString, 64, nil)])), c)
        let cg = try #require(c.makeImage()), n = ProcessInfo.processInfo.activeProcessorCount * 2
        let texts = try await withThrowingTaskGroup(of: String?.self) { g in
            for _ in 0..<n {
                g.addTask { try? VisionTurn.perform([VNGeneratePersonInstanceMaskRequest()], on: VNImageRequestHandler(cgImage: cg)); return nil }
                g.addTask { try await VisionTurn.readText(cg).first?.topCandidates(1).first?.string ?? "" }
            }
            return try await g.reduce(into: [String]()) { if let t = $1 { $0.append(t) } }
        }
        #expect(texts == Array(repeating: "Harbour View", count: n))
    }

    /// Three callers per core, from tasks: this hung for ever when they called Vision themselves.
    /// (Alone it takes a second; among all the tests it waits its turn behind theirs, for minutes on a busy Mac.)
    @Test(.timeLimit(.minutes(10))) func manyCallersAtOnceAllFinish() async {
        let img = TestImages.cgImage(320, 240) { x, y in (UInt8(x % 256), UInt8(y), 90) }
        let callers = ProcessInfo.processInfo.activeProcessorCount * 3
        let done = await withTaskGroup(of: Int.self) { g in
            for _ in 0..<callers {
                g.addTask {
                    let h = VNImageRequestHandler(cgImage: img, options: [:])
                    try? VisionTurn.perform([VNGeneratePersonInstanceMaskRequest()], on: h)
                    try? VisionTurn.perform([VNHomographicImageRegistrationRequest(targetedCGImage: img, options: [:])], on: h)
                    return 1
                }
            }
            return await g.reduce(0, +)
        }
        #expect(done == callers)
    }

    /// Many short jobs from many threads: each caller gets its own answer.
    @Test func everyCallerGetsItsOwnAnswer() throws {
        let t = OwnThread("test.own-thread")
        let wrong = OSAllocatedUnfairLock(initialState: 0)
        OwnThread.perform(iterations: 16) { i in
            for k in 0..<500 where (try? t.sync { i * 1000 + k }) != i * 1000 + k { wrong.withLock { $0 += 1 } }
        }
        #expect(wrong.withLock { $0 } == 0)
        #expect(try t.sync { try t.sync { 7 } } == 7, "from the thread itself it runs at once instead of waiting for itself")
    }

    @Test func errorsReachTheCaller() {
        let empty = VNImageRequestHandler(data: Data(), options: [:])
        #expect(throws: (any Error).self) { try VisionTurn.perform([VNDetectFaceRectanglesRequest()], on: empty) }
    }
}

/// The Camera Raw window opens while the app is in Compose, whose panels are the document's. Asking
/// for its panels the usual way gives nothing: the window was empty but for a histogram.
@Test func cameraRawAsksForPhotosPanels() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let view = try String(contentsOf: root.appendingPathComponent("Sources/Photon/Photoshop/CameraRaw/CameraRawView.swift"), encoding: .utf8)
    let asks = view.components(separatedBy: "PanelContent(id:").dropFirst()
    #expect(asks.count >= 3)
    for a in asks { #expect(a.prefix(80).contains("cameraRaw: true"), "PanelContent(id:\(a.prefix(60))") }
}
