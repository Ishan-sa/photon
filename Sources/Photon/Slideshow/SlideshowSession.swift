import AppKit
import AVFoundation
import os
import PhotonCore
import SwiftUI

/// Lightroom's Slideshow module: its settings, and the show that's playing. Slides are drawn by
/// PhotonCore's `SlideshowRenderer`, for the screen, the preview and the exports alike.
@MainActor @Observable final class SlideshowSession: ModuleUndoing {
    static let shared = SlideshowSession()

    typealias Use = ModuleUse

    var show: Slideshow {
        didSet {
            guard show != oldValue else { return }
            steps.note((oldValue, template))
            if let d = try? JSONEncoder().encode(show) { UserDefaults.standard.set(d, forKey: "slideshow.show") }
        }
    }
    var use: Use { didSet { UserDefaults.standard.set(use.rawValue, forKey: "slideshow.use") } }
    var showGuides = true
    /// The template last clicked; its row is marked while the settings are still its.
    var template = "Default"
    private(set) var templates: [SlideshowTemplate] = []
    private(set) var player: SlideshowPlayer?
    /// The last export, for the harness.
    private(set) var exported: SlideshowExport.Made?
    @ObservationIgnored private var window: NSWindow?
    @ObservationIgnored private var away: NSObjectProtocol?
    @ObservationIgnored private weak var model: LibraryModel?

    var isPlaying: Bool { player != nil }

    @ObservationIgnored private let steps = ModuleUndo<(show: Slideshow, template: String)>()
    let undoName = "Slideshow Settings"
    var undoStamp: Int? { steps.undoStamp }
    var redoStamp: Int? { steps.redoStamp }
    func undo() { steps.step(from: (show, template)) { show = $0.show; template = $0.template } }
    func redo() { steps.step(from: (show, template), forward: true) { show = $0.show; template = $0.template } }

    init() {
        show = UserDefaults.standard.data(forKey: "slideshow.show").flatMap(Slideshow.read) ?? Slideshow.builtIns[2].settings
        use = UserDefaults.standard.string(forKey: "slideshow.use").flatMap(Use.init) ?? .all
        reloadTemplates()
    }

    // MARK: Photos

    /// The photos a show has now, in the filmstrip's order.
    func items(_ m: LibraryModel) -> [PhotoItem] { m.items(use) }

    func photos(_ m: LibraryModel) -> [SlidePhoto] { items(m).map { SlidePhoto($0, m.settings(for: $0.id)) } }

    // MARK: Playing

    /// Return, ⌘Return: the show on the whole screen.
    func play(_ m: LibraryModel) { start(m, full: true) }
    /// ⌥Return: the show in the middle of the window.
    func preview(_ m: LibraryModel) { m.goToSlideshow(); start(m, full: false) }

    private func start(_ m: LibraryModel, full: Bool) {
        if player != nil { stop() }
        let list = photos(m)
        guard !list.isEmpty else {
            m.catalog.showToast(use == .all ? "There are no photos to show" : "No \(use == .selected ? "selected" : "flagged") photos to show: see Use, under the slide")
            return
        }
        model = m
        // from the photo selected, as Lightroom does
        let p = SlideshowPlayer(show, list, from: list.firstIndex { $0.item.id == m.currentID } ?? 0)
        p.ended = { [weak self] why in self?.stop(); if let why { m.alert = why } }
        player = p
        // automated runs never put anything on the screen: they play in the hidden window
        if full, !LRSystem.harness { openWindow(p) } else if full { m.goToSlideshow() }
    }

    /// Esc, or the end of a show that doesn't repeat.
    func stop() {
        guard let p = player else { return }
        player = nil
        p.stop()
        window?.orderOut(nil)
        window = nil
        if let away { NotificationCenter.default.removeObserver(away) }
        away = nil
        NSCursor.setHiddenUntilMouseMoves(false)
        // the library is left on the photo that was showing
        if let m = model, let id = p.photoShown, m.items.contains(where: { $0.id == id }), m.currentID != id, m.selection.count <= 1 { m.select(id) }
    }

    private final class ShowWindow: NSWindow {
        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { true }
    }

    private func openWindow(_ p: SlideshowPlayer) {
        guard let screen = (WorkspaceController.mainWindow ?? NSApp.keyWindow)?.screen ?? NSScreen.main else { return }
        let w = ShowWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.level = .mainMenu + 1
        w.backgroundColor = .black
        w.collectionBehavior = [.fullScreenAuxiliary, .canJoinAllSpaces]
        w.contentView = NSHostingView(rootView: SlideshowPlayerView(player: p).ignoresSafeArea())
        w.setFrame(screen.frame, display: true)
        w.makeKeyAndOrderFront(nil)
        window = w
        // it covers everything, so it ends when another app comes to the front
        away = NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.stop() }
        }
        NSCursor.setHiddenUntilMouseMoves(true)
    }

    /// The keyboard while a show plays: Space pauses, ← → step, Esc ends it.
    func key(_ e: NSEvent, down: Bool) -> Bool {
        guard let p = player else { return false }
        if e.modifierFlags.contains(.command) {
            // Quit, Hide and Minimise still work; ⌘Return ends an impromptu show
            if e.keyCode == LRKeyCode.returnKey { if down, !e.isARepeat { stop() }; return true }
            guard [LRKeyCode.q, LRKeyCode.h, LRKeyCode.m].contains(e.keyCode) else { return true }
            if down { stop() }                                  // never over what Quit asks
            return false
        }
        guard down else { return true }
        switch e.keyCode {
        case LRKeyCode.escape: stop()
        case LRKeyCode.space: if !e.isARepeat { p.paused.toggle() }
        case LRKeyCode.right: p.step(1)
        case LRKeyCode.left: p.step(-1)
        default: break
        }
        return true
    }

    // MARK: Templates

    private var store: SlideshowTemplateStore { SlideshowTemplateStore() }
    func reloadTemplates() { templates = store.list() }

    func apply(_ t: SlideshowTemplate) {
        var s = t.settings
        s.music = show.music                                    // the music chosen stays, as Lightroom keeps it
        steps.close()
        show = s
        template = t.name
        steps.close()
    }

    func saveTemplate(_ name: String, _ m: LibraryModel) {
        do { template = try store.save(name, show).name; reloadTemplates() } catch { m.alert = error.localizedDescription }
    }

    func deleteTemplate(_ t: SlideshowTemplate, _ m: LibraryModel) {
        do { try store.delete(t.name); reloadTemplates() } catch { m.alert = error.localizedDescription }
    }

    func askTemplateName(_ m: LibraryModel) {
        if let n = ModulePanels.askTemplateName() { saveTemplate(n, m) }
    }

    // MARK: Files

    func chooseBackdrop() { choose([.image], "Choose a background image") { self.show.backdropImage = $0.path } }
    func chooseMusic() { choose([.audio], "Choose the music") { self.show.music = $0.path } }
    func chooseWatermark(_ m: LibraryModel) {
        choose([.image], "Choose a watermark image") { u in
            do {
                var w = self.show.watermark ?? WatermarkStyle(imagePath: "")
                w.imagePath = try WatermarkStore.install(from: u).path
                self.show.watermark = w
            } catch { m.alert = error.localizedDescription }
        }
    }

    private func choose(_ types: [UTType], _ message: String, _ done: (URL) -> Void) {
        let p = NSOpenPanel()
        p.allowedContentTypes = types
        p.message = message
        if p.runModal() == .OK, let u = p.url { done(u) }
    }

    /// Fit to Music: the slides last as long as the song.
    func fitToMusic(_ m: LibraryModel) {
        guard let path = show.music, let a = try? AVAudioPlayer(contentsOf: URL(fileURLWithPath: path)) else { m.alert = "The music couldn't be read."; return }
        show.slideLength = (show.fitted(to: a.duration, slides: items(m).count + (show.intro.on ? 1 : 0) + (show.ending.on ? 1 : 0)) * 10).rounded(.down) / 10
    }

    enum Export { case pdf, jpegs, video }

    /// Export PDF Slideshow…, Export JPEG Slideshow…, Export Video Slideshow….
    func export(_ kind: Export, _ m: LibraryModel) {
        let list = photos(m)
        guard !list.isEmpty else { m.catalog.showToast("There are no photos to show"); return }
        guard !LRSystem.harness else { return }
        let p = NSSavePanel(), o = SlideshowExportOptions()
        p.nameFieldStringValue = m.title + " Slideshow" + (kind == .pdf ? ".pdf" : kind == .video ? ".mp4" : "")
        switch kind {
        case .pdf: p.allowedContentTypes = [.pdf]
        case .jpegs: p.message = "The slides go into a new folder with this name, as numbered JPEGs."
        case .video:
            p.allowedContentTypes = [.mpeg4Movie]
            let t = Int(SlideshowExport.videoLength(show, photos: list.count).rounded())
            o.video = String(format: "H.264, 30 frames a second, %d:%02d", t / 60, t % 60)
        }
        p.prompt = "Export"
        let v = NSHostingView(rootView: SlideshowExportAccessory(options: o))
        v.frame.size = v.fittingSize
        p.accessoryView = v
        guard p.runModal() == .OK, let u = p.url else { return }
        export(list, kind, size: SlideshowExport.sizes[o.size].size, quality: o.quality, to: u, m)
    }

    func export(_ list: [SlidePhoto], _ kind: Export, size: CGSize, quality: Int, to url: URL, _ m: LibraryModel) {
        let s = show, a = ActivityCenter.shared.start("Exporting slideshow, \(list.count) photo\(list.count == 1 ? "" : "s")"), flag = a.flag
        Task.detached(priority: .userInitiated) {
            let progress: @Sendable (Int, Int) -> Void = { n, of in Task { @MainActor in a.fraction = Double(n) / Double(of); a.detail = "\(n) of \(of)" } }
            let percent = OSAllocatedUnfairLock(initialState: -1)
            let r = Result {
                switch kind {
                case .pdf: try SlideshowExport.pdf(s, list, size: size, quality: quality, to: url, cancelled: { flag.isSet }, progress: progress)
                case .jpegs: try SlideshowExport.jpegs(s, list, size: size, quality: quality, to: url, cancelled: { flag.isSet }, progress: progress)
                case .video:
                    try SlideshowExport.video(s, list, size: size, to: url, cancelled: { flag.isSet }) { f in
                        let whole = Int(f * 100)
                        if percent.withLock({ let new = $0 != whole; $0 = whole; return new }) { Task { @MainActor in a.fraction = f; a.detail = "\(whole)%" } }
                    }
                }
            }
            await MainActor.run {
                ActivityCenter.shared.end(a)
                switch r {
                case .success(let made):
                    self.exported = made
                    if made.failed.isEmpty { m.catalog.showToast("Exported \(made.slides) slide\(made.slides == 1 ? "" : "s") to \(made.url.lastPathComponent)") } else {
                        m.alert = "Exported \(made.slides) slides to \(made.url.lastPathComponent). Left out: " + made.failed.map { "\($0.photo.lastPathComponent) (\($0.why))" }.joined(separator: ", ")
                    }
                case .failure(is CancellationError): break
                case .failure(let e): m.alert = "The slideshow couldn't be exported. \(e.localizedDescription)"
                }
            }
        }
    }
}

// MARK: - The show

/// Plays the slides in turn: draws each one ahead of its time, fades to it, and waits.
@MainActor @Observable final class SlideshowPlayer {
    struct Shown: Identifiable { let id: Int; let slide: Slide; let position: Int; let fade: Double }
    private enum Step { case intro, photo(Int), ending }

    let show: Slideshow
    let photos: [SlidePhoto]
    /// The slide showing and the one it fades from.
    private(set) var stack: [Shown] = []
    var paused = false { didSet { if paused != oldValue { if paused { music?.pause() } else { music?.play() } } } }
    @ObservationIgnored var ended: (String?) -> Void = { _ in }
    @ObservationIgnored private var steps: [Step] = []
    @ObservationIgnored private var size = CGSize.zero
    @ObservationIgnored private var renderer: SlideshowRenderer?
    @ObservationIgnored private var drawn: [Int: Task<Slide?, Never>] = [:]
    @ObservationIgnored private var clock: Task<Void, Never>?
    @ObservationIgnored private var music: AVAudioPlayer?
    @ObservationIgnored private var awake: NSObjectProtocol?
    @ObservationIgnored private var serial = 0
    @ObservationIgnored private var asked = 0
    @ObservationIgnored private var why = ""

    var position: Int { stack.last?.position ?? 0 }
    var count: Int { steps.count }
    var photoShown: URL? { if let s = stack.last, case .photo(let i) = steps[s.position] { return photos[i].item.id }; return nil }
    /// Grows a photo by this much while it shows (Pan and Zoom).
    var zoom: CGFloat { renderer?.zoom ?? 1 }

    init(_ show: Slideshow, _ photos: [SlidePhoto], from first: Int) {
        self.show = show
        self.photos = photos
        let order = show.random ? show.order(photos.count) : Array(first..<photos.count) + Array(0..<first)
        steps = (show.intro.on ? [.intro] : []) + order.map(Step.photo) + (show.ending.on ? [.ending] : [])
    }

    /// Starts once the view knows how big it is, px.
    func begin(_ s: CGSize) {
        guard s.width >= 16, s.height >= 16, s != size else { return }
        size = s
        do { renderer = try SlideshowRenderer(show, size: s, space: CGColorSpace(name: CGColorSpace.displayP3)!) } catch { ended(error.localizedDescription); return }
        drawn.values.forEach { $0.cancel() }
        drawn = [:]
        if clock != nil { let at = position; Task { await go(to: at, fade: 0) }; return }                  // the window was resized
        if !LRSystem.harness {
            awake = ProcessInfo.processInfo.beginActivity(options: [.idleDisplaySleepDisabled, .userInitiated], reason: "Slideshow")
            if let m = show.music { music = try? AVAudioPlayer(contentsOf: URL(fileURLWithPath: m)); music?.numberOfLoops = -1; music?.play() }
        }
        clock = Task { [weak self] in
            await self?.go(to: 0, fade: 0)
            var spent = 0.0, last = Date(), on = self?.serial
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(30))
                guard let self, !Task.isCancelled else { return }
                let now = Date()
                if self.serial != on { spent = 0; on = self.serial } else if !self.paused { spent += now.timeIntervalSince(last) }
                last = now
                // a slide shows for its length once the fade to it is over
                guard spent >= self.show.slideLength + self.show.crossfade, !self.paused, self.stack.last != nil else { continue }
                if self.position + 1 >= self.steps.count, !self.show.repeats { self.ended(nil); return }
                await self.go(to: (self.position + 1) % self.steps.count, fade: self.show.crossfade)
                last = Date()
            }
        }
    }

    func stop() {
        clock?.cancel()
        drawn.values.forEach { $0.cancel() }
        music?.setVolume(0, fadeDuration: 0.4)
        let m = music
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { m?.stop() }
        if let awake { ProcessInfo.processInfo.endActivity(awake) }
        awake = nil
    }

    /// ← and →: at once, round the ends.
    func step(_ by: Int) {
        guard !steps.isEmpty, !stack.isEmpty else { return }
        let from = asked
        Task { await go(to: ((from + by) % steps.count + steps.count) % steps.count, fade: min(show.crossfade, 0.25), forward: by > 0) }
        asked = ((from + by) % steps.count + steps.count) % steps.count
    }

    private func slide(_ at: Int) -> Task<Slide?, Never> {
        if let t = drawn[at] { return t }
        guard let r = renderer else { return Task { nil } }
        let step = steps[at], show = show, photos = photos, place = at + (show.intro.on ? 0 : 1)
        let t = Task.detached(priority: .userInitiated) { [weak self] () -> Slide? in
            do {
                return try autoreleasepool {
                    switch step {
                    case .intro: try r.title(show.intro)
                    case .ending: try r.title(show.ending)
                    case .photo(let i): try r.slide(photos[i], number: show.random ? place : i + 1, of: photos.count)
                    }
                }
            } catch { await MainActor.run { self?.why = error.localizedDescription }; return nil }
        }
        drawn[at] = t
        return t
    }

    private func go(to first: Int, fade: Double, forward: Bool = true) async {
        asked = first
        var at = first
        // photos that can't be read are passed over
        for _ in steps.indices {
            if let s = await slide(at).value {
                guard asked == first, !Task.isCancelled else { return }              // another was asked for meanwhile
                asked = at
                serial += 1
                stack = (stack.last.map { [$0] } ?? []) + [Shown(id: serial, slide: s, position: at, fade: stack.isEmpty ? 0 : fade)]
                // the next is ready before its time; the one before stays for ←
                let n = steps.count, keep = Set([at, (at + 1) % n, (at + n - 1) % n])
                for (k, t) in drawn where !keep.contains(k) { t.cancel(); drawn[k] = nil }
                _ = slide((at + 1) % n)
                return
            }
            guard asked == first, !Task.isCancelled else { return }
            at = (at + (forward ? 1 : steps.count - 1)) % steps.count
        }
        ended("None of the photos could be read. \(why)")
    }
}

final class SlideshowExportOptions: ObservableObject {
    @Published var size = 1
    @Published var quality = 90
    /// A video's: how long it is and how it's written, in place of Quality.
    var video: String?
}
