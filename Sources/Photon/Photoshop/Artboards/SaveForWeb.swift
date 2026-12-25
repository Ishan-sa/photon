import AppKit
import PhotonCore
import SwiftUI

// File ▸ Export ▸ Save for Web (Legacy)… (⌥⇧⌘S), as Photoshop lays it out: the Original /
// Optimized / 2-Up / 4-Up tabs, the tools on the left (Hand, Slice Select, Zoom, Eyedropper, the
// eyedropper colour, Toggle Slices Visibility), each pane's annotation (format, size, download
// time, quality or dither / palette / colours), the settings on the right (Preset, the Optimize
// menu with Size/Download Time and Repopulate Views, the format and its options, Convert to sRGB,
// Color Table, Image Size), zoom and the colour readout below, then Preview…, Save…, Cancel and
// Done. Each optimized pane has its own settings; with Slice Select a user slice gets its own
// (kept in the document by Save and Done). The work is PhotonCore's WebOptimize / WebExport.

@MainActor enum SaveForWebDialog {
    static func present(_ doc: DocumentModel) {
        let model = SaveForWebModel(doc: doc)
        PSDialog.present { close in SaveForWebView(model: model, close: close) }
        model.start()
    }

    /// The model of the open dialog (the harness).
    static weak var current: SaveForWebModel?

    /// Renders the composite and writes the slices as JPEG or PNG-24 (the harness's quick path).
    static func run(_ doc: DocumentModel, which: SliceOps.Which, format: SliceOps.Format, quality: Int, to folder: URL) async -> Result<SliceOps.ExportResult, Error> {
        var s = WebSettings(format: format == .jpeg ? .jpeg : .png24)
        s.quality = quality
        return await run(doc, which: which, base: s, sliceSettings: [:], percent: 100, resample: .bicubic, convert: true, to: folder)
            .map { SliceOps.ExportResult(files: $0, skipped: 0) }
    }

    /// Optimizes the chosen slices (each with its settings) and writes them into `folder`.
    static func run(_ doc: DocumentModel, which: SliceOps.Which, base: WebSettings, sliceSettings: [UUID: WebSettings], percent: Double,
                    resample: WebResample, convert: Bool, loops: Int? = nil, to folder: URL) async -> Result<[URL], Error> {
        var document = doc.document
        for i in document.slices.indices { document.slices[i].web = sliceSettings[document.slices[i].id] ?? document.slices[i].web }
        if let loops { document.animation?.loops = loops }
        let renderer = doc.renderer, name = doc.title
        let selected = SliceUI.shared.selection(doc)
        return await Task.detached(priority: .userInitiated) {
            do {
                let all = SliceOps.numbered(document)
                let slices: [NumberedSlice]
                switch which {
                case .all: slices = all
                case .allUser: slices = all.filter { !$0.isAuto }
                case .selected: slices = all.filter { $0.userID.map(selected.contains) ?? false }
                }
                let space = convert ? CGColorSpace(name: CGColorSpace.sRGB)! : document.canvas.colorSpace.cgSpace
                guard let cg = renderer.cgImage(renderer.render(document, scale: 1), colorSpace: convert ? .sRGB : document.canvas.colorSpace) else {
                    throw DocumentError.unreadable(folder, "the document couldn't be rendered")
                }
                let moves = slices.contains { WebOptimize.animates(WebExport.settings(for: $0, in: document, base: base)) }
                let frames = moves ? try WebAnimation.of(document, renderer: renderer, colorSpace: convert ? .sRGB : document.canvas.colorSpace, percent: percent, resample: resample) : nil
                let files = try WebExport.optimize(slices, of: cg, doc: document, documentName: name, base: base, percent: percent,
                                                   resample: resample, space: space, animation: frames)
                return .success(try WebExport.write(files, to: folder))
            } catch { return .failure(error) }
        }.value
    }
}

/// What the dialog shows and edits.
@MainActor @Observable final class SaveForWebModel {
    enum Tab: String, CaseIterable, Identifiable { case original = "Original", optimized = "Optimized", twoUp = "2-Up", fourUp = "4-Up"; var id: String { rawValue } }
    enum Tool: String, CaseIterable { case hand, sliceSelect, zoom, eyedropper }

    struct PaneResult {
        var image: CGImage
        var files: [WebExport.SliceFile]
        var bytes: Int { files.reduce(0) { $0 + $1.output.bytes } }
    }

    let doc: DocumentModel
    var tab: Tab = .twoUp
    /// The optimized panes' settings (the Optimized tab and 2-Up use the first; 4-Up all three).
    var panes: [WebSettings]
    /// The selected optimized pane (its settings are on the right).
    var selected = 0
    /// User slices' own settings (Slice Select picks the one being edited; the first pane).
    var sliceSettings: [UUID: WebSettings] = [:]
    var selectedSlice: UUID?
    private(set) var results: [Int: PaneResult] = [:]
    private(set) var busy: Set<Int> = []
    private(set) var composite: CGImage?
    /// nil = Fit on Screen.
    var zoom: Double? = 1
    var fitZoom = 1.0
    var offset: CGSize = .zero
    var tool: Tool = .hand
    var showSlices = true
    var eyedropper = RGB(1, 1, 1)
    var readout = ""
    var speed = WebSpeed.standard { didSet { UserDefaults.standard.set(speed.label, forKey: "ps.sfw.speed") } }
    var convertToSRGB = true { didSet { renderComposite() } }
    var percent = 100.0 { didSet { if oldValue != percent { refreshAll() } } }
    var resample: WebResample = .bicubic { didSet { refreshAll() } }
    var which: SliceOps.Which = .allUser
    var message: String?
    /// The document's animation (Timeline/SaveForWebAnimation.swift): Looping, and the frame the panes show.
    var loops = 1 { didSet { if oldValue != loops { refreshAll() } } }
    var frame = 0 { didSet { if oldValue != frame { showFrame() } } }
    var playingFrames = false
    @ObservationIgnored var frameTask: Task<Void, Never>?
    @ObservationIgnored private let animated = WebAnimationSource()
    private var tasks: [Int: Task<Void, Never>] = [:]
    private var opening: (panes: [WebSettings], slices: [UUID: WebSettings], percent: Double, convert: Bool)?

    static let zooms: [Double] = [0.125, 0.25, 1.0 / 3, 0.5, 2.0 / 3, 1, 2, 3, 4, 8, 16]

    init(doc: DocumentModel) {
        self.doc = doc
        let saved = UserDefaults.standard.data(forKey: "ps.sfw.settings").flatMap { try? JSONDecoder().decode(WebSettings.self, from: $0) }
        let base = saved ?? WebSettings.preset("JPEG High")!
        panes = [base] + Self.variants(of: base)
        if let t = UserDefaults.standard.string(forKey: "ps.sfw.tab").flatMap(Tab.init(rawValue:)) { tab = t }
        if let s = UserDefaults.standard.string(forKey: "ps.sfw.speed").flatMap(WebSpeed.named) { speed = s }
        for s in doc.document.slices { if let w = s.web { sliceSettings[s.id] = w } }
        if doc.document.slices.isEmpty { which = .all }
        if !SliceUI.shared.selection(doc).isEmpty { which = .selected; selectedSlice = SliceUI.shared.selection(doc).first }
        if let a = doc.document.animation { loops = a.loops; frame = a.currentIndex }
        opening = (panes, sliceSettings, percent, convertToSRGB)
    }

    func start() {
        SaveForWebDialog.current = self
        renderComposite()
    }

    // MARK: Settings

    /// The settings on the right: the selected slice's (first pane), else the selected pane's.
    var current: WebSettings {
        get {
            if selected == 0, let id = selectedSlice { return sliceSettings[id] ?? panes[0] }
            return panes[max(0, min(2, selected))]
        }
        set {
            let n = newValue.normalized
            if selected == 0, let id = selectedSlice { sliceSettings[id] = n; refresh(0); return }
            let i = max(0, min(2, selected))
            panes[i] = n
            refresh(i)
        }
    }

    var editingSlice: NumberedSlice? {
        selectedSlice.flatMap { id in SliceOps.numbered(doc.document).first { $0.userID == id } }
    }

    /// 4-Up's other two versions: lower-quality versions of the first (Repopulate Views).
    static func variants(of s: WebSettings) -> [WebSettings] {
        switch s.format {
        case .jpeg:
            var a = s, b = s
            a.quality = s.quality / 2; b.quality = s.quality / 4
            return [a.normalized, b.normalized]
        case .gif, .png8:
            var a = s, b = s
            a.colors = max(2, s.colors / 2); b.colors = max(2, s.colors / 4)
            return [a.normalized, b.normalized]
        case .png24:
            return [WebSettings.preset("PNG-8 128 Dithered")!, WebSettings.preset("GIF 64 Dithered")!]
        }
    }

    func repopulate() {
        let first = panes[0]
        panes = [first] + Self.variants(of: first)
        refresh(1); refresh(2)
    }

    func applyPreset(_ name: String) {
        guard let p = WebSettings.preset(name) else { return }
        var s = p
        s.matte = current.matte ?? p.matte
        current = s
    }

    func reset() {
        guard let o = opening else { return }
        panes = o.panes; sliceSettings = o.slices; percent = o.percent; convertToSRGB = o.convert
        refreshAll()
    }

    /// Done: the settings are remembered (the first pane's for next time, slices' in the document).
    func commit() {
        if let data = try? JSONEncoder().encode(panes[0]) { UserDefaults.standard.set(data, forKey: "ps.sfw.settings") }
        UserDefaults.standard.set(tab.rawValue, forKey: "ps.sfw.tab")
        if let a = doc.document.animation, a.loops != loops { doc.setLooping(loops) }
        let changed = doc.document.slices.contains { sliceSettings[$0.id] != nil && sliceSettings[$0.id] != $0.web }
        if changed {
            doc.sliceEdit("Save for Web Settings") { d in
                for i in d.slices.indices { if let w = sliceSettings[d.slices[i].id] { d.slices[i].web = w } }
            }
        }
    }

    // MARK: Rendering

    var imageSize: CGSize {
        let w = Double(doc.document.canvas.width), h = Double(doc.document.canvas.height)
        return CGSize(width: max(1, (w * percent / 100).rounded()), height: max(1, (h * percent / 100).rounded()))
    }

    func renderComposite() {
        let document = doc.document, renderer = doc.renderer, convert = convertToSRGB
        Task {
            let img = await Task.detached(priority: .userInitiated) {
                renderer.cgImage(renderer.render(document, scale: 1), colorSpace: convert ? .sRGB : document.canvas.colorSpace)
            }.value
            composite = img
            refreshAll()
        }
    }

    func refreshAll() { for i in 0..<3 { refresh(i) } }

    /// Re-optimizes pane `i` in the background.
    func refresh(_ i: Int) {
        guard let composite else { return }
        if i > 0 && tab != .fourUp { results[i] = nil; return }
        tasks[i]?.cancel()
        busy.insert(i)
        var document = doc.document
        for k in document.slices.indices { document.slices[k].web = i == 0 ? sliceSettings[document.slices[k].id] : nil }
        let base = panes[i], percent = percent, resample = resample, name = doc.title
        let space = convertToSRGB ? CGColorSpace(name: CGColorSpace.sRGB)! : document.canvas.colorSpace.cgSpace
        let size = imageSize, shown = frame
        let moves = frameCount > 1 && ([base] + document.slices.compactMap(\.web)).contains(where: WebOptimize.animates)
        tasks[i] = Task {
            var frames: WebAnimation?
            if moves {
                switch await animated.frames(doc, loops: loops, percent: percent, resample: resample, convert: convertToSRGB) {
                case .success(let a): frames = a
                case .failure(let e):
                    if !Task.isCancelled { message = e.localizedDescription; results[i] = nil; busy.remove(i) }
                    return
                }
                guard !Task.isCancelled else { return }
            }
            let r = await Task.detached(priority: .userInitiated) { () -> PaneResult? in
                let slices = SliceOps.numbered(document)
                guard let files = try? WebExport.optimize(slices, of: composite, doc: document, documentName: name, base: base,
                                                          percent: percent, resample: resample, space: space, animation: frames),
                      let img = WebExport.assemble(files, size: size, space: space, frame: shown) else { return nil }
                return PaneResult(image: img, files: files)
            }.value
            guard !Task.isCancelled else { return }
            results[i] = r
            busy.remove(i)
            if shown != frame { showFrame() }
        }
    }

    /// The panes with another frame of what's already optimized.
    private func showFrame() {
        let space = convertToSRGB ? CGColorSpace(name: CGColorSpace.sRGB)! : doc.document.canvas.colorSpace.cgSpace
        for (i, r) in results where r.files.contains(where: { $0.output.frames > 1 }) {
            if let img = WebExport.assemble(r.files, size: imageSize, space: space, frame: frame) { results[i]?.image = img }
        }
    }

    func tabChanged() {
        if tab == .fourUp { refresh(1); refresh(2) }
        if tab != .fourUp && selected > 0 { selected = 0 }
    }

    // MARK: Annotations

    /// The output the annotation and Color Table describe: the selected slice's, else the
    /// largest slice's (the only one without user slices).
    func output(_ pane: Int) -> WebOutput? {
        guard let r = results[pane] else { return nil }
        if pane == 0, let id = selectedSlice, let f = r.files.first(where: { $0.slice.userID == id }) { return f.output }
        return r.files.max { $0.output.width * $0.output.height < $1.output.width * $1.output.height }?.output
    }

    var originalSizeLabel: String {
        WebSize.label(Int(imageSize.width) * Int(imageSize.height) * 3)
    }

    // MARK: Pointer

    /// The pixel under a point of a pane: "R: … G: … B: … Alpha: … Hex: … Index: …".
    func readout(at p: CGPoint, pane: Int?) {
        let img = pane.flatMap { results[$0]?.image } ?? composite
        guard let img, p.x >= 0, p.y >= 0, Int(p.x) < img.width, Int(p.y) < img.height,
              let one = img.cropping(to: CGRect(x: Int(p.x), y: Int(p.y), width: 1, height: 1)) else { readout = ""; return }
        var px = [UInt8](repeating: 0, count: 4)
        guard let ctx = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        ctx.draw(one, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let c = PaletteColor(px[0], px[1], px[2])
        // the index in the colour table of the slice under the pointer
        let file = pane.flatMap { results[$0]?.files.first { $0.rect.contains(p) } }
        let index = file.flatMap { $0.output.settings.format.isIndexed ? $0.output.palette.firstIndex(of: c) : nil }.map(String.init) ?? "--"
        readout = "R: \(px[0])   G: \(px[1])   B: \(px[2])   Alpha: \(px[3])   Hex: \(c.hex)   Index: \(index)"
        lastPixel = RGB(Double(px[0]) / 255, Double(px[1]) / 255, Double(px[2]) / 255)
    }
    var lastPixel: RGB?

    /// A user slice under an image point (Slice Select).
    func pickSlice(at p: CGPoint) {
        let k = 100 / percent
        let q = CGPoint(x: p.x * k, y: p.y * k)
        guard let hit = SliceOps.numbered(doc.document).last(where: { $0.rect.contains(q) }) else { return }
        selected = 0
        selectedSlice = hit.userID
        if let id = hit.userID { SliceUI.shared.select([id], in: doc) }
    }

    func zoomIn(_ inward: Bool) {
        let z = zoom ?? fitZoom
        zoom = inward ? (Self.zooms.first { $0 > z + 0.001 } ?? 16) : (Self.zooms.last { $0 < z - 0.001 } ?? 0.125)
    }

    static func zoomLabel(_ z: Double) -> String {
        let p = z * 100
        return p == p.rounded() ? "\(Int(p))%" : String(format: "%.1f%%", p)
    }

    // MARK: Save

    /// Save…: one file (no user slices) or the chosen slices into an "images" folder.
    func save(close: @escaping () -> Void) {
        let hasUser = !doc.document.slices.isEmpty
        let s = current
        var target: URL?
        if hasUser {
            let p = NSOpenPanel()
            p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true
            p.prompt = "Save"; p.message = "Choose where the “images” folder goes"
            p.directoryURL = DocumentSession.shared.defaultDirectory(for: doc)
            guard p.runModal() == .OK, let url = p.url else { return }
            target = url.appendingPathComponent("images", isDirectory: true)
        } else {
            let p = NSSavePanel()
            p.nameFieldStringValue = doc.title + "." + s.format.fileExtension
            p.directoryURL = DocumentSession.shared.defaultDirectory(for: doc)
            guard p.runModal() == .OK, let url = p.url else { return }
            target = url
        }
        guard let target else { return }
        message = "Saving…"
        Task {
            let single = !hasUser
            if single {
                guard let r = results[0], let f = r.files.first else { message = "Nothing to save."; return }
                do { try SafeFiles.checkOutput(target, madeFrom: doc.document.sourceFiles); try f.output.data.write(to: target, options: .atomic); commit(); close() } catch { message = error.localizedDescription }
                return
            }
            switch await SaveForWebDialog.run(doc, which: which, base: panes[0], sliceSettings: sliceSettings, percent: percent,
                                              resample: resample, convert: convertToSRGB, loops: doc.document.animation == nil ? nil : loops, to: target) {
            case .success(let urls):
                if urls.isEmpty { message = "Nothing to save." } else { commit(); close() }
            case .failure(let e): message = e.localizedDescription
            }
        }
    }

    /// Preview…: the optimized image in the default browser with its settings.
    func previewInBrowser() {
        guard let f = results[0]?.files.first else { return }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("photon-sfw-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let img = dir.appendingPathComponent(f.fileName)
        try? f.output.data.write(to: img)
        let s = f.output.settings
        let html = """
        <html><head><meta charset="utf-8"><title>\(doc.title)</title></head><body style="font: 12px -apple-system">
        <img src="\(f.fileName)"><p>\(s.format.label) · \(f.output.width) × \(f.output.height) · \(WebSize.label(f.output.bytes)) · \(speed.annotation(f.output.bytes))<br>
        \(s.annotation(colorsUsed: f.output.colorsUsed).joined(separator: " · "))</p></body></html>
        """
        let page = dir.appendingPathComponent("index.html")
        try? html.write(to: page, atomically: true, encoding: .utf8)
        NSWorkspace.shared.open(page)
    }
}

/// The dialog.
struct SaveForWebView: View {
    @Bindable var model: SaveForWebModel
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Save for Web (\(SaveForWebModel.zoomLabel(model.zoom ?? model.fitZoom)))").font(.headline)
                Spacer()
                Picker("", selection: $model.tab) { ForEach(SaveForWebModel.Tab.allCases) { Text($0.rawValue).tag($0) } }
                    .pickerStyle(.segmented).labelsHidden().frame(width: 300)
                    .onChange(of: model.tab) { _, _ in model.tabChanged() }
                Spacer()
            }
            HStack(alignment: .top, spacing: 8) {
                SaveForWebTools(model: model)
                SaveForWebPanes(model: model).frame(width: 800, height: 620)
                SaveForWebSettings(model: model).frame(width: 340)
            }
            SaveForWebBottomBar(model: model, close: close)
        }
        .frame(width: 1210)
    }
}
