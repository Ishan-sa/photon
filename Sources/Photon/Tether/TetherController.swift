import AppKit
import Observation
import PhotonCore

/// File ▸ Tethered Capture: looks for cameras once a session is started, keeps the session through a pulled
/// cable, and shows each frame as it lands.
@MainActor @Observable final class TetherController {
    static let shared = TetherController()

    /// The settings dialog while it's open, with what it opened with.
    var draft: ArrivalDraft?
    var askingShot = false
    private(set) var isOn = false
    private(set) var session: TetherSession?
    private(set) var cameras: [any TetherCamera] = []
    /// What the bar says went wrong last.
    private(set) var trouble: String?
    /// The session's settings; its photos go by the ones it has at the time.
    private(set) var options = ArrivalOptions(destination: FileManager.default.homeDirectoryForCurrentUser)
    private(set) var develop: Preset?
    /// ⌘T: the bar put away while the session goes on.
    var barHidden = false { didSet { bar.sync() } }
    /// ⌥-click on the close button: only the shutter button.
    var barSmall = false { didSet { bar.sync() } }
    private(set) var ending = false

    @ObservationIgnored weak var model: LibraryModel?
    /// The cameras on the cable; a check run puts made-up ones here.
    @ObservationIgnored var makeSource: () -> any TetherCameraSource = { TetherHardware.source() }
    @ObservationIgnored private var source: (any TetherCameraSource)?
    @ObservationIgnored private lazy var bar = TetherBarPanel(self)
    @ObservationIgnored private var first = true
    var panel: NSPanel? { bar.panel }

    // MARK: Starting and stopping

    func showSettings(_ m: LibraryModel) {
        model = m
        let o = isOn ? options : TetherPreferences.load().tether ?? Self.fresh()
        draft = ArrivalDraft(o, kind: isOn ? .tetherRunning : .tether)
    }

    /// Before there was a session: Pictures, and today's name.
    static func fresh() -> ArrivalOptions {
        var o = ArrivalOptions(destination: FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first ?? FileManager.default.homeDirectoryForCurrentUser, session: "Studio Session")
        o.naming = FileNameTemplate(Self.sessionSequence)
        return o
    }
    static let sessionSequence = "{folder}-{seq:3}"

    /// OK in the dialog: starts, or changes a running session's settings for the frames to come.
    func use(_ o: ArrivalOptions) {
        var o = o
        if !o.segmentByShots { o.shot = "" }
        options = o
        develop = PresetLibrary.shared.preset(o.developPreset)
        keep()
        if isOn { apply(); return }
        do {
            try FileManager.default.createDirectory(at: o.folder, withIntermediateDirectories: true)
            isOn = true; first = true; trouble = nil; barHidden = false
            let s = makeSource()
            source = s
            s.onChange = { [weak self] in self?.camerasChanged() }
            try s.start()
            camerasChanged()
        } catch {
            isOn = false; source = nil
            model?.alert = "Tethered capture couldn't start: \(error.localizedDescription)"
        }
        bar.sync()
    }

    private func keep() {
        var p = TetherPreferences.load()
        p.tether = options
        do { try p.save() } catch { model?.catalog.showToast("The tether settings couldn't be saved: \(error.localizedDescription)", seconds: 4) }
    }

    private func apply() {
        session?.options = options
        session?.recipe = recipe
    }
    private var recipe: ArrivalRecipe {
        var r = options.recipe(presets: [])
        r.develop = develop
        return r
    }

    private func camerasChanged() {
        cameras = source?.cameras ?? []
        guard isOn, !ending else { return }
        if let s = session {
            // the same camera back on its cable
            if s.state == .lost, let c = cameras.first(where: { $0.id == s.cameraID }) { trouble = nil; s.reconnect(c) }
        } else if let c = cameras.first { connect(c) }
    }

    /// The bar's camera menu.
    func pick(_ c: any TetherCamera) {
        guard let s = session else { connect(c); return }
        if s.cameraID != c.id || s.state == .lost { trouble = nil; s.reconnect(c) }
    }

    private func connect(_ c: any TetherCamera) {
        let s = TetherSession(camera: c, options: options, recipe: recipe)
        s.onArrived = { [weak self] a in self?.show(a) }
        s.onProblem = { [weak self] w in self?.trouble = w }
        session = s
        s.start()
    }

    /// Stop Tethered Capture: what's on its way still comes in, then the camera is let go.
    func stop() {
        guard isOn, !ending else { return }
        ending = true
        Task {
            let r = await session?.end()
            source?.onChange = nil
            source?.stop()
            source = nil; session = nil; cameras = []
            isOn = false; ending = false; barSmall = false; askingShot = false
            bar.sync()
            guard let r else { return }
            if !r.missing.isEmpty || !r.problems.isEmpty {
                var w = "\(r.frames) photo\(r.frames == 1 ? "" : "s") arrived in “\(r.folder.lastPathComponent)”."
                if !r.missing.isEmpty { w += " Not here: \(r.missing.prefix(12).joined(separator: ", "))\(r.missing.count > 12 ? " and \(r.missing.count - 12) more" : ""). Look for \(r.missing.count == 1 ? "it" : "them") on the camera's card." }
                if !r.problems.isEmpty { w += "\n\n" + r.problems.prefix(5).joined(separator: "\n") }
                model?.alert = w
            } else if r.frames > 0 { model?.catalog.showToast("\(r.frames) photo\(r.frames == 1 ? "" : "s") in “\(r.folder.lastPathComponent)”", seconds: 2.5) }
        }
    }

    // MARK: Shooting

    var canShoot: Bool { session?.state == .ready && session?.canTrigger == true && !ending }

    /// F12 and the bar's shutter button.
    func trigger() {
        guard isOn else { return }
        guard let s = session else { trouble = "There's no camera to trigger yet."; return }
        Task { do { trouble = nil; try await s.takePicture() } catch { trouble = error.localizedDescription } }
    }

    func newShot() { if isOn { askingShot = true } }
    func startShot(_ name: String) {
        askingShot = false
        options.segmentByShots = true; options.shot = name
        keep(); apply()
    }

    /// The bar's Develop Settings: for the frames to come.
    func setDevelop(_ p: Preset?) {
        develop = p
        options.developPreset = p?.id
        keep(); apply()
    }

    func fetchMissing() { trouble = nil; session?.fetchMissing() }
    func dismissTrouble() { trouble = nil }

    // MARK: Showing

    private func show(_ a: ArrivedPhoto) {
        guard let model else { return }
        let shown = model.arrive(a, session: options.session, in: options.sessionFolder, advance: options.autoAdvance, first: first)
        if shown { first = false }
    }

    /// The window shows something else: the bar offers the session's photos.
    var isElsewhere: Bool { isOn && (session?.frames ?? 0) > 0 && model?.shows(options.sessionFolder) == false }
    func showPhotos() { model?.openArrivals(session: options.session, in: options.sessionFolder) }
}

/// A settings dialog's copy of the options.
struct ArrivalDraft: Identifiable {
    enum Kind { case tether, tetherRunning, autoImport }
    let id = UUID()
    var options: ArrivalOptions
    var kind: Kind
    /// Auto Import's watched folder.
    var watched: URL?
    init(_ o: ArrivalOptions, kind: Kind, watched: URL? = nil) { options = o; self.kind = kind; self.watched = watched }
}

extension PresetLibrary {
    func preset(_ id: UUID?) -> Preset? { id.flatMap { id in (Preset.builtIns + presets).first { $0.id == id } } }
}
