import AppKit
import PhotonCore
import SwiftUI

/// Harness flags:
///   --ps-two-windows         shows the document in a second window of another size, and prints how
///                            often the canvases are placed again once both should be at rest.
///   --ps-layout-stress <n>   resizes the document window n times, as fast as it can lay out, with
///                            panels folding and the zoom changing. A view that changes the app's
///                            data while it's being laid out makes macOS stop the app here ("more
///                            Update Constraints passes than there are views").
extension PSHarness {
    static var secondWindow: NSWindow?

    static func twoWindows(_ a: [String]) async {
        guard a.contains("--ps-two-windows") else { return }
        for _ in 0..<50 where DocumentSession.shared.active?.viewSize.width ?? 0 == 0 { try? await Task.sleep(for: .milliseconds(100)) }
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1150, height: 720), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.alphaValue = 0
        w.ignoresMouseEvents = true
        w.contentView = NSHostingView(rootView: ContentView(model: LibraryModel()))
        secondWindow = w
        w.orderBack(nil)
        try? await Task.sleep(for: .seconds(2))
        let before = DocCanvasNSView.placed
        try? await Task.sleep(for: .seconds(2))
        let again = DocCanvasNSView.placed - before
        let shown = DocCanvasNSView.live.allObjects.filter { $0.window != nil }
        // the first window goes on speaking for the document; once it's gone, the second does
        let first = shown.first { $0.window !== w }, second = shown.first { $0.window === w }
        let one = first?.bounds.size == DocumentSession.shared.active?.viewSize
        if !one { print("two windows: document", DocumentSession.shared.active?.viewSize ?? .zero, "canvases", shown.map { "\($0.bounds.size) key:\($0.window?.isKeyWindow ?? false) own:\($0.window === w) speaks:\($0.speaks) doc:\($0.doc === DocumentSession.shared.active)" }) }
        let content = first?.window?.contentView
        first?.window?.contentView = nil
        try? await Task.sleep(for: .milliseconds(400))
        let two = second != nil && second?.bounds.size == DocumentSession.shared.active?.viewSize
        _ = content
        print(shown.count == 2 && again < 10 && one && two ? "PASS" : "FAIL", "two windows:", shown.count, "canvases, placed", again, "times in 2 s at rest; first one's size used:", one, "then the second's:", two)
    }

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
