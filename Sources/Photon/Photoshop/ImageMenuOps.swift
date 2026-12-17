import AppKit
import PhotonCore
import SwiftUI

// Owner: transform agent. Image menu (Image Size, Canvas Size, Image Rotation, Trim, Reveal All)
// and the Crop tool on the canvas.

struct PSCropState {
    var isActive: Bool { false }   // stub
}

final class PSCropToolHandler: CanvasToolHandler {
    static let shared = PSCropToolHandler()
    func down(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {}
    func drag(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {}
    func up(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {}
}

extension DocumentModel {
    func rotateCanvas(quarterTurns: Int) {}
    func flipCanvas(horizontal: Bool) {}
    func trim() {}
    func revealAll() {}
}

/// Image ▸ Image Size… (⌥⌘I)
struct ImageSizeSheet: View {
    @Bindable var doc: DocumentModel
    @Environment(\.dismiss) private var dismiss
    var body: some View { Text("Image Size").padding().frame(width: 360) }   // stub
}

/// Image ▸ Canvas Size… (⌥⌘C)
struct CanvasSizeSheet: View {
    @Bindable var doc: DocumentModel
    @Environment(\.dismiss) private var dismiss
    var body: some View { Text("Canvas Size").padding().frame(width: 360) }   // stub
}
