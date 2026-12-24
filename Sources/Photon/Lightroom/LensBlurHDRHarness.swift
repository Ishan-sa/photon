import AppKit
import CoreImage
import ImageIO
import PhotonCore
import UniformTypeIdentifiers

/// --lr-lensblur-hdr-suite <dir>   makes its photos in <dir> (a portrait with a depth map, a photo with lights
/// three stops above SDR white, a plain JPEG), uses the Lens Blur panel and HDR editing as a person would, prints
/// PASS/FAIL lines and leaves pictures in <dir>/snapshots. What an HDR screen would show is checked in the numbers
/// the preview draws: the suite says the screen has headroom, whatever it has.
enum LensBlurHDRHarness {
    @MainActor static func run(_ a: [String], model: LibraryModel) async {
        guard let i = a.firstIndex(of: "--lr-lensblur-hdr-suite"), i + 1 < a.count else { return }
        await LensBlurHDRSuite(dir: URL(fileURLWithPath: a[i + 1], isDirectory: true).standardizedFileURL, m: model).run()
    }
}

/// The suite's photos. Distances are known: a post (nearest), a figure, a wall with lamps.
private enum Made {
    static let w = 1500, h = 1000
    static func figure(_ x: Double, _ y: Double) -> Bool { hypot((x - 620) / 1.0, y - 360) < 130 || (hypot((x - 620) / 1.25, y - 760) < 280 && y > 480) }
    static func post(_ x: Double, _ y: Double) -> Bool { x > 1130 && x < 1250 && y > 180 }

    static func draw(_ light: (Double, Double) -> (Double, Double, Double)) -> [Float] {
        var px = [Float](repeating: 1, count: w * h * 4)
        px.withUnsafeMutableBufferPointer { b in
            nonisolated(unsafe) let p = b
            DispatchQueue.concurrentPerform(iterations: h) { y in
                for x in 0..<w { let c = light(Double(x), Double(y)), i = (y * w + x) * 4; p[i] = Float(c.0); p[i + 1] = Float(c.1); p[i + 2] = Float(c.2) }
            }
        }
        return px
    }
    static func image(_ px: [Float]) -> CIImage {
        CIImage(bitmapData: px.withUnsafeBytes { Data($0) }, bytesPerRow: w * 16, size: CGSize(width: w, height: h), format: .RGBAf, colorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!)
    }
    static let context = CIContext(options: [.workingFormat: CIFormat.RGBAh])

    static func write(_ img: CIImage, _ url: URL, _ type: UTType, _ format: CIFormat, _ space: CFString, depth: DepthMap? = nil) throws {
        guard let cg = context.createCGImage(img, from: img.extent, format: format, colorSpace: CGColorSpace(name: space)!),
              let d = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else { throw CocoaError(.fileWriteUnknown) }
        CGImageDestinationAddImage(d, cg, [kCGImageDestinationLossyCompressionQuality: 0.95] as CFDictionary)
        if let depth { CGImageDestinationAddAuxiliaryDataInfo(d, kCGImageAuxiliaryDataTypeDisparity, depth.fileInfo) }
        guard CGImageDestinationFinalize(d) else { throw CocoaError(.fileWriteUnknown) }
    }

    static func portrait(_ url: URL) throws {
        var lamps: [(Double, Double)] = []
        for n in 0..<9 { let x = 90 + Double(n) * 170; lamps.append((x, 90 + 40 * sin(x))); lamps.append((x + 60, 230 + 50 * cos(x))) }
        let lights = lamps
        let img = image(draw { x, y in
            if post(x, y) { let s = 0.5 + 0.5 * sin(x / 6); return (0.05 + 0.1 * s, 0.2 + 0.15 * s, 0.08) }
            if figure(x, y) {
                if hypot(x - 620, y - 360) < 130 { let eye = min(hypot(x - 575, y - 335), hypot(x - 665, y - 335)); return eye < 14 ? (0.02, 0.02, 0.03) : (0.72, 0.42, 0.3) }
                let weave = 0.75 + 0.25 * sin(x / 4) * sin(y / 4)
                return (0.6 * weave, 0.08 * weave, 0.07 * weave)
            }
            if lights.contains(where: { hypot(x - $0.0, y - $0.1) < 5 }) { return (1, 0.9, 0.6) }
            let brick = (Int(x / 60) + Int(y / 36)) % 2 == 0
            return brick ? (0.08, 0.1, 0.16) : (0.13, 0.15, 0.2)
        })
        let k = 4, W = w / k, H = h / k
        let depth = DepthMap(width: W, height: H, values: (0..<(W * H)).map { i in
            let x = Double((i % W) * k + 2), y = Double((i / W) * k + 2)
            return post(x, y) ? 0 : figure(x, y) ? 0.4 : 1
        })
        try write(img, url, .heic, .RGBA8, CGColorSpace.displayP3, depth: depth)
    }

    /// A dark street with a sign and lamps 1, 2 and 3 stops above white, as a 16-bit PQ PNG.
    static func lights(_ url: URL) throws {
        let img = image(draw { x, y in
            for (n, cx) in [330.0, 750, 1170].enumerated() {
                let r = hypot(x - cx, y - 330)
                if r < 90 { let l = pow(2, Double(n + 1)) * 0.98; return (l, l * 0.86, l * 0.62) }
                if r < 300 { let g = 0.5 * pow(1 - (r - 90) / 210, 2); return (0.03 + g, 0.03 + g * 0.8, 0.05 + g * 0.5) }
            }
            if y > 700 { let s = x / 1500; return (s, s, s) }             // a grey ramp up to white
            return (0.03, 0.035, 0.05)
        })
        try write(img, url, .png, .RGBA16, CGColorSpace.displayP3_PQ)
    }
}

@MainActor private final class LensBlurHDRSuite {
    let dir: URL, m: LibraryModel
    var passes = 0, failures = 0
    init(dir: URL, m: LibraryModel) { self.dir = dir; self.m = m }

    func check(_ ok: Bool, _ what: String, _ saw: String = "") { print(ok ? "PASS" : "FAIL", what, ok || saw.isEmpty ? "" : "(\(saw))"); if ok { passes += 1 } else { failures += 1 } }
    func settle(_ ms: Int = 700) async { try? await Task.sleep(for: .milliseconds(ms)) }
    func wait(_ what: String, seconds: Int = 60, _ done: () -> Bool) async {
        for _ in 0..<(seconds * 20) where !done() { try? await Task.sleep(for: .milliseconds(50)) }
        if !done() { print("  (timed out waiting for \(what))") }
    }
    func snap(_ name: String) { Debug.snapshot(m, to: dir.appendingPathComponent("snapshots/\(name).png")) }
    private var photos: URL { dir.appendingPathComponent("Street", isDirectory: true) }

    /// Shows one panel of the right side.
    func panel(_ id: String) {
        WorkspaceController.shared.update(animated: false) { $0.soloExpand(id) }
    }

    func pick(_ name: String) async {
        m.select(m.items.first { $0.id.lastPathComponent == name }?.id)
        await wait(name) { self.m.source?.url.lastPathComponent == name && !self.m.loadingSource }
        await settle()
    }

    /// The preview's colour (linear, 1 = SDR white) at fractions of the picture.
    func colour(_ u: Double, _ v: Double) -> SIMD4<Float> {
        guard let img = m.previewImage()?.image else { return .init(repeating: -1) }
        var px = [Float](repeating: 0, count: 4)
        let p = CGRect(x: (img.extent.minX + img.extent.width * u).rounded(), y: (img.extent.maxY - img.extent.height * v).rounded(), width: 1, height: 1)
        Made.context.render(img, toBitmap: &px, rowBytes: 16, bounds: p, format: .RGBAf, colorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!)
        return SIMD4(px[0], px[1], px[2], px[3])
    }
    func at(_ x: Double, _ y: Double) -> SIMD4<Float> { colour((x + 0.5) / Double(Made.w), (y + 0.5) / Double(Made.h)) }
    static func far(_ a: SIMD4<Float>, _ b: SIMD4<Float>) -> Float { let d = a - b; return max(abs(d.x), abs(d.y), abs(d.z)) }

    /// The largest part of a colour in Rec. 2020, which white and the HDR Limit are measured by.
    static func top(_ c: SIMD4<Float>) -> Float {
        max(0.627404 * c.x + 0.329283 * c.y + 0.043313 * c.z, 0.069097 * c.x + 0.919540 * c.y + 0.011362 * c.z, 0.016391 * c.x + 0.088013 * c.y + 0.895595 * c.z)
    }

    func run() async {
        let fm = FileManager.default
        do {
            for u in [photos, dir.appendingPathComponent("snapshots")] { try? fm.removeItem(at: u); try fm.createDirectory(at: u, withIntermediateDirectories: true) }
            try Made.portrait(photos.appendingPathComponent("portrait.heic"))
            try Made.lights(photos.appendingPathComponent("lights.png"))
            try PhotoMergeSynth.writeScene(to: photos.appendingPathComponent("plain.jpg"), width: 900, height: 600, seed: 5)
        } catch { check(false, "the suite's photos were made: \(error.localizedDescription)"); return }
        m.open(photos)
        await wait("the folder") { self.m.items.count == 3 }
        m.module = .develop
        m.viewLayout = .single
        await lensBlur()
        await hdr()
        print("lens blur and HDR suite: \(passes) passed, \(failures) failed")
    }

    // MARK: Lens Blur

    func lensBlur() async {
        await pick("portrait.heic")
        panel(PanelID.lensBlur)
        await settle()
        let plain = at(700, 700), wall = at(300, 500), post = at(1190, 600)
        // across the wall's bricks: their edges at x = 180, 240 … are what a blur evens out
        let row = (0..<24).map { 60 + Double($0) * 14 }.filter { !Made.figure($0, 500) }
        let beside = [4.0, 8, 14, 24].map { 620 - 130 - $0 }
        let bricks = row.map { at($0, 500) }, edge = beside.map { at($0, 360) }
        snap("blur-1-off")
        m.change(label: "Lens Blur") { $0.lensBlur.active = true; $0.lensBlur.amount = 80 }
        await wait("the depth") { self.m.photoDepth != nil }
        await settle(1200)
        check(m.photoDepth?.fromFile == true, "the portrait's own depth map is used")
        await settle()
        check(Self.far(at(700, 700), plain) < 0.01, "Apply: the figure (Subject Focus) stays as it was", "\(at(700, 700)) \(plain)")
        let moved = zip(row, bricks).map { Self.far(at($0.0, 500), $0.1) }.max() ?? 0
        check(moved > 0.015, "and the wall is blurred", "\(moved)")
        // no red beyond the figure's edge
        var worst: Float = -1
        for (x, was) in zip(beside, edge) { let c = at(x, 360); worst = max(worst, (c.x - c.z) - (was.x - was.z)) }
        check(worst < 0.02, "no halo of the figure in the wall beside it", "\(worst)")
        print("  wall changed by up to \(moved); red beside the figure up by \(worst)")
        snap("blur-2-circle")
        for s in BokehShape.allCases where s != .circle {
            m.change(label: "Bokeh") { $0.lensBlur.shape = s; $0.lensBlur.boost = 100 }
            await settle(400)
            snap("blur-3-\(s.rawValue)")
        }
        m.change(label: "Bokeh") { $0.lensBlur.shape = .circle; $0.lensBlur.boost = 50 }
        m.showDepth = true
        await settle()
        let near = at(1190, 600), away = at(150, 500)
        check(near.x > near.z && away.z > away.x, "Visualize Depth: near warm, far blue", "\(near) \(away)")
        snap("blur-4-depth")
        m.adjustingFocalRange = true
        await settle(300)
        snap("blur-5-depth-focus")
        m.adjustingFocalRange = false
        m.showDepth = false

        // Point Focus on the post
        m.pickFocus()
        check(m.pendingPick != nil, "Point/Area Focus waits for a click")
        if case .rect(_, let small, let done)? = m.pendingPick { check(small, "a click is enough"); m.pendingPick = nil; done(CGRect(x: 1190.0 / 1500, y: 0.6, width: 0, height: 0)) }
        await settle()
        check(Self.far(at(1190, 600), post) < 0.01, "Point Focus: the post is sharp", "\(at(1190, 600)) \(post)")
        check(m.edit.lensBlur.range?.far ?? 100 < 30, "and the focal range is near")
        snap("blur-6-point-focus")
        m.undoLast()
        check(m.edit.lensBlur.range == nil, "undo: Subject Focus again")

        // Refine: blur the figure's shoulder
        m.brushSize = 200; m.brushHardness = 50; m.brushFlow = 100
        m.refine(.blur)
        check(m.refining == .blur, "the Blur brush is out")
        let sharp = (0..<12).map { at(560 + Double($0) * 3, 800) }
        if case .paint(_, let point)? = m.pendingPick { for i in 0...10 { point(CGPoint(x: (520 + Double(i) * 20) / 1500, y: 0.8), i == 0) } }
        await settle()
        let soft = (0..<12).map { at(560 + Double($0) * 3, 800) }
        func spread(_ v: [SIMD4<Float>]) -> Float { (v.map(\.x).max() ?? 0) - (v.map(\.x).min() ?? 0) }
        check(m.edit.lensBlur.strokes.count == 1 && spread(soft) < spread(sharp) * 0.7, "one stroke, and what's under it is blurred", "\(m.edit.lensBlur.strokes.count) \(spread(soft)) \(spread(sharp))")
        snap("blur-7-refine")
        m.refine(nil)
        check(m.pendingPick == nil, "the brush is put away")

        // before / after, copies, copying, reset
        let set = m.edit.lensBlur
        m.showOriginal = true
        await settle(300)
        check(zip(row, bricks).allSatisfy { Self.far(at($0.0, 500), $0.1) < 0.002 } && Self.far(at(300, 500), wall) < 0.002, "before shows no blur")
        m.showOriginal = false
        m.newSnapshot(named: "Blurred")
        m.copySettings()
        m.createVirtualCopy()
        await settle(900)
        check(m.edit.lensBlur == set, "a virtual copy has it")
        m.resetLensBlur()
        check(m.edit.lensBlur == LensBlurParams(), "Reset Lens Blur")
        await pick("plain.jpg")
        m.pasteSettings()
        await settle()
        check(m.edit.lensBlur.active && m.edit.lensBlur.amount == 80 && m.edit.lensBlur.strokes.isEmpty, "pasted onto another photo, without the strokes")
        if case .missing(let why)? = m.depthState { check(why.contains("depth"), "a photo without a depth map says what's needed: \(why)") } else { check(DepthModel.isInstalled, "the depth model works the depth out") }
        snap("blur-8-no-depth")
        await pick("portrait.heic")
        check(m.edit.lensBlur == set, "the photo itself keeps it")
    }

    // MARK: HDR

    func hdr() async {
        await pick("lights.png")
        panel(PanelID.basic)
        m.displayHeadroom = 1
        check(m.source?.hasHDR == true, "the PQ photo is known as HDR")
        await settle()
        let lamps = [330.0, 750, 1170]
        check(!m.editsHDR && !m.previewsHDR, "without HDR it's drawn as before")
        snap("hdr-1-off")
        m.change { $0.hdr.enabled = true }
        await settle()
        check(!m.previewsHDR && lamps.allSatisfy { Self.top(at($0, 330)) <= 1.003 }, "on an SDR screen: the SDR look", "\(lamps.map { Self.top(at($0, 330)) })")
        snap("hdr-2-sdr-screen")
        m.displayHeadroom = 8
        await settle()
        for (n, x) in lamps.enumerated() {
            let want = Float(pow(2, Double(n + 1)) * 0.98), c = at(x, 330)
            check(abs(c.x - want) < want * 0.05, "with headroom: the lamp \(n + 1) stops up is \(want)", "\(c)")
        }
        let grey = at(600, 850)
        snap("hdr-3-hdr-screen")
        m.change(label: "HDR Limit") { $0.hdr.limit = 1.5 }
        await settle()
        check(abs(Self.top(at(lamps[2], 330)) - pow(2, 1.5)) < 0.01, "HDR Limit 1.5: the brightest lamp ends there", "\(at(lamps[2], 330))")
        check(Self.far(at(600, 850), grey) < 0.004, "and the grey ramp stays")
        m.showClipping = true
        await settle(400)
        let red = at(lamps[2], 330), yellow = at(lamps[0], 330)
        check(red.x > 0.9 && red.y < 0.05 && yellow.y > 0.4 && yellow.z < 0.05, "clipping: red at the limit, yellow above white", "\(red) \(yellow)")
        snap("hdr-4-clipping")
        m.showClipping = false
        m.change(label: "HDR Limit") { $0.hdr.limit = 4 }
        m.visualizeHDR = true
        await settle(500)
        let v = lamps.map { at($0, 330) }
        check(v[0].z > 0.7 && v[0].y > 0.6 && v[1].z > 0.8 && v[1].y < 0.2 && v[2].x > 0.2 && v[2].z > 0.6, "Visualize HDR: cyan, blue, purple", "\(v)")
        snap("hdr-5-visualize")
        m.visualizeHDR = false
        m.previewSDR = true
        await settle(500)
        let look = at(lamps[2], 330)
        check(Self.top(look) <= 1.003 && !m.previewsHDR, "Preview for SDR Display: nothing above white", "\(Self.top(look))")
        m.change(label: "Whites") { $0.hdr.sdr.whites = -60; $0.hdr.sdr.brightness = 20 }
        await settle(500)
        check(at(600, 850).x > grey.x * 1.05, "its Brightness lifts the SDR look", "\(at(600, 850)) \(grey)")
        snap("hdr-6-preview-sdr")
        m.previewSDR = false
        await settle(400)
        check(Self.far(at(600, 850), grey) < 0.004, "and leaves the HDR look alone")
        m.displayHeadroom = 2                                   // one stop: the histogram dims the rest
        await settle(700)
        snap("hdr-7-one-stop-screen")
        panel(PanelID.histogram)
        await settle(1500)
        snap("hdr-7-histogram")
        panel(PanelID.basic)
        let kept = m.edit.hdr
        m.copySettings()
        await pick("plain.jpg")
        m.pasteSettings()
        check(m.edit.hdr == kept, "pasted onto another photo")
        await pick("lights.png")
        check(m.edit.hdr == kept, "kept with the photo")

        // exported and opened again
        let out = photos.appendingPathComponent("Exports", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
            for f in [ExportOptions.Format.jpeg, .heic, .avif, .png, .tiff] {
                var o = ExportOptions(); o.format = f; o.hdr = HDRExport()
                guard let item = m.current else { break }
                let name = "lights.\(f.fileExtension)"
                let settings = m.edit, x = try Exporter(options: o)
                let r = await Task.detached { x.export(ExportJob(item: item, settings: settings), name: name, to: out) }.value
                let s = try SourceImage(url: out.appendingPathComponent(name), isRAW: false)
                check(r.error == nil && s.hasHDR, "exported as \(f.label), read back as HDR (\(s.hdrKind?.rawValue ?? "none"))", r.error ?? "")
            }
        } catch { check(false, "exports: \(error.localizedDescription)") }
        var o = ExportOptions(); o.format = .heic; o.hdr = HDRExport()
        ExportSession.harnessOptions = o
        m.exportSheet = true
        await settle(900)
        snap("hdr-8-export")
        ExportSession.harnessOptions = ExportOptions()
        m.exportSheet = false
        await settle(300)
        m.resetAll()
        check(m.edit.hdr == HDRParams(), "Reset takes HDR off")
    }
}
