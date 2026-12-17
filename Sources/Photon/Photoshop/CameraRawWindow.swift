import AppKit
import PhotonCore
import SwiftUI

// Owner: camera raw agent. Filter ▸ Camera Raw Filter… (⇧⌘A): the Develop panels for one image
// layer's settings, with its own preview, OK and Cancel.

@MainActor enum CameraRawWindow {
    static func open(layer: UUID, in doc: DocumentModel) {}
}

extension PSHarness {
    static func cameraRaw(_ a: [String], session: DocumentSession) async {}   // stub: this feature's harness flags
}
