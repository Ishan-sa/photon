import AppKit
import PhotonCore
import SwiftUI

/// File ▸ Automate ▸ Crop and Straighten Photos: each print on the scan opens as its own document,
/// "scan copy", "scan copy 2"…; with a selection, only those inside it. No dialog, as in Photoshop.
@MainActor enum CropStraighten {
    private(set) static var running = false

    static func run(_ doc: DocumentModel?, done: @escaping () -> Void = {}) {
        guard let doc, !running else { return done() }
        if doc.transformState.isActive { doc.commitTransform() }
        running = true
        let document = doc.document, package = doc.package, layer = doc.activeLayerID, selection = doc.selection
        Task.detached(priority: .userInitiated) {
            var homes: [DocumentPackage] = []
            let result = Result {
                try CropAndStraighten.documents(from: document, layer: layer, selection: selection, renderer: DocumentRenderer(package: package), package: { _ in
                    let p = try DocumentPackage.newUntitled()
                    homes.append(p)
                    return p
                })
            }
            // their own new, unnamed packages
            if case .failure = result { for p in homes { try? FileManager.default.removeItem(at: p.directory) } }
            await MainActor.run {
                running = false
                let session = DocumentSession.shared
                switch result {
                case .failure(let e): session.alert = e.localizedDescription
                case .success(let made): for m in made { session.open(m.document, in: m.package, named: session.copyName(of: doc)) }
                }
                done()
            }
        }
    }
}
