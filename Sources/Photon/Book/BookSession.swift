import AppKit
import PhotonCore
import SwiftUI

/// Lightroom's Book module: the book that's open, what's selected in it, and its exports. The book
/// saves itself as it changes, in the saved book it came from or as the unsaved one.
@MainActor @Observable final class BookSession {
    static let shared = BookSession()

    enum Looks: String, CaseIterable {
        case multi, spread, single
        var label: String { self == .multi ? "Multi-Page" : self == .spread ? "Spread" : "Single Page" }
        var symbol: String { self == .multi ? "square.grid.2x2" : self == .spread ? "book" : "doc" }
    }

    private(set) var book = Book()
    /// The saved book that's open; nil: the unsaved one.
    private(set) var name: String?
    private(set) var saved: [ModuleTemplate<Book>] = []
    var looks: Looks { didSet { UserDefaults.standard.set(looks.rawValue, forKey: "book.view") } }
    var use: ModuleUse { didSet { UserDefaults.standard.set(use.rawValue, forKey: "book.use") } }
    var auto: Book.Auto { didSet { UserDefaults.standard.set(auto.rawValue, forKey: "book.auto") } }
    /// How wide a page is in Multi-Page, points.
    var thumb: Double { didSet { UserDefaults.standard.set(thumb, forKey: "book.thumb") } }
    var guides = true
    /// The page selected.
    var page = 0
    /// The cell selected on it.
    var cell: Int?
    private(set) var problem: String?
    /// The last export, for the harness.
    private(set) var exported: PrintExport.Made?
    /// Where the pages on the screen are in the window, for a photo carried from one to another.
    @ObservationIgnored var frames: [Int: (view: UUID, at: CGRect)] = [:]
    @ObservationIgnored let cache = BookRenderer.Cache()
    @ObservationIgnored private var undos: [Book] = []
    @ObservationIgnored private var redos: [Book] = []
    @ObservationIgnored private var last: (what: String, at: Date)?
    @ObservationIgnored private var writing: Task<Void, Never>?

    private init() {
        let d = UserDefaults.standard
        looks = d.string(forKey: "book.view").flatMap(Looks.init) ?? .multi
        use = d.string(forKey: "book.use").flatMap(ModuleUse.init) ?? .all
        auto = d.string(forKey: "book.auto").flatMap(Book.Auto.init) ?? .onePerPage
        thumb = d.object(forKey: "book.thumb") as? Double ?? 200
        saved = store.list()
        if let n = d.string(forKey: "book.name"), let t = saved.first(where: { $0.name == n }) { book = t.settings; name = n } else {
            book = (try? Data(contentsOf: Self.unsaved)).flatMap(Book.read) ?? Book()
        }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in MainActor.assumeIsolated { BookSession.shared.flush() } }
    }

    // MARK: Changes

    /// Changes the book. Changes with the same `what` in quick succession (a slider, typing) undo together.
    func change(_ what: String, _ f: (inout Book) -> Void) {
        var b = book
        f(&b)
        guard b != book else { return }
        if let p = b.problem { problem = p; return }
        problem = nil
        if last?.what != what || Date().timeIntervalSince(last!.at) > 1 { undos.append(book); if undos.count > 100 { undos.removeFirst() } }
        last = (what, Date())
        redos = []
        set(b)
    }
    private func set(_ b: Book) {
        book = b
        page = min(max(page, 0), max(b.pages.count - 1, 0))
        if let c = cell, b[.init(page, c)] == nil { cell = nil }
        writing?.cancel()
        writing = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            if !Task.isCancelled { self?.flush() }
        }
    }
    func undo() { if let b = undos.popLast() { redos.append(book); last = nil; set(b) } }
    func redo() { if let b = redos.popLast() { undos.append(book); last = nil; set(b) } }

    /// A setting for a panel's control.
    func bind<T: Equatable>(_ k: WritableKeyPath<Book, T>) -> Binding<T> { Binding { self.book[keyPath: k] } set: { v in self.change("\(k)") { $0[keyPath: k] = v } } }
    func bind<T: Equatable>(page k: WritableKeyPath<Book.Page, T>, _ none: T) -> Binding<T> {
        Binding { self.current?[keyPath: k] ?? none } set: { v in let p = self.page; self.change("\(k) \(p)") { if $0.pages.indices.contains(p) { $0.pages[p][keyPath: k] = v } } }
    }
    func bind<T: Equatable>(cell k: WritableKeyPath<Book.Cell, T>, _ none: T) -> Binding<T> {
        Binding { self.selected.flatMap { self.book[$0]?[keyPath: k] } ?? none } set: { v in if let s = self.selected { self.change("\(k) \(s)") { $0[s]?[keyPath: k] = v } } }
    }

    var current: Book.Page? { book.pages.indices.contains(page) ? book.pages[page] : nil }
    var selected: Book.Place? { cell.map { .init(page, $0) }.flatMap { book[$0] == nil ? nil : $0 } }

    // MARK: Saved books

    private var store: ModuleTemplateStore<Book> { .init() }
    private static var unsaved: URL { DocumentPackage.supportDirectory.appendingPathComponent("Unsaved Book.json") }

    func flush() {
        writing?.cancel()
        writing = nil
        do {
            if let name { try store.save(name, book); saved = store.list() } else {
                try FileHygiene.makeDirectory(DocumentPackage.supportDirectory)
                try FileHygiene.write(JSONEncoder().encode(book), to: Self.unsaved)
            }
        } catch { problem = "The book couldn't be saved. \(error.localizedDescription)" }
    }
    private func start(_ b: Book, _ n: String?) {
        flush()
        undos = []; redos = []; last = nil; cell = nil; page = 0; problem = nil
        name = n; book = b
        UserDefaults.standard.set(n, forKey: "book.name")
    }
    func open(_ t: ModuleTemplate<Book>) { if t.name != name { start(t.settings, t.name) } }
    /// The unsaved book again.
    func openUnsaved() { if name != nil { start((try? Data(contentsOf: Self.unsaved)).flatMap(Book.read) ?? Book(), nil) } }

    /// Create Saved Book: what's on the page under a name, open from now on.
    func save(as n: String, _ m: LibraryModel) {
        if store.named(n) != nil { m.alert = "There's a book “\(n)” already. Give this one another name."; return }
        do {
            let t = try store.save(n, book)
            flush()
            name = t.name
            UserDefaults.standard.set(t.name, forKey: "book.name")
            saved = store.list()
        } catch { m.alert = error.localizedDescription }
    }
    func delete(_ t: ModuleTemplate<Book>, _ m: LibraryModel) {
        do {
            if t.name == name { openUnsaved() }
            try store.delete(t.name)
            saved = store.list()
        } catch { m.alert = error.localizedDescription }
    }
    func askName(_ m: LibraryModel) {
        guard !LRSystem.harness else { return }
        let a = NSAlert(), f = NSTextField(string: m.title)
        a.messageText = "Create Saved Book"
        a.informativeText = "Name:"
        a.addButton(withTitle: "Create"); a.addButton(withTitle: "Cancel")
        f.frame = CGRect(x: 0, y: 0, width: 240, height: 24)
        a.accessoryView = f
        a.window.initialFirstResponder = f
        if a.runModal() == .alertFirstButtonReturn { save(as: f.stringValue, m) }
    }

    // MARK: Photos

    /// The book's photo at a path, with the settings it has now.
    func photo(_ path: String, _ m: LibraryModel) -> SlidePhoto? {
        let u = URL(fileURLWithPath: path), c = VirtualCopy.parse(u)
        guard FileManager.default.fileExists(atPath: (c?.master ?? u).path) else { return nil }
        return SlidePhoto(m.items.first { $0.id.path == path } ?? c.map { PhotoItem(master: $0.master, copyIndex: $0.index) } ?? PhotoItem(master: u), u == m.currentID ? m.edit : m.settings(for: u))
    }
    func photos(_ paths: [String], _ m: LibraryModel) -> [String: SlidePhoto] {
        Dictionary(uniqueKeysWithValues: Set(paths).compactMap { p in photo(p, m).map { (p, $0) } })
    }

    func autoLayout(_ m: LibraryModel) async {
        let items = m.items(use), list = items.map(\.id.path), title = book.isCover(0) ? book.pages[0].text : "", kind = auto
        guard !list.isEmpty else { m.catalog.showToast("There are no photos to lay out"); return }
        var tall = Set<String>()
        if kind == .twoPerPage {
            let all = items.map { SlidePhoto($0, $0.id == m.currentID ? m.edit : m.settings(for: $0.id)) }
            tall = await Task.detached(priority: .userInitiated) { Set(all.filter { p in autoreleasepool { p.aspect ?? 1 } < 1 }.map(\.item.id.path)) }.value
        }
        change("Auto Layout") { $0.autoLayout(list, kind, title: title) { tall.contains($0) } }
        page = 0; cell = nil
        if list.count + 2 > Book.mostPages, book.pages.count == Book.mostPages { m.catalog.showToast("A book has \(Book.mostPages) pages at most, so some photos aren't in it") }
    }
    func clear() { change("Clear Layout") { $0.pages = [] }; page = 0; cell = nil }

    // MARK: Pages

    func addPage(_ l: Book.Layout? = nil) {
        // like the one it follows, as Lightroom does
        let like = l ?? current.map(\.layout).flatMap { $0 == .title ? nil : $0 } ?? .one
        var at = 0
        change("Add Page \(book.pages.count)") { b in at = b.insert(.init(like), after: b.pages.isEmpty ? nil : self.page) }
        page = at; cell = nil
    }
    func removePage() { let p = page; if book.pages.indices.contains(p) { cell = nil; change("Remove Page \(book.pages.count)") { $0.pages.remove(at: p) } } }
    func movePage(_ d: Int) { let p = page; if book.canMove(p, by: d) { change("Move Page \(p) \(d)") { $0.move(p, by: d) }; page = p + d } }
    func setLayout(_ l: Book.Layout) { let p = page; if current != nil { change("Layout \(l)") { $0.pages[p].setLayout(l) } } }
    func turn(to p: Int) { page = min(max(p, 0), max(book.pages.count - 1, 0)); cell = nil }
    /// The pages before and after: in Spread, by spreads.
    func turn(by d: Int) {
        guard looks == .spread, let i = book.spreads.firstIndex(where: { $0.left == page || $0.right == page }) else { turn(to: page + d); return }
        let s = book.spreads[min(max(i + d, 0), book.spreads.count - 1)]
        if let p = s.left ?? s.right { turn(to: p) }
    }

    /// A photo dropped on a cell, or on a page beside its cells: its first empty one.
    func drop(_ u: URL, page p: Int, cell c: Int?) -> Bool {
        guard book.pages.indices.contains(p), let c = c ?? book.pages[p].cells.firstIndex(where: { $0.photo == nil }) else { return false }
        change("Drop \(u.path) \(p) \(c)") { $0.pages[p].cells[c] = .init(u.path) }
        page = p; cell = c
        return true
    }
    /// Delete: takes the photo out of its cell. The photo itself stays where it is.
    func removePhoto() { if let s = selected { change("Remove Photo") { $0[s] = .init() } } }

    /// The photo in a cell dragged by `d` points of the page from where it was.
    func pan(_ p: Book.Place, from start: Book.Cell, by d: CGSize, _ m: LibraryModel) {
        guard let c = book[p], let path = c.photo, let ph = photo(path, m), let r = try? BookRenderer(book, preview: 72, cache: cache, find: { _ in ph }),
              let lie = r.lie(ph, in: book.pages[p.page].layout.boxes(book.pageSize).photos[p.cell], c) else { return }
        let hidden = CGSize(width: lie.whole.width - lie.shown.width, height: lie.whole.height - lie.shown.height)
        func side(_ v: Double, _ d: Double, _ h: Double) -> Double { h > 0.5 ? min(max(v - d * 2 / h, -1), 1) : v }
        change("Pan \(p)") { $0[p]?.x = side(start.x, d.width, hidden.width); $0[p]?.y = side(start.y, d.height, hidden.height) }
    }

    // MARK: Files

    func export(pdf: Bool, _ m: LibraryModel) {
        guard !book.pages.isEmpty else { m.catalog.showToast("The book has no pages yet: use Auto Layout or Add Page"); return }
        guard !LRSystem.harness else { return }
        let p = NSSavePanel()
        p.nameFieldStringValue = (name ?? m.title + " Book") + (pdf ? ".pdf" : "")
        if pdf { p.allowedContentTypes = [.pdf] } else { p.message = "The pages go into a new folder with this name, as numbered JPEGs." }
        p.prompt = "Export"
        if p.runModal() == .OK, let u = p.url { export(pdf: pdf, to: u, m) }
    }
    func export(pdf: Bool, to url: URL, _ m: LibraryModel) {
        let b = book, have = photos(b.photos, m), a = ActivityCenter.shared.start("Exporting book, \(b.pages.count) page\(b.pages.count == 1 ? "" : "s")"), flag = a.flag
        Task.detached(priority: .userInitiated) {
            let progress: @Sendable (Int, Int) -> Void = { n, of in Task { @MainActor in a.fraction = Double(n) / Double(of); a.detail = "\(n) of \(of)" } }
            let r = Result { let r = try BookRenderer(b) { have[$0] }; return pdf ? try r.pdf(to: url, cancelled: { flag.isSet }, progress: progress) : try r.jpegs(to: url, cancelled: { flag.isSet }, progress: progress) }
            await MainActor.run {
                ActivityCenter.shared.end(a)
                switch r {
                case .success(let made):
                    self.exported = made
                    if made.failed.isEmpty { m.catalog.showToast("Exported \(made.pages) page\(made.pages == 1 ? "" : "s") to \(made.url.lastPathComponent)") } else {
                        m.alert = "Exported \(made.url.lastPathComponent). Its cells for these are empty: " + made.failed.map { "\($0.photo.lastPathComponent) (\($0.why))" }.joined(separator: ", ")
                    }
                case .failure(is CancellationError): break
                case .failure(let e): m.alert = "The book couldn't be exported. \(e.localizedDescription)"
                }
            }
        }
    }
}
