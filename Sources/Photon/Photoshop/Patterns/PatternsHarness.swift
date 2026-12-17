import AppKit
import Foundation
import PhotonCore

extension PSHarness {
    /// Patterns and smart objects, applied in this order:
    ///   --ps-patterns-library <folder>     use this folder as the Patterns library (keeps tests off the real one)
    ///   --ps-define-pattern <name>         Edit ▸ Define Pattern from the selection (or canvas), no dialog
    ///   --ps-define-pattern-dialog         the Define Pattern dialog (stays open: `.sheet.png`)
    ///   --ps-pattern-fill <name>[,scale[,angle]]   a Pattern fill layer (no dialog)
    ///   --ps-pattern-dialog                Layer ▸ New Fill Layer ▸ Pattern… (stays open)
    ///   --ps-fill-pattern <name>           Edit ▸ Fill with that pattern (selection or whole layer)
    ///   --ps-bucket-pattern <name>@x,y     the Paint Bucket with Source: Pattern, clicked at x,y (canvas px)
    ///   --ps-place-linked <file>           File ▸ Place Linked (no Free Transform)
    ///   --ps-smart-object [a,b…]           Convert to Smart Object (the named layers, else the selected ones)
    ///   --ps-linked-touch <file>           bumps the file's (or document's) date, then runs the linked check
    ///   --ps-linked-missing <file>         moves the file away (to <file>.moved), then runs the check
    ///   --ps-linked-replace <src>:<dest>   copies src over dest (a linked file changing on disk), then runs the check
    ///   --ps-edit-contents                 Edit Contents on the active smart object
    ///   --ps-save-in-place                 ⌘S on the active document (a nested one saves into its parent's package)
    ///   --ps-activate-tab <n>              makes tab n (from 0) active, then runs the linked check
    ///   --ps-patterns-panel                shows and expands the Patterns panel
    static func patterns(_ a: [String], session: DocumentSession) async {
        guard a.contains(where: { $0.hasPrefix("--ps-pattern") || $0.hasPrefix("--ps-define-pattern") || $0.hasPrefix("--ps-fill-pattern")
            || $0.hasPrefix("--ps-bucket-pattern") || $0.hasPrefix("--ps-place-linked") || $0 == "--ps-smart-object"
            || $0.hasPrefix("--ps-linked") || $0 == "--ps-edit-contents" || $0 == "--ps-patterns-panel" || $0 == "--ps-save-in-place"
            || $0 == "--ps-activate-tab" }) else { return }
        _ = LinkedWatch.install
        if let f = value(a, "--ps-patterns-library") {
            PatternLibrary.shared = PatternLibrary(folder: URL(fileURLWithPath: f))
            PatternUI.shared.libraryChanged()
        }
        func find(_ name: String) -> PatternFill? {
            let p = PatternLibrary.shared.find(name)
            if p == nil { print("ps-patterns: no pattern", name) }
            return p
        }
        for i in a.indices {
            let flag = a[i]
            let v = i + 1 < a.count ? a[i + 1] : nil
            guard let d = session.active else { continue }
            switch flag {
            case "--ps-define-pattern":
                if let img = d.definePatternImage(), let p = PatternUI.shared.define(name: v ?? "Pattern", image: img) {
                    print("ps-patterns: defined", p.name, "\(img.width)x\(img.height)")
                }
            case "--ps-define-pattern-dialog":
                DefinePatternDialog.run(d)
            case "--ps-pattern-fill":
                let parts = (v ?? "").split(separator: ",").map(String.init)
                guard let name = parts.first, var p = find(name) else { continue }
                if parts.count > 1, let s = Double(parts[1]) { p.scale = s }
                if parts.count > 2, let r = Double(parts[2]) { p.angle = r }
                d.newPatternFillLayer(p)
            case "--ps-pattern-dialog":
                if let name = v, !name.hasPrefix("--"), let p = find(name) { PatternUI.shared.current = p }
                PatternFillDialog.newLayer(in: d)
            case "--ps-fill-pattern":
                if let name = v, let p = find(name) { d.fillSelection(pattern: p) }
            case "--ps-bucket-pattern":
                let parts = (v ?? "").split(separator: "@").map(String.init)
                let xy = (parts.count > 1 ? parts[1] : "").split(separator: ",").compactMap { Double($0) }
                guard let p = find(parts.first ?? ""), xy.count == 2 else { print("ps-patterns: --ps-bucket-pattern name@x,y"); continue }
                PatternUI.shared.bucketUsesPattern = true
                PatternUI.shared.bucketPattern = p
                session.tool = .paintBucket
                await d.paintBucket(at: CGPoint(x: xy[0], y: xy[1]), session: session)
            case "--ps-place-linked":
                if let path = v { session.placeLinked([URL(fileURLWithPath: path)], into: d, transform: false) }
            case "--ps-smart-object":
                if let names = v, !names.hasPrefix("--") {
                    let ids = names.split(separator: ",").compactMap { n in d.document.allLayers.first { $0.name == String(n) }?.id }
                    if !ids.isEmpty { d.select(ids) }
                }
                d.convertToSmartObject()
            case "--ps-linked-touch":
                guard let path = v else { continue }
                var u = URL(fileURLWithPath: path)
                if LinkedAssets.isDocument(u) { u = u.appendingPathComponent("document.json") }
                try? FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(2)], ofItemAtPath: u.path)
                LinkedWatch.shared.check()
                print("ps-linked: after touch", states(d))
            case "--ps-linked-missing":
                guard let path = v else { continue }
                try? FileManager.default.moveItem(atPath: path, toPath: path + ".moved")
                LinkedWatch.shared.check()
                print("ps-linked: after move", states(d))
            case "--ps-linked-replace":
                let parts = (v ?? "").split(separator: ":").map(String.init)
                guard parts.count == 2 else { continue }
                let fm = FileManager.default
                try? fm.removeItem(atPath: parts[1])
                try? fm.copyItem(atPath: parts[0], toPath: parts[1])
                try? fm.setAttributes([.modificationDate: Date().addingTimeInterval(2)], ofItemAtPath: parts[1])
                LinkedWatch.shared.check()
                print("ps-linked: after replace", states(d), "history:", d.historyLabels)
            case "--ps-edit-contents":
                d.editContents()
            case "--ps-save-in-place":
                print("ps-linked: saved", d.title, session.save(d))
            case "--ps-activate-tab":
                if let n = v.flatMap(Int.init), session.documents.indices.contains(n) { session.activate(session.documents[n]) }
                LinkedWatch.shared.check()
                if let a = session.active { print("ps-linked: active", a.title, states(a), "history:", a.historyLabels) }
            case "--ps-patterns-panel":
                WorkspaceController.shared.update(animated: false) { l in
                    if !l.isShowing(PanelID.patterns) { l.show(PanelID.patterns) }
                    if l.collapsed.contains(PanelID.patterns) { l.toggleCollapsed(PanelID.patterns) }
                    // room for it on screen (the harness never saves the workspace)
                    for id in [PanelID.adjustments, PanelID.history] where !l.collapsed.contains(id) { l.toggleCollapsed(id) }
                }
            default: break
            }
        }
        try? await Task.sleep(for: .milliseconds(400))
        LinkedWatch.shared.check()
        if let d = session.active {
            print("ps-patterns:", d.document.patterns.map { "\($0.name)@\(Int($0.scale))%/\(Int($0.angle))°" },
                  "smart objects:", states(d), "library:", PatternLibrary.shared.entries.map(\.name))
        }
    }

    @MainActor private static func states(_ d: DocumentModel) -> [String] {
        LinkedAssets.states(d.document, package: d.package).compactMap { id, s in d.document.layer(id).map { "\($0.name)=\(s.rawValue)" } }.sorted()
    }
}
