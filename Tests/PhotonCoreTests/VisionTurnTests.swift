import CoreGraphics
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
        }
        #expect(checked >= 6)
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
