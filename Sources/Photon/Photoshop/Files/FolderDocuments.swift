import AppKit
import ImageIO
import Observation
import PhotonCore

/// The Photoshop-mode documents in the library's folder(s), for Lightroom mode's filmstrip
/// (owner: files agent). Each shows its `preview.jpg` with a "PS" badge, next to the photo it was
/// made from. Opening one switches to Photoshop mode with it open.
@MainActor @Observable
final class FolderDocuments {
    static let shared = FolderDocuments()

    struct Entry: Identifiable, Equatable {
        let url: URL
        /// The photo it was made from (document.json's `source`).
        var source: String?
        var modified: Date?
        var id: URL { url }
        var name: String { url.deletingPathExtension().lastPathComponent }
    }

    private(set) var entries: [Entry] = []
    private(set) var previews: [URL: NSImage] = [:]
    /// The document highlighted in the filmstrip (Return opens it).
    var selected: URL?

    @ObservationIgnored private var folders: Set<URL> = []
    @ObservationIgnored private var watcher: FolderWatcher?
    @ObservationIgnored private var keyMonitor: Any?

    /// Follows the library's folders.
    func track(_ folders: Set<URL>) {
        let f = Set(folders.map(\.standardizedFileURL))
        guard f != self.folders else { return }
        self.folders = f
        selected = nil
        if watcher == nil { watcher = FolderWatcher { [weak self] in self?.refresh() } }
        watcher?.watch(f)
        refresh()
    }

    /// Re-reads the folders (after a save, or when they change on disk).
    func refresh() {
        let found = folders.sorted { $0.path < $1.path }.flatMap(PhotoScanner.documents(in:))
        let fresh = found.map { Entry(url: $0, source: PhotoScanner.documentSource($0),
                                      modified: DocumentFileState.modified($0.appendingPathComponent("preview.jpg"))) }
        let changed = fresh.filter { e in entries.first { $0.url == e.url }?.modified != e.modified || previews[e.url] == nil }
        if fresh != entries { entries = fresh }
        for u in previews.keys where !fresh.contains(where: { $0.url == u }) { previews[u] = nil }
        if let s = selected, !fresh.contains(where: { $0.url == s }) { selected = nil }
        for e in changed { loadPreview(e.url) }
    }

    private func loadPreview(_ package: URL) {
        let url = package.appendingPathComponent("preview.jpg")
        Task.detached(priority: .utility) {
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                      kCGImageSourceCreateThumbnailFromImageAlways: true,
                      kCGImageSourceThumbnailMaxPixelSize: 400,
                      kCGImageSourceShouldCacheImmediately: true,
                  ] as CFDictionary) else { return }
            let img = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            await MainActor.run { FolderDocuments.shared.previews[package] = img }
        }
    }

    /// The filmstrip's order: each photo, then the documents made from it (after its virtual
    /// copies); documents whose photo isn't shown go at the end.
    func arrange(_ items: [PhotoItem], onlyMatching: Bool) -> [FilmstripEntry] {
        var bySource: [String: [Entry]] = [:]
        for e in entries { if let s = e.source { bySource[URL(fileURLWithPath: s).standardizedFileURL.path, default: []].append(e) } }
        // no documents made from photos: just the photos (and any others), without standardizing
        // thousands of paths on every filmstrip update
        if bySource.isEmpty {
            return items.map { .photo($0) } + (onlyMatching ? [] : entries.map { .document($0) })
        }
        var used = Set<URL>()
        var out: [FilmstripEntry] = []
        for (i, item) in items.enumerated() {
            out.append(.photo(item))
            let next = i + 1 < items.count ? items[i + 1] : nil
            guard next?.master != item.master else { continue }        // after the photo's last virtual copy
            let keys = [item.master, item.companion].compactMap { $0?.standardizedFileURL.path }
            for k in keys { for e in bySource[k] ?? [] where !used.contains(e.url) { used.insert(e.url); out.append(.document(e)) } }
        }
        if !onlyMatching { for e in entries where !used.contains(e.url) { out.append(.document(e)) } }
        return out
    }

    /// Double-click / Return: Photoshop mode, with the document open.
    func open(_ url: URL) {
        selected = url
        DocumentSession.shared.open(url)
    }

    /// Return opens the highlighted document (Lightroom mode leaves Return alone otherwise).
    func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            guard [36, 76].contains(e.keyCode), e.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty else { return e }
            let handled = MainActor.assumeIsolated { () -> Bool in
                let s = FolderDocuments.shared
                guard let url = s.selected, WorkspaceController.shared.mode == .lightroom,
                      NSApp.keyWindow?.attachedSheet == nil,
                      !(NSApp.keyWindow?.firstResponder is NSTextView) else { return false }
                s.open(url)
                return true
            }
            return handled ? nil : e
        }
    }
}

/// One thumbnail in Lightroom mode's filmstrip.
enum FilmstripEntry: Identifiable, Equatable {
    case photo(PhotoItem)
    case document(FolderDocuments.Entry)
    var id: URL {
        switch self {
        case .photo(let p): p.id
        case .document(let d): d.url
        }
    }
}
