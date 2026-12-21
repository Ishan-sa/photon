import AppKit
import PhotonCore

/// Harness flags for Photo ▸ Enhance… (run after the selection flags):
///   --lr-enhance                      open the dialog on the selected photos (as ⌃⌥I)
///   --lr-enhance-options denoise=50,rd=0,sr=1,stack=1   tick / untick its options (denoise=0 unticks Denoise)
///   --lr-enhance-center u,v           point the loupe at u,v (0…1 of the photo)
///   --lr-enhance-before               press and hold in the loupe (the photo before)
///   --lr-enhance-run                  press Enhance and wait for it to finish (up to 10 minutes)
/// Prints the dialog's state (options, what's available, the estimate, missing models, the loupe).
/// Point PHOTON_MODELS_DIR at a scratch folder with the models installed, or leave it to show the
/// dialog without them.
enum EnhanceHarness {
    @MainActor static func run(_ a: [String], model: LibraryModel) async {
        func value(_ flag: String) -> String? { a.firstIndex(of: flag).flatMap { $0 + 1 < a.count ? a[$0 + 1] : nil } }
        guard a.contains("--lr-enhance") else { return }
        model.openEnhance()
        guard let s = model.enhance else { print("enhance: no dialog (nothing selected)"); return }
        if let spec = value("--lr-enhance-options") {
            var o = s.options
            for part in spec.split(separator: ",") {
                let kv = part.split(separator: "=").map { String($0).trimmingCharacters(in: .whitespaces) }
                guard kv.count == 2 else { continue }
                let on = kv[1] != "0" && kv[1] != "false"
                switch kv[0] {
                case "denoise":
                    if let n = Double(kv[1]), n > 0 { o.denoise = true; o.amount = n } else { o.denoise = on && Double(kv[1]) == nil }
                case "amount": o.amount = Double(kv[1]) ?? o.amount
                case "rd", "raw-details": o.rawDetails = on
                case "sr", "super-resolution": o.superResolution = on
                case "stack": o.createStack = on
                default: print("enhance: unknown option \(kv[0])")
                }
            }
            s.options = o
        }
        if let c = value("--lr-enhance-center") {
            let n = c.split(separator: ",").compactMap { Double($0) }
            if n.count == 2 { s.center = CGPoint(x: n[0], y: n[1]) }
        }
        s.schedulePreview(delay: .zero)
        // the loupe: wait for it (the first preview loads the models)
        try? await Task.sleep(for: .milliseconds(300))
        var waited = 0
        while (s.previewing || (s.after == nil && s.previewNote == nil && !s.fitted.isEmpty)) && waited < 1200 {
            try? await Task.sleep(for: .milliseconds(100)); waited += 1
        }
        if a.contains("--lr-enhance-before") { s.showingBefore = true }
        try? await Task.sleep(for: .milliseconds(400))
        print("enhance:", state(s))
        if a.contains("--lr-enhance-run") {
            let before = model.items.count
            s.run(model: model) { model.enhance = nil }
            var n = 0
            while model.enhance != nil && n < 6000 { try? await Task.sleep(for: .milliseconds(100)); n += 1 }
            try? await Task.sleep(for: .milliseconds(800))
            print("enhance done: items \(before) → \(model.items.count), current \(model.current?.id.lastPathComponent ?? "-"), alert \(model.alert ?? "-")")
        }
    }

    @MainActor static func state(_ s: EnhanceSession) -> String {
        let o = s.fitted, av = s.availability
        return "targets=\(s.targets.map(\.master.lastPathComponent)) denoise=\(o.denoise)(\(Int(o.amount))) rd=\(o.rawDetails) sr=\(o.superResolution) stack=\(o.createStack) "
            + "available=[\(av.denoise ? "NR " : "")\(av.rawDetails ? "RD " : "")\(av.superResolution ? "SR" : "")] suffix=\(o.suffix) "
            + "“\(s.estimatedTime)” missing=\(s.missingModels.map(\.rawValue)) canEnhance=\(s.canEnhance) "
            + "loupe=\(s.after.map { "\($0.width)x\($0.height)" } ?? "none") before=\(s.showingBefore) note=\(s.previewNote ?? av.note ?? "-")"
    }
}
