import AppKit
import Foundation
import PhotonCore

/// Harness flags for documents and files (owner: files agent):
///
///   --new-doc WxH[:white|black|transparent|#rrggbb]   a new untitled document
///   --doc <file.photon>                              open a document (or a photo, which makes one beside it)
///   --edit-in-ps                                     Edit in Photoshop Mode on the current library photo
///   --place <file>                                   place an image into the active document (repeatable)
///   --ps-paste                                       paste the pasteboard's image into the active document
///   --ps-save <path.photon>                          save the active document there (Save As, no panel)
///   --ps-export <file.jpg|png|tif|heic>              flattened export of the active document
///   --ps-recover                                     offer recovery as at launch (answer: PHOTON_RECOVER=recover|discard);
///                                                    needs PHOTON_SUPPORT_DIR, as autosave does in the harness
///   --ps-autosave                                    write unsaved documents' recovery files now
///   --ps-wait <seconds>                              wait (e.g. for an outside change to be picked up)
extension PSHarness {
    static func files(_ a: [String], session: DocumentSession, library: LibraryModel) async {
        session.library = library
        if let spec = value(a, "--new-doc") {
            let parts = spec.split(separator: ":", maxSplits: 1).map(String.init)
            let dims = parts[0].lowercased().split(separator: "x").compactMap { Int($0) }
            var bg = DocumentBackground.white, color = RGB(1, 1, 1)
            if parts.count > 1 {
                if let b = DocumentBackground(rawValue: parts[1].lowercased()) { bg = b }
                else if let c = hex(parts[1]) { bg = .color; color = c }
            }
            if dims.count == 2 {
                session.newDocument(width: dims[0], height: dims[1], ppi: 72, background: bg, color: color, colorSpace: .sRGB)
            } else {
                print("ps-files: --new-doc wants WxH, got", spec)
            }
        }
        if a.contains("--ps-recover") {
            session.offerRecovery()
            print("ps-recover:", session.documents.map { "\($0.title) layers \($0.document.allLayers.count) dirty \($0.isDirty)" })
        }
        for path in values(a, "--doc") { session.open(URL(fileURLWithPath: path)) }
        if a.contains("--edit-in-ps") {
            for _ in 0..<100 where library.current == nil { try? await Task.sleep(for: .milliseconds(50)) }
            session.editInPhotoshop(from: library)
        }
        if let d = session.active {
            for path in values(a, "--place") { session.place([URL(fileURLWithPath: path)], into: d, at: nil) }
            if a.contains("--ps-paste") { session.paste(into: d) }
            if let out = value(a, "--ps-save") {
                let ok = session.saveAs(d, to: URL(fileURLWithPath: out))
                print("ps-save:", ok ? "ok" : "failed", d.fileURL?.path ?? "-", "dirty:", d.isDirty)
            }
            if let out = value(a, "--ps-export") {
                let url = URL(fileURLWithPath: out)
                var o = ExportOptions()
                o.format = ExportOptions.Format.allCases.first { $0.fileExtension == url.pathExtension.lowercased() || ($0 == .jpeg && url.pathExtension.lowercased() == "jpeg") } ?? .jpeg
                switch await DocExporter.export(d.document, renderer: d.renderer, options: o, to: url) {
                case .success(let s): print("ps-export:", url.path, "\(Int(s.width))x\(Int(s.height))")
                case .failure(let e): print("ps-export failed:", e.localizedDescription)
                }
            }
        }
        if a.contains("--ps-autosave") { DocumentFileState.shared.autosave(); print("ps-autosave: done") }
        if let secs = value(a, "--ps-wait").flatMap(Double.init) {
            let before = session.active?.document
            try? await Task.sleep(for: .seconds(secs))
            if let d = session.active { print("ps-wait: reloaded:", before != d.document, "layers:", d.document.layers.map(\.name)) }
        }
        if let al = session.alert { print("ps-files alert:", al) }
        for d in session.documents {
            print("ps-files:", d.title, d.fileURL?.path ?? "(untitled \(d.package.directory.lastPathComponent))",
                  "dirty:", d.isDirty, "source:", d.document.source ?? "-")
        }
    }

    private static func hex(_ s: String) -> RGB? {
        let h = s.hasPrefix("#") ? String(s.dropFirst()) : s
        guard h.count == 6, let v = Int(h, radix: 16) else { return nil }
        return RGB(Double((v >> 16) & 255) / 255, Double((v >> 8) & 255) / 255, Double(v & 255) / 255)
    }
}

/// `--quit-check`: quits the way ⌘Q does (`NSApp.terminate`), prints the dialog that comes up,
/// presses Cancel and reports that Photon is still running, then quits again and presses
/// Don't Save, so the run ends the way a real quit does.
extension PSHarness {
    @MainActor static func quitCheck() {
        func views(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(views) }
        func press(_ title: String) {
            guard let w = NSApp.modalWindow, let root = w.contentView?.superview else {
                print("quit-check: no dialog came up"); return
            }
            let all = views(root)
            let texts = all.compactMap { ($0 as? NSTextField)?.stringValue }.filter { !$0.isEmpty }
            let buttons = all.compactMap { $0 as? NSButton }.filter { !$0.title.isEmpty }
            print("quit-check: dialog:", texts, "buttons:", buttons.map(\.title))
            buttons.first { $0.title == title }?.performClick(nil)
        }
        print("quit-check: before quit,", DocumentSession.shared.documents.map { "\($0.title) dirty: \($0.isDirty)" })
        // the dialog's modal loop doesn't drain the main queue the harness runs on: a run-loop timer
        // in the common modes still fires inside it
        func later(_ body: @escaping @MainActor () -> Void) {
            RunLoop.main.add(Timer(timeInterval: 1.5, repeats: false) { _ in MainActor.assumeIsolated(body) }, forMode: .common)
        }
        later { press("Cancel") }
        NSApp.terminate(nil)
        print("quit-check: after Cancel, still running with", DocumentSession.shared.documents.count, "document(s),",
              DocumentSession.shared.documents.filter(\.isDirty).count, "unsaved")
        later { press("Don't Save") }
        print("quit-check: quitting again")
        NSApp.terminate(nil)
        print("quit-check: FAIL, still running after Don't Save")
    }
}
