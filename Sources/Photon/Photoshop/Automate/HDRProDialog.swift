import AppKit
import PhotonCore
import SwiftUI

/// File ▸ Automate ▸ Merge to HDR Pro…: the photos first, then the merge with its preview, the photos under it and the toning
/// beside it, as Photoshop has it. What comes out opens as a new document.
@MainActor @Observable final class HDRProModel {
    enum Use: String, CaseIterable {
        case files, folder, filmstrip
        var label: String {
            switch self {
            case .files: "Files"
            case .folder: "Folder"
            case .filmstrip: "Current Selection from Photos"
            }
        }
    }
    struct Photo: Identifiable {
        let url: URL
        var on = true
        var thumbnail: CGImage?
        /// Next to the middle exposure, stops, once merged.
        var ev: Double?
        var id: URL { url }
    }

    // the first dialog
    var use = Use.files { didSet { if use != oldValue { photos = use == .filmstrip ? Self.photos(ContactSheetModel.filmstrip) : [] } } }
    var picked: URL?
    private(set) var merging = false

    // the second
    var photos: [Photo] = []
    var options: HDRPro { didSet { if options != oldValue { changed(from: oldValue) } } }
    var showCurve = false
    private(set) var preview: CGImage?
    private(set) var histogram: [Double] = []
    private(set) var range = 0.0
    private(set) var problem: String?
    /// A merge for the preview is under way.
    private(set) var working = false
    /// The document is being made.
    private(set) var making = false
    @ObservationIgnored let opening: HDRPro
    @ObservationIgnored private var proxy: HDRPro.Proxy?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var drawing: Task<Void, Never>?
    @ObservationIgnored private var redraw = false
    /// Pictures of the open documents, made for Add Open Files.
    @ObservationIgnored private var temporary: URL?

    static var current: HDRProModel?
    /// Kept while the app runs, as Photoshop keeps the dialog's.
    static var last = HDRPro()
    static let histogramRange = -12.0...8.0

    init() {
        var o = Self.last
        o.base = nil
        options = o; opening = o
        let f = ContactSheetModel.filmstrip
        if f.count > 1 { use = .filmstrip; photos = Self.photos(f) }
    }

    static func photos(_ urls: [URL]) -> [Photo] {
        var seen = Set<URL>()
        return urls.filter { !PhotoScanner.isVideo($0) }.compactMap { u in
            let p = VirtualCopy.parse(u)?.master ?? u
            return seen.insert(p).inserted ? Photo(url: p) : nil
        }
    }

    func add(_ urls: [URL]) { photos = Self.photos(photos.map(\.url) + urls) }

    func browse() {
        let p = NSOpenPanel()
        p.canChooseDirectories = use == .folder
        p.canChooseFiles = use == .files
        p.allowsMultipleSelection = use == .files
        if use == .files { p.allowedContentTypes = [.image, .rawImage] }
        p.prompt = "Choose"
        if let f = DocumentSession.shared.library?.folder { p.directoryURL = f }
        guard p.runModal() == .OK else { return }
        if use == .folder { photos = p.url.map { Self.photos(ContactSheet.sources([$0], subfolders: false).filter { !DocumentPackage.isDocument($0) }) } ?? [] } else { add(p.urls) }
    }

    /// Add Open Files: each open document's picture, flattened, as a TIFF.
    func addOpen() {
        let docs = DocumentSession.shared.documents
        guard !docs.isEmpty else { return }
        do {
            let dir = try temporary ?? FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: FileManager.default.temporaryDirectory, create: true)
            temporary = dir
            var made: [URL] = []
            for (i, d) in docs.enumerated() {
                var o = ExportOptions(); o.format = .tiff
                let name = d.title.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
                let u = dir.appendingPathComponent("\(name)\(photos.contains { $0.url.lastPathComponent == "\(name).tif" } || made.contains { $0.lastPathComponent == "\(name).tif" } ? "-\(i + 1)" : "").tif")
                _ = try DocExporter.write(d.document, renderer: d.renderer, options: o, to: u)
                made.append(u)
            }
            add(made); problem = nil
        } catch { problem = error.localizedDescription }
    }

    func remove() { photos.removeAll { $0.url == picked }; picked = nil }

    // MARK: Merging

    /// From the photos to the merge.
    func start() {
        guard photos.count > 1 else { return }
        merging = true
        let urls = photos.map(\.url)
        Task.detached(priority: .userInitiated) { [weak self] in
            for u in urls {
                let t = HDRPro.thumbnail(u, edge: 220)
                await MainActor.run { if let self, let i = self.photos.firstIndex(where: { $0.url == u }) { self.photos[i].thumbnail = t } }
            }
        }
        merge()
    }

    private var chosen: [Int] { photos.indices.filter { photos[$0].on } }
    /// The settings for the ticked photos alone.
    private var settings: HDRPro {
        var o = options
        o.base = options.base.flatMap { chosen.firstIndex(of: $0) }
        return o
    }
    var canFinish: Bool { proxy != nil && !working && !making && problem == nil }

    func toggle(_ i: Int) {
        guard !(photos[i].on && chosen.count == 2) else { return }                 // a merge is of two at least
        photos[i].on.toggle()
        if !photos[i].on, options.base == i { options.base = nil } else { merge() }
    }

    private func changed(from old: HDRPro) {
        guard merging else { return }
        if options.align != old.align || options.removeGhosts != old.removeGhosts || options.base != old.base { merge() } else { draw() }
    }

    private func merge() {
        task?.cancel()
        working = true; problem = nil
        let which = chosen, urls = which.map { photos[$0].url }, o = settings
        task = Task.detached(priority: .userInitiated) { [weak self] in
            let r = Result { () -> HDRPro.Proxy in
                let sources = try urls.map(MergeSource.asShown)
                let l = try o.light(sources, edge: 1200, cancelled: { Task.isCancelled })
                if Task.isCancelled { throw CancellationError() }
                return HDRPro.Proxy(l, full: sources[0].size)
            }
            let stopped = Task.isCancelled
            let bars = (try? r.get())?.measure.histogram(HDRProModel.histogramRange, bins: 100) ?? []
            await MainActor.run {
                guard let self, !stopped else { return }
                self.working = false
                switch r {
                case .failure(let e): self.proxy = nil; self.problem = e.localizedDescription
                case .success(let p):
                    self.proxy = p; self.histogram = bars; self.range = p.light.range
                    for i in self.photos.indices { self.photos[i].ev = nil }
                    for (k, i) in which.enumerated() { self.photos[i].ev = p.light.exposures[k] }
                    self.shownBase = which[p.light.base]
                    self.draw()
                }
            }
        }
    }
    /// The photo with the green frame.
    private(set) var shownBase = 0

    /// Shows the newest settings; those that come while one is drawn wait for it.
    private func draw() {
        guard drawing == nil else { redraw = true; return }
        guard let p = proxy else { return }
        let o = options
        drawing = Task.detached(priority: .userInitiated) { [weak self] in
            let i = p.shown(o)
            await MainActor.run {
                guard let self else { return }
                self.preview = i; self.drawing = nil
                if self.redraw { self.redraw = false; self.draw() }
            }
        }
    }
    var isDrawing: Bool { drawing != nil }

    /// OK: the document at full size; `close` when it's open.
    func run(close: @escaping () -> Void) {
        guard canFinish else { return }
        making = true
        Self.last = options
        let urls = chosen.map { photos[$0].url }, o = settings
        task = Task.detached(priority: .userInitiated) { [weak self] in
            var home: DocumentPackage?
            let r = Result { () -> PhotonDocument in
                let p = try DocumentPackage.newUntitled()
                home = p
                return try o.document(urls, into: p, cancelled: { Task.isCancelled }).document
            }
            let stopped = Task.isCancelled
            // its own new, unnamed package
            if stopped || (try? r.get()) == nil, let home { try? FileManager.default.removeItem(at: home.directory) }
            await MainActor.run { [home] in
                guard let self else { return }
                self.making = false
                if stopped { return }
                switch r {
                case .failure(let e): self.problem = e.localizedDescription
                case .success(let d):
                    close()
                    let session = DocumentSession.shared
                    var name = "Untitled_HDR", n = 2
                    while session.documents.contains(where: { $0.title == name }) { name = "Untitled_HDR\(n)"; n += 1 }
                    if let home { session.activate(session.open(d, in: home, named: name)); session.showPhotoshopMode() }
                }
            }
        }
    }

    func stop() {
        task?.cancel()
        if let temporary { try? FileManager.default.removeItem(at: temporary) }
        temporary = nil
    }
}

struct HDRProDialog: View {
    @Bindable var model: HDRProModel
    let close: () -> Void

    static func present() {
        let m = HDRProModel()
        if PSDialog.present({ close in HDRProDialog(model: m) { m.stop(); HDRProModel.current = nil; close() } }) { HDRProModel.current = m }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Merge to HDR Pro").font(.headline)
            if model.merging { merge } else { source }
        }
    }

    // MARK: Which photos

    private var source: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 10) {
                GroupBox("Source Files") {
                    HStack(alignment: .top, spacing: 10) {
                        VStack(alignment: .leading, spacing: 8) {
                            Picker("Use:", selection: $model.use) { ForEach(HDRProModel.Use.allCases, id: \.self) { Text($0.label).tag($0) } }.frame(width: 290)
                            List(selection: $model.picked) {
                                ForEach(model.photos) { p in Text(p.url.lastPathComponent).lineLimit(1).truncationMode(.middle).tag(p.url) }
                            }
                            .listStyle(.bordered).frame(width: 330, height: 200)
                        }
                        VStack(spacing: 8) {
                            Button("Browse…") { model.browse() }.disabled(model.use == .filmstrip)
                            Button("Remove") { model.remove() }.disabled(model.picked == nil)
                            Button("Add Open Files") { model.addOpen() }.disabled(DocumentSession.shared.documents.isEmpty)
                        }
                        .buttonStyle(.bordered)
                    }
                    .padding(4)
                }
                Toggle("Attempt to Automatically Align Source Images", isOn: $model.options.align).toggleStyle(.checkbox)
                Text(model.problem ?? (model.photos.count < 2 ? "Choose two or more exposures of the same scene." : "\(model.photos.count) photos")).font(.caption)
                    .foregroundStyle(model.problem == nil ? Color.secondary : .orange)
            }
            VStack(spacing: 8) {
                Button("OK") { model.start() }.keyboardShortcut(.defaultAction).disabled(model.photos.count < 2).frame(width: 90)
                Button("Cancel", action: close).keyboardShortcut(.cancelAction).frame(width: 90)
            }
        }
    }

    // MARK: The merge

    private var merge: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(spacing: 10) {
                ZStack {
                    Color(white: 0.2)
                    if let i = model.preview { Image(decorative: i, scale: 1).resizable().aspectRatio(contentMode: .fit) }
                    if let p = model.problem { Text(p).padding(12).background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 6)).foregroundStyle(.white).padding() }
                    if model.working || model.making {
                        HStack(spacing: 8) { ProgressView().controlSize(.small); Text(model.making ? "Making the document…" : "Merging…") }
                            .padding(10).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
                    }
                }
                .frame(width: 640, height: 430)
                .accessibilityLabel("Preview of the merged photo")
                ScrollView(.horizontal) { HStack(alignment: .top, spacing: 10) { ForEach(Array(model.photos.enumerated()), id: \.element.id) { i, p in photo(i, p) } }.padding(4) }
                    .frame(width: 640, height: 122)
            }
            VStack(alignment: .leading, spacing: 10) {
                if model.options.bits < 32 { HDRToningPresetRow(toning: $model.options.toning) }
                Toggle("Remove ghosts", isOn: $model.options.removeGhosts).toggleStyle(.checkbox).padding(.leading, 86)
                    .help("Keeps things that moved as one photo has them. Click a photo to choose which: it gets the green frame.")
                HStack {
                    Text("Mode:").frame(width: 78, alignment: .trailing)
                    Picker("", selection: $model.options.bits) { ForEach([32, 16, 8], id: \.self) { Text("\($0) Bit").tag($0) } }.labelsHidden().frame(width: 100)
                }
                if model.options.bits == 32 { whitePoint } else {
                    ScrollView { HDRToningOptions(toning: $model.options.toning, showCurve: $model.showCurve).padding(.trailing, 14) }.frame(height: 410)
                }
                Spacer(minLength: 0)
                HStack {
                    Spacer()
                    if model.making { Button("Cancel", action: close).keyboardShortcut(.cancelAction) } else {
                        PSCancelButton(cancel: close, reset: { model.options = model.opening })
                    }
                    Button("OK") { model.run(close: close) }.keyboardShortcut(.defaultAction).disabled(!model.canFinish)
                }
            }
            .frame(width: 394, height: 562, alignment: .topLeading)
        }
    }

    private func photo(_ i: Int, _ p: HDRProModel.Photo) -> some View {
        let base = model.options.removeGhosts && model.shownBase == i
        return VStack(spacing: 4) {
            ZStack {
                Color(white: 0.25)
                if let t = p.thumbnail { Image(decorative: t, scale: 1).resizable().aspectRatio(contentMode: .fit) }
            }
            .frame(width: 104, height: 74).opacity(p.on ? 1 : 0.4)
            .overlay(Rectangle().strokeBorder(base ? Color.green : .clear, lineWidth: 3))
            .onTapGesture { if model.options.removeGhosts, p.on { model.options.base = i } }
            .help(p.url.lastPathComponent)
            HStack(spacing: 4) {
                Toggle("", isOn: Binding(get: { p.on }, set: { _ in model.toggle(i) })).toggleStyle(.checkbox).labelsHidden().accessibilityLabel("Use \(p.url.lastPathComponent)")
                Text(p.on ? p.ev.map { String(format: "%+.2f EV", abs($0) < 0.005 ? 0 : $0) } ?? "…" : "Off").font(.caption).monospacedDigit()
            }
        }
    }

    private var whitePoint: some View {
        let r = HDRProModel.histogramRange
        // the slider's knob is where white is on the histogram over it
        let white = Binding(get: { -model.options.whitePoint }, set: { v in model.options.whitePoint = -(abs(v) < 0.1 ? 0 : v) })
        return VStack(alignment: .leading, spacing: 4) {
            Text("Set White Point Preview:")
            Canvas { g, size in
                g.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(white: 0.15)))
                let n = model.histogram.count, w = size.width / CGFloat(max(n, 1))
                for (i, v) in model.histogram.enumerated() {
                    let h = CGFloat(v.squareRoot()) * (size.height - 4)
                    g.fill(Path(CGRect(x: CGFloat(i) * w, y: size.height - h, width: w + 0.5, height: h)), with: .color(Color(white: 0.75)))
                }
                let x = CGFloat((white.wrappedValue - r.lowerBound) / (r.upperBound - r.lowerBound)) * size.width
                g.fill(Path(CGRect(x: x - 0.5, y: 0, width: 1, height: size.height)), with: .color(.red))
            }
            .frame(height: 110).padding(.horizontal, 8)
            Slider(value: white, in: r).resetsOnDoubleClick { model.options.whitePoint = 0 }.accessibilityLabel("White point")
            Text((model.options.whitePoint == 0 ? "White is the middle photo's." : String(format: "White is %.1f stops %@ the middle photo's.", abs(white.wrappedValue), white.wrappedValue > 0 ? "over" : "under"))
                 + String(format: " The photos span %.1f stops. This only changes how the document is shown; all of its light is kept.", model.range))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}
