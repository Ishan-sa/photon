import AppKit
import PhotonCore

/// Harness flags for Photo ▸ Photo Merge (run after the folder opens and --lr-select):
///   --lr-photo-merge hdr|pano|hdr-pano      open the Merge Preview dialog for the selection (waits for its preview)
///   --lr-merge-opt key=value                set a dialog option (repeatable): auto-align, auto-settings, deghost
///                                           (none|low|medium|high), overlay, stack, projection (auto|spherical|
///                                           cylindrical|perspective), boundary-warp (0–100), fill-edges, auto-crop
///   --lr-merge-snap out.png                 snapshot after the options (the dialog is <out>.sheet.png)
///   --lr-merge-run                          press Merge and wait for the merged photo
///   --lr-merge-headless hdr|pano|hdr-pano   the ⇧ versions (no dialog, the last settings) and wait
///   --lr-merge-suite <dir>                  the dialogs end to end on the open folder's bracket-*.jpg, pano-*.jpg and
///                                           (if there) hdrpano-*.jpg:
///                                           snapshots in <dir>, PASS/FAIL lines
enum PhotoMergeHarness {
    @MainActor static func run(_ a: [String], model: LibraryModel) async {
        func value(_ flag: String) -> String? { a.firstIndex(of: flag).flatMap { $0 + 1 < a.count ? a[$0 + 1] : nil } }
        func values(_ flag: String) -> [String] { a.indices.filter { a[$0] == flag && $0 + 1 < a.count }.map { a[$0 + 1] } }
        let merge = PhotoMergeController.shared
        if let dir = value("--lr-merge-suite") { await suite(URL(fileURLWithPath: dir), model: model); return }
        if let k = value("--lr-photo-merge").flatMap(PhotoMergeKind.init(rawValue:)) {
            merge.open(k, model: model)
            await waitForPreview()
            for o in values("--lr-merge-opt") { set(o) }
            await waitForPreview()
            report()
            if let out = value("--lr-merge-snap") { Debug.snapshot(model, to: URL(fileURLWithPath: out)) }
            if a.contains("--lr-merge-run") { merge.merge(); await waitForMerge() }
        }
        if let k = value("--lr-merge-headless").flatMap(PhotoMergeKind.init(rawValue:)) {
            merge.headless(k, model: model)
            await waitForMerge()
        }
    }

    @MainActor static func set(_ option: String) {
        let merge = PhotoMergeController.shared
        let p = option.split(separator: "=", maxSplits: 1).map(String.init)
        guard p.count == 2 else { return }
        let on = ["1", "true", "on", "yes"].contains(p[1].lowercased())
        switch p[0] {
        case "auto-align": merge.hdr.autoAlign = on
        case "auto-settings": merge.hdr.autoSettings = on; merge.pano.autoSettings = on
        case "deghost": if let d = HDRMergeOptions.Deghost(rawValue: p[1]) { merge.hdr.deghost = d }
        case "overlay": merge.hdr.showDeghostOverlay = on
        case "stack": merge.hdr.createStack = on; merge.pano.createStack = on
        case "projection":
            if p[1] == "auto" { merge.pano.autoSelectProjection = true }
            else if let v = PanoMergeOptions.Projection(rawValue: p[1]) { merge.pano.projection = v; merge.pano.autoSelectProjection = false }
        case "boundary-warp": merge.pano.boundaryWarp = Double(p[1]) ?? 0
        case "fill-edges": merge.pano.fillEdges = on
        case "auto-crop": merge.pano.autoCrop = on
        default: print("unknown merge option", p[0])
        }
        merge.refreshPreview()
    }

    @MainActor static func waitForPreview() async {
        try? await Task.sleep(for: .milliseconds(100))
        for _ in 0..<1200 where PhotoMergeController.shared.previewing { try? await Task.sleep(for: .milliseconds(100)) }
        try? await Task.sleep(for: .milliseconds(300))        // the sheet redraws
    }

    @MainActor static func waitForMerge() async {
        try? await Task.sleep(for: .milliseconds(100))
        for _ in 0..<3000 where PhotoMergeController.shared.running > 0 { try? await Task.sleep(for: .milliseconds(100)) }
        try? await Task.sleep(for: .milliseconds(800))        // the new photo opens
    }

    @MainActor static func report() {
        let m = PhotoMergeController.shared
        print("merge dialog:", m.kind?.dialogTitle ?? "none", "photos:", m.urls.map(\.lastPathComponent),
              "preview:", m.preview.map { "\($0.width)×\($0.height)" } ?? (m.previewError ?? "none"),
              m.report.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " "))
    }

    // MARK: Suite

    @MainActor static func suite(_ dir: URL, model: LibraryModel) async {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let merge = PhotoMergeController.shared
        var failures = 0
        func check(_ ok: Bool, _ what: String) { print(ok ? "PASS" : "FAIL", what); if !ok { failures += 1 } }
        func select(prefix: String) -> Int {
            let ids = model.items.filter { $0.master.lastPathComponent.hasPrefix(prefix) && $0.master.pathExtension.lowercased() == "jpg" }.map(\.id)
            if let f = ids.first { model.select(f) }
            model.selection = Set(ids)
            return ids.count
        }
        func snap(_ name: String) { Debug.snapshot(model, to: dir.appendingPathComponent(name)) }

        // too few photos: a beep and a message, no dialog
        if let one = model.items.first { model.select(one.id); model.selection = [one.id] }
        merge.open(.hdr, model: model)
        check(merge.kind == nil, "HDR… with one photo opens no dialog")

        // HDR Merge Preview
        let brackets = select(prefix: "bracket-")
        check(brackets >= 2, "found \(brackets) bracketed photos")
        merge.open(.hdr, model: model)
        check(merge.kind == .hdr, "⌃H opens HDR Merge Preview")
        await waitForPreview()
        report()
        check(merge.preview != nil, "HDR preview made")
        check(merge.hdr.autoAlign && merge.hdr.autoSettings, "Auto Align and Auto Settings on by default")
        snap("hdr.png")
        set("deghost=medium"); set("overlay=1")
        await waitForPreview()
        check(merge.report["deghosted"] == "yes", "Deghost Medium found the moving ball")
        snap("hdr-deghost.png")
        set("overlay=0"); set("stack=1")
        await waitForPreview()
        let before = model.items.count
        merge.merge()
        check(merge.kind == nil, "Merge closes the dialog")
        await waitForMerge()
        check(merge.lastError == nil, "HDR merge ran (\(merge.lastError ?? "ok"))")
        if let out = merge.lastOutput {
            check(out.lastPathComponent.hasSuffix("-HDR.dng"), "named \(out.lastPathComponent)")
            check(model.items.count == before + 1, "the merged photo joined the library")
            check(model.current?.master == out, "the merged photo is current")
            for _ in 0..<50 where model.source?.url != out { try? await Task.sleep(for: .milliseconds(100)) }
            check(model.source?.isHDR == true, "it develops as a merged HDR (Exposure ±10)")
            check(model.metadata(model.current!.id).stack?.top == true, "Create Stack put it on top of a stack")
            model.goToDevelop()
            try? await Task.sleep(for: .milliseconds(1500))
            snap("hdr-develop.png")
        }

        // Panorama Merge Preview
        let frames = select(prefix: "pano-")
        check(frames >= 2, "found \(frames) panorama frames")
        merge.open(.pano, model: model)
        await waitForPreview()
        report()
        check(merge.preview != nil, "Panorama preview made")
        check(merge.pano.autoSelectProjection, "Auto Select Projection on by default")
        snap("pano.png")
        set("projection=cylindrical"); set("boundary-warp=60")
        await waitForPreview()
        check(merge.report["projection"] == "cylindrical", "Cylindrical chosen")
        snap("pano-cylindrical-warp.png")
        set("boundary-warp=0"); set("projection=spherical"); set("fill-edges=1")
        await waitForPreview()
        snap("pano-spherical-fill.png")
        // Auto Crop and Fill Edges off: Lightroom leaves the uncovered edges transparent, shown white
        set("fill-edges=0"); set("auto-crop=0")
        await waitForPreview()
        snap("pano-nocrop.png")
        set("auto-crop=1"); set("projection=auto"); set("stack=0")
        await waitForPreview()
        merge.merge()
        await waitForMerge()
        check(merge.lastError == nil, "Panorama merge ran (\(merge.lastError ?? "ok"))")
        if let out = merge.lastOutput {
            check(out.lastPathComponent.hasSuffix("-Pano.dng"), "named \(out.lastPathComponent)")
            try? await Task.sleep(for: .milliseconds(1500))
            snap("pano-develop.png")
        }

        // HDR Panorama, when the folder has bracketed frames (hdrpano-*.jpg)
        if select(prefix: "hdrpano-") >= 4 {
            merge.open(.hdrPano, model: model)
            await waitForPreview()
            report()
            check(merge.preview != nil, "HDR Panorama preview made (\(merge.previewError ?? "ok"))")
            check(merge.report["seams"] != "0" && merge.report["overlapDifference"] != "0.0000", "with its seams and exposure match, after a panorama in the same run")
            snap("hdrpano.png")
            set("auto-crop=0")
            await waitForPreview()
            snap("hdrpano-nocrop.png")
            set("auto-crop=1")
            merge.cancel()
        }

        // headless: the last settings, no dialog
        _ = select(prefix: "bracket-")
        let count = model.items.count
        merge.headless(.hdr, model: model)
        check(merge.kind == nil, "⇧⌃H merges without a dialog")
        await waitForMerge()
        check(model.items.count == count + 1 && merge.lastOutput?.lastPathComponent.hasSuffix("-HDR-2.dng") == true,
              "headless HDR made \(merge.lastOutput?.lastPathComponent ?? "nothing")")
        print(failures == 0 ? "merge suite: all passed" : "merge suite: \(failures) failed")
    }
}
