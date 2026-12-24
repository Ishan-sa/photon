import AppKit
import PhotonCore
import SwiftUI
import WebKit

/// Lightroom's Web module: its settings, the gallery as it will be, and its export. The preview is
/// the page that's exported, with its pictures developed as the page asks for them.
@MainActor @Observable final class WebSession: ModuleUndoing {
    static let shared = WebSession()

    var gallery: WebGallery {
        didSet {
            guard gallery != oldValue else { return }
            steps.note((oldValue, template))
            if let d = try? JSONEncoder().encode(gallery) { UserDefaults.standard.set(d, forKey: "web.gallery") }
        }
    }
    var use: ModuleUse { didSet { UserDefaults.standard.set(use.rawValue, forKey: "web.use") } }
    /// The template last clicked; its row is marked while the settings are still its.
    var template = "Grid Gallery"
    private(set) var templates: [ModuleTemplate<WebGallery>] = []
    /// Counts up when the page is to be made again: ⌘R, or its settings or photos changed.
    var reloads = 0
    private(set) var problem: String?
    /// The last export, for the harness.
    private(set) var exported: WebGalleryMaker.Made?
    @ObservationIgnored let preview = WebPreview()

    @ObservationIgnored private let steps = ModuleUndo<(gallery: WebGallery, template: String)>()
    let undoName = "Web Settings"
    var undoStamp: Int? { steps.undoStamp }
    var redoStamp: Int? { steps.redoStamp }
    func undo() { steps.step(from: (gallery, template)) { gallery = $0.gallery; template = $0.template } }
    func redo() { steps.step(from: (gallery, template), forward: true) { gallery = $0.gallery; template = $0.template } }

    init() {
        gallery = UserDefaults.standard.data(forKey: "web.gallery").flatMap(WebGallery.read) ?? WebGallery.builtIns[1].settings
        use = UserDefaults.standard.string(forKey: "web.use").flatMap(ModuleUse.init) ?? .all
        reloadTemplates()
    }

    func photos(_ m: LibraryModel) -> [SlidePhoto] {
        m.items(use).map { SlidePhoto($0, $0.id == m.currentID ? m.edit : m.settings(for: $0.id)) }
    }

    /// Makes the page and shows it.
    func show(_ list: [SlidePhoto]) async {
        let g = gallery, sizes = preview.sizes
        let r = await Task.detached(priority: .userInitiated) { () -> Result<(WebGalleryMaker, [WebPhoto], [String: SlidePhoto], [WebPreview.SizeKey: CGSize]), Error> in
            Result {
                let maker = try WebGalleryMaker(g), names = WebGalleryMaker.names(list)
                var out: [WebPhoto] = [], by: [String: SlidePhoto] = [:], known: [WebPreview.SizeKey: CGSize] = [:]
                for (i, p) in list.enumerated() {
                    if Task.isCancelled { throw CancellationError() }
                    let k = WebPreview.SizeKey(p)
                    guard let z = sizes[k] ?? autoreleasepool(invoking: { p.finishedSize }) else { continue }          // can't be read: left out, as the export does
                    known[k] = z
                    by[names[i]] = p
                    out.append(maker.entry(p, size: z, file: names[i], number: i + 1, of: list.count))
                }
                return (maker, out, by, known)
            }
        }.value
        guard !Task.isCancelled else { return }
        switch r {
        case .success(let (maker, photos, by, known)):
            problem = nil
            preview.sizes = known
            preview.show(WebGalleryPage.html(g, photos), maker, by)
        case .failure(is CancellationError): break
        case .failure(let e): problem = e.localizedDescription
        }
    }

    // MARK: Templates

    private var store: WebTemplateStore { WebTemplateStore() }
    func reloadTemplates() { templates = store.list() }

    /// Takes a template's look; what the site says stays, as Lightroom keeps it.
    func apply(_ t: ModuleTemplate<WebGallery>) {
        steps.close()
        gallery = Self.keeping(gallery, t.settings)
        template = t.name
        steps.close()
    }
    static func keeping(_ g: WebGallery, _ look: WebGallery) -> WebGallery {
        var s = look
        s.siteTitle = g.siteTitle; s.collectionTitle = g.collectionTitle; s.collectionDescription = g.collectionDescription; s.contactInfo = g.contactInfo; s.link = g.link
        return s
    }

    func saveTemplate(_ name: String, _ m: LibraryModel) {
        do { template = try store.save(name, gallery).name; reloadTemplates() } catch { m.alert = error.localizedDescription }
    }
    func deleteTemplate(_ t: ModuleTemplate<WebGallery>, _ m: LibraryModel) {
        do { try store.delete(t.name); reloadTemplates() } catch { m.alert = error.localizedDescription }
    }
    func askTemplateName(_ m: LibraryModel) {
        if let n = ModulePanels.askTemplateName() { saveTemplate(n, m) }
    }

    func chooseWatermark(_ m: LibraryModel) {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.image]
        p.message = "Choose a watermark image"
        guard p.runModal() == .OK, let u = p.url else { return }
        do {
            var w = gallery.watermark ?? WatermarkStyle(imagePath: "")
            w.imagePath = try WatermarkStore.install(from: u).path
            gallery.watermark = w
        } catch { m.alert = error.localizedDescription }
    }

    // MARK: Files

    /// Export…, ⌘J.
    func export(_ m: LibraryModel) {
        let list = photos(m)
        guard !list.isEmpty else { m.catalog.showToast("There are no photos to show"); return }
        guard !LRSystem.harness else { return }
        let p = NSSavePanel()
        p.nameFieldStringValue = m.title + " Web"
        p.message = "The gallery goes into a new folder with this name. Open index.html in it, or put the whole folder on your website."
        p.prompt = "Export"
        guard p.runModal() == .OK, let u = p.url else { return }
        export(list, to: u, m)
    }

    /// Preview in Browser…, ⌥⌘P: the gallery in a temporary folder.
    func openInBrowser(_ m: LibraryModel) {
        let list = photos(m)
        guard !list.isEmpty else { m.catalog.showToast("There are no photos to show"); return }
        guard !LRSystem.harness else { return }
        export(list, to: FileManager.default.temporaryDirectory.appendingPathComponent("Photon Web/" + UUID().uuidString, isDirectory: true), m, browser: true)
    }

    func export(_ list: [SlidePhoto], to url: URL, _ m: LibraryModel, browser: Bool = false) {
        let g = gallery, a = ActivityCenter.shared.start("\(browser ? "Making the" : "Exporting") web gallery, \(list.count) photo\(list.count == 1 ? "" : "s")"), flag = a.flag
        Task.detached(priority: .userInitiated) {
            let r = Result {
                try WebGalleryMaker(g).export(list, to: url, cancelled: { flag.isSet }) { n, of in Task { @MainActor in a.fraction = Double(n) / Double(of); a.detail = "\(n) of \(of)" } }
            }
            await MainActor.run {
                ActivityCenter.shared.end(a)
                switch r {
                case .success(let made):
                    self.exported = made
                    let left = made.failed.map { "\($0.photo.lastPathComponent) (\($0.why))" }.joined(separator: ", ")
                    if browser { NSWorkspace.shared.open(made.url.appendingPathComponent("index.html")) }
                    if !left.isEmpty { m.alert = "The gallery has \(made.photos) photo\(made.photos == 1 ? "" : "s"). Left out: \(left)" } else if !browser {
                        m.catalog.showToast("Exported \(made.photos) photo\(made.photos == 1 ? "" : "s") to \(made.url.lastPathComponent)")
                    }
                case .failure(is CancellationError): break
                case .failure(let e): m.alert = "The web gallery couldn't be exported. \(e.localizedDescription)"
                }
            }
        }
    }
}

/// The page in a web view, its files from memory: nothing is written, and nothing is fetched.
@MainActor final class WebPreview: NSObject, WKURLSchemeHandler, WKNavigationDelegate {
    struct SizeKey: Hashable {
        let id: URL, edit: Int
        nonisolated init(_ p: SlidePhoto) {
            id = p.item.id
            let e = JSONEncoder()
            e.outputFormatting = .sortedKeys
            edit = ((try? e.encode(p.settings)) ?? Data()).hashValue
        }
    }
    static let scheme = "photon-web"

    var sizes: [SizeKey: CGSize] = [:]
    private(set) var pages = 0
    private(set) var loaded = 0
    private var html = "", maker: WebGalleryMaker?, photos: [String: SlidePhoto] = [:]
    private var going = Set<ObjectIdentifier>()
    private let done = NSCache<NSString, NSData>()
    private let line: OperationQueue = { let q = OperationQueue(); q.maxConcurrentOperationCount = 2; q.qualityOfService = .userInitiated; return q }()
    private var scrolled = 0.0

    private(set) lazy var view: WKWebView = {
        let c = WKWebViewConfiguration()
        c.websiteDataStore = .nonPersistent()
        c.setURLSchemeHandler(self, forURLScheme: Self.scheme)
        c.preferences.javaScriptCanOpenWindowsAutomatically = false
        let v = WKWebView(frame: CGRect(x: 0, y: 0, width: 900, height: 600), configuration: c)
        v.navigationDelegate = self
        v.allowsBackForwardNavigationGestures = false
        v.setAccessibilityLabel("Web gallery")
        return v
    }()

    override init() { super.init(); done.totalCostLimit = 200 << 20 }

    /// Typing goes to the page (its arrows, Return and Esc) once it's been clicked.
    var hasKeyboard: Bool { (view.window?.firstResponder as? NSView)?.isDescendant(of: view) == true }

    func show(_ html: String, _ maker: WebGalleryMaker, _ photos: [String: SlidePhoto]) {
        self.html = html; self.maker = maker; self.photos = photos
        pages += 1
        let g = maker.gallery.background
        view.underPageBackgroundColor = NSColor(srgbRed: g.r, green: g.g, blue: g.b, alpha: 1)
        line.cancelAllOperations()
        let load = { [self] in _ = view.load(URLRequest(url: URL(string: "\(Self.scheme)://gallery/\(pages)/index.html")!)) }
        guard loaded > 0 else { load(); return }
        // it stays where it was scrolled to
        let page = pages
        view.evaluateJavaScript("window.scrollY") { [weak self] y, _ in
            guard let self, page == pages else { return }
            if let y = y as? Double { scrolled = y }
            load()
        }
    }

    func webView(_ v: WKWebView, didFinish n: WKNavigation!) {
        loaded = pages
        if scrolled > 0 { v.evaluateJavaScript("window.scrollTo(0, \(scrolled))") }
    }

    /// Links out of the gallery (the contact's) open in the browser or Mail; nothing else leaves it.
    func webView(_ v: WKWebView, decidePolicyFor a: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        let u = a.request.url
        if u?.scheme == Self.scheme { decisionHandler(u?.lastPathComponent == "index.html" ? .allow : .cancel); return }
        decisionHandler(.cancel)
        if a.navigationType == .linkActivated, let u, ["http", "https", "mailto"].contains(u.scheme?.lowercased()), !LRSystem.harness { NSWorkspace.shared.open(u) }
    }

    func webView(_ v: WKWebView, start t: any WKURLSchemeTask) {
        guard let u = t.request.url, let maker else { t.didFailWithError(URLError(.fileDoesNotExist)); return }
        let id = ObjectIdentifier(t), name = u.lastPathComponent
        if name == "index.html" { send(Data(html.utf8), "text/html", u, t); return }
        guard let p = photos[name] else { t.didFailWithError(URLError(.fileDoesNotExist)); return }
        let thumb = u.path.contains("/thumbs/"), g = maker.gallery, k = SizeKey(p)
        let key = "\(p.item.id.path)|\(k.edit)|\(thumb)|\(thumb ? g.thumbnailSize : 0)|\(g.largeSize)|\(g.quality)|\(g.sharpening)|\(thumb ? "" : "\(String(describing: g.watermark))")" as NSString
        if let d = done.object(forKey: key) { send(d as Data, "image/jpeg", u, t); return }
        going.insert(id)
        let op = BlockOperation()
        op.addExecutionBlock { [weak self, weak op] in
            guard op?.isCancelled == false else { return }
            let d = autoreleasepool { try? maker.picture(p, thumbnail: thumb) }
            DispatchQueue.main.async {
                guard let self else { return }
                if let d { self.done.setObject(d as NSData, forKey: key, cost: d.count) }
                guard self.going.remove(id) != nil else { return }              // the page has gone
                if let d { self.send(d, "image/jpeg", u, t) } else { t.didFailWithError(URLError(.cannotDecodeContentData)) }
            }
        }
        line.addOperation(op)
    }

    func webView(_ v: WKWebView, stop t: any WKURLSchemeTask) { going.remove(ObjectIdentifier(t)) }

    private func send(_ d: Data, _ type: String, _ u: URL, _ t: any WKURLSchemeTask) {
        t.didReceive(URLResponse(url: u, mimeType: type, expectedContentLength: d.count, textEncodingName: type == "text/html" ? "utf-8" : nil))
        t.didReceive(d)
        t.didFinish()
    }
}
