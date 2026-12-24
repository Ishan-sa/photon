import AppKit
import PhotonCore
import SwiftUI
import UniformTypeIdentifiers

/// Lightroom's Print module: its settings, the page that's showing and the cell selected. Pages are
/// drawn by PhotonCore's `PrintRenderer`, for the preview, the files and the printer alike.
@MainActor @Observable final class PrintSession: ModuleUndoing {
    static let shared = PrintSession()

    enum Unit: String, CaseIterable {
        case inches, centimeters, millimeters, points, picas
        var label: String { rawValue.capitalized }
        var short: String { ["inches": "in", "centimeters": "cm", "millimeters": "mm", "points": "pt", "picas": "pi"][rawValue]! }
        var perInch: Double { ["inches": 1, "centimeters": 2.54, "millimeters": 25.4, "points": 72, "picas": 6][rawValue]! }
        var decimals: Int { self == .inches || self == .centimeters ? 2 : self == .picas ? 1 : 0 }
        func text(_ inches: Double) -> String { (inches * perInch).formatted(.number.precision(.fractionLength(0...decimals)).grouping(.never)) }
    }
    enum Snap: String, CaseIterable { case off, cells, grid; var label: String { rawValue.capitalized } }
    enum Job: String, CaseIterable { case printer, jpeg; var label: String { self == .printer ? "Printer" : "JPEG File" } }

    /// Settings that can't be printed (margins wider than the page) aren't taken.
    var layout: PrintLayout {
        didSet {
            guard layout != oldValue else { return }
            if layout.problem != nil { layout = oldValue; return }
            steps.note((oldValue, template))
            if let c = cell, !layout.cells.indices.contains(c) || layout.style == .grid { cell = nil }
            if let d = try? JSONEncoder().encode(layout) { UserDefaults.standard.set(d, forKey: "print.layout") }
        }
    }
    var use: ModuleUse { didSet { UserDefaults.standard.set(use.rawValue, forKey: "print.use"); page = 0 } }
    var job: Job { didSet { UserDefaults.standard.set(job.rawValue, forKey: "print.job") } }
    var jpegQuality: Int { didSet { UserDefaults.standard.set(jpegQuality, forKey: "print.jpegQuality") } }
    var unit: Unit { didSet { UserDefaults.standard.set(unit.rawValue, forKey: "print.unit") } }
    var snap: Snap { didSet { UserDefaults.standard.set(snap.rawValue, forKey: "print.snap") } }
    // Guides
    var guides = true
    var rulers = false
    var bleed = false
    var margins = true
    var imageCells = true
    var dimensions = false
    var pageGrid = false
    /// From 0.
    var page = 0
    /// The package's cell selected.
    var cell: Int?
    /// The photos on the page as it was drawn last, by cell.
    var placed: [Int: PrintRenderer.Placed] = [:]
    /// A photo is being dragged inside its cell.
    @ObservationIgnored var sliding = false
    /// Lock to Photo Aspect Ratio: a cell keeps its shape when it's sized.
    var lockAspect = false
    var template = "Maximize Size"
    private(set) var templates: [ModuleTemplate<PrintLayout>] = []
    /// The RGB printer profiles on this Mac.
    private(set) var profiles: [ICCProfileInfo] = []
    /// The last file made, and the last job made ready for the printer, for the harness.
    private(set) var exported: PrintExport.Made?
    /// The page as it was drawn last, and how often one was.
    @ObservationIgnored var drawn: (page: CGImage, times: Int)?
    private(set) var prepared: (pages: Int, paper: CGSize, dialog: Bool)?
    /// In the harness a job goes into this file instead of a printer, through the same printing.
    @ObservationIgnored var harnessPrintsTo: URL?

    @ObservationIgnored private let steps = ModuleUndo<(layout: PrintLayout, template: String)>()
    let undoName = "Print Layout"
    var undoStamp: Int? { steps.undoStamp }
    var redoStamp: Int? { steps.redoStamp }
    func undo() { steps.step(from: (layout, template)) { layout = $0.layout; template = $0.template } }
    func redo() { steps.step(from: (layout, template), forward: true) { layout = $0.layout; template = $0.template } }

    init() {
        let d = UserDefaults.standard
        layout = d.data(forKey: "print.layout").flatMap(PrintLayout.read) ?? PrintLayout.builtIns.first { $0.name == "Maximize Size" }!.settings
        use = d.string(forKey: "print.use").flatMap(ModuleUse.init) ?? .selected
        job = d.string(forKey: "print.job").flatMap(Job.init) ?? .printer
        jpegQuality = d.object(forKey: "print.jpegQuality") as? Int ?? 90
        unit = d.string(forKey: "print.unit").flatMap(Unit.init) ?? (Locale.current.measurementSystem == .us ? .inches : .centimeters)
        snap = d.string(forKey: "print.snap").flatMap(Snap.init) ?? .off
        reloadTemplates()
    }

    func findProfiles() async {
        guard profiles.isEmpty else { return }
        profiles = await Task.detached { SoftProof.outputProfiles().filter { $0.colorSpace.trimmingCharacters(in: .whitespaces) == "RGB" } }.value
    }

    // MARK: Photos and pages

    func items(_ m: LibraryModel) -> [PhotoItem] { m.items(use) }
    func pages(_ m: LibraryModel) -> Int { layout.pages(for: items(m).count) }
    func turn(to p: Int, _ m: LibraryModel) { page = min(max(p, 0), pages(m) - 1); cell = nil }

    private func edit(_ id: URL, _ m: LibraryModel) -> EditSettings { id == m.currentID ? m.edit : m.settings(for: id) }

    /// The photos, with settings read for those in `only` (all: nil): a page shows few of a folder's.
    func photos(_ items: [PhotoItem], _ m: LibraryModel, only: Set<Int>? = nil) -> [SlidePhoto] {
        items.enumerated().map { i, it in SlidePhoto(it, only?.contains(i) ?? true ? edit(it.id, m) : EditSettings()) }
    }

    /// The photos that cells of a Custom Package have of their own.
    func pinned(_ m: LibraryModel) -> [String: SlidePhoto] {
        guard layout.style == .custom else { return [:] }
        var out: [String: SlidePhoto] = [:]
        for path in Set(layout.cells.compactMap(\.photo)) {
            let u = URL(fileURLWithPath: path), c = VirtualCopy.parse(u)
            guard FileManager.default.fileExists(atPath: (c?.master ?? u).path) else { continue }
            out[path] = SlidePhoto(m.items.first { $0.id.path == path } ?? c.map { PhotoItem(master: $0.master, copyIndex: $0.index) } ?? PhotoItem(master: u), edit(u, m))
        }
        return out
    }

    // MARK: Guides

    /// The guide under the pointer, of those that show (inches from the page's top left).
    func guide(at p: CGPoint, near: Double) -> PrintLayout.Guide? { guides && (margins || imageCells) ? layout.guide(at: p, near: near, margins: margins, cells: imageCells) : nil }

    /// A guide dragged by `d` inches from where it was in `start`, in its slider's steps.
    func drag(_ g: PrintLayout.Guide, from start: PrintLayout, by d: Double) { layout = start.dragging(g, by: d, step: pow(10, -Double(unit.decimals)) / unit.perInch) }

    // MARK: Photos in their cells

    /// Zoom to Fill hides some of this cell's photo, so it can be dragged.
    func slides(_ cell: Int) -> Bool { layout.zoomToFill && placed[cell].map { max($0.hidden.width, $0.hidden.height) > 0.01 } ?? false }

    /// The photo in a cell dragged by `d` points on the page, from the offset it had.
    func slide(_ cell: Int, from start: CGPoint, by d: CGSize) {
        guard layout.zoomToFill, let p = placed[cell] else { return }
        let to = p.dragged(start, by: d)
        if to != layout.offset(of: p.photo, cell: cell) { layout.setOffset(to, of: p.photo, cell: cell) }
    }
    func offset(_ cell: Int) -> CGPoint { placed[cell].map { layout.offset(of: $0.photo, cell: cell) } ?? .zero }
    /// Back to the middle.
    func centre(_ cell: Int) { if slides(cell), let p = placed[cell] { layout.setOffset(.zero, of: p.photo, cell: cell) } }

    // MARK: Cells

    /// `r` (inches) moved onto the page and, with Snap, to the nearest lines.
    private func snapped(_ r: CGRect, _ i: Int, edges: (left: Bool, right: Bool, top: Bool, bottom: Bool)) -> CGRect {
        let page = layout.cells[i].page
        var xs: [Double] = [], ys: [Double] = []
        if snap == .cells {
            let others = layout.cells.enumerated().filter { $0.offset != i && $0.element.page == page }.map(\.element.rect)
            xs = others.flatMap { [$0.minX, $0.maxX] } + [0, layout.paperWidth]
            ys = others.flatMap { [$0.minY, $0.maxY] } + [0, layout.paperHeight]
        }
        func near(_ v: Double, _ lines: [Double]) -> Double {
            if snap == .grid { return (v * 8).rounded() / 8 }                       // the page grid's eighths of an inch
            return lines.min { abs($0 - v) < abs($1 - v) }.flatMap { abs($0 - v) < 0.12 ? $0 : nil } ?? v
        }
        var x0 = r.minX, x1 = r.maxX, y0 = r.minY, y1 = r.maxY
        if edges.left, edges.right {
            // moved: whichever side is nearer to a line takes it there
            let a = near(x0, xs) - x0, b = snap == .grid ? a : near(x1, xs) - x1, d = a != 0 && (b == 0 || abs(a) <= abs(b)) ? a : b
            x0 += d; x1 += d
        } else { if edges.left { x0 = near(x0, xs) }; if edges.right { x1 = near(x1, xs) } }
        if edges.top, edges.bottom {
            let a = near(y0, ys) - y0, b = snap == .grid ? a : near(y1, ys) - y1, d = a != 0 && (b == 0 || abs(a) <= abs(b)) ? a : b
            y0 += d; y1 += d
        } else { if edges.top { y0 = near(y0, ys) }; if edges.bottom { y1 = near(y1, ys) } }
        return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }

    /// A cell moved by `d` inches from where it was when the drag began.
    func move(_ i: Int, from start: CGRect, by d: CGSize) {
        guard layout.cells.indices.contains(i) else { return }
        let r = snapped(start.offsetBy(dx: d.width, dy: d.height), i, edges: (true, true, true, true))
        layout.cells[i].x = min(max(r.minX, 0), layout.paperWidth - start.width)
        layout.cells[i].y = min(max(r.minY, 0), layout.paperHeight - start.height)
    }

    /// A corner (or side) of a cell dragged by `d` inches. x, y: −1 left or top, 1 right or bottom, 0 neither.
    func size(_ i: Int, from start: CGRect, x: Int, y: Int, by d: CGSize) {
        guard layout.cells.indices.contains(i) else { return }
        let least = PrintLayout.smallest
        var x0 = start.minX, x1 = start.maxX, y0 = start.minY, y1 = start.maxY
        if x < 0 { x0 = x0 + d.width }; if x > 0 { x1 = x1 + d.width }
        if y < 0 { y0 = y0 + d.height }; if y > 0 { y1 = y1 + d.height }
        let r = snapped(CGRect(x: min(x0, x1), y: min(y0, y1), width: abs(x1 - x0), height: abs(y1 - y0)), i, edges: (x < 0, x > 0, y < 0, y > 0))
        x0 = x < 0 ? min(max(r.minX, 0), start.maxX - least) : start.minX
        x1 = x > 0 ? max(min(r.maxX, layout.paperWidth), start.minX + least) : start.maxX
        y0 = y < 0 ? min(max(r.minY, 0), start.maxY - least) : start.minY
        y1 = y > 0 ? max(min(r.maxY, layout.paperHeight), start.minY + least) : start.maxY
        var w = x1 - x0, h = y1 - y0
        if lockAspect {
            // the shape it had, as large as the drag and the page let it be
            let f = start.width / start.height
            if x == 0 { w = h * f } else if y == 0 { h = w / f } else if w / h > f { w = h * f } else { h = w / f }
            let k = min(1, (x < 0 ? start.maxX : layout.paperWidth - start.minX) / w, (y < 0 ? start.maxY : layout.paperHeight - start.minY) / h)
            w *= k; h *= k
            if w < least || h < least { return }
            x0 = x < 0 ? start.maxX - w : start.minX; y0 = y < 0 ? start.maxY - h : start.minY
        }
        var c = layout.cells[i]
        c.x = x0; c.y = y0; c.width = w; c.height = h
        layout.cells[i] = c
    }

    /// Add to Package. The new cell is selected, its page shown.
    func add(_ w: Double, _ h: Double, _ m: LibraryModel) {
        var l = layout
        guard l.add(w, h) else { m.catalog.showToast("\(unit.text(w)) × \(unit.text(h)) \(unit.short) is larger than the page"); return }
        layout = l
        select(layout.cells.count - 1)
    }

    /// Selects a cell and shows its page, for the photo that's showing.
    private func select(_ i: Int) {
        let n = layout.packagePages
        page = page / n * n + layout.cells[i].page - 1
        cell = i
    }

    func removeCell() {
        guard let i = cell, layout.cells.indices.contains(i) else { return }
        cell = nil
        layout.cells.remove(at: i)
        page = 0
    }

    /// Turns a cell on its middle, if the page has room.
    func rotateCell() {
        guard let i = cell, layout.cells.indices.contains(i) else { return }
        var c = layout.cells[i]
        guard c.height <= layout.paperWidth, c.width <= layout.paperHeight else { return }
        let mid = CGPoint(x: c.rect.midX, y: c.rect.midY)
        (c.width, c.height) = (c.height, c.width)
        c.x = min(max(mid.x - c.width / 2, 0), layout.paperWidth - c.width)
        c.y = min(max(mid.y - c.height / 2, 0), layout.paperHeight - c.height)
        layout.cells[i] = c
    }

    func duplicateCell() {
        guard let i = cell, layout.cells.indices.contains(i) else { return }
        var c = layout.cells[i]
        c.x = min(c.x + 0.25, layout.paperWidth - c.width); c.y = min(c.y + 0.25, layout.paperHeight - c.height)
        layout.cells.append(c)
        cell = layout.cells.count - 1
    }

    /// Later cells lie over earlier ones.
    func order(front: Bool) {
        guard let i = cell, layout.cells.indices.contains(i) else { return }
        var all = layout.cells
        let c = all.remove(at: i)
        all.insert(c, at: front ? all.count : 0)
        layout.cells = all
        cell = front ? all.count - 1 : 0
    }

    /// A photo dropped on the page (inches from its top left): into the cell there, else into a new one in its shape.
    func drop(_ id: URL, at p: CGPoint, aspect: Double, _ m: LibraryModel) {
        guard layout.style == .custom else { return }
        let on = page % layout.packagePages + 1
        if let i = layout.cells.lastIndex(where: { $0.page == on && $0.rect.contains(p) }) {
            layout.cells[i].photo = id.path
            cell = i
            return
        }
        let k = min(1, layout.paperWidth / 4, layout.paperHeight / 4 * aspect), w = 4 * k, h = w / aspect
        layout.cells.append(.init(min(max(p.x - w / 2, 0), layout.paperWidth - w), min(max(p.y - h / 2, 0), layout.paperHeight - h), w, h, page: on, photo: id.path))
        cell = layout.cells.count - 1
    }

    // MARK: Templates

    private var store: ModuleTemplateStore<PrintLayout> { .init() }
    func reloadTemplates() { templates = store.list() }

    func apply(_ t: ModuleTemplate<PrintLayout>) { cell = nil; page = 0; steps.close(); layout = t.settings; template = t.name; steps.close() }

    func saveTemplate(_ name: String, _ m: LibraryModel) {
        do { template = try store.save(name, layout.forTemplate).name; reloadTemplates() } catch { m.alert = error.localizedDescription }
    }
    func deleteTemplate(_ t: ModuleTemplate<PrintLayout>, _ m: LibraryModel) {
        do { try store.delete(t.name); reloadTemplates() } catch { m.alert = error.localizedDescription }
    }
    func askTemplateName(_ m: LibraryModel) { if let n = ModulePanels.askTemplateName() { saveTemplate(n, m) } }

    func chooseWatermark(_ m: LibraryModel) {
        guard !LRSystem.harness else { return }
        let p = NSOpenPanel()
        p.allowedContentTypes = [.image]; p.message = "Choose a watermark image"
        guard p.runModal() == .OK, let u = p.url else { return }
        do {
            var w = layout.watermark ?? WatermarkStyle(imagePath: "")
            w.imagePath = try WatermarkStore.install(from: u).path
            layout.watermark = w
        } catch { m.alert = error.localizedDescription }
    }

    func chooseProfile(_ m: LibraryModel) {
        guard !LRSystem.harness else { return }
        let p = NSOpenPanel()
        p.allowedContentTypes = ["icc", "icm"].compactMap { UTType(filenameExtension: $0) }
        p.message = "Choose the paper's colour profile"
        guard p.runModal() == .OK, let u = p.url else { return }
        guard let i = SoftProof.profileInfo(u.path), i.colorSpace.trimmingCharacters(in: .whitespaces) == "RGB", SoftProof.canLoad(u.path) else {
            m.alert = "“\(u.lastPathComponent)” isn't an RGB printer profile."; return
        }
        if !profiles.contains(where: { $0.path == u.path }) { profiles.append(i) }
        layout.profile = u.path
    }

    // MARK: Printing

    /// The harness's next file.
    func forget() { exported = nil; prepared = nil }

    private func info() -> NSPrintInfo {
        let i = NSPrintInfo.shared.copy() as! NSPrintInfo
        i.orientation = layout.paperWidth > layout.paperHeight ? .landscape : .portrait
        i.paperSize = NSSize(width: layout.paperWidth * 72, height: layout.paperHeight * 72)
        (i.leftMargin, i.rightMargin, i.topMargin, i.bottomMargin) = (0, 0, 0, 0)
        i.isHorizontallyCentered = false; i.isVerticallyCentered = false
        return i
    }

    /// What the printer can't reach at the page's sides, points; nil when it says nothing sensible.
    var unprintable: (left: Double, right: Double, top: Double, bottom: Double)? {
        let i = info(), b = i.imageablePageBounds, z = i.paperSize
        guard b.width > z.width / 2, b.height > z.height / 2, b.minX >= 0, b.minY >= 0, b.maxX <= z.width + 1, b.maxY <= z.height + 1 else { return nil }
        return (Double(b.minX), Double(max(0, z.width - b.maxX)), Double(max(0, z.height - b.maxY)), Double(b.minY))
    }

    /// Page Setup…: the paper and which way it lies.
    func pageSetup() {
        guard !LRSystem.harness else { return }
        let i = info()
        guard NSPageLayout().runModal(with: i) == NSApplication.ModalResponse.OK.rawValue else { return }
        NSPrintInfo.shared.printer = i.printer
        setPaper(i.paperSize.width / 72, i.paperSize.height / 72)
    }

    func setPaper(_ w: Double, _ h: Double) {
        var l = layout
        l.setPaper(w, h)
        layout = l
        page = 0; cell = nil
    }

    /// ⌘P, Printer…: the print dialog. ⌥⌘P, Print: one copy on the last printer used. A JPEG job asks where to put the file.
    func print(_ m: LibraryModel, dialog: Bool = true) {
        if job == .jpeg { exportJPEG(m); return }
        make(m, "Preparing to print") { r, flag, progress in
            let u = try PrintExport.scratchPDF(r, cancelled: flag, progress: progress)
            return (u, r.pages, r.failed)
        } done: { made in
            defer { try? FileManager.default.removeItem(at: made.0) }
            guard let sheets = PrintSheets(made.0) else { m.alert = "The pages couldn't be read back for printing."; return }
            if !made.2.isEmpty { m.alert = "Left out: " + Self.names(made.2) }
            let i = self.info()
            self.prepared = (sheets.pdf.numberOfPages, i.paperSize, dialog)
            // (into a folder that isn't there, AppKit would put up an alert and wait)
            let file = LRSystem.harness ? self.harnessPrintsTo.flatMap { FileManager.default.isWritableFile(atPath: $0.deletingLastPathComponent().path) ? $0 : nil } : nil
            guard !LRSystem.harness || file != nil else { return }
            i.horizontalPagination = .clip; i.verticalPagination = .clip
            if let file { i.jobDisposition = .save; i.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = file }
            let op = NSPrintOperation(view: sheets, printInfo: i)
            op.jobTitle = m.title
            op.showsPrintPanel = dialog && file == nil
            op.showsProgressPanel = file == nil
            op.printPanel.options.insert([.showsCopies, .showsPageRange, .showsPreview])         // the paper is Page Setup's
            op.run()
        }
    }

    /// Print to File…
    func exportJPEG(_ m: LibraryModel) {
        guard !LRSystem.harness else { return }
        let p = NSSavePanel(), n = pages(m)
        p.nameFieldStringValue = m.title + " Print" + (n == 1 ? ".jpg" : "")
        if n == 1 { p.allowedContentTypes = [.jpeg] } else { p.message = "The \(n) pages go into a new folder with this name, as numbered JPEGs." }
        p.prompt = "Print"
        guard p.runModal() == .OK, let u = p.url else { return }
        exportJPEG(to: u, m)
    }

    func exportJPEG(to url: URL, _ m: LibraryModel) {
        let q = jpegQuality
        var l = layout
        l.resolutionOn = true                                       // a picture's pixels have to come from somewhere
        make(m, "Printing to JPEG", l) { r, flag, progress in try PrintExport.jpeg(r, quality: q, to: url, cancelled: flag, progress: progress) } done: { made in
            self.exported = made
            if made.failed.isEmpty { m.catalog.showToast("Printed \(made.pages) page\(made.pages == 1 ? "" : "s") to \(made.url.lastPathComponent)") } else {
                m.alert = "Printed \(made.pages) pages to \(made.url.lastPathComponent). Left out: " + Self.names(made.failed)
            }
        }
    }

    private static func names(_ f: [SlideshowExport.Failed]) -> String { f.map { "\($0.photo.lastPathComponent) (\($0.why))" }.joined(separator: ", ") }

    private func make<T: Sendable>(_ m: LibraryModel, _ title: String, _ layout: PrintLayout? = nil, _ work: @escaping @Sendable (PrintRenderer, () -> Bool, (Int, Int) -> Void) throws -> T, done: @escaping @MainActor (T) -> Void) {
        let list = photos(items(m), m), l = layout ?? self.layout, own = pinned(m)
        guard !list.isEmpty || !own.isEmpty else { m.catalog.showToast(use == .selected ? "No photo is selected to print" : "There are no photos to print"); return }
        guard l.style == .grid || !l.cells.isEmpty else { m.catalog.showToast("The package has no cells yet: add some under Cells"); return }
        let a = ActivityCenter.shared.start(title), flag = a.flag
        Task.detached(priority: .userInitiated) {
            let progress: @Sendable (Int, Int) -> Void = { n, of in Task { @MainActor in a.fraction = Double(n) / Double(of); a.detail = "Page \(n) of \(of)" } }
            let r = Result { try work(PrintRenderer(l, list) { own[$0] }, { flag.isSet }, progress) }
            await MainActor.run {
                ActivityCenter.shared.end(a)
                switch r {
                case .success(let v): done(v)
                case .failure(is CancellationError): break
                case .failure(let e): m.alert = "The pages couldn't be printed. \(e.localizedDescription)"
                }
            }
        }
    }
}

/// The pages of a PDF for the printer, each at its paper's own corner. (AppKit, and PDFKit with it,
/// moves a page over by the edge the printer can't reach, even with no margins.)
final class PrintSheets: NSView {
    let pdf: CGPDFDocument
    private let page: CGSize

    init?(_ url: URL) {
        guard let d = CGPDFDocument(url as CFURL), let first = d.page(at: 1) else { return nil }
        pdf = d; page = first.getBoxRect(.mediaBox).size
        super.init(frame: CGRect(x: 0, y: 0, width: page.width, height: page.height * CGFloat(d.numberOfPages)))
    }
    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override func knowsPageRange(_ range: NSRangePointer) -> Bool { range.pointee = NSRange(location: 1, length: pdf.numberOfPages); return true }
    override func rectForPage(_ n: Int) -> NSRect { CGRect(x: 0, y: page.height * CGFloat(n - 1), width: page.width, height: page.height) }
    override func locationOfPrintRect(_ rect: NSRect) -> NSPoint { .zero }

    override func draw(_ dirty: NSRect) {
        guard let c = NSGraphicsContext.current?.cgContext else { return }
        for n in 1...pdf.numberOfPages where rectForPage(n).intersects(dirty.insetBy(dx: 1, dy: 1)) {
            guard let p = pdf.page(at: n) else { continue }
            c.saveGState()
            c.translateBy(x: 0, y: rectForPage(n).maxY); c.scaleBy(x: 1, y: -1)
            c.drawPDFPage(p)
            c.restoreGState()
        }
    }
}
