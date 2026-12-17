import AppKit
import PhotonCore
import SwiftUI

/// Harness only (--ps-mask-png out.png): the composite from the real renderer, the red mask
/// overlay when it's on, and the active tool's overlay, drawn offscreen to a PNG, so mask and
/// retouch work can be checked before the canvas view exists.
@MainActor enum MaskDebugRender {
    static func write(doc: DocumentModel, session: DocumentSession, to url: URL) {
        let size = CGSize(width: 1200, height: 900)
        let canvas = doc.document.size
        let scale = min((size.width - 60) / canvas.width, (size.height - 60) / canvas.height)
        let mapping = CanvasMapping(scale: scale, center: CGPoint(x: size.width / 2, y: size.height / 2), rotation: 0, canvasSize: canvas)
        let k = min(1, scale)
        let maskView = doc.maskToolState.viewMaskOnly ? doc.activeLayerID.flatMap { DocMaskEngine.greyMask($0, doc: doc.document, renderer: doc.renderer, scale: k) } : nil
        let composite = maskView ?? doc.renderer.cgImage(doc.renderer.render(doc.document, scale: k), colorSpace: doc.document.canvas.colorSpace)
        let red = doc.maskToolState.showOverlay
            ? doc.activeLayerID.flatMap { DocMaskEngine.redOverlay($0, doc: doc.document, renderer: doc.renderer, scale: k) } : nil
        let handler = CanvasTools.handler(for: session.tool, doc: doc)
        let overlay = handler?.overlay(doc: doc, session: session, mapping: mapping)
        let w = canvas.width * scale, h = canvas.height * scale
        let view = ZStack(alignment: .topLeading) {
            Color(white: 0.16)
            ForEach(Array([composite, red].compactMap { $0 }.enumerated()), id: \.offset) { _, img in
                Image(decorative: img, scale: 1).resizable().frame(width: w, height: h).position(mapping.center)
            }
            if let overlay { overlay }
        }
        .frame(width: size.width, height: size.height)
        let r = ImageRenderer(content: view)
        r.scale = 1
        guard let cg = r.cgImage else { print("ps-mask-png: render failed"); return }
        try? DocumentPackage.writePNG(cg, to: url)
        print("ps-mask-png:", url.path)
    }
}
