import AppKit
import PhotonCore

/// Harness flag:
///   --ps-layout-stress <n>   resizes the document window n times, as fast as it can lay out, with
///                            panels folding and the zoom changing. A view that changes the app's
///                            data while it's being laid out makes macOS stop the app here ("more
///                            Update Constraints passes than there are views").
extension PSHarness {
    static func layoutStress(_ a: [String], session: DocumentSession) async {
        guard let n = value(a, "--ps-layout-stress").flatMap(Int.init), let w = NSApp.windows.first(where: { $0.isVisible && !($0 is NSPanel) }) else { return }
        let start = w.frame
        var rng = SystemRandomNumberGenerator()
        let before = (DocCanvasNSView.placed, DocCanvasNSView.changedWhilePlacing)
        for i in 0..<n {
            let size = NSSize(width: CGFloat.random(in: 900...1900, using: &rng), height: CGFloat.random(in: 600...1100, using: &rng))
            w.setFrame(NSRect(origin: start.origin, size: size), display: true)
            if i % 5 == 0 { session.active?.viewScale = CGFloat.random(in: 0.2...2, using: &rng) }
            w.contentView?.needsUpdateConstraints = true
            w.layoutIfNeeded()
            await Task.yield()
        }
        w.setFrame(start, display: true)
        try? await Task.sleep(for: .milliseconds(300))
        let canvas = DocCanvasNSView.live.allObjects.first { $0.window === w }
        let same = canvas.map { $0.bounds.size == session.active?.viewSize } ?? false
        let placed = DocCanvasNSView.placed - before.0, changed = DocCanvasNSView.changedWhilePlacing - before.1
        print(changed == 0 && placed > 20 && same ? "PASS" : "FAIL", "layout stress: placed", placed, "times,", changed, "of them changed what other views watch;", same ? "the canvas size is right" : "THE CANVAS SIZE IS WRONG \(String(describing: session.active?.viewSize)) \(String(describing: canvas?.bounds.size))")
    }
}
