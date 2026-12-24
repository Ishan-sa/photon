import AppKit
import PhotonCore
import SwiftUI

/// File ▸ Automate ▸ Contact Sheet II…, laid out as Photoshop's: Source Images, Document, Thumbnails
/// and Use Filename as Caption, with the page's layout beside them. Each page opens as a document.
@MainActor @Observable final class ContactSheetModel {
    /// Photoshop's Use menu; the filmstrip stands in for Bridge.
    enum Use: String, Codable, CaseIterable {
        case filmstrip, files, folder, open
        var label: String {
            switch self {
            case .filmstrip: "Current Selection from Photos"
            case .files: "Files"
            case .folder: "Folder"
            case .open: "Current Open Documents"
            }
        }
    }
    enum Units: String, Codable, CaseIterable {
        case inches, cm, mm, pixels
        func pixels(_ v: Double, _ ppi: Double) -> Double {
            switch self {
            case .inches: v * ppi
            case .cm: v * ppi / 2.54
            case .mm: v * ppi / 25.4
            case .pixels: v
            }
        }
        func from(_ px: Double, _ ppi: Double) -> Double {
            let v = px / pixels(1, ppi)
            return self == .pixels ? v.rounded() : (v * 1000).rounded() / 1000
        }
    }
    /// Remembered between uses, as the dialog shows them.
    struct Settings: Codable, Equatable {
        var use = Use.filmstrip
        var subfolders = false
        var units = Units.inches
        var width = 8.0, height = 10.0
        var horizontal = 0.08, vertical = 0.08
        var sheet = ContactSheet()
    }

    var s: Settings
    let opening: Settings
    var chosen: [URL] = []
    private(set) var found: [URL] = []
    private(set) var looking = false
    /// Photos done, while the pages are being made.
    private(set) var done: Int?
    private(set) var total = 0
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var search: Task<Void, Never>?

    static let key = "ps.contactSheet"
    static var current: ContactSheetModel?

    init() {
        let d = DocumentFileState.isHarness ? nil : UserDefaults.standard.data(forKey: Self.key)
        var v = d.flatMap { try? JSONDecoder().decode(Settings.self, from: $0) } ?? Settings()
        if v.use == .filmstrip, Self.filmstrip.isEmpty { v.use = DocumentSession.shared.documents.isEmpty ? .folder : .open }
        s = v; opening = v
    }

    /// The photos selected in Photos, in the filmstrip's order.
    static var filmstrip: [URL] {
        guard let m = DocumentSession.shared.library else { return [] }
        let picked = m.items.filter { m.selection.contains($0.id) }.map(\.id)
        return picked.isEmpty ? m.currentID.map { [$0] } ?? [] : picked
    }

    /// The sheet as set, in pixels.
    var sheet: ContactSheet {
        var c = s.sheet
        func px(_ v: Double) -> Double { let p = s.units.pixels(v, c.ppi); return p.isFinite ? min(max(p, -1), 1e6) : -1 }
        c.width = Int(px(s.width).rounded()); c.height = Int(px(s.height).rounded())
        c.horizontal = px(s.horizontal); c.vertical = px(s.vertical)
        return c
    }

    func use(_ u: Units) {
        let ppi = s.sheet.ppi, old = s.units
        func turn(_ v: Double) -> Double { u.from(old.pixels(v, ppi), ppi) }
        s.width = turn(s.width); s.height = turn(s.height); s.horizontal = turn(s.horizontal); s.vertical = turn(s.vertical)
        s.units = u
    }

    var sources: [ContactSheet.Source] {
        switch s.use {
        case .filmstrip: Self.filmstrip.map { ContactSheet.Source($0) }
        case .files, .folder: found.map { ContactSheet.Source($0) }
        case .open: DocumentSession.shared.documents.map { .init($0.document, in: $0.package, name: $0.title) }
        }
    }

    /// What the chosen source comes to: "12 photos, 1 page".
    var count: String {
        if looking { return "Looking…" }
        let n = sources.count
        guard n > 0 else {
            switch s.use {
            case .filmstrip: return "No photo is selected in Photos"
            case .files, .folder: return chosen.isEmpty ? "Nothing chosen" : "No photos or documents there"
            case .open: return "No document is open"
            }
        }
        let what = s.use == .open ? "document" : "photo"
        guard sheet.problem == nil else { return "\(n) \(what)\(n == 1 ? "" : "s")" }
        let p = sheet.pages(for: n)
        return "\(n) \(what)\(n == 1 ? "" : "s"), \(p) page\(p == 1 ? "" : "s")"
    }

    /// Opens up the chosen files or folder, off the main thread.
    func look() {
        search?.cancel()
        let urls = chosen, sub = s.subfolders && s.use == .folder
        looking = true
        search = Task {
            let f = await Task.detached(priority: .userInitiated) { ContactSheet.sources(urls, subfolders: sub) }.value
            guard !Task.isCancelled else { return }
            found = f; looking = false
        }
    }

    func choose() {
        let p = NSOpenPanel()
        p.canChooseDirectories = s.use == .folder
        p.canChooseFiles = s.use == .files
        p.allowsMultipleSelection = s.use == .files
        if s.use == .files { p.allowedContentTypes = [.image, .rawImage, DocumentPackage.contentType] }
        p.prompt = "Choose"
        if let f = DocumentSession.shared.library?.folder { p.directoryURL = f }
        guard p.runModal() == .OK else { return }
        chosen = p.urls
        look()
    }

    var canRun: Bool { done == nil && !looking && sheet.problem == nil && !sources.isEmpty }

    /// Makes the pages and opens them; `close` when they are open or it was stopped.
    func run(close: @escaping () -> Void) {
        guard canRun else { return }
        let sheet = sheet, sources = sources
        if !DocumentFileState.isHarness, let d = try? JSONEncoder().encode(s) { UserDefaults.standard.set(d, forKey: Self.key) }
        done = 0; total = sources.count
        task = Task.detached(priority: .userInitiated) { [weak self] in
            var packages: [DocumentPackage] = []
            let result = Result {
                try sheet.make(sources, package: { _ in
                    let p = try DocumentPackage.newUntitled()
                    packages.append(p)
                    return p
                }, progress: { n in
                    Task { @MainActor in self?.done = n }
                    return !Task.isCancelled
                })
            }
            // pages of a sheet that wasn't finished: their own new, unnamed packages
            if case .failure = result { for p in packages { try? FileManager.default.removeItem(at: p.directory) } }
            await MainActor.run {
                close()
                self?.done = nil
                Self.open(result)
            }
        }
    }

    func stop() { task?.cancel() }

    private static func open(_ r: Result<(pages: [ContactSheet.Page], failed: [ContactSheet.Failed]), Error>) {
        let session = DocumentSession.shared
        switch r {
        case .failure(let e):
            if !(e is CancellationError) { session.alert = "The contact sheet couldn't be made. \(e.localizedDescription)" }
        case .success(let made):
            for (i, p) in made.pages.enumerated() {
                DocumentFileState.shared.noteCreatedUntitled(p.package)
                let m = DocumentModel(document: p.document, package: p.package, fileURL: nil)
                m.untitledName = ContactSheet.pageName(i + 1)
                m.markDirty()
                session.add(m)
                DocumentFileState.shared.didOpen(m, session: session)
            }
            if let first = made.pages.first, let m = session.documents.first(where: { $0.package.directory == first.package.directory }) {
                session.activate(m)
                session.showPhotoshopMode()
            }
            if !made.failed.isEmpty {
                let names = made.failed.prefix(5).map { "\($0.photo.lastPathComponent): \($0.why)" }.joined(separator: "\n")
                let n = made.failed.count
                session.alert = "\(n) photo\(n == 1 ? "" : "s") couldn't be read and \(n == 1 ? "isn't" : "aren't") on the contact sheet.\n\(names)\(n > 5 ? "\nand \(n - 5) more" : "")"
            }
        }
    }
}

struct ContactSheetDialog: View {
    @Bindable var model: ContactSheetModel
    let close: () -> Void

    static func present() {
        let m = ContactSheetModel()
        if PSDialog.present({ close in ContactSheetDialog(model: m) { ContactSheetModel.current = nil; close() } }) { ContactSheetModel.current = m }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Contact Sheet II").font(.headline)
            HStack(alignment: .top, spacing: 18) {
                VStack(alignment: .leading, spacing: 10) { source; document; thumbnails; caption }
                    .frame(width: 430)
                VStack(spacing: 8) {
                    ContactSheetLayout(sheet: model.sheet, count: model.sources.count)
                    Text(model.sheet.problem ?? model.count).font(.caption).foregroundStyle(model.sheet.problem == nil ? Color.secondary : .orange)
                        .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                }
                .frame(width: 170)
                .padding(.top, 6)
            }
            .disabled(model.done != nil)
            HStack {
                if let d = model.done {
                    ProgressView(value: Double(min(d, model.total)), total: Double(max(model.total, 1))).frame(width: 220)
                    Text("\(min(d + 1, model.total)) of \(model.total)").font(.caption).monospacedDigit().foregroundStyle(.secondary)
                }
                Spacer()
                if model.done != nil {
                    Button("Stop") { model.stop() }.keyboardShortcut(.cancelAction)
                } else {
                    PSCancelButton(cancel: close, reset: { model.s = model.opening })
                }
                Button("OK") { model.run(close: close) }.keyboardShortcut(.defaultAction).disabled(!model.canRun)
            }
        }
    }

    private var source: some View {
        GroupBox("Source Images") {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Picker("Use:", selection: Binding(get: { model.s.use }, set: { u in
                        if u != model.s.use { model.chosen = []; model.look() }
                        model.s.use = u
                    })) { ForEach(ContactSheetModel.Use.allCases, id: \.self) { Text($0.label).tag($0) } }
                        .frame(width: 290)
                    if model.s.use == .files || model.s.use == .folder { Button("Choose…") { model.choose() } }
                }
                if model.s.use == .folder {
                    Text(model.chosen.first?.path ?? "Choose a folder of photos or documents").font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    Toggle("Include Subfolders", isOn: Binding(get: { model.s.subfolders }, set: { model.s.subfolders = $0; model.look() }))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// The bits per channel, below 0 for Grayscale; the profile follows the mode.
    private var mode: Binding<Int> {
        Binding(get: { model.s.sheet.colorSpace.isGray ? -model.s.sheet.bitDepth : model.s.sheet.bitDepth }, set: { v in
            model.s.sheet.bitDepth = abs(v)
            if model.s.sheet.colorSpace.isGray != (v < 0) { model.s.sheet.colorSpace = v < 0 ? .workingGray : .workingRGB }
        })
    }

    private var document: some View {
        GroupBox("Document") {
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                GridRow {
                    label("Units:")
                    Picker("", selection: Binding(get: { model.s.units }, set: { model.use($0) })) {
                        ForEach(ContactSheetModel.Units.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .labelsHidden().frame(width: 90)
                    label("Mode:")
                    Picker("", selection: mode) {
                        Text("Grayscale, 8-bit").tag(-8); Text("Grayscale, 16-bit").tag(-16)
                        Text("RGB Color, 8-bit").tag(8); Text("RGB Color, 16-bit").tag(16)
                    }
                        .labelsHidden().frame(width: 150)
                }
                GridRow {
                    label("Width:"); number($model.s.width)
                    label("Color Profile:")
                    Picker("", selection: $model.s.sheet.colorSpace) { ForEach(model.s.sheet.colorSpace.isGray ? DocColorSpace.grays : DocColorSpace.allCases, id: \.self) { Text($0.profileName).tag($0) } }
                        .labelsHidden().frame(width: 150)
                }
                GridRow { label("Height:"); number($model.s.height); Color.clear.frame(width: 1, height: 1); Toggle("Flatten All Layers", isOn: $model.s.sheet.flatten) }
                GridRow { label("Resolution:"); number($model.s.sheet.ppi); Text("pixels/inch").foregroundStyle(.secondary).gridCellColumns(2) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var thumbnails: some View {
        GroupBox("Thumbnails") {
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                GridRow {
                    label("Place:")
                    Picker("", selection: $model.s.sheet.order) { ForEach(ContactSheet.Order.allCases, id: \.self) { Text($0.label).tag($0) } }
                        .labelsHidden().frame(width: 110)
                    Toggle("Use Auto-Spacing", isOn: $model.s.sheet.autoSpacing).gridCellColumns(2)
                }
                GridRow { label("Columns:"); whole($model.s.sheet.columns); label("Vertical:"); number($model.s.vertical).disabled(model.s.sheet.autoSpacing) }
                GridRow { label("Rows:"); whole($model.s.sheet.rows); label("Horizontal:"); number($model.s.horizontal).disabled(model.s.sheet.autoSpacing) }
                GridRow { Color.clear.frame(width: 1, height: 1); Toggle("Rotate For Best Fit", isOn: $model.s.sheet.rotate).gridCellColumns(3) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var caption: some View {
        GroupBox {
            HStack(spacing: 8) {
                let family = TypeFonts.family(of: model.s.sheet.font)
                Text("Font:")
                FontFamilyPopup(family: family, width: 150) { f in
                    if let ps = TypeFonts.font(family: f, style: TypeFonts.style(of: model.s.sheet.font)) { model.s.sheet.font = ps }
                }
                .frame(width: 150)
                FontStylePopup(family: family, style: TypeFonts.style(of: model.s.sheet.font)) { model.s.sheet.font = $0 }
                Text("Size:")
                number($model.s.sheet.fontSize, width: 46)
                Text("pt").foregroundStyle(.secondary)
            }
            .disabled(!model.s.sheet.caption)
            .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            Toggle("Use Filename as Caption", isOn: $model.s.sheet.caption)
        }
    }

    private func label(_ s: String) -> some View { Text(s).gridColumnAlignment(.trailing) }
    private func number(_ v: Binding<Double>, width: CGFloat = 70) -> some View {
        TextField("", value: v, format: .number.precision(.fractionLength(0...3)).grouping(.never)).labelsHidden().multilineTextAlignment(.trailing).frame(width: width)
    }
    private func whole(_ v: Binding<Int>) -> some View {
        TextField("", value: v, format: .number.grouping(.never)).labelsHidden().multilineTextAlignment(.trailing).frame(width: 70)
    }
}

/// The page with its cells; those the photos fill on the first page are darker.
private struct ContactSheetLayout: View {
    let sheet: ContactSheet
    let count: Int
    var body: some View {
        let w = CGFloat(max(1, sheet.width)), h = CGFloat(max(1, sheet.height)), k = min(150 / w, 190 / h)
        Canvas { g, size in
            g.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.white))
            guard sheet.problem == nil else { return }
            for i in 0..<sheet.perPage {
                let c = sheet.cell(i)
                func r(_ b: CGRect) -> CGRect { CGRect(x: b.minX * k, y: b.minY * k, width: max(0.5, b.width * k), height: max(0.5, b.height * k)) }
                g.fill(Path(r(c.photo)), with: .color(Color(white: i < count ? 0.45 : 0.85)))
                if sheet.caption, sheet.perPage <= 400 {
                    g.fill(Path(r(c.caption).insetBy(dx: r(c.caption).width * 0.2, dy: r(c.caption).height * 0.35)), with: .color(Color(white: i < count ? 0.6 : 0.88)))
                }
            }
        }
        .frame(width: max(2, w * k), height: max(2, h * k))
        .border(Color.black.opacity(0.4), width: 0.5)
        .frame(width: 170, height: 196)
        .accessibilityLabel("\(sheet.columns) columns, \(sheet.rows) rows")
    }
}

/// --ps-contact-sheet k=v,…: the dialog; use, folder, columns, rows, width, height, units, rotate, layers, nocaption, stop.
/// Its picture goes to out.dialog.png, then OK.
enum ContactSheetHarness {
    @MainActor static func run(_ a: [String]) async {
        guard let i = a.firstIndex(of: "--ps-contact-sheet"), i + 1 < a.count else { return }
        let k = Dictionary(a[i + 1].split(separator: ",").map { p in let q = p.split(separator: "=", maxSplits: 1).map(String.init); return (q[0], q.count > 1 ? q[1] : "") }, uniquingKeysWith: { $1 })
        ContactSheetDialog.present()
        guard let m = ContactSheetModel.current else { print("ps-contact-sheet: didn't open"); return }
        if let u = k["use"].flatMap(ContactSheetModel.Use.init) { m.s.use = u }
        if let f = k["folder"] { m.s.use = .folder; m.chosen = [URL(fileURLWithPath: f)]; m.s.subfolders = k["subfolders"] != nil; m.look() }
        if let u = k["units"].flatMap(ContactSheetModel.Units.init) { m.use(u) }
        if let v = k["width"].flatMap(Double.init) { m.s.width = v }
        if let v = k["height"].flatMap(Double.init) { m.s.height = v }
        if let v = k["columns"].flatMap(Int.init) { m.s.sheet.columns = v }
        if let v = k["rows"].flatMap(Int.init) { m.s.sheet.rows = v }
        m.s.sheet.rotate = k["rotate"] != nil; m.s.sheet.flatten = k["layers"] == nil; m.s.sheet.caption = k["nocaption"] == nil
        for _ in 0..<100 where m.looking { try? await Task.sleep(for: .milliseconds(50)) }
        try? await Task.sleep(for: .milliseconds(500))
        if let n = a.firstIndex(of: "--snapshot"), let w = NSApp.windows.first(where: { $0.isSheet }), let v = w.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
            v.cacheDisplay(in: v.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: a[n + 1]).deletingPathExtension().appendingPathExtension("dialog.png"))
        }
        let session = DocumentSession.shared, before = session.documents.count
        print("ps-contact-sheet:", m.count, "can run", m.canRun, "problem", m.sheet.problem ?? "-")
        guard m.canRun else { PSDialog.closeCurrent(); return }
        let t = Date()
        m.run(close: { ContactSheetModel.current = nil; PSDialog.closeCurrent() })
        if k["stop"] != nil { try? await Task.sleep(for: .milliseconds(100)); m.stop() }
        for _ in 0..<1200 where PSDialog.isOpen || m.done != nil { try? await Task.sleep(for: .milliseconds(50)) }
        print("ps-contact-sheet: opened", session.documents.dropFirst(before).map { "\($0.title) \($0.document.canvas.width)×\($0.document.canvas.height) \($0.document.layers.count) layers\($0.isDirty ? " unsaved" : "")" }.joined(separator: "; "),
              String(format: "in %.1f s;", Date().timeIntervalSince(t)), "active", session.active?.title ?? "-", session.alert ?? "")
    }
}
