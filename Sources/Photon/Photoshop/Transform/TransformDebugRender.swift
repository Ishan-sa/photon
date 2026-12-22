import AppKit
import PhotonCore
import SwiftUI

/// Harness only (--ps-transform-png): draws the canvas as layer outlines plus the active tool's
/// overlay to a PNG, so Move / Free Transform / Crop drawing can be checked without the real
/// canvas view and compositor.
@MainActor enum TransformDebugRender {
    static func write(doc: DocumentModel, session: DocumentSession, to url: URL) {
        let size = CGSize(width: 1200, height: 800)
        let canvas = doc.document.size
        let scale = min((size.width - 80) / canvas.width, (size.height - 80) / canvas.height)
        let mapping = CanvasMapping(scale: scale, center: CGPoint(x: size.width / 2, y: size.height / 2), rotation: 0, canvasSize: canvas)
        doc.viewScale = scale
        let handler = CanvasTools.handler(for: session.tool, doc: doc)
        let overlay = handler?.overlay(doc: doc, session: session, mapping: mapping)
        let view = ZStack(alignment: .topLeading) {
            Color(white: 0.16)
            LayerSketch(doc: doc.document, mapping: mapping)
            if let overlay { overlay }
        }
        .frame(width: size.width, height: size.height)
        let r = ImageRenderer(content: view)
        r.scale = 1
        guard let cg = r.cgImage else { print("ps-transform-png: render failed"); return }
        try? DocumentPackage.writePNG(cg, to: url)
        print("ps-transform-png:", url.path)
    }
}

extension TransformDebugRender {
    /// --ps-sheet-png imageSize|canvasSize:out.png — the sheet drawn offscreen (real AppKit controls).
    static func writeSheet(_ spec: String, doc: DocumentModel) {
        let parts = spec.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return }
        let view: AnyView
        switch parts[0] {
        case "canvasSize": view = AnyView(CanvasSizeSheet(doc: doc))
        case "rotateCanvas":                                         // as it opens with a line that falls to the right
            doc.ruler = RulerMeasure(.zero, CGPoint(x: 700, y: 60))
            view = AnyView(RotateCanvasSheet(doc: doc))
        default: view = AnyView(ImageSizeSheet(doc: doc))
        }
        let host = NSHostingView(rootView: view.environment(\.colorScheme, .dark).background(Color(white: 0.18)))
        host.appearance = NSAppearance(named: .darkAqua)
        host.frame = CGRect(origin: .zero, size: host.fittingSize)
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))      // its fields fill in as it appears
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: parts[1]))
        print("ps-sheet-png:", parts[1])
    }
}

/// The canvas and each placed layer's turned box, labelled.
private struct LayerSketch: View {
    let doc: PhotonDocument
    let mapping: CanvasMapping

    var body: some View {
        Canvas { ctx, _ in
            let c = [CGPoint.zero, CGPoint(x: doc.size.width, y: 0), CGPoint(x: doc.size.width, y: doc.size.height), CGPoint(x: 0, y: doc.size.height)]
            var p = Path(); p.addLines(c.map(mapping.toView)); p.closeSubpath()
            ctx.fill(p, with: .color(Color(white: 0.92)))
            let colors: [Color] = [.orange, .teal, .purple, .pink, .green, .indigo]
            for (i, l) in doc.allLayers.filter({ $0.content.transform != nil }).enumerated() {
                guard let q = doc.corners(of: l) else { continue }
                var s = Path(); s.addLines(q.map(mapping.toView)); s.closeSubpath()
                let col = colors[i % colors.count]
                ctx.fill(s, with: .color(col.opacity(0.45)))
                ctx.stroke(s, with: .color(col), lineWidth: 1)
                // a mark on the content's top-left corner shows turns and flips
                ctx.fill(Path(ellipseIn: CGRect(x: mapping.toView(q[0]).x - 4, y: mapping.toView(q[0]).y - 4, width: 8, height: 8)), with: .color(col))
                let mid = q.reduce(CGPoint.zero) { CGPoint(x: $0.x + $1.x / 4, y: $0.y + $1.y / 4) }
                ctx.draw(Text(l.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(.black), at: mapping.toView(mid))
            }
        }
    }
}
