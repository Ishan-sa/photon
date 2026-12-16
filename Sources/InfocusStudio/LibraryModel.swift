import AppKit
import CoreImage
import Observation
import StudioCore

enum EditMode: Equatable { case normal, guides, crop }

/// Everything the window shows: the open folder, its photos, the selection and each photo's edits.
@MainActor @Observable
final class LibraryModel {
    var folder: URL?
    var items: [PhotoItem] = []
    var currentID: URL?
    var selection: Set<URL> = []
    var mode: EditMode = .normal
    var showGrid = false
    var gridLines = 12
    var showOriginal = false
    var zoomed = false
    var pan = CGSize.zero
    var selectedGuide: Int?
    var alert: String?
    var exportSheet = false

    /// Preview source for the current photo (proxy-backed).
    private(set) var source: SourceImage?
    private(set) var loadingSource = false
    private(set) var thumbnails: [URL: NSImage] = [:]

    private var settingsByURL: [URL: EditSettings] = [:]
    private var undo: [URL: [EditSettings]] = [:]
    private var redo: [URL: [EditSettings]] = [:]
    private var dirty: Set<URL> = []
    private var saveTask: Task<Void, Never>?
    private var clipboard: EditSettings?
    private var gestureStart: EditSettings?
    private var sourceToken = 0

    nonisolated static let proxyEdge: CGFloat = 2560

    var current: PhotoItem? { items.first { $0.id == currentID } }

    // MARK: Folder

    func open(_ url: URL) {
        flushSaves()
        do {
            let found = try PhotoScanner.scan(url)
            folder = url
            items = found
            settingsByURL = [:]
            undo = [:]; redo = [:]
            thumbnails = [:]
            UserDefaults.standard.set(url.path, forKey: "lastFolder")
            select(found.first?.id, extend: false)
            loadThumbnails()
        } catch {
            alert = "Can't open “\(url.lastPathComponent)”: \(error.localizedDescription)"
        }
    }

    func chooseFolder() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.allowsMultipleSelection = false
        p.prompt = "Open"
        p.message = "Choose a folder of photos"
        if let f = folder { p.directoryURL = f }
        if p.runModal() == .OK, let u = p.url { open(u) }
    }

    // MARK: Selection

    func select(_ id: URL?, extend: Bool = false, range: Bool = false) {
        guard let id else { currentID = nil; source = nil; return }
        if range, let anchor = currentID, let a = items.firstIndex(where: { $0.id == anchor }), let b = items.firstIndex(where: { $0.id == id }) {
            selection.formUnion(items[min(a, b)...max(a, b)].map(\.id))
        } else if extend {
            if selection.contains(id), selection.count > 1 { selection.remove(id); if currentID == id { currentID = selection.first; loadSource(); }; return }
            selection.insert(id)
        } else {
            selection = [id]
        }
        if currentID != id {
            currentID = id
            mode = .normal
            selectedGuide = nil
            zoomed = false
            pan = .zero
            loadSource()
        }
    }

    func step(_ delta: Int) {
        guard let cur = currentID, let i = items.firstIndex(where: { $0.id == cur }) else { return }
        let j = min(max(i + delta, 0), items.count - 1)
        if j != i { select(items[j].id) }
    }

    private func loadSource() {
        guard let item = current else { source = nil; return }
        sourceToken += 1
        let token = sourceToken
        loadingSource = true
        Task.detached(priority: .userInitiated) {
            let src = try? SourceImage(url: item.master, isRAW: item.isRAW)
            _ = src?.image(light: LightParams(), maxDimension: LibraryModel.proxyEdge)   // warm the proxy
            await MainActor.run {
                guard token == self.sourceToken else { return }
                self.source = src
                self.loadingSource = false
                if src == nil { self.alert = "Can't read \(item.master.lastPathComponent)." }
            }
        }
    }

    private func loadThumbnails() {
        let list = items
        Task.detached(priority: .utility) {
            for item in list {
                let url = item.companion ?? item.master       // camera JPEG is faster to thumbnail than RAW
                guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { continue }
                let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                             kCGImageSourceCreateThumbnailWithTransform: true,
                                             kCGImageSourceThumbnailMaxPixelSize: 240]
                guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { continue }
                let img = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                await MainActor.run { self.thumbnails[item.id] = img }
            }
        }
    }

    // MARK: Settings

    func settings(for id: URL) -> EditSettings {
        if let s = settingsByURL[id] { return s }
        let s = Sidecar.load(for: id) ?? EditSettings()
        settingsByURL[id] = s
        return s
    }

    func isEdited(_ id: URL) -> Bool { !settings(for: id).isDefault }

    var edit: EditSettings {
        get { currentID.map { settings(for: $0) } ?? EditSettings() }
        set {
            guard let id = currentID else { return }
            settingsByURL[id] = newValue
            scheduleSave(id)
        }
    }

    /// Call at the start of a slider drag (or before any discrete change).
    func beginChange() { if gestureStart == nil { gestureStart = edit } }

    /// Call when a gesture ends: records one undo step.
    func endChange() {
        guard let id = currentID, let before = gestureStart else { return }
        gestureStart = nil
        if before != edit {
            undo[id, default: []].append(before)
            redo[id] = []
        }
    }

    /// A one-shot change with its own undo step.
    func change(_ body: (inout EditSettings) -> Void) {
        beginChange()
        var e = edit
        body(&e)
        edit = e
        endChange()
    }

    var canUndo: Bool { currentID.map { !(undo[$0] ?? []).isEmpty } ?? false }
    var canRedo: Bool { currentID.map { !(redo[$0] ?? []).isEmpty } ?? false }

    func undoLast() {
        guard let id = currentID, let prev = undo[id]?.popLast() else { return }
        redo[id, default: []].append(edit)
        edit = prev
    }

    func redoLast() {
        guard let id = currentID, let next = redo[id]?.popLast() else { return }
        undo[id, default: []].append(edit)
        edit = next
    }

    func copySettings() { clipboard = edit }
    var canPaste: Bool { clipboard != nil }

    /// Pastes light + transform onto the selected photos (or the current one).
    func pasteSettings() {
        guard let clip = clipboard else { return }
        let targets = selection.isEmpty ? Set([currentID].compactMap { $0 }) : selection
        for id in targets {
            let before = settings(for: id)
            let after = clip.pasting(onto: before)
            guard before != after else { continue }
            undo[id, default: []].append(before)
            redo[id] = []
            settingsByURL[id] = after
            scheduleSave(id)
        }
    }

    /// Copies the current photo's light + transform to every other selected photo.
    func syncToSelected() {
        clipboard = edit
        pasteSettings()
    }

    private func scheduleSave(_ id: URL) {
        dirty.insert(id)
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            self?.flushSaves()
        }
    }

    func flushSaves() {
        for id in dirty {
            do { try Sidecar.save(settings(for: id), for: id) } catch {
                alert = error.localizedDescription
            }
        }
        dirty.removeAll()
    }

    // MARK: Preview

    /// The image the preview shows, in proxy pixels, plus the full-size output it stands for.
    func previewImage() -> (image: CIImage, fullSize: CGSize)? {
        guard let src = source else { return nil }
        let e = showOriginal ? EditSettings() : edit
        let cropping = mode == .normal || showOriginal
        let edge: CGFloat? = zoomed ? nil : Self.proxyEdge
        let img = Pipeline.render(src, e, maxDimension: edge, crop: cropping)
        let full = cropping && !e.crop.isFull ? Pipeline.outputSize(src, e) : src.size
        return (img, full)
    }

    // MARK: Tools

    func straighten() {
        guard let src = source else { return }
        change { e in
            e.transform = Upright.solve(e.transform, guides: e.guides, width: src.size.width, height: src.size.height)
        }
    }

    func autoWhiteBalance() {
        guard let src = source else { return }
        let (t, tint) = AutoWhiteBalance.estimate(src, light: edit.light)
        change { $0.light.temperature = t; $0.light.tint = tint }
    }

    func resetAll() { change { $0 = EditSettings() } }
}
