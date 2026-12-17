import Foundation
import PhotonCore

/// Harness flags for Photoshop files (owner: PSD agent):
///
///   --open-psd <file.psd>        open a Photoshop file (its document is saved beside it)
///   --ps-export-psd <out.psd>    Save a Copy as PSD of the active document, without the panel
///   --ps-export-as-psd           show Export As with PSD chosen
extension PSHarness {
    /// Right after the files flags, so the other features' flags act on the opened document.
    static func psdOpen(_ a: [String], session: DocumentSession) async {
        for path in values(a, "--open-psd") {
            let m = await session.openPSDNow(URL(fileURLWithPath: path))
            print("ps-psd: opened", path, "->", m?.fileURL?.path ?? "(untitled)",
                  "layers:", m?.document.allLayers.map { "\($0.name)[\($0.kindLabel)]" } ?? [])
        }
    }

    /// After the other features' flags, so the export has their changes.
    static func psdExport(_ a: [String], session: DocumentSession) async {
        if let d = session.active, let out = value(a, "--ps-export-psd") {
            switch await DocumentSession.writePSD(d.document, renderer: d.renderer, to: URL(fileURLWithPath: out)) {
            case .success(let r): print("ps-psd: saved", out, "\(r.width)x\(r.height)", "layers:", r.layers, "bytes:", r.bytes, DocumentSession.describe(r))
            case .failure(let e): print("ps-psd: save failed", e.localizedDescription)
            }
        }
        if a.contains("--ps-export-as-psd"), session.active != nil {
            DocExportSheet.startWithPSD = true
            session.sheet = .exportAs
            try? await Task.sleep(for: .milliseconds(600))
        }
    }
}
