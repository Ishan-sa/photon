import AppKit
import ImageIO
import PhotonCore

// Harness checks for the full Save for Web dialog, slices in PSD and File ▸ New's Artboards
// checkbox (run by --ps-slices-suite and --ps-artboards-suite), and a demo for snapshots:
//
//   --ps-save-for-web-demo [original|optimized|2up|4up]   a sliced gradient document with Save for
//                                                         Web open (GIF 64 Dithered), for --snapshot

extension ArtboardsSuite {
    /// A document whose pixel layer is a colour gradient (dithering shows), with two user slices.
    func gradientDocument(_ w: Int = 480, _ h: Int = 320) -> DocumentModel? {
        guard let d = makeDocument(w, h, red: CGPoint(x: 360, y: 220)),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let colors = [CGColor(srgbRed: 0.95, green: 0.35, blue: 0.2, alpha: 1), CGColor(srgbRed: 0.98, green: 0.85, blue: 0.3, alpha: 1),
                      CGColor(srgbRed: 0.2, green: 0.6, blue: 0.95, alpha: 1)] as CFArray
        if let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors, locations: [0, 0.5, 1]) {
            ctx.drawLinearGradient(g, start: .zero, end: CGPoint(x: w, y: h), options: [])
        }
        ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.9))
        ctx.fillEllipse(in: CGRect(x: 40, y: 40, width: 140, height: 140))
        guard let img = ctx.makeImage(), let asset = try? d.package.addAsset(image: img, format: d.document.canvas.pixelFormat) else { return nil }
        let layer = DocumentLayerOps.bitmapLayer(asset: asset, name: "Gradient", canvas: d.document.canvas)
        d.change(label: "Add") { doc in doc.layers.insert(layer, at: 1) }
        d.change(label: "Slices") {
            $0.slices = [DocSlice(rect: CGRect(x: 20, y: 20, width: 200, height: 160), name: "badge"),
                         DocSlice(rect: CGRect(x: 300, y: 180, width: 140, height: 120))]
        }
        return d
    }

    func waitForPanes(_ m: SaveForWebModel, _ panes: [Int], seconds: Double = 30) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if panes.allSatisfy({ m.results[$0] != nil && !m.busy.contains($0) }) { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return false
    }

    /// The dialog: tabs, panes and their annotations, presets, 4-Up, per-slice settings, Done.
    func saveForWebDialog() async {
        guard let d = gradientDocument() else { check("save for web dialog: document", false); return }
        SaveForWebDialog.present(d)
        try? await Task.sleep(for: .milliseconds(300))
        guard let m = SaveForWebDialog.current, PSDialog.isOpen else { check("save for web dialog: opens", false); return }
        check("save for web dialog: opens", true)
        m.tab = .twoUp
        m.applyPreset("JPEG High")
        let ok = await waitForPanes(m, [0])
        check("save for web dialog: the optimized pane renders", ok && m.results[0]?.image.width == 480)
        check("save for web dialog: one file per slice", m.results[0]?.files.count == SliceOps.numbered(d.document).count,
              "\(m.results[0]?.files.count ?? -1)")
        check("save for web dialog: size and download time", (m.results[0]?.bytes ?? 0) > 0
              && m.speed.annotation(m.results[0]!.bytes).hasSuffix("@ 56.6 Kbps"))
        check("save for web dialog: JPEG annotation", m.current.annotation(colorsUsed: nil) == ["60 quality"])
        check("save for web dialog: Original size is the RGB data", m.originalSizeLabel == WebSize.label(480 * 320 * 3), m.originalSizeLabel)

        // presets and formats
        m.applyPreset("GIF 64 Dithered")
        _ = await waitForPanes(m, [0])
        check("presets: GIF 64 Dithered", m.current.format == .gif && m.current.colors == 64 && m.current.presetName == "GIF 64 Dithered")
        let colours = m.output(0)?.colorsUsed ?? 0
        check("gif: at most 64 colours", colours > 1 && colours <= 64, "\(colours)")
        check("gif: annotation", m.current.annotation(colorsUsed: colours) == ["88% dither", "Selective palette", "\(colours) colors"])
        var s = m.current; s.colors = 50
        m.current = s
        check("presets: changing a value is [Unnamed]", m.current.presetName == "[Unnamed]")

        // 4-Up: three optimized versions, the others lower quality
        m.tab = .fourUp
        m.tabChanged()
        m.repopulate()
        let four = await waitForPanes(m, [0, 1, 2])
        check("4-up: three optimized panes", four)
        check("4-up: repopulated at fewer colours", m.panes[1].colors == 25 && m.panes[2].colors == 12, "\(m.panes.map(\.colors))")
        check("4-up: smaller files", (m.results[2]?.bytes ?? .max) <= (m.results[0]?.bytes ?? 0), "\(m.results[2]?.bytes ?? -1) vs \(m.results[0]?.bytes ?? -1)")
        m.selected = 2
        var j = WebSettings.preset("JPEG Low")!; j.matte = nil
        m.current = j
        check("4-up: each pane has its own settings", m.panes[2].format == .jpeg && m.panes[0].format == .gif)

        // Slice Select: a user slice gets its own settings
        m.selected = 0
        m.tool = .sliceSelect
        m.pickSlice(at: CGPoint(x: 50, y: 50))
        let badge = d.document.slices.first { $0.name == "badge" }!.id
        check("slice select: picks the slice", m.selectedSlice == badge)
        m.applyPreset("PNG-24")
        _ = await waitForPanes(m, [0])
        check("per-slice: the slice is PNG-24", m.results[0]?.files.first { $0.slice.userID == badge }?.output.settings.format == .png24)
        check("per-slice: the others keep the pane's", m.results[0]?.files.filter { $0.slice.userID != badge }.allSatisfy { $0.output.settings.format == .gif } == true)

        // zoom, readout, eyedropper
        m.zoom = 1
        m.zoomIn(true)
        check("zoom: in to 200%", m.zoom == 2)
        m.zoom = nil
        m.readout(at: CGPoint(x: 10, y: 10), pane: 0)
        check("readout: R G B Alpha Hex Index", m.readout.hasPrefix("R: ") && m.readout.contains("Hex: ") && m.readout.contains("Index: "), m.readout)

        // Image Size
        m.percent = 50
        _ = await waitForPanes(m, [0])
        check("image size: 50%", m.results[0]?.image.width == 240 && m.imageSize == CGSize(width: 240, height: 160))
        m.percent = 100

        // Done keeps the slice's settings in the document (one History step)
        m.commit()
        PSDialog.closeCurrent()
        check("done: the slice keeps its settings", d.document.slices.first { $0.id == badge }?.web?.format == .png24 && d.undoLabel == "Save for Web Settings",
              d.undoLabel ?? "-")
        // Save with them: the badge as PNG, the others as the base
        let folder = out.appendingPathComponent("sfw-dialog/images")
        switch await SaveForWebDialog.run(d, which: .allUser, base: WebSettings.preset("GIF 32 Dithered")!, sliceSettings: [:], percent: 100,
                                          resample: .bicubic, convert: true, to: folder) {
        case .success(let urls):
            check("save: per-slice formats", urls.count == 2 && urls.contains { $0.lastPathComponent == "badge.png" } && urls.contains { $0.pathExtension == "gif" },
                  "\(urls.map(\.lastPathComponent))")
            if let g = urls.first(where: { $0.pathExtension == "gif" }), let src = CGImageSourceCreateWithURL(g as CFURL, nil) {
                check("save: a real GIF", CGImageSourceGetType(src) as String? == "com.compuserve.gif")
            }
        case .failure(let e): check("save: per-slice formats", false, e.localizedDescription)
        }

        // slices in PSD
        if let (data, _) = try? PSDExport.data(d.document, renderer: d.renderer), let pkg = try? DocumentPackage.newUntitled(),
           let back = try? PSDImport.read(data: data, into: pkg).document {
            check("psd: slices come back", back.slices.map(\.rect) == d.document.slices.map(\.rect) && back.slices.first?.name == "badge",
                  "\(back.slices.map(\.rect))")
        } else { check("psd: slices round trip", false) }
    }

    /// File ▸ New with Artboards on.
    func newDocumentArtboards() {
        let before = session.documents.count
        session.newDocument(width: 1080, height: 1350, ppi: 72, background: .white, color: .white, colorSpace: .sRGB, name: "Boards", artboards: true)
        guard session.documents.count == before + 1, let d = session.active else { check("new document artboards: made", false); return }
        let a = d.document.layers.first
        check("new document artboards: one artboard", d.document.layers.count == 1 && a?.isArtboard == true && a?.name == "Artboard 1")
        check("new document artboards: its size", a?.artboardRect == CGRect(x: 0, y: 0, width: 1080, height: 1350))
        check("new document artboards: Layer 1 inside", a?.children.map(\.name) == ["Layer 1"])
        check("new document artboards: white background", a?.artboard?.background == .white && pixel(d, 500, 500) == (255, 255, 255, 255),
              "\(pixel(d, 500, 500))")
    }

    /// Leaves Save for Web open on a sliced gradient document.
    func saveForWebDemo(_ tab: String) async {
        guard let d = gradientDocument() else { return }
        d.fitOnScreen()
        SaveForWebDialog.present(d)
        try? await Task.sleep(for: .milliseconds(300))
        guard let m = SaveForWebDialog.current else { print("ps-save-for-web-demo: no dialog"); return }
        m.tab = switch tab { case "original": .original; case "optimized": .optimized; case "4up": .fourUp; default: .twoUp }
        m.applyPreset("GIF 64 Dithered")
        m.tabChanged()
        if m.tab == .fourUp { m.repopulate() }
        m.zoom = nil
        _ = await waitForPanes(m, m.tab == .fourUp ? [0, 1, 2] : [0], seconds: 60)
        m.readout(at: CGPoint(x: 120, y: 90), pane: 0)
        print("ps-save-for-web-demo:", m.tab.rawValue, m.results.keys.sorted().map { "pane\($0) \(WebSize.label(m.results[$0]!.bytes))" },
              "colors:", m.output(0)?.colorsUsed ?? -1)
        try? await Task.sleep(for: .milliseconds(800))
    }
}
